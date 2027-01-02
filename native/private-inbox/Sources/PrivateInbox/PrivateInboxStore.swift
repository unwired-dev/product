import CryptoKit
import Darwin
import Foundation

#if os(iOS)
  import UIKit
#endif

struct StoredMessage: Codable {
  let id: String
  let sender: String
  let address: String
  let subject: String
  let preview: String
  let body: String
  let receivedAt: String
  var unread: Bool
}

struct InboxSnapshot: Codable {
  let version: Int
  var revision: Int
  var messages: [StoredMessage]
}

// One Mailbox Connection's cache. Its document is TypeScript's; native keeps it encrypted, for one
// mailbox address, and replaces it only from the revision the caller read.
struct MailboxCache: Codable {
  let revision: Int
  let address: String
  // The Google account behind the address, which a recycled address does not share.
  let subject: String?
  let document: String
}

// The Product Account's Drafts, or its Mail Templates. Their document is TypeScript's; native keeps
// it encrypted for the account that wrote it and replaces it only from the revision the caller read.
struct DraftStore: Codable {
  // Local receipts for checkpoint files superseded by this durable revision.
  var consumed: Set<String>?
  let revision: Int
  let owner: String
  let document: String
}

// An open composer's Draft as it last showed it, kept only on this device so the next launch can
// offer what the app ended without storing. Its document is TypeScript's; `assets` names the Draft
// assets whose bytes commits keep while the record exists.
struct ComposerRecovery: Codable {
  let owner: String
  let id: String
  let document: String
  let assets: [String]
}

// Mailbox body work runs off the main actor: state is immutable and every transaction holds the
// store's file lock, which also serializes threads within this process.
public final class PrivateInboxStore: Sendable {
  private let directory: URL
  // Downloaded Attachments, in plaintext so the system can preview or share them: one directory
  // per connection outside backups, cleared with the connection's cache and at launch.
  private let attachments: URL
  var mailExportStaging: URL {
    directory.appending(path: "mail-export-staging", directoryHint: .isDirectory)
  }
  private let keychain: DeviceKeychain
  private let protectedDataAvailable: @Sendable () -> Bool
  private let sync: @Sendable (URL) throws -> Void
  // The Bounded Encrypted Body Cache's device-wide limit, in stored bytes.
  private let bodyLimit: Int
  private let attachmentLimit: Int
  // The Authorized Remote Content Cache's separate device-wide limit, in stored bytes.
  private let remoteLimit: Int
  private let associatedData = Data("dev.unwired.private-inbox.v1".utf8)
  private let mailboxAssociatedData = Data("dev.unwired.private-inbox.mailbox.v1".utf8)
  private let categoriesAssociatedData = Data("dev.unwired.private-inbox.categories.v1".utf8)
  private let invitationEventsAssociatedData = Data(
    "dev.unwired.private-inbox.invitation-events.v1".utf8)
  private let draftsAssociatedData = Data("dev.unwired.private-inbox.drafts.v1".utf8)
  private let mailTemplatesAssociatedData = Data("dev.unwired.private-inbox.mail-templates.v1".utf8)
  private let sendRemindersAssociatedData = Data(
    "dev.unwired.private-inbox.send-reminders.v1".utf8)
  private let blockedSendersAssociatedData = Data(
    "dev.unwired.private-inbox.blocked-senders.v1".utf8)
  private let mailRulesAssociatedData = Data("dev.unwired.private-inbox.mail-rules.v1".utf8)
  private let inboxPreferencesAssociatedData = Data(
    "dev.unwired.private-inbox.inbox-preferences.v1".utf8)
  private let readingPreferencesAssociatedData = Data(
    "dev.unwired.private-inbox.reading-preferences.v1".utf8)
  private let composePreferencesAssociatedData = Data(
    "dev.unwired.private-inbox.compose-preferences.v1".utf8)
  private let pinsAssociatedData = Data("dev.unwired.private-inbox.pins.v1".utf8)
  private let snoozesAssociatedData = Data("dev.unwired.private-inbox.snoozes.v1".utf8)
  private let unsubscribeRequestsAssociatedData = Data(
    "dev.unwired.private-inbox.unsubscribe-requests.v1".utf8)
  private let windowPlacesAssociatedData = Data(
    "dev.unwired.private-inbox.window-places.v1".utf8)
  private let savedSearchesAssociatedData = Data(
    "dev.unwired.private-inbox.saved-searches.v1".utf8)
  private let calendarsAssociatedData = Data("dev.unwired.private-inbox.calendars.v1".utf8)
  private let recentSearchesAssociatedData = Data(
    "dev.unwired.private-inbox.recent-searches.v1".utf8)
  static let outgoingContentLimit = 100 * 1024 * 1024
  static let draftAssetLimit = 25 * 1024 * 1024
  // Draft assets imported by this process that no stored Draft document keeps yet: commits never
  // remove them, so a save racing an import cannot delete its bytes. A relaunch forgets them.
  private static let importedAssets = ImportedAssets()

  enum Runtime { case bridge, swift }

  // All windows and background work share the selected runtime until process exit.
  @MainActor private static var installation:
    (runtime: Runtime, store: PrivateInboxStore, lock: FileHandle?)?
  @MainActor private static var opening: Task<PrivateInboxStore, Error>?

  @MainActor static var unopened: Bool { installation == nil && opening == nil }

  struct Staging: Sendable {
    let temporary: URL
    var other: PrivateInboxStore?
    var recoveryKeyExports: URL {
      temporary.appending(path: "RecoveryKeyExports", directoryHint: .isDirectory)
    }
    var messagePDFExports: URL {
      temporary.appending(path: "MessagePDFExports", directoryHint: .isDirectory)
    }
    var pickedDraftFiles: URL {
      temporary.appending(path: "draft-picks", directoryHint: .isDirectory)
    }
    static let application = Staging(temporary: FileManager.default.temporaryDirectory)
  }

  @MainActor static func acquire(
    _ runtime: Runtime, staging: Staging = .application, owner: PrivateInboxStore? = nil,
    acknowledgedRemoval: @escaping @Sendable () throws -> Bool,
    create: () throws -> PrivateInboxStore
  ) async throws -> PrivateInboxStore {
    if let opening { _ = try await opening.value }
    if let installation {
      guard installation.runtime == runtime else { throw PrivateInboxError.unavailable }
      return installation.store
    }
    let store = try create()
    try store.requireProtectedData()
    let task = Task {
      defer { opening = nil }
      let lock = try await store.perform { cache in
        let lock = try (owner ?? cache).takeOwnership()
        #if os(macOS)
          // Another process can have owned the store since this one last read its key.
          cache.keychain.forget()
        #endif
        try cache.clearStaging(staging)
        // A confirmed purge can remove unreadable ciphertext without the database key.
        // Leave the receipt in place for normal restoration to finish the remaining steps.
        if try acknowledgedRemoval() { try cache.removeMailboxes() }
        try cache.checkCompatibility()
        return lock
      }
      try store.requireProtectedData()
      installation = (runtime, store, lock)
      return store
    }
    opening = task
    return try await task.value
  }

  func takeOwnership() throws -> FileHandle? {
    #if os(iOS)
      // iOS launches one app process for this private container. Scenes and background
      // tasks share the process gate above. No extension or App Group owns this store.
      // Only hold transaction locks during work, never a file lock across suspension.
      return nil
    #else
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let descriptor = Darwin.open(
        directory.appending(path: "writer.lock").path,
        O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
      guard descriptor >= 0 else { throw PrivateInboxError.unavailable }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw PrivateInboxError.unavailable }
      return handle
    #endif
  }

  private func clearStaging(_ staging: Staging) throws {
    var urls = [
      staging.recoveryKeyExports, staging.messagePDFExports, staging.pickedDraftFiles,
      mailExportStaging, attachments,
    ]
    // Either client can leave previews behind when the next launch uses the other directory.
    if let other = staging.other { urls += [other.mailExportStaging, other.attachments] }
    #if os(iOS)
      // expo-print's rendered PDFs are staged here before Export as PDF.
      urls.append(URL.cachesDirectory.appending(path: "Print", directoryHint: .isDirectory))
    #endif
    try startupTransaction { try removeURLs(urls) }
  }

  // On iOS the store queue is the only writer during startup. There is nothing to lock before
  // the first cache exists. Still clear staging and check the keys before admitting a session.
  private func startupTransaction(_ operation: () throws -> Void) throws {
    #if os(iOS)
      do {
        _ = try FileManager.default.attributesOfItem(atPath: directory.path)
      } catch  where Self.missingFile(error) {
        try requireProtectedData()
        return try operation()
      }
    #endif
    try transaction(operation)
  }

  // Inspect the durable heads without invoking legacy adoption, cleanup or key creation.
  // Domain readers still validate their payloads before applying edits.
  private func checkCompatibility() throws {
    struct Header: Decodable { let version: Int }
    func check(_ text: String?) throws {
      guard let text else { return }
      guard try JSONDecoder().decode(Header.self, from: Data(text.utf8)).version == 1
      else { throw PrivateInboxError.invalidStore }
    }
    try startupTransaction {
      if let key = try keychain.read("encryption-key") {
        guard key.count == 32 else { throw PrivateInboxError.unavailable }
      } else {
        try requireEmptyStore()
        return
      }
      try check(readOwned("drafts.enc", authenticating: draftsAssociatedData)?.document)
      try check(readMailbox(file: "mailbox.enc", authenticating: mailboxAssociatedData)?.document)
      for connection in try files(in: "mailboxes") {
        try check(
          readMailbox(
            file: connectionPath(connection.id, "mailbox.enc"),
            authenticating: mailboxAssociatedData)?.document)
      }
    }
  }

  public convenience init(directory: URL, service: String, attachments: URL? = nil) {
    self.init(
      directory: directory, service: service, attachments: attachments,
      protectedDataAvailable: Self.protectedDataAvailability())
  }

