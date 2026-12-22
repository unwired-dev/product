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

  subscript(scope: MailboxScope) -> Wait {
    get {
      waits.withLock { $0[Key(account: scope.account, connection: scope.connection)] ?? Wait() }
    }
    set {
      waits.withLock { $0[Key(account: scope.account, connection: scope.connection)] = newValue }
    }
  }

  /// Ends the waits of connections that were removed or need authorization again.
  public func keep(_ scopes: [MailboxScope]) {
    let kept = Set(scopes.map { Key(account: $0.account, connection: $0.connection) })
    waits.withLock { waits in waits = waits.filter { kept.contains($0.key) } }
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
