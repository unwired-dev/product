import Foundation
import MailDomain
import Synchronization

/// How long each connection waits after Gmail's usage limit. The account's runtime keeps it, so a
/// worker that replaces another still waits until the time Gmail named.
public final class GmailWaits: Sendable {
  struct Wait {
    // Only a time named by Gmail blocks a manual retry. A local delay is
    // private to automatic work and must never be shown as Gmail's deadline.
    var pause: (until: Int64?, retryAt: Int64, id: UUID)?
    var delay: Int64 = 0
    // Kept in memory only, for the status text.
    var limits = (day: Date.distantPast, count: 0)
  }
  private struct Key: Hashable {
    let account: MailboxScope.Account
    let connection: MailboxScope.Connection
  }
  private let waits = Mutex([Key: Wait]())

  public init() {}

  // A worker can finish a request after another replaced it, so each change is one step.
  private func update<Value: Sendable>(
    _ scope: MailboxScope, _ change: (inout sending Wait) -> sending Value
  ) -> Value {
    waits.withLock {
      change(&$0[Key(account: scope.account, connection: scope.connection), default: Wait()])
    }
  }

  subscript(scope: MailboxScope) -> Wait {
    waits.withLock { $0[Key(account: scope.account, connection: scope.connection)] ?? Wait() }
  }

  /// Starts or extends the wait. A later time that Gmail named before stays.
  func pause(_ scope: MailboxScope, until: Int64?, at time: Int64) {
    let named = until.flatMap { $0 > time ? $0 : nil }
    update(scope) { wait in
      if let current = wait.pause?.until, current > time, current >= (named ?? time) { return }
      wait.delay = min(1_800_000, max(60_000, wait.delay * 2))
      wait.pause = (named, named ?? (time + wait.delay), UUID())
      let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: Double(time) / 1000))
      wait.limits = (day, wait.limits.day == day ? wait.limits.count + 1 : 1)
    }
  }

  /// Only the wait that admitted a request can be cleared by its result.
  func end(_ scope: MailboxScope, _ id: UUID?) {
    update(scope) { if $0.pause?.id == id { $0.pause = nil } }
  }

  /// The next limit starts the sequence of growing delays again.
  func settle(_ scope: MailboxScope) {
    update(scope) { if $0.pause == nil { $0.delay = 0 } }
  }

  /// Ends the waits of connections that were removed or need authorization again.
  public func keep(_ scopes: [MailboxScope]) {
    let kept = Set(scopes.map { Key(account: $0.account, connection: $0.connection) })
    waits.withLock { waits in waits = waits.filter { kept.contains($0.key) } }
  }

  /// Whether any connection waits, for a time that Gmail named or a local delay.
  public func paused(in account: MailboxScope.Account) -> Bool {
    let now = Int64(Date.now.timeIntervalSince1970 * 1000)
    return waits.withLock { waits in
      waits.contains { $0.key.account == account && ($0.value.pause?.retryAt ?? 0) > now }
    }
  }

  /// The connections that nothing may ask Gmail about before the time it named.
  public func connections(in account: MailboxScope.Account) -> Set<MailboxScope.Connection.ID> {
    let now = Int64(Date.now.timeIntervalSince1970 * 1000)
    return waits.withLock { waits in
      Set(
        waits.filter { $0.key.account == account && ($0.value.pause?.until ?? 0) > now }
          .map(\.key.connection.id))
    }
  }
}
