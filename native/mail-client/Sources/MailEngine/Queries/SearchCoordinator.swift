import Foundation
import MailDomain

/// One per window and query. Workers are shared. Results and subscriptions are not, and the
/// window's queries share its `WindowUndo`.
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

  struct Source: Sendable {
    let worker: MailboxWorker
    let inbox: MailboxWorker.Inbox
  }

  /// What a mailbox saved and how often it published that.
  private typealias Publication = (revision: Int, publication: Int)

  private enum Update: Sendable {
    case subscribe(Source)
    // The saved bodies of the messages in `gone` are, or any of them can have changed.
    case rescan(MailboxScope, gone: Set<String>? = nil)
    // A search can list what it finds in the saved bodies it has read. It can still read `more`.
    // Those that `failed` it does not read again.
    case bodies(MailboxScope, more: Bool, failed: Set<String> = [])
    // A server answered before the search first listed saved mail.
    case listed
    case settled(UUID, [MailboxScope: Publication])
    case snapshot(MailboxWorker.Snapshot)
    case observePeers
    case peer(MailboxProjection.Coverage, openFailed: Bool = false)
    case older(MailboxProjection.Page)
    // The failure is that of a later page, after those found.
    case answered(
      MailboxScope, UUID, Result<(MailboxWorker.Found, MailboxFailure?), MailboxFailure>)
    case searchAgain, searchMore
    case pins, openAgain
    // A read of a message, or of the saved bodies for this search, found that its mailbox is locked.
    case locked(MailboxScope, readingBodies: Bool = false)
  }

  // One mail server's part of a live search. A reply that names another one is stale.
  struct Answer {
    var id = UUID()
    var server = MailboxProjection.Server.searching
    var found: MailboxWorker.Found?
    var rows = [MailboxWorker.Row]()
    // Whether this device has each match's body, by message ID. A failed read has no entry.
    var bodies = [String: Bool]()
    var bodiesChanged = false
    var revision = -1
    var stale = false
    // The view the search was sent from. Its answer can come before the saved mail is read.
    var view: MailboxProjection.Coverage?
    // Whether `found` answers the latest request, and not the one before it.
    var current = false
    // The request for the next page while it is sent, or its failure. `found` keeps its place.
    var page: MailboxProjection.Server?
  }

  // How a live search waits for typing to pause. Tests end the pause themselves.
  @TaskLocal static var pause: @Sendable (ContinuousClock.Instant) async throws -> Void = {
    try await Task.sleep(until: $0, clock: .continuous)
  }

  private var view: MailboxSelection = .inboxes
  private var observer: AsyncStream<Update>.Continuation?
  private var refreshes = [UUID: CheckedContinuation<Void, Never>]()
  private let workers: [MailboxWorker]
  // The Profile's other connections, which a move may target but this window never lists.
  private let peers: [MailboxWorker]
  private nonisolated let account: MailboxScope.Account
  private let profile: String
  private var request = UUID()
  private var closed = false
  private var revoked = false
  private(set) var sources = [MailboxScope: Source]()
  private var current = MailboxProjection()
  public private(set) var selection = Set<MailboxProjection.ID>()
  private let latest: WindowUndo
  private var changing = false
  // A message opened outside the list, looked up again whenever its connection changes.
  private struct Holding: Equatable {
    let scope: MailboxScope
    let id: String
    let thread: Bool
  }
  private var holding: Holding? { didSet { if holding == nil { heldMatch = nil } } }
  // The mail server's answer for a held message that this device has not saved.
  private var heldMatch: MailboxWorker.Found?
  private var held = [MailboxProjection.Row]()
  // The revision of the last completed lookup. Nil when one failed since, so nothing waits for it.
  private var heldRevision: Int?
  private var holds = 0
  private(set) var answers = [MailboxScope: Answer]()
  // How many replies have joined the window's updates, stale ones too. Tests wait for them.
  private(set) var replies = [MailboxScope: Int]()
  // Where this search first found each message, by its ID. An answer can be lost and asked again.
  private var places = [MailboxScope: [String: String?]]()

  public init(
    account: MailboxScope.Account, profile: String, workers: [MailboxWorker],
    peers: [MailboxWorker] = []
  ) throws {
    try self.init(
      account: account, profile: profile, workers: workers, peers: peers, undo: WindowUndo())
  }

  /// Only searches of one mailbox in one window and Profile share `undo`.
  package init(
    account: MailboxScope.Account, profile: String, workers: [MailboxWorker],
    peers: [MailboxWorker], undo: WindowUndo
  ) throws {
    self.account = account
    latest = undo
    self.profile = profile
    func owned(_ worker: MailboxWorker) -> Bool {
      worker.scope.account == account && worker.owner.profile == profile
        && (worker.scope.profile ?? profile) == profile
    }
    self.workers = workers.filter(owned)
    let listed = Set(self.workers.map { $0.scope.connection.id })
    self.peers = peers.filter { owned($0) && !listed.contains($0.scope.connection.id) }
    let all = self.workers + self.peers
    guard !profile.isEmpty, Set(all.map { $0.scope.connection.id }).count == all.count
    else { throw MailboxFailure.invalidated }
  }

  public func close() async {
    closed = true
    observer?.finish()
    request = UUID()
    current = MailboxProjection()
    selection = []
    holding = nil
    held = []
    answers = [:]
    places = [:]
    let opened = sources.values
    sources = [:]
    await Windows.shared.remove(self)
    for source in opened { await source.worker.close(source.inbox) }
  }

  private func invalidate() async {
    revoked = true
    _ = await latest.begin()
    await close()
    for worker in workers + peers { worker.forgetTexts() }
  }

  /// A list of the same view, read from saved mail, once a search has closed this one. A command
  /// that this list was asked for can still run on it.
  package func reopened() async throws -> SearchCoordinator? {
    guard closed || observer == nil, !revoked else { return nil }
    let list = try SearchCoordinator(
      account: account, profile: profile, workers: workers, peers: peers, undo: latest)
    do { _ = try await list.project(view) } catch {
      await list.close()
      throw error
    }
    return list
  }

  /// Private Sync can learn of a removed device while no window is reading mail.
  static func revokeWindows(of account: MailboxScope.Account) async {
    await Windows.shared.revoke(account)
  }

  private func revoke() async -> MailboxFailure {
    revoked = true
    await Windows.shared.revoke(account)
    return .deviceRevoked
  }

  /// Withdraws a mailbox that a reader found locked, or every window once this device was removed.
  package func withdraw(_ scope: MailboxScope, after failure: MailboxFailure) async {
    if failure == .deviceRevoked {
      _ = await revoke()
    } else if !closed {
      observer?.yield(.locked(scope))
    }
  }

  private func check(_ token: UUID) throws {
    if revoked { throw MailboxFailure.deviceRevoked }
    try Task.checkCancellation()
    guard request == token, !closed else { throw MailboxFailure.cancelled }
  }

  private func open(_ worker: MailboxWorker, locally: Bool = false, token: UUID) async throws
    -> Source
  {
    if let source = sources[worker.scope] { return source }
    if sources.isEmpty {
      await Windows.shared.add(self)
      try check(token)
    }
    await latest.follow(worker)
    let inbox = try await worker.open(profile: profile, undo: latest, locally: locally)
    do { try check(token) } catch { await worker.close(inbox); throw error }
    if let existing = sources[worker.scope] {
      await worker.close(inbox)
      try check(token)
      return existing
    }
    let source = Source(worker: worker, inbox: inbox)
    sources[worker.scope] = source
    return source
  }

  /// Withdraws a server's answer with its mailbox, and asks the server once the mailbox is ready.
  /// Asks again when the answer missed a change, as a deletion before history expired. The earlier
  /// matches stay meanwhile.
  private func ask(
    _ query: String, in status: MailboxProjection.Coverage, due: ContinuousClock.Instant,
    pausing group: inout ThrowingTaskGroup<Void, any Error>
  ) {
    let scope = status.scope
    guard let source = sources[scope], status.failure == nil, !status.cacheOnly,
      !status.folders.isEmpty, !status.dropped
    else {
      answers[scope] = nil
      return
    }
    var answer = answers[scope] ?? Answer(stale: true)
    guard answer.stale else { return }
    let id = UUID()
    answer.id = id
    answer.stale = false
    answer.current = false
    answer.server = .searching
    answer.page = nil
    answer.view = status
    answers[scope] = answer
    group.addTask {
      try await Self.pause(due)
      await self.send(query, to: source, id: id)
    }
  }

  /// A request already sent runs to completion. A closed search discards its answer.
  private func send(_ query: String, to source: Source, id: UUID) {
    let scope = source.worker.scope
    guard let answer = answers[scope], answer.id == id else { return }
    let earlier = answer.page == nil ? nil : answer.found
    // A server asked again sends as many pages as it had, so that their matches stay.
    let pages = earlier == nil ? answer.found?.pages ?? 1 : 1
    Task {
      let result: Result<(MailboxWorker.Found, MailboxFailure?), MailboxFailure>
      do {
        var found = try await source.worker.find(query, after: earlier, in: source.inbox)
        var failure: MailboxFailure?
        // A newer search for this mailbox reads its own pages.
        while failure == nil, found.pages < pages, found.next != nil, answers[scope]?.id == id {
          do {
            found.append(try await source.worker.find(query, after: found, in: source.inbox))
          } catch let error as MailboxFailure where [.deviceRevoked, .locked].contains(error) {
            throw error
          } catch {
            failure = error as? MailboxFailure ?? .unavailable
          }
        }
        result = .success((found, failure))
      } catch MailboxFailure.deviceRevoked {
        // This also closes the account's other windows, even when this search has ended.
        _ = await revoke()
        return
      } catch {
        result = .failure(error as? MailboxFailure ?? .unavailable)
      }
      replies[scope, default: 0] += 1
      observer?.yield(.answered(scope, id, result))
    }
  }

  /// Try Again asks this server again.
  private func fail(_ scope: MailboxScope, _ reason: MailboxFailure) {
    answers[scope]?.found = nil
    answers[scope]?.rows = []
    answers[scope]?.page = nil
    answers[scope]?.server = .failed(reason)
  }

  /// Follows the mailbox's commits, so that a found message opens and shows its latest state.
  /// Returns false when the mailbox could not be read. While this search reads the saved bodies, the
  /// answer does not wait for those of its own matches.
  private func refreshAnswer(
    _ scope: MailboxScope, revision: Int?, readingBodies: Bool, token: UUID
  ) async throws -> Bool {
    guard let answer = answers[scope], let found = answer.found, let source = sources[scope],
      answer.revision < revision ?? 0 || answer.bodiesChanged
    else { return true }
    do {
      let latest = try await source.worker.list(
        found, in: source.inbox, readingBodies: readingBodies)
      try check(token)
      answers[scope]?.found = latest.found
      answers[scope]?.rows = latest.rows
      answers[scope]?.bodies = latest.bodies
      answers[scope]?.bodiesChanged = false
      if answer.revision >= 0, latest.missed || answer.stale || !answer.current {
        // Until the server answers again, a match that has left the list does not return to it.
        let shown = Set(answer.rows.map(\.message.id))
        answers[scope]?.rows.removeAll { !shown.contains($0.message.id) }
      }
      answers[scope]?.revision = latest.revision
      if latest.missed { answers[scope]?.stale = true }
      if answer.current { answers[scope]?.server = found.limited ? .limited : .complete }
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    } catch MailboxFailure.conflict {
      // The commit that overtook this read publishes the snapshot that repeats it.
      try check(token)
    } catch {
      try check(token)
      fail(scope, error as? MailboxFailure ?? .unavailable)
      return false
    }
    return true
  }

  private func includes(_ worker: MailboxWorker, in view: MailboxSelection) -> Bool {
    if case .folder(let connection, _) = view { return worker.scope.connection.id == connection }
    return true
  }

  private func localMail(
    _ view: MailboxSelection, source: Source, filter: SavedQuery?,
    pins: Set<MailboxProjection.PinID>,
    token: UUID, pages: Int = 0, previous: MailboxProjection? = nil,
    bodies: MailboxWorker.BodySearch = .all, locally: Bool = false, whole: Bool = false,
    openResult: @MainActor @Sendable () async -> MailboxProjection.ID? = { nil }
  ) async throws -> MailboxProjection {
    let scope = source.worker.scope
    let threads = Set(pins.filter { $0.scope == scope && $0.profile == profile }.map(\.key))
    for attempt in 0...1 {
      try check(token)
      do {
        var query = filter
        if query?.unreadOnly == true, let id = await openResult(),
          previous?.rows.contains(where: { $0.id == id }) == true
        {
          query?.openResult = id
        }
        let result = try await source.worker.saved(
          view, in: source.inbox, query: query, pins: threads,
          pages: pages, previous: previous, bodies: bodies, locally: locally,
          whole: whole)
        // Mail that was saved since then is listed only after the server's check.
        if locally, result.coverage.first?.revision != previous?.coverage.first?.revision {
          return try await localMail(
            view, source: source, filter: filter, pins: pins, token: token, pages: pages,
            previous: previous, bodies: bodies, openResult: openResult)
        }
        return result
      } catch MailboxFailure.conflict where attempt == 0 { continue }
    }
    throw MailboxFailure.conflict
  }

  public func project(
    _ search: SavedSearch, online: Bool, pins: Set<MailboxProjection.PinID> = [],
    saved: @Sendable (MailboxProjection) -> Void = { _ in }
  ) async throws -> MailboxProjection {
    guard search.account == account, search.profile == profile else {
      throw MailboxFailure.invalidated
    }
    return try await project(
      search.view, query: search.query, online: online, pins: pins, saved: saved)
  }

  /// Publish saved matches before starting provider work. An older search never publishes over a newer one.
  public func project(
    _ view: MailboxSelection, query: String = "", online: Bool = false,
    pins: Set<MailboxProjection.PinID> = [],
    saved: @Sendable (MailboxProjection) -> Void = { _ in }
  ) async throws -> MailboxProjection {
    guard observer == nil, !changing else { throw MailboxFailure.conflict }
    let token = UUID()
    request = token
    try check(token)
    self.view = view
    selection = []
    current = MailboxProjection()
    let filter =
      query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : SavedQuery(query)
    var result = MailboxProjection()
    var remote = [Source]()
    let start = ContinuousClock.now
    for worker in workers {
      guard includes(worker, in: view) else { continue }
      do {
        let source = try await open(worker, token: token)
        let local = try await localMail(
          view, source: source, filter: filter, pins: pins, token: token)
        guard var coverage = local.coverage.first else { throw MailboxFailure.unavailable }
        if online, filter != nil, !coverage.cacheOnly, !coverage.folders.isEmpty,
          !view.isProductOwned
        {
          coverage.server = .searching
          remote.append(source)
        }
        result.rows += local.rows
        result.coverage.append(coverage)
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch {
        result.coverage.append(await worker.unreadable(error))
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
          let entry = MailboxProjection.Row(row, scope: scope, profile: profile, found: true)
          if seen.insert(entry.id).inserted { result.online.append(entry) }
        }
      }
    }
    try check(token)
    result.online.sort(by: MailboxProjection.Row.newer)
    current = result
    return result
  }

  /// All saved mail of a view, whatever the window's list has revealed, so that scrolling does not
  /// change a Mail View's count. It reads every saved page: call it once changes settle, not per
  /// row. Coverage says which connections are missing or still downloading history.
  public func savedMail(_ view: MailboxSelection, pins: Set<MailboxProjection.PinID> = [])
    async throws -> MailboxProjection
  {
    let token = request
    var parts = [MailboxProjection]()
    for worker in workers where includes(worker, in: view) {
      do {
        let source = try await open(worker, token: token)
        parts.append(
          try await localMail(
            view, source: source, filter: nil, pins: pins, token: token, pages: .max))
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch MailboxFailure.conflict {
        throw MailboxFailure.conflict
      } catch {
        try check(token)
        parts.append(
          .init(unreadable: await worker.unreadable(error)))
      }
    }
    try check(token)
    return MailboxProjection(parts: parts, subscription: token, pages: 0)
  }

  public func reader(_ id: MailboxProjection.ID) async throws -> ReaderBody {
    try await text(id).body
  }

  /// A message's text alone, and why the list of its files is missing.
  package func text(_ id: MailboxProjection.ID, keeping shown: ReaderBody? = nil) async throws
    -> (body: ReaderBody, listFailure: MailboxFailure?)
  {
    try await read(id) { try await $0.text($1, in: $2, keeping: shown) }
  }

  /// Whether this window is about to list `row` from a later change. It reads and publishes nothing:
  /// a snapshot would make a search ask the backend, which must not learn that a link was used.
  package func follows(_ row: MailboxProjection.Row) async -> Bool {
    guard let revision = row.readerRevision, let source = sources[row.id.thread.scope] else {
      return false
    }
    return await source.worker.published(after: revision)
  }

  // A local commit can invalidate a reader request before its snapshot reaches the window.
  // An expunged IMAP message also reports invalidation, even with no new local revision.
  package func refreshIfSuperseded(_ row: MailboxProjection.Row) async -> Bool {
    guard let revision = row.readerRevision else { return false }
    return await superseded(row.id.thread.scope, since: revision)
  }

  private func superseded(_ scope: MailboxScope, since revision: Int) async -> Bool {
    guard let source = sources[scope] else { return false }
    let token = request
    do {
      let (saved, _, _) = try await source.worker.savedState(view, in: source.inbox)
      return saved.revision.number > revision
    } catch MailboxFailure.deviceRevoked {
      _ = await revoke()
      return false
    } catch MailboxFailure.locked {
      if request == token { observer?.yield(.locked(scope)) }
      return false
    } catch MailboxFailure.conflict {
      // Another commit overtook this read as well.
      return await source.worker.savedRevision > revision
    } catch { return false }
  }

  package func presentation(
    _ id: MailboxProjection.ID, refreshing previous: MessageReader? = nil,
    actions: Bool = true, calendar: String? = nil, keeping text: ReaderBody? = nil,
    transfer: @escaping @Sendable () -> any RemoteImages
  )
    async throws -> MessageReader
  {
    if let previous {
      func refresh() async throws -> MessageReader {
        try await read(id) { _, row, inbox in
          try await previous.follow(row, in: inbox)
          return previous
        }
      }
      // Recheck the latest row once without downloading the message again.
      do { return try await refresh() } catch MailboxFailure.invalidated, MailboxFailure.conflict,
        MailboxFailure.unavailable
      {
        try Task.checkCancellation()
        return try await refresh()
      }
    }
    return try await read(id) { worker, row, inbox in
      try await worker.presentation(
        row, in: inbox, actions: actions, calendar: calendar, keeping: text,
        transfer: transfer)
    }
  }

  /// The other saved messages of an open message's Thread, newest first.
  package func companions(of row: MailboxProjection.Row) async throws -> [MailboxProjection.Row] {
    try await read(row) { worker, _, inbox in try await worker.companions(of: row, in: inbox) }
  }

  /// The text of a message that `companions` read.
  package func text(_ row: MailboxProjection.Row, keeping shown: ReaderBody? = nil) async throws
    -> (body: ReaderBody, listFailure: MailboxFailure?)
  {
    try await read(row) { try await $0.text($1, in: $2, keeping: shown) }
  }

  /// Opens a message that `companions` read, or follows it to its row there.
  package func presentation(
    _ row: MailboxProjection.Row, refreshing previous: MessageReader? = nil,
    actions: Bool = true, calendar: String? = nil, keeping text: ReaderBody? = nil,
    transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    try await read(row) { worker, row, inbox in
      guard let previous else {
        return try await worker.presentation(
          row, in: inbox, actions: actions, calendar: calendar, keeping: text,
          transfer: transfer)
      }
      try await previous.follow(row, in: inbox)
      return previous
    }
  }

  private func read<T: Sendable>(
    _ id: MailboxProjection.ID,
    load: (MailboxWorker, MailboxWorker.Row, MailboxWorker.Inbox) async throws -> T
  ) async throws -> T {
    guard let row = current.row(id) else { throw MailboxFailure.invalidated }
    return try await read(row, load: load)
  }

  private func read<T: Sendable>(
    _ row: MailboxProjection.Row,
    load: (MailboxWorker, MailboxWorker.Row, MailboxWorker.Inbox) async throws -> T
  ) async throws -> T {
    let token = request
    guard let source = sources[row.id.thread.scope] else { throw MailboxFailure.invalidated }
    do {
      let body = try await load(source.worker, row.source, source.inbox)
      try check(token)
      return body
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    } catch MailboxFailure.locked {
      // The lock concerns the whole window, also when nobody waits for this message any more.
      if request == token, !closed { observer?.yield(.locked(row.id.thread.scope)) }
      try check(token)
      throw MailboxFailure.locked
    }
  }

  public func select(_ ids: Set<MailboxProjection.ID>) throws {
    guard !changing, ids.allSatisfy({ current.row($0) != nil }) else {
      throw MailboxFailure.invalidated
    }
    selection = ids
  }

  /// `restore` moves mail out of Trash or Spam into the Inbox. From Spam it is Not Spam.
  /// `star` sets or removes the provider's star, whatever the message has now.
  public enum Action: Sendable, Equatable {
    case archive, trash, spam, restore, toggleRead, star(Bool), move(String)

    /// Whether the change leaves the message in its place.
    var stays: Bool {
      switch self {
      case .toggleRead, .star: true
      default: false
      }
    }
  }
  public struct Outcome: Sendable {
    public internal(set) var changed = 0
    public internal(set) var hasUndo = false
    public internal(set) var failures = [MailboxScope: MailboxFailure]()
    /// The mailboxes that saved the change, which `send` still has to send.
    var saved = [MailboxWorker]()
  }

  private func plan(_ action: Action, in saved: MailboxProjection? = nil) -> (
    GmailAction, [MailboxProjection.Row]
  )? {
    let current = saved ?? current
    guard !changing, !closed, !selection.isEmpty else { return nil }
    var selected = current.savedRows.filter { selection.contains($0.id) }
    guard selected.count == selection.count else { return nil }
    if action == .toggleRead, selected.contains(where: \.message.unread) {
      selected.removeAll { !$0.message.unread }
    }
    guard let change = selected.first.flatMap({ current.change(action, $0, in: view) })
    else { return nil }
    switch action {
    case .archive, .toggleRead: break
    case .star: guard selected.allSatisfy(current.takesStar) else { return nil }
    case .trash: return selected.allSatisfy(current.canTrash) ? (change, selected) : nil
    case .spam: return selected.allSatisfy(current.canSpam) ? (change, selected) : nil
    case .restore:
      let role = selected.first.flatMap(current.removed)
      return selected.allSatisfy { current.removed($0) == role && current.canRestore($0) }
        ? (change, selected) : nil
    case .move(let destination):
      guard selected.count == 1, let row = selected.first,
        current.destinations(for: row).contains(where: { $0.id == destination })
      else { return nil }
    }
    for row in selected {
      guard current.takesFlags(row) else { return nil }
      if action == .archive && !current.canArchive(row) { return nil }
    }
    return (change, selected)
  }

  public func offers(_ action: Action) -> Bool { plan(action) != nil }

  /// Runs one message's command. The mailbox refuses it on a list from before a later commit, such
  /// as the provider's reply to the change before it. It then runs again on the new list, which
  /// refuses it if the message no longer offers it. It gives up once the mailbox saves nothing more
  /// that could have caused the refusal.
  private func onCurrentList(
    _ id: MailboxProjection.ID, _ command: () async throws -> Outcome
  ) async throws -> Outcome {
    let scope = id.thread.scope
    var attempts = 0, started = await savedRevision(in: scope)
    while true {
      // The list can lose the message meanwhile, as when its reader closes, or show only the mail
      // server's match. The command follows the saved copy.
      func saved() -> Bool { current.savedRows.contains { $0.id == id } }
      // Read first, so that a commit which overtakes that search is not missed.
      var revision = await savedRevision(in: scope)
      if !saved(), let source = sources[scope],
        let row = try await savedCopy(of: id, in: source),
        !saved()
      {
        current.held.append(row)
      }
      if let listed = current.row(id)?.readerRevision { revision = min(revision, listed) }
      let refused: Outcome?
      var failure = MailboxFailure.invalidated
      do {
        let outcome = try await command()
        // Spam reads the whole Thread first, and a commit during that read is a conflict.
        guard let failed = outcome.failures[scope], [.invalidated, .conflict].contains(failed)
        else { return outcome }
        refused = outcome
      } catch MailboxFailure.invalidated { refused = nil } catch MailboxFailure.conflict {
        // So is one while a Move reads the queue.
        refused = nil
        failure = .conflict
      }
      attempts += 1
      // Counted from before the list was read, because a save during that read also refuses it.
      let saved = await savedRevision(in: scope), overtaken = saved > started
      started = saved
      guard attempts < 4 || overtaken, observer != nil,
        await superseded(scope, since: revision)
      else {
        guard let refused else { throw failure }
        return refused
      }
      await settleActions(in: scope)
    }
  }

  package func savedRevision(in scope: MailboxScope) async -> Int {
    await workers.first { $0.scope == scope }?.savedRevision ?? 0
  }

  private func savedCopy(of id: MailboxProjection.ID, in source: Source) async throws
    -> MailboxProjection.Row?
  {
    do {
      return try await source.worker.located(id.message, thread: false, in: source.inbox)
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    } catch { return nil }
  }

  public struct MoveTarget: Sendable, Hashable {
    public let scope: MailboxScope
    // The folder or label ID, and the name the picker shows.
    public let folder, name: String
  }

  // The selected message's folders in this Profile's other connections, where both providers
  // support a cross-provider move (ADR 0011: capabilities, not provider names).
  public func moveTargets() async -> [MoveTarget] {
    guard let (row, source) = moving(), await source.worker.sendsCopies() else { return [] }
    var targets = [MoveTarget]()
    for worker in workers + peers where worker.scope != row.id.thread.scope && worker.takesCopies {
      targets += await worker.copyFolders().map {
        MoveTarget(scope: worker.scope, folder: $0.id, name: $0.name)
      }
    }
    return targets
  }

  package func move(
    _ id: MailboxProjection.ID, to target: MoveTarget, report: (@Sendable () -> Void)? = nil
  ) async throws -> Outcome {
    try await onCurrentList(id) {
      try select([id])
      return try await move(to: target, report: report)
    }
  }

  /// `report` hears of a permanent refusal, which can arrive after this list has closed. Without it,
  /// the list does.
  public func move(
    to target: MoveTarget, report: (@Sendable () -> Void)? = nil
  ) async throws -> Outcome {
    guard let (row, source) = moving(),
      let worker = (workers + peers).first(where: { $0.scope == target.scope })
    else { throw MailboxFailure.invalidated }
    changing = true
    if observer == nil { request = UUID() }
    defer { changing = false }
    selection = []
    let change = await latest.begin()
    do {
      try await source.worker.sendChange(to: row.source)
      let id = try await source.worker.transfer(
        row.source, in: source.inbox, to: worker, folder: target.folder, report: report)
      await latest.finish(change, .init(id: id, source: source.worker, target: worker))
      release(row.id)
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    }
    var outcome = Outcome()
    outcome.changed = 1
    outcome.hasUndo = true
    outcome.saved = [source.worker]
    return outcome
  }

  private func moving() -> (MailboxProjection.Row, Source)? {
    guard !changing, !closed, selection.count == 1,
      let row = current.savedRows.first(where: { selection.contains($0.id) }),
      !row.found, !current.mayBeDraft(row),
      row.message.inView("INBOX"),
      let status = current.coverage.first(where: { $0.scope == row.id.thread.scope }),
      !status.cacheOnly, status.failure == nil, let source = sources[row.id.thread.scope]
    else { return nil }
    return (row, source)
  }

  /// A reader command names the change offered when the person chose it. An automatic read
  /// may have made that same change while the command waited for the mailbox. `unread` is the state
  /// a menu offered it for, when `row` can be newer.
  package func apply(
    _ action: Action, to row: MailboxProjection.Row, removed: MailboxSelection.Role?,
    unread: Bool? = nil, reportSpamFailure: @Sendable @escaping () -> Void
  ) async throws -> Outcome {
    try await onCurrentList(row.id) {
      let offered = unread ?? row.message.unread
      if action == .toggleRead, let latest = current.row(row.id), latest.message.unread != offered {
        guard offered, let source = sources[row.id.thread.scope] else { return Outcome() }
        do {
          let claim = try await source.worker.claimRead(
            row.id.message, in: source.inbox, report: reportSpamFailure)
          if claim == .claimed { return Outcome() }
        } catch MailboxFailure.deviceRevoked {
          throw await revoke()
        }
        // The automatic read has settled, and this list can be older than its refusal.
        await settleActions(in: row.id.thread.scope)
        guard observer != nil, !closed else {
          // Nothing keeps this list current. If the saved message is still as it was offered, a
          // new list runs the command.
          let saved = try await savedCopy(of: row.id, in: source)
          if let saved, saved.message.unread != offered { return Outcome() }
          throw MailboxFailure.invalidated
        }
        guard current.row(row.id)?.message.unread == offered else { return Outcome() }
      }
      // Not Spam moves the whole Thread and Move to Inbox one message, so neither becomes the
      // other. `removed` is the role offered: an IMAP folder can change roles while this waits.
      if action == .restore, let latest = current.row(row.id),
        current.removed(latest) != removed
      {
        throw MailboxFailure.invalidated
      }
      // Another window can have moved the message out of the label that this Move takes it from.
      // It would then leave the Inbox instead.
      if case .move = action, let latest = current.row(row.id),
        current.moveSource(latest, in: view) != current.moveSource(row, in: view)
      {
        throw MailboxFailure.invalidated
      }
      try select([row.id])
      return try await apply(action, reportSpamFailure: reportSpamFailure)
    }
  }

  /// One change of several messages, on whichever list it has reached.
  private struct Batch {
    let action: Action
    /// The messages that Mark as Read changes. It is empty for Mark as Unread.
    var unread: Set<MailboxProjection.ID>
    /// The picked messages that only an automatic read still being sent showed as read.
    let reads: [MailboxProjection.ID: String]
    /// The messages still to change.
    var left: [MailboxProjection.Row]
    /// What to change instead of the listed rows, in a mailbox whose list has lost one of them.
    var copies = [MailboxProjection.ID: MailboxProjection.Row]()
    /// What the mailboxes of those copies offer.
    var coverage = [MailboxProjection.Coverage]()
    var total = Outcome()
    var change: UUID?
    var receipts = [MailboxScope: WindowUndo.Receipt]()
    /// Whether a mailbox can have saved messages that nobody has counted.
    var unconfirmed = false
    /// Why messages that are no longer in `left` were not changed. Asking again changes nothing here.
    var missed = [MailboxScope: MailboxFailure]()

    /// The list as saved. A copy can be newer than its row and no longer offer the change.
    func saved(_ list: MailboxProjection) -> MailboxProjection {
      var list = list
      list.rows = list.rows.map { copies[$0.id] ?? $0 }
      list.online = list.online.map { $0.found ? $0 : copies[$0.id] ?? $0 }
      list.held = list.held.map { copies[$0.id] ?? $0 }
      list.coverage = list.coverage.map { old in coverage.first { $0.scope == old.scope } ?? old }
      return list
    }

    mutating func fail(_ failure: MailboxFailure?) {
      for row in left { total.failures[row.id.thread.scope] = failure }
    }
  }

  /// Changes several messages as one change with one Undo. Each mailbox saves its own messages
  /// together. One that refuses them on a list from before a later commit is asked again on the new
  /// list, as `onCurrentList` does for one message. Once a search has closed this list, the messages
  /// still to change follow on all saved mail of the same view, which has the ones that scrolling
  /// revealed. A message that left the view meanwhile, or already has the read state asked for,
  /// stays as it is. `reads` has the automatic reads of the list that the person chose from.
  package func apply(
    _ action: Action, to rows: [MailboxProjection.Row],
    reads: [MailboxScope: [String: String]] = [:],
    report: @escaping @Sendable (MailboxScope) -> Void
  ) async throws -> Outcome {
    let unread = Set(rows.filter(\.message.unread).map(\.id))
    let automatic = rows.reduce(into: [MailboxProjection.ID: String]()) {
      if !unread.contains($1.id) { $0[$1.id] = reads[$1.id.thread.scope]?[$1.id.message] }
    }
    // Mark as Read leaves a message that someone had read, even if another window has since marked
    // it unread.
    let left = rows.filter {
      action != .toggleRead || unread.isEmpty || unread.contains($0.id) || automatic[$0.id] != nil
    }
    var batch = Batch(action: action, unread: unread, reads: automatic, left: left)
    try await advance(&batch, report: report)
    var attempts = 0
    // What is saved keeps its Undo if no new list opens.
    while !batch.left.isEmpty, attempts < 4, let list = try? await reopened() {
      attempts += 1
      do {
        try await list.showAll(pins: Set(rows.map(\.pin)))
        try await list.advance(&batch, report: report)
      } catch MailboxFailure.conflict {
        // A commit overtook the read.
        batch.fail(.conflict)
      } catch {
        await list.close()
        throw error
      }
      await list.close()
    }
    batch.total.failures.merge(batch.missed) { $1 }
    if let change = batch.change {
      await keep(batch.unconfirmed ? [:] : batch.receipts, of: change, in: &batch.total)
    }
    return batch.total
  }

  private func advance(
    _ batch: inout Batch, report: @escaping @Sendable (MailboxScope) -> Void
  ) async throws {
    var attempts = 0
    while true {
      // A closed list is empty, which says nothing about its messages.
      guard !closed else { return batch.fail(.invalidated) }
      batch.fail(nil)
      if batch.action == .toggleRead, !batch.unread.isEmpty {
        // Another window can open a message meanwhile, whose automatic read then needs a claim too.
        var asked = [MailboxProjection.ID: Int]()
        repeat {
          try await holdUnlisted(&batch)
        } while try await claimReads(&batch, asked: &asked, report: report)
      } else {
        try await holdUnlisted(&batch)
      }
      guard !closed else { continue }
      let saved = batch.saved(current)
      batch.left = batch.left.filter { picked in
        guard let row = saved.savedRows.first(where: { $0.id == picked.id })
        else { return false }
        return batch.action != .toggleRead || row.message.unread != batch.unread.isEmpty
      }
      for status in saved.coverage where status.cacheOnly {
        let count = batch.left.count
        batch.left.removeAll { $0.id.thread.scope == status.scope }
        if batch.left.count < count { batch.missed[status.scope] = .unavailable }
      }
      guard !batch.left.isEmpty else { return }
      attempts += 1
      do {
        // Each mailbox makes its own part, even when another one cannot.
        let parts = Dictionary(grouping: batch.left.map(\.id), by: \.thread.scope)
        let ready = try parts.filter {
          try select(Set($0.value))
          return plan(batch.action, in: saved) != nil
        }
        try select(Set(ready.values.joined()))
        guard let (kind, selected) = plan(batch.action, in: saved)
        else { throw MailboxFailure.invalidated }
        changing = true
        if observer == nil { request = UUID() }
        defer { changing = false }
        selection = []
        let change = batch.change ?? UUID()
        var (part, receipts, unconfirmed) = try await organize(
          batch.action, kind, selected, of: change, together: true, report: report)
        // The change before keeps its Undo if storage refused all of this one. Otherwise Undo could
        // reverse that one while the list shows this one as the latest.
        if unconfirmed { batch.unconfirmed = true }
        if batch.change == nil, part.changed > 0 || unconfirmed {
          batch.change = await latest.begin(change)
        }
        for scope in parts.keys where ready[scope] == nil { part.failures[scope] = .invalidated }
        batch.total.changed += part.changed
        batch.total.saved += part.saved
        batch.receipts.merge(receipts) { $1 }
        batch.total.failures.merge(part.failures) { $1 }
        batch.left.removeAll {
          let failure = part.failures[$0.id.thread.scope]
          return failure != .invalidated && failure != .conflict
        }
      } catch MailboxFailure.invalidated { batch.fail(.invalidated) }
      guard !batch.left.isEmpty, attempts < 4, observer != nil, !closed else { return }
      await settleActions(in: nil)
    }
  }

  private func savedRow(_ id: MailboxProjection.ID) -> MailboxProjection.Row? {
    current.savedRows.first { $0.id == id }
  }

  /// A search can lose a picked message that its view still has, as `is:unread` does once the
  /// message is read. The change then follows the saved copy, as for one message. The mailbox takes
  /// rows of one revision only, so its other messages follow their saved copies too.
  private func holdUnlisted(_ batch: inout Batch) async throws {
    batch.copies = [:]
    batch.coverage = []
    // The mailboxes read, each with what kept it from answering.
    var read = [MailboxScope: MailboxFailure?]()
    // The list can change during each read, so what it has lost is asked again.
    func next() -> MailboxScope? {
      let listed = Set(current.listedSaved.map(\.id))
      return batch.left.first {
        !listed.contains($0.id) && !read.keys.contains($0.id.thread.scope)
      }?.id.thread.scope
    }
    while !closed, let scope = next() {
      let rows = batch.left.filter { $0.id.thread.scope == scope }
      var saved: MailboxProjection?, attempts = 0
      var failure = current.coverage.first { $0.scope == scope }?.failure ?? .unavailable
      // Only the list's observer opens a mailbox, because it also follows its changes.
      while let source = sources[scope], saved == nil, attempts < 4 {
        attempts += 1
        do {
          saved = try await localMail(
            view, source: source, filter: nil, pins: Set(rows.map(\.pin)), token: request,
            pages: .max, whole: true)
        } catch MailboxFailure.deviceRevoked {
          throw await revoke()
        } catch {
          failure = error as? MailboxFailure ?? .unavailable
          if failure != .conflict { break }
        }
      }
      for asked in rows { batch.copies[asked.id] = saved?.row(asked.id) }
      // A mailbox or page that could not be read says nothing about its messages.
      let status = saved?.coverage.first
      if let status { batch.coverage.append(status) }
      let unreadable = status?.failedFolders.isEmpty == false ? MailboxFailure.unavailable : nil
      read.updateValue(saved == nil ? failure : status?.failure ?? unreadable, forKey: scope)
    }
    guard !closed else { return }
    for asked in batch.left where savedRow(asked.id) == nil {
      let scope = asked.id.thread.scope
      if let row = batch.copies[asked.id] {
        current.held.append(row)
      } else if let failure = read[scope] ?? nil {
        batch.missed[scope] = failure
      }
    }
  }

  private func showAll(pins: Set<MailboxProjection.PinID>) async throws {
    current = try await savedMail(view, pins: pins)
  }

  /// Mark as Read of a message whose automatic read is still being sent makes that read the
  /// person's own, as for one message. A message can get another automatic read, so each newer list
  /// asks again. Returns false once no message is left to ask for.
  private func claimReads(
    _ batch: inout Batch, asked: inout [MailboxProjection.ID: Int],
    report: @escaping @Sendable (MailboxScope) -> Void
  ) async throws -> Bool {
    let saved = batch.saved(current)
    let revisions = saved.coverage.reduce(into: [:]) { $0[$1.scope] = $1.revision }
    let rows = batch.left.filter {
      asked[$0.id] != revisions[$0.id.thread.scope] ?? -1
        && (!batch.unread.contains($0.id) || saved.row($0.id)?.message.unread == false)
    }
    guard !rows.isEmpty else { return false }
    for row in rows { asked[row.id] = revisions[row.id.thread.scope] ?? -1 }
    var settling = false
    for row in rows {
      let scope = row.id.thread.scope
      guard let source = sources[scope] else { continue }
      do {
        let claim = try await source.worker.claimRead(
          row.id.message, in: source.inbox, shown: batch.reads[row.id], report: { report(scope) })
        if claim == .claimed || claim == .none && !batch.unread.contains(row.id) {
          batch.left.removeAll { $0.id == row.id }
        } else {
          batch.unread.insert(row.id)
          settling = true
        }
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch {
        batch.missed[scope] = error as? MailboxFailure ?? .unavailable
        batch.left.removeAll { $0.id == row.id }
      }
    }
    // The automatic read has settled, and this list can be older than its refusal.
    if settling {
      // A search can close this list meanwhile. What is left then follows on a new one.
      guard !closed else { return false }
      if observer == nil {
        do { try await showAll(pins: Set(batch.left.map(\.pin))) } catch MailboxFailure.cancelled
          where closed
        { return false }
      } else {
        await settleActions(in: nil)
      }
    }
    return true
  }

  public func apply(_ action: Action, reportSpamFailure: (@Sendable () -> Void)? = nil) async throws
    -> Outcome
  {
    guard let (change, selected) = plan(action) else { throw MailboxFailure.invalidated }
    changing = true
    if observer == nil { request = UUID() }
    defer { changing = false }
    selection = []
    let latestChange = await latest.begin()
    let report: (@Sendable (MailboxScope) -> Void)? =
      if let reportSpamFailure { { _ in reportSpamFailure() } } else { nil }
    var (outcome, receipts, _) = try await organize(
      action, change, selected, of: latestChange, report: report)
    await keep(receipts, of: latestChange, in: &outcome)
    return outcome
  }

  /// Undo covers the whole change or none of it.
  private func keep(
    _ receipts: [MailboxScope: WindowUndo.Receipt], of change: UUID, in outcome: inout Outcome
  ) async {
    let whole = receipts.values.reduce(0) { $0 + $1.undo.count } == outcome.changed
    await latest.finish(change, whole ? receipts : [:])
    outcome.hasUndo = whole && !receipts.isEmpty
  }

  private func organize(
    _ action: Action, _ change: GmailAction, _ selected: [MailboxProjection.Row], of part: UUID,
    together: Bool = false, report: (@Sendable (MailboxScope) -> Void)?
  ) async throws -> (Outcome, [MailboxScope: WindowUndo.Receipt], unconfirmed: Bool) {
    let notSpam = action == .restore && selected.first.flatMap(current.removed) == .spam
    var receipts = [MailboxScope: WindowUndo.Receipt]()
    var outcome = Outcome(), unconfirmed = false
    typealias Part = (MailboxWorker, Int, WindowUndo.Receipt?, (any Error)?)
    try await withThrowingTaskGroup(of: Part.self) { group in
      for (scope, rows) in Dictionary(grouping: selected, by: \.id.thread.scope) {
        guard let source = sources[scope] else { outcome.failures[scope] = .invalidated; continue }
        let refused: (@Sendable () -> Void)? = if let report { { report(scope) } } else { nil }
        group.addTask {
          do {
            let targets =
              action == .spam || notSpam
              ? try await source.worker.spamTargets(rows, in: source.inbox, leaving: notSpam)
              : rows.map(\.source)
            let undo = try await source.worker.organize(
              change, rows: targets, in: source.inbox, together: together, part: part,
              reportSpamFailure: refused)
            let receipt = undo.map {
              WindowUndo.Receipt(worker: source.worker, inbox: source.inbox, undo: $0)
            }
            return (source.worker, targets.count, receipt, nil)
          } catch { return (source.worker, 0, nil, error) }
        }
      }
      for try await (worker, count, receipt, failed) in group {
        let unsettled = failed as? MailboxWorker.UnconfirmedChange
        if unsettled != nil { unconfirmed = true }
        let error = failed.map { unsettled?.failure ?? $0 as? MailboxFailure ?? .unavailable }
        if error == .deviceRevoked { throw await revoke() }
        outcome.changed += count
        outcome.failures[worker.scope] = error
        receipts[worker.scope] = receipt
        // A search can have closed this list meanwhile.
        if error == nil { outcome.saved.append(worker) }
      }
    }
    if !action.stays && outcome.changed > 0 { selected.map(\.id).forEach(release) }
    return (outcome, receipts, unconfirmed)
  }

  /// Marks a listed message the person opened as read, as Mark as Read does, without touching the
  /// selection or the latest Undo. A refusal settles quietly, as for any quiet change.
  package func readOpened(_ id: MailboxProjection.ID) async throws -> Outcome {
    guard !closed, let row = current.row(id), row.message.unread, current.takesFlags(row),
      let source = sources[id.thread.scope]
    else { throw MailboxFailure.invalidated }
    do {
      _ = try await source.worker.organize(.read, rows: [row.source], in: source.inbox, quiet: true)
      var outcome = Outcome()
      outcome.changed = 1
      outcome.saved = [source.worker]
      return outcome
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    }
  }

  /// Applies the Categories a person chose for a message as one User Override. It reaches no
  /// provider, so it also applies while the mailbox is offline.
  public func correct(_ id: MailboxProjection.ID, to categories: Set<SystemCategory>) async throws {
    try await read(id) { try await $0.correct($1, to: categories, in: $2) }
  }

  public func canUndo() async -> Bool {
    guard !closed else { return false }
    do { return try await latest.permitted() && !closed } catch {
      _ = await revoke()
      return false
    }
  }

  /// Also works once a search has replaced this window's list, since the Undo is the window's.
  /// Like every change, `send` sends it. `report` hears which mailbox permanently refused it.
  public func undo(
    report: (@Sendable (MailboxScope) -> Void)? = nil
  ) async throws -> Outcome {
    guard !changing else { throw MailboxFailure.invalidated }
    changing = true
    if observer == nil { request = UUID() }
    defer { changing = false }
    do { return try await latest.undo(report: report) } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    }
  }
}

