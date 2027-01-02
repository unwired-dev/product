import Foundation
import MailDomain
import Observation
import Synchronization

/// Retained by the account, never by a scene. A wake is permission to refresh
/// metadata only. The Outbox owns the sole delivery timer and durable deadlines.
@MainActor @Observable public final class RefreshCoordinator {
  public enum Wake: Sendable { case foreground, background, push(String) }
  public enum Result: Sendable { case synchronized, ignored, failed }
  public enum Action: Sendable { case archive, read }
  public let outbox: OutboxProcessor
  /// The mailboxes that a Mail Profile shows. None once it is retired.
  @ObservationIgnored public private(set) var workers: [MailboxWorker]
  /// Also the quarantined ones, which sync and send for no Profile.
  @ObservationIgnored private var all: [MailboxWorker]
  package let reminders: (String) async -> [Draft.ID: DraftReminder]
  package let notificationsAllowed: () async -> Bool
  public var outgoingChanged: (() -> Void)?
  public var drafts: DraftRepository { outbox.repository }

  public var accountID: String { drafts.vault.accountID }

  public func matches(account: MailboxScope.Account, scopes: [MailboxScope]) -> Bool {
    guard !retired, accountID == account.id, all.map(\.scope) == scopes else { return false }
    guard let first = workers.first?.scope else { return outbox.vault.isCurrent }
    // Draft access also checks the Trusted Device and Profile ownership.
    return (try? drafts.vault.profile(first.connection.id)) == first.profile
  }

  /// Whether a wake can use this runtime before a restoration. Only a restoration reads the
  /// Profile that a quarantined mailbox waits for, so activation and polls ask for one. Work
  /// `routed` to one mailbox does not wait for it.
  public func isWarm(account: MailboxScope.Account, scopes: [MailboxScope], routed: Bool) -> Bool {
    matches(account: account, scopes: scopes) && (routed || workers.count == all.count)
  }

  private let route: (String) -> MailboxScope.Connection.ID?
  private let refreshReminderPreferences: () async -> Void
  private let reconcile: ([(MailboxScope, Int?)]) async -> Void
  private var running = [MailboxScope.Connection.ID: Task<Result, Never>]()
  private enum Signal { case push(String), idle }
  private var pendingSignal = [MailboxScope.Connection.ID: Signal]()
  // A person's attempts, which the pass reads when it asks whether Gmail's wait refuses it.
  nonisolated private let requested = Mutex(Set<MailboxScope.Connection.ID>())
  // The runtime that this one replaced, while its passes for kept workers may still run.
  private var previous: RefreshCoordinator?
  private enum Observer: Hashable {
    case idle(MailboxScope.Connection.ID), backfill(MailboxScope.Connection.ID)
  }
  private var observers = [Observer: Task<Void, Never>]()
  // Work that the next runtime continues.
  private var continuing = Set<Observer>()
  // A person's attempts under way, after which history that stopped goes on.
  private var attempts = Set<MailboxScope.Connection.ID>()
  /// The observers asked to start while they were running, which go round once more.
  private var wakened = Set<Observer>()
  private var retired = false
  public private(set) var active = false
  private var held = false
  private var spent = false
  private var revision = -1
  private let hold: (@escaping @MainActor () -> Void) -> Bool
  private let release: () -> Void
  private let retryDelay: Duration
  private let deliverable: () async -> Void
  private var resuming = 0
  private var queued = false
  private var reconciling: Task<Void, Never>?
  private var dirty = false
  private var counting: Task<Void, Never>?
  private var uncounted = false
  public private(set) var progress = [MailboxScope.Connection.ID: MailboxProjection.Coverage]()
  private let refusals: RefusedMail

  /// The workers that the next runtime can keep, with their requests, failures and history.
  public var reusable: [MailboxWorker] { outbox.isCurrent ? all : [] }

