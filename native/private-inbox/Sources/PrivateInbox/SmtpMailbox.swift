import Foundation

#if canImport(SwiftMail)
  import SwiftMail
#endif

// A Standards-Based Mailbox Connection's SMTP endpoint. Secure Mail Transport: implicit TLS from the
// first byte, or STARTTLS the server must offer before any authentication; certificates are
// verified against the system's trusted roots, with no override.
struct SmtpAccount: Codable, Equatable, Sendable {
  let host: String
  let port: Int
  let startTLS: Bool
  let username: String

  // The same reviewable host, port and user name rules as an IMAP endpoint.
  init(host: String, port: Int, startTLS: Bool, username: String) throws {
    let checked = try ImapAccount(host: host, port: port, username: username)
    self.host = checked.host
    self.port = port
    self.startTLS = startTLS
    self.username = username
  }
}

// Why an SMTP login or submission ended before the server could have accepted the message.
public enum SmtpFailure: Error, Equatable {
  // The server refused the user name and password.
  case authentication
  // TLS could not be established with a verified certificate, or STARTTLS was not offered.
  case insecure
  // The server could not be reached, or refused the message for now; a later attempt may succeed.
  case offline
  // The server refused the message for good, such as a recipient it does not accept.
  case rejected

  var code: String {
    switch self {
    case .authentication: "smtp-refused"
    case .insecure: "smtp-insecure"
    case .offline: "offline"
    case .rejected: "smtp-rejected"
    }
  }
}

protocol SmtpProvider: Sendable {
  func verify(_ account: SmtpAccount, password: String) async throws
  // Submits the message once. Throws SmtpFailure or tooLarge when the server cannot have accepted
  // it, and deliveryUnknown when it may have.
  func send(
    _ account: SmtpAccount, password: String, from: String, to: [String], message: Data
  ) async throws
}

#if canImport(SwiftMail)
  // SwiftMail's SMTP client. Each operation opens one authenticated session and closes it.
  struct SwiftMailSmtp: SmtpProvider {
    // SwiftMail refuses some addresses itself, such as one with a local part over 64 characters.
    static func carries(_ address: String) -> Bool { address.isValidEmail() }

    private func session(
      _ account: SmtpAccount, _ password: String,
      _ work: @Sendable (SMTPServer) async throws -> Void
    ) async throws {
      _ = SwiftMailImap.quiet
      let server = SMTPServer(
        host: account.host, port: account.port,
        transportSecurity: account.startTLS ? .startTLS : .implicitTLS,
        certificateVerificationPolicy: .fullVerification, minimumTLSVersion: .tlsv12)
      do {
        try await server.connect()
        try await Self.requireAllowed()
        do {
          try await server.login(username: account.username, password: password)
        } catch SMTPError.authenticationFailed {
          throw SmtpFailure.authentication
        }
        try await work(server)
        try? await server.disconnect()
      } catch {
        try? await server.disconnect()
        throw Self.failure(error)
      }
    }

    // A removal can end the mailbox's access, or discard the message, while the server answers.
    private static func requireAllowed() async throws {
      guard await GmailTransport.submissionAllowed?() != false else { throw SmtpFailure.offline }
    }

    // Before the dialogue nothing reached the server; SwiftMail classifies the dialogue itself.
    static func failure(_ error: any Error) -> any Error {
      switch error {
      case is SmtpFailure, is PrivateInboxError, is CancellationError: return error
      case let error as SMTPSendError:
        switch error.retryDisposition {
        case .unsafeToRetry: return PrivateInboxError.deliveryUnknown
        case .permanent: return SmtpFailure.rejected
        case .retryable: return SmtpFailure.offline
        }
      case SMTPError.tlsFailed: return SmtpFailure.insecure
      case SMTPError.messageTooLarge: return PrivateInboxError.tooLarge
      default:
        let type = String(reflecting: Swift.type(of: error))
        return type.contains("NIOSSL") || type.contains("BoringSSL")
          ? SmtpFailure.insecure : SmtpFailure.offline
      }
    }

    func verify(_ account: SmtpAccount, password: String) async throws {
      try await session(account, password) { _ in }
    }

    func send(
      _ account: SmtpAccount, password: String, from: String, to: [String], message: Data
    ) async throws {
      try await session(account, password) { server in
        if let limit = await server.maximumMessageSizeOctets, limit > 0, message.count > limit {
          throw PrivateInboxError.tooLarge
        }
        try await Self.requireAllowed()
        try await server.sendRawMessage(
          message, from: EmailAddress(address: from), to: to.map { EmailAddress(address: $0) })
      }
    }
  }
