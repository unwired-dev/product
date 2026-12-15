import Foundation
import MailDomain

/// One worker per admitted connection. Windows hold subscriptions, never a queue.
public actor MailboxWorker {
  public struct Row: Sendable {
    fileprivate let window: UUID
    public let message: InboxMessage
    fileprivate var source: (segment: String?, original: InboxMessage)?

    fileprivate func current(in state: InboxState) -> InboxMessage? {
      if let cached = state.projected.first(where: message.identifies) { return cached }
      guard let source, let history = state.history else { return nil }
      let row: InboxMessage
      if let change = history.changes.last(where: { $0.id == message.id }) {
        guard let updated = change.message, message.identifies(updated) else { return nil }
        row = updated
      } else {
        guard history.displayed.segments.contains(where: { $0.name == source.segment }) else { return nil }
        row = source.original
      }
      let projected = state.project(row)
      return projected.inView("ALL_MAIL") ? projected : nil
    }
  }

  public struct Snapshot: Sendable {
    public let revision: MailboxRevision
    public let rows: [Row]
    public let pending: Int
    public let blocked: UUID?
    public let rejected: UUID?
    public let labels: [GmailLabel]
    public let downloaded: Int
    public let total: Int?
    public let complete: Bool
    public let paused: Bool
    public let cacheOnly: Bool
  }

  public struct Inbox: Sendable {
    fileprivate let id: UUID
    public let snapshots: AsyncStream<Snapshot>
  }

  public struct Undo: Sendable {
    fileprivate let id: UUID
    fileprivate let message: InboxMessage
    fileprivate let change: Pending.Change
  }

  public nonisolated let scope: MailboxScope
  let mailbox: any MailboxStore & GmailTransport
  private let owner: MailboxOwner
  private let now: @Sendable () -> Int64
  private var windows: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
  private var undoable: [UUID: UUID] = [:]
  private var published: InboxState?
  private var latest = (revision: -1, cacheOnly: false, publication: 0)
  let reads = ReadScheduler()
  private var gmail: GmailReader { GmailReader(transport: mailbox, reads: reads) }
  private var rejected: UUID?
  private var paused = false
  private let arrived: @Sendable ([InboxMessage]) -> Void

  public init(
    mailbox: some MailboxStore & GmailTransport, profile: String,
    arrived: @escaping @Sendable ([InboxMessage]) -> Void = { _ in },
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.mailbox = mailbox
    scope = mailbox.scope
    owner = MailboxOwner(scope, profile: profile)
    self.now = now
    self.arrived = arrived
  }

  public func open(profile: String) async throws -> Inbox {
    guard profile == owner.profile else { throw MailboxFailure.invalidated }
    let (document, state) = try await read(displayOnly: true)
    try Task.checkCancellation()
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
    windows[id] = continuation
    continuation.onTermination = { [weak self] _ in Task { await self?.close(id) } }
    publish(state, revision: document.revision, cacheOnly: document.cacheOnly)
    return Inbox(id: id, snapshots: stream)
  }

  public func close(_ inbox: Inbox) { close(inbox.id) }

  private func close(_ id: UUID) {
    windows.removeValue(forKey: id)?.finish()
    undoable[id] = nil
  }

  private func publish(_ state: InboxState, revision: MailboxRevision, cacheOnly: Bool) {
    guard revision.number >= latest.revision else { return }
    latest = (revision.number, cacheOnly, latest.publication + 1)
    published = state
    let visible = state.projected
    for (id, window) in windows {
      window.yield(Snapshot(
        revision: revision, rows: visible.map { Row(window: id, message: $0) },
        pending: state.pending?.count ?? 0,
        blocked: state.pending?.first.flatMap { $0.count >= 5 ? $0.id : nil },
        rejected: rejected, labels: state.labels ?? [],
        downloaded: state.history?.current.segments.reduce(0) { $0 + $1.count } ?? 0,
        total: state.history?.total, complete: state.history?.current.complete == true, paused: paused, cacheOnly: cacheOnly))
    }
  }

  private func read(displayOnly: Bool = false) async throws -> (MailboxDocument, InboxState) {
    guard scope.profile == nil || scope.profile == owner.profile else { throw MailboxFailure.invalidated }
    for _ in 0...2 {
      let start = latest.publication
      let document = try await mailbox.read()
      guard document.revision.scope == scope else { throw MailboxFailure.invalidated }
      guard document.revision.number >= latest.revision else { throw MailboxFailure.conflict }
      // Availability can change without a commit. Recheck a read overtaken by reconnect.
      if start != latest.publication, document.revision.number == latest.revision,
        document.cacheOnly != latest.cacheOnly { continue }
      guard document.document != nil || document.revision.number == 0 else { throw MailboxFailure.unavailable }
      var state = try InboxState.decode(document.document, owner: owner)
      if state.pending?.contains(where: { $0.owner != owner }) == true {
        // Another device moved this connection. The new Profile can read the Inbox,
        // but never project, overwrite or send the previous Profile's pending actions.
        guard displayOnly, scope.profile == owner.profile else { throw MailboxFailure.invalidated }
        state.pending = nil
        return (MailboxDocument(revision: document.revision, document: nil, cacheOnly: true), state)
      }
      return (document, state)
    }
    throw MailboxFailure.conflict
  }

  private func commit(
    _ state: InboxState, over base: MailboxDocument, files: [String: String]? = nil
  ) async throws {
    guard !base.cacheOnly else { throw MailboxFailure.unavailable }
    for item in state.pending ?? [] { try state.validate(item.message) }
    let text = try state.encoded(over: base.document)
    let revision: MailboxRevision
    if let files {
      guard let store = mailbox as? any GmailHistoryStore, let history = state.history else {
        throw MailboxFailure.unavailable
      }
      revision = try await store.commit(
        document: text, expectedRevision: base.revision, segments: files, keep: history.names)
    } else {
      revision = try await mailbox.commit(document: text, expectedRevision: base.revision)
    }
    guard revision.scope == scope else { throw MailboxFailure.invalidated }
    publish(state, revision: revision, cacheOnly: false)
  }

  // Reapply just this transition to the winning document. Never replay a provider call.
  private func update<Value>(_ change: (inout InboxState) throws -> Value) async throws -> Value {
    var conflicts = 0
    while true {
      do {
        var (base, state) = try await read()
        let result = try change(&state)
        try await commit(state, over: base)
        return result
      } catch MailboxFailure.conflict where conflicts < 2 { conflicts += 1 }
    }
  }

  func validate(_ row: Row, in inbox: Inbox) throws {
    guard row.window == inbox.id, windows[inbox.id] != nil,
      let published, row.current(in: published) != nil
    else { throw MailboxFailure.invalidated }
  }

  public func archive(_ row: Row, in inbox: Inbox) async throws -> Undo {
    guard row.message.inView("INBOX"), let undo = try await organize(.archive, row, in: inbox)
    else { throw MailboxFailure.invalidated }
    return undo
  }

  @discardableResult
  public func organize(_ action: GmailAction, _ row: Row, in inbox: Inbox) async throws -> Undo? {
    try validate(row, in: inbox)
    let change = Pending.Change(action)
    let id = UUID()
    let message = try await update { state in
      guard let message = row.current(in: state),
        change.kind != .archive || message.inView("INBOX"),
        change.valid, change.custom.isSubset(of: (state.labels ?? []).map(\.id))
      else { throw MailboxFailure.invalidated }
      try state.validate(message)
      state.pending = (state.pending ?? []) + [
        Pending(id: id, owner: owner, message: message, action: change)
      ]
      return message
    }
    guard message.inView("INBOX"), change.remove.contains("INBOX") else { return nil }
    if windows[inbox.id] != nil { undoable[inbox.id] = id }
    return Undo(id: id, message: message, change: .init(
      kind: .restore, add: ["INBOX"], remove: change.add.filter { !message.labels.contains($0) }))
  }

  public func undo(_ undo: Undo, in inbox: Inbox) async throws {
    guard undoable[inbox.id] == undo.id else { throw MailboxFailure.invalidated }
    undoable[inbox.id] = nil
    do {
      try await update { state in
        try state.validate(undo.message)
        state.pending = (state.pending ?? []) + [
          Pending(id: UUID(), owner: owner, message: undo.message, action: undo.change)
        ]
      }
    } catch {
      if windows[inbox.id] != nil, undoable[inbox.id] == nil { undoable[inbox.id] = undo.id }
      throw error
    }
  }

  public enum Recovery: Sendable { case retry, discard }

  public func recover(_ id: UUID, _ action: Recovery) async throws {
    try await ActionQueue.shared.drain(self, recovery: (id, action))
  }

  /// Called by the connection after intake and on reconnect, including without a window.
  public func reconnect() async throws {
    try await ActionQueue.shared.drain(self)
  }

  func dispatch(_ recovery: (UUID, Recovery)?) async throws {
    if let (id, action) = recovery {
      try await update { state in
        guard let head = state.pending?.first, head.id == id, head.count >= 5 else {
          throw MailboxFailure.invalidated
        }
        switch action {
        case .retry: state.pending?[0].retryFrom = head.attempts.count
        case .discard: state.pending?[0].refused = true
        }
      }
    }
    while true {
      try Task.checkCancellation()
      let (base, state) = try await read()
      publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
      guard !base.cacheOnly, var head = state.pending?.first else { return }
      var observed = state
      var labels = try await gmail.membership(head.message)
      var catalog: [GmailLabel]?
      if head.refused != true, let before = labels, head.action.applied(to: before) != before {
        guard head.count < 5 else { throw MailboxFailure.unavailable }
        if !head.action.custom.isEmpty { catalog = try await gmail.labels() }
        if head.action.custom.isSubset(of: (catalog ?? []).map(\.id)) {
          if head.count > 0 {
            let delay = Int.random(in: 80...120) << (head.count - 1)
            try await Task.sleep(for: .milliseconds(delay))
          }
          let attempt = Pending.Attempt(id: UUID(), at: now())
          try await update { current in
            guard current.pending?.first == head else { throw MailboxFailure.invalidated }
            current.pending?[0].attempts.append(attempt)
          }
          head.attempts.append(attempt)
          let (saved, prepared) = try await read()
          guard !saved.cacheOnly, prepared.pending?.first == head else {
            throw MailboxFailure.invalidated
          }
          observed = prepared
          labels = try await gmail.membership(head.message, change: head.action)
          if let labels, head.action.applied(to: labels) != labels { throw MailboxFailure.unavailable }
        } else {
          // A label name can be reused. Never redirect a saved action to the new ID.
          labels = nil
        }
      }
      if labels == nil && head.refused != true {
        try await update { current in
          guard current.pending?.first == head else { throw MailboxFailure.invalidated }
          current.pending?[0].refused = true
        }
        head.refused = true
        labels = try await gmail.membership(head.message)
      }
      if head.refused == true && head.quiet != true { rejected = head.id }
      try await update { current in
        guard current.pending?.first == head else { throw MailboxFailure.invalidated }
        func target(in state: InboxState) -> GmailHistory.Change? {
          let id = head.message.id
          if let row = state.messages.first(where: { $0.id == id }) { return .init(id: id, message: row) }
          return state.history?.changes.last { $0.id == id }
        }
        let latest = target(in: current)
        let changed = latest != target(in: observed)
        // Eviction and a deletion already folded into history both leave no
        // target. Recheck membership before applying a potentially stale reply.
        if latest == nil && (changed || current.checkpoint != observed.checkpoint) { return }
        let cached = latest?.message
        defer { current.pending?.removeFirst() }
        if let catalog, current.labels == observed.labels { current.adopt(catalog) }
        // Only our requested memberships can supersede an independent refresh.
        // Never revive a row that a newer history page has deleted.
        if changed && (cached == nil || head.refused == true) { return }
        let row = labels.map { provider in
          let message = cached ?? head.message
          return message.withLabels(changed ? head.action.applied(to: message.labels) : provider)
        }
        current.apply([head.message.id], rows: row.map { [$0] } ?? [])
      }
    }
  }

  public func refresh(allowBackfill: @Sendable () -> Bool = { true }) async throws {
    try await reads.refresh { try await self.synchronize() }
    guard mailbox is any GmailHistoryStore else { return }
    while allowBackfill() {
      try Task.checkCancellation()
      guard try await backfillStep() else { return }
      await Task.yield()
    }
  }

  private func synchronize() async throws {
    let started = Date(timeIntervalSince1970: Double(now()) / 1000).ISO8601Format(.init(includingFractionalSeconds: true))
    var restarts = 0
    var catalog: [GmailLabel]?
    while true {
      for attempt in 0...2 {
        do {
          try Task.checkCancellation()
          var (base, state) = try await read()
          guard !base.cacheOnly else { throw MailboxFailure.unavailable }
          if catalog == nil { catalog = try await gmail.labels() }
          if let catalog { state.adopt(catalog) }
          let step = try await gmail.advance(&state, initial: base.document == nil)
          if step.restart {
            restarts += 1
            guard restarts <= 2 else { throw MailboxFailure.unavailable }
          }
          if step.done { state.synchronizedAt = max(started, state.synchronizedAt ?? "") }
          try await commit(state, over: base)
          if !step.arrivals.isEmpty { arrived(step.arrivals) }
          if step.done { return }
          break
        } catch MailboxFailure.conflict where attempt < 2 { catalog = nil }
      }
    }
  }

  /// One opportunity advances one page or fold. Let foreground work run between steps.
  @discardableResult
  public func backfillStep() async throws -> Bool {
    do {
      return try await reads.background(scope.account.id) { try await self.download() }
    } catch {
      if let (base, state) = try? await read(displayOnly: true) {
        paused = true
        publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
      }
      throw error
    }
  }

  private func download() async throws -> Bool {
    guard let store = mailbox as? any GmailHistoryStore else { throw MailboxFailure.unavailable }
    for attempt in 0...2 {
      do {
        var (base, state) = try await read()
        guard !base.cacheOnly else { throw MailboxFailure.unavailable }
        guard state.checkpoint.kind == "current" else { return false }
        var history = state.history ?? GmailHistory()
        let files: [String: String]
        if history.foldDue {
          files = try await history.fold(from: store)
        } else {
          guard history.current.complete != true else { return false }
          if state.history == nil { history.total = try await gmail.profile().messagesTotal }
          if let page = try await gmail.page(label: nil, token: history.current.pageToken) {
            files = try await history.append(page, from: store)
          } else {
            history.restart()
            paused = true
            state.history = history
            try await commit(state, over: base, files: [:])
            return false
          }
        }
        try Task.checkCancellation()
        paused = false
        state.history = history
        try await commit(state, over: base, files: files)
        return history.foldDue || history.current.complete != true
      } catch MailboxFailure.conflict where attempt < 2 { continue }
    }
    throw MailboxFailure.conflict
  }

  public func historyPage(_ index: Int, in inbox: Inbox) async throws -> [Row] {
    guard windows[inbox.id] != nil, let store = mailbox as? any GmailHistoryStore else {
      throw MailboxFailure.invalidated
    }
    let (base, state) = try await read(displayOnly: true)
    guard let history = state.history else { return [] }
    func checkRevision() async throws {
      guard try await mailbox.read().revision == base.revision, windows[inbox.id] != nil else {
        throw MailboxFailure.conflict
      }
    }
    let rows: [(message: InboxMessage, segment: String?)]
    do { rows = try await history.page(index, from: store) }
    catch {
      try await checkRevision()
      throw error
    }
    try await checkRevision()
    return rows.compactMap { row, segment in
      let message = state.project(row)
      guard message.inView("ALL_MAIL") else { return nil }
      return Row(window: inbox.id, message: message, source: (segment, row))
    }
  }
}

