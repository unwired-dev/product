import Foundation
import MailDomain

/// One window's latest Undo. Each edit of a search opens a new `SearchCoordinator`, so the window
/// keeps this and passes it to every one of them. Another window or Profile needs its own. The
/// window makes one change at a time, also across its searches.
package actor WindowUndo {
  struct Receipt: Sendable {
    let worker: MailboxWorker
    let inbox: MailboxWorker.Inbox
    let undo: MailboxWorker.Undo
  }

  /// A move into another connection.
  struct Move: Sendable {
    let id: UUID
    let source, target: MailboxWorker
  }

  nonisolated let id = UUID()
  private var receipts = [MailboxScope: Receipt]()
  // Undo reverses the latest move instead of `receipts`.
  private var moved: Move?
  private var change = UUID()
  private var undoing = false
  private var workers = [MailboxScope: MailboxWorker]()

  package init() {}

  deinit {
    for worker in workers.values { Task { [id] in await worker.forgetUndo(of: id) } }
  }

  /// The mailboxes of the change that Undo reverses.
  var scopes: Set<MailboxScope> {
    var scopes = Set(receipts.keys)
    if let moved { scopes.formUnion([moved.source.scope, moved.target.scope]) }
    return scopes
  }

  /// A new change ends the last one's Undo. Only the latest change can then offer its own.
  func begin() -> UUID {
    receipts = [:]
    moved = nil
    change = UUID()
    return change
  }

  func finish(_ change: UUID, _ receipts: [MailboxScope: Receipt]) {
    for receipt in receipts.values { workers[receipt.worker.scope] = receipt.worker }
    if self.change == change { self.receipts = receipts }
  }

  func finish(_ change: UUID, _ move: Move) {
    if self.change == change { moved = move }
  }

  /// Between two searches the window has no coordinator to report a removed device.
  package func offered() async -> Bool {
    let account = scopes.first?.account
    do { return try await permitted() } catch {
      if let account { await SearchCoordinator.revokeWindows(of: account) }
      return false
    }
  }

  /// Throws only when this device was removed.
  func permitted() async throws -> Bool {
    guard !undoing else { return false }
    return try await permits()
  }

  private func permits() async throws -> Bool {
    if let moved {
      return await moved.source.permitsTransferUndo(moved.id) && self.moved?.id == moved.id
    }
    let ids = receipts.mapValues(\.undo.id)
    guard !ids.isEmpty else { return false }
    for receipt in receipts.values {
      do {
        guard try await receipt.worker.permits(receipt.undo, in: receipt.inbox) else {
          return false
        }
      } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch { return false }
    }
    return ids == receipts.mapValues(\.undo.id)
  }

  /// `refreshed` names the mailboxes the window sends queued changes for after this.
  func undo(refreshed: Set<MailboxScope>) async throws -> SearchCoordinator.Outcome {
    guard !undoing, !receipts.isEmpty || moved != nil else { throw MailboxFailure.invalidated }
    undoing = true
    defer { undoing = false }
    guard try await permits() else { throw MailboxFailure.unavailable }
    var outcome = SearchCoordinator.Outcome()
    if let moved {
      try await moved.source.undoTransfer(moved.id)
      if self.moved?.id == moved.id { self.moved = nil }
      try await send([moved.source, moved.target].filter { !refreshed.contains($0.scope) })
      outcome.changed = 1
      return outcome
    }
    var undone = [MailboxWorker]()
    for (scope, receipt) in receipts {
      do {
        outcome.changed += try await receipt.worker.undo(receipt.undo, in: receipt.inbox)
        undone.append(receipt.worker)
        if receipts[scope]?.undo.id == receipt.undo.id { receipts[scope] = nil }
      } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch { outcome.failures[scope] = error as? MailboxFailure ?? .unavailable }
    }
    outcome.hasUndo = !receipts.isEmpty
    try await send(undone.filter { !refreshed.contains($0.scope) })
    return outcome
  }

  /// Sends what Undo queued in mailboxes this window doesn't refresh. A failure waits in the
  /// mailbox's queue for its next refresh.
  private func send(_ workers: [MailboxWorker]) async throws {
    for worker in workers {
      do { try await worker.reconnect() } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch {}
    }
  }
}
