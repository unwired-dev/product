import MailDomain
import MailEngine
import Observation

/// This installation's error reporting choice, shared by Welcome and every Settings window.
@MainActor @Observable public final class ReportingSettings {
  public let policy: ReportingPolicy
  /// Nil while the saved choice cannot be read.
  public private(set) var state: ReportingState?
  /// The last choice was not saved. `state` holds the one that still applies.
  public private(set) var refused = false
  /// A deletion request is on its way.
  public private(set) var checking = false

  public init(_ policy: ReportingPolicy) { self.policy = policy }

  public func refresh() {
    refused = false
    state = try? policy.state()
  }

  public func setEnabled(_ enabled: Bool) {
    guard let state else { return }
    try? policy.setEnabled(enabled, observed: state)
    refresh()
    refused = self.state.map { $0.enabled != enabled } ?? false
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