#else
  struct SwiftMailSmtp: SmtpProvider {
    static func carries(_ address: String) -> Bool { false }
    func verify(_ account: SmtpAccount, password: String) async throws {
      throw SmtpFailure.offline
    }
    func send(
      _ account: SmtpAccount, password: String, from: String, to: [String], message: Data
    ) async throws {
      throw SmtpFailure.offline
    }
  }
#endif

extension RegistrationStore {
  // The connection's SMTP endpoint and password: its own SMTP password when one was given.
  private func smtpConnection(_ id: String) throws -> (SmtpAccount, String) {
    let (_, password, connection) = try imapConnection(id)
    guard let smtp = connection.smtp else { throw RegistrationError.unavailable }
    return (smtp, connection.smtpCredential.map { String(decoding: $0, as: UTF8.self) } ?? password)
  }

  // An envelope address SMTP can carry: an RFC 5322 addr-spec of ASCII dot-atoms on both sides of
  // its one `@`, without whitespace, controls or quoting. TypeScript's sendableAddress is the same.
  nonisolated static func envelopeAddress(_ address: String) -> Bool {
    let atom = #"[A-Za-z0-9_!#$%&'*+/=?^`{|}~-]+"#
    let dotAtom = "\(atom)(\\.\(atom))*"
    return address.utf8.count <= 320
      && address.range(of: #"\A"# + dotAtom + "@" + dotAtom + #"\z"#, options: .regularExpression)
        != nil
  }

  // Submits a message TypeScript composed, without its Bcc field, from the connection's address to
  // `recipients`, with each Draft Asset's verified bytes inserted here. Any failure once its end may
  // have reached the server is deliveryUnknown; nothing here retries a submission. Given the operation
  // gate it holds, the wait for the server releases it.
  func imapSend(
    segments: [Any], recipients: [String], connection id: String, address: String,
    generation: String, verifying alias: String? = nil,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    let owner = try mailboxAccount(id).productAccountId
    guard (1...1_000).contains(recipients.count), recipients.allSatisfy(Self.envelopeAddress),
      Self.envelopeAddress(address)
    else { throw RegistrationError.unavailable }
    let message = try await outgoingMessage(segments: segments, owner: owner)
    guard mailboxGeneration(id).uuidString == generation else {
      throw PrivateInboxError.mailboxInvalidated
    }
    guard verifiedMailboxes.contains(id) else { throw RegistrationError.unavailable }
    guard try imapConnection(id).2.receipt.address == address else {
      throw PrivateInboxError.mailboxInvalidated
    }
    // A submission requires a current Trusted Device proof, as every provider write does.
    try await requireTrustedDevice(try mailboxAccount(id))
    guard mailboxGeneration(id).uuidString == generation, verifiedMailboxes.contains(id) else {
      throw PrivateInboxError.mailboxInvalidated
    }
    let (account, password) = try smtpConnection(id)
    // The submission can outlive the connection, so it holds no other credential.
    let device = try mailboxAccount(id).trustedDeviceId
    guard permitted(), deliveryAllowed() else { throw RegistrationError.unavailable }
    if let alias, recipients != [alias] { throw RegistrationError.unavailable }
    let allowed: @MainActor @Sendable () -> Bool = { [self] in
      mailboxGeneration(id).uuidString == generation && verifiedMailboxes.contains(id)
        && removedDevice != device
        && (try? mailboxAccount(id)) != nil && permitted() && deliveryAllowed()
    }
    try await GmailTransport.$submissionAllowed.withValue(allowed) {
      try await outside(gate) {
        try await smtp.send(
          account, password: password, from: alias ?? address, to: recipients, message: message)
      }
    }
    return ["accepted": true]
  }
}
