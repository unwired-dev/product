import Foundation
import MailDomain

/// One window's latest Undo. Each edit of a search opens a new `SearchCoordinator`, so the window
/// keeps this and passes it to every one of them. Another window or Profile needs its own.
public actor WindowUndo {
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

  public init() {}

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

  /// Throws only when this device was removed.
  package func permitted() async throws -> Bool {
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

  func undo() async throws -> SearchCoordinator.Outcome {
    guard !undoing, !receipts.isEmpty || moved != nil else { throw MailboxFailure.invalidated }
    undoing = true
    defer { undoing = false }
    guard try await permits() else { throw MailboxFailure.unavailable }
    var outcome = SearchCoordinator.Outcome()
    if let moved {
      try await moved.source.undoTransfer(moved.id)
      // A peer this window doesn't refresh sends the copy to its Trash now. A failure waits in
      // its queue for the next refresh.
      do { try await moved.target.reconnect() } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch {}
      if self.moved?.id == moved.id { self.moved = nil }
      outcome.changed = 1
      return outcome
    }
    for (scope, receipt) in receipts {
      do {
        outcome.changed += try await receipt.worker.undo(receipt.undo, in: receipt.inbox)
        if receipts[scope]?.undo.id == receipt.undo.id { receipts[scope] = nil }
      } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch { outcome.failures[scope] = error as? MailboxFailure ?? .unavailable }
    }
    outcome.hasUndo = !receipts.isEmpty
    return outcome
  }
}
