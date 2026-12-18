import MailDomain
import PrivateInbox

@MainActor public struct AppleReporting: ReportingOperations {
  private let vault: ReportingVault

  public init(_ vault: ReportingVault = ReportingVault()) { self.vault = vault }

  public func state() throws -> ReportingState {
    let state = try vault.state()
    guard let phase = DeletionPhase(rawValue: state.deletion) else {
      throw SessionFailure.unavailable
    }
    return (state.enabled, state.generation, phase)
  }

  public func record(_ failure: MailDomain.ReportedFailure) {
    switch failure {
    case .operation: vault.record(.operation)
    case .sync: vault.record(.sync)
    }
  }

  public func consent(_ enabled: Bool, generation: Int, renew: Bool) throws {
    try vault.consent(enabled, generation: generation, renew: renew)
  }

  public func beginDeletion(generation: Int) throws {
    try vault.beginDeletion(generation: generation)
  }
  public func delete(generation: Int) async throws {
    try await vault.delete(generation: generation)
  }
  public func collect(generation: Int, limit: Int) throws -> Bool {
    try vault.collect(generation: generation, limit: limit)
  }
  public func enable(generation: Int) async throws {
    try await vault.enable(generation: generation)
  }
  public func capture(generation: Int) async throws -> (more: Bool, retry: Int?) {
    try await vault.capture(generation: generation)
  }
}
