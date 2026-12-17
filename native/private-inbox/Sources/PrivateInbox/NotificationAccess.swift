import Foundation

extension DraftSync {
  // Read only the records for this incarnation. Never trust a cached switch after
  // a pull fails, or a cached Profile after a move to a different one.
  func notificationRules(mailbox: MailboxConnection, epoch: String, profile: String, saved: Data?)
    async throws -> (enabled: Bool, published: String?)
  {
    guard let session else { throw RegistrationError.unavailable }
    func open<T: Decodable>(_ type: T.Type, _ kind: String, _ key: String, _ version: Int)
      async throws -> T?
    {
      let id = try ring.identifier(kind, key)
      guard let row = try await backend.get(session, product, id) else { return nil }
      guard row.payloadIdentifier == id else { throw RegistrationError.unavailable }
      let data = try ring.open(
        record: row.encryptedPayload, account: owner, identifier: id,
        schemaVersion: version)
      return try JSONDecoder().decode(type, from: data)
    }
    let record = try ring.identifier("mailbox", mailbox.receipt.account)
    guard
      let policy = try await open(
        MailboxNotificationsRecord.self, "mailbox-notifications",
        record, MailboxNotificationsRecord.schemaVersion),
      policy.record == record, policy.epoch == epoch, policy.version > 0, policy.enabled
    else { return (false, nil) }
    // Respect the maintained client's saved version floor, including a locally muted record.
    if let saved {
      struct Policies: Decodable { let notifications: [MailboxNotificationsRecord]? }
      let known = try JSONDecoder().decode(Policies.self, from: saved).notifications ?? []
      for previous in known where previous.record == record {
        guard previous.version < policy.version || previous == policy else { return (false, nil) }
      }
    }
    // A remote removal leaves the separate switch and Profile assignment intact.
    guard
      let descriptor = try await open(
        MailboxDescriptor.self, "mailbox", mailbox.receipt.account,
        MailboxDescriptor.schemaVersion), descriptor.removed != true, descriptor.epoch == epoch,
      descriptor.provider == mailbox.receipt.mailProvider.rawValue,
      descriptor.address == mailbox.receipt.address
    else { return (false, nil) }
    let assignment = try await open(
      MailboxProfileRecord.self, "mailbox-profile", record,
      MailboxProfileRecord.schemaVersion)
    if let assignment {
      guard assignment.record == record, assignment.version > 0 else {
        throw RegistrationError.unavailable
      }
    }
    let current = assignment?.epoch == epoch ? assignment?.profile : "default"
    guard current == profile else { return (false, nil) }
    guard
      let inbox = try await open(
        InboxPreferencesRecord.self, InboxPreferencesRecord.kind,
        profile, InboxPreferencesRecord.schemaVersion)
    else { return (true, nil) }
    guard inbox.id == profile, inbox.version > 0, let document = inbox.content
    else { throw RegistrationError.unavailable }
    return (true, document)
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
