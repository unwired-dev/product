import Foundation

extension DraftSync {
  private func openNotificationRecord<T: Decodable>(
    _ type: T.Type, _ kind: String, _ key: String, _ version: Int
  ) async throws -> (value: T, revision: Double)? {
    guard let session else { throw RegistrationError.unavailable }
    let id = try ring.identifier(kind, key)
    guard let row = try await backend.get(session, product, id) else { return nil }
    guard row.payloadIdentifier == id else { throw RegistrationError.unavailable }
    let data = try ring.open(
      record: row.encryptedPayload, account: owner, identifier: id,
      schemaVersion: version)
    return (try JSONDecoder().decode(type, from: data), row.updatedAt)
  }

  // A missing switch is off. A removed mailbox or an unreadable or stale switch
  // cannot be edited, and must never authorize a notification.
  func notificationChoice(
    mailbox: MailboxConnection, epoch: String, profile: String, saved: Data?,
    delivery: Bool, change: (enabled: Bool, version: Int)?, validate: () throws -> Void
  ) async throws -> (enabled: Bool, version: Int, published: String?)? {
    let record = try ring.identifier("mailbox", mailbox.receipt.account)
    let row = try await openNotificationRecord(
      MailboxNotificationsRecord.self, "mailbox-notifications",
      record, MailboxNotificationsRecord.schemaVersion)
    let policy = row?.value
    if let policy {
      guard policy.record == record, !policy.epoch.isEmpty, policy.version > 0 else { return nil }
    }
    let enabled = policy?.epoch == epoch && policy?.enabled == true
    if delivery && !enabled { return nil }
    let version = policy?.version ?? 0
    // Respect the maintained client's saved version floor, including a locally muted record.
    if let saved {
      struct Policies: Decodable { let notifications: [MailboxNotificationsRecord]? }
      let known = try JSONDecoder().decode(Policies.self, from: saved).notifications ?? []
      for previous in known where previous.record == record {
        guard previous.version < version || previous == policy else { return nil }
      }
    }
    // A remote removal leaves the separate switch and Profile assignment intact.
    guard
      let descriptor = try await openNotificationRecord(
        MailboxDescriptor.self, "mailbox", mailbox.receipt.account,
        MailboxDescriptor.schemaVersion)?.value, descriptor.removed != true,
      descriptor.epoch == epoch,
      descriptor.provider == mailbox.receipt.mailProvider.rawValue,
      descriptor.address == mailbox.receipt.address
    else { return nil }
    let assignment = try await openNotificationRecord(
      MailboxProfileRecord.self, "mailbox-profile", record,
      MailboxProfileRecord.schemaVersion)?.value
    if let assignment {
      guard assignment.record == record, assignment.version > 0 else {
        throw RegistrationError.unavailable
      }
    }
    let current = assignment?.epoch == epoch ? assignment?.profile : "default"
    guard current == profile else { return nil }
    try validate()
    if delivery { return (enabled, version, try await notificationInbox(profile: profile)) }
    guard let change else { return (enabled, version, nil) }
    guard let session, change.version == version, version < Int.max else {
      throw PrivateInboxError.conflict
    }
    let next = MailboxNotificationsRecord(
      record: record, epoch: epoch, version: version + 1, enabled: change.enabled)
    let id = try ring.identifier("mailbox-notifications", record)
    let sealed = try ring.seal(
      record: JSONEncoder().encode(next), account: owner, identifier: id,
      schemaVersion: MailboxNotificationsRecord.schemaVersion)
    try Task.checkCancellation()
    let stored = try await backend.put(session, product, id, sealed, row?.revision)
    guard stored.payloadIdentifier == id, stored.encryptedPayload == sealed else {
      throw PrivateInboxError.conflict
    }
    return (next.enabled, next.version, nil)
  }

  private func notificationInbox(profile: String) async throws -> String? {
    guard
      let inbox = try await openNotificationRecord(
        InboxPreferencesRecord.self, InboxPreferencesRecord.kind,
        profile, InboxPreferencesRecord.schemaVersion)?.value
    else { return nil }
    guard inbox.id == profile, inbox.version > 0, let document = inbox.content
    else { throw RegistrationError.unavailable }
    return document
  }
}

extension SessionVault {
  public func checkNotificationRevisions(account: String, drafts: Int, reminders: Int) async throws
  {
    _ = try await store.draftWork { cache, owner in
      guard owner == account,
        try cache.openSendReminderDocument(owner: owner).revision == reminders,
        try cache.openDraftDocument(owner: owner).revision == drafts
      else { throw PrivateInboxError.mailboxInvalidated }
    }
  }
}
