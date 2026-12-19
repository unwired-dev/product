public enum AliasOutcome: Sendable, Equatable {
  case verified, mismatch
  /// The code is too old, canceled or replaced by a newer one.
  case expired
  /// Too many wrong codes. This code no longer works.
  case exhausted
}

/// One message sent from a proposed alias to itself, and the code that device put in it.
@MainActor public protocol AliasCode {
  /// Saves the alias if the code matches. After a failure the same code can finish the save.
  func verify(_ code: String) async throws -> AliasOutcome
  func cancel()
}

@MainActor public protocol AliasVerifying {
  func send(to alias: String, in scope: MailboxScope) async throws -> any AliasCode
  /// Renews an expired Product Sign-In, which sending and saving both require.
  func renewSignIn() async throws
}