  /// Retires the `previous` runtime, except for the workers that this one keeps. Delivery resumes
  /// after `deliverable` returns, if the app is still open or still has background time.
  public init(
    outbox: OutboxProcessor, workers: [MailboxWorker],
    replacing previous: RefreshCoordinator? = nil, refusals: RefusedMail = RefusedMail(),
    hold: @escaping (@escaping @MainActor () -> Void) -> Bool,
    release: @escaping () -> Void, route: @escaping (String) -> MailboxScope.Connection.ID?,
    deliverable: @escaping () async -> Void = {},
    refreshReminderPreferences: @escaping () async -> Void = {},
    reconcile: @escaping ([(MailboxScope, Int?)]) async -> Void,
    reminders: @escaping (String) async -> [Draft.ID: DraftReminder] = { _ in [:] },
    notificationsAllowed: @escaping () async -> Bool = { true },
    retryDelay: Duration = .seconds(2)
  ) {
    self.outbox = outbox
    all = workers.filter { $0.scope.account.id == outbox.repository.vault.accountID }
    self.workers = all.filter { !$0.quarantined }
    self.refusals = refusals
    outbox.refusals = refusals
    self.hold = hold
    self.release = release
    self.retryDelay = retryDelay
    self.deliverable = deliverable
    self.route = route
    self.refreshReminderPreferences = refreshReminderPreferences
    self.reconcile = reconcile
    self.reminders = reminders
    self.notificationsAllowed = notificationsAllowed
    for worker in self.workers {
      worker.snoozeObserver.withLock {
        $0 = { [weak self] in Task { @MainActor in self?.count() } }
      }
    }
    // A push can ask a new worker's mailbox before `takeOver` does, so its work starts here.
    let new = all.filter { worker in previous?.all.contains { $0 === worker } != true }
    previous?.retire(keeping: workers)
    continuing = (previous?.continuing ?? []).union(
      new.flatMap { [.idle($0.scope.connection.id), .backfill($0.scope.connection.id)] })
    attempts = previous?.attempts ?? []
    self.previous = previous?.passing()
    outbox.activeMailbox = { [weak self] scope in self?.all.first { $0.scope == scope } }
    outbox.repository.syncWarningsChanged = { [weak self] in self?.outgoingChanged?() }
    outbox.retryRefused = { [weak self] in self?.outgoingChanged?() }
    outbox.sendUnconfirmed = { [weak self] in
      guard let self, !retired else { return }
      // The next read says whether there is a message to send.
      queued = true
      settleHold()
    }
    outbox.repository.committed = { [weak self] revision, document, draftsChanged in
      self?.pending(revision, document)
      self?.outgoingChanged?()
      if draftsChanged { self?.notifications() }
    }
  }

  /// How a saved mailbox can be used now. Synchronizing or sending can find that its provider no
  /// longer accepts the permission or password. The saved access shows that only after the next
  /// restoration, which checks reading, not sending.
  public func access(_ mailbox: SessionMailbox) -> SessionMailbox.Access {
    guard let worker = all.first(where: { $0.scope.connection.id == mailbox.id })
    else { return mailbox.access }
    let refused =
      progress[mailbox.id]?.syncFailure == .authorizationRequired
      || refusals.needsSignIn(worker.scope.connection)
    return refused ? .authorizationRequired : mailbox.access
  }

  public func retire() { retire(keeping: []) }

  // The requests of kept workers finish.
  private func retire(keeping kept: [MailboxWorker]) {
    retired = true
    refusals.followed = false
    continuing.formUnion(observers.keys)
    suspend()
    finishHold()
    cancelPasses(keeping: kept)
    reconciling?.cancel()
    counting?.cancel()
    workers = []
  }

  /// This runtime without the replaced ones whose passes ended, or nil when none is left.
  private func passing() -> RefreshCoordinator? {
    previous = previous?.passing()
    return running.isEmpty ? previous : self
  }

  private func cancelPasses(keeping kept: [MailboxWorker]) {
    for worker in all where !kept.contains(where: { $0 === worker }) {
      worker.forgetTexts()
      running[worker.scope.connection.id]?.cancel()
    }
    // A send without an answer can keep this runtime, which must not keep a removed mailbox's mail.
    all.removeAll { worker in
      running[worker.scope.connection.id] == nil || !kept.contains { $0 === worker }
    }
    previous?.cancelPasses(keeping: kept)
  }

