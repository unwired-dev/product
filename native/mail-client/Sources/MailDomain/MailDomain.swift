import Foundation

// Each capability belongs to a single registration and connection incarnation.
public struct MailboxScope: Sendable, Hashable {
  public struct Account: Sendable, Hashable { public let id: String }
  public struct Connection: Sendable, Hashable {
    public typealias ID = Identifier<Connection>
    public let id: ID
    public let epoch: String?
  }

  public let account: Account
  public let connection: Connection
  public let generation: String
  public let profile: String?

  public init(
    account: String, connection: Connection.ID, epoch: String?, generation: String,
    profile: String? = nil
  ) {
    self.profile = profile
    self.account = Account(id: account)
    self.connection = Connection(id: connection, epoch: epoch)
    self.generation = generation
  }
}

// Revision numbers repeat across mailboxes and after recreation.
public struct MailboxRevision: Sendable, Equatable {
  public let scope: MailboxScope
  public let number: Int

  public init(scope: MailboxScope, number: Int) {
    self.scope = scope
    self.number = number
  }
}

public struct MailboxDocument: Sendable {
  public let revision: MailboxRevision
  public let document: String?
  public let cacheOnly: Bool

  public init(revision: MailboxRevision, document: String?, cacheOnly: Bool) {
    self.revision = revision
    self.document = document
    self.cacheOnly = cacheOnly
  }
}

public enum MailboxFailure: Error, Equatable {
  case gmailLimit(until: Int64?)
  case locked, conflict, invalidated, unavailable, cancelled, authorizationRequired, deviceRevoked
}

public protocol MailboxStore: Sendable {
  var scope: MailboxScope { get }
  func read() async throws(MailboxFailure) -> MailboxDocument
  func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
}

public struct GmailMessageID: Sendable, Equatable {
  public let scope: MailboxScope
  public let id: String
  // A row is fetched by message ID before its Thread is known.
  public let threadId: ProviderThread.ID?

  public init(scope: MailboxScope, id: String, threadId: ProviderThread.ID?) {
    self.scope = scope
    self.id = id
    self.threadId = threadId
  }
}

public protocol GmailHistoryStore: MailboxStore {
  func segment(_ name: String) async throws(MailboxFailure) -> String
  func commit(
    document: String, expectedRevision: MailboxRevision,
    segments: [String: String], keep: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision
}

public enum GmailRequest: Sendable {
  case profile, labels, search(String)
  case history(after: String)
  case list(label: String?, pageToken: String?)
  case metadata(GmailMessageID)
  case body(GmailMessageID, part: String?)
  case modify(GmailMessageID, add: [String], remove: [String])
  // A message moved from another connection, byte for byte, with the labels it arrives under.
  // The bytes are never stored or logged.
  case importMessage(Data, labels: [String])
}

public struct GmailReply: Sendable {
  public let status: Int
  public let body: String

  public init(status: Int, body: String) {
    self.status = status
    self.body = body
  }
}

public protocol GmailTransport: Sendable {
  var scope: MailboxScope { get }
  func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply
}
