import MailDomain
import MailEngine

/// The entry that confirms an account's first Recovery Key with its last four characters.
public struct RecoveryKeyConfirmation {
  /// Names the catalog text under `recoveryKeyConfirmation`.
  public enum Failure: String { case mismatch, failed }

  public private(set) var failure: Failure?
  public private(set) var sending = false
  public var entry = ""
  public var ready: Bool { !sending && !entry.isEmpty }

  public init() {}

  /// Nil while an earlier entry is checked, or without an entry.
  public mutating func command() -> SessionCoordinator.SyncCommand? {
    guard ready else { return nil }
    sending = true
    failure = nil
    return .confirmBackup(entry)
  }

  /// Nil once the key is confirmed. Cancelling says nothing.
  public mutating func finish(_ error: (any Error)?) {
    sending = false
    failure =
      switch error {
      case nil, SessionFailure.cancelled?: nil
      case SyncFailure.rejected?: .mismatch
      default: .failed
      }
  }
}
