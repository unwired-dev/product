import MailDomain
import MailEngine
import Observation

/// Create one per scene. A selection never crosses a subscription boundary.
@Observable final class InboxModel {
  private let worker: MailboxWorker
  private var inbox: MailboxWorker.Inbox?
  private var undo: MailboxWorker.Undo?
  private var reader: Task<Void, Never>?
  private(set) var snapshot: MailboxWorker.Snapshot?
  private(set) var selection: String?
  private(set) var body: ReaderBody?
  private(set) var unavailable = false
  private(set) var saving = false
  private(set) var readerFailed = false
  private(set) var actionFailed = false

  private(set) var assistance: AssistanceSession?

  init(worker: MailboxWorker, assistance settings: AssistanceSettings? = nil) {
    self.worker = worker
    if let settings, let profile = worker.scope.profile {
      assistance = settings.session(profile: profile, mailbox: worker.scope) { [weak self] in
        self?.body != nil && self?.selected != nil
      }
    }
  }

  func assist(message id: String, translateTo target: String? = nil) {
    guard let row = selected, row.message.id == id, let body else { return }
    assistance?.message(subject: row.message.subject, body: body, translateTo: target)
  }

  var selected: MailboxWorker.Row? {
    snapshot?.rows.first { $0.message.id == selection }
  }
  var unread: Int { snapshot?.rows.filter { $0.message.unread }.count ?? 0 }
  var canArchive: Bool { selected != nil && canChange }
  var canUndo: Bool { canChange && undo.map { snapshot?.permits($0) == true } == true }
  private var canChange: Bool { !saving && snapshot?.cacheOnly == false }

  func observe(profile: String) async {
    unavailable = false
    do {
      let subscription = try await worker.open(profile: profile)
      inbox = subscription
      for await value in subscription.snapshots {
        if Task.isCancelled { break }
        if let message = selected?.message {
          if let updated = value.rows.first(where: { message.identifies($0.message) }) {
            if updated.message.subject != message.subject { assistance?.cancel() }
          } else { select(nil) }
        }
        snapshot = value
      }
      clear()
      await worker.close(subscription)
    } catch {
      clear()
      unavailable = !Task.isCancelled
    }
  }

  private func clear() {
    select(nil)
    inbox = nil
    snapshot = nil
    undo = nil
    actionFailed = false
  }

  func select(_ id: String?) {
    assistance?.cancel()
    readerFailed = false
    reader?.cancel()
    body = nil
    selection = id
    guard let inbox, let row = selected else {
      selection = nil
      return
    }
    reader = Task { [weak self, worker] in
      do {
        let result = try await worker.reader(row, in: inbox)
        if !Task.isCancelled { self?.body = result }
      } catch {
        if !Task.isCancelled { self?.readerFailed = true }
      }
    }
  }

  func reconnect() async {
    actionFailed = false
    do { try await worker.reconnect() } catch { actionFailed = true }
  }

  func archive() {
    guard canArchive, let inbox, let row = selected else { return }
    apply { [worker] in try await worker.archive(row, in: inbox) }
  }

  func restore() {
    guard canUndo, let inbox, let undo else { return }
    apply { [worker] in
      try await worker.undo(undo, in: inbox)
      return nil
    }
  }

  private func apply(_ change: @escaping () async throws -> MailboxWorker.Undo?) {
    saving = true
    actionFailed = false
    Task {
      defer { saving = false }
      do {
        let receipt = try await change()
        if inbox != nil { undo = receipt }
        // Dispatch belongs to the account even if the initiating scene has closed.
        try? await worker.reconnect()
      } catch { actionFailed = true }
    }
  }
}
