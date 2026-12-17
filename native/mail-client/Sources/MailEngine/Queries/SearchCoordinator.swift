import Foundation
import MailDomain

/// One per window. Workers are shared. Results, subscriptions and receipts are not.
public actor SearchCoordinator {
  // A device removal purges the account, even in windows showing disjoint Profiles.
  private actor Windows {
    static let shared = Windows()
    private let open = NSHashTable<SearchCoordinator>.weakObjects()

    func add(_ window: SearchCoordinator) { open.add(window) }
    func remove(_ window: SearchCoordinator) { open.remove(window) }

    func revoke(_ account: MailboxScope.Account) async {
      for window in open.allObjects where window.account == account {
        await window.invalidate()
      }
    }
  }

  private struct Source: Sendable {
    let worker: MailboxWorker
    let inbox: MailboxWorker.Inbox
  }

  private enum Update: Sendable {
    case subscribe(Source)
    case rescan(MailboxScope)
    case settled(UUID)
    case snapshot(MailboxWorker.Snapshot)
  }

  private var observer: AsyncStream<Update>.Continuation?
  private var refreshes = [UUID: CheckedContinuation<Void, Never>]()
  private let workers: [MailboxWorker]
  private nonisolated let account: MailboxScope.Account
  private let profile: String
  private var request = UUID()
  private var closed = false
  private var revoked = false
  private var sources = [MailboxScope: Source]()
  private var current = MailboxProjection()
  public private(set) var selection = Set<MailboxProjection.ID>()
  private var receipts = [MailboxScope: MailboxWorker.Undo]()
  private var changing = false

  public init(account: MailboxScope.Account, profile: String, workers: [MailboxWorker]) throws {
    self.account = account
    self.profile = profile
    self.workers = workers.filter {
      $0.scope.account == account && $0.owner.profile == profile && ($0.scope.profile ?? profile) == profile
    }
    guard !profile.isEmpty, Set(self.workers.map { $0.scope.connection.id }).count == self.workers.count
    else { throw MailboxFailure.invalidated }
  }

  public func close() async {
    closed = true
    observer?.finish()
    request = UUID()
    current = MailboxProjection()
    selection = []
    receipts = [:]
    let opened = sources.values
    sources = [:]
    await Windows.shared.remove(self)
    for source in opened { await source.worker.close(source.inbox) }
  }

  private func invalidate() async {
    revoked = true
    await close()
  }

  private func revoke() async -> MailboxFailure {
    revoked = true
    await Windows.shared.revoke(account)
    return .deviceRevoked
  }

  private func check(_ token: UUID) throws {
    if revoked { throw MailboxFailure.deviceRevoked }
    try Task.checkCancellation()
    guard request == token, !closed else { throw MailboxFailure.cancelled }
  }

  private func open(_ worker: MailboxWorker, token: UUID) async throws -> Source {
    if let source = sources[worker.scope] { return source }
    if sources.isEmpty {
      await Windows.shared.add(self)
      try check(token)
    }
    let inbox = try await worker.open(profile: profile)
    do { try check(token) }
    catch { await worker.close(inbox); throw error }
    if let existing = sources[worker.scope] {
      await worker.close(inbox)
      try check(token)
      return existing
    }
    let source = Source(worker: worker, inbox: inbox)
    sources[worker.scope] = source
    return source
  }

  public func project(_ search: SavedSearch, online: Bool, pins: Set<MailboxProjection.PinID> = [],
    saved: @Sendable (MailboxProjection) -> Void = { _ in }) async throws -> MailboxProjection
  {
    guard search.account == account, search.profile == profile else { throw MailboxFailure.invalidated }
    return try await project(search.view, query: search.query, online: online, pins: pins, saved: saved)
  }

  private func readSaved(_ view: MailView, from source: Source, query: SavedQuery?, pins: Set<String>,
    token: UUID) async throws -> MailboxProjection
  {
    do {
      return try await source.worker.saved(view, in: source.inbox, query: query, pins: pins)
    } catch MailboxFailure.conflict {
      try check(token)
      return try await source.worker.saved(view, in: source.inbox, query: query, pins: pins)
    }
  }

  /// Publish saved matches before starting provider work. An older search never publishes over a newer one.
  public func project(_ view: MailView, query: String = "", online: Bool = false,
    pins: Set<MailboxProjection.PinID> = [],
    saved: @Sendable (MailboxProjection) -> Void = { _ in }) async throws -> MailboxProjection
  {
    guard observer == nil, !changing else { throw MailboxFailure.conflict }
    let token = UUID()
    request = token
    try check(token)
    selection = []
    current = MailboxProjection()
    let filter = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : SavedQuery(query)
    var result = MailboxProjection()
    var remote = [Source]()
    let start = ContinuousClock.now
    for worker in workers {
      if case .folder(let connection, _) = view, connection != worker.scope.connection.id { continue }
      let scope = worker.scope
      do {
        let source = try await open(worker, token: token)
        let threads = Set(pins.filter { $0.scope == scope && $0.profile == profile }.map(\.key))
        let local = try await readSaved(view, from: source, query: filter, pins: threads, token: token)
        guard var coverage = local.coverage.first else { throw MailboxFailure.unavailable }
        if online, filter != nil, !coverage.cacheOnly, !coverage.folders.isEmpty, view != .pins {
          coverage.server = .searching
          remote.append(source)
        }
        result.rows += local.rows
        result.coverage.append(coverage)
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch {
        var coverage = MailboxProjection.Coverage(scope: scope)
        coverage.failure = error as? MailboxFailure ?? .unavailable
        result.coverage.append(coverage)
      }
      try check(token)
    }
    if case .folder = view, result.coverage.isEmpty { throw MailboxFailure.invalidated }
    result.rows.sort(by: MailboxProjection.Row.newer)
    current = result
    guard !remote.isEmpty else { return result }
    saved(result)
    try await Task.sleep(until: start.advanced(by: .milliseconds(500)), clock: .continuous)
    try check(token)
    typealias Reply = (MailboxScope, [MailboxWorker.Row], MailboxProjection.Server)
    try await withThrowingTaskGroup(of: Reply.self) { group in
      for source in remote {
        group.addTask {
          let scope = source.worker.scope
          do {
            let page = try await source.worker.providerSearch(query, in: source.inbox)
            return (scope, page.rows, page.limited ? .limited : .complete)
          } catch { return (scope, [], .failed(error as? MailboxFailure ?? .unavailable)) }
        }
      }
      var seen = Set(result.rows.map(\.id))
      for try await (scope, rows, status) in group {
        if status == .failed(.deviceRevoked) {
          group.cancelAll()
          saved(MailboxProjection())
          throw await revoke()
        }
        try check(token)
        guard let index = result.coverage.firstIndex(where: { $0.scope == scope }) else { continue }
        result.coverage[index].server = status
        if case .failed(let reason) = status, [.invalidated, .locked].contains(reason) {
          result.rows.removeAll { $0.id.thread.scope == scope }
          result.coverage[index].failure = reason
          result.coverage[index].complete = false
        }
        for row in rows {
          let entry = MailboxProjection.Row(row, scope: scope, profile: profile)
          if seen.insert(entry.id).inserted { result.online.append(entry) }
        }
      }
    }
    try check(token)
    result.online.sort(by: MailboxProjection.Row.newer)
    current = result
    return result
  }

  public func reader(_ id: MailboxProjection.ID) async throws -> ReaderBody {
    try await read(id) { try await $0.reader($1, in: $2) }
  }

  package func presentation(_ id: MailboxProjection.ID, transfer: @escaping @Sendable () -> any RemoteImages)
    async throws -> MessageReader
  {
    try await read(id) { try await $0.presentation($1, in: $2, transfer: transfer) }
  }

  private func read<T: Sendable>(_ id: MailboxProjection.ID,
    load: (MailboxWorker, MailboxWorker.Row, MailboxWorker.Inbox) async throws -> T) async throws -> T
  {
    let token = request
    guard let source = sources[id.thread.scope], let row = (current.rows + current.online).first(where: { $0.id == id })
    else { throw MailboxFailure.invalidated }
    do {
      let body = try await load(source.worker, row.source, source.inbox)
      try check(token)
      return body
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    }
  }

  public func select(_ ids: Set<MailboxProjection.ID>) throws {
    guard !changing, ids.isSubset(of: current.rows.map(\.id)) else { throw MailboxFailure.invalidated }
    selection = ids
  }

  public enum Action: Sendable { case archive, trash, toggleRead }
  public struct Outcome: Sendable {
    public internal(set) var changed = 0
    public internal(set) var hasUndo = false
    public internal(set) var failures = [MailboxScope: MailboxFailure]()
  }

  private func plan(_ action: Action) -> (GmailAction, [MailboxProjection.Row])? {
    guard !changing, !closed, !selection.isEmpty else { return nil }
    var selected = current.rows.filter { selection.contains($0.id) }
    guard selected.count == selection.count else { return nil }
    let change: GmailAction
    switch action {
    case .archive: change = .archive
    case .trash: change = .trash
    case .toggleRead:
      let markRead = selected.contains { $0.message.unread }
      if markRead { selected.removeAll { !$0.message.unread } }
      change = markRead ? .read : .unread
    }
    for row in selected {
      if action == .trash {
        guard current.canTrash(row) else { return nil }
        continue
      }
      guard let status = current.coverage.first(where: { $0.scope == row.id.thread.scope }),
        !status.cacheOnly, status.failure == nil, row.message.draft != true else { return nil }
      if action == .archive && (!status.canArchive || !row.message.inView("INBOX")) { return nil }
    }
    return (change, selected)
  }

  public func offers(_ action: Action) -> Bool { plan(action) != nil }

  public func apply(_ action: Action) async throws -> Outcome {
    guard let (change, selected) = plan(action) else { throw MailboxFailure.invalidated }
    changing = true
    if observer == nil { request = UUID() }
    defer { changing = false }
    selection = []
    receipts = [:]
    var outcome = Outcome()
    typealias Part = (MailboxScope, Int, MailboxWorker.Undo?, MailboxFailure?)
    try await withThrowingTaskGroup(of: Part.self) { group in
      for (scope, rows) in Dictionary(grouping: selected, by: \.id.thread.scope) {
        guard let source = sources[scope] else { outcome.failures[scope] = .invalidated; continue }
        group.addTask {
          do {
            let undo = try await source.worker.organize(change, rows: rows.map(\.source), in: source.inbox)
            return (scope, rows.count, undo, nil)
          } catch { return (scope, 0, nil, error as? MailboxFailure ?? .unavailable) }
        }
      }
      for try await (scope, count, undo, error) in group {
        if error == .deviceRevoked { throw await revoke() }
        outcome.changed += count
        outcome.failures[scope] = error
        if !closed { receipts[scope] = undo }
      }
    }
    if receipts.values.reduce(0, { $0 + $1.count }) != outcome.changed { receipts = [:] }
    outcome.hasUndo = !receipts.isEmpty
    return outcome
  }

  public func canUndo() async -> Bool {
    guard !closed, !receipts.isEmpty else { return false }
    let checking = receipts
    for (scope, undo) in checking {
      guard let source = sources[scope] else { return false }
      do {
        guard try await source.worker.permits(undo, in: source.inbox) else { return false }
      } catch {
        if error as? MailboxFailure == .deviceRevoked { _ = await revoke() }
        return false
      }
    }
    return !closed && checking.mapValues(\.id) == receipts.mapValues(\.id)
  }

  public func undo() async throws -> Outcome {
    guard !changing, !closed, !receipts.isEmpty else { throw MailboxFailure.invalidated }
    changing = true
    if observer == nil { request = UUID() }
    defer { changing = false }
    guard await canUndo() else { throw revoked ? MailboxFailure.deviceRevoked : .unavailable }
    var outcome = Outcome()
    for (scope, undo) in receipts {
      guard let source = sources[scope] else { throw MailboxFailure.invalidated }
      do {
        try await source.worker.undo(undo, in: source.inbox)
        outcome.changed += undo.count
        receipts[scope] = nil
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch { outcome.failures[scope] = error as? MailboxFailure ?? .unavailable }
    }
    outcome.hasUndo = !receipts.isEmpty
    return outcome
  }
}

extension SearchCoordinator {
  package func recheckBodies(in scope: MailboxScope) {
    observer?.yield(.rescan(scope))
  }

  // A queued action and its provider acknowledgement publish different revisions.
  // Don't enable the next action against a result from before the acknowledgement.
  package func settleSearch(in changed: MailboxScope?) async {
    guard let observer, !closed else { return }
    for scope in sources.keys where changed == nil || changed == scope { observer.yield(.rescan(scope)) }
    let id = UUID()
    await withCheckedContinuation { continuation in
      refreshes[id] = continuation
      if case .terminated = observer.yield(.settled(id)) { refreshes.removeValue(forKey: id)?.resume() }
    }
  }

  /// Live Inbox subscriptions for both pilot hosts. Keep accepting commits from the other windows.
  package func observeInboxes(query: String = "", _ show: @MainActor @Sendable (MailboxProjection, Bool) -> Void) async throws {
    guard observer == nil else { throw MailboxFailure.conflict }
    let token = UUID()
    request = token
    try check(token)
    let (updates, sink) = AsyncStream.makeStream(of: Update.self)
    observer = sink
    defer {
      observer = nil
      sink.finish()
      for continuation in refreshes.values { continuation.resume() }
      refreshes.removeAll()
    }
    var failures = [MailboxScope: MailboxProjection.Coverage]()
    for worker in workers {
      do { sink.yield(.subscribe(try await open(worker, token: token))) }
      catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch {
        var coverage = MailboxProjection.Coverage(scope: worker.scope)
        coverage.failure = error as? MailboxFailure ?? .unavailable
        failures[worker.scope] = coverage
      }
    }
    try check(token)
    guard !sources.isEmpty else { throw MailboxFailure.unavailable }
    try await withThrowingTaskGroup(of: Void.self) { group in
      defer { group.cancelAll() }
      var subscribed = Set<UUID>()
      var latest = [MailboxScope: MailboxWorker.Snapshot]()
      let filter = query.isEmpty ? nil : SavedQuery(query)
      var matches = [MailboxScope: MailboxProjection]()
      let rank = Dictionary(uniqueKeysWithValues: workers.enumerated().map { ($0.element.scope, $0.offset) })
      for await update in updates {
        try check(token)
        switch update {
        case .settled(let id):
          refreshes.removeValue(forKey: id)?.resume()
          continue
        case .subscribe(let source):
          let inbox = source.inbox
          guard subscribed.insert(inbox.id).inserted else { continue }
          let scope = source.worker.scope
          if filter != nil {
            await source.worker.observeBodies(in: inbox) { sink.yield(.rescan(scope)) }
          }
          group.addTask {
            for await snapshot in inbox.snapshots {
              sink.yield(filter == nil ? .snapshot(snapshot) : .rescan(scope))
            }
            sink.finish()
          }
          continue
        case .snapshot(let snapshot):
          let scope = snapshot.revision.scope
          failures[scope] = nil
          latest[scope] = snapshot
          guard latest.count + failures.count == workers.count else { continue }
          current = MailboxProjection(inboxes: Array(latest.values), profile: profile, failures: Array(failures.values))
        case .rescan(let scope):
          guard let filter, let source = sources[scope] else { continue }
          do {
            matches[scope] = try await readSaved(.inboxes, from: source, query: filter, pins: [], token: token)
            failures[scope] = nil
          } catch MailboxFailure.deviceRevoked {
            throw await revoke()
          } catch MailboxFailure.conflict {
            matches[scope] = nil
            var coverage = MailboxProjection.Coverage(scope: scope)
            coverage.failure = .conflict
            failures[scope] = coverage
          }
          guard matches.count + failures.count == workers.count else { continue }
          try check(token)
          current.rows = matches.values.flatMap(\.rows)
          current.coverage = matches.values.flatMap(\.coverage) + failures.values
        }
        current.rows.sort {
          if $0.id.receivedAt != $1.id.receivedAt { return $0.id.receivedAt > $1.id.receivedAt }
          let left = $0.id.thread.scope, right = $1.id.thread.scope
          if left != right { return rank[left, default: 0] < rank[right, default: 0] }
          return $0.id.message < $1.id.message
        }
        let ready = await canUndo()
        try check(token)
        await show(current, ready)
      }
    }
    try check(token)
  }

  public func reconnect() async throws -> [MailboxScope: MailboxFailure] {
    var failures = [MailboxScope: MailboxFailure]()
    for worker in workers {
      try check(request)
      do {
        try await worker.reconnect()
        if let observer, sources[worker.scope] == nil {
          let source = try await open(worker, token: request)
          observer.yield(.subscribe(source))
        }
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch { failures[worker.scope] = error as? MailboxFailure ?? .unavailable }
    }
    return failures
  }
}
