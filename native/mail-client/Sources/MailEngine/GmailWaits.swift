import Foundation
import MailDomain
import Synchronization

/// How long each connection waits after Gmail's usage limit. The account's runtime keeps it, so a
/// worker that replaces another still waits until the time Gmail named.
public final class GmailWaits: Sendable {
  enum Work { case history, queue, bodies }
  struct Wait {
    // Only a time named by Gmail blocks a manual retry. A local delay is
    // private to automatic work and must never be shown as Gmail's deadline.
    var pause: (until: Int64?, retryAt: Int64, id: UUID)?
    var delay: Int64 = 0
    // Kept in memory only, for the status text.
    var limits = (day: Date.distantPast, count: 0)
    // The work that met the limit and has not finished since.
    var unfinished = Set<Work>()
  }
  private struct Key: Hashable {
    let account: MailboxScope.Account
    let connection: MailboxScope.Connection
  }
  private let waits = Mutex([Key: Wait]())
  /// Each connection whose wait has passed without another result, to try again automatically.
  public let ended: AsyncStream<MailboxScope.Connection.ID>
  private let end: AsyncStream<MailboxScope.Connection.ID>.Continuation

  public init() { (ended, end) = AsyncStream.makeStream() }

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
    let started: (id: UUID, delay: Int64)? = update(scope) { wait in
      if let current = wait.pause?.until, current > time, current >= (named ?? time) { return nil }
      wait.delay = min(1_800_000, max(60_000, wait.delay * 2))
      let id = UUID(), retryAt = named ?? (time + wait.delay)
      wait.pause = (named, retryAt, id)
      let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: Double(time) / 1000))
      wait.limits = (day, wait.limits.day == day ? wait.limits.count + 1 : 1)
      return (id, retryAt - time)
    }
    guard let started else { return }
    Task { [weak self] in
      // The wall clock may run slightly behind the clock that sleeps.
      try? await Task.sleep(for: .milliseconds(started.delay + 50))
      guard let self, self[scope].pause?.id == started.id else { return }
      end.yield(scope.connection.id)
    }
  }

  /// Only the wait that admitted a request can be cleared by its result.
  func end(_ scope: MailboxScope, _ id: UUID?) {
    update(scope) { if $0.pause?.id == id { $0.pause = nil } }
  }

  /// Notes the kind of work that met the limit.
  func limited(_ scope: MailboxScope, _ work: Work) {
    update(scope) { _ = $0.unfinished.insert(work) }
  }

  /// The next limit starts the sequence of growing delays again, unless history, queued changes or
  /// recent bodies still need to finish the work that met Gmail's limit.
  func settle(_ scope: MailboxScope, _ finished: Work? = nil) {
    update(scope) { wait in
      guard wait.pause == nil else { return }
      if let finished { wait.unfinished.remove(finished) }
      if wait.unfinished.isEmpty { wait.delay = 0 }
    }
  }

  /// Ends the waits without a time that Gmail named, because the Inbox closed.
  public func close() {
    waits.withLock { waits in
      waits = waits.mapValues { $0.pause?.until != nil ? $0 : Wait(limits: $0.limits) }
    }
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

/// Stops an operation of several requests once Gmail names a time, even when another request
/// learned it. It answers as Gmail would. A request already handed to the transport still finishes,
/// also while it renews its token.
struct AdmittedGmail: GmailTransport {
  let base: any GmailTransport
  let waits: GmailWaits
  let now: @Sendable () -> Int64
  let texts: MailboxWorker.SavedTexts
  var scope: MailboxScope { base.scope }

  func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
    if let until = waits[scope].pause?.until, now() < until { throw .gmailLimit(until: until) }
    do {
      let reply = try await base.request(request)
      if reply.status == 401 || reply.status == 403, reply.gmailLimit == nil {
        texts.forget(after: MailboxFailure.authorizationRequired)
      }
      return reply
    } catch {
      texts.forget(after: error)
      throw error
    }
  }
}