extension SearchCoordinator {
  package func recheckBodies(in scope: MailboxScope) {
    observer?.yield(.rescan(scope))
  }

  // A queued action and its provider acknowledgement publish different revisions.
  // Don't enable the next action against a result from before the acknowledgement. Returns once
  // the window has shown what those mailboxes had saved.
  package func settleActions(in changed: MailboxScope?) async {
    guard let observer, !closed else { return }
    var saved = [MailboxScope: Publication]()
    for (scope, source) in sources where changed == nil || changed == scope {
      observer.yield(.rescan(scope))
      let latest = await source.worker.latest
      saved[scope] = (latest.revision, latest.publication)
    }
    guard self.observer != nil else { return }
    let id = UUID()
    await withCheckedContinuation { continuation in
      refreshes[id] = continuation
      if case .terminated = observer.yield(.settled(id, saved)) {
        refreshes.removeValue(forKey: id)?.resume()
      }
    }
  }

  /// Opens a message outside the list from its connection's saved mail, by ID or by Thread, as a
  /// notification or link does. With `online`, an IMAP message that was never saved comes from its
  /// mail server. Returns its row once this window has published it, or nil when there is no such
  /// message.
  package func hold(
    _ id: String, thread: Bool, in scope: MailboxScope, online: Bool = false
  ) async -> MailboxProjection.ID? {
    guard observer != nil, let source = sources[scope] else { return nil }
    // Selecting the mail server's match asks for its saved copy again, which there is none of.
    if heldMatch != nil, let row = held.first?.id, row.message == id, row.thread.scope == scope {
      return row
    }
    holds += 1
    let attempt = holds
    func look(_ match: MailboxWorker.Found?) async -> MailboxProjection.ID? {
      holding = Holding(scope: scope, id: id, thread: thread)
      heldMatch = match
      held = []
      heldRevision = -1
      await settleActions(in: scope)
      return holds == attempt ? held.first?.id : nil
    }
    if let saved = await look(nil) { return saved }
    guard online, !thread, holds == attempt,
      let match = try? await source.worker.find(message: id, in: source.inbox),
      holds == attempt, observer != nil
    else { return nil }
    return await look(match)
  }

