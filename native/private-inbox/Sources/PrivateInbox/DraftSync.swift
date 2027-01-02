import CryptoKit
import Foundation

// A Product Sync record TypeScript merges: its item's identifier, the record's write count and the
// item's JSON, or nil once removed, sealed together so a record cannot be moved to another item or
// served as a newer one. `field` names the JSON as TypeScript reads it.
protocol SyncedRecord: Codable {
  static var kind: String { get }
  static var field: String { get }
  static var schemaVersion: Int { get }
  var id: String { get }
  var version: Int { get }
  var content: String? { get }
  init(id: String, version: Int, content: String?)
}

// One Draft's Product Sync record.
struct DraftRecord: SyncedRecord, Equatable {
  static let kind = "draft"
  static let field = "draft"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let draft: String?
  var content: String? { draft }
  init(id: String, version: Int, draft: String?) {
    self.id = id
    self.version = version
    self.draft = draft
  }
  init(id: String, version: Int, content: String?) {
    self.init(id: id, version: version, draft: content)
  }
}

// One Mail Template's Product Sync record; the template's JSON names the Mail Profile that owns it.
struct MailTemplateRecord: SyncedRecord, Equatable {
  static let kind = "profile-template"
  static let field = "template"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let template: String?
  var content: String? { template }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    template = content
  }
}

// One Mail Profile's Blocked Senders record: each address's latest block or unblock, as JSON naming
// the Profile, whose identifier is the record's.
struct BlockedSendersRecord: SyncedRecord, Equatable {
  static let kind = "profile-blocked-senders"
  static let field = "senders"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let senders: String?
  var content: String? { senders }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    senders = content
  }
}

// One Mail Profile's Mail Rules record: each rule's latest version or removal, as JSON naming the
// Profile, whose identifier is the record's.
struct MailRulesRecord: SyncedRecord, Equatable {
  static let kind = "profile-mail-rules"
  static let field = "rules"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let rules: String?
  var content: String? { rules }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    rules = content
  }
}

// One Mail Profile's Inbox presentation preferences record (ADR 0019's
// `mail-workflow-preferences:inbox`): each field's latest value, as JSON naming the Profile, whose
// identifier is the record's.
struct InboxPreferencesRecord: SyncedRecord, Equatable {
  static let kind = "profile-inbox-preferences"
  static let field = "preferences"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let preferences: String?
  var content: String? { preferences }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    preferences = content
  }
}

// One Mail Profile's compose preferences record (ADR 0019's `mail-workflow-preferences:compose`),
// such as the addresses its Recipient Suggestions no longer offer: each field's latest value, as
// JSON naming the Profile, whose identifier is the record's.
struct ComposePreferencesRecord: SyncedRecord, Equatable {
  static let kind = "profile-compose-preferences"
  static let field = "preferences"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let preferences: String?
  var content: String? { preferences }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    preferences = content
  }
}

// One Mail Profile's reading preferences record (ADR 0019's `mail-workflow-preferences:reading`),
// such as when opening a message marks it read: each field's latest value, as JSON naming the
// Profile, whose identifier is the record's.
struct ReadingPreferencesRecord: SyncedRecord, Equatable {
  static let kind = "profile-reading-preferences"
  static let field = "preferences"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let preferences: String?
  var content: String? { preferences }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    preferences = content
  }
}

// One Mailbox Connection's Pins record: each Thread's latest Pin or Unpin, as JSON naming the
// connection, whose identifier is the record's.
struct PinsRecord: SyncedRecord, Equatable {
  static let kind = "mailbox-pins"
  static let field = "pins"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let pins: String?
  var content: String? { pins }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    pins = content
  }
}

// One Thread's Snooze record: its latest Snooze or the end of it, as JSON. The record's id names the
// connection and the Thread, inside the sealed payload only.
struct ThreadSnoozeRecord: SyncedRecord, Equatable {
  static let kind = "thread-snooze"
  static let field = "snooze"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let snooze: String?
  var content: String? { snooze }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    snooze = content
  }
}

