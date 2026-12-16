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

  public let segments: [Segment]
  public let size: Int
  public let threadId: String?

  package init(segments: [Segment], size: Int, threadId: String?) {
    self.segments = segments
    self.size = size
    self.threadId = threadId
  }
}

public struct DeliveryMailbox: Equatable, Sendable {
  public let connection, address, epoch, generation: String
  public let access: SessionMailbox.Access

  package init(connection: String, address: String, epoch: String, generation: String, access: SessionMailbox.Access) {
    self.connection = connection
    self.address = address
    self.epoch = epoch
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
  func gmail(_ connection: String) throws -> DeliveryMailbox?
  func verify(_ mailbox: DeliveryMailbox) async throws
  func claim(_ id: String, from mailbox: DeliveryMailbox) async throws -> Bool
  func submit(_ message: FrozenMessage, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool) async -> Submission
  func sent(_ mailbox: DeliveryMailbox, message: String?) async throws -> GmailReply
}

public enum DeliveryFailure: String, Error, Codable, Sendable {
  case offline, locked, claimed, authorization, mailbox, assets, refused
  case rateLimited = "rate-limited"
  case tooLarge = "too-large"
}