  /// Ends the hold when that message is no longer open.
  package func release(_ id: MailboxProjection.ID) {
    guard held.contains(where: { $0.id == id }) else { return }
    holding = nil
    held = []
  }

  /// Withdraws the held message as the list withdraws an unreadable mailbox's rows.
  private func withdrawHeld(in scope: MailboxScope) {
    guard holding?.scope == scope else { return }
    holding = nil
    held = []
  }

  /// Returns false when the mailbox turned out to be locked.
  private func locate(locally: Bool, token: UUID) async throws -> Bool {
    guard let request = holding, let source = sources[request.scope] else { return true }
    for _ in 0...1 {
      try check(token)
      do {
        var row = try await source.worker.located(
          request.id, thread: request.thread, in: source.inbox, locally: locally)
        var match: MailboxWorker.Found?
        if row == nil, let found = heldMatch {
          let listed = try await source.worker.list(
            found, in: source.inbox, readingBodies: !locally, locally: locally)
          match = listed.found
          row = listed.rows.first.map {
            .init(
              $0, scope: request.scope, profile: profile, savedBody: listed.bodies[$0.message.id],
              found: true)
          }
        }
        try check(token)
        guard holding == request else { return true }
        held = row.map { [$0] } ?? []
        heldRevision = row?.readerRevision
        // Keep the message that opened, even when its Thread gains a newer one. A message
        // that is gone ends the hold.
        holding = row.map { Holding(scope: request.scope, id: $0.message.id, thread: false) }
        // Once saved, the message follows its saved copy.
        if row != nil { heldMatch = match }
        return true
      } catch MailboxFailure.conflict {
        continue
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch MailboxFailure.locked {
        try check(token)
        return false
      } catch {
        // Keep what is open. The next change of its connection looks again. Until then an old copy
        // offers no commands, as a mail server's match without a saved copy does not.
        let saved = await source.worker.savedRevision
        if holding == request, heldRevision != saved {
          heldRevision = nil
          held = held.map {
            .init(
              $0.source, scope: request.scope, profile: profile, savedBody: $0.savedBody,
              found: true)
          }
        }
        return true
      }
    }
    // Commits overtook both lookups. The open message's next command waits for a newer one.
    observer?.yield(.rescan(request.scope))
    return true
  }

  /// The mailboxes of the latest action that turn out to be locked, once its Undo is not offered.
  /// Whether Undo applies can be the first read to find the lock.
  private func lockedActions(token: UUID) async throws -> [MailboxScope] {
    var locked = [MailboxScope]()
    for scope in await latest.scopes {
      guard let source = sources[scope] else { continue }
      do {
        _ = try await source.worker.savedState(view, in: source.inbox, locally: true)
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch MailboxFailure.locked { locked.append(scope) } catch {}
    }
    try check(token)
    return locked
  }

  /// Asks the mail servers whose search failed. The other answers stay.
  package func searchAgain() { observer?.yield(.searchAgain) }

  /// Asks each mail server that has more matches for its next page.
  package func searchMore() { observer?.yield(.searchMore) }

  /// The page belongs to this subscription. Repeated callbacks from the same
  /// list end cannot advance the window twice.
  package func showOlder(_ page: MailboxProjection.Page) { observer?.yield(.older(page)) }

  /// Lists the current Pins without ending the subscription, so the open message stays open.
  package func pinsChanged() { observer?.yield(.pins) }

  /// The person opened the listed view again. An IMAP folder is read each time.
  package func openAgain() { observer?.yield(.openAgain) }

  package func observe(
    _ view: MailboxSelection, pins: @MainActor @Sendable () -> Set<MailboxProjection.PinID>,
    query: String = "",
    initialPages: Int = 0, observeOthers: Bool = false, automatic: Bool = false,
    openAgain: Bool = false,
    openResult: @MainActor @Sendable () async -> MailboxProjection.ID?,
    show: @MainActor @Sendable (MailboxProjection, Bool) -> Void
  ) async throws {
    guard observer == nil else { throw MailboxFailure.conflict }
    self.view = view
    let token = UUID()
    request = token
    try check(token)
    let (updates, sink) = AsyncStream.makeStream(of: Update.self)
    observer = sink
    defer {
      observer = nil
      answers = [:]
      places = [:]
      sink.finish()
      for continuation in refreshes.values { continuation.resume() }
      refreshes.removeAll()
    }
    let filter =
      query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : SavedQuery(query)
    let searchesServers = filter != nil && !view.isProductOwned
    // Each edit of the query observes again, so the servers are asked once typing pauses.
    let due = ContinuousClock.now.advanced(by: .milliseconds(500))
    answers = [:]
    places = [:]
    let shown = workers.filter { includes($0, in: view) }
    var parts = [MailboxScope: MailboxProjection]()
    for worker in shown {
      do {
        sink.yield(.subscribe(try await open(worker, locally: filter != nil, token: token)))
      } catch MailboxFailure.deviceRevoked {
        throw await revoke()
      } catch {
        parts[worker.scope] = .init(unreadable: await worker.unreadable(error))
      }
    }
    try check(token)
    guard !sources.isEmpty || shown.isEmpty else { throw MailboxFailure.unavailable }
    if openAgain { sink.yield(.openAgain) }
    try await withThrowingTaskGroup(of: Void.self) { group in
      defer { group.cancelAll() }
      if searchesServers {
        // Reading the saved bodies can take longer than the pause.
        for source in sources.values {
          do {
            let status = try await source.worker.savedState(
              view, in: source.inbox, locally: true
            ).2
            try check(token)
            ask(query, in: status, due: due, pausing: &group)
          } catch MailboxFailure.deviceRevoked {
            throw await revoke()
          } catch { try check(token) }
        }
      }
      var others = [MailboxScope: MailboxProjection.Coverage]()
      // A window with a sidebar follows the mailboxes it does not list.
      let unlisted = observeOthers ? peers + workers.filter { !includes($0, in: view) } : []
      var observing = Set<MailboxScope>()
      if !unlisted.isEmpty { sink.yield(.observePeers) }
      var subscribed = Set<UUID>()
      var pages = max(0, initialPages)
      // A commit's snapshot can arrive after the request to settle it, and a later commit can
      // overtake the read of its rows or matches. An unreadable mailbox has nothing to wait for.
      var shownRevisions = [MailboxScope: Int](), settling = [UUID: [MailboxScope: Publication]]()
      // A Snooze publishes the same revision again, which only its snapshot brings to this list.
      var shownPublications = [MailboxScope: Int]()
      // Whether this search has listed anything, the mailboxes whose bodies it reads or has read
      // once, and what it found there, in the order it was listed.
      var listed = false, readingBodies = Set<MailboxScope>(), searched = Set<MailboxScope>()
      var listsBodies = false, bodyMatches = [MailboxProjection.ID: Int]()
      // Of those, the ones a server had found, and the others listed once servers' matches showed.
      var besideServers = Set<MailboxProjection.ID>(), belowServers = Set<MailboxProjection.ID>()
      func shows(_ scope: MailboxScope, _ published: Publication) -> Bool {
        guard let shown = shownRevisions[scope] else { return true }
        let revision = published.revision
        if shownPublications[scope, default: 0] < published.publication { return false }
        if holding?.scope == scope, let heldRevision, heldRevision < revision { return false }
        guard let answer = answers[scope], answer.found != nil else { return shown >= revision }
        return min(shown, answer.revision) >= revision
      }
      for await update in updates {
        defer {
          for (id, saved) in settling where saved.allSatisfy(shows) {
            settling[id] = nil
            refreshes.removeValue(forKey: id)?.resume()
          }
        }
        try check(token)
        let usesSnapshot = filter == nil && view == .inboxes && pages == 0
        var reload: [MailboxScope]
        var changed: MailboxScope?
        // Nothing was saved since it was listed, as when a Snooze begins or is due. Listing that
        // again waits for no server.
        var unsaved: MailboxScope?
        var locked = [MailboxScope]()
        switch update {
        case .observePeers:
          for worker in unlisted {
            let scope = worker.scope
            guard observing.insert(scope).inserted else {
              // An open stream can also lose access to protected storage.
              if others[scope]?.failure != nil,
                await worker.savedInbox().coverage.failure == .deviceRevoked
              {
                throw await revoke()
              }
              continue
            }
            group.addTask { [profile] in
              do {
                let inbox = try await worker.open(
                  profile: profile, undo: nil, locally: filter != nil)
                for await snapshot in inbox.snapshots {
                  if snapshot.coverage.failure == .deviceRevoked {
                    _ = await self.revoke()
                    break
                  }
                  sink.yield(.peer(snapshot.coverage))
                }
                await worker.close(inbox)
              } catch MailboxFailure.deviceRevoked {
                // This window may have closed its stream while the read was in flight.
                _ = await self.revoke()
              } catch {
                let failure = error as? MailboxFailure ?? .unavailable
                sink.yield(.peer(.init(scope: scope, failure: failure), openFailed: true))
              }
            }
          }
          continue
        case .peer(let status, let openFailed):
          if openFailed { observing.remove(status.scope) }
          others[status.scope] = status
          reload = []
        case .settled(let id, let saved):
          settling[id] = saved
          continue
        case .subscribe(let source):
          let inbox = source.inbox
          guard subscribed.insert(inbox.id).inserted else { continue }
          let scope = source.worker.scope
          if case .unified(let role) = view {
            await source.worker.retainUnified(role, in: inbox)
          }
          if filter != nil {
            await source.worker.observeBodies(in: inbox) { sink.yield(.rescan(scope, gone: $0)) }
          }
          group.addTask {
            for await snapshot in inbox.snapshots { sink.yield(.snapshot(snapshot)) }
            sink.finish()
          }
          // Saved rows show first. The provider read commits, and its snapshots list it here. A
          // failed read marks the folder in the coverage.
          switch view {
          case .inboxes, .pins, .snoozed: break
          case .folder, .unified:
            group.addTask {
              try? await source.worker.openView(view, in: inbox, automatic: automatic)
            }
          }
          continue
        case .bodies(let scope, let more, let failed):
          parts[scope]?.failedBodies.formUnion(failed)
          if !more {
            readingBodies.remove(scope)
            if let answer = answers[scope],
              answer.rows.contains(where: { answer.bodies[$0.message.id] == nil })
            {
              answers[scope]?.bodiesChanged = true
            }
          }
          reload = [scope]
        case .listed: reload = []
        case .rescan(let scope, let gone):
          if let gone {
            let rows = parts[scope]?.rows ?? []
            guard
              rows.contains(where: {
                ($0.matchedBody || $0.savedBody == true) && gone.contains($0.id.message)
              }) || gone.contains(where: { answers[scope]?.bodies[$0] == true })
            else { continue }
          } else {
            parts[scope]?.scan?.bodies = nil
            parts[scope]?.unreadBodies = nil
          }
          changed = scope
          answers[scope]?.bodiesChanged = true
          guard !usesSnapshot || holding?.scope == scope else { continue }
          reload = usesSnapshot ? [] : [scope]
        case .snapshot(let snapshot):
          let scope = snapshot.revision.scope
          shownPublications[scope] = snapshot.publication
          if shownRevisions[scope] == snapshot.revision.number { unsaved = scope }
          // Protected storage can become unreadable without a new revision.
          if snapshot.coverage.failure != nil { withdrawHeld(in: scope) }
          // A Snooze is no commit of the mailbox, which would read these again. A held message read
          // from this revision is still current.
          if holding?.scope == scope, let open = held.first?.source,
            open.searchRevision == snapshot.revision.number
          {
            held[0].source.snooze = snapshot.snoozed[open.message.conversation]
          } else {
            changed = scope
          }
          for index in answers[scope]?.rows.indices ?? 0..<0 {
            guard let thread = answers[scope]?.rows[index].message.conversation else { continue }
            answers[scope]?.rows[index].snooze = snapshot.snoozed[thread]
          }
          if snapshot.coverage.failure == .deviceRevoked { throw await revoke() }
          if snapshot.coverage.failure != nil || usesSnapshot {
            parts[scope] = .init(inbox: snapshot, profile: profile)
            shownRevisions[scope] =
              snapshot.coverage.failure == nil ? snapshot.revision.number : nil
            reload = []
          } else {
            reload = [scope]
          }
        case .answered(let scope, let id, let result):
          guard var answer = answers[scope], answer.id == id else { continue }
          switch result {
          case .success((var found, let failure)):
            reload = []
            if answer.page != nil, var earlier = answer.found {
              earlier.append(found)
              found = earlier
              answer.page = nil
              // Lists the answer again, with the new matches.
              answer.bodiesChanged = true
            } else {
              answer.current = true
              answer.page = failure.map(MailboxProjection.Server.failed)
              answer.revision = -1
            }
            found.keepPlaces(&places[scope, default: [:]], in: answer.view)
            answer.found = found
            answers[scope] = answer
          case .failure(let reason):
            // A locked mailbox keeps nothing, even when it can be read again by now.
            if answer.page != nil, reason != .locked {
              answers[scope]?.page = .failed(reason)
            } else {
              fail(scope, reason)
            }
            reload = [scope]
          }
        case .searchAgain:
          for (scope, answer) in answers {
            if case .failed = answer.page {
              // Its matches stay until the server has answered from the start.
              answers[scope]?.stale = true
              continue
            }
            switch answer.server {
            case .failed: break
            case .limited
            where answer.found?.next == nil
              && !(current.rows + current.online).contains { $0.id.thread.scope == scope }:
              break
            default: continue
            }
            answers[scope] = Answer(stale: true)
          }
          reload = []
        case .searchMore:
          for (scope, answer) in answers
          where answer.current && answer.found?.next != nil && answer.page != .searching {
            guard let source = sources[scope] else { continue }
            let id = UUID()
            answers[scope]?.id = id
            answers[scope]?.page = .searching
            send(query, to: source, id: id)
          }
          reload = []
        case .older(let page):
          guard page == current.nextPage else { continue }
          pages = page.index
          reload = Array(sources.keys)
        case .pins:
          // A mailbox that could not be read before may be readable now.
          for worker in shown where sources[worker.scope] == nil {
            do {
              sink.yield(.subscribe(try await open(worker, token: token)))
            } catch MailboxFailure.deviceRevoked {
              throw await revoke()
            } catch { try check(token) }
          }
          reload = Array(sources.keys)
        case .openAgain:
          for source in sources.values where source.worker.imap != nil {
            group.addTask { try? await source.worker.openView(view, in: source.inbox) }
          }
          continue
        case .locked(let scope, let wasReading):
          // A locked mailbox keeps nothing, even when it can be read again by now.
          locked = [scope]
          if wasReading {
            readingBodies.remove(scope)
            // Nothing else may tell that it can be read again.
            sink.yield(.rescan(scope))
          }
          reload = []
        }
        // An answer that fails can mean the mailbox has locked, so read it again before showing.
        var checks = 2
        repeat {
          // A save in one mailbox can have evicted a body of any other, which then publishes
          // nothing. Look once more after the reads, but not until no save comes: that could take
          // as long as reading ahead does. Each save is announced, and so listed later.
          if checks > 0 {
            checks -= 1
            for (scope, part) in parts {
              guard let writes = part.bodyWrites, writes != BodyWrites.count(in: scope.account)
              else { continue }
              answers[scope]?.bodiesChanged = true
              if !reload.contains(scope) { reload.append(scope) }
            }
          }
          for scope in reload {
            guard let source = sources[scope] else { continue }
            do {
              // Every mailbox lists what matches by sender, address and subject in its cached views
              // before one reads its history or bodies. Later it reads the few bodies that were
              // saved since at once.
              let read = parts[scope].map { $0.coverage.first?.failure == nil } ?? false
              // A mailbox that locked has forgotten the bodies.
              if !read { searched.remove(scope) }
              let bodies: MailboxWorker.BodySearch =
                !listed || !read ? .none : searched.contains(scope) ? .all : .known
              parts[scope] = try await localMail(
                view, source: source, filter: filter, pins: await pins(), token: token,
                pages: pages, previous: parts[scope], bodies: bodies, locally: scope == unsaved,
                openResult: openResult)
              shownRevisions[scope] = parts[scope]?.coverage.first?.revision
              if searchesServers, let part = parts[scope], let status = part.coverage.first {
                for row in part.rows where places[scope]?[row.message.id] == nil {
                  places[scope, default: [:]].updateValue(
                    row.source.place(in: status), forKey: row.message.id)
                }
              }
            } catch MailboxFailure.conflict where parts[scope] != nil {
              // The read and its acknowledgement can overtake both scans. Keep the last
              // projection until the newer snapshot arrives so the reader stays open.
              continue
            } catch MailboxFailure.deviceRevoked {
              throw await revoke()
            } catch {
              parts[scope] = .init(unreadable: await source.worker.unreadable(error))
              shownRevisions[scope] = nil
              withdrawHeld(in: scope)
            }
            try check(token)
          }
          reload = []
          // Listing an answer reads the bodies of its matches, once the saved ones are read.
          guard listed else { break }
          for status in parts.values.compactMap(\.coverage.first)
          where try await !refreshAnswer(
            status.scope, revision: status.revision,
            readingBodies: !readingBodies.contains(status.scope) && !status.searchPending,
            token: token)
          {
            reload.append(status.scope)
          }
        } while !reload.isEmpty || checks > 0
        if let changed, holding?.scope == changed,
          try await !locate(locally: !listed, token: token)
        {
          locked.append(changed)
        }
        let ready = await canUndo()
        if !ready { locked += try await lockedActions(token: token) }
        for scope in locked {
          guard let source = sources[scope] else { continue }
          parts[scope] = .init(unreadable: await source.worker.unreadable(MailboxFailure.locked))
          shownRevisions[scope] = nil
          withdrawHeld(in: scope)
        }
        if searchesServers {
          for status in parts.values.compactMap(\.coverage.first) {
            ask(query, in: status, due: due, pausing: &group)
          }
        }
        guard parts.count == shown.count else { continue }
        let open = searchesServers ? await openResult() : nil
        var refused: MailboxScope?
        if case .snapshot(let snapshot) = update, snapshot.rejected != nil,
          let source = sources[snapshot.revision.scope],
          await source.worker.takeRefusal(in: source.inbox)
        {
          refused = source.worker.scope
        }
        try check(token)
        // The reader and the actions read `current` meanwhile, so replace it only once complete.
        var next = MailboxProjection(
          parts: shown.compactMap { parts[$0.scope] }, subscription: token, pages: pages)
        // The history of each mailbox comes first, so that it pushes no match from the bodies down.
        if !listsBodies {
          listsBodies = parts.values.allSatisfy {
            $0.unreadBodies != nil || $0.coverage.first?.failure != nil
          }
          if !listsBodies { next.rows.removeAll(where: \.matchedBody) }
        }
        // No match moves for what the bodies add: it goes below all that is listed, or takes the
        // place of the same match from the server. Once all mailboxes are read, a listed match whose
        // body gets saved, as when it is opened, joins the saved ones.
        let searching = parts.values.contains { part in
          part.coverage.contains { $0.failure == nil && !searched.contains($0.scope) }
        }
        let inBodies = next.rows.filter(\.matchedBody)
        // One that left, as when its body was evicted, comes back as a new one.
        let present = Set(inBodies.map(\.id))
        bodyMatches = bodyMatches.filter { present.contains($0.key) }
        besideServers.formIntersection(present)
        belowServers.formIntersection(present)
        var position = bodyMatches.values.max() ?? 0
        for row in inBodies where bodyMatches[row.id] == nil {
          position += 1
          bodyMatches[row.id] = position
          guard !current.online.isEmpty else { continue }
          if current.online.contains(where: { $0.id == row.id }) {
            if searching { besideServers.insert(row.id) }
          } else {
            belowServers.insert(row.id)
          }
        }
        let saved = Set(next.rows.map(\.id))
        next.rows.removeAll(where: \.matchedBody)
        let added = inBodies.filter { !besideServers.contains($0.id) }
          .sorted { bodyMatches[$0.id, default: 0] < bodyMatches[$1.id, default: 0] }
        next.online = inBodies.filter { besideServers.contains($0.id) }
        if searchesServers {
          next.searchesServers = true
          for index in next.coverage.indices {
            let scope = next.coverage[index].scope
            let answer = answers[scope]
            if let answer {
              next.coverage[index].server = answer.page ?? answer.server
              next.coverage[index].hasNextMatches = answer.current && answer.found?.next != nil
              next.coverage[index].cut = answer.current && answer.found?.cut == true
            }
            let unreadOnly =
              filter?.gmailRequiresUnread == true && sources[scope]?.worker.provider == "gmail"
            let rows = (answer?.rows ?? []).map {
              MailboxProjection.Row(
                $0, scope: scope, profile: profile, savedBody: answer?.bodies[$0.message.id],
                found: true)
            }
            // A match that has since been read no longer matches is:unread, but stays while open.
            next.online += rows.filter {
              !saved.contains($0.id) && (!unreadOnly || $0.message.unread || $0.id == open)
            }
          }
          next.online.sort(by: MailboxProjection.Row.newer)
        }
        // Without servers' matches they join the saved ones, and stay there.
        if next.online.isEmpty { belowServers = [] }
        for var row in added {
          row.belowServers = belowServers.contains(row.id)
          if row.belowServers { next.online.append(row) } else { next.rows.append(row) }
        }
        // A failed list of the saved bodies does not end a read that has begun.
        for index in next.coverage.indices
        where next.coverage[index].failure == nil
          && readingBodies.contains(next.coverage[index].scope)
        {
          next.coverage[index].searchPending = true
        }
        next.otherConnections = unlisted.compactMap { others[$0.scope] }
        // Paging can bring the open message into the list, which then publishes it. A server's
        // match offers the actions of the saved copy held here.
        next.held = held.filter { !saved.contains($0.id) }
        next.refused = refused
        current = next
        await show(next, ready)
        if !listed, answers.values.contains(where: { $0.found != nil }) { sink.yield(.listed) }
        listed = true
        guard let filter else { continue }
        for part in parts.values {
          guard let status = part.coverage.first, status.failure == nil else { continue }
          guard !readingBodies.contains(status.scope) else { continue }
          guard status.searchPending else {
            if listsBodies { searched.insert(status.scope) }
            continue
          }
          guard let worker = sources[status.scope]?.worker else { continue }
          readingBodies.insert(status.scope)
          group.addTask {
            let ids = part.unreadBodies ?? []
            let failed: Set<String>
            do {
              failed = try await worker.readTexts(ids, retrying: Set(ids), for: filter) {
                sink.yield(.bodies(status.scope, more: true))
              }
            } catch MailboxFailure.deviceRevoked {
              // This search may have ended while the read was in flight.
              _ = await self.revoke()
              return
            } catch MailboxFailure.locked {
              sink.yield(.locked(status.scope, readingBodies: true))
              return
            } catch {
              try Task.checkCancellation()
              await worker.skipTexts(ids)
              failed = Set(ids)
            }
            sink.yield(.bodies(status.scope, more: false, failed: failed))
          }
        }
      }
    }
    try check(token)
  }

  package func recover(_ change: BlockedChange, _ action: MailboxWorker.Recovery) async throws {
    try check(request)
    guard let worker = (workers + peers).first(where: { $0.scope == change.scope })
    else { throw MailboxFailure.invalidated }
    do {
      try await worker.recover(change.token, action)
    } catch MailboxFailure.deviceRevoked {
      throw await revoke()
    }
  }

  /// Sends what a change saved. It does not stop when a search replaces this window's list, so no
  /// failure is lost. A change that is not sent waits in its mailbox's queue for the next refresh.
  package func send(_ change: Outcome) async -> [MailboxScope: MailboxFailure] {
    var failures = [MailboxScope: MailboxFailure](), stops = [MailboxScope: UUID]()
    for worker in change.saved {
      do {
        let stop = try await ActionQueue.shared.attempt(worker)
        failures[worker.scope] = stop?.failure
        stops[worker.scope] = stop?.change
      } catch MailboxFailure.deviceRevoked {
        _ = await revoke()
        return [:]
      } catch { failures[worker.scope] = error as? MailboxFailure ?? .unavailable }
    }
    // The person can settle a stopped change while slower mailboxes still answer.
    for worker in change.saved {
      if let stop = stops[worker.scope], await worker.settled(stop) { failures[worker.scope] = nil }
    }
    return failures
  }

  /// Sends queued changes, unless `sending` says an attempt just did, and opens mailboxes that
  /// could not be read before.
  public func reconnect(_ scopes: Set<MailboxScope>? = nil, sending: Bool = true) async throws
    -> [MailboxScope: MailboxFailure]
  {
    observer?.yield(.observePeers)
    var failures = [MailboxScope: MailboxFailure]()
    for worker in workers
    where includes(worker, in: view) && scopes?.contains(worker.scope) != false {
      try check(request)
      do {
        if sending { try await worker.reconnect() }
        if let source = sources[worker.scope], await worker.takeRefusal(in: source.inbox) {
          failures[worker.scope] = .unavailable
        }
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