  private func pending(_ number: Int, _ document: DraftDocument) {
    // While storage may have a newer commit, this can be an older version.
    guard !retired, number >= revision, outbox.repository.unacknowledged == nil,
      let entries = try? document.entries
    else { return }
    revision = number
    queued = entries.contains { $0.state != .failed && $0.state != .unknown }
    refusals.update(entries)
    refusals.followed = true
    settleHold()
  }

  private func settleHold() {
    if queued {
      if active && !held && !spent { acquire() }
    } else if held && resuming == 0 {
      finishHold()
    }
  }

  private func acquire() {
    held = hold { [weak self] in self?.expire() }
    spent = !held
  }

  /// Called synchronously before returning background time to the OS.
  public func expire() {
    // The next runtime can have taken over this Outbox, which only it may pause.
    guard !retired else { return }
    spent = true
    finishHold()
  }

  /// The device locked, so nothing keeps the text of saved bodies in memory. Called synchronously
  /// before the app can be suspended.
  public func lock() {
    expire()
    for worker in all { worker.forgetTexts() }
  }

  private func finishHold() {
    let ending = held
    held = false
    if !active { outbox.pause() }
    if ending { release() }
  }

  /// The Mac app came to the front. Local edits must not wait for the restoration and the mailbox
  /// requests that follow. A mobile window checkpoints its own composer when its phase changes.
  public func becomeActive() {
    guard !retired else { return }
    drafts.retryAutosaves()
  }

  /// Opens this runtime now and delivers in a task of its own, so mailbox work need not wait.
  @discardableResult public func startDelivery() -> Task<Void, Never> {
    if !retired {
      active = true
      spent = false
    }
    // The app can close before the task starts.
    return Task { if active { await resumeDelivery(foreground: true) } }
  }

  // APNs and background Inbox refresh reach this only through `continueForeground`.
  /// Cancelling a background call, on the main actor, ends its time before `cancel` returns. The
  /// runtime that replaced this one, or the app once it opened, keeps its own.
  @discardableResult public func resumeDelivery(foreground: Bool) async -> Bool {
    if foreground { return await deliver(foreground: true) }
    return await withTaskCancellationHandler {
      await deliver(foreground: false)
    } onCancel: {
      MainActor.assumeIsolated { if !active { expire() } }
    }
  }

  private func deliver(foreground: Bool) async -> Bool {
    guard !retired, !Task.isCancelled else { return false }
    if foreground {
      active = true
      spent = false
    } else {
      guard !active, !held else { return true }
      acquire()
      guard held else { return false }
    }
    return await drain(foreground: foreground)
  }

  /// Stops delivery, which its own timer could otherwise start, until `deliverable` returns. An
  /// open app and granted background time then continue it.
  public func pauseDelivery() {
    guard !retired, active || held else { return }
    outbox.pause()
    Task { await drain(foreground: true) }
  }

  private func drain(foreground: Bool) async -> Bool {
    // Background time was just granted, so nothing may release it before the first pass. An open
    // app can release it during the wait, once nothing is left to send.
    if !foreground { resuming += 1 }
    await deliverable()
    if foreground { resuming += 1 }
    // The app can close, or its background time end, during that wait.
    if active || held, !retired { await outbox.resume(coalescing: true) }
    var saved = try? await outbox.repository.read()
    // A failed read is not an empty Outbox. Retry until the OS or the caller ends this time.
    while saved == nil || outbox.readFailed, held, !active, !retired {
      do { try await Task.sleep(for: retryDelay) } catch { break }
      guard held, !active, !retired else { break }
      // Not `resume`, which would drop the wait after a provider's retryable answer.
      if outbox.readFailed { await outbox.processDue() }
      saved = try? await outbox.repository.read()
    }
    resuming -= 1
    if let saved { pending(saved.revision, saved.document) }
    if !active && resuming == 0 && (saved == nil || outbox.readFailed) {
      expire()
    } else {
      // A foreground call that overlapped this one could not release the time itself.
      settleHold()
    }
    // The app opened during this call and took over delivery, so its time must not expire.
    if !foreground && active { return !retired }
    return saved != nil && !retired && (active || !spent)
  }

