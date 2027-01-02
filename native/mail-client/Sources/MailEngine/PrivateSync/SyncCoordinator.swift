import Foundation
import MailDomain

@MainActor struct SyncCoordinator {
  let vault: any PrivateSyncOperations

  func synchronize(_ command: SessionCoordinator.SyncCommand) async throws {
    let trust = TrustCoordinator(vault: vault)
    if case .cancelRevocation = command {
      // Discarding an unsubmitted proposal is local, even after sign-in expires.
      return try await trust.perform(command)
    }
    if case .confirmBackup(let entry) = command {
      // The key and its check stay on this device, so this needs no current sign-in either.
      return try vault.confirmBackup(entry)
    }
    defer { vault.finishSync() }
    try vault.beginSync()
    let state = try vault.trust()
    // Product Sign-In and device proof can recover the exact committed
    // wrapper. The vault forbids a write without the device encryption key.
    if !state.deviceKey, state.replacing {
      switch command {
      case .prepareRecoveryKey, .replaceRecoveryKey: return try await trust.perform(command)
      default: break
      }
    }
    if case .confirmRevocation = command {
      guard !state.pending, state.deviceKey || state.removalSubmitted == true
      else { throw SessionFailure.unavailable }
      try await trust.perform(command)
      return
    }
    let recovery: String? = if case .recover(let entry) = command { entry } else { nil }
    guard try await trust.settle(recovery: recovery) else {
      if case .refresh = command { return }
      throw SyncFailure.recoveryRequired
    }
    // A completed trust command must not be retried because of a later mailbox failure.
    switch command {
    case .refresh, .move, .recover, .signature, .chooseSender: break
    default: return try await trust.perform(command)
    }
    for attempt in 0...1 {
      do {
        let profiles = ProfileDirectory(vault: vault)
        // A sender choice must validate the published descriptor as it stands.
        // Ordinary reconciliation can republish a different local address.
        if case .signature = command { return try await profiles.refresh(command) }
        if case .chooseSender = command { return try await profiles.refresh(command) }
        try await reconcile()
        try await profiles.refresh(command)
        switch command {
        case .refresh: try await vault.reportActivity()
        case .recover:
          // Admission is complete. A later refresh can retry the report.
          do { try await vault.reportActivity() } catch let failure as SessionFailure
            where [.deleted, .revoked, .locked, .cancelled].contains(failure)
          {
            throw failure
          } catch is CancellationError { throw SessionFailure.cancelled } catch { return }
        default: break
        }
        return
      } catch SyncFailure.rotationRequired where attempt == 0 {
        try await vault.catchUp()
      }
    }
  }

  private func reconcile() async throws {
    let local = try vault.localMailboxes()
    var records = try await vault.descriptors(readback: false)
    for removal in local.removals {
      let row = records[removal.record]
      if let row, !row.readable || row.removed || !matches(removal, row) { continue }
      _ = try await vault.publish(
        removal.record, epoch: removal.epoch ?? "legacy",
        removed: true, revision: row?.revision)
    }
    if !local.removals.isEmpty { records = try await vault.descriptors(readback: false) }
    for mailbox in local.connections {
      try await reconcile(mailbox, row: records[mailbox.record], removals: local.removals)
    }

    // Consent may adopt a CAS winner, never a further incarnation first seen on read-back.
    let final = try await vault.descriptors(readback: true)
    for mailbox in try vault.localMailboxes().connections {
      guard let row = final[mailbox.record], row.readable else { continue }
      if row.removed || (row.epoch != nil && row.epoch != mailbox.epoch) {
        try await vault.purgeMailbox(mailbox.id)
      } else if !mailbox.published {
        try vault.checkpoint(mailbox.id, epoch: mailbox.epoch, published: true)
      }
    }
    // A mailbox removed more than once settles as a whole, once none of its removals is still live.
    try await vault.settleRemovals(
      local.removals.compactMap { removal in
        guard let row = final[removal.record], row.readable,
          row.removed
            || !local.removals.contains(where: { $0.record == removal.record && matches($0, row) })
        else { return nil }
        return removal.record
      })
  }

  private func matches(_ removal: SyncRemoval, _ row: SyncedDescriptor) -> Bool {
    row.epoch == nil || row.epoch == (removal.epoch ?? "legacy")
  }

  private func reconcile(_ mailbox: SyncConnection, row: SyncedDescriptor?, removals: [SyncRemoval])
    async throws
  {
    var epoch = mailbox.epoch ?? UUID().uuidString
    var canAdopt = !mailbox.published && mailbox.fresh
    if let row {
      guard row.readable else { return }
      let recreate = removals.contains { $0.record == mailbox.record && matches($0, row) }
      let observed = mailbox.observed == (row.epoch ?? "")
      if row.removed {
        guard !mailbox.published, mailbox.epoch == nil || mailbox.epoch != row.epoch,
          mailbox.fresh || recreate
        else { return try await vault.purgeMailbox(mailbox.id) }
        canAdopt = true
      } else if let live = row.epoch, live != mailbox.epoch,
        !(mailbox.epoch == nil && (live == "legacy" || observed))
      {
        guard !mailbox.published, mailbox.fresh || recreate || observed
        else { return try await vault.purgeMailbox(mailbox.id) }
        if !recreate || mailbox.epoch == nil {
          try vault.checkpoint(mailbox.id, epoch: live, published: false)
          return
        }
        canAdopt = true
      } else {
        epoch =
          row.epoch == nil && !mailbox.published && !recreate
          ? "legacy" : mailbox.epoch ?? row.epoch ?? "legacy"
        if epoch != mailbox.epoch {
          try vault.checkpoint(mailbox.id, epoch: epoch, published: false)
        }
        guard !row.matchesAddress || row.epoch != epoch else { return }
        canAdopt = false
      }
    }
    guard mailbox.usable else { return }
    let winner = try await vault.publish(
      mailbox.record, epoch: epoch, removed: false, revision: row?.revision)
    guard winner.readable else { return }
    guard !winner.removed, winner.epoch == epoch || canAdopt
    else { return try await vault.purgeMailbox(mailbox.id) }
    try vault.checkpoint(mailbox.id, epoch: winner.epoch, published: true)
  }
}
