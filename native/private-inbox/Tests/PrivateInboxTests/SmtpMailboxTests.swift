import Foundation
import Testing

@testable import PrivateInbox

extension PrivateInboxTests {
  // SMTP is verified on its own before a connection is added. A submission names the connection's
  // address and SMTP password and submits the message TypeScript composed unchanged, and files a
  // Sent copy; stale work and malformed envelopes reach no server.
  @Test @MainActor func imapConnectionSendsThroughSmtpAndFilesItsSentCopy() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    defer {
      try? keys.remove("registration")
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let imap = ControlledImap()
    let smtp = ControlledSmtp()
    var proofAvailable = true
    var revoked = false
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: SyntheticGoogleRegistrationProvider(), imap: imap, smtp: smtp,
      deviceRevoked: { _ in
        guard proofAvailable else { throw RegistrationError.unavailable }
        return revoked
      },
      mailCache: PrivateInboxStore(directory: directory, service: service),
      connect: { identity, _, _ in
        ProductRegistrationReceipt(
          productAccountId: "account-" + identity.subject, trustedDeviceId: "synthetic-device",
          trustedDeviceCredential: String(repeating: "a", count: 64))
      })
    _ = try await store.signIn()
    let account = try ImapAccount(host: "imap.example.invalid", port: 993, username: "alex")
    let outgoing = try SmtpAccount(
      host: "SMTP.Example.Invalid", port: 587, startTLS: true, username: "alex-smtp")
    #expect(outgoing.host == "smtp.example.invalid")
    #expect(throws: RegistrationError.unavailable) {
      _ = try SmtpAccount(
        host: "smtp.example.invalid", port: 587, startTLS: true, username: "alex\r\nQUIT")
    }

    // IMAP accepts, SMTP refuses: nothing is added, and the refusal names SMTP.
    smtp.failure = SmtpFailure.authentication
    await #expect(throws: SmtpFailure.authentication) {
      _ = try await store.connectImap(
        address: "alex@example.invalid", account: account, password: "app-password",
        smtp: outgoing, smtpPassword: "smtp-password")
    }
    #expect(try store.saved().connections.isEmpty)
    #expect(RegistrationStore.rejectionCode(SmtpFailure.authentication) == "smtp-refused")
    smtp.failure = nil
    let id = try #require(
      try await store.connectImap(
        address: "alex@example.invalid", account: account, password: "app-password",
        smtp: outgoing, smtpPassword: "smtp-password")["connection"] as? String)
    #expect(smtp.logins().map(\.1) == ["smtp-password", "smtp-password"])
    let projection = try #require(try store.registration())
    let listed = try #require((projection["mailboxes"] as? [[String: Any]])?.first)
    #expect(
      listed["smtp"] as? [String: AnyHashable]
        == [
          "host": "smtp.example.invalid", "port": 587, "security": "starttls",
          "username": "alex-smtp",
        ])
    let encoded = try JSONSerialization.data(withJSONObject: projection)
    #expect(encoded.range(of: Data("smtp-password".utf8)) == nil)

    let generation = store.mailboxGeneration(id).uuidString
    let head =
      "From: alex@example.invalid\r\nTo: Sam <sam@example.invalid>\r\nBcc: Jo\r\n <jo@example.invalid>\r\n"
      + "Subject: Lunch\r\nMessage-ID: <m1.sentcopy1@example.invalid>\r\n"
      + "Content-Type: multipart/mixed; boundary=\"=_sentcopy1\"\r\n\r\n"
    let body = "--=_sentcopy1\r\n--=_sentcopy1--\r\n"
    let recipients = ["sam@example.invalid", "jo@example.invalid"]
    let reply = try await store.imapSend(
      segments: [["text": head + body]], recipients: recipients, connection: id,
      address: "alex@example.invalid", generation: generation)
    #expect(reply["accepted"] as? Bool == true)
    #expect(
      smtp.submissions()
        == [
          ControlledSmtp.Submission(
            account: outgoing, password: "smtp-password", from: "alex@example.invalid",
            to: recipients,
            message: Data((head + body).utf8))
        ])
    // Malformed envelopes and work from another generation reach no server.
    for refused in [
      [], ["sam@example.invalid\r\nRCPT TO:<x@example.invalid>"], ["<sam@example.invalid>"],
      ["sam@example.invalid\n"], ["sam@example.invalid,jo@example.invalid"],
      ["\"sam\"@example.invalid"], ["sam\u{7}@example.invalid"], ["sam@jo@example.invalid"],
      ["sam..lee@example.invalid"], ["sam@.example.invalid"], ["žofie@example.invalid"],
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.imapSend(
          segments: [["text": head + body]], recipients: refused, connection: id,
          address: "alex@example.invalid", generation: generation)
      }
    }
    // The envelope sender is held to the same check.
    for sender in ["alex@example.invalid\n", "alex@example.invalid>", "alex;sam@example.invalid"] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.imapSend(
          segments: [["text": head + body]], recipients: recipients, connection: id,
          address: sender, generation: generation)
      }
    }
    #expect(smtp.submissions().count == 1)
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try await store.imapSend(
        segments: [["text": head + body]], recipients: recipients, connection: id,
        address: "alex@example.invalid", generation: UUID().uuidString)
    }
    smtp.failure = PrivateInboxError.deliveryUnknown
    await #expect(throws: PrivateInboxError.deliveryUnknown) {
      _ = try await store.imapSend(
        segments: [["text": head + body]], recipients: recipients, connection: id,
        address: "alex@example.invalid", generation: generation)
    }
    smtp.failure = nil
    #expect(smtp.submissions().count == 1)

    // A session appends the Sent copy TypeScript composed, and a Message-ID search finds it.
    let session = try #require(
      try await store.imapOpen(
        connection: id, address: "alex@example.invalid", generation: generation)["session"]
        as? String)
    let opened = try #require(imap.sessions().last)
    func copies() async throws -> Double? {
      try await store.imapSearch(
        connection: id, address: "alex@example.invalid", generation: generation, session: session,
        folder: "Sent", for: .messageId("m1.sentcopy1@example.invalid"), newest: 1)["total"]
        as? Double
    }
    #expect(try await copies() == 0)
    _ = try await store.imapAppend(
      connection: id, address: "alex@example.invalid", generation: generation, session: session,
      folder: "Sent", segments: [["text": head + body]])
    #expect(opened.appended() == [Data((head + body).utf8)])
    #expect(try await copies() == 1)
    #expect(imap.requests().allSatisfy { $0.1 == "app-password" })
    // Filing and submission are provider writes: no server access without a current device proof.
    proofAvailable = false
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.imapAppend(
        connection: id, address: "alex@example.invalid", generation: generation, session: session,
        folder: "Sent", segments: [["text": head + body]])
    }
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.imapSend(
        segments: [["text": head + body]], recipients: recipients, connection: id,
        address: "alex@example.invalid", generation: generation)
    }
    proofAvailable = true
    // A Draft sync can learn that this device was removed while the mail server connects.
    smtp.beforeSend = { store.rememberRemoval(of: "synthetic-device") }
    await #expect(throws: SmtpFailure.offline) {
      _ = try await store.imapSend(
        segments: [["text": head + body]], recipients: recipients, connection: id,
        address: "alex@example.invalid", generation: generation)
    }
    smtp.beforeSend = nil
    revoked = true
    // A purge that fails is reported as itself, and the account stays for the next attempt.
    store.stopErrorReporting = { throw PrivateInboxError.locked }
    await #expect(throws: PrivateInboxError.locked) {
      _ = try await store.imapAppend(
        connection: id, address: "alex@example.invalid", generation: generation, session: session,
        folder: "Sent", segments: [["text": head + body]])
    }
    await #expect(throws: PrivateInboxError.locked) {
      _ = try await store.imapSend(
        segments: [["text": head + body]], recipients: recipients, connection: id,
        address: "alex@example.invalid", generation: generation)
    }
    #expect(try store.load() != nil)
    store.stopErrorReporting = {}
    await #expect(throws: RegistrationError.revoked) {
      _ = try await store.imapAppend(
        connection: id, address: "alex@example.invalid", generation: generation, session: session,
        folder: "Sent", segments: [["text": head + body]])
    }
    #expect(opened.appended().count == 1)
    #expect(smtp.submissions().count == 1)
    #expect(try store.load() == nil)
  }

  // The unchanged SwiftMail SMTP client over verified implicit TLS and STARTTLS: a server that
  // offers no STARTTLS is left before any password, and each submission outcome keeps its meaning.
  // Sent copies are searched and appended through the real IMAP engine.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["UNWIRED_SMTP_TLS_TEST_PORTS"] != nil))
  func swiftMailSubmitsOverVerifiedTLSAndFilesSentCopies() async throws {
    let ports = try hostedSmtpPorts()
    let provider = SwiftMailSmtp()
    let message = Data(
      "From: alex@example.invalid\r\nTo: sam@example.invalid\r\nSubject: Controlled SMTP\r\n\r\nBody\r\n"
        .utf8)
    func send(_ smtp: SmtpAccount) async throws {
      try await provider.send(
        smtp, password: "synthetic-password", from: "alex@example.invalid",
        to: ["sam@example.invalid", "jo@example.invalid"], message: message)
    }
    try await provider.verify(
      endpoint(ports[0], startTLS: false, "synthetic"), password: "synthetic-password")
    try await send(endpoint(ports[0], startTLS: false, "synthetic"))
    try await send(endpoint(ports[1], startTLS: true, "synthetic"))
    await #expect(throws: SmtpFailure.insecure) {
      try await send(endpoint(ports[2], startTLS: true, "synthetic"))
    }
    await #expect(throws: SmtpFailure.authentication) {
      try await provider.verify(
        endpoint(ports[0], startTLS: false, "refused"), password: "synthetic-password")
    }
    // The server would refuse this login, so none was sent once the message may not go.
    await #expect(throws: SmtpFailure.offline) {
      try await GmailTransport.$submissionAllowed.withValue({ false }) {
        try await send(endpoint(ports[0], startTLS: false, "refused"))
      }
    }
    await #expect(throws: SmtpFailure.offline) {
      try await send(endpoint(ports[0], startTLS: false, "busy"))
    }
    await #expect(throws: SmtpFailure.rejected) {
      try await send(endpoint(ports[0], startTLS: false, "reject"))
    }
    await #expect(throws: PrivateInboxError.deliveryUnknown) {
      try await send(endpoint(ports[1], startTLS: true, "drop"))
    }

    // Lost replies before message content remain safe; any content-phase interruption is unknown.
    for phase in ["drop-mail", "drop-rcpt", "drop-data"] {
      await #expect(throws: SmtpFailure.offline) {
        try await send(endpoint(ports[0], startTLS: false, phase))
      }
    }
    await #expect(throws: PrivateInboxError.deliveryUnknown) {
      try await send(endpoint(ports[0], startTLS: false, "drop-body"))
    }
    // One accepted recipient plus one refused recipient must never submit partial delivery.
    await #expect(throws: SmtpFailure.rejected) {
      try await send(endpoint(ports[0], startTLS: false, "reject-recipient"))
    }
    // SwiftMail refuses a longer name before the dialogue, and would each time.
    #expect(DraftAccess.carries(String(repeating: "a", count: 64) + "@example.invalid"))
    #expect(!DraftAccess.carries(String(repeating: "a", count: 65) + "@example.invalid"))

    let imapPort = try #require(
      Int(ProcessInfo.processInfo.environment["UNWIRED_IMAP_TLS_TEST_PORT"] ?? ""))
    let imap = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(imapPort),"username":"synthetic"}"#.utf8))
    let copy = Data(
      ("From: alex@example.invalid\r\nBcc: jo@example.invalid\r\n"
        + "Message-ID: <m1.sentcopy1@example.invalid>\r\n"
        + "Content-Type: multipart/mixed; boundary=\"=_sentcopy1\"\r\n\r\n--=_sentcopy1--\r\n").utf8
    )
    // A session's Message-ID search finds no copy, the append stores one, and the search finds it.
    let sent = ImapSearchCriterion.messageId("m1.sentcopy1@example.invalid")
    let session = try await hostedImap.open(imap, password: hostedImapPassword)
    do {
      #expect(try await session.search("Sent", for: sent, newest: 1).total == 0)
      _ = try await session.append("Sent", message: copy, flags: [.seen], date: nil)
      #expect(try await session.search("Sent", for: sent, newest: 1).total == 1)
      await session.close()
    } catch {
      await session.close()
      throw error
    }
  }

  // A certificate valid for the host but from no trusted root ends the connection before the
  // password, over implicit TLS and after STARTTLS. The runner checks that both servers were
  // reached and received no AUTH.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["UNWIRED_SMTP_TLS_TEST_PORTS"] != nil))
  func swiftMailRefusesUntrustedSmtpCertificatesBeforeThePassword() async throws {
    let ports = try hostedSmtpPorts()
    for (port, startTLS) in [(ports[3], false), (ports[4], true)] {
      await #expect(throws: SmtpFailure.insecure) {
        try await SwiftMailSmtp().verify(
          endpoint(port, startTLS: startTLS, "synthetic"), password: "synthetic-password")
      }
    }
  }
}

// The hosted SMTP fixture's ports, in order: implicit TLS, STARTTLS and no STARTTLS, then implicit
// TLS and STARTTLS with an untrusted certificate.
private func hostedSmtpPorts() throws -> [Int] {
  let ports = try #require(ProcessInfo.processInfo.environment["UNWIRED_SMTP_TLS_TEST_PORTS"])
    .split(separator: ",").compactMap { Int($0) }
  try #require(ports.count == 5)
  return ports
}

private func endpoint(_ port: Int, startTLS: Bool, _ user: String) throws -> SmtpAccount {
  try JSONDecoder().decode(
    SmtpAccount.self,
    from: Data(
      #"{"host":"localhost","port":\#(port),"startTLS":\#(startTLS),"username":"\#(user)"}"#
        .utf8))
}
