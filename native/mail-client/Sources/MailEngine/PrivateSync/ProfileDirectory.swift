import MailDomain

@MainActor struct ProfileDirectory {
  let vault: any PrivateSyncOperations

  func refresh(_ command: SessionCoordinator.SyncCommand) async throws {
    try await vault.refreshProfiles()
    guard case .move(let connection, let source, let destination) = command else { return }
    guard destination != "unavailable", !destination.isEmpty,
      let mailbox = try vault.localMailboxes().connections.first(where: { $0.id == connection.id }),
      let epoch = mailbox.epoch, epoch == connection.epoch, mailbox.published
    else { throw SyncFailure.changed }
    let descriptors = try await vault.descriptors(readback: false)
    guard let live = descriptors[mailbox.record], live.readable, !live.removed, live.epoch == epoch,
      try vault.assignedProfile(mailbox.id) == source
    else { throw SyncFailure.changed }
    guard source != destination else { return }
    guard try await vault.assign(mailbox.id, to: destination) else { throw SyncFailure.changed }
  }
}
