import MailDomain
import MailEngine
import Observation

/// Create one per scene. A selection never crosses a subscription boundary.
@Observable final class InboxModel {
  private let workers: [MailboxWorker]
  private(set) var window: SearchCoordinator?
  private var reader: Task<Void, Never>?
  private(set) var snapshot: MailboxProjection?
  private(set) var selection: MailboxProjection.ID?
  private(set) var body: ReaderBody?
  private(set) var unavailable = false
  private(set) var saving = false
  private(set) var readerFailed = false
  private var failed = false
  var actionFailed: Bool { failed || snapshot?.needsAttention == true }
  private var archived = false
  #if os(macOS)
    var canToggleRead: Bool {
      guard canChange, let selected, selected.message.draft != true else { return false }
      return snapshot?.coverage.contains {
        $0.scope == selected.id.thread.scope && !$0.cacheOnly && $0.failure == nil
      } == true
    }
    func actionRefused() { failed = true }
    var zoom: Int?
    private(set) var lastChange: SearchCoordinator.Action?
  #endif
  private let comparison: Bool
  var readOnly: Bool { comparison || snapshot?.cacheOnly != false }

  private(set) var assistance: AssistanceSession?

  init(
    workers: [MailboxWorker], readOnly: Bool = false, assistance settings: AssistanceSettings? = nil
  ) {
    self.workers = workers
    comparison = readOnly
    if let settings, workers.count == 1, let worker = workers.first,
      let profile = worker.scope.profile
    {
      assistance = settings.session(profile: profile, mailbox: worker.scope) { [weak self] in
        self?.body != nil && self?.selected != nil
      }
    }
  }

  func assist(message id: String, translateTo target: String? = nil) {
    guard let row = selected, row.message.id == id, let body else { return }
    assistance?.message(subject: row.message.subject, body: body, translateTo: target)
  }

  var selected: MailboxProjection.Row? { snapshot?.rows.first { $0.id == selection } }
  var unread: Int { snapshot?.unread ?? 0 }
  var canArchive: Bool { canChange && selected.map { snapshot?.canArchive($0) == true } == true }
  var canUndo: Bool { archived && canChange }
  private var canChange: Bool { !saving && !readOnly }

  func showOlder(_ page: MailboxProjection.Page) async { await window?.showOlder(page) }

  func observe(
    profile: String, view: MailView = .inboxes, pins: Set<MailboxProjection.PinID> = [],
    query: String = "",
    initialPages: Int = 0,
    restoring: @escaping @MainActor ([MailboxProjection.Row]) -> MailboxProjection.ID? = { _ in nil
    }
  ) async {
    let coordinator: SearchCoordinator
    do {
      guard let account = workers.first?.scope.account else { throw MailboxFailure.unavailable }
      coordinator = try SearchCoordinator(account: account, profile: profile, workers: workers)
    } catch {
      let previous = window
      reset()
      unavailable = true
      await previous?.close()
      return
    }
    let previous = window
    reset()
    window = coordinator
    unavailable = false
    await previous?.close()
    do {
      try await coordinator.observe(view, pins: pins, query: query, initialPages: initialPages) {
        [weak self] value, ready in
        guard let self, window === coordinator else { return }
        let subject = selected?.message.subject
        let first = snapshot == nil
        snapshot = value
        if first, let id = restoring(value.rows) { select(id) }
        if !saving { archived = ready }
        if subject != selected?.message.subject { assistance?.cancel() }
        if selection != nil && selected == nil { select(nil) }
      }
    } catch {
      if window === coordinator { unavailable = !Task.isCancelled }
    }
    if window === coordinator { reset() }
    await coordinator.close()
  }

  private func reset() {
    select(nil)
    window = nil
    snapshot = nil
    saving = false
    archived = false
    failed = false
  }

  func select(_ id: MailboxProjection.ID?) {
    assistance?.cancel()
    readerFailed = false
    reader?.cancel()
    body = nil
    #if os(macOS)
      if selection != id { zoom = nil }
    #endif
    selection = id
    guard let window, let id, selected != nil else {
      selection = nil
      return
    }
    reader = Task { [weak self] in
      do {
        let result = try await window.reader(id)
        if !Task.isCancelled { self?.body = result }
      } catch {
        if !Task.isCancelled { self?.readerFailed = true }
      }
    }
  }

  func reconnect() async {
    guard let window else { return }
    failed = false
    await refresh(window)
  }

  private func refresh(_ window: SearchCoordinator) async {
    do {
      let failures = try await window.reconnect()
      if self.window === window && !failures.isEmpty { failed = true }
    } catch {
      if self.window === window { failed = true }
    }
    let ready = await window.canUndo()
    if self.window === window { archived = ready }
  }

  func archive() {
    guard canArchive else { return }
    change(.archive)
  }

  func change(_ action: SearchCoordinator.Action) {
    guard canChange, let selection else { return }
    apply(action) { window in
      try await window.select([selection])
      return try await window.apply(action)
    }
  }

  func restore() {
    guard canUndo else { return }
    apply { try await $0.undo() }
  }

  private func apply(
    _ action: SearchCoordinator.Action? = nil,
    change: @escaping (SearchCoordinator) async throws -> SearchCoordinator.Outcome
  ) {
    guard let window else { return }
    saving = true
    failed = false
    Task {
      defer { if self.window === window { saving = false } }
      do {
        let outcome = try await change(window)
        guard self.window === window else { return }
        #if os(macOS)
          if outcome.changed > 0 { lastChange = action }
        #endif
        failed = !outcome.failures.isEmpty
        await refresh(window)
      } catch {
        guard self.window === window else { return }
        failed = true
        let ready = await window.canUndo()
        if self.window === window { archived = ready }
      }
    }
  }
}
