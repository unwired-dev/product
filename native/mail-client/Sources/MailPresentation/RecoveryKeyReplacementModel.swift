import MailDomain
import MailEngine
import Observation

/// The new Recovery Key on the account page, from preparation until it is confirmed or dropped.
@Observable public final class RecoveryKeyReplacementModel {
  public struct Key: Equatable {
    public let key: String
    /// The stored revision this key may replace, or nil if its request was already sent.
    let revision: Double?
    /// The request got no definite answer, so either key may be the current one.
    public let unconfirmed: Bool
    public internal(set) var mismatch = false
  }

  public enum Outcome: Equatable {
    /// The key stays on screen. The notice is a catalog key to announce.
    case kept(notice: String?)
    case failed, cancelled
  }

  public private(set) var shown: Key? {
    didSet { if shown?.key != oldValue?.key { entry = "" } }
  }
  public var entry = ""
  public private(set) var replaced = false
  private var prepared: Key?
  // The person can leave the page before the answer arrives.
  private var sent: Key?

  public init() {}

  /// Prepares a key when none is shown, otherwise sends the shown one if the entry confirms it.
  public func command() -> SessionCoordinator.SyncCommand {
    replaced = false
    shown?.mismatch = false
    prepared = nil
    sent = shown
    guard let shown else {
      return .prepareRecoveryKey { [weak self] in self?.prepare($0, revision: $1) }
    }
    return .replaceRecoveryKey(
      shown.key, confirmedBy: entry, preparedAt: shown.unconfirmed ? nil : shown.revision)
  }

  public func prepare(_ key: String, revision: Double?) {
    prepared = Key(key: key, revision: revision, unconfirmed: revision == nil)
  }

  public func succeed(visible: Bool) {
    replaced = sent != nil
    shown = visible ? prepared : nil
    prepared = nil
  }

  /// `awaiting` is whether the shown key was sent and is unanswered, or nil if that is unreadable.
  public func fail(_ error: any Error, awaiting: Bool?, removalPrepared: Bool) -> Outcome {
    guard let sent else {
      if case SessionFailure.cancelled = error { return .cancelled }
      return .failed
    }
    // A prepared removal refuses the command before anything is sent.
    if case SessionFailure.backupRequired = error { return .failed }
    if case SyncFailure.rejected = error { return keep(sent, mismatch: true) }
    // A failed read may hide a sent key, unless a prepared removal is what blocks it.
    if awaiting ?? !removalPrepared { return keep(sent, mismatch: false) }
    if case SessionFailure.cancelled = error { return .cancelled }
    // Another key is current or pending, so this one must not be kept.
    if case SyncFailure.changed = error { shown = nil }
    return .failed
  }

  public func dismiss() { shown = nil }

  public func reset() {
    shown = nil
    replaced = false
  }

  private func keep(_ sent: Key, mismatch: Bool) -> Outcome {
    shown = Key(
      key: sent.key, revision: sent.revision, unconfirmed: sent.unconfirmed || !mismatch,
      mismatch: mismatch)
    if mismatch { return .kept(notice: "revocation.mismatch") }
    // The unconfirmed notice announces itself only when it first appears.
    return .kept(notice: sent.unconfirmed ? "recoveryKeyReplacement.unconfirmed" : nil)
  }
}
