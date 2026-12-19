import MailDomain

/// Sends nothing. "000000" is an expired code, "305817" matches and any other code is wrong.
/// An address at offline.example cannot be sent to.
@MainActor public final class ScenarioAliases: AliasVerifying {
  public init() {}

  private final class Code: AliasCode {
    private var attempts = 0
    func verify(_ code: String) async throws -> AliasOutcome {
      if code == "305817" { return .verified }
      if code == "000000" { return .expired }
      attempts += 1
      return attempts < 5 ? .mismatch : .exhausted
    }
    func cancel() {}
  }

  public func send(to alias: String, in scope: MailboxScope) async throws -> any AliasCode {
    // Long enough to see the sending state.
    try await Task.sleep(for: .seconds(3))
    if alias.hasSuffix("@offline.example") { throw SessionFailure.offline }
    return Code()
  }
  public func renewSignIn() async throws {}
}