  /// Mac keeps its mail running after the app stops being active, so it only publishes Drafts.
  public func resignActive() {
    guard !retired else { return }
    drafts.requestSync()
  }

  public func suspend() {
    if active, !retired { drafts.requestSync() }
    active = false
    if !held { outbox.pause() }
    for observer in observers.values { observer.cancel() }
    observers.removeAll()
  }

  public func handleWake(_ wake: Wake) async -> Result {
    guard !retired, !Task.isCancelled else { return .ignored }
    if case .foreground = wake { drafts.requestSync() }
    let tasks: [Task<Result, Never>]
    if case .push(let hint) = wake {
      guard !hint.isEmpty, let id = route(hint),
        let worker = all.first(where: { $0.scope.connection.id == id })
      else { return .ignored }
      tasks = [refresh(worker, signal: .push(hint))]
    } else {
      tasks = all.map { refresh($0) }
    }
    var result = Result.synchronized
    for task in tasks {
      let outcome = await task.value
      if outcome != .synchronized { result = outcome }
    }
    // A poll restarts this after the other wakes.
    if case .push(let hint) = wake, result == .synchronized, active, !retired,
      let worker = all.first(where: { $0.scope.connection.id == route(hint) })
    {
      observe(worker, [.backfill(worker.scope.connection.id)], resuming: false)
    }
    return await finishWake(result)
  }

  /// One attempt for a person's pull or Try Again, which also resumes a history pass that stopped.
  /// An `automatic` one after a wait respects a newer wait.
  public func retry(_ id: MailboxScope.Connection.ID, automatic: Bool = false) async {
    guard !retired, let worker = all.first(where: { $0.scope.connection.id == id }) else {
      return
    }
    if !automatic { drafts.requestSync() }
    continuing.formUnion([.idle(id), .backfill(id)])
    attempts.insert(id)
    let result = await refresh(worker, manual: !automatic).value
    if active, !retired {
      continuing.subtract([.idle(id), .backfill(id)])
      attempts.remove(id)
      // The first step settles the status of a history pass that stopped.
      let (stepped, step) = AsyncStream.makeStream(of: Void.self)
      if worker.historyStopped {
        observers.removeValue(forKey: .backfill(id))?.cancel()
      }
      if observers[.backfill(id)] == nil {
        observe(worker) { step.finish() }
      } else {
        if result == .synchronized { wakened.insert(.backfill(id)) }
        step.finish()
      }
      for await _ in stepped {}
    }
    _ = await finishWake(result)
  }

  /// Continues delivery and the other mailboxes after the runtime was replaced. Kept workers
  /// resume the work that was running. A new one has not asked its mailbox yet.
  public func takeOver(except id: MailboxScope.Connection.ID? = nil) async {
    drafts.requestSync()
    startDelivery()
    for worker in all where worker.scope.connection.id != id {
      if await !worker.asked {
        Task { await retry(worker.scope.connection.id, automatic: true) }
      } else if active, !retired {
        let id = worker.scope.connection.id
        observe(worker, continuing, resuming: attempts.contains(id))
        // The replaced runtime no longer starts the reads that follow a synchronization of its own.
        let pass = join(worker, signal: nil, manual: false)
        Task {
          _ = await pass?.value
          guard await worker.bodiesDue != nil, active, !retired else { return }
          observe(worker, [.backfill(id)], resuming: false)
        }
      }
    }
  }

  /// Takes over in an `open` app when a push or notification action replaced the runtime, unless
  /// the caller does so first. A suspended app does not start delivery.
  public func continueForeground(open: @escaping () -> Bool) {
    guard !active else { return }
    Task { if open(), !active { await takeOver() } }
  }

