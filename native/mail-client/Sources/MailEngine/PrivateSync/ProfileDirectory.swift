import MailDomain

@MainActor struct ProfileDirectory {
  let vault: any PrivateSyncOperations

  func refresh(_ command: SessionCoordinator.SyncCommand) async throws {
    try await vault.refreshProfiles()
    switch command {
    case .move(let connection, let source, let destination):
      guard destination != "unavailable", !destination.isEmpty else { throw SyncFailure.changed }
      _ = try await check(connection, in: source)
      guard source != destination else { return }
      guard try await vault.assign(connection.id, to: destination) else {
        throw SyncFailure.changed
      }
    case .chooseSender(let scope, let address, let previous):
      guard let profile = scope.profile else { throw SyncFailure.changed }
      let live = try await check(scope.connection, in: profile)
      guard live.matchesAddress else { throw SyncFailure.changed }
      try await vault.chooseSender(
        scope, address: address, descriptorRevision: live.revision, replacing: previous)
    default: break
    }
  }

  private func check(_ connection: MailboxScope.Connection, in source: String) async throws
    -> SyncedDescriptor
  {
    guard
      let mailbox = try vault.localMailboxes().connections.first(where: { $0.id == connection.id }),
      let epoch = mailbox.epoch, epoch == connection.epoch, mailbox.published
    else { throw SyncFailure.changed }
    let descriptors = try await vault.descriptors(readback: false)
    guard let live = descriptors[mailbox.record], live.readable, !live.removed, live.epoch == epoch,
      try vault.assignedProfile(mailbox.id) == source
    else { throw SyncFailure.changed }
    return live
  }
}
