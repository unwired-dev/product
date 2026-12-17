import Foundation

extension SessionVault {
  public enum PreferenceFile: String, Sendable {
    case inbox, reading, compose, blocked

    var record: any SyncedRecord.Type {
      switch self {
      case .inbox: InboxPreferencesRecord.self
      case .reading: ReadingPreferencesRecord.self
      case .compose: ComposePreferencesRecord.self
      case .blocked: BlockedSendersRecord.self
      }
    }
  }

  public func openPreferences(_ file: PreferenceFile, account: String) async throws
    -> (revision: Int, document: String?)
  {
    try await store.draftWork { cache, owner in
      guard owner == account else { throw PrivateInboxError.mailboxInvalidated }
      switch file {
      case .inbox: return try cache.openInboxPreferenceDocument(owner: owner)
      case .reading: return try cache.openReadingPreferenceDocument(owner: owner)
      case .compose: return try cache.openComposePreferenceDocument(owner: owner)
      case .blocked: return try cache.openBlockedSenderDocument(owner: owner)
      }
    }.1
  }

  public func savePreferences(
    _ file: PreferenceFile, account: String, revision: Int, document: String
  )
    async throws -> Int
  {
    try await store.draftWork { cache, owner in
      guard owner == account else { throw PrivateInboxError.mailboxInvalidated }
      let commit =
        switch file {
        case .inbox: cache.commitInboxPreferenceDocument
        case .reading: cache.commitReadingPreferenceDocument
        case .compose: cache.commitComposePreferenceDocument
        case .blocked: cache.commitBlockedSenderDocument
        }
      do { return try commit(owner, revision, document) } catch PrivateInboxError.conflict {
        throw WriteFailure.changed
      }
    }.1
  }

  public func pullPreferences(_ file: PreferenceFile, account: String, profile: String) async throws
    -> (version: Int, updatedAt: Double, document: String)?
  {
    let sync = try await store.prepareDraftSync(owner: account)
    func pull<R: SyncedRecord>(_ type: R.Type) async throws -> (Int, Double, String)? {
      let id = try sync.identifier(type, profile)
      guard let session = sync.session else { throw RegistrationError.unavailable }
      guard let row = try await sync.backend.get(session, sync.product, id) else { return nil }
      guard row.payloadIdentifier == id else { throw WriteFailure.changed }
      let bytes = try sync.ring.open(
        record: row.encryptedPayload, account: account,
        identifier: id, schemaVersion: R.schemaVersion)
      let record = try JSONDecoder().decode(R.self, from: bytes)
      guard record.id == profile, record.version > 0, record.version < Int.max,
        let document = record.content
      else { throw WriteFailure.changed }
      return (record.version, row.updatedAt, document)
    }
    do { return try await pull(file.record) } catch {
      try await store.draftSyncFailure(owner: account, error: error); throw error
    }
  }

  public func pushPreferences(
    _ file: PreferenceFile, account: String, profile: String,
    document: String, version: Int, expected: Double?
  ) async throws -> Bool {
    let sync = try await store.prepareDraftSync(owner: account)
    func push<R: SyncedRecord>(_ type: R.Type) async throws -> Bool {
      let result = try await sync.push(
        R(id: profile, version: version, content: document), expected: expected)
      return result["committed"] as? Bool == true
    }
    do { return try await push(file.record) } catch {
      try await store.draftSyncFailure(owner: account, error: error); throw error
    }
  }
}