  private func finishWake(_ result: Result) async -> Result {
    guard !retired, !Task.isCancelled else { return .failed }
    await refreshReminderPreferences()
    guard !retired, !Task.isCancelled else { return .failed }
    await updateNotifications()
    return Task.isCancelled ? .failed : result
  }

  private func refresh(_ worker: MailboxWorker, signal: Signal? = nil, manual: Bool = false)
    -> Task<Result, Never>
  {
    let scope = worker.scope
    let id = scope.connection.id
    // An IDLE signal can arrive just after its observer was cancelled.
    guard !retired else { return Task { .ignored } }
    if let task = join(worker, signal: signal, manual: manual) { return task }
    let task = Task<Result, Never> {
      defer {
        running[id] = nil
        if retired { all.removeAll { $0 === worker } }
        pendingSignal[id] = nil
        _ = requested.withLock { $0.remove(id) }
        progress[id]?.refreshing = false
      }
      repeat {
        guard !Task.isCancelled else { return .ignored }
        if case .push(let hint) = pendingSignal.removeValue(forKey: id), route(hint) != id,
          !requested.withLock({ $0.contains(id) })
        {
          return .ignored
        }
        var status = progress[id] ?? .init(scope: scope)
        status.refreshing = true
        // A new pass does not mean that the server accepts the password again.
        if status.syncFailure != .authorizationRequired { status.syncFailure = nil }
        progress[id] = status
        // The pass answers everyone who joins it. A signal's later pass is automatic work again.
        defer { _ = requested.withLock { $0.remove(id) } }
        do {
          try await worker.scheduledRefresh { self.requested.withLock { $0.contains(id) } }
          // The server can still refuse older mail.
          let failure = await worker.reportedFailure
          progress[id]?.syncFailure = failure
        } catch {
          if pendingSignal[id] == nil {
            progress[id]?.syncFailure = error as? MailboxFailure ?? .unavailable
            return .failed
          }
        }
      } while pendingSignal[id] != nil
      return .synchronized
    }
    running[id] = task
    return join(worker, signal: signal, manual: manual) ?? task
  }

  /// Joins the worker's pass, also one that a replaced runtime started.
  private func join(_ worker: MailboxWorker, signal: Signal?, manual: Bool) -> Task<Result, Never>?
  {
    let id = worker.scope.connection.id
    guard let task = running[id], all.contains(where: { $0 === worker }) else {
      return previous?.join(worker, signal: signal, manual: manual)
    }
    // A provider signal can follow the last committed page. Polls just join the pass.
    if let signal { pendingSignal[id] = signal }
    if manual { _ = requested.withLock { $0.insert(id) } }
    return task
  }

  // A cache-only start can end IDLE or backfill. The next poll restarts only finished work.
  private func observe(
    _ key: Observer, priority: TaskPriority? = nil,
    _ work: @escaping @MainActor () async -> Void
  ) {
    continuing.remove(key)
    guard observers[key] == nil else { return }
    observers[key] = Task(priority: priority) { [weak self] in
      await work()
      if !Task.isCancelled { self?.observers[key] = nil }
    }
  }

