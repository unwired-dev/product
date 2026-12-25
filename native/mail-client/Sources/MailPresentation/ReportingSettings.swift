import MailDomain
import MailEngine
import Observation

/// This installation's error reporting choice, shared by Welcome and every Settings window.
@MainActor @Observable public final class ReportingSettings {
  public let policy: ReportingPolicy
  /// Nil while the saved choice cannot be read.
  public private(set) var state: ReportingState?
  /// A deletion request is on its way.
  public private(set) var checking = false

  public init(_ policy: ReportingPolicy) { self.policy = policy }

  public func refresh() { state = try? policy.state() }

  public func setEnabled(_ enabled: Bool) {
    guard let state else { return }
    // A refused change shows the choice that is still saved.
    try? policy.setEnabled(enabled, observed: state)
    refresh()
  }

  /// `observed` is the state that the person was asked about.
  public func deleteReports(observed: ReportingState) async {
    do { try policy.requestDeletion(observed: observed) } catch { return refresh() }
    await flush()
  }

  /// Sends the outstanding deletion or the waiting reports.
  public func flush() async {
    refresh()
    guard !checking else { return }
    let deleting = state?.deletion.outstanding == true
    if deleting { checking = true }
    defer {
      if deleting { checking = false }
      refresh()
    }
    try? await policy.flush()
  }
}