// Share only the budget across connections. Coalesced body bytes stay inside
// the worker that owns the vault handle, even across a generation change.
private actor BodyReads {
  static let shared = BodyReads()
  private var active = [String: [String: Int]]()
  private var interactive = [String: Int]()
  private var waiting = [String: [CheckedContinuation<Void, Never>]]()

  func load(_ store: any CachedBodyStore, id: String) async throws -> String? {
    let account = store.scope.account.id, connection = store.scope.connection.id
    interactive[account, default: 0] += 1
    defer {
      interactive[account]? -= 1
      if interactive[account] == 0 { interactive[account] = nil }
      wake(account)
    }
    while let loads = active[account], loads[connection, default: 0] >= 2 || loads.values.reduce(0, +) >= 4 {
      try Task.checkCancellation()
      await withTaskCancellationHandler {
        await wait(account)
      } onCancel: {
        Task { await self.wake(account) }
      }
    }
    try Task.checkCancellation()
    active[account, default: [:]][connection, default: 0] += 1
    defer {
      active[account]?[connection]? -= 1
      if active[account]?[connection] == 0 { active[account]?[connection] = nil }
      if active[account]?.isEmpty == true { active[account] = nil }
    }
    return try await store.body(id: id)
  }

  private func wake(_ account: String) {
    for waiter in waiting.removeValue(forKey: account) ?? [] { waiter.resume() }
  }

  private func wait(_ account: String) async {
    await withCheckedContinuation { waiting[account, default: []].append($0) }
  }

  func idle(_ account: String) async {
    while interactive[account] != nil { await wait(account) }
  }
}