  init(
    directory: URL, service: String, attachments: URL? = nil,
    items: DeviceKeychain.Items = .system,
    protectedDataAvailable: @escaping @Sendable () -> Bool,
    bodyLimit: Int = 500 * 1024 * 1024, attachmentLimit: Int = 250 * 1024 * 1024,
    remoteLimit: Int = 250 * 1024 * 1024, sync: @escaping @Sendable (URL) throws -> Void = fullSync
  ) {
    self.directory = directory
    self.attachments = attachments ?? directory.appending(path: "attachments")
    self.bodyLimit = bodyLimit
    self.attachmentLimit = attachmentLimit
    self.remoteLimit = remoteLimit
    keychain = DeviceKeychain(service: service + ".database", items: items)
    self.protectedDataAvailable = protectedDataAvailable
    self.sync = sync
  }

  private static func protectedDataAvailability() -> @Sendable () -> Bool {
    #if os(iOS)
      // UIKit answers only on the main thread. Callers that move store work off it check
      // availability there before and after the work.
      return {
        Thread.isMainThread
          ? MainActor.assumeIsolated { UIApplication.shared.isProtectedDataAvailable } : true
      }
    #else
      return { true }
    #endif
  }

  func isProtectedDataAvailable() -> Bool { protectedDataAvailable() }

  // File-locked work can wait for another process's lock and full sync, so callers run it on one
  // serial queue, off the main actor and the cooperative pool.
  static let queue = DispatchQueue(label: "dev.unwired.private-inbox", qos: .userInitiated)

  func perform<Value: Sendable>(_ work: @escaping @Sendable (PrivateInboxStore) throws -> Value)
    async throws -> Value
  {
    try await withCheckedThrowingContinuation { continuation in
      Self.queue.async { continuation.resume(with: Result { try work(self) }) }
    }
  }

  private func requireProtectedData() throws {
    guard protectedDataAvailable() else { throw PrivateInboxError.locked }
  }

  public func open(seed: String) throws -> String {
    try transaction {
      let availableKey = try keychain.read("encryption-key")
      let file = directory.appending(path: "inbox.enc")
      let encrypted: Data
      do {
        encrypted = try Data(contentsOf: file)
      } catch CocoaError.fileReadNoSuchFile {
        try requireProtectedData()
        let messages = try JSONDecoder().decode([StoredMessage].self, from: Data(seed.utf8))
        let snapshot = InboxSnapshot(version: 1, revision: 0, messages: messages)
        try validate(snapshot)
        let key = try writingKey(replacing: false)
        try save(snapshot, key: key)
        return try encode(snapshot)
      }
      // A missing key never returns on unlock; a locked device fails the transaction's check.
      guard let key = availableKey, key.count == 32 else { throw PrivateInboxError.unavailable }
      return try encode(decrypt(encrypted, key: key))
    }
  }

  public func setUnread(id: String, unread: Bool) throws -> String {
    try transaction {
      let key = try existingKey()
      let data = try Data(contentsOf: directory.appending(path: "inbox.enc"))
      var snapshot = try decrypt(data, key: key)
      guard let index = snapshot.messages.firstIndex(where: { $0.id == id }) else {
        throw PrivateInboxError.invalidStore
      }
      snapshot.messages[index].unread = unread
      snapshot.revision += 1
      try save(snapshot, key: key)
      return try encode(snapshot)
    }
  }

