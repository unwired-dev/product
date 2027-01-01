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
  /// Reads without asking the backend whether this device was removed, so it learns of no activity.
  func readLocally() async throws(MailboxFailure) -> MailboxDocument
  func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
}

extension MailboxStore {
  // Only the app's own store asks the backend.
  public func readLocally() async throws(MailboxFailure) -> MailboxDocument { try await read() }
}

/// A mailbox that tells at once when any of its operations finds that this device has no access.
public protocol AccessLossSource: Sendable {
  func onAccessLost(_ observer: @escaping @Sendable () -> Void)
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
  case profile, labels, search(String, pageToken: String?)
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

extension GmailReply {
  // Match mailbox-read.ts. An arbitrary mention of a quota in an error is not a usage limit.
  package var gmailLimit: MailboxFailure? {
    guard status == 429 || status == 403 else { return nil }
    struct Response: Decodable {
      struct Failure: Decodable {
        struct Item: Decodable { let reason: String }
        let errors: [Item]?
        let message: String?
      }
      let error: Failure
    }
    let failure = try? JSONDecoder().decode(Response.self, from: Data(body.utf8)).error
    if status == 403 {
      guard let errors = failure?.errors, !errors.isEmpty,
        errors.allSatisfy({
          ["dailyLimitExceeded", "rateLimitExceeded", "userRateLimitExceeded"].contains($0.reason)
        })
      else { return nil }
    }
    let instant = failure?.message?.firstMatch(
      of: #/Retry after (\d{4}-\d{2}-\d{2}T\S+?(?:Z|[+-]\d{2}:\d{2}))/#)?.1
    let date = instant.flatMap { try? Date.ISO8601FormatStyle().parse(String($0)) }
    return .gmailLimit(until: date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) })
  }
}

public protocol GmailTransport: Sendable {
  var scope: MailboxScope { get }
  func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply
}
