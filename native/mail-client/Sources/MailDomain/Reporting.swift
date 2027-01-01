import MessageDocument

public enum DeletionPhase: String, Sendable {
  case idle, pending, offline, failed, complete, missing

  public var outstanding: Bool { self == .pending || self == .offline || self == .failed }
}

/// A failure worth reporting. Offline, cancelled, locked and replaced stores are expected.
public enum ReportedFailure: Sendable {
  case operation, sync

  // Adapters also map an unreachable provider to unavailable. Classify only local work here.
  public init?(_ error: any Error) {
    switch error {
    case SessionFailure.unavailable, MailboxFailure.unavailable, DraftFailure.unavailable,
      DraftFailure.invalid, DocumentFailure.invalid:
      self = .operation
    case SyncFailure.rejected: self = .sync
    default: return nil
    }
  }
}

public typealias ReportingState = (enabled: Bool, generation: Int, deletion: DeletionPhase)

@MainActor public protocol ReportingOperations {
  func state() throws -> ReportingState
  func record(_ failure: ReportedFailure)
  func consent(_ enabled: Bool, generation: Int, renew: Bool) throws
  /// Refuses an installation whose generation is another one.
  func beginDeletion(generation: Int) throws
  func delete(generation: Int) async throws
  func collect(generation: Int, limit: Int) throws -> Bool
  func enable(generation: Int) async throws
  func capture(generation: Int) async throws -> (more: Bool, retry: Int?)
}