  // Each connection keeps its cache and bodies in its own directory, named by its opaque ID.
  private func connectionPath(_ connection: String, _ name: String) throws -> String {
    guard connection.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
      throw PrivateInboxError.invalidStore
    }
    return "mailboxes/\(connection)/\(name)"
  }

  // The single cache written before Mailbox Connections moves to the connection it belongs to,
  // with its bodies, so its pending changes survive. Another mailbox's legacy cache stays until
  // the account's caches are removed.
  private func adoptLegacyMailbox(connection: String, address: String, subject: String) throws {
    let manager = FileManager.default
    let legacy = directory.appending(path: "mailbox.enc")
    guard manager.fileExists(atPath: legacy.path),
      !manager.fileExists(
        atPath: directory.appending(
          path: try connectionPath(connection, "mailbox.enc")
        ).path),
      // An unreadable legacy cache is left alone rather than blocking this connection.
      let cache = (try? readMailbox(file: "mailbox.enc", authenticating: mailboxAssociatedData))
        ?? nil,
      cache.address == address, cache.subject == subject
    else { return }
    let target = directory.appending(path: try connectionPath(connection, ""))
    try manager.createDirectory(
      at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let bodies = directory.appending(path: "bodies")
    let targetBodies = target.appending(path: "bodies")
    if manager.fileExists(atPath: bodies.path) {
      if manager.fileExists(atPath: targetBodies.path) {
        // A saved body wins across both tiers; adoption must not restore an older opened copy.
        var savedBodies = Set(
          try manager.contentsOfDirectory(
            at: targetBodies, includingPropertiesForKeys: nil
          ).map { $0.deletingPathExtension().lastPathComponent })
        for file in try manager.contentsOfDirectory(at: bodies, includingPropertiesForKeys: nil) {
          let destination = targetBodies.appending(path: file.lastPathComponent)
          let name = file.deletingPathExtension().lastPathComponent
          if savedBodies.contains(name) {
            try manager.removeItem(at: file)
          } else {
            try manager.moveItem(at: file, to: destination)
            savedBodies.insert(name)
          }
        }
        try manager.removeItem(at: bodies)
      } else {
        try manager.moveItem(at: bodies, to: targetBodies)
      }
    }
    try manager.moveItem(at: legacy, to: target.appending(path: "mailbox.enc"))
  }

  // Another mailbox's cache, including another Google account at the same address, reads as
  // empty; its first commit replaces it. Cache replies do not include the subject.
  public func openMailbox(connection: String, address: String, subject: String) throws
    -> [String: Any]
  {
    let value = try readMailboxDocument(
      connection: connection, address: address, subject: subject, requireOwner: false)
    return ["revision": value.revision, "address": address, "document": value.document ?? NSNull()]
  }

  func readMailboxDocument(
    connection: String, address: String, subject: String, requireOwner: Bool
  ) throws -> (revision: Int, document: String?) {
    try transaction {
      try adoptLegacyMailbox(connection: connection, address: address, subject: subject)
      let cache = try readMailbox(
        file: try connectionPath(connection, "mailbox.enc"), authenticating: mailboxAssociatedData)
      let owned = cache.flatMap { $0.address == address && $0.subject == subject ? $0 : nil }
      if requireOwner, cache != nil, owned == nil { throw PrivateInboxError.mailboxInvalidated }
      return (cache?.revision ?? 0, owned?.document)
    }
  }

  // `history`, when given, also writes the named history segments before the document and then
  // removes every stored segment the document no longer keeps. Segment names are never reused, so
  // an interrupted commit leaves only unreferenced files, which the next history commit removes.
  public func commitMailbox(
    connection: String, address: String, subject: String, expectedRevision: Int, document: String,
    history: (segments: [String: String], keep: Set<String>)? = nil, removing: Set<String> = []
  ) throws -> [String: Any] {
    let revision = try writeMailboxDocument(
      connection: connection, address: address, subject: subject,
      expectedRevision: expectedRevision,
      document: document, history: history, removing: removing, requireOwner: false)
    return ["revision": revision, "address": address, "document": document]
  }

  func writeMailboxDocument(
    connection: String, address: String, subject: String, expectedRevision: Int, document: String,
    history: (segments: [String: String], keep: Set<String>)?, removing: Set<String> = [],
    requireOwner: Bool
  ) throws -> Int {
    try transaction {
      try adoptLegacyMailbox(connection: connection, address: address, subject: subject)
      let file = try connectionPath(connection, "mailbox.enc")
      let cache = try readMailbox(file: file, authenticating: mailboxAssociatedData)
      if requireOwner, let cache, cache.address != address || cache.subject != subject {
        throw PrivateInboxError.mailboxInvalidated
      }
      guard (cache?.revision ?? 0) == expectedRevision else { throw PrivateInboxError.conflict }
      let key = try writingKey(replacing: cache != nil)
      let next = MailboxCache(
        revision: expectedRevision + 1, address: address, subject: subject, document: document)
      try FileManager.default.createDirectory(
        at: directory.appending(
          path: try connectionPath(connection, history == nil ? "" : "history")),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      for (name, segment) in history?.segments ?? [:] {
        let stored = MailboxCache(
          revision: 1, address: address, subject: subject, document: segment)
        try write(
          JSONEncoder().encode(stored), file: try segmentPath(connection, name), key: key,
          authenticating: segmentAssociatedData(name))
      }
      // Before the document that forgets these messages, so no interruption leaves an unnamed body.
      // A body saved meanwhile for the earlier revision is here too, and a later one conflicts.
      if !removing.isEmpty {
        let gone = Set(removing.map { Self.bodyName(address: address, subject: subject, id: $0).0 })
        try removeURLs(bodies(connection).filter { gone.contains($0.name) }.map(\.file))
      }
      try write(
        JSONEncoder().encode(next), file: file, key: key, authenticating: mailboxAssociatedData)
      if let keep = history?.keep {
        let folder = directory.appending(path: try connectionPath(connection, "history"))
        // The document is stored, so removal is best effort: a segment that stays is unnamed and
        // removed by a later history commit, rather than turning this stored commit into a refusal.
        try? removeURLs(
          FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { !keep.contains($0.deletingPathExtension().lastPathComponent) })
      }
      return next.revision
    }
  }

  // One history segment the mailbox's document names; another mailbox's or a missing one is nil.
  public func openMailboxSegment(
    connection: String, address: String, subject: String, name: String
  ) throws -> String? {
    try transaction {
      guard
        let segment = try readMailbox(
          file: try segmentPath(connection, name), authenticating: segmentAssociatedData(name))
      else { return nil }
      return segment.address == address && segment.subject == subject ? segment.document : nil
    }
  }

  // The connection's Message Categories, apart from the mailbox so a mail commit never rewrites
  // them. As with the mailbox, another account's file reads as empty and is replaced.
  func readCategories(connection: String, address: String, subject: String) throws
    -> (revision: Int, document: String?)
  {
    try readConnectionDocument(
      "categories.enc", authenticating: categoriesAssociatedData, connection: connection,
      address: address, subject: subject)
  }

  func writeCategories(
    connection: String, address: String, subject: String, expectedRevision: Int, document: String
  ) throws -> Int {
    try writeConnectionDocument(
      "categories.enc", authenticating: categoriesAssociatedData, connection: connection,
      address: address, subject: subject, expectedRevision: expectedRevision, document: document)
  }

  // Which of the connection's invitations the person added to a calendar on this device. Removing
  // the mailbox removes them. They stay when the account's address changes, because nothing else
  // tells what is in the calendar.
  func readInvitationEvents(connection: String, subject: String) throws
    -> (revision: Int, document: String?)
  {
    try readConnectionDocument(
      "invitation-events.enc", authenticating: invitationEventsAssociatedData,
      connection: connection, address: nil, subject: subject)
  }

  func writeInvitationEvents(
    connection: String, address: String, subject: String, expectedRevision: Int, document: String
  ) throws -> Int {
    try writeConnectionDocument(
      "invitation-events.enc", authenticating: invitationEventsAssociatedData,
      connection: connection, address: address, subject: subject,
      expectedRevision: expectedRevision, document: document)
  }

  // Changes with every write of the mailbox or of the Drafts, which has the Outbox. Each write
  // replaces the file.
  func mailWrites(connection: String) throws -> [String] {
    try ["drafts.enc", connectionPath(connection, "mailbox.enc")].map { name in
      do {
        let file = try FileManager.default.attributesOfItem(
          atPath: directory.appending(path: name).path)
        guard let number = file[.systemFileNumber] as? Int,
          let written = file[.modificationDate] as? Date
        else { throw PrivateInboxError.unavailable }
        return "\(number) \(written.timeIntervalSinceReferenceDate)"
      } catch CocoaError.fileReadNoSuchFile { return "" }
    }
  }

  private func readConnectionDocument(
    _ name: String, authenticating: Data, connection: String, address: String?, subject: String
  ) throws -> (revision: Int, document: String?) {
    try transaction {
      let stored = try readMailbox(
        file: try connectionPath(connection, name), authenticating: authenticating)
      let owned = stored.flatMap {
        $0.address == address ?? $0.address && $0.subject == subject ? $0 : nil
      }
      return (stored?.revision ?? 0, owned?.document)
    }
  }

  private func writeConnectionDocument(
    _ name: String, authenticating: Data, connection: String, address: String, subject: String,
    expectedRevision: Int, document: String
  ) throws -> Int {
    try transaction {
      let file = try connectionPath(connection, name)
      let stored = try readMailbox(file: file, authenticating: authenticating)
      guard (stored?.revision ?? 0) == expectedRevision else { throw PrivateInboxError.conflict }
      let key = try writingKey(replacing: stored != nil)
      try FileManager.default.createDirectory(
        at: directory.appending(path: try connectionPath(connection, "")),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let next = MailboxCache(
        revision: expectedRevision + 1, address: address, subject: subject, document: document)
      try write(JSONEncoder().encode(next), file: file, key: key, authenticating: authenticating)
      return next.revision
    }
  }

  private func segmentPath(_ connection: String, _ name: String) throws -> String {
    guard name.range(of: "^[0-9a-z]{1,32}$", options: .regularExpression) != nil else {
      throw PrivateInboxError.invalidStore
    }
    return try connectionPath(connection, "history/\(name).enc")
  }

  // Sealed to its name, so one segment cannot stand in for another.
  private func segmentAssociatedData(_ name: String) -> Data {
    Data("dev.unwired.private-inbox.mailbox-history.v1\n\(name)".utf8)
  }

  // The key for a commit: the existing one when replacing encrypted data, and otherwise a new one
  // only while no other encrypted file depends on a key.
  private func writingKey(replacing: Bool) throws -> Data {
    if replacing { return try existingKey() }
    if let existing = try keychain.read("encryption-key") { return existing }
    try requireEmptyStore()
    let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    try keychain.insert(key, account: "encryption-key")
    return key
  }

  private func requireEmptyStore() throws {
    for name in [
      "inbox.enc", "drafts.enc", "draft-assets", "composer-recovery", "mail-templates.enc",
      "send-reminders.enc", "blocked-senders.enc", "mail-rules.enc", "inbox-preferences.enc",
      "reading-preferences.enc", "compose-preferences.enc", "pins.enc",
      "snoozes.enc", "unsubscribe-requests.enc", "window-places.enc", "saved-searches.enc",
      "recent-searches.enc", "calendars.enc", "mailbox.enc", "mailboxes", "bodies",
    ] {
      guard !FileManager.default.fileExists(atPath: directory.appending(path: name).path)
      else { throw PrivateInboxError.unavailable }
    }
  }

  // The Product Account's Drafts, sealed to the account that wrote them. Another account's
  // Drafts read as empty and its first commit replaces them; replies omit the other account.
  public func openDrafts(owner: String) throws -> [String: Any] {
    let opened = try openDraftDocument(owner: owner)
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func openDraftDocument(owner: String) throws -> (revision: Int, document: String?) {
    try transaction {
      let stored = try readOwned("drafts.enc", authenticating: draftsAssociatedData)
      return (stored?.revision ?? 0, stored.flatMap { $0.owner == owner ? $0.document : nil })
    }
  }

  public func commitDrafts(
    owner: String, expectedRevision: Int, document: String, keep: [String] = []
  ) throws -> [String: Any] {
    let revision = try commitDraftDocument(
      owner: owner, expectedRevision: expectedRevision, document: document, keep: keep)
    return ["owner": owner, "revision": revision]
  }

  // `keep` names the assets the document's Drafts use. Once the document is stored, every other
  // asset's bytes are removed, except imports this process has not seen committed yet.
  func commitDraftDocument(
    owner: String, expectedRevision: Int, document: String, keep: [String] = [],
    consuming: Set<String> = [],
    closingEmpty: (id: String, tokens: Set<String>)? = nil
  ) throws -> Int {
    try transaction {
      // The Outgoing Content Store's device-wide limit never evicts; a larger document is refused.
      guard document.utf8.count <= Self.outgoingContentLimit else {
        throw PrivateInboxError.unavailable
      }
      let stored = try readOwned("drafts.enc", authenticating: draftsAssociatedData)
      guard (stored?.revision ?? 0) == expectedRevision else { throw PrivateInboxError.conflict }
      let records = try composerRecoveries().filter { $0.record?.owner == owner }
      var consumed = stored?.owner == owner ? stored?.consumed ?? [] : []
      // A torn-down editor can leave the only recoverable edit. Check under the same
      // lock as deletion, including checkpoints written after the composer read the Draft.
      if let close = closingEmpty,
        records.contains(where: {
          $0.record?.id == close.id && !consumed.contains($0.token)
            && !close.tokens.contains($0.token)
        })
      {
        return expectedRevision
      }
      consumed.formUnion(consuming)
      consumed.formIntersection(records.map(\.token))
      var next = DraftStore(revision: expectedRevision + 1, owner: owner, document: document)
      if !consumed.isEmpty { next.consumed = consumed }
      let plaintext = try JSONEncoder().encode(next)
      let spent = records.filter { consumed.contains($0.token) }
      let kept = Set(keep).union(
        records.filter { !consumed.contains($0.token) }.flatMap { $0.record?.assets ?? [] })
      let assets = try files(in: "draft-assets")
      let retained = assets.filter {
        kept.contains($0.id) || Self.importedAssets.contains($0.id)
      }
      // The limit holds for the files written: escaping, the envelope and the AES-GCM nonce and
      // tag, with every asset file and recovery record still on disk. Unkept files are removed only
      // after the write, and one whose removal failed earlier still takes space until a later save
      // removes it.
      guard
        plaintext.count + 28 + (try outgoingContentSize(replacing: "drafts.enc"))
          <= Self.outgoingContentLimit
      else {
        throw PrivateInboxError.unavailable
      }
      let key = try writingKey(replacing: stored != nil)
      try write(plaintext, file: "drafts.enc", key: key, authenticating: draftsAssociatedData)
      Self.importedAssets.remove(kept)
      // The document is stored, so removal is best effort: a file that stays is listed again and
      // removed by a later save, rather than turning this stored save into a refusal. A consumed record
      // that stays is never offered.
      for record in spent { try? removeAttachmentItem(record.url) }
      for asset in assets where !retained.contains(where: { $0.id == asset.id }) {
        try? removeAttachmentItem(asset.url)
      }
      return next.revision
    }
  }

  // The Product Account's Mail Templates, kept like its Drafts: another account's read as none and
  // its first commit replaces them.
  func openMailTemplateDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "mail-templates.enc", authenticating: mailTemplatesAssociatedData, owner: owner)
  }

  func commitMailTemplateDocument(owner: String, expectedRevision: Int, document: String) throws
    -> Int
  {
    try commitDocument(
      "mail-templates.enc", authenticating: mailTemplatesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's Send Reminders, kept like its Mail Templates.
  func openSendReminderDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "send-reminders.enc", authenticating: sendRemindersAssociatedData, owner: owner)
  }

  func commitSendReminderDocument(owner: String, expectedRevision: Int, document: String) throws
    -> Int
  {
    try commitDocument(
      "send-reminders.enc", authenticating: sendRemindersAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's Blocked Senders, kept like its Mail Templates.
  func openBlockedSenderDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "blocked-senders.enc", authenticating: blockedSendersAssociatedData, owner: owner)
  }

  func commitBlockedSenderDocument(owner: String, expectedRevision: Int, document: String) throws
    -> Int
  {
    try commitDocument(
      "blocked-senders.enc", authenticating: blockedSendersAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's Mail Rules, kept like its Blocked Senders.
  func openMailRuleDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument("mail-rules.enc", authenticating: mailRulesAssociatedData, owner: owner)
  }

  func commitMailRuleDocument(owner: String, expectedRevision: Int, document: String) throws -> Int
  {
    try commitDocument(
      "mail-rules.enc", authenticating: mailRulesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's Inbox presentation preferences, kept like its Mail Templates.
  func openInboxPreferenceDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "inbox-preferences.enc", authenticating: inboxPreferencesAssociatedData, owner: owner)
  }

  func commitInboxPreferenceDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "inbox-preferences.enc", authenticating: inboxPreferencesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's reading preferences, kept like its Inbox presentation preferences.
  func openReadingPreferenceDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "reading-preferences.enc", authenticating: readingPreferencesAssociatedData, owner: owner)
  }

  func commitReadingPreferenceDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "reading-preferences.enc", authenticating: readingPreferencesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's compose preferences, kept like its reading preferences.
  func openComposePreferenceDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "compose-preferences.enc", authenticating: composePreferencesAssociatedData, owner: owner)
  }

  func commitComposePreferenceDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "compose-preferences.enc", authenticating: composePreferencesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's Pins, kept like its Mail Templates.
  func openPinDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument("pins.enc", authenticating: pinsAssociatedData, owner: owner)
  }

  func commitPinDocument(owner: String, expectedRevision: Int, document: String) throws -> Int {
    try commitDocument(
      "pins.enc", authenticating: pinsAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's Thread Snoozes, kept like its Pins.
  func openSnoozeDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument("snoozes.enc", authenticating: snoozesAssociatedData, owner: owner)
  }

  func commitSnoozeDocument(owner: String, expectedRevision: Int, document: String) throws -> Int {
    try commitDocument(
      "snoozes.enc", authenticating: snoozesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The Product Account's sent unsubscribe requests, kept like its Mail Templates.
  func openUnsubscribeRequestDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "unsubscribe-requests.enc", authenticating: unsubscribeRequestsAssociatedData, owner: owner)
  }

  func commitUnsubscribeRequestDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "unsubscribe-requests.enc", authenticating: unsubscribeRequestsAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // Where each Inbox window was in the account's mail, kept like its sent unsubscribe requests.
  func openWindowPlaceDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument("window-places.enc", authenticating: windowPlacesAssociatedData, owner: owner)
  }

  func commitWindowPlaceDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "window-places.enc", authenticating: windowPlacesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // Reads and replaces the document in one step of the store's queue. `edit` returns nil to keep it.
  func editWindowPlaceDocument(owner: String, _ edit: (String?) throws -> String?) throws {
    let opened = try openWindowPlaceDocument(owner: owner)
    guard let updated = try edit(opened.document) else { return }
    _ = try commitWindowPlaceDocument(
      owner: owner, expectedRevision: opened.revision, document: updated)
  }

  // A window in a removed mailbox keeps its Profile and the view of the Profile's other mailboxes.
  // Losing every place is harmless, so a document that cannot be read, as on a locked device, goes.
  private func forgetPlaces(in connection: String) throws {
    let file = "window-places.enc"
    guard let stored = try? readOwned(file, authenticating: windowPlacesAssociatedData),
      let root = try? JSONSerialization.jsonObject(with: Data(stored.document.utf8))
        as? [String: Any], let places = root["places"] as? [[String: Any]]
    else { return try removeURLs([directory.appending(path: file)]) }
    var changed = false
    let kept = places.map { row in
      guard var place = row["place"] as? [String: Any] else { return row }
      var view = place["view"] as? [String: Any] ?? [:]
      let selected = place["selected"] as? [String: Any]
      let shown = view["mailbox"] as? String == connection
      guard shown || selected?["mailbox"] as? String == connection else { return row }
      changed = true
      if shown { (view["mailbox"], view["folder"]) = (nil, nil) }
      (place["view"], place["selected"]) = (view, nil)
      return row.merging(["place": place]) { $1 }
    }
    guard changed else { return }
    let document = try JSONSerialization.data(withJSONObject: ["places": kept])
    let next = DraftStore(
      revision: stored.revision + 1, owner: stored.owner,
      document: String(decoding: document, as: UTF8.self))
    try write(
      try JSONEncoder().encode(next), file: file, key: try existingKey(),
      authenticating: windowPlacesAssociatedData)
  }

  // The account's Saved Searches, kept like its window places.
  func openSavedSearchDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "saved-searches.enc", authenticating: savedSearchesAssociatedData, owner: owner)
  }

  func commitSavedSearchDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "saved-searches.enc", authenticating: savedSearchesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The account's recent searches, kept like its Saved Searches. They never leave this device.
  func openRecentSearchDocument(owner: String) throws -> (revision: Int, document: String?) {
    try openDocument(
      "recent-searches.enc", authenticating: recentSearchesAssociatedData, owner: owner)
  }

  func commitRecentSearchDocument(owner: String, expectedRevision: Int, document: String)
    throws -> Int
  {
    try commitDocument(
      "recent-searches.enc", authenticating: recentSearchesAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  // The calendars and events read for the account's calendar grants. They never leave this device.
  // They only repeat what Google holds, so a damaged document is removed and read again.
  func openCalendarDocument(owner: String) throws -> (revision: Int, document: String?) {
    let file = "calendars.enc"
    do {
      return try openDocument(file, authenticating: calendarsAssociatedData, owner: owner)
    } catch PrivateInboxError.invalidStore {
      try transaction { try removeURLs([directory.appending(path: file)]) }
      return (0, nil)
    }
  }

  func commitCalendarDocument(owner: String, expectedRevision: Int, document: String) throws -> Int
  {
    try commitDocument(
      "calendars.enc", authenticating: calendarsAssociatedData, owner: owner,
      expectedRevision: expectedRevision, document: document)
  }

  private func openDocument(_ file: String, authenticating: Data, owner: String) throws -> (
    revision: Int, document: String?
  ) {
    try transaction {
      let stored = try readOwned(file, authenticating: authenticating)
      return (stored?.revision ?? 0, stored.flatMap { $0.owner == owner ? $0.document : nil })
    }
  }

  private func commitDocument(
    _ file: String, authenticating: Data, owner: String, expectedRevision: Int, document: String
  ) throws -> Int {
    try transaction {
      let stored = try readOwned(file, authenticating: authenticating)
      guard (stored?.revision ?? 0) == expectedRevision else { throw PrivateInboxError.conflict }
      let next = DraftStore(revision: expectedRevision + 1, owner: owner, document: document)
      let plaintext = try JSONEncoder().encode(next)
      // Escaping counts, with the AES-GCM nonce and tag. Send Reminders share the Outgoing Content
      // Store's limit.
      let shared = file == "send-reminders.enc" ? try outgoingContentSize(replacing: file) : 0
      guard plaintext.count + 28 + shared <= Self.outgoingContentLimit else {
        throw PrivateInboxError.unavailable
      }
      try write(
        plaintext, file: file, key: try writingKey(replacing: stored != nil),
        authenticating: authenticating)
      return next.revision
    }
  }

  // Replaces Draft `id`'s recovery record for `owner`. A record counts toward the Outgoing Content
  // Store's limit; one that does not fit is refused and leaves the record it would replace.
  public func writeComposerRecovery(owner: String, id: String, document: String, assets: [String])
    throws
  {
    _ = try writeCheckpoint(owner: owner, id: id, document: document, assets: assets)
  }

  func writeCheckpoint(owner: String, id: String, document: String, assets: [String]) throws
    -> String
  {
    try transaction {
      guard document.utf8.count <= Self.outgoingContentLimit else {
        throw PrivateInboxError.unavailable
      }
      let name = Self.recoveryName(id)
      let plaintext = try JSONEncoder().encode(
        ComposerRecovery(owner: owner, id: id, document: document, assets: assets))
      // The assets it names are already counted as Draft assets.
      guard
        plaintext.count + 28 + (try outgoingContentSize(replacing: "composer-recovery/\(name)"))
          <= Self.outgoingContentLimit
      else {
        throw PrivateInboxError.unavailable
      }
      // Before the folder exists, so a first record can create the key.
      let key = try writingKey(replacing: false)
      try FileManager.default.createDirectory(
        at: directory.appending(path: "composer-recovery"),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let encrypted = try sealAndWrite(
        plaintext, file: "composer-recovery/\(name)", key: key,
        authenticating: recoveryIdentity(name))
      return Self.hex(SHA256.hash(data: encrypted))
    }
  }

  // The records `owner` wrote. Another account's, and any that does not open, are removed.
  public func openComposerRecovery(owner: String) throws -> [(id: String, document: String)] {
    try openCheckpoints(owner: owner).map { ($0.id, $0.document) }
  }

  func openCheckpoints(owner: String) throws -> [(id: String, document: String, token: String)] {
    try transaction {
      let records = try composerRecoveries()
      guard !records.isEmpty else { return [] }
      let stored = try readOwned("drafts.enc", authenticating: draftsAssociatedData)
      let consumed = stored?.owner == owner ? stored?.consumed ?? [] : []
      return records.compactMap { url, record, token in
        guard let record, record.owner == owner, !consumed.contains(token) else {
          try? removeAttachmentItem(url)
          return nil
        }
        return (record.id, record.document, token)
      }
    }
  }

  // Needs no key, so storing, sending or discarding a message while the device is locked still
  // removes its record.
  public func removeComposerRecovery(id: String, matching token: String? = nil) throws {
    try unlockedTransaction {
      let url = directory.appending(path: "composer-recovery/\(Self.recoveryName(id))")
      // A newer window can replace the record and disappear before this editor closes.
      if let token {
        do {
          guard try Self.hex(SHA256.hash(data: Data(contentsOf: url))) == token else { return }
        } catch CocoaError.fileReadNoSuchFile { return } catch {
          // A locked iPhone does not read the record, so the next one to read the records removes it.
          // A folder has no contents to protect, so a locked device can create it.
          return try FileManager.default.createDirectory(
            at: forgottenRecovery(url, token), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        }
      }
      try removeAttachmentItem(url)
    }
  }

  // An empty folder for each record that an editor forgot while it could not be read.
  private var forgottenRecoveries: URL { directory.appending(path: "composer-forgotten") }
  private func forgottenRecovery(_ record: URL, _ token: String) -> URL {
    forgottenRecoveries.appending(path: "\(record.lastPathComponent)-\(token)")
  }

  // Named by a digest, so any Draft identifier is a safe file name.
  private static func recoveryName(_ id: String) -> String {
    hex(SHA256.hash(data: Data(id.utf8)))
  }

  // Sealed to its file name, so one record cannot stand in for another.
  private func recoveryIdentity(_ name: String) -> Data {
    Data("dev.unwired.private-inbox.composer-recovery.v1\n\(name)".utf8)
  }

  // Every record file, with nil for one that does not open as the record its name promises. A file
  // that cannot be read, as when the device locks meanwhile, fails rather than reading as damaged.
  private func composerRecoveries() throws -> [(url: URL, record: ComposerRecovery?, token: String)]
  {
    let urls: [URL]
    do {
      urls = try FileManager.default.contentsOfDirectory(
        at: directory.appending(path: "composer-recovery"), includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
    guard !urls.isEmpty else { return [] }
    let key = SymmetricKey(data: try existingKey())
    var removedForgotten = true
    let records: [(url: URL, record: ComposerRecovery?, token: String)] = try urls.compactMap {
      url in
      let name = url.lastPathComponent
      let data: Data
      do {
        data = try Data(contentsOf: url)
      } catch CocoaError.fileReadNoSuchFile {
        return nil
      }
      let token = Self.hex(SHA256.hash(data: data))
      if FileManager.default.fileExists(atPath: forgottenRecovery(url, token).path) {
        // One record that cannot be removed must not stop the others from opening.
        do { try removeAttachmentItem(url) } catch { removedForgotten = false }
        return nil
      }
      guard let box = try? AES.GCM.SealedBox(combined: data),
        let plaintext = try? AES.GCM.open(box, using: key, authenticating: recoveryIdentity(name)),
        let record = try? JSONDecoder().decode(ComposerRecovery.self, from: plaintext),
        Self.recoveryName(record.id) == name
      else { return (url, nil, "") }
      return (url, record, token)
    }
    // Every record it named is gone or replaced. Otherwise the next read tries again.
    if removedForgotten { try? removeAttachmentItem(forgottenRecoveries) }
    return records
  }

  private func draftAssetURL(_ id: String) throws -> URL {
    guard id.range(of: "^[0-9a-z]{8,64}$", options: .regularExpression) != nil else {
      throw PrivateInboxError.invalidStore
    }
    return directory.appending(path: "draft-assets/\(id)")
  }

  private func draftAssetIdentity(owner: String, id: String) -> Data {
    Data("dev.unwired.private-inbox.draft-asset.v1\n\(owner)\n\(id)".utf8)
  }

  // The bytes the Outgoing Content Store's files take on disk, except `replacing`, the file a write
  // replaces: the Drafts and Send Reminders documents, Draft assets and composer recovery records.
  private func outgoingContentSize(replacing: String) throws -> Int {
    let documents = ["drafts.enc", "send-reminders.enc"].map { name in
      (
        name,
        (try? FileManager.default.attributesOfItem(
          atPath: directory.appending(path: name).path)[.size] as? Int) ?? 0
      )
    }
    return try
      (documents
      + ["draft-assets", "composer-recovery"].flatMap { folder in
        try files(in: folder).map { ("\(folder)/\($0.id)", $0.size) }
      }).reduce(0) { $1.0 == replacing ? $0 : $0 + $1.1 }
  }

  private func files(in name: String) throws -> [(id: String, url: URL, size: Int)] {
    let folder = directory.appending(path: name)
    let urls: [URL]
    do {
      urls = try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.fileSizeKey])
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
    return try urls.map {
      ($0.lastPathComponent, $0, try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
  }

  // Seals an asset's bytes to its Product Account and identifier, within the per-file limit and the
  // Outgoing Content Store's space, which never evicts. Returns the plaintext size and SHA-256.
  // A `pending` import is kept until a stored document names it; bytes downloaded for a Draft the
  // stored document already names are not, so a later save without them reclaims them.
  public func importDraftAsset(owner: String, id: String, bytes: Data, pending: Bool = true)
    throws -> (size: Int, digest: String)
  {
    try importDraftAsset(owner: owner, id: id, bytes: bytes, pending: pending, immutable: false)
  }

  func importDraftAsset(
    owner: String, id: String, bytes: Data, pending: Bool = true, immutable: Bool
  )
    throws -> (size: Int, digest: String)
  {
    let url = try draftAssetURL(id)
    guard bytes.count <= Self.draftAssetLimit else { throw PrivateInboxError.tooLarge }
    return try transaction {
      // A stale download must never replace bytes retained by another Draft or the Outbox.
      if immutable, FileManager.default.fileExists(atPath: url.path) {
        let digest = Self.hex(SHA256.hash(data: bytes))
        _ = try verifiedDraftAsset(url, owner: owner, id: id, digest: digest)
        return (bytes.count, digest)
      }
      let used = try outgoingContentSize(replacing: "draft-assets/\(id)")
      guard used + bytes.count + 28 <= Self.outgoingContentLimit else {
        throw PrivateInboxError.tooLarge
      }
      let key = try writingKey(replacing: false)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      // Protected before its file exists, so a commit racing this import keeps it.
      if pending { Self.importedAssets.insert(id) }
      try write(
        bytes, file: "draft-assets/\(id)", key: key,
        authenticating: draftAssetIdentity(owner: owner, id: id))
      return (bytes.count, Self.hex(SHA256.hash(data: bytes)))
    }
  }

  // An asset's bytes when they open for `owner` and match `digest`; a missing file is reported as
  // missing, and anything else that does not verify as an invalid store.
  public func readDraftAsset(owner: String, id: String, digest: String) throws -> Data {
    let url = try draftAssetURL(id)
    return try transaction { try verifiedDraftAsset(url, owner: owner, id: id, digest: digest) }
  }

  private func verifiedDraftAsset(_ url: URL, owner: String, id: String, digest: String) throws
    -> Data
  {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      throw PrivateInboxError.attachmentMissing
    }
    let key = try existingKey()
    guard let box = try? AES.GCM.SealedBox(combined: data),
      let bytes = try? AES.GCM.open(
        box, using: SymmetricKey(data: key),
        authenticating: draftAssetIdentity(owner: owner, id: id)),
      Self.hex(SHA256.hash(data: bytes)) == digest
    else { throw PrivateInboxError.invalidStore }
    return bytes
  }

  // Needs no key: a cancelled import's bytes are removed even while the device is locked.
  public func discardDraftAsset(id: String) throws {
    let url = try draftAssetURL(id)
    try unlockedTransaction {
      // Released even when removal fails, so a later save can retry removing an unkept file.
      defer { Self.importedAssets.remove([id]) }
      try removeAttachmentItem(url)
    }
  }

  private static func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  private func readOwned(_ file: String, authenticating: Data) throws -> DraftStore? {
    let data: Data
    do {
      data = try Data(contentsOf: directory.appending(path: file))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    let key = try existingKey()
    do {
      let box = try AES.GCM.SealedBox(combined: data)
      let plaintext = try AES.GCM.open(
        box, using: SymmetricKey(data: key), authenticating: authenticating)
      let stored = try JSONDecoder().decode(DraftStore.self, from: plaintext)
      guard stored.revision > 0 else { throw PrivateInboxError.invalidStore }
      return stored
    } catch {
      throw PrivateInboxError.invalidStore
    }
  }

  // Needs no key, so a locked device can still forget a connection's cache, bodies, Downloaded
  // Attachments and window places.
  public func removeMailbox(connection: String, includingLegacy: Bool = false) throws {
    let path = try connectionPath(connection, "")
    try unlockedTransaction {
      try removeURLs(
        ([path] + (includingLegacy ? ["mailbox.enc", "bodies"] : [])).map {
          directory.appending(path: $0)
        } + [try attachmentURL(connection), mailExportStaging])
      try forgetPlaces(in: connection)
    }
  }

  // Every connection's cache, bodies and Downloaded Attachments, including the cache written
  // before connections, and the account's Drafts, their assets, its composer recovery records, its
  // Mail Templates, Send Reminders, Blocked Senders, Mail Rules, Inbox preferences, Pins, sent
  // unsubscribe requests, window places, Saved Searches, recent searches and calendars: everything an account purge
  // removes from this store.
  public func removeMailboxes() throws {
    try unlockedTransaction {
      try removeURLs(
        [
          "mailboxes", "mailbox.enc", "bodies", "drafts.enc", "draft-assets", "composer-recovery",
          "composer-forgotten", "mail-templates.enc", "send-reminders.enc", "blocked-senders.enc",
          "mail-rules.enc", "inbox-preferences.enc", "reading-preferences.enc",
          "compose-preferences.enc", "pins.enc", "snoozes.enc", "unsubscribe-requests.enc",
          "window-places.enc", "saved-searches.enc", "recent-searches.enc", "calendars.enc",
        ].map { directory.appending(path: $0) } + [attachments, mailExportStaging])
    }
  }

  // Downloaded Attachments left by an earlier process have no owner; launch removes them.
  public func removeAttachments() throws {
    try unlockedTransaction { try removeAttachmentItem(attachments) }
  }

  private func removeAttachmentItem(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
  }

  private func attachmentURL(_ connection: String, _ file: String? = nil) throws -> URL {
    _ = try connectionPath(connection, "")
    let folder = attachments.appending(path: connection)
    guard let file else { return folder }
    guard UUID(uuidString: file)?.uuidString == file else { throw PrivateInboxError.invalidStore }
    return folder.appending(path: file)
  }

  // Writes an attachment whose base64url data decodes to exactly `size` bytes under a name that
  // cannot leave its own directory, and returns the file's opaque name.
  public func saveAttachment(
    connection: String, name: String, data: String, size: Int, protectedFiles: Set<String> = []
  ) throws -> String {
    guard size >= 0, size <= 25 * 1024 * 1024,
      data.utf8.count <= 4 * ((size + 2) / 3)
    else { throw PrivateInboxError.unavailable }
    guard let bytes = Data(base64URLEncoded: data), bytes.count == size else {
      throw PrivateInboxError.unavailable
    }
    return try saveAttachment(
      connection: connection, name: name, bytes: bytes, protectedFiles: protectedFiles)
  }

  func saveAttachment(connection: String, name: String, bytes: Data, protectedFiles: Set<String>)
    throws -> String
  {
    let size = bytes.count
    guard size <= 25 * 1024 * 1024 else { throw PrivateInboxError.unavailable }
    let file = UUID().uuidString
    let folder = try attachmentURL(connection, file)
    let safe = Self.attachmentName(name)
    return try transaction {
      guard size <= attachmentLimit else { throw PrivateInboxError.unavailable }
      let files = try attachmentFiles()
      var stored = files.reduce(0) { $0 + $1.size }
      let evictable = files.filter {
        !protectedFiles.contains($0.url.deletingLastPathComponent().lastPathComponent)
      }
      // Plan before deleting: active system presentations still count toward the hard budget.
      guard stored + size - evictable.reduce(0, { $0 + $1.size }) <= attachmentLimit else {
        throw PrivateInboxError.unavailable
      }
      for entry in evictable.sorted(by: {
        $0.date == $1.date ? $0.url.path < $1.url.path : $0.date < $1.date
      }) where stored + size > attachmentLimit {
        try removeAttachmentItem(entry.url.deletingLastPathComponent())
        stored -= entry.size
      }
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var root = attachments
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try root.setResourceValues(values)
      do {
        #if os(iOS)
          try bytes.write(
            to: folder.appending(path: safe), options: [.atomic, .completeFileProtection])
        #else
          try bytes.write(to: folder.appending(path: safe), options: .atomic)
        #endif
      } catch {
        try? removeAttachmentItem(folder)
        throw error
      }
      return file
    }
  }

  // The saved file, or nil when the system or a removal deleted it.
  public func attachmentFile(connection: String, file: String) throws -> URL? {
    let folder = try attachmentURL(connection, file)
    return try transaction {
      let contents = try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard let contents, contents.count == 1, let url = contents.first,
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
        values.isRegularFile == true, values.isSymbolicLink != true
      else { return nil }
      try FileManager.default.setAttributes(
        [.modificationDate: Date()], ofItemAtPath: url.path)
      return url
    }
  }

  private func attachmentFiles() throws -> [(url: URL, size: Int, date: Date)] {
    guard FileManager.default.fileExists(atPath: attachments.path) else { return [] }
    let keys: [URLResourceKey] = [
      .isRegularFileKey, .isSymbolicLinkKey,
      .fileSizeKey, .contentModificationDateKey,
    ]
    var files: [(url: URL, size: Int, date: Date)] = []
    for connection in try FileManager.default.contentsOfDirectory(
      at: attachments, includingPropertiesForKeys: nil)
    {
      for folder in try FileManager.default.contentsOfDirectory(
        at: connection, includingPropertiesForKeys: nil)
      {
        for url in try FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: keys)
        {
          let values = try url.resourceValues(forKeys: Set(keys))
          guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, let date = values.contentModificationDate
          else { throw PrivateInboxError.invalidStore }
          files.append((url, size, date))
        }
      }
    }
    return files
  }

  public func discardAttachment(connection: String, file: String) throws {
    let folder = try attachmentURL(connection, file)
    try unlockedTransaction { try removeAttachmentItem(folder) }
  }

  // TypeScript sends a cleaned name; this keeps the file inside its directory regardless.
  static func attachmentName(_ name: String) -> String {
    let component = name.components(separatedBy: CharacterSet(charactersIn: "/:"))
      .joined(separator: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    guard !component.isEmpty, !component.hasPrefix("."), component.utf8.count <= 255 else {
      return "attachment"
    }
    return component
  }

  private func removeItems(_ names: [String]) throws {
    try removeURLs(names.map { directory.appending(path: $0) })
  }

  // FileManager can return an NSError that doesn't match a Swift CocoaError pattern.
  private static func missingFile(_ error: any Error) -> Bool {
    let error = error as NSError
    return error.domain == NSCocoaErrorDomain
      && (error.code == CocoaError.fileNoSuchFile.rawValue
        || error.code == CocoaError.fileReadNoSuchFile.rawValue)
  }

  private func removeURLs(_ urls: [URL]) throws {
    var failure: (any Error)?
    for url in urls {
      do {
        try FileManager.default.removeItem(at: url)
      } catch  where Self.missingFile(error) {} catch { failure = failure ?? error }
    }
    if let failure { throw failure }
  }

  // The Bounded Encrypted Body Cache holds TypeScript's body documents, one file per message, each
  // sealed to its mailbox and message ID. The name's suffix records the eviction tier: opened
  // bodies go before prefetched ones, least recently read first, and bodies in the protected
  // working set are never evicted to admit another. A prefetch exclusion marker has its own tier,
  // evicted with prefetched bodies, so listing can tell it from a saved body.
  public enum BodyTier: String, Sendable, CaseIterable {
    case opened = "o"
    case prefetched = "p"
    case excluded = "x"
  }

  private static func bodyName(address: String, subject: String, id: String) -> (String, Data) {
    let identity = Data([subject, address, id].joined(separator: "\n").utf8)
    // Storage sizes name every listed message at once, which is slow with `String(format:)`.
    let digits = Array("0123456789abcdef".utf8)
    var name = [UInt8]()
    name.reserveCapacity(2 * SHA256.byteCount)
    for byte in SHA256.hash(data: identity) {
      name.append(digits[Int(byte >> 4)])
      name.append(digits[Int(byte & 15)])
    }
    return (
      String(decoding: name, as: UTF8.self),
      Data("dev.unwired.private-inbox.body.v1\n".utf8) + identity
    )
  }

  private func bodyURL(_ connection: String, _ name: String, _ tier: BodyTier) throws -> URL {
    directory.appending(
      path: try connectionPath(connection, "bodies/\(name).\(tier.rawValue)"))
  }

  // A missing or unreadable body reads as nil. Verified access discards an unreadable one and
  // updates access time; cache-only access leaves its ciphertext and timestamp untouched.
  public func openMessageBody(
    connection: String, address: String, subject: String, id: String, readOnly: Bool = false
  ) throws -> String? {
    try transaction {
      let (name, identity) = Self.bodyName(address: address, subject: subject, id: id)
      for tier in BodyTier.allCases {
        let file = try bodyURL(connection, name, tier)
        let data: Data
        do {
          data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
          continue
        }
        let key = try existingKey()
        guard let box = try? AES.GCM.SealedBox(combined: data),
          let plaintext = try? AES.GCM.open(
            box, using: SymmetricKey(data: key), authenticating: identity)
        else {
          if !readOnly { try FileManager.default.removeItem(at: file) }
          return nil
        }
        if !readOnly {
          try FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: file.path)
        }
        return String(decoding: plaintext, as: UTF8.self)
      }
      return nil
    }
  }

  // Stores a body when it fits after evicting eligible bodies outside the protected set; returns
  // false, storing nothing, when it cannot fit.
  public func commitMessageBody(
    connection: String, address: String, subject: String, id: String, document: String,
    tier: BodyTier, protectedIds: [String], expectedRevision: Int? = nil
  ) throws -> Bool {
    try transaction {
      if let expectedRevision {
        let cache = try readMailbox(
          file: try connectionPath(connection, "mailbox.enc"), authenticating: mailboxAssociatedData
        )
        guard (cache?.revision ?? 0) == expectedRevision else { throw PrivateInboxError.conflict }
      }
      let (name, identity) = Self.bodyName(address: address, subject: subject, id: id)
      let protected = Set(
        protectedIds.map { Self.bodyName(address: address, subject: subject, id: $0).0 })
      let plaintext = Data(document.utf8)
      // AES-GCM combined representation adds a 12-byte nonce and 16-byte tag.
      let storedSize = plaintext.count + 28
      let key = try existingKey()
      try FileManager.default.createDirectory(
        at: directory.appending(path: try connectionPath(connection, "bodies")),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      // Reserve capacity before publication, so interruption cannot leave an over-budget cache.
      guard
        try evictBodies(
          reserving: storedSize, replacing: bodyURL(connection, name, tier), protected: protected,
          within: tier == .prefetched ? connection : nil)
      else {
        return false
      }
      // Other tiers' files go before the new one is published, so one body never has two valid
      // files; an interruption between them is a cache miss, fetched again.
      for other in BodyTier.allCases where other != tier {
        do {
          try FileManager.default.removeItem(at: try bodyURL(connection, name, other))
        } catch CocoaError.fileNoSuchFile {}
      }
      try write(
        plaintext, file: try connectionPath(connection, "bodies/\(name).\(tier.rawValue)"),
        key: key, authenticating: identity)
      return true
    }
  }

  // The named messages that have a stored body or exclusion marker, and those that have only an
  // exclusion marker.
  public func listMessageBodies(
    connection: String, address: String, subject: String, ids: [String]
  ) throws -> (stored: [String], excluded: [String]) {
    try transaction {
      let entries = try bodies(connection)
      let stored = Set(entries.map(\.name))
      let excluded = Set(entries.filter { $0.tier == .excluded }.map(\.name))
      func name(_ id: String) -> String {
        Self.bodyName(address: address, subject: subject, id: id).0
      }
      return (
        ids.filter { stored.contains(name($0)) }, ids.filter { excluded.contains(name($0)) }
      )
    }
  }

  // Removes the bodies of every message not named, such as those that left the cached Inbox,
  // and reconciles a cache an interrupted writer left over the limit. As in admission, only the
  // protected bodies that fit, in working-set order, keep their protection, so the limit holds.
  public func retainMessageBodies(
    connection: String, address: String, subject: String, expectedRevision: Int, ids: [String],
    protectedIds: [String]
  ) throws {
    try transaction {
      let cache = try readMailbox(
        file: try connectionPath(connection, "mailbox.enc"), authenticating: mailboxAssociatedData)
      guard (cache?.revision ?? 0) == expectedRevision else { throw PrivateInboxError.conflict }
      let kept = Set(ids.map { Self.bodyName(address: address, subject: subject, id: $0).0 })
      for entry in try bodies(connection) where !kept.contains(entry.name) {
        try FileManager.default.removeItem(at: entry.file)
      }
      let sizes = Dictionary(grouping: try bodies(connection), by: \.name).mapValues {
        $0.reduce(0) { $0 + $1.size }
      }
      var protected = Set<String>()
      var protectedSize = 0
      for id in protectedIds {
        let name = Self.bodyName(address: address, subject: subject, id: id).0
        let size = sizes[name] ?? 0
        guard !protected.contains(name), protectedSize + size <= bodyLimit else { continue }
        protected.insert(name)
        protectedSize += size
      }
      _ = try evictBodies(reserving: 0, replacing: nil, protected: protected)
    }
  }

  private struct BodyEntry {
    let file: URL
    let name: String
    let tier: BodyTier
    let read: Date
    let size: Int
  }

  // The store has no separate search index. Search reads the message lists
  // and history (`lists`) and these encrypted body files.
  public struct Downloads: Sendable {
    public struct Mailbox: Sendable {
      /// What clearing removes.
      public let messages, attachments, bytes: Int
      /// Adds the attachments a presentation still uses, which clearing leaves.
      public let stored: Int
      public let lists: Int
      fileprivate let address, subject: String
      fileprivate let bodies: [String: Int]
      fileprivate let presented: [String: [Int]]
    }

    public let mailboxes: [String: Mailbox]

    /// The bodies and attachments stored for some of a mailbox's messages.
    public func usage(of messages: some Sequence<String>, in connection: String) -> (
      attachments: Int, bodies: Int, bytes: Int
    ) {
      guard let mailbox = mailboxes[connection] else { return (0, 0, 0) }
      return messages.reduce(into: (0, 0, 0)) { total, id in
        let name = PrivateInboxStore.bodyName(
          address: mailbox.address, subject: mailbox.subject, id: id
        ).0
        let files = mailbox.presented[id] ?? []
        total.0 += files.count
        let body = mailbox.bodies[name] ?? 0
        total.1 += body
        total.2 += files.reduce(body, +)
      }
    }

    fileprivate let owner: String
    fileprivate let generations: [String: UUID]
    fileprivate let files: [URL: Date]
  }

  func downloads(
    owner: String, connections: [String: (address: String, subject: String)],
    generations: [String: UUID], presented: [String: String], clearing confirmed: Downloads?
  ) throws -> Downloads {
    try transaction {
      var totals = [String: Downloads.Mailbox]()
      var files = [URL: Date]()
      let downloaded = try attachmentFiles()
      for (id, identity) in connections {
        let mailbox = try readMailbox(
          file: try connectionPath(id, "mailbox.enc"), authenticating: mailboxAssociatedData)
        if let mailbox, mailbox.address != identity.address || mailbox.subject != identity.subject {
          throw PrivateInboxError.mailboxInvalidated
        }
        let messages = try bodies(id).filter {
          $0.tier != .excluded && $0.file.pathExtension == $0.tier.rawValue
        }
        let items = downloaded.filter {
          $0.url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == id
        }
        var bytes = 0
        for body in messages {
          files[body.file] = body.read
          bytes += body.size
        }
        var inUse = [String: [Int]]()
        for item in items {
          let folder = item.url.deletingLastPathComponent()
          if let message = presented[folder.lastPathComponent] {
            inUse[message, default: []].append(item.size)
          } else {
            files[folder] = item.date
            bytes += item.size
          }
        }
        let kept = inUse.values.reduce(0) { $0 + $1.count }
        guard mailbox != nil || (messages.isEmpty && items.count == kept) else {
          throw PrivateInboxError.mailboxInvalidated
        }
        totals[id] = .init(
          messages: messages.count, attachments: items.count - kept, bytes: bytes,
          stored: bytes + inUse.values.joined().reduce(0, +), lists: try listSize(id),
          address: identity.address, subject: identity.subject,
          bodies: Dictionary(messages.map { ($0.name, $0.size) }, uniquingKeysWith: +),
          presented: inUse)
      }
      try Task.checkCancellation()
      let inventory = Downloads(
        mailboxes: totals, owner: owner, generations: generations, files: files)
      if let confirmed {
        guard confirmed.owner == owner, confirmed.generations == generations,
          confirmed.files == files
        else { throw PrivateInboxError.conflict }
        try requireProtectedData()
        try removeURLs(Array(files.keys))
      }
      return inventory
    }
  }

  private func listSize(_ connection: String) throws -> Int {
    let history = directory.appending(path: try connectionPath(connection, "history"))
    let segments =
      (try? FileManager.default.contentsOfDirectory(
        at: history, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let list = directory.appending(path: try connectionPath(connection, "mailbox.enc"))
    return (segments + [list]).reduce(0) {
      $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
  }

  // One connection's bodies, or with none named, every connection's: the limit is device-wide.
  private func bodies(_ connection: String? = nil) throws -> [BodyEntry] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    func contents(_ path: String) throws -> [URL] {
      do {
        return try FileManager.default.contentsOfDirectory(
          at: directory.appending(path: path), includingPropertiesForKeys: keys)
      } catch CocoaError.fileReadNoSuchFile {
        return []
      }
    }
    let folders =
      try connection.map { [try connectionPath($0, "bodies")] }
      // The bodies written before Mailbox Connections count until adopted or removed.
      ?? ["bodies"] + contents("mailboxes").map { "mailboxes/\($0.lastPathComponent)/bodies" }
    let files = try folders.flatMap(contents)
    return try files.map { file in
      let values = try file.resourceValues(forKeys: Set(keys))
      return BodyEntry(
        file: file, name: file.deletingPathExtension().lastPathComponent,
        tier: BodyTier(rawValue: file.pathExtension) ?? .opened,
        read: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0)
    }
  }

  // Deterministic: opened bodies before prefetched ones, each least recently read first, then
  // by name. Nothing is removed unless the reservation then fits. The protected set names only one
  // connection's mail. Every body of the last 30 days' mail was also saved in those days, so a
  // prefetched body spares what other connections saved or read since. The extra day covers a
  // connection that chose its recent mail at its last synchronization.
  private func evictBodies(
    reserving bytes: Int, replacing file: URL?, protected: Set<String>,
    within connection: String? = nil
  ) throws -> Bool {
    let entries = try bodies()
    let own = try connection.map { Set(try bodies($0).map(\.file)) }
    let recent = Date.now.addingTimeInterval(-31 * 86400)
    let name = file?.deletingPathExtension().lastPathComponent
    // Conservatively reserve the old tier and its replacement before deleting anything.
    // A refused tier change must preserve the old ciphertext and every protected body.
    var total = entries.reduce(bytes) { $0 + ($1.file == file ? 0 : $1.size) }
    let eligible = entries.filter {
      $0.name != name && !protected.contains($0.name)
        && (own?.contains($0.file) != false || $0.read < recent)
    }.sorted {
      ($0.tier == .opened ? 0 : 1, $0.read, $0.name) < (
        $1.tier == .opened ? 0 : 1, $1.read, $1.name
      )
    }
    var evicted: [BodyEntry] = []
    for entry in eligible where total > bodyLimit {
      evicted.append(entry)
      total -= entry.size
    }
    guard total <= bodyLimit else { return false }
    for entry in evicted { try FileManager.default.removeItem(at: entry.file) }
    return true
  }

  // The Authorized Remote Content Cache holds validated remote image bytes, one file per resource,
  // sealed to its Product Account, mailbox, message and exact destination, so nothing is shared
  // across them. Its device-wide limit is separate from the body cache's; least recently shown
  // entries go first, and the resources currently displayed are never evicted to admit another.
  private func remoteName(
    account: String, connection: String, address: String, subject: String, id: String, url: String
  ) throws -> (String, Data) {
    let identity = try JSONEncoder().encode([account, connection, subject, address, id, url])
    let name = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    return (name, Data("dev.unwired.private-inbox.remote.v1\n".utf8) + identity)
  }

  // A missing or unreadable entry reads as nil; an unreadable one is discarded.
  public func openRemoteContent(
    account: String, connection: String, address: String, subject: String, id: String, url: String
  ) throws -> Data? {
    try transaction {
      let (name, identity) = try remoteName(
        account: account, connection: connection, address: address, subject: subject, id: id,
        url: url)
      let file = directory.appending(path: try connectionPath(connection, "remote/\(name)"))
      let data: Data
      do {
        data = try Data(contentsOf: file)
      } catch CocoaError.fileReadNoSuchFile {
        return nil
      }
      let key = try existingKey()
      guard let box = try? AES.GCM.SealedBox(combined: data),
        let plaintext = try? AES.GCM.open(
          box, using: SymmetricKey(data: key), authenticating: identity)
      else {
        try FileManager.default.removeItem(at: file)
        return nil
      }
      // Recency follows display, which only TypeScript's presentation budget decides.
      return plaintext
    }
  }

  // Marks a resource as shown, so least-recently-used eviction keeps it longer; an absent entry
  // is left absent.
  public func touchRemoteContent(
    account: String, connection: String, address: String, subject: String, id: String, url: String
  ) throws {
    try transaction {
      let (name, _) = try remoteName(
        account: account, connection: connection, address: address, subject: subject, id: id,
        url: url)
      let file = directory.appending(path: try connectionPath(connection, "remote/\(name)"))
      do {
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
      } catch CocoaError.fileNoSuchFile {}
    }
  }

  // Stores a resource when it fits after evicting entries outside the protected set, which names
  // displayed resources across every connection; returns false when it cannot fit.
  public func commitRemoteContent(
    account: String, connection: String, address: String, subject: String, id: String, url: String,
    data: Data,
    protected: [(connection: String, address: String, subject: String, id: String, url: String)]
  ) throws -> Bool {
    try transaction {
      let (name, identity) = try remoteName(
        account: account, connection: connection, address: address, subject: subject, id: id,
        url: url)
      let target = directory.appending(
        path: try connectionPath(connection, "remote/\(name)"))
      let kept = Set(
        try protected.map { resource in
          let name = try remoteName(
            account: account, connection: resource.connection, address: resource.address,
            subject: resource.subject, id: resource.id, url: resource.url
          ).0
          return directory.appending(
            path: try connectionPath(resource.connection, "remote/\(name)"))
        }
      ).union([target])
      let key = try existingKey()
      try FileManager.default.createDirectory(
        at: directory.appending(path: try connectionPath(connection, "remote")),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let entries = try remoteEntries()
      // AES-GCM combined representation adds a 12-byte nonce and 16-byte tag.
      var total = entries.reduce(data.count + 28) { $0 + ($1.file == target ? 0 : $1.size) }
      var evicted: [BodyEntry] = []
      for entry in entries.filter({ !kept.contains($0.file) }).sorted(by: {
        ($0.read, $0.name) < ($1.read, $1.name)
      }) where total > remoteLimit {
        evicted.append(entry)
        total -= entry.size
      }
      guard total <= remoteLimit else { return false }
      for entry in evicted { try FileManager.default.removeItem(at: entry.file) }
      try write(
        data, file: try connectionPath(connection, "remote/\(name)"), key: key,
        authenticating: identity)
      return true
    }
  }

  // Clear Remote Content: every connection's entries, without touching bodies or mail.
  public func clearRemoteContent() throws {
    try unlockedTransaction { try removeURLs(try remoteEntries().map(\.file)) }
  }

  private func remoteEntries() throws -> [BodyEntry] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    let manager = FileManager.default
    let connections: [URL]
    do {
      connections = try manager.contentsOfDirectory(
        at: directory.appending(path: "mailboxes"), includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
    return try connections.flatMap { folder -> [BodyEntry] in
      let files: [URL]
      do {
        files = try manager.contentsOfDirectory(
          at: folder.appending(path: "remote"), includingPropertiesForKeys: keys)
      } catch CocoaError.fileReadNoSuchFile {
        return []
      }
      return try files.map { file in
        let values = try file.resourceValues(forKeys: Set(keys))
        return BodyEntry(
          file: file, name: file.lastPathComponent, tier: .opened,
          read: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0)
      }
    }
  }

  private func readMailbox(file: String, authenticating: Data) throws -> MailboxCache? {
    let data: Data
    do {
      data = try Data(contentsOf: directory.appending(path: file))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    let key = try existingKey()
    do {
      let box = try AES.GCM.SealedBox(combined: data)
      let plaintext = try AES.GCM.open(
        box, using: SymmetricKey(data: key), authenticating: authenticating)
      let cache = try JSONDecoder().decode(MailboxCache.self, from: plaintext)
      guard cache.revision > 0 else { throw PrivateInboxError.invalidStore }
      return cache
    } catch {
      throw PrivateInboxError.invalidStore
    }
  }

  private func existingKey() throws -> Data {
    guard let key = try keychain.read("encryption-key"), key.count == 32 else {
      throw PrivateInboxError.unavailable
    }
    return key
  }

  private func decrypt(_ data: Data, key: Data) throws -> InboxSnapshot {
    do {
      let box = try AES.GCM.SealedBox(combined: data)
      let plaintext = try AES.GCM.open(
        box, using: SymmetricKey(data: key), authenticating: associatedData)
      let snapshot = try JSONDecoder().decode(InboxSnapshot.self, from: plaintext)
      try validate(snapshot)
      return snapshot
    } catch {
      throw PrivateInboxError.invalidStore
    }
  }

  private func validate(_ snapshot: InboxSnapshot) throws {
    guard snapshot.version == 1, snapshot.revision >= 0,
      Set(snapshot.messages.map(\.id)).count == snapshot.messages.count
    else { throw PrivateInboxError.invalidStore }
  }

  private func encode(_ snapshot: InboxSnapshot) throws -> String {
    // JSONEncoder always produces UTF-8.
    String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
  }

  private func save(_ snapshot: InboxSnapshot, key: Data) throws {
    try write(
      JSONEncoder().encode(snapshot), file: "inbox.enc", key: key, authenticating: associatedData)
  }

  private func write(_ plaintext: Data, file name: String, key: Data, authenticating: Data) throws {
    _ = try sealAndWrite(plaintext, file: name, key: key, authenticating: authenticating)
  }

  private func sealAndWrite(_ plaintext: Data, file name: String, key: Data, authenticating: Data)
    throws -> Data
  {
    guard key.count == 32 else { throw PrivateInboxError.unavailable }
    let box = try AES.GCM.seal(
      plaintext, using: SymmetricKey(data: key), authenticating: authenticating)
    guard let encrypted = box.combined else { throw PrivateInboxError.unavailable }
    let file = directory.appending(path: name)
    let folder = file.deletingLastPathComponent()
    let previous: Data?
    do {
      previous = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      previous = nil
    }
    try replace(file, with: encrypted)
    // A fulfilled mutation means ciphertext and the rename that replaced the file have reached
    // the drive, before publishing it to windows. A failed one tries to put the previous file
    // back, so a reread shows the unchanged file the failure reports.
    do {
      try sync(file)
      try sync(folder)
    } catch {
      if let previous {
        try? replace(file, with: previous)
        try? sync(file)
      } else {
        try? FileManager.default.removeItem(at: file)
      }
      try? sync(folder)
      throw error
    }
    return encrypted
  }

  private func replace(_ file: URL, with data: Data) throws {
    #if os(iOS)
      try data.write(to: file, options: [.atomic, .completeFileProtection])
    #else
      try data.write(to: file, options: .atomic)
    #endif
  }

  // Darwin's fsync leaves data in the drive cache; F_FULLFSYNC flushes it, falling back to fsync
  // only where the file system does not support it. An I/O error is a failed write.
  private static func fullSync(_ url: URL) throws {
    let descriptor = Darwin.open(url.path, O_RDONLY)
    guard descriptor >= 0 else { throw PrivateInboxError.unavailable }
    defer { close(descriptor) }
    var result: Int32
    repeat { result = fcntl(descriptor, F_FULLFSYNC) } while result != 0 && errno == EINTR
    if result == 0 { return }
    guard [ENOTSUP, EOPNOTSUPP, ENOTTY, EINVAL].contains(errno) else {
      throw PrivateInboxError.unavailable
    }
    repeat { result = fsync(descriptor) } while result != 0 && errno == EINTR
    guard result == 0 else { throw PrivateInboxError.unavailable }
  }

  private func transaction<T>(_ operation: () throws -> T) throws -> T {
    try requireProtectedData()
    do {
      return try unlockedTransaction(operation)
    } catch {
      try requireProtectedData()
      throw error
    }
  }

  // A signal can interrupt the wait for another holder's lock; that wait is not a failure.
  static func lockExclusively(
    _ descriptor: Int32, _ lock: (Int32, Int32) -> Int32 = { flock($0, $1) }
  ) -> Bool {
    var result: Int32
    repeat { result = lock(descriptor, LOCK_EX) } while result != 0 && errno == EINTR
    return result == 0
  }

  private func unlockedTransaction<T>(_ operation: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var location = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try location.setResourceValues(values)
    let descriptor = Darwin.open(
      directory.appending(path: "store.lock").path, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { throw PrivateInboxError.unavailable }
    defer { close(descriptor) }
    guard Self.lockExclusively(descriptor) else { throw PrivateInboxError.unavailable }
    defer { flock(descriptor, LOCK_UN) }
    return try operation()
  }
}

// Draft asset identifiers imported in this process and not yet committed, shared by every store.
// `lock` guards `ids`.
final class ImportedAssets: @unchecked Sendable {
  private let lock = NSLock()
  private var ids: Set<String> = []
  func insert(_ id: String) { lock.withLock { _ = ids.insert(id) } }
  func remove(_ removed: Set<String>) { lock.withLock { ids.subtract(removed) } }
  func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
}

#if DEBUG
  // The signed pilot has no registration. Keep its local transactions and checkpoint
  // tokens identical to DraftAccess, with a separate directory and Keychain service.
  public struct PilotDraftStore: Sendable {
    private let store: PrivateInboxStore
    private let owner: String

    public init(owner: String) throws {
      guard let identifier = Bundle.main.bundleIdentifier,
        identifier.hasPrefix("dev.unwired.mock."),
        !owner.isEmpty, owner.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
      else { throw PrivateInboxError.unavailable }
      self.owner = owner
      let name = identifier + ".drafts." + owner
      store = PrivateInboxStore(
        directory: URL.applicationSupportDirectory.appending(path: name), service: name)
    }

    public func pins() async throws -> (revision: Int, document: String?) {
      try await store.perform { try $0.openPinDocument(owner: owner) }
    }

    public func savePins(_ document: String, expected: Int) async throws -> Int {
      try await store.perform {
        try $0.commitPinDocument(owner: owner, expectedRevision: expected, document: document)
      }
    }

    public func snoozes() async throws -> (revision: Int, document: String?) {
      try await store.perform { try $0.openSnoozeDocument(owner: owner) }
    }

    public func saveSnoozes(_ document: String, expected: Int) async throws -> Int {
      try await store.perform {
        try $0.commitSnoozeDocument(owner: owner, expectedRevision: expected, document: document)
      }
    }

    public func searches() async throws -> (revision: Int, document: String?) {
      try await store.perform { try $0.openSavedSearchDocument(owner: owner) }
    }

    public func saveSearches(_ document: String, expected: Int) async throws -> Int {
      try await store.perform {
        try $0.commitSavedSearchDocument(
          owner: owner, expectedRevision: expected, document: document)
      }
    }

    public func windowPlaces() throws -> (revision: Int, document: String?) {
      try store.openWindowPlaceDocument(owner: owner)
    }

    public func saveWindowPlaces(_ document: String, expected: Int) throws {
      _ = try store.commitWindowPlaceDocument(
        owner: owner, expectedRevision: expected, document: document)
    }

    public func readWindowPlaces() async throws -> String? {
      try await store.perform { try $0.openWindowPlaceDocument(owner: owner).document }
    }

    public func editWindowPlaces(_ edit: @escaping @Sendable (String?) throws -> String?)
      async throws
    {
      try await store.perform { try $0.editWindowPlaceDocument(owner: owner, edit) }
    }

    public func read() async throws -> (revision: Int, document: String?) {
      try await store.perform { try $0.openDraftDocument(owner: owner) }
    }

    public func commit(
      _ document: String, expected: Int, keep: [String], consuming: Set<String>,
      closingEmpty: (id: String, tokens: Set<String>)?
    ) async throws -> Int {
      try await store.perform {
        try $0.commitDraftDocument(
          owner: owner, expectedRevision: expected, document: document,
          keep: keep, consuming: consuming, closingEmpty: closingEmpty)
      }
    }

    public func recoveries() async throws -> [(id: String, document: String, token: String)] {
      try await store.perform { try $0.openCheckpoints(owner: owner) }
    }

    public func journal(id: String, document: String, assets: [String]) async throws -> String {
      try await store.perform {
        try $0.writeCheckpoint(owner: owner, id: id, document: document, assets: assets)
      }
    }

    public func forget(id: String, token: String) async throws {
      try await store.perform { try $0.removeComposerRecovery(id: id, matching: token) }
    }

    public func pickedBytes(_ url: URL) async throws -> Data {
      try await store.perform { _ in try RegistrationStore.pickedBytes(url) }
    }

    public func store(id: String, bytes: Data) async throws -> String {
      try await store.perform {
        try $0.importDraftAsset(owner: owner, id: id, bytes: bytes, pending: false, immutable: true)
          .digest
      }
    }

    public func bytes(id: String, digest: String) async throws -> Data {
      try await store.perform { try $0.readDraftAsset(owner: owner, id: id, digest: digest) }
    }
  }
#endif
