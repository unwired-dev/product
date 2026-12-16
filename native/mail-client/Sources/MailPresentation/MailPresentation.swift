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
  private let comparison: Bool
  var readOnly: Bool { comparison || snapshot?.cacheOnly != false }

  private(set) var assistance: AssistanceSession?

  init(workers: [MailboxWorker], readOnly: Bool = false, assistance settings: AssistanceSettings? = nil) {
    self.workers = workers
    comparison = readOnly
    if let settings, workers.count == 1, let worker = workers.first, let profile = worker.scope.profile {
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
  var canArchive: Bool { canChange && selected.map { snapshot?.canArchive($0.id) == true } == true }
  var canUndo: Bool { archived && canChange }
  private var canChange: Bool { !saving && !readOnly }

  func observe(profile: String) async {
    unavailable = false
    do {
      guard let account = workers.first?.scope.account else { throw MailboxFailure.unavailable }
      let coordinator = try SearchCoordinator(account: account, profile: profile, workers: workers)
      window = coordinator
      try await coordinator.observeInboxes { [weak self] value in
        guard let self, window === coordinator else { return }
        let subject = selected?.message.subject
        snapshot = value
        if subject != selected?.message.subject { assistance?.cancel() }
        if selection != nil && selected == nil { select(nil) }
        if value.coverage.contains(where: { $0.failure != nil }) { actionFailed = true }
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
    assistance?.cancel()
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
    do { actionFailed = try await window?.reconnect().isEmpty == false }
    catch { actionFailed = true }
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
          archived = outcome.hasUndo
        }
        let failures = try await window.reconnect()
        if self.window === window && !failures.isEmpty { actionFailed = true }
        let ready = await window.canUndo()
        if self.window === window { archived = ready }
      } catch { actionFailed = true }
    }
  }
}
