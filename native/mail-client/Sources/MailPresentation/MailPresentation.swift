import MailDomain
import MailEngine
import Observation

/// Create one per scene. A selection never crosses a subscription boundary.
@Observable final class InboxModel {
  private let workers: [MailboxWorker]
  private var window: SearchCoordinator?
  private var reader: Task<Void, Never>?
  private(set) var snapshot: MailboxProjection?
  private(set) var selection: MailboxProjection.ID?
  private(set) var body: ReaderBody?
  private(set) var unavailable = false
  private(set) var saving = false
  private(set) var readerFailed = false
  private(set) var actionFailed = false
  private var archived = false

  init(workers: [MailboxWorker]) { self.workers = workers }

  var selected: MailboxProjection.Row? { snapshot?.rows.first { $0.id == selection } }
  var unread: Int { snapshot?.unread ?? 0 }
  var canArchive: Bool { selected != nil && canChange }
  var canUndo: Bool { archived && canChange }
  private var canChange: Bool { !saving && snapshot?.cacheOnly == false }

  func observe(profile: String) async {
    unavailable = false
    do {
      guard let account = workers.first?.scope.account else { throw MailboxFailure.unavailable }
      let coordinator = try SearchCoordinator(account: account, profile: profile, workers: workers)
      window = coordinator
      try await coordinator.observeInboxes { [weak self] value in
        guard let self, window === coordinator else { return }
        snapshot = value
        if selected == nil { select(nil) }
        actionFailed = value.coverage.contains { $0.failure != nil }
      }
    } catch { unavailable = !Task.isCancelled }
    select(nil)
    let previous = window
    window = nil
    snapshot = nil
    archived = false
    actionFailed = false
    await previous?.close()
  }

  func select(_ id: MailboxProjection.ID?) {
    readerFailed = false
    reader?.cancel()
    body = nil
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
    actionFailed = false
    do { try await window?.reconnect() } catch { actionFailed = true }
  }

  func archive() {
    guard canArchive, let selection else { return }
    apply { window in
      try await window.select([selection])
      return try await window.apply(.archive)
    }
  }

  func restore() {
    guard canUndo else { return }
    apply { try await $0.undo() }
  }

  private func apply(_ change: @escaping (SearchCoordinator) async throws -> SearchCoordinator.Outcome) {
    guard let window else { return }
    saving = true
    actionFailed = false
    Task {
      defer { saving = false }
      do {
        let outcome = try await change(window)
        if self.window === window {
          actionFailed = !outcome.failures.isEmpty
          if outcome.changed > 0 { archived.toggle() }
        }
        try? await window.reconnect()
      } catch { actionFailed = true }
    }
  }
}