// One message's Categories record: what System Categorization assigned and the person changed, as
// JSON. The record's id names the connection and the message, inside the sealed payload only.
struct MessageCategoriesRecord: SyncedRecord, Equatable {
  static let kind = "mailbox-message-categories"
  static let field = "categories"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let categories: String?
  var content: String? { categories }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    categories = content
  }
}

// One Draft's Send Reminder record: the reminder, naming the Draft and its Mail Profile, or its
// removal, as JSON. It holds none of the Draft's content.
struct SendReminderRecord: SyncedRecord, Equatable {
  static let kind = "send-reminder"
  static let field = "reminder"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let reminder: String?
  var content: String? { reminder }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    reminder = content
  }
}

// One Saved Search's Product Sync record; the search's JSON names the Mail Profile that owns it.
struct SavedSearchRecord: SyncedRecord, Equatable {
  static let kind = "profile-saved-search"
  static let field = "search"
  static let schemaVersion = 1
  let id: String
  let version: Int
  let search: String?
  var content: String? { search }
  init(id: String, version: Int, content: String?) {
    self.id = id
    self.version = version
    search = content
  }
}

// The signed-in Trusted Device's Product Sync of its Drafts, Mail Templates, Send Reminders,
// Blocked Senders, Inbox preferences, Pins, Message Categories and Saved Searches: everything it
// needs, read once under the registration gate, so network work runs without holding Draft storage
// or Gmail. The clients merge them; this only seals, opens and moves records and asset chunks.
@MainActor struct DraftSync {
  // Chunks stay well within a Convex document once sealed and base64-encoded.
  static let chunkSize = 512 * 1024
  static let chunkSchemaVersion = 1
  let backend: ProductSyncBackend
  // Nil for a delivery claim, notification rules or a local manual alias check. Sign in with Apple
  // cannot renew a Product Sign-In after a relaunch, and queued mail must still send.
  let session: ProductSignInIdentity?
  let product: ProductRegistrationReceipt
  let ring: ProductSyncKeyRing
  var owner: String { product.productAccountId }

  func identifier(draft id: String) throws -> String { try identifier(DraftRecord.self, id) }
  func identifier<R: SyncedRecord>(_: R.Type, _ id: String) throws -> String {
    try ring.identifier(R.kind, id)
  }

  private func signedIn() throws -> ProductSignInIdentity {
    guard let session else { throw RegistrationError.unavailable }
    return session
  }

  // This device's claim to send Draft `id`, under an identifier that tells Convex nothing about it.
  func claimDelivery(draft id: String) async throws -> [String: Any] {
    let claimed = try await backend.claimDelivery(
      product, try ring.identifier("draft-delivery", id))
    return ["owner": owner, "claimed": claimed]
  }

  // Every chunk is bound to its asset's identifier and digest and to its position.
  func identifiers(asset id: String, digest: String, size: Int) throws -> [String] {
    let base = try ring.identifier("draft-asset", id + "\n" + digest)
    return (0..<max(1, (size + Self.chunkSize - 1) / Self.chunkSize)).map { base + ".\($0)" }
  }

  func pull(known: [String]) async throws -> [String: Any] {
    try await pull(DraftRecord.self, known: known)
  }

  // Records that open for this account under their own item's identifier. A record of a `known`
  // item that exists but does not open is reported as unreadable rather than absent, so it is never
  // taken for a deletion.
  func pull<R: SyncedRecord>(_: R.Type, known: [String]) async throws -> [String: Any] {
    let result = try await readRecords(R.self, known: known)
    let records: [[String: Any]] = result.records.map {
      [
        "id": $0.id, "version": $0.version, "updatedAt": $0.updatedAt,
        R.field: $0.draft as Any? ?? NSNull(),
      ]
    }
    return ["owner": owner, "records": records, "unreadable": result.unreadable]
  }

