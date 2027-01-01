// The same literal ASCII and verified asset references used by OutboxEntrySchema.
// A retry reads these segments, never the editor or a new rendering of the Draft.
public struct FrozenMessage: Codable, Equatable, Sendable {
  public struct Segment: Codable, Equatable, Sendable {
    public struct Asset: Codable, Equatable, Sendable {
      public let id, digest: String
    }
    public let text: String?
    public let asset: Asset?

    package init(_ text: String) {
      self.text = text
      asset = nil
    }

    package init(id: String, digest: String) {
      text = nil
      asset = Asset(id: id, digest: digest)
    }
  }

  package static let graphMessageLimit = 3_000_000

  public let segments: [Segment]
  public let size: Int
  public let threadId: ProviderThread.ID?

  package init(segments: [Segment], size: Int, threadId: ProviderThread.ID?) {
    self.segments = segments
    self.size = size
    self.threadId = threadId
  }
}

// Descriptors only. Graph attaches verified bytes inside the vault.
public struct GraphDraftFile: Sendable {
  package let id, digest, name, type: String
  package let contentId: String?

  package init(id: String, digest: String, name: String, type: String, contentId: String?) {
    self.id = id
    self.digest = digest
    self.name = name
    self.type = type
    self.contentId = contentId
  }
}

public struct DeliveryMailbox: Equatable, Sendable {
  public let connection: MailboxScope.Connection.ID
  public let address, epoch, generation: String
  /// `SessionMailbox.epoch`, by which a confirmed removal names the mailbox.
  public let firstEpoch: String
  public let provider: DeliveryProvider
  public let access: SessionMailbox.Access

  package init(
    connection: MailboxScope.Connection.ID, address: String, epoch: String,
    firstEpoch: String? = nil, generation: String, provider: DeliveryProvider,
    access: SessionMailbox.Access
  ) {
    self.provider = provider
    self.connection = connection
    self.address = address
    self.epoch = epoch
    self.firstEpoch = firstEpoch ?? epoch
    self.generation = generation
    self.access = access
  }
}

public enum Submission: Sendable {
  case response(GmailReply)
  case unavailable, authorization, assets, tooLarge, unknown
}

// Scoped to the same account and originating device as the encrypted Draft document.
// No Scheduled Send credentials, transferable claims or provider schedules here.
@MainActor public protocol DeliveryOperations: DraftOperations {
  var isCurrent: Bool { get }
  /// The Mail Profile a connection is assigned to, also while it is quarantined.
  func assignment(_ connection: MailboxScope.Connection.ID) throws -> String
  func receivingAddress(_ scope: MailboxScope) throws -> String
  func sender(_ connection: MailboxScope.Connection.ID) throws -> DeliveryMailbox?
  func aliases(_ mailbox: DeliveryMailbox) async throws -> [String]
  func rememberAliases(_ current: [String], for mailbox: DeliveryMailbox) async throws -> [String]
  func verify(_ mailbox: DeliveryMailbox) async throws
  func claim(_ id: Draft.ID, from mailbox: DeliveryMailbox) async throws -> Bool
  func prepare(
    _ message: FrozenMessage, messageId: String, files: [GraphDraftFile],
    from mailbox: DeliveryMailbox
  ) async -> Submission
  func discard(_ messageId: String, from mailbox: DeliveryMailbox) async throws -> Bool
  func submit(
    _ message: FrozenMessage, prepared: String?, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission
  func graphSent(_ mailbox: DeliveryMailbox, url: String) async throws -> GmailReply
  func sent(_ mailbox: DeliveryMailbox, message: String?) async throws -> GmailReply
}

public enum DeliveryFailure: String, Error, Codable, Sendable {
  case offline, locked, claimed, authorization, mailbox, assets, refused
  case rateLimited = "rate-limited"
  case sentFolder = "sent-folder"
  case tooLarge = "too-large"
}

// An IMAP password is never an OAuth consent route.
public enum DeliveryProvider: String, Sendable {
  case gmail, imap
  case microsoft = "microsoft-graph"
}

@MainActor public protocol SMTPDelivery: DeliveryOperations {
  func smtp(
    _ message: FrozenMessage, recipients: [String], from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission
  /// Whether SMTP can carry this address. One that it cannot never reaches the server.
  func carries(_ address: String) -> Bool
  func imap(_ mailbox: DeliveryMailbox) throws -> any IMAPTransport
  func append(
    _ message: FrozenMessage, folder: String, session: IMAPSession.ID,
    from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool) async throws
}