actor ReadScheduler {
  private var available = 4
  private var waiting = [CheckedContinuation<Void, Never>]()

  // Page fan-out and action reconciliation share the connection's four slots.
  func metadata(_ id: GmailMessageID, on transport: any GmailTransport) async throws -> GmailReply {
    if available > 0 { available -= 1 }
    else { await withCheckedContinuation { waiting.append($0) } }
    defer {
      if waiting.isEmpty { available += 1 }
      else { waiting.removeFirst().resume() }
    }
    try Task.checkCancellation()
    return try await transport.request(.metadata(id))
  }

  private var current: Task<Void, Error>?
  private var speculative: Task<Bool, Error>?
  private struct BodyLoad {
    let task: Task<String?, Error>
    var readers = Set<UUID>()
  }
  private var bodies = [String: BodyLoad]()

  func body(_ store: any CachedBodyStore, id: String) async throws -> String? {
    try Task.checkCancellation()
    let reader = UUID()
    var load = bodies[id] ?? BodyLoad(task: Task { try await BodyReads.shared.load(store, id: id) })
    load.readers.insert(reader)
    bodies[id] = load
    defer { release(id, reader) }
    return try await withTaskCancellationHandler {
      try await load.task.value
    } onCancel: {
      Task { await self.release(id, reader) }
    }
  }

  private func release(_ id: String, _ reader: UUID) {
    guard bodies[id]?.readers.remove(reader) != nil, bodies[id]?.readers.isEmpty == true else { return }
    bodies.removeValue(forKey: id)?.task.cancel()
  }

  func refresh(_ operation: @escaping @Sendable () async throws -> Void) async throws {
    if let current { return try await current.value }
    let active = speculative
    let task = Task {
      _ = await active?.result
      try await operation()
    }
    current = task
    defer { current = nil }
    try await task.value
  }

  func background(_ account: String, _ operation: @escaping @Sendable () async throws -> Bool) async throws -> Bool {
    if let current { try await current.value }
    await BodyReads.shared.idle(account)
    if let current { try await current.value }
    if let speculative { return try await speculative.value }
    try Task.checkCancellation()
    let task = Task(priority: .utility) { try await operation() }
    speculative = task
    defer { speculative = nil }
    return try await task.value
  }
}
