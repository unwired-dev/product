import Foundation
import MailDomain

extension Draft {
  public static func signature(from text: String) throws -> [Block] {
    let body = try decodeDraftValue([Block].self, Data(text.utf8))
    guard !body.isEmpty, body.allSatisfy({ $0.valid(tables: false, images: false) })
    else { throw DraftFailure.invalid }
    return body
  }
}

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
    case .signature(let scope, let address, let body, let revision):
      guard let profile = scope.profile else { throw SyncFailure.changed }
      let live = try await check(scope.connection, in: profile)
      guard live.matchesAddress else { throw SyncFailure.changed }
      let text = try body.map {
        let encoded = String(decoding: try JSONEncoder().encode($0), as: UTF8.self)
        _ = try Draft.signature(from: encoded)
        return encoded
      }
      try await vault.chooseSignature(
        scope, address: address, text: text, replacing: revision,
        descriptorRevision: live.revision)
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
