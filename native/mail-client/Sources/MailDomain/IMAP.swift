import Foundation

public struct IMAPSetup: Sendable, Equatable {
  public let address, host, username, smtpHost, smtpUsername: String
  public let port, smtpPort: Int
  public let startTLS: Bool

  public init(
    address: String, host: String, port: Int, username: String,
    smtpHost: String, smtpPort: Int, startTLS: Bool, smtpUsername: String
  ) {
    self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    self.host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    self.port = port
    let incoming = username.trimmingCharacters(in: .whitespacesAndNewlines)
    self.username = incoming.isEmpty ? self.address : incoming
    self.smtpHost = smtpHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    self.smtpPort = smtpPort
    self.startTLS = startTLS
    let outgoing = smtpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    self.smtpUsername = outgoing.isEmpty ? self.username : outgoing
  }
}

/// A saved IMAP mailbox whose password can be entered again. Its servers stay as they are: a
/// mailbox that was replaced meanwhile, or has other servers, is no longer equal to it.
public struct IMAPRepair: Sendable, Equatable, Identifiable {
  public let id: MailboxScope.Connection.ID
  public let epoch: String?
  public let profile: String
  public let setup: IMAPSetup
  /// SMTP signs in with a password of its own.
  public let separateSMTPPassword: Bool

  public init(
    id: MailboxScope.Connection.ID, epoch: String? = nil, profile: String, setup: IMAPSetup,
    separateSMTPPassword: Bool
  ) {
    self.id = id
    self.epoch = epoch
    self.profile = profile
    self.setup = setup
    self.separateSMTPPassword = separateSMTPPassword
  }
}

/// Only endpoints are visible to the engine. The form hands its transient
/// passwords directly to the adapter that will verify the reviewed endpoints.
public struct IMAPLogin {
  package let setup: IMAPSetup
  /// The connected mailbox that gets a new password, or nil for a new mailbox.
  package let repairs: MailboxScope.Connection.ID?
  package let connect:
    @MainActor (any SessionOperations, MailboxScope.Account, String) async throws -> Void

  package init(
    _ setup: IMAPSetup, repairs: MailboxScope.Connection.ID? = nil,
    connect:
      @escaping @MainActor (any SessionOperations, MailboxScope.Account, String) async throws ->
      Void
  ) {
    self.setup = setup
    self.repairs = repairs
    self.connect = connect
  }
}

// Requests are scoped to one registered mailbox. Only the vault sees the credentials.
public enum IMAPRequest: Sendable {
  case open, capabilities, list
  case examine(String), select(String)
  case newest(count: Int, total: Int), from(UInt32), envelopes([UInt32]), flags([UInt32])
  // The newest matches, of those with a lower UID than `below`.
  case search(String, text: String, fields: [(key: String, value: String)], below: UInt32?)
  case sent(String, messageID: String, newest: Int = 2)
  case idle(String, seconds: Int)
  case mark(UInt32, flag: Flag, set: Bool)
  case move(UInt32, to: String, intent: String), copy(UInt32, to: String, intent: String), expunge(
    UInt32)
  case receipt(String)
  case history(String, above: UInt32, below: UInt32?, known: [UInt32])
  // A message moved from another connection, byte for byte. The bytes are never stored or logged.
  case append(String, message: Data, flags: [Flag], date: Date?)

  public enum Flag: String, Sendable { case seen, flagged, deleted }
}

public protocol IMAPTransport: MailboxStore {
  var isIMAP: Bool { get }
  var imapChoices: [String: String] { get }
  // `open`, `history` and `receipt` run outside a session.
  func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data
  func closeIMAP(_ session: IMAPSession.ID) async
}

public enum IMAPFailure: Error { case missingFolder, rejected }

public protocol IMAPBodyStore: IMAPTransport {
  func source() async throws -> any MessageSource
}
