public enum DeletionPhase: String, Sendable {
  case idle, pending, offline, failed, complete, missing

  public var outstanding: Bool { self == .pending || self == .offline || self == .failed }
}

public typealias ReportingState = (enabled: Bool, generation: Int, deletion: DeletionPhase)

@MainActor public protocol ReportingOperations {
  func state() throws -> ReportingState
  func consent(_ enabled: Bool, generation: Int, renew: Bool) throws
  func beginDeletion(generation: Int) throws
  func delete(generation: Int) async throws
  func collect(generation: Int, limit: Int) throws -> Bool
  func enable(generation: Int) async throws
  func capture(generation: Int) async throws -> (more: Bool, retry: Int?)
}