  /// The app keeps one timer across account retirement, including a locked Keychain.
  public static func polling(_ poll: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(300)) } catch { return }
        if !Task.isCancelled { poll() }
      }
    }
  }

  /// Mac retains these through last-window close. Mobile drops them on suspension.
  public func observe() {
    guard !retired else { return }
    for worker in all { observe(worker) }
  }

  private func observe(
    _ worker: MailboxWorker, _ wanted: Set<Observer>? = nil, resuming: Bool = true,
    stepped: @escaping () -> Void = {}
  ) {
    let id = worker.scope.connection.id
    if worker.imap != nil, wanted?.contains(.idle(id)) != false {
      observe(.idle(id)) { [weak self] in
        try? await worker.watchIMAP { [weak self] in
          guard let self else { throw MailboxFailure.cancelled }
          let result = await self.refresh(worker, signal: .idle).value
          _ = await self.finishWake(result)
        }
      }
    }
    guard wanted?.contains(.backfill(id)) != false else { return }
    if resuming {
      attempts.remove(id)
      worker.historyStopped = false
    }
    if observers[.backfill(id)] != nil { wakened.insert(.backfill(id)) }
    let resumes = !worker.historyStopped
    observe(.backfill(id), priority: .utility) { [weak self, retryDelay] in
      // One history step settles the status of a pass that stopped. Recent bodies then come before
      // the rest of the history, also when that pass stopped again.
      var conflicts = 0, settled = false
      var history = resumes
      while !Task.isCancelled {
        // New mail can need more history. It does not resume a pass that stopped.
        if self?.wakened.remove(.backfill(id)) != nil { history = !worker.historyStopped }
        var more = false, conflicted = false
        do {
          if settled { more = try await worker.prefetchStep() }
          if !more, history {
            do {
              history = try await worker.backfillStep()
              conflicts = 0
            } catch MailboxFailure.conflict { throw MailboxFailure.conflict } catch {
              history = false
            }
            more = history
          }
        } catch MailboxFailure.conflict {
          more = true
          conflicted = true
          conflicts += 1
        } catch MailboxFailure.authorizationRequired { break } catch {}
        if !settled {
          settled = true
          more = true
        }
        stepped()
        // New mail can arrive during the last step.
        if !more, self?.wakened.contains(.backfill(id)) != true { break }
        if conflicted {
          // Other saves keep coming first. Each turn can ask the provider again, so wait longer.
          try? await Task.sleep(for: retryDelay * (1 << min(conflicts - 1, 5)))
        } else {
          await Task.yield()
        }
      }
      // Not awaited: new mail could then miss this pass.
      Task { await worker.announceSavesAhead() }
      stepped()
      // Not awaited: Try Again resumes only a pass that has ended.
      if !Task.isCancelled { self?.notifications() }
    }
  }

  /// Only the opaque identifiers in the delivered notification are authoritative.
  /// The worker resolves the current row and revalidates it inside queue intake.
  public func perform(
    _ action: Action, account: String, connection: MailboxScope.Connection.ID, epoch: String,
    message: String
  ) async throws {
    guard !retired, !epoch.isEmpty, !message.isEmpty,
      let worker = all.first(where: {
        $0.scope.account.id == account && $0.scope.connection.id == connection
          && $0.scope.connection.epoch == epoch
      })
    else { throw MailboxFailure.invalidated }
    try await worker.notification(action, message: message)
    await updateNotifications()
    guard !retired else { return }
    // A normal drain can also restore a refused optimistic action.
    try? await worker.reconnect()
    await updateNotifications()
  }

  // A push reads all other saved listings locally. Never publish a partial badge.
  public func updateNotifications() async { await notifications()?.value }

  // Every caller shares the one task that `retire()` cancels.
  @discardableResult private func notifications() -> Task<Void, Never>? {
    guard !retired else { return nil }
    dirty = true
    if let reconciling { return reconciling }
    let task = Task {
      defer { reconciling = nil }
      while dirty && !retired {
        dirty = false
        for worker in workers {
          let id = worker.scope.connection.id
          let coverage = await worker.savedCoverage()
          guard !retired else { return }
          progress[id] = coverage
          progress[id]?.refreshing = running[id] != nil
        }
        if !dirty { await count()?.value }
      }
    }
    reconciling = task
    return task
  }

  /// Counts from this device's files alone. A Snooze changes the badge while a server is slow.
  @discardableResult private func count() -> Task<Void, Never>? {
    guard !retired else { return nil }
    uncounted = true
    if let counting { return counting }
    let task = Task {
      defer { counting = nil }
      while uncounted && !retired {
        uncounted = false
        var unread = [(MailboxScope, Int?)]()
        for worker in workers {
          unread.append((worker.scope, await worker.unreadLocally()))
          guard !retired else { return }
        }
        if !uncounted { await reconcile(unread) }
      }
    }
    counting = task
    return task
  }
}