  func readRecords<R: SyncedRecord>(_: R.Type, known: [String]) async throws
    -> (records: [DraftAccess.Record], unreadable: [String])
  {
    try open(
      R.self, try await backend.list(try signedIn(), product, R.kind + "."),
      known: try identifiers(R.self, known))
  }

  // Only these items' records, for a kind with too many to list.
  func readRecords<R: SyncedRecord>(_: R.Type, exactly ids: [String]) async throws
    -> (records: [DraftAccess.Record], unreadable: [String])
  {
    let known = try identifiers(R.self, ids)
    let listed = try await backend.getAll(try signedIn(), product, known.keys.sorted())
    var result = try open(R.self, listed.compactMap(\.row), known: known)
    // One envelope this version cannot decode leaves the others readable.
    result.unreadable += listed.filter { $0.row == nil }.compactMap { known[$0.payloadIdentifier] }
    return result
  }

  private func identifiers<R: SyncedRecord>(_: R.Type, _ ids: [String]) throws -> [String: String] {
    Dictionary(
      try ids.map { (try identifier(R.self, $0), $0) }, uniquingKeysWith: { first, _ in first })
  }

  private func open<R: SyncedRecord>(
    _: R.Type, _ payloads: [StoredPayload], known: [String: String]
  ) throws -> (records: [DraftAccess.Record], unreadable: [String]) {
    var records: [DraftAccess.Record] = []
    var unreadable: [String] = []
    for stored in payloads {
      let record = try? JSONDecoder().decode(
        R.self,
        from: ring.open(
          record: stored.encryptedPayload, account: owner, identifier: stored.payloadIdentifier,
          schemaVersion: R.schemaVersion))
      guard let record, try identifier(R.self, record.id) == stored.payloadIdentifier else {
        if let id = known[stored.payloadIdentifier] { unreadable.append(id) }
        continue
      }
      records.append((record.id, record.version, stored.updatedAt, record.content))
    }
    return (records, unreadable)
  }

  func push(id: String, version: Int, draft: String?, expected: Double?) async throws
    -> [String: Any]
  {
    try await push(DraftRecord(id: id, version: version, draft: draft), expected: expected)
  }

  // A nil content is a sealed deletion tombstone retaining its version and identifier. Every write
  // compares `expected`; a lost reply is reconciled by the next pull.
  func push<R: SyncedRecord>(_ record: R, expected: Double?) async throws -> [String: Any] {
    guard let updatedAt = try await writeRecord(record, expected: expected) else {
      return ["owner": owner, "committed": false]
    }
    return ["owner": owner, "committed": true, "updatedAt": updatedAt]
  }

  func writeRecord<R: SyncedRecord>(_ record: R, expected: Double?) async throws -> Double? {
    let identifier = try identifier(R.self, record.id)
    let sealed = try ring.seal(
      record: JSONEncoder().encode(record),
      account: owner, identifier: identifier, schemaVersion: R.schemaVersion)
    let stored: StoredPayload
    do {
      stored = try await backend.put(try signedIn(), product, identifier, sealed, expected)
    } catch {
      if error as? RegistrationError == .revoked || error as? RegistrationError == .deleted {
        throw error
      }
      // Convex refuses a compare-and-set against a record that was deleted meanwhile: that is a
      // conflict for the next pull. Any other failure is reported.
      guard error as? ProductSyncWriteFailure == .payloadChanged, expected != nil,
        try await backend.get(try signedIn(), product, identifier) == nil
      else { throw error }
      return nil
    }
    guard stored.payloadIdentifier == identifier, stored.encryptedPayload == sealed else {
      return nil
    }
    return stored.updatedAt
  }

