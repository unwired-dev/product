import MailDomain

/// The reporting choice of one synthetic installation. `sample` is `on` or a deletion phase.
@MainActor public final class ScenarioReporting: ReportingOperations {
  private var current: ReportingState
  /// What a deletion request answers.
  private let answer: DeletionPhase

  public init(_ sample: String?) {
    let phase = sample.flatMap(DeletionPhase.init) ?? .idle
    current = (sample == "on", 0, phase)
    answer = phase.outstanding ? phase : .complete
  }

  public func state() -> ReportingState { current }
  public func record(_ failure: ReportedFailure) {}
  public func consent(_ enabled: Bool, generation: Int, renew: Bool) {
    current = (enabled, current.generation + 1, enabled ? .idle : current.deletion)
  }
  public func beginDeletion(generation: Int) { current = (false, current.generation + 1, .pending) }
  public func delete(generation: Int) async throws {
    try await Task.sleep(for: .seconds(1))
    current.deletion = answer
  }
  public func collect(generation: Int, limit: Int) -> Bool { false }
  public func enable(generation: Int) {}
  public func capture(generation: Int) -> (more: Bool, retry: Int?) { (false, nil) }
}
