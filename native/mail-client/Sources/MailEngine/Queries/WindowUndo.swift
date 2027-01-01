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
  /// Whether the person discarded part of the latest change, or Undo returned only part of it. It
  /// then did less than it said.
  package private(set) var reduced = false
  private var workers = [MailboxScope: MailboxWorker]()

  package init() {}

  deinit {
    for worker in workers.values { Task { [id] in await worker.forgetUndo(of: id) } }
  }

  /// The worker drops this window's receipts with it, whichever of them Undo still offers.
  func follow(_ worker: MailboxWorker) { workers[worker.scope] = worker }

  /// The mailboxes of the change that Undo reverses.
  var scopes: Set<MailboxScope> {
    var scopes = Set(receipts.keys)
    if let moved { scopes.formUnion([moved.source.scope, moved.target.scope]) }
    return scopes
  }

  /// A new change ends the last one's Undo. Only the latest change can then offer its own.
  @discardableResult func begin(_ change: UUID = UUID()) -> UUID {
    receipts = [:]
    moved = nil
    reduced = false
    self.change = change
    return change
  }

  func finish(_ change: UUID, _ receipts: [MailboxScope: Receipt]) {
    if self.change == change { self.receipts = receipts }
  }

  func finish(_ change: UUID, _ move: Move) {
    if self.change == change { moved = move }
  }

  /// Between two searches the window has no coordinator to report a removed device.
  package func offered() async -> Bool {
    let change = change
    for worker in workers.values where await worker.reducedChanges.contains(change) {
      if self.change == change { reduced = true }
    }
    let account = scopes.first?.account
    do { return try await permitted() } catch {
      if let account { await SearchCoordinator.revokeWindows(of: account) }
      return false
    }
  }

  /// Throws only when this device was removed. Each list asks this before it shows, so it waits
  /// for no server. Undo itself asks.
  func permitted() async throws -> Bool {
    guard !undoing else { return false }
    return try await permits()
  }

  private func permits() async throws -> Bool {
    if let moved {
      let source = try await moved.source.readable(locally: true)?.0.cacheOnly == false
      let target = try await moved.target.readable(locally: true)?.0.cacheOnly == false
      // Until the copy is sent, Undo only drops the move from the source.
      let sent = await moved.source.moved[moved.id] != nil
      guard source, target || !sent else { return false }
      return try await moved.source.permitsTransferUndo(moved.id) && self.moved?.id == moved.id
    }
    let asked = receipts
    var permitted = true
    // One that forbids Undo does not hide that the person discarded part of another.
    for (scope, receipt) in asked {
      let allowed = try await receipt.worker.permits(receipt.undo, in: receipt.inbox)
      if await !dropIfEmpty(receipt, of: scope), !allowed { permitted = false }
    }
    // Another check can drop an empty one meanwhile, but a newer change was not asked about.
    return permitted && !receipts.isEmpty
      && receipts.allSatisfy { asked[$0]?.undo.id == $1.undo.id }
  }

  /// A mailbox can find at any time that all its messages were already gone. Undo then belongs to
  /// the other mailboxes. One that the person emptied by discarding still reduced the change.
  private func dropIfEmpty(_ receipt: Receipt, of scope: MailboxScope) async -> Bool {
    let excluded = await receipt.worker.exclusions(of: receipt.undo, in: receipt.inbox)
    if receipts[scope]?.undo.id == receipt.undo.id {
      if excluded.discarded { reduced = true }
      if excluded.all { receipts[scope] = nil }
    }
    return excluded.all
  }

  /// `report` hears which mailbox permanently refused it, also once every list has closed.
  func undo(report: (@Sendable (MailboxScope) -> Void)? = nil) async throws
    -> SearchCoordinator.Outcome
  {
    guard !undoing, !receipts.isEmpty || moved != nil else { throw MailboxFailure.invalidated }
    undoing = true
    defer { undoing = false }
    guard try await permits() else { throw MailboxFailure.unavailable }
    var outcome = SearchCoordinator.Outcome()
    if let moved {
      outcome.saved = try await moved.source.undoTransfer(moved.id, report: report)
      if self.moved?.id == moved.id { self.moved = nil }
      outcome.changed = 1
      return outcome
    }
    for (scope, receipt) in receipts {
      let refused: (@Sendable () -> Void)? = if let report { { report(scope) } } else { nil }
      do {
        outcome.changed += try await receipt.worker.undo(
          receipt.undo, in: receipt.inbox, report: refused)
        outcome.saved.append(receipt.worker)
        if receipts[scope]?.undo.id == receipt.undo.id { receipts[scope] = nil }
      } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch {
        if await dropIfEmpty(receipt, of: scope) { continue }
        outcome.failures[scope] = error as? MailboxFailure ?? .unavailable
      }
    }
    // Nothing is left that Undo could return.
    guard outcome.changed > 0 || !outcome.failures.isEmpty else { throw MailboxFailure.unavailable }
    outcome.hasUndo = !receipts.isEmpty
    if outcome.changed > 0, outcome.hasUndo { reduced = true }
    return outcome
  }
}