  // Seals verified bytes in chunks. A chunk already stored is kept rather than replaced; its
  // content is checked against the digest when it is downloaded.
  func upload(_ bytes: Data, id: String, digest: String) async throws {
    for (index, identifier) in try identifiers(asset: id, digest: digest, size: bytes.count)
      .enumerated()
    {
      let start = bytes.startIndex + index * Self.chunkSize
      let chunk = bytes[start..<min(start + Self.chunkSize, bytes.endIndex)]
      let sealed = try ring.seal(
        record: Data(chunk), account: owner, identifier: identifier,
        schemaVersion: Self.chunkSchemaVersion)
      let stored = try await backend.put(try signedIn(), product, identifier, sealed, nil)
      guard stored.payloadIdentifier == identifier,
        let opened = try? ring.open(
          record: stored.encryptedPayload, account: owner, identifier: identifier,
          schemaVersion: Self.chunkSchemaVersion), opened == Data(chunk)
      else { throw PrivateInboxError.attachmentMissing }
    }
  }

  // The asset's bytes, only when every chunk opens in place and together they match its size and
  // digest. Anything less is missing: the file stays incomplete on this device.
  func download(id: String, digest: String, size: Int) async throws -> Data {
    guard size <= PrivateInboxStore.draftAssetLimit else { throw PrivateInboxError.tooLarge }
    var bytes = Data()
    for identifier in try identifiers(asset: id, digest: digest, size: size) {
      guard let stored = try await backend.get(try signedIn(), product, identifier),
        let chunk = try? ring.open(
          record: stored.encryptedPayload, account: owner, identifier: identifier,
          schemaVersion: Self.chunkSchemaVersion),
        bytes.count + chunk.count <= size
      else { throw PrivateInboxError.attachmentMissing }
      bytes.append(chunk)
    }
    guard bytes.count == size,
      SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest
    else { throw PrivateInboxError.attachmentMissing }
    return bytes
  }

}

extension RegistrationStore {
  // Only a Trusted Device holding the account's published keys and, unless `signedIn` is false for
  // a device-proven operation, a Product Sign-In session synchronizes Drafts, and only for the account
  // signed in now.
  func draftSync(owner: String, signedIn: Bool = true) throws -> DraftSync {
    guard let backend = productSync, !signedIn || session != nil, let saved = try load(),
      saved.accountRemoval == nil, let product = saved.product, product.pending != true,
      let vault = try loadVault(product.productAccountId), vault.published
    else { throw RegistrationError.unavailable }
    guard product.productAccountId == owner else { throw PrivateInboxError.mailboxInvalidated }
    _ = try deviceKey(owner)
    return DraftSync(backend: backend, session: session, product: product, ring: vault.ring)
  }

  // Credential-only revocation runs before using a cached session or key ring.
  func prepareDraftSync(owner: String, signedIn: Bool = true) async throws -> DraftSync {
    let sync = try draftSync(owner: owner, signedIn: signedIn)
    do {
      try await requireNotRevoked(sync.product)
    } catch {
      try await draftSyncFailure(owner: owner, error: error)
    }
    return sync
  }

  // A rejection from suspended work must never purge a different account opened meanwhile.
  func draftSyncFailure(owner: String, error: any Error) async throws {
    guard (try load())?.product?.productAccountId == owner else {
      throw PrivateInboxError.mailboxInvalidated
    }
    switch error {
    case RegistrationError.revoked: try await purge()
    case RegistrationError.deleted: try await purge(notice: "deleted")
    default: break
    }
    throw error
  }

  // A complete asset's verified bytes, to upload.
  func draftAssetBytes(owner: String, id: String, digest: String) async throws -> Data {
    let (_, bytes) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.readDraftAsset(owner: owner, id: id, digest: digest)
    }
    return bytes
  }

  // Stores downloaded bytes as an import would, for the account that is still signed in.
  func storeDraftAsset(owner: String, id: String, bytes: Data) async throws -> [String: Any] {
    let (_, stored) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.importDraftAsset(owner: owner, id: id, bytes: bytes, pending: false)
    }
    return ["owner": owner, "size": stored.size, "digest": stored.digest]
  }
}
