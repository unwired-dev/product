import Foundation
import MailDomain
@testable import MailEngine
import Testing

// Exercise the maintained v1 document through the editor and a shared revision.
// The hosted suite covers the real registration, Keychain and encrypted storage.
@MainActor class DraftFixture: DraftOperations {
  var accountID = "account"
  var revision = 4
  var document: String?
  var recovery = [Draft.ID: DraftJournal]()
  var cloud = [Draft.ID: DraftRecordValue]()
  var refuseWrite = false
  var refuseForget = false
  var refuseJournal = false
  var journalFailures = [(any Error)?]()
  /// Text whose recovery records are refused.
  var refusedTexts = Set<String>()
  var loseReply = false
  var stale = false
  var retained: [String] = []
  var beforeRead: (() async throws -> Void)?
  var picked: Data?
  var beforePull: (() async throws -> Void)?
  var beforeCommit: (() async throws -> Void)?
  var beforeForget: (() async throws -> Void)?
  /// Runs after the records are read and before they are returned.
  var afterRecoveries: (() async throws -> Void)?
  var beforeJournal: (() async throws -> Void)?
  /// The next recovery record is stored, but its reply is lost.
  var loseJournalReply = false
  /// The device locks right after the next recovery record is stored.
  var locksAfterJournal = false
  private(set) var journalRefusals = 0
  var unreadable: [Draft.ID] = []
  var stored = [String: Data]()
  var beforeStore: (() async throws -> Void)?
  var failAfterImport = false

  var invalidated = false
  var profileFailure: SessionFailure?
  var quarantined = Set<MailboxScope.Connection.ID>()
  var profiles = [MailboxScope.Connection.ID: String]()

  /// Mailboxes that were removed.
  var removedMailboxes = Set<MailboxScope.Connection.ID>()

  func isConnected(_ connection: MailboxScope.Connection.ID) throws -> Bool {
    !removedMailboxes.contains(connection)
  }
  func profile(_ connection: MailboxScope.Connection.ID) throws -> String {
    if let profileFailure { throw profileFailure }
    if invalidated || quarantined.contains(connection) { throw DraftFailure.stale }
    return removedMailboxes.contains(connection) ? "personal" : profiles[connection] ?? "personal"
  }
  func read() async throws -> (revision: Int, document: String?) {
    let snapshot = (revision, document)
    let hook = beforeRead
    beforeRead = nil
    try await hook?()
    return snapshot
  }
  func commit(
    _ document: String, expected: Int, keep: [String], consuming: Set<String>,
    closingEmpty: EmptyDraftClose?
  ) async throws -> Int {
    let hook = beforeCommit
    beforeCommit = nil
    try await hook?()
    guard revision == expected else { throw DraftFailure.stale }
    if stale {
      stale = false
      revision += 1
      self.document = self.document?.replacing("waiting", with: "queued")
      throw DraftFailure.stale
    }
    if let close = closingEmpty, let record = recovery[close.id],
      !close.tokens.contains(record.token)
    {
      return expected
    }
    recovery = recovery.filter { !consuming.contains($0.value.token) }
    self.document = document
    retained = keep
    revision += 1
    return revision
  }

  func recoveries() async throws -> [DraftJournal] {
    let records = Array(recovery.values)
    let hook = afterRecoveries
    afterRecoveries = nil
    try await hook?()
    return records
  }
  func journal(id: Draft.ID, document: String, assets: [String]) async throws -> String {
    let hook = beforeJournal
    beforeJournal = nil
    try await hook?()
    if invalidated || refuseJournal {
      journalRefusals += 1
      throw DraftFailure.stale
    }
    if refusedTexts.contains(where: document.contains) { throw SessionFailure.locked }
    if !journalFailures.isEmpty, let failure = journalFailures.removeFirst() { throw failure }
    if failAfterImport && !stored.isEmpty {
      failAfterImport = false
      throw DraftFailure.unavailable
    }
    let token = UUID().uuidString
    recovery[id] = (id, document, token)
    if loseJournalReply {
      loseJournalReply = false
      throw SessionFailure.locked
    }
    if locksAfterJournal {
      locksAfterJournal = false
      throw LockedRecord(token: token)
    }
    return token
  }
  func forget(id: Draft.ID, token: String) async throws {
    let hook = beforeForget
    beforeForget = nil
    try await hook?()
    if refuseForget { throw DraftFailure.unavailable }
    if recovery[id]?.token == token { recovery[id] = nil }
  }
  func pull(known: [Draft.ID]) async throws -> (
    records: [DraftRecordValue], unreadable: [Draft.ID]
  ) {
    let hook = beforePull
    beforePull = nil
    try await hook?()
    return (cloud.values.filter { !unreadable.contains($0.id) }, unreadable)
  }
  func push(id: Draft.ID, version: Int, draft: String?, expected: Double?) async throws -> Double? {
    if refuseWrite { throw DraftFailure.unavailable }
    guard cloud[id]?.updatedAt == expected else { return nil }
    cloud[id] = (id, version, Double(version), draft)
    if loseReply {
      loseReply = false
      throw DraftFailure.unavailable
    }
    return Double(version)
  }
  func upload(id: String, digest: String, size: Int) async throws {
    throw DraftFailure.missingAsset
  }
  func download(id: String, digest: String, size: Int) async throws -> Data {
    throw DraftFailure.missingAsset
  }
  func bytes(id: String, digest: String) async throws -> Data {
    guard let bytes = stored[id], retained.contains(id) || !recovery.isEmpty else {
      throw DraftFailure.missingAsset
    }
    return bytes
  }
  func pickedBytes(_ url: URL) async throws -> Data {
    guard let picked else { throw DraftFailure.unavailable }
    return picked
  }
  func store(id: String, bytes: Data) async throws -> String {
    let hook = beforeStore
    beforeStore = nil
    try await hook?()
    guard stored[id] == nil else { throw DraftFailure.stale }
    stored[id] = bytes
    return String(repeating: "a", count: 64)
  }
}

@Test @MainActor func semanticSaveRebasesOverDeliveryAndPreservesCompetingEditors() async throws {
  let vault = DraftFixture()
  let header =
    #""connection":"one","from":"a@example.org","to":[],"cc":[],"bcc":[],"subject":"Test","updatedAt":1"#
  let paragraph =
    #"{"kind":"paragraph","spans":[{"text":"é","marks":["bold"],"link":"https://example.org","font":"Arial, sans-serif"}]}"#
  let image = #"{"id":"inline01","name":"pic","type":"image/png","state":"importing"}"#
  let file =
    #"{"id":"outbox01","name":"file","type":"","state":"complete","size":1,"digest":"\#(String(repeating: "a", count: 64))"}"#
  vault.document = """
    {"version":1,"drafts":[{"id":"one",\(header),"entries":{"cc":"draft@"},"copies":true,
    "body":[\(paragraph),{"kind":"table","rows":[[{"blocks":[\(paragraph)],"columns":2,"header":true}]]}],
    "quoted":[{"kind":"quote","spans":[{"text":"\\ufffc","image":\(image),"width":320}]}],
    "signature":[\(paragraph)],"signatureEdit":"kept","response":{"kind":"reply","message":"m","references":["x"]}}],
    "outbox":[{"id":"two","draft":{"id":"two",\(header),"body":[\(paragraph)],"attachments":[\(file)]},
    "message":{"segments":[{"text":"frozen"}],"size":6},"state":"waiting","sendAt":10}]}
    """
  let repository = DraftRepository(vault)
  let first = try await repository.open(id: "one", profile: "personal")
  let second = try await repository.open(id: "one", profile: "personal")
  var edit = first.value
  edit.subject = "mine"
  try first.edit(edit)
  try await first.checkpoint()
  #expect(try await repository.list(profile: "personal").first?.draft.subject == "Test")
  vault.stale = true
  let saved = try await first.save()
  #expect(saved.number == 6)
  #expect(first.isEditing(saved.draft) && !second.isEditing(saved.draft))
  #expect(vault.document?.contains("queued") == true && vault.retained.contains("outbox01"))
  var stale = second.value
  stale.subject = "other"
  try second.edit(stale)
  let copy = try await second.save()
  #expect(copy.draft.conflict == true && copy.draft.id != "one")
  try await second.close(discard: true)
  try await first.close()
  #expect(!first.isEditing(saved.draft))
  let reopened = DraftRepository(vault)
  #expect(try await reopened.list(profile: "personal").map(\.draft) == [edit])
  #expect(vault.recovery.isEmpty)
  vault.document = vault.document?.replacing("https:", with: "javascript:")
  await #expect(throws: DraftFailure.invalid) { try await reopened.list(profile: "personal") }
}

@Test @MainActor func lostDraftReplyAndDeleteRaceKeepTheEditAndVersionFloor() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault)
  let initial = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(initial, profile: "personal")
  try await repository.synchronize()
  let old = vault.cloud[initial.id]
  let editor = try await repository.open(id: initial.id, profile: "personal")
  var edit = initial
  edit.subject = "before lost reply"
  try editor.edit(edit)
  _ = try await editor.save()
  vault.loseReply = true
  await #expect(throws: DraftFailure.unavailable) { try await repository.synchronize() }
  edit.subject = "newer local edit"
  try editor.edit(edit)
  _ = try await editor.save()
  let reopened = DraftRepository(vault)
  try await reopened.synchronize()
  #expect(vault.cloud[initial.id]?.version == 3)
  #expect(try await reopened.list(profile: "personal").map(\.draft) == [edit])
  vault.cloud[initial.id] = old
  try await reopened.synchronize()
  #expect(try await reopened.list(profile: "personal").map(\.draft) == [edit])
  #expect(vault.cloud[initial.id]?.version == 1)
  vault.cloud[initial.id] = (initial.id, 4, 4, nil)
  edit.subject = "offline"
  try editor.edit(edit)
  _ = try await editor.save()
  try await repository.synchronize()
  let copies = try await reopened.list(profile: "personal")
  #expect(copies.count == 1 && copies.first?.draft.conflict == true)
  #expect(copies.first?.draft.subject == edit.subject && editor.value.id != initial.id)
  #expect(vault.cloud[initial.id]?.draft == nil)
}

@Test @MainActor func replacingFirstPublicationThenDiscardingAfterLostReply() async throws {
  let vault = DraftFixture()
  let repo = DraftRepository(vault)
  var edit = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repo.create(edit, profile: "personal")
  vault.refuseWrite = true
  await #expect(throws: DraftFailure.unavailable) { try await repo.synchronize() }
  vault.refuseWrite = false
  let editor = try await repo.open(id: edit.id, profile: "personal")
  edit.subject = "replacement"
  try editor.edit(edit)
  _ = try await editor.save()
  vault.loseReply = true
  await #expect(throws: DraftFailure.unavailable) { try await repo.synchronize() }
  try await editor.close(discard: true)
  let restarted = DraftRepository(vault)
  try await restarted.synchronize()
  #expect(try await restarted.list(profile: "personal").isEmpty)
  #expect(vault.cloud.count == 1 && vault.cloud[edit.id]?.draft == nil)
}

@Test @MainActor func publishedEditFollowsTheOtherDevicesConflictCopy() async throws {
  let left = DraftFixture()
  let right = DraftFixture()
  let author = DraftRepository(left)
  let peer = DraftRepository(right)
  var edit = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await author.create(edit, profile: "personal")
  try await author.synchronize()
  right.cloud = left.cloud
  try await peer.synchronize()
  try await peer.open(id: edit.id, profile: "personal").close(discard: true)
  let editor = try await author.open(id: edit.id, profile: "personal")
  edit.subject = "published before discard"
  try editor.edit(edit)
  _ = try await editor.save()
  try await author.synchronize()
  right.cloud = left.cloud
  try await peer.synchronize()
  // The preserved copy can arrive before the peer publishes its tombstone.
  let copy = try #require(try await peer.list(profile: "personal").first?.draft)
  left.cloud[copy.id] = right.cloud[copy.id]
  try await author.synchronize()
  #expect(editor.value.id == edit.id)
  var unsaved = edit
  unsaved.subject = "checkpoint before the move"
  try editor.edit(unsaved)
  try await editor.checkpoint()
  left.cloud = right.cloud
  left.beforeRead = {
    try await author.synchronize()
    throw DraftFailure.unavailable
  }
  await #expect(throws: DraftFailure.unavailable) { try await editor.save() }
  #expect(editor.value.id == copy.id && copy.conflict == true)
  let interrupted = DraftFixture()
  interrupted.document = left.document
  interrupted.recovery = left.recovery
  let relaunched = DraftRepository(interrupted)
  let offered = try #require(try await relaunched.recovered(profile: "personal").first)
  let restored = try await relaunched.open(id: offered.id, profile: "personal", restoring: true)
  let saved = try await restored.save().draft
  #expect(saved.subject == unsaved.subject && saved.conflict == true && saved.id != edit.id)
  #expect(try await relaunched.list(profile: "personal").map(\.draft) == [copy, saved])
  #expect(interrupted.recovery.isEmpty)
  var next = editor.value
  next.subject = "continued"
  try editor.edit(next)
  _ = try await editor.save()
  #expect(try await author.list(profile: "personal").map(\.draft) == [next])
  #expect(left.recovery.isEmpty)
  try await editor.close(discard: true)
  #expect(try await author.list(profile: "personal").isEmpty)
}

@Test @MainActor func lockedStoreKeepsTheEditorOnItsDraftUntilTheMoveSucceeds() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let editor = try await repository.open(id: draft.id, profile: "personal")
  let first = draft.copyForConflict()
  var copy = first.copyForConflict()
  copy.id = "second-copy"
  _ = try await repository.create(copy, profile: "personal")
  vault.profileFailure = .locked
  editor.follow(draft, to: first)
  editor.follow(first, to: copy)
  #expect(editor.value == draft && editor.base == draft)
  // Discard cannot report success while the copy that replaced this Draft stays.
  await #expect(throws: DraftFailure.busy) { try await editor.close(discard: true) }
  #expect(!editor.closed)
  vault.profileFailure = nil
  var edited = draft
  edited.subject = "typed before the move"
  try editor.edit(edited)
  _ = try await editor.save()
  edited.id = copy.id
  edited.conflict = true
  // The Save follows both moves instead of changing the original.
  #expect(try await repository.list(profile: "personal").map(\.draft) == [draft, edited])
  try await editor.close(discard: true)
  #expect(try await repository.list(profile: "personal").map(\.draft) == [draft])
}

@Test @MainActor func unreadableOwnerFailsTheDraftListInsteadOfHidingDrafts() async throws {
  final class Vault: DraftFixture {
    var owners: [MailboxScope.Connection.ID: Result<String, any Error>] = [
      "one": .success("personal"), "two": .success("personal"), "three": .success("work"),
    ]
    var lookups = [MailboxScope.Connection.ID]()
    override func profile(_ connection: MailboxScope.Connection.ID) throws -> String {
      lookups.append(connection)
      return try #require(owners[connection]).get()
    }
  }
  let vault = Vault()
  let repository = DraftRepository(vault, automaticSync: false)
  var drafts = [Draft]()
  for (connection, profile) in [
    ("one", "personal"), ("three", "work"), ("one", "personal"), ("two", "personal"),
    ("one", "personal"),
  ] {
    let draft = Draft(
      connection: try #require(.init(rawValue: connection)), from: "a@example.org", updatedAt: 1)
    _ = try await repository.create(draft, profile: profile)
    drafts.append(draft)
  }
  let stored = vault.document
  let personal = drafts.filter { $0.connection != "three" }

  vault.lookups = []
  #expect(try await repository.list(profile: "personal").map(\.draft) == personal)
  #expect(vault.lookups.sorted { $0.rawValue < $1.rawValue } == ["one", "three", "two"])
  #expect(try await repository.list(profile: "work").map(\.draft) == [drafts[1]])

  // One unreadable owner could belong to any Profile, so no list may look complete.
  vault.owners["two"] = .failure(SessionFailure.unavailable)
  for profile in ["personal", "work"] {
    await #expect(throws: SessionFailure.unavailable) {
      try await repository.list(profile: profile)
    }
  }

  // A quarantined connection hides only its own Drafts.
  vault.owners["two"] = .failure(DraftFailure.stale)
  #expect(
    try await repository.list(profile: "personal").map(\.draft)
      == personal.filter { $0.connection == "one" })

  // The next list reads owners again, so recovery and a moved mailbox both show.
  vault.owners["two"] = .success("work")
  #expect(try await repository.list(profile: "work").map(\.draft) == [drafts[1], drafts[3]])
  vault.owners["two"] = .success("personal")
  #expect(try await repository.list(profile: "personal").map(\.draft) == personal)
  #expect(vault.document == stored)
}

@Test @MainActor func replacedRegistrationFailsTheDraftList() async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  _ = try await repository.create(vault.draft(), profile: "personal")
  // The registration changed after the read, so every owner lookup is refused.
  vault.beforeRead = {
    vault.invalidated = true
    vault.isCurrent = false
  }
  await #expect(throws: DraftFailure.stale) { try await repository.list(profile: "personal") }
}

@Test(arguments: [("v1-", [1.0]), ("", [2.0]), ("v2-", [2.0]), ("v1-", [2.0, 2.0])]) @MainActor
func ambiguousCopyCannotTakeOverTheDeletedDraft(tag: String, timestamps: [Double]) async throws {
  let vault = DraftFixture()
  let repo = DraftRepository(vault)
  let original = Draft(connection: "one", from: "a@example.org", updatedAt: 2)
  _ = try await repo.create(original, profile: "personal")
  try await repo.synchronize()
  let editor = try await repo.open(id: original.id, profile: "personal")
  for (index, timestamp) in timestamps.enumerated() {
    var sibling = original
    sibling.id = .init(stringLiteral: "\(original.id)-conflict-\(tag)\(index)")
    sibling.conflict = true
    sibling.updatedAt = timestamp
    let text = String(decoding: try JSONEncoder().encode(sibling), as: UTF8.self)
    vault.cloud[sibling.id] = (sibling.id, 1, 1, text)
  }
  try await repo.synchronize()
  if timestamps.count == 2 {
    vault.unreadable = [.init(stringLiteral: "\(original.id)-conflict-v1-0")]
  }
  vault.cloud[original.id] = (original.id, 2, 2, nil)
  try await repo.synchronize()
  #expect(editor.value.id == original.id)
  try await editor.close(discard: true)
  #expect(try await repo.list(profile: "personal").count == timestamps.count)
}

@Test @MainActor func subjectEditReusesOnlyConfirmedDraftAssets() async throws {
  // This device has no local attachment and cannot cache a download.
  let vault = DraftFixture()
  let repo = DraftRepository(vault)
  var file = DraftAsset(name: "report", type: "text/plain")
  file.state = .complete
  file.digest = String(repeating: "a", count: 64)
  file.size = 10
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  draft.attachments = [file]
  let text = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
  vault.cloud[draft.id] = (draft.id, 1, 1, text)
  try await repo.synchronize()
  let editor = try await repo.open(id: draft.id, profile: "personal")
  draft.subject = "Updated without opening the attachment"
  try editor.edit(draft)
  _ = try await editor.save()
  try await repo.synchronize()
  #expect(vault.cloud[draft.id]?.version == 2)

  file.digest = String(repeating: "b", count: 64)
  draft.attachments = [file]
  try editor.edit(draft)
  _ = try await editor.save()
  await #expect(throws: DraftFailure.missingAsset) { try await repo.synchronize() }
  #expect(vault.cloud[draft.id]?.version == 2)
}

@Test @MainActor func retryImportAndRetainAdoptedAttachmentAfterPeerDeletion() async throws {
  let vault = DraftFixture()
  let repo = DraftRepository(vault)
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repo.create(draft, profile: "personal")
  // Settle the initial publication so a slow run cannot reuse version 1 for the attachment.
  try await repo.synchronize()
  let owner = try await repo.open(id: draft.id, profile: "personal")
  let reader = try await repo.open(id: draft.id, profile: "personal")
  let file = DraftAsset(name: "report", type: "text/plain")
  let data = Data("report".utf8)
  draft.attachments = [file]
  try owner.edit(draft)
  vault.failAfterImport = true
  await #expect(throws: DraftFailure.unavailable) { try await owner.complete(file, bytes: data) }
  try await owner.complete(file, bytes: data)
  #expect(try await DraftRepository(vault).recovered(profile: "personal") == [owner.value])
  let saved = try await owner.save()
  try await owner.close()
  let text = String(decoding: try JSONEncoder().encode(saved.draft), as: UTF8.self)
  vault.cloud[draft.id] = (draft.id, 2, 2, text)
  try await repo.synchronize()
  vault.cloud[draft.id] = (draft.id, 3, 3, nil)
  // Adoption is a no-op Save. It can finish after the deletion takes its
  // retention snapshot without changing the file revision.
  vault.beforeCommit = {
    let adopted = try await reader.save()
    #expect(adopted.draft == saved.draft)
  }
  try await repo.synchronize()
  #expect(try await repo.list(profile: "personal").isEmpty)
  let complete = try #require(reader.value.attachments?.first)
  #expect(try await reader.bytes(for: complete) == data)
  _ = try await repo.create(
    Draft(connection: "one", from: "a@example.org", updatedAt: 2), profile: "personal")
  #expect(try await reader.bytes(for: complete) == data)
}

@Test(arguments: [false, true]) @MainActor
func pendingDraftReadKeepsBytesAcrossPeerDeletion(adopting: Bool) async throws {
  let vault = DraftFixture()
  let repo = DraftRepository(vault)
  var file = DraftAsset(name: "report", type: "text/plain")
  let bytes = Data("report".utf8)
  file.digest = try await vault.store(id: file.id, bytes: bytes)
  file.size = bytes.count
  file.state = .complete
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var editor: DraftSession?
  if adopting {
    let original = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
    vault.cloud[draft.id] = (draft.id, 1, 1, original)
    try await repo.synchronize()
    editor = try await repo.open(id: draft.id, profile: "personal")
  }
  draft.attachments = [file]
  let text = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
  vault.cloud[draft.id] = (draft.id, 2, 2, text)
  try await repo.synchronize()
  // Publishing another Draft makes the same sync commit again after deletion.
  let other = Draft(connection: "one", from: "a@example.org", updatedAt: 2)
  _ = try await repo.create(other, profile: "personal")
  vault.cloud[draft.id] = (draft.id, 3, 3, nil)
  // Suspend the first read after it sees the file. A second, failed open
  // must not release the first reader's hold before the deletion commits.
  vault.beforeRead = {
    await #expect(throws: DraftFailure.stale) {
      try await repo.open(id: draft.id, profile: "other")
    }
    try await repo.synchronize()
  }
  let reader: DraftSession
  if let editor {
    _ = try await editor.save()
    reader = editor
  } else {
    reader = try await repo.open(id: draft.id, profile: "personal")
  }
  #expect(try await repo.list(profile: "personal").map(\.draft) == [other])
  #expect(try await reader.bytes(for: file) == bytes)
  try await reader.close()
  _ = try await repo.create(
    Draft(connection: "one", from: "a@example.org", updatedAt: 2), profile: "personal")
  #expect(!vault.retained.contains(file.id))
}

// New Message stores an empty Draft before its first edit. Discarding the
// recovered edit after a relaunch leaves nothing in Drafts or on other devices.
@Test(arguments: [false, true]) @MainActor
func discardedRecoveryRemovesTheEmptyNewMessage(published: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let blank = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(blank, profile: "personal")
  if published { try await repository.synchronize() }
  let editor = try await repository.open(id: blank.id, profile: "personal")
  var edit = blank
  edit.subject = "Unsaved"
  try editor.edit(edit)
  try await editor.checkpoint()
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [edit])
  try await relaunched.discardRecovery(id: blank.id, profile: "personal")
  #expect(try await relaunched.list(profile: "personal").isEmpty && vault.recovery.isEmpty)
  try await relaunched.synchronize()
  #expect(
    vault.cloud.values.allSatisfy { $0.draft == nil } && vault.cloud.count == (published ? 1 : 0))
}

@Test @MainActor func discardedRecoveryReturnsASavedDraftToItsSavedVersion() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  let editor = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = ""
  try editor.edit(edit)
  try await editor.checkpoint()
  let relaunched = DraftRepository(vault, automaticSync: false)
  try await relaunched.discardRecovery(id: saved.id, profile: "personal")
  #expect(try await relaunched.list(profile: "personal").map(\.draft) == [saved])
  #expect(vault.recovery.isEmpty)
}

// Another window may have the empty Draft open in this process, or in another
// one that has journaled newer edits since this recovery was offered.
@Test(arguments: [false, true]) @MainActor
func discardedRecoveryKeepsAnEmptyDraftOpenInAnotherWindow(otherProcess: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let blank = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(blank, profile: "personal")
  let window = try await DraftRepository(vault, automaticSync: false)
    .open(id: blank.id, profile: "personal")
  let retired = try await (otherProcess ? repository : window.repository)
    .open(id: blank.id, profile: "personal")
  var edit = blank
  edit.subject = "Unsaved"
  try retired.edit(edit)
  let offering: DraftRepository
  if otherProcess {
    try await retired.checkpoint()
    offering = DraftRepository(vault, automaticSync: false)
    #expect(try await offering.recovered(profile: "personal") == [edit])
    var newer = blank
    newer.subject = "Newer"
    try window.edit(newer)
    try await window.checkpoint()
  } else {
    offering = window.repository
    offering.adopt([try #require(retired.retire(edit))])
  }
  try await offering.discardRecovery(id: blank.id, profile: "personal")
  #expect(try await offering.list(profile: "personal").map(\.draft) == [blank])
  #expect(!window.closed)
}

// A window can open the empty Draft while Discard waits for storage.
@Test @MainActor func discardedRecoveryKeepsAnEmptyDraftOpenedDuringItsCommit() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let blank = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(blank, profile: "personal")
  let retired = try await repository.open(id: blank.id, profile: "personal")
  var edit = blank
  edit.subject = "Unsaved"
  try retired.edit(edit)
  repository.adopt([try #require(retired.retire(edit))])
  var window: DraftSession?
  // The first read lists the recovery. The second is the removal's own.
  vault.beforeRead = {
    vault.beforeRead = { window = try await repository.open(id: blank.id, profile: "personal") }
  }
  try await repository.discardRecovery(id: blank.id, profile: "personal")
  #expect(try await repository.list(profile: "personal").map(\.draft) == [blank])
  #expect(window?.closed == false)
}

// A full store refuses the text of a composer that a mailbox change closed. An older checkpoint can
// be on disk.
@Test(arguments: [false, true], [false, true]) @MainActor
func textThatStorageRefusedIsOfferedFromMemory(checkpointed: Bool, discards: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  let editor = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  if checkpointed {
    edit.subject = "Older"
    try editor.edit(edit)
    try await editor.checkpoint()
  }
  edit.subject = "Newest"
  vault.journalFailures = Array(repeating: DraftFailure.unavailable, count: 3)
  let replaced = DraftRepository(vault, automaticSync: false)
  replaced.adopt([try #require(editor.retire(edit))], replacing: repository)
  #expect(await !replaced.finishAdopting())
  #expect(try await replaced.recovered(profile: "personal") == [edit])
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([], replacing: replaced)
  #expect(try await next.recovered(profile: "personal") == [edit])
  if discards {
    try await next.discardRecovery(id: saved.id, profile: "personal")
  }
  vault.journalFailures = []
  #expect(await next.finishAdopting())
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == (discards ? [] : [edit]))
}

// Storage refused the newest text of a closed composer and has an older checkpoint, if any. Restore
// takes the text from memory, so the retry on return to the app must still store it.
@Test(arguments: [false, true]) @MainActor
func restoredTextThatStorageRefusedIsStoredByARetry(checkpointed: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  let editor = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  if checkpointed {
    edit.subject = "Older"
    try editor.edit(edit)
    try await editor.checkpoint()
  }
  edit.subject = "Newest"
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([try #require(editor.retire(edit))], replacing: repository)
  #expect(await !next.finishAdopting())
  let restored = try await next.open(id: saved.id, profile: "personal", restoring: true)
  #expect(restored.value == edit)
  vault.refuseJournal = false
  for editor in await next.editorsToRetry() { try await editor.checkpoint(retrying: true) }
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [edit])
  _ = try await restored.save()
  #expect(vault.recovery.isEmpty)
}

// The record on disk has the same text, but does not say that another window discarded the Draft.
@Test @MainActor func restoredTextOfADiscardedDraftIsStoredByARetry() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  try first.edit(edit)
  try await first.checkpoint()
  try await second.close(discard: true)
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([try #require(first.retire())], replacing: repository)
  let restored = try await next.open(id: saved.id, profile: "personal", restoring: true)
  vault.refuseJournal = false
  for _ in 1...2 {
    for editor in await next.editorsToRetry() { try await editor.checkpoint(retrying: true) }
  }
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [edit])
  try await restored.close()
  #expect(vault.recovery.isEmpty)
}

// Two windows made the same correction and one saved it. Storage refused the text of the other, and
// with `unread` a later attempt cannot tell whether the Draft is gone. With `lost`, the Discard is
// stored but fails.
@Test(
  arguments: [
    (false, false, false, false), (false, true, false, false), (true, true, false, false),
    (false, false, false, true), (false, false, true, true),
  ]) @MainActor
func refusedTextThatWasSavedEndsWithItsDraft(
  checkpointed: Bool, openLate: Bool, unread: Bool, lost: Bool
) async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let blank = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(blank, profile: "personal")
  let first = try await repository.open(id: blank.id, profile: "personal")
  let second = try await repository.open(id: blank.id, profile: "personal")
  var edit = blank
  if checkpointed {
    edit.subject = "Older"
    try first.edit(edit)
    try await first.checkpoint()
  }
  edit.subject = "Same"
  try first.edit(edit)
  try second.edit(edit)
  _ = try await second.save()
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  let retired = try #require(first.retire())
  if openLate { next.adopt([retired], replacing: repository) }
  let window = try await next.open(id: blank.id, profile: "personal")
  if !openLate { next.adopt([retired], replacing: repository) }
  #expect(try await next.recovered(profile: "personal").isEmpty)
  if lost {
    vault.lostWrite = true
    vault.interrupt = { _ in true }
    await #expect(throws: DraftFailure.unavailable) { try await window.close(discard: true) }
    vault.interrupt = nil
  } else {
    try await window.close(discard: true)
    #expect(next.previous?.isEmpty == true)
  }
  vault.refuseJournal = false
  if unread {
    vault.beforeRead = { throw DraftFailure.unavailable }
    #expect(await !next.finishAdopting())
  }
  #expect(await next.finishAdopting())
  #expect(next.previous?.isEmpty == true)
  for repository in [next, DraftRepository(vault, automaticSync: false)] {
    #expect(try await repository.recovered(profile: "personal").isEmpty)
    #expect(try await repository.list(profile: "personal").isEmpty)
  }
}

// The same, but storage took the text, so the recovery list only hides it.
@Test @MainActor func storedTextThatWasSavedEndsWithItsDraft() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Same"
  try first.edit(edit)
  try second.edit(edit)
  _ = try await second.save()
  repository.takeBack(first.retire())
  #expect(await repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  try await second.close(discard: true)
  #expect(repository.previous?.isEmpty == true)
}

// Sign-out drops the repository while storage still refuses the text of a closed composer. Until
// then, a commit keeps the attachments of that text.
@Test(arguments: [false, true], [false, true]) @MainActor
func textThatStorageRefusedDoesNotOutliveASignOut(replaced: Bool, locked: Bool) async throws {
  weak var editor: DraftSession?
  weak var first: DraftRepository?
  weak var last: DraftRepository?
  func removeAMailbox() async throws -> DraftRepository {
    let vault = DraftFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
    _ = try await repository.create(saved, profile: "personal")
    let session = try await repository.open(id: saved.id, profile: "personal")
    var edit = saved
    var file = DraftAsset(name: "file", type: "")
    file.state = .complete
    file.size = 1
    file.digest = String(repeating: "a", count: 64)
    edit.attachments = [file]
    try session.edit(edit)
    let failure: any Error = locked ? SessionFailure.locked : DraftFailure.unavailable
    vault.journalFailures = Array(repeating: failure, count: 9)
    var current = repository
    if replaced {
      current = DraftRepository(vault, automaticSync: false)
      current.keepAssets(of: repository)
      current.adopt([try #require(session.retire())], replacing: repository)
    } else {
      repository.takeBack(session.retire())
    }
    #expect(await !current.finishAdopting())
    (editor, first, last) = (session, repository, current)
    _ = try await current.create(
      Draft(connection: "one", from: "a@example.org", updatedAt: 2), profile: "personal")
    #expect(vault.retained.contains(file.id))
    return repository
  }
  // A send without an answer keeps the repository that a mailbox's removal replaced.
  var sending: DraftRepository? = try await removeAMailbox()
  if !replaced { sending = nil }
  // The finished tasks release what they used.
  try await waitUntil { editor == nil && last == nil }
  #expect((first != nil) == (sending != nil))
}

// A send without an answer keeps the repository that a mailbox's removal replaced. A window of that
// one can read the recoveries before or after the replacement.
@Test(arguments: [false, true]) @MainActor
func aDiscardedRecoveryLeavesEveryRepository(readLater: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(saved, profile: "personal")
  var edit = saved
  edit.subject = "Private"
  let editor = try await repository.open(id: saved.id, profile: "personal")
  try editor.edit(edit)
  repository.takeBack(editor.retire())
  #expect(try await repository.recovered(profile: "personal") == [edit])
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([], replacing: repository)
  #expect(await next.finishAdopting())
  #expect(repository.previous == nil)
  if readLater { #expect(try await repository.recovered(profile: "personal") == [edit]) }
  #expect(try await next.recovered(profile: "personal") == [edit])
  try await next.discardRecovery(id: saved.id, profile: "personal")
  #expect(next.previous?.isEmpty == true && repository.previous?.isEmpty != false)
}

// A removal prepares to open the Drafts again and keeps that until the next one.
@Test @MainActor func aLaterRepositoryKeepsAssetsWithoutTheEarlierOne() async throws {
  let vault = DraftFixture()
  var repository: DraftRepository? = DraftRepository(vault, automaticSync: false)
  weak let earlier = repository
  let keepAssets = try #require(repository?.keepingAssets)
  repository = nil
  #expect(earlier == nil)
  withExtendedLifetime(keepAssets) {}
}

private func sender(_ name: String) throws -> Draft.Sender {
  try Draft.Sender(
    connection: .init(stringLiteral: name), address: name + "@example.org",
    signature: Draft.signature(from: #"[{"kind":"paragraph","spans":[{"text":"\#(name)"}]}]"#))
}

// Unsaved edits changed From to a mailbox that was then removed, or from one. The Default Profile,
// "personal" here, owns what is left of a removed mailbox.
@Test(arguments: ["one", "two"], ["work", "personal"]) @MainActor
func textStaysWithItsDraftWhenASenderIsRemoved(
  removed: MailboxScope.Connection.ID, profile: String
) async throws {
  let vault = DraftFixture()
  vault.profiles = ["one": profile, "two": profile]
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = try sender("one").message()
  _ = try await repository.create(saved, profile: profile)
  let editor = try await repository.open(id: saved.id, profile: profile)
  var edit = saved
  edit.changeSender(try sender("two"))
  edit.subject = "Unsaved"
  try editor.edit(edit)
  let retired = try #require(editor.retire(edit))
  vault.removedMailboxes = [removed]
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([retired], replacing: repository)
  #expect(await next.finishAdopting())
  let owner = removed == "one" ? "personal" : profile
  // In the Default Profile, the unsaved sender stays when it is the saved one that was removed.
  var kept = removed == "one" && profile == "personal" ? edit : saved
  kept.subject = "Unsaved"
  for repository in [next, DraftRepository(vault, automaticSync: false)] {
    #expect(try await repository.recovered(profile: owner) == [kept])
    let other = owner == "work" ? "personal" : "work"
    #expect(try await repository.recovered(profile: other).isEmpty)
  }
  let restored = try await next.open(id: saved.id, profile: owner, restoring: true)
  #expect(restored.value == kept)
  _ = try await restored.save()
  #expect(try await next.list(profile: owner).map(\.draft.subject) == ["Unsaved"])
  #expect(vault.recovery.isEmpty)
}

enum OtherWindowsEdit: CaseIterable { case sender, subject, signature }

// One window saved another sender. The edit in the other window still has the removed one.
@Test(arguments: OtherWindowsEdit.allCases, ["work", "personal"]) @MainActor
func textFollowsTheSenderThatAnotherWindowSaved(also: OtherWindowsEdit, profile: String)
  async throws
{
  let vault = DraftFixture()
  vault.profiles = ["one": profile, "two": profile]
  let repository = DraftRepository(vault, automaticSync: false)
  let original = try sender("one").message()
  _ = try await repository.create(original, profile: profile)
  let first = try await repository.open(id: original.id, profile: profile)
  let second = try await repository.open(id: original.id, profile: profile)
  func sign(_ draft: inout Draft, _ text: String) throws {
    draft.signature = try sender(text).signature
    draft.signatureEdit = .edited
  }
  var saved = original
  saved.changeSender(try sender("two"))
  if also == .subject { saved.subject = "Saved" }
  if also == .signature { try sign(&saved, "Saved") }
  try first.edit(saved)
  _ = try await first.save()
  var edit = original
  edit.subject = "Unsaved"
  if also == .signature { try sign(&edit, "Unsaved") }
  let retired = try #require(second.retire(edit))
  vault.removedMailboxes = ["one"]
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([retired], replacing: repository)
  #expect(await next.finishAdopting())
  var kept = edit
  kept.connection = "two"
  kept.from = "two@example.org"
  if also != .signature { kept.signature = saved.signature }
  #expect(try await next.recovered(profile: profile) == [kept])
  let restored = try await next.open(id: original.id, profile: profile, restoring: true)
  _ = try await restored.save()
  let drafts = try await next.list(profile: profile).map(\.draft)
  #expect(drafts.contains { $0.sameContent(as: saved) } == (also != .sender))
  #expect(drafts.count == (also == .sender ? 1 : 2) && drafts.contains { $0.subject == "Unsaved" })
}

// One window discards a Draft while another has unsaved text, then a mailbox change closes that one.
@Test(arguments: [false, true], [false, true]) @MainActor
func textOutlivesADiscardInAnotherWindow(synced: Bool, refused: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  if synced { try await repository.synchronize() }
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  try first.edit(edit)
  try await first.checkpoint()
  // Discard can retry the first window's checkpoint before the mailbox change.
  vault.refuseJournal = refused
  try await second.close(discard: true)
  if synced { try await repository.synchronize() }
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([try #require(first.retire(edit))], replacing: repository)
  #expect(try await next.recovered(profile: "personal") == [edit])
  if refused { #expect(vault.journalRefusals > 0) }
  vault.refuseJournal = false
  #expect(await next.finishAdopting())
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [edit])
  // More typing keeps it recoverable after a crash.
  let restored = try await relaunched.open(id: saved.id, profile: "personal", restoring: true)
  edit.subject = "More"
  try restored.edit(edit)
  try await restored.checkpoint()
  let crashed = DraftRepository(vault, automaticSync: false)
  #expect(try await crashed.recovered(profile: "personal") == [edit])
  _ = try await restored.save()
  #expect(try await relaunched.list(profile: "personal").map(\.draft.subject) == ["More"])
  #expect(vault.recovery.isEmpty)
}

// The text of a closed composer is already stored for Restore when another window discards the Draft.
@Test @MainActor func storedTextOutlivesALaterDiscardInAnotherWindow() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  try first.edit(edit)
  repository.adopt([try #require(first.retire(edit))])
  #expect(await repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal") == [edit])
  try await second.close(discard: true)
  #expect(try await repository.list(profile: "personal").isEmpty)
  #expect(try await repository.recovered(profile: "personal") == [edit])
  #expect(await repository.finishAdopting())
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [edit])
}

// Another window discards two Drafts while the texts of their closed composers are being stored for
// Restore, one after the other.
@Test(arguments: [false, true], [false, true]) @MainActor
func aDiscardWhileTextIsStoredKeepsOnlyWhatTheDraftNeverHad(hadText: Bool, refused: Bool)
  async throws
{
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var others = [(window: DraftSession, edit: Draft)]()
  var retired = [UnsavedDraft]()
  for name in ["A", "B"] {
    var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
    saved.subject = "Saved"
    _ = try await repository.create(saved, profile: "personal")
    let first = try await repository.open(id: saved.id, profile: "personal")
    let second = try await repository.open(id: saved.id, profile: "personal")
    var edit = saved
    edit.subject = name
    try first.edit(edit)
    retired.append(try #require(first.retire(edit)))
    others.append((second, edit))
  }
  vault.beforeJournal = {
    for (window, edit) in others {
      if hadText {
        try window.edit(edit)
        _ = try await window.save()
      }
      try await window.close(discard: true)
    }
    if refused { vault.journalFailures = [DraftFailure.unavailable] }
  }
  repository.adopt(retired)
  #expect(await repository.finishAdopting())
  #expect(vault.beforeJournal == nil)
  #expect(try await repository.list(profile: "personal").isEmpty)
  let kept = hadText ? [] : ["A", "B"]
  for opened in [repository, DraftRepository(vault, automaticSync: false)] {
    #expect(try await opened.recovered(profile: "personal").map(\.subject).sorted() == kept)
  }
}

// Storage refuses the text of a closed composer, also after another window discards its Draft.
@Test @MainActor func refusedTextIsOfferedRightAfterAnotherWindowDiscardsItsDraft() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  try first.edit(edit)
  vault.refuseJournal = true
  repository.adopt([try #require(first.retire())])
  #expect(try await repository.recovered(profile: "personal") == [edit])
  try await second.close(discard: true)
  #expect(try await repository.recovered(profile: "personal") == [edit])
}

// Two windows have the same text. One saves and discards it while the other one is still open, or
// closed but not stored yet. Its editor may not have reported the text, or the other window saved more
// before it discarded the Draft, or has the same characters in other bytes, another sender, which is
// then removed, or its own signature, or it kept the signature, showed Bcc or entered the address.
// Typing after that is new text.
enum SameText: CaseIterable {
  case open, closed, unreported, savedOver, otherBytes, removedSender, otherSignature, typedOn
  case keptSignature, shownBcc, enteredAddress
}

@Test(arguments: SameText.allCases) @MainActor
func discardedTextDoesNotReturnFromAnotherWindow(_ other: SameText) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Discarded"
  if other == .otherBytes { edit.subject = "Cafe\u{301}" }
  if other == .removedSender || other == .otherSignature {
    (edit.connection, edit.from) = ("two", "b@example.org")
  }
  if other == .otherSignature { edit.signatureEdit = .unedited }
  if other == .keptSignature {
    (edit.signature, edit.signatureEdit) = (Draft.paragraphs("Typed"), .kept)
  }
  if other == .shownBcc { edit.copies = true }
  if other == .enteredAddress { edit.to = [.init("b@example.org", name: "B")] }
  if other != .unreported { try first.edit(edit) }
  (edit.connection, edit.from) = (saved.connection, saved.from)
  if other == .keptSignature { edit.signatureEdit = .unedited }
  if other == .shownBcc { edit.copies = nil }
  if other == .enteredAddress { (edit.to, edit[entry: .to]) = ([], "b@example.org") }
  if other == .otherBytes { edit.subject = "Caf\u{e9}" }
  if other == .otherSignature {
    (edit.signature, edit.signatureEdit) = (Draft.paragraphs("Typed"), .edited)
  }
  try second.edit(edit)
  var last = try await second.save().draft
  if other == .savedOver {
    last.subject = "Saved over"
    try second.edit(last)
    _ = try await second.save()
  }
  let closed = [.open, .unreported, .savedOver, .typedOn].contains(other) ? nil : first.retire()
  if other == .removedSender || other == .otherSignature { vault.removedMailboxes = ["two"] }
  try await second.close(discard: true)
  if other == .typedOn {
    edit.subject = "New"
    try first.edit(edit)
  }
  let next = DraftRepository(vault, automaticSync: false)
  next.adopt([try #require(closed ?? first.retire(edit))], replacing: repository)
  #expect(await next.finishAdopting())
  for opened in [next, DraftRepository(vault, automaticSync: false)] {
    #expect(
      try await opened.recovered(profile: "personal") == (other == .typedOn ? [edit] : []))
  }
}

// Another window had saved the text and then other text. The person restores the earlier text, so it
// is theirs again when that window discards the Draft.
@Test @MainActor func restoredTextOutlivesALaterDiscardInAnotherWindow() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Earlier"
  try first.edit(edit)
  for subject in ["Earlier", "Later"] {
    var typed = second.value
    typed.subject = subject
    try second.edit(typed)
    _ = try await second.save()
  }
  repository.adopt([try #require(first.retire())])
  #expect(try await repository.recovered(profile: "personal") == [edit])
  let restored = try await repository.open(id: saved.id, profile: "personal", restoring: true)
  try await second.close(discard: true)
  repository.adopt([try #require(restored.retire())])
  #expect(await repository.finishAdopting())
  for opened in [repository, DraftRepository(vault, automaticSync: false)] {
    #expect(try await opened.recovered(profile: "personal") == [edit])
  }
}

// The app ends while a window has text that the Draft never had. Another window discarded that Draft
// before or after the last autosave, or a third window has the same text.
enum OpenText: CaseIterable { case idle, typedOn, shared }

@Test(arguments: OpenText.allCases, [false, true]) @MainActor
func openTextOutlivesADiscardInAnotherWindowAndARelaunch(_ text: OpenText, restored: Bool)
  async throws
{
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(saved, profile: "personal")
  var window = try await repository.open(id: saved.id, profile: "personal")
  let other = try await repository.open(id: saved.id, profile: "personal")
  let third = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  if text == .shared { try third.edit(edit) }
  try window.edit(edit)
  if restored {
    repository.adopt([try #require(window.retire())])
    #expect(try await repository.recovered(profile: "personal") == [edit])
    window = try await repository.open(id: saved.id, profile: "personal", restoring: true)
  } else {
    try await window.checkpoint()
  }
  try await other.close(discard: true)
  if text == .typedOn {
    edit.subject = "Unsaved and more"
    try window.edit(edit)
    try await window.checkpoint()
  }
  let kept = edit
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal") == [kept]
  }
  #expect(!window.closed)
}

// Two windows have a Draft, and only the first one has text that the Draft never had. The second one
// shows Bcc later, in an older version or when the Drafts cannot be read, or has text that the Draft
// had before. The app ends, also after the second window or both close, and after a third window
// discarded the Draft.
enum KnownText: CaseIterable {
  case shownBcc, shownBccInOlder, shownBccUnread, shownBccAndDiscarded, earlierAndDiscarded
}
enum ClosedWindows: CaseIterable { case none, second, both }

@Test(arguments: KnownText.allCases, ClosedWindows.allCases) @MainActor
func textThatADraftHadDoesNotReplaceNewText(
  _ known: KnownText, closed: ClosedWindows
) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Earlier"
  _ = try await repository.create(saved, profile: "personal")
  let third = try await repository.open(id: saved.id, profile: "personal")
  let older = try await repository.open(id: saved.id, profile: "personal")
  var old = saved
  saved.subject = "Saved"
  try third.edit(saved)
  _ = try await third.save()
  let first = try await repository.open(id: saved.id, profile: "personal")
  let latest = try await repository.open(id: saved.id, profile: "personal")
  let second = known == .shownBccInOlder ? older : latest
  if known != .shownBccInOlder { old = saved }
  var new = saved
  (new.subject, new.updatedAt) = ("New", 2)
  try first.edit(new)
  try await first.checkpoint()
  (old.copies, old.updatedAt) = (true, 3)
  if known == .earlierAndDiscarded { old.subject = "Earlier" }
  try second.edit(old)
  let refuseRead = { vault.beforeRead = { throw DraftFailure.unavailable } }
  if known == .shownBccUnread { refuseRead() }
  try await second.checkpoint()
  vault.beforeRead = nil
  if [.shownBccAndDiscarded, .earlierAndDiscarded].contains(known) {
    try await third.close(discard: true)
  }
  if known == .shownBccAndDiscarded { try await second.checkpoint() }
  if closed != .none {
    let retired = try (closed == .both ? [first, second] : [second]).map {
      try #require($0.retire())
    }
    if known == .shownBccUnread { refuseRead() }
    repository.adopt(retired)
    #expect(await repository.finishAdopting())
    vault.beforeRead = nil
    if closed == .both { #expect(try await repository.recovered(profile: "personal") == [new]) }
  }
  let kept = new
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal") == [kept]
  }
  #expect(first.closed == (closed == .both) && second.closed == (closed != .none))
}

// Neither a deleted signature nor a shown Bcc adds text, but both are edits, so a relaunch offers them
// once no other window has new text.
enum OtherWindow: CaseIterable { case unchanged, saves, closes, undoes }

@Test(arguments: [false, true], OtherWindow.allCases) @MainActor
func anEditWithoutNewTextSurvivesARelaunch(signature: Bool, other action: OtherWindow) async throws
{
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  (draft.subject, draft.signature) = ("Saved", Draft.paragraphs("Regards"))
  draft.signatureEdit = .unedited
  _ = try await repository.create(draft, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  let other = try await repository.open(id: draft.id, profile: "personal")
  let saved = draft
  var new = draft
  new.subject = "New"
  if action != .unchanged {
    try other.edit(new)
    try await other.checkpoint()
  }
  if signature {
    (draft.signature, draft.signatureEdit) = (nil, .edited)
  } else {
    draft.copies = true
  }
  try window.edit(draft)
  try await window.checkpoint()
  let recovered: @MainActor () async throws -> [Draft] = {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
  }
  if action != .unchanged { #expect(try await recovered() == [new]) }
  switch action {
  case .unchanged: break
  case .saves: _ = try await other.save()
  case .closes: try await other.close()
  case .undoes:
    try other.edit(saved)
    try await other.checkpoint()
  }
  let kept = draft
  try await waitUntil { try await recovered() == [kept] }
  #expect(!window.closed && other.closed == (action == .closes))
}

// The second window leaves the record to the first one. A third one saves the text of the first, whose
// record is still in the way then, until the first one saves too.
@Test @MainActor func anEditIsRecordedOnceTheRecordInItsWayIsGone() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  let third = try await repository.open(id: draft.id, profile: "personal")
  var new = draft
  new.subject = "New"
  try first.edit(new)
  try await first.checkpoint()
  draft.copies = true
  try second.edit(draft)
  try await second.checkpoint()
  try third.edit(new)
  var asked = 0
  second.collectText = {
    asked += 1; return true
  }
  _ = try await third.save()
  // The retry of the second window asks once more after it found the record, and then gives way.
  try await waitUntil { asked > 1 }
  _ = try await first.save()
  try await first.close()
  let kept = draft
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal") == [kept]
  }
  #expect(!second.closed && !third.closed)
}

// The first window undid its text, and may show Bcc instead, but its record still has that text when a
// mailbox is removed.
@Test(arguments: [false, true]) @MainActor
func undoneTextDoesNotReplaceAnEditOfAnotherWindow(copies: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  (draft.subject, draft.signature) = ("Saved", Draft.paragraphs("Regards"))
  draft.signatureEdit = .unedited
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  draft = first.value
  var edit = draft
  (edit.subject, edit.updatedAt) = ("New", 2)
  try first.edit(edit)
  try await first.checkpoint()
  edit = draft
  (edit.copies, edit.updatedAt) = (copies ? true : nil, 3)
  try first.edit(edit)
  (draft.signature, draft.signatureEdit, draft.updatedAt) = (nil, .edited, 4)
  try second.edit(draft)
  repository.adopt(try [first, second].map { try #require($0.retire()) })
  #expect(await repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal") == [draft])
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [draft])
}

// The window undid its text, and may show Bcc instead, after another one discarded the Draft. Storage
// can have kept the record without a reply, or refuse to remove it when a mailbox is removed.
enum UndoneRecord: CaseIterable { case known, unconfirmed, refused }

@Test(arguments: [false, true], UndoneRecord.allCases) @MainActor
func undoneTextDoesNotReturnAfterARemoval(copies: Bool, record: UndoneRecord) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  try await second.close(discard: true)
  var edit = draft
  edit.subject = "New"
  try first.edit(edit)
  // The old repository cannot read the records any more, also not for a retry of the other window.
  func refuseRecords() {
    vault.afterRecoveries = {
      refuseRecords()
      throw DraftFailure.stale
    }
  }
  refuseRecords()
  vault.loseJournalReply = record == .unconfirmed
  try? await first.checkpoint()
  #expect(vault.recovery.count == 1)
  edit = draft
  edit.copies = copies ? true : nil
  try first.edit(edit)
  // The registration change ends the old repository's access to the same storage.
  let next = DraftFixture()
  (next.revision, next.document, next.recovery) = (vault.revision, vault.document, vault.recovery)
  next.refuseForget = record == .refused
  let replacement = DraftRepository(next, automaticSync: false)
  replacement.adopt([try #require(first.retire())], replacing: repository)
  #expect(await replacement.finishAdopting())
  #expect(try await replacement.recovered(profile: "personal").isEmpty)
  next.refuseForget = false
  if record == .refused { replacement.adopt([]) }
  #expect(await replacement.finishAdopting())
  #expect(next.recovery.isEmpty)
}

// The first window undid text that the second one also has, without a record of its own. Storage
// refuses to write at first, so that record stays until the text has another one.
@Test @MainActor func undoneTextStaysWhileAnotherWindowNeedsIt() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  var shared = draft
  shared.subject = "Shared"
  try first.edit(shared)
  try await first.checkpoint()
  var later = shared
  later.updatedAt = 2
  try second.edit(later)
  try first.edit(draft)
  vault.refuseJournal = true
  let replacement = DraftRepository(vault, automaticSync: false)
  replacement.adopt(try [first, second].map { try #require($0.retire()) }, replacing: repository)
  #expect(await !replacement.finishAdopting())
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal") == [shared])
  let before = vault.recovery[draft.id]?.token
  vault.refuseJournal = false
  #expect(await replacement.finishAdopting())
  #expect(vault.recovery.count == 1 && vault.recovery[draft.id]?.token != before)
  #expect(try await replacement.recovered(profile: "personal") == [later])
}

// Another Draft has the text that the first one undid, and storage refuses it there at first.
@Test @MainActor func undoneTextDoesNotStayForAnotherDraft() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  let other = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  for draft in [draft, other] { _ = try await repository.create(draft, profile: "personal") }
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: other.id, profile: "personal")
  var (edit, otherEdit) = (draft, other)
  edit.subject = "Shared"
  try first.edit(edit)
  try await first.checkpoint()
  otherEdit.subject = "Earlier"
  try second.edit(otherEdit)
  try await second.checkpoint()
  otherEdit.subject = "Shared"
  try second.edit(otherEdit)
  edit = draft
  edit.copies = true
  try first.edit(edit)
  vault.refusedTexts = [other.id.rawValue]
  let replacement = DraftRepository(vault, automaticSync: false)
  replacement.adopt(try [first, second].map { try #require($0.retire()) }, replacing: repository)
  #expect(await !replacement.finishAdopting())
  func offered() async throws -> [Draft] {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .sorted { $0.subject < $1.subject }
  }
  #expect(try await offered().map(\.subject) == [edit.subject, "Earlier"])
  vault.refusedTexts = []
  replacement.adopt([])
  #expect(await replacement.finishAdopting())
  #expect(try await offered() == [edit, otherEdit])
}

// The window moved to its conflict copy with newer text than in the record of the original. Storage can
// have kept that record without a reply, and can refuse the newer text at first. Until that is stored,
// only a relaunch offers the earlier text.
enum LaterText: CaseIterable { case stored, retried, restored, discarded }

@Test(arguments: LaterText.allCases, [false, true]) @MainActor
func aMovedWindowLeavesNoEarlierTextAfterARemoval(_ later: LaterText, unconfirmed: Bool)
  async throws
{
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  try window.edit(edit)
  vault.loseJournalReply = unconfirmed
  try? await window.checkpoint()
  edit.subject = "Latest"
  try window.edit(edit)
  repository.follow(draft, to: copy)
  let replacement = DraftRepository(vault, automaticSync: false)
  vault.refuseJournal = later != .stored
  replacement.adopt([try #require(window.retire())], replacing: repository)
  #expect(await replacement.finishAdopting() == (later == .stored))
  func offered(by repository: DraftRepository) async throws -> [String?] {
    try await repository.recovered(profile: "personal").map(\.subject)
  }
  #expect(try await offered(by: replacement) == ["Latest"])
  if later != .stored {
    #expect(try await offered(by: DraftRepository(vault, automaticSync: false)) == ["First"])
  }
  vault.refuseJournal = false
  switch later {
  case .stored, .retried: #expect(await replacement.finishAdopting())
  case .restored:
    let restored = try await replacement.open(id: copy.id, profile: "personal", restoring: true)
    try await restored.checkpoint()
  case .discarded: try await replacement.discardRecovery(id: copy.id, profile: "personal")
  }
  #expect(vault.recovery.keys.map(\.self) == (later == .discarded ? [] : [copy.id]))
  #expect(
    try await offered(by: replacement)
      == ([.restored, .discarded].contains(later) ? [] : ["Latest"]))
  #expect(
    try await offered(by: DraftRepository(vault, automaticSync: false))
      == (later == .discarded ? [] : ["Latest"]))
}

// The first window moved to its conflict copy, and storage may refuse its text there. A window on the
// original only shows Bcc, so it leaves the record of the first one until that is not needed. It closes
// with the first one or opens after the removal.
@Test(arguments: [false, true], [false, true]) @MainActor
func aMovedWindowKeepsItsRecordDuringARemoval(refused: Bool, closes: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  var new = draft
  new.subject = "First"
  try first.edit(new)
  try await first.checkpoint()
  repository.follow(draft, to: copy)
  var bcc = draft
  bcc.copies = true
  let second = try await repository.open(id: draft.id, profile: "personal")
  try second.edit(bcc)
  // Opening the Draft tries once more.
  if refused {
    vault.journalFailures = Array(repeating: DraftFailure.unavailable, count: closes ? 2 : 3)
  }
  let replacement = DraftRepository(vault, automaticSync: false)
  replacement.autosaveDelay = .seconds(600)
  let closed = closes ? [second, first] : [first]
  replacement.adopt(try closed.map { try #require($0.retire()) }, replacing: repository)
  #expect(await replacement.finishAdopting() == !refused)
  let opened =
    closes ? nil : try await replacement.open(id: draft.id, profile: "personal")
  try opened?.edit(bcc)
  try await opened?.checkpoint()
  func recorded(_ draft: Draft) async throws -> [Draft] {
    try await replacement.recorded([draft.id]).map(\.version)
  }
  // The original keeps the refused text until the copy has it, which a retry can store by now.
  let kept = try await recorded(draft) + recorded(copy)
  #expect(kept.map(\.subject).contains("First"))
  #expect(await replacement.finishAdopting())
  #expect(try await recorded(copy).map(\.subject) == ["First"])
  // A removal keeps only the new text of two windows that close with it.
  if opened != nil || !refused { try await waitUntil { try await recorded(draft) == [bcc] } }
  #expect(opened?.closed != true)
}

// Storage refused the later text of a window that had moved, so a relaunch still needs the record of the
// original after Restore: when another mailbox is removed, and when a window of the original shows Bcc.
@Test(arguments: [false, true]) @MainActor
func aRestoredCopyKeepsTheRecordOfTheOriginal(removed: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  try window.edit(edit)
  try await window.checkpoint()
  edit.subject = "Latest"
  try window.edit(edit)
  repository.follow(draft, to: copy)
  vault.refuseJournal = true
  let replacement = DraftRepository(vault, automaticSync: false)
  replacement.autosaveDelay = .seconds(600)
  replacement.adopt([try #require(window.retire())], replacing: repository)
  #expect(await !replacement.finishAdopting())
  let restored = try await replacement.open(id: copy.id, profile: "personal", restoring: true)
  func offered() async throws -> [String] {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject).sorted()
  }
  if removed {
    let next = DraftRepository(vault, automaticSync: false)
    next.adopt([try #require(restored.retire())], replacing: replacement)
    #expect(await !next.finishAdopting())
    #expect(try await offered() == ["First"])
    vault.refuseJournal = false
    #expect(await next.finishAdopting())
    #expect(try await offered() == ["Latest"])
  } else {
    let other = try await replacement.open(id: draft.id, profile: "personal")
    // The Bcc checkpoint can trigger an immediate retry of the restored copy.
    var bcc = draft
    bcc.copies = true
    try other.edit(bcc)
    try await other.checkpoint()
    #expect(other.gaveWay)
    #expect(try await offered() == ["First"])
    vault.refuseJournal = false
    try await restored.checkpoint()
    try await waitUntil { try await offered() == [bcc.subject, "Latest"] }
    #expect(!other.closed && !restored.closed)
  }
}

/// A window that moved from `draft` to `copy` and was closed by the removal of a mailbox, while storage
/// refused its text. It was restored from memory, so a relaunch has only the record of `draft`.
@MainActor private func restoredCopy() async throws -> (
  vault: DraftFixture, repository: DraftRepository, window: DraftSession, draft: Draft
) {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  try window.edit(edit)
  try await window.checkpoint()
  repository.follow(draft, to: copy)
  vault.refuseJournal = true
  let replacement = DraftRepository(vault, automaticSync: false)
  replacement.autosaveDelay = .seconds(600)
  replacement.keepAssets(of: repository)
  replacement.adopt([try #require(window.retire())], replacing: repository)
  #expect(await !replacement.finishAdopting())
  let restored = try await replacement.open(id: copy.id, profile: "personal", restoring: true)
  #expect(restored.value.subject == "First")
  return (vault, replacement, restored, draft)
}

enum OriginalEnd: CaseIterable { case undone, saved, closedEmpty }

// A window of the original had the same text, which replaced the record of the original. Then it no
// longer needs that record, but the restored copy does.
@Test(arguments: OriginalEnd.allCases) @MainActor
func aWindowOfTheOriginalLeavesItsRecordToARestoredCopy(end: OriginalEnd) async throws {
  let (vault, repository, restored, draft) = try await restoredCopy()
  let other = try await repository.open(id: draft.id, profile: "personal")
  vault.refuseJournal = false
  var edit = draft
  edit.subject = "First"
  try other.edit(edit)
  try await other.checkpoint()
  // The copy cannot write its own record meanwhile.
  vault.refuseJournal = true
  switch end {
  case .undone:
    try other.edit(draft)
    try await other.checkpoint()
  case .saved:
    edit.subject = "Second"
    try other.edit(edit)
    _ = try await other.save()
  case .closedEmpty:
    try other.edit(draft)
    try await other.close(.empty)
  }
  func offered() async throws -> [String] {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject)
  }
  #expect(try await offered() == ["First"])
  vault.refuseJournal = false
  try await restored.checkpoint()
  #expect(try await offered() == ["First"])
  try await restored.close(discard: true)
  #expect(try await offered().isEmpty)
}

enum CopyEnd: CaseIterable { case saved, discarded, closed }

// Storage did not remove the record of the original when the restored copy ended.
@Test(arguments: CopyEnd.allCases) @MainActor
func textOfARestoredCopyDoesNotReturnAfterItsEnd(end: CopyEnd) async throws {
  let (vault, repository, restored, _) = try await restoredCopy()
  vault.refuseJournal = false
  vault.refuseForget = true
  switch end {
  case .saved:
    let saved = try await restored.save().draft
    try await restored.close()
    try await repository.open(id: saved.id, profile: "personal").close(discard: true)
  case .discarded: try await restored.close(discard: true)
  case .closed: try await restored.close()
  }
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  vault.refuseForget = false
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([], replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(vault.recovery.isEmpty)
}

// Storage kept the record of a window of the original, but its reply was lost, and it closed while the
// records could not be read. The restored copy has the same text and no record of its own.
@Test @MainActor func anUnrelatedDiscardKeepsTheRecordOfARestoredCopy() async throws {
  let (vault, repository, restored, draft) = try await restoredCopy()
  let other = try await repository.open(id: draft.id, profile: "personal")
  vault.refuseJournal = false
  var edit = draft
  edit.subject = "First"
  try other.edit(edit)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await other.checkpoint() }
  vault.refuseJournal = true
  try other.edit(draft)
  vault.afterRecoveries = { throw DraftFailure.unavailable }
  try await other.close()
  let unrelated = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(unrelated, profile: "personal")
  try await repository.open(id: unrelated.id, profile: "personal").close(discard: true)
  _ = await repository.finishAdopting()
  #expect(
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject) == ["First"])
  #expect(restored.changed)
}

// Storage kept the record of a text that its window then undid, but the reply was lost, and the window
// closed while the records could not be read.
@Test @MainActor func anUndoneTextWithoutAReplyDoesNotReturnAfterTheNextCommit() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "Undone"
  try window.edit(edit)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await window.checkpoint() }
  try window.edit(draft)
  vault.afterRecoveries = { throw DraftFailure.unavailable }
  try await window.close()
  #expect(vault.recovery.count == 1)
  _ = try await repository.create(
    Draft(connection: "one", from: "a@example.org", updatedAt: 1), profile: "personal")
  #expect(vault.recovery.isEmpty)
}

// Both windows recorded the same text, so the record is the second one's. That one has other text by now,
// which storage refused, when a third window discards the Draft.
@Test @MainActor func aDiscardLeavesTheTextThatTwoWindowsShare() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  let third = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "Shared"
  for window in [first, second] {
    try window.edit(edit)
    try await window.checkpoint()
  }
  vault.refuseJournal = true
  edit.subject = "Latest"
  try second.edit(edit)
  try? await second.checkpoint()
  vault.refuseJournal = false
  try await third.close(discard: true)
  try await waitUntil {
    let offered = try await DraftRepository(vault, automaticSync: false)
      .recovered(profile: "personal").map(\.subject)
    return offered == ["Shared"] || offered == ["Latest"]
  }
  #expect(!first.closed && !second.closed)
}

// A removal closed a window that had moved, while storage refused its text, so the record of the original
// stayed. A new window of the original has the same text and takes that record once the copy has one.
@Test @MainActor func aRecordThatAnOpenWindowTakesIsNotOffered() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let moved = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  try moved.edit(edit)
  try await moved.checkpoint()
  repository.follow(draft, to: copy)
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  next.autosaveDelay = .seconds(600)
  next.keepAssets(of: repository)
  next.adopt([try #require(moved.retire())], replacing: repository)
  #expect(await !next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.id) == [copy.id])
  let window = try await next.open(id: draft.id, profile: "personal")
  try window.edit(edit)
  vault.refuseJournal = false
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.id) == [copy.id])
  // Nothing in the way of its autosave.
  try await window.checkpoint()
}

// A Draft has one record, so the newer text of the second window replaced the one of the first.
@Test(arguments: [false, true]) @MainActor
func aWindowRecordsItsTextAgainOnceTheNewerOneIsGone(saved: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  for (window, subject) in [(first, "Older"), (second, "Newer")] {
    var edit = draft
    edit.subject = subject
    try window.edit(edit)
    try await window.checkpoint()
  }
  if saved { _ = try await second.save() } else { try await second.close() }
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject) == ["Older"]
  }
  #expect(!first.closed)
}

// Both windows recorded the same text, so the record is the second one's. The first one has newer text,
// which storage refuses, and the second one undid it, when the removal of a mailbox closes them.
@Test(arguments: [false, true]) @MainActor
func aRemovalKeepsTheEarlierTextOfAWindowInTheRecordOfAnother(copies: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  for window in [first, second] {
    try window.edit(edit)
    try await window.checkpoint()
  }
  edit.subject = "Second"
  try first.edit(edit)
  try second.edit(draft)
  if copies { repository.follow(draft, to: copy) }
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  next.autosaveDelay = .seconds(600)
  next.keepAssets(of: repository)
  next.adopt([first, second].compactMap { $0.retire() }, replacing: repository)
  #expect(await !next.finishAdopting())
  func offered() async throws -> [String] {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject)
  }
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Second"])
  #expect(try await offered() == ["First"])
  vault.refuseJournal = false
  #expect(await next.finishAdopting())
  #expect(try await offered() == ["Second"])
}

// The second window wrote its text before the first one had a reply, so the first one did not know yet
// that it had a record to lose.
@Test(arguments: [false, true]) @MainActor
func aWindowRecordsItsTextAgainAfterAnUnansweredWrite(overlaps: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  for (window, subject) in [(first, "First"), (second, "Second")] {
    var edit = draft
    edit.subject = subject
    try window.edit(edit)
  }
  if overlaps {
    var (isWriting, isWaiting, isDone) = (false, false, false)
    vault.beforeJournal = {
      isWriting = true
      vault.beforeJournal = {
        isWaiting = true
        try await waitUntil { isDone }
      }
      try await waitUntil { isWaiting }
    }
    let write = Task {
      try await first.checkpoint()
      isDone = true
    }
    try await waitUntil { isWriting }
    try await second.checkpoint()
    try await write.value
  } else {
    vault.loseJournalReply = true
    await #expect(throws: SessionFailure.locked) { try await first.checkpoint() }
    try await second.checkpoint()
  }
  _ = try await second.save()
  try await second.close()
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject) == ["First"]
  }
  #expect(!first.closed)
}

// Both windows recorded the same text and have newer text, which storage refused. Neither waits for the
// other one to let go of that record.
@Test(arguments: [false, true]) @MainActor
func twoWindowsDoNotWaitForEachOther(same: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  try await repository.open(id: draft.id, profile: "personal").close(discard: true)
  var edit = draft
  edit.subject = "First"
  for window in [first, second] {
    try window.edit(edit)
    try await window.checkpoint()
  }
  vault.refuseJournal = true
  for (window, subject) in [(first, same ? "Newest" : "Newer"), (second, "Newest")] {
    edit.subject = subject
    edit.updatedAt += 1
    try window.edit(edit)
    try? await window.checkpoint()
  }
  vault.refuseJournal = false
  repository.retryAutosaves()
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .map(\.subject) == ["Newest"]
  }
  #expect(!first.closed && !second.closed)
}

// Storage kept the undone text without a reply, and could not tell so when the window ended. The commit
// reads the records again.
@Test(arguments: [DraftSession.Close.saved, .discard, .empty]) @MainActor
func anUndoneTextWithoutAReplyEndsInTheSameCommit(_ end: DraftSession.Close) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  try window.edit(edit)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await window.checkpoint() }
  try window.edit(draft)
  // Only the commit can remove a record.
  vault.refuseForget = true
  vault.afterRecoveries = { throw DraftFailure.unavailable }
  if end == .saved {
    edit.subject = "Second"
    try window.edit(edit)
    _ = try await window.save()
  } else {
    try await window.close(end)
  }
  #expect(vault.afterRecoveries == nil)
  #expect(vault.recovery.isEmpty)
  let stored = try await repository.list(profile: "personal").map(\.draft.subject)
  #expect(stored == (end == .saved ? ["Second"] : []))
}

/// Two windows of one Draft, whose autosaves only run when a test asks for them.
/// `text` is what the Draft was saved with before its last Save.
@MainActor private func twoWindows(_ vault: DraftFixture, had text: String? = nil) async throws
  -> (repository: DraftRepository, draft: Draft, first: DraftSession, second: DraftSession)
{
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  var draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  if let text {
    let window = try await repository.open(id: draft.id, profile: "personal")
    for (subject, time) in [(text, 1.1), ("Saved", 1.2)] {
      try type(subject, at: time, in: window)
      draft = try await window.save().draft
    }
    try await window.close()
  }
  return (
    repository, draft, try await repository.open(id: draft.id, profile: "personal"),
    try await repository.open(id: draft.id, profile: "personal")
  )
}

@MainActor private func type(_ subject: String, at time: Double, in window: DraftSession) throws {
  var edit = window.value
  (edit.subject, edit.updatedAt) = (subject, time)
  try window.edit(edit)
}

/// What the app offers after a relaunch.
@MainActor private func relaunched(_ vault: DraftFixture) async throws -> [String] {
  try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
    .map(\.subject)
}

// The record is the one of the other window, which undid the same text.
@Test(arguments: [false, true]) @MainActor
func aRemovalKeepsTheRecordedTextOfAWindowThatCannotTellIt(discards: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  for (window, time) in [(first, 2.0), (second, 3)] {
    try type("First", at: time, in: window)
    try await window.checkpoint()
  }
  try second.edit(draft)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  if discards {
    vault.beforeCommit = {
      next.adopt([first, second].compactMap { $0.retire() }, replacing: repository)
      throw DraftFailure.unavailable
    }
    await #expect(throws: DraftFailure.unavailable) { try await first.close(discard: true) }
  } else {
    try first.edit(draft)
    next.adopt(
      [first.retire(draft, hidesText: true), second.retire()].compactMap(\.self),
      replacing: repository)
  }
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  #expect(try await relaunched(vault) == ["First"])
}

// Storage kept the first window's text without a reply. The second one recorded the same text later and
// undid it. Storage refuses the newer text of the first one when a removal closes both.
@Test(arguments: [false, true]) @MainActor
func aRemovalKeepsTextThatAnotherWindowRecordedLater(moved: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("First", at: 2, in: first)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await first.checkpoint() }
  try type("First", at: 3, in: second)
  try await second.checkpoint()
  try type("Second", at: 4, in: first)
  vault.refuseJournal = true
  await #expect(throws: DraftFailure.stale) { try await first.checkpoint() }
  try second.edit(draft)
  if moved { repository.follow(draft, to: copy) }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first, second].compactMap { $0.retire() }, replacing: repository)
  #expect(await !next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Second"])
  #expect(try await relaunched(vault) == ["First"])
}

// The commit has nothing else to change, because another window ended the Draft or saved the same text.
@Test(arguments: [DraftSession.Close.saved, .discard, .empty]) @MainActor
func anUndoneTextWithoutAReplyEndsWithoutAnotherChange(_ end: DraftSession.Close) async throws {
  let vault = DraftFixture()
  let (_, draft, first, second) = try await twoWindows(vault)
  if end != .saved {
    // It asks the first window to try again, which must not meet the writes below.
    var asked = false
    first.collectText = {
      asked = true
      return true
    }
    try await second.close(discard: true)
    try await waitUntil { asked }
  }
  try type("First", at: 2, in: first)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await first.checkpoint() }
  if end == .empty { try first.edit(draft) }
  if end == .saved {
    try type("Second", at: 3, in: second)
    _ = try await second.save()
    try type("Second", at: 4, in: first)
  }
  #expect(try await relaunched(vault) == ["First"])
  // Only the commit can remove a record.
  vault.refuseForget = true
  vault.afterRecoveries = { throw DraftFailure.unavailable }
  if end == .saved { _ = try await first.save() } else { try await first.close(end) }
  #expect(vault.afterRecoveries == nil)
  #expect(try await relaunched(vault).isEmpty)
}

// The second window types the recorded text while the commit reads the records.
@Test(arguments: [false, true]) @MainActor
func aCommitLeavesARecordThatAnotherWindowNeedsMeanwhile(discards: Bool) async throws {
  let vault = DraftFixture()
  let (_, _, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: first)
  try await first.checkpoint()
  try type("Second", at: 3, in: first)
  vault.afterRecoveries = { try type("First", at: 4, in: second) }
  if discards { try await first.close(discard: true) } else { _ = try await first.save() }
  #expect(vault.recovery.values.map(\.token) == Array(second.records.keys))
  #expect(second.records.count == 1)
}

// The second window types the recorded text while the commit that removes the record is written.
@Test(arguments: [false, true]) @MainActor
func aCommitLeavesNoRemovedRecordToAnotherWindow(discards: Bool) async throws {
  let vault = DraftFixture()
  let (_, _, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: first)
  try await first.checkpoint()
  try type("Second", at: 3, in: first)
  vault.beforeCommit = { try type("First", at: 4, in: second) }
  if discards { try await first.close(discard: true) } else { _ = try await first.save() }
  #expect(vault.recovery.isEmpty && second.records.isEmpty)
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["First"])
}

// The second window has the one record. Storage takes records again before that window ends.
@Test(arguments: [DraftSession.Close.keep, .discard, .empty], [false, true]) @MainActor
func aRefusedTextIsRecordedOnceTheOtherWindowEnds(_ end: DraftSession.Close, recorded: Bool)
  async throws
{
  let vault = DraftFixture()
  let (_, draft, first, second) = try await twoWindows(vault)
  if recorded {
    try type("First", at: 2, in: first)
    try await first.checkpoint()
  }
  try type("Second", at: 3, in: second)
  try await second.checkpoint()
  try type("Third", at: 4, in: first)
  vault.refuseJournal = true
  await #expect(throws: DraftFailure.stale) { try await first.checkpoint() }
  vault.refuseJournal = false
  if end == .empty { try second.edit(draft) }
  try await second.close(end)
  try await waitUntil { try await relaunched(vault) == ["Third"] }
  #expect(!first.closed)
}

// A third window discards the Draft, so a relaunch offers neither of their earlier texts.
@Test @MainActor func theNewestTextGoesFirstAfterADiscard() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  for window in [first, second] {
    try type("First", at: 2, in: window)
    try await window.checkpoint()
  }
  vault.refuseJournal = true
  for (window, subject, time) in [(second, "Second", 3.0), (first, "Newest", 4)] {
    try type(subject, at: time, in: window)
    await #expect(throws: DraftFailure.stale) { try await window.checkpoint() }
  }
  let refusals = vault.journalRefusals
  try await third.close(discard: true)
  // The Discard asks both windows to try again.
  try await waitUntil { vault.journalRefusals > refusals }
  vault.refuseJournal = false
  try await second.checkpoint(retrying: true)
  try await first.checkpoint(retrying: true)
  #expect(try await relaunched(vault) == ["Newest"])
}

/// Closes both windows as a removal does.
@MainActor private func remove(
  _ windows: [DraftSession], of repository: DraftRepository, adoptedBy next: DraftRepository
) {
  next.adopt(windows.compactMap { $0.retire() }, replacing: next === repository ? nil : repository)
}

// The other window undid the same text. Another version was saved, so the Discard leaves the Draft.
@Test(arguments: [false, true]) @MainActor
func aDiscardDuringARemovalEndsItsText(replaces: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  try type("Other", at: 2, in: third)
  _ = try await third.save()
  try await third.close()
  for (window, time) in [(first, 3.0), (second, 4)] {
    try type("First", at: time, in: window)
    try await window.checkpoint()
  }
  try second.edit(draft)
  let next = replaces ? DraftRepository(vault, automaticSync: false) : repository
  if replaces { next.keepAssets(of: repository) }
  vault.beforeCommit = { remove([first, second], of: repository, adoptedBy: next) }
  try await first.close(discard: true)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
  #expect(try DraftDocument(vault.document).drafts.map(\.subject) == ["Other"])
}

// The person undid the text before the Discard, so a Discard that fails leaves none to offer.
@Test(arguments: [false, true]) @MainActor
func aFailedDiscardDuringARemovalOffersNoUndoneText(moved: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Undone", at: 2, in: first)
  try await first.checkpoint()
  if moved { repository.follow(draft, to: copy) }
  try first.edit(first.base)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  vault.beforeCommit = {
    remove([first], of: repository, adoptedBy: next)
    throw DraftFailure.unavailable
  }
  await #expect(throws: DraftFailure.unavailable) { try await first.close(discard: true) }
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// Another window discarded the Draft after the person undid the text here. Only the Bcc field that this
// window shows differs from the Draft.
@Test @MainActor func aRemovalOffersNoTextUndoneBeforeADiscardElsewhere() async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Undone", at: 2, in: first)
  try await first.checkpoint()
  var edit = first.base
  edit.copies = true
  try first.edit(edit)
  try await second.close(discard: true)
  try await first.checkpoint()
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([try #require(first.retire(first.value, hidesText: true))], replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// The Discard is stored, but storage refuses to remove the record, so the window stays open.
@Test @MainActor func aRemovalKeepsTextThatIsTypedAfterAnUnfinishedDiscard() async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try type("First", at: 2, in: first)
  try await first.checkpoint()
  // The commit leaves the record to the second window, which then no longer needs it.
  vault.beforeCommit = { try type("Else", at: 3, in: second) }
  vault.refuseForget = true
  await #expect(throws: DraftFailure.unavailable) { try await first.close(discard: true) }
  vault.refuseForget = false
  try type("Second", at: 4, in: first)
  remove([first, second], of: repository, adoptedBy: repository)
  #expect(await repository.finishAdopting())
  #expect(try await relaunched(vault) == ["Second"])
}

/// A moment of a commit at which a removal can close the windows.
enum CommitStep: CaseIterable { case read, records, write }

// The first window recorded the same text later, so the other one has only that record. Storage refuses
// every write after the removal. An empty Close has nothing to commit while another window has text.
@Test(
  arguments: zip(
    [DraftSession.Close.saved, .saved, .saved, .discard, .discard, .discard, .empty],
    CommitStep.allCases + CommitStep.allCases + [.read])) @MainActor
func aCommitDuringARemovalKeepsTheRecordOfTheOtherWindow(
  _ end: DraftSession.Close, _ step: CommitStep
) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  for (window, time) in [(second, 2.0), (first, 3)] {
    try type("First", at: time, in: window)
    try await window.checkpoint()
  }
  if end == .empty { try first.edit(draft) } else { try type("Second", at: 4, in: first) }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  let removal: () async throws -> Void = {
    remove([second, first], of: repository, adoptedBy: next)
    vault.refuseJournal = true
  }
  switch step {
  case .read: vault.beforeRead = removal
  case .records: vault.afterRecoveries = removal
  case .write: vault.beforeCommit = removal
  }
  if end == .saved { _ = try await first.save() } else { try await first.close(end) }
  #expect(second.closed)
  _ = await next.finishAdopting()
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  // A discarded Draft leaves only what storage takes later.
  if end != .discard { #expect(try await relaunched(vault) == ["First"]) }
}

// Another window saved the recorded text, so a relaunch no longer offers that record.
@Test @MainActor func theNewestTextGoesFirstAfterTheRecordedOneIsSaved() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  try type("Shared", at: 2, in: first)
  try await first.checkpoint()
  try type("Shared", at: 3, in: third)
  _ = try await third.save()
  try await third.close()
  vault.refuseJournal = true
  for (window, subject, time) in [(first, "Older", 4.0), (second, "Newest", 5)] {
    try type(subject, at: time, in: window)
    try? await window.checkpoint()
  }
  vault.refuseJournal = false
  try await first.checkpoint(retrying: true)
  try await second.checkpoint(retrying: true)
  #expect(try await relaunched(vault) == ["Newest"])
}

/// What the closing editor tells of text that its window does not have. Storage refused the earlier
/// write of hidden text, or did not answer it.
enum LateText: CaseIterable { case reported, hidden, hiddenRefused, hiddenUnanswered }

/// Both windows typed the same text, and only the first one surely has its record. The second one
/// undid it, but its editor has that text again.
@MainActor private func recordTwice(
  _ late: LateText, _ vault: DraftFixture, draft: Draft, first: DraftSession, second: DraftSession
) async throws -> Draft {
  for (window, time) in [(second, 2.0), (first, 3)] {
    try type("First", at: time, in: window)
    if window === second {
      vault.refuseJournal = late == .hiddenRefused
      vault.loseJournalReply = late == .hiddenUnanswered
    }
    try? await window.checkpoint()
    vault.refuseJournal = false
  }
  #expect(try await relaunched(vault) == ["First"])
  let typed = second.value
  try second.edit(draft)
  second.collectText = { [weak second] in late == .reported && (try? second?.edit(typed)) != nil }
  return typed
}

// The closing window undid its text, but its editor has that text again. Storage refuses every write
// after the removal, so the record that the Save of the other window read is all that is left.
@Test(arguments: LateText.allCases, CommitStep.allCases) @MainActor
func aSaveDuringARemovalKeepsTheTextOfAClosingEditor(_ late: LateText, _ step: CommitStep)
  async throws
{
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let typed = try await recordTwice(late, vault, draft: draft, first: first, second: second)
  try type("Second", at: 4, in: first)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  let removal: () async throws -> Void = {
    let closing =
      late == .reported ? second.retire(typed) : second.retire(draft, hidesText: true)
    next.adopt([closing, first.retire()].compactMap(\.self), replacing: repository)
    vault.refuseJournal = true
  }
  switch step {
  case .read: vault.beforeRead = removal
  case .records: vault.afterRecoveries = removal
  case .write: vault.beforeCommit = removal
  }
  _ = try await first.save()
  #expect(second.closed)
  _ = await next.finishAdopting()
  #expect(try await relaunched(vault) == ["First"])
}

// The first window removes its record before a removal closes the other one.
@Test(arguments: LateText.allCases) @MainActor
func anUndoLeavesTheRecordToAnEditorWithUnreportedText(_ late: LateText) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let typed = try await recordTwice(late, vault, draft: draft, first: first, second: second)
  try first.edit(draft)
  try await first.checkpoint()
  #expect(try await relaunched(vault) == ["First"])
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  let closing =
    late == .reported ? second.retire(typed) : second.retire(draft, hidesText: true)
  next.adopt([closing, first.retire()].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  #expect(try await relaunched(vault) == ["First"])
}

// Its record must say that the Draft is gone, or a relaunch does not offer it. Storage can have refused
// its newest text before.
@Test(arguments: ["First", "Second"]) @MainActor
func aDiscardLeavesTheTextOfAnEditorWithUnreportedText(last: String) async throws {
  let vault = DraftFixture()
  let (_, _, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try await second.checkpoint()
  if last == "Second" {
    try type(last, at: 3, in: second)
    vault.refuseJournal = true
    await #expect(throws: DraftFailure.stale) { try await second.checkpoint() }
    vault.refuseJournal = false
  }
  second.collectText = { false }
  try await first.close(discard: true)
  try await waitUntil { try await relaunched(vault) == [last] }
  #expect(!second.closed)
}

// Storage refused the text before both windows moved to the conflict copy, and recorded it there for
// the first one.
@Test(arguments: [false, true]) @MainActor
func aMovedEditorWithUnreportedTextKeepsTheRecordOfTheCopy(removed: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  var copy = draft
  copy.id = .unique(after: "copy")
  copy.conflict = true
  _ = try await repository.create(copy, profile: "personal")
  try type("First", at: 2, in: second)
  vault.refuseJournal = true
  await #expect(throws: DraftFailure.stale) { try await second.checkpoint() }
  vault.refuseJournal = false
  repository.follow(draft, to: copy)
  try type("First", at: 3, in: first)
  try await first.checkpoint()
  try second.edit(copy)
  second.collectText = { false }
  try first.edit(copy)
  if removed {
    let next = DraftRepository(vault, automaticSync: false)
    next.keepAssets(of: repository)
    next.adopt(
      [second.retire(copy, hidesText: true), first.retire()].compactMap(\.self),
      replacing: repository)
    #expect(await next.finishAdopting())
  } else {
    try await first.checkpoint()
  }
  #expect(try await relaunched(vault) == ["First"])
}

// The Save has nothing to store, so it takes over the version that the other window saved.
@Test @MainActor func aRemovalOffersNoTextOfAnUnchangedWindow() async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Saved", at: 2, in: first)
  _ = try await first.save()
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  vault.beforeRead = { remove([first, second], of: repository, adoptedBy: next) }
  _ = try await second.save()
  #expect(second.closed)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// Showing Bcc is a change, but no text that the Draft never had. The autosave of either window could
// replace the record.
@Test(arguments: [false, true], [false, true]) @MainActor
func anAutosaveLeavesTheRecordToAnEditorWithUnreportedText(own: Bool, undone: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try await second.checkpoint()
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 3)
  try first.edit(shown)
  let last = undone ? draft : shown
  try second.edit(last)
  second.collectText = { false }
  try await (own ? second : first).checkpoint()
  #expect(try await relaunched(vault) == ["First"])
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(), second.retire(last, hidesText: true)].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  #expect(try await relaunched(vault) == ["First"])
}

// The input was cancelled, which changes nothing that the editor would report. That can happen while
// the autosave reads the records.
@Test(arguments: [false, true], [false, true]) @MainActor
func anAutosaveGoesOnOnceTheEditorCanReportItsText(undone: Bool, meanwhile: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, _, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try await second.checkpoint()
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 3)
  try second.edit(undone ? draft : shown)
  second.collectText = { false }
  repository.autosaveDelay = .milliseconds(20)
  if meanwhile { vault.afterRecoveries = { second.collectText = { true } } }
  try await second.checkpoint()
  #expect(vault.afterRecoveries == nil)
  if !meanwhile {
    #expect(try await relaunched(vault) == ["First"])
    second.collectText = { true }
  }
  try await waitUntil { try await relaunched(vault) == (undone ? [] : [""]) }
}

// The second window starts input while the Discard is stored. Then a removal closes it, or the app ends.
@Test(arguments: [false, true], [false, true]) @MainActor
func aDiscardLeavesTheRecordOfInputThatStartedMeanwhile(removed: Bool, undone: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try await second.checkpoint()
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 3)
  try first.edit(shown)
  let last = undone ? draft : shown
  vault.beforeCommit = {
    try second.edit(last)
    second.collectText = { false }
  }
  try await first.close(discard: true)
  if removed {
    let next = DraftRepository(vault, automaticSync: false)
    next.keepAssets(of: repository)
    next.adopt([second.retire(last, hidesText: true)].compactMap(\.self), replacing: repository)
    #expect(await next.finishAdopting())
    #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  } else {
    try await second.checkpoint()
  }
  #expect(try await relaunched(vault) == ["First"])
}

// Storage kept the text without a reply. Input starts, or a removal closes the window during it, while
// the autosave of other changes finds that out.
@Test(arguments: [false, true], [false, true]) @MainActor
func anAutosaveKeepsTheRecordWhenInputStartsMeanwhile(undone: Bool, removed: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, _, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await second.checkpoint() }
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 3)
  let last = undone ? draft : shown
  try second.edit(last)
  repository.autosaveDelay = .milliseconds(20)
  var closing: UnsavedDraft?
  vault.afterRecoveries = {
    second.collectText = { false }
    if removed { closing = second.retire(last, hidesText: true) }
  }
  try await second.checkpoint()
  #expect(vault.afterRecoveries == nil)
  #expect(try await relaunched(vault) == ["First"])
  if removed {
    let next = DraftRepository(vault, automaticSync: false)
    next.keepAssets(of: repository)
    next.adopt([try #require(closing)], replacing: repository)
    #expect(await next.finishAdopting())
    #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  } else {
    second.collectText = { true }
    try await waitUntil { try await relaunched(vault) == (undone ? [] : [""]) }
  }
}

// Storage kept the second text without a reply, and can fail to tell so at first.
@Test(arguments: [false, true], [false, true]) @MainActor
func aDiscardLeavesTheNewestRecordOfUnreportedText(undone: Bool, failing: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try await second.checkpoint()
  try type("Second", at: 3, in: second)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await second.checkpoint() }
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 4)
  repository.autosaveDelay = .milliseconds(20)
  // Its autosave is due, or the Discard could not make it try again.
  try second.edit(undone ? draft : shown)
  second.collectText = { false }
  try await first.close(discard: true)
  if failing {
    vault.afterRecoveries = { throw DraftFailure.unavailable }
    try await waitUntil { vault.afterRecoveries == nil }
  }
  var offered = [String]()
  try await waitUntil {
    offered = try await DraftRepository(vault, automaticSync: false)
      .recovered(profile: "personal").map(\.subject)
    return !offered.isEmpty
  }
  #expect(offered == ["Second"])
}

// The second window recorded another text before the first one left it the record of the same text.
@Test(arguments: [false, true], [false, true]) @MainActor
func aDiscardLeavesTheNewestRecordThatAnotherWindowLeft(undone: Bool, lost: Bool) async throws {
  let vault = DraftFixture()
  let (_, draft, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: second)
  if lost {
    vault.loseJournalReply = true
    await #expect(throws: SessionFailure.locked) { try await second.checkpoint() }
  } else {
    try await second.checkpoint()
  }
  try type("Shared", at: 3, in: first)
  try await first.checkpoint()
  try first.edit(draft)
  try type("Shared", at: 4, in: second)
  try await first.checkpoint()
  try type("Discarded", at: 5, in: first)
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 6)
  vault.beforeCommit = {
    try second.edit(undone ? draft : shown)
    second.collectText = { false }
  }
  try await first.close(discard: true)
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["Shared"])
}

// Storage refused the newest text of the second window, and recorded it for the first one.
@Test(arguments: [false, true]) @MainActor
func aDiscardLeavesTheRecordOfARefusedText(undone: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  try type("Older", at: 2, in: second)
  try await second.checkpoint()
  try type("Shared", at: 3, in: second)
  vault.refuseJournal = true
  await #expect(throws: DraftFailure.stale) { try await second.checkpoint() }
  vault.refuseJournal = false
  try type("Shared", at: 4, in: first)
  try await first.checkpoint()
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 5)
  try second.edit(undone ? draft : shown)
  second.collectText = { false }
  try first.edit(draft)
  try await first.checkpoint(retrying: true)
  try await third.close(discard: true)
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["Shared"])
}

// The first window leaves the second one a record that is older than the second one's own.
@Test(arguments: [false, true], [false, true]) @MainActor
func anOlderRecordThatAnotherWindowLeftIsNotTheNewest(lost: Bool, removed: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  var sender = draft
  (sender.from, sender.updatedAt) = ("b@example.org", 2)
  try first.edit(sender)
  if lost {
    vault.loseJournalReply = true
    await #expect(throws: SessionFailure.locked) { try await first.checkpoint() }
  } else {
    try await first.checkpoint()
  }
  try type("Newest", at: 3, in: second)
  try await second.checkpoint()
  try first.edit(draft)
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 4)
  try second.edit(shown)
  try await first.checkpoint()
  second.collectText = { false }
  shown.updatedAt = 5
  try first.edit(shown)
  try await first.checkpoint()
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["Newest"])
  guard removed else { return }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(), second.retire(second.value, hidesText: true)].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await relaunched(vault) == ["Newest"])
}

/// What a window has whose editor holds more input that it cannot report yet.
enum LastText: CaseIterable { case typed, shownBcc, undone }

/// When that input starts. Storage can have kept the newest text without a reply. An edit undone
/// before the retry removes its record, so the person undoes it during the read.
enum InputStart: CaseIterable { case beforeDiscard, duringDiscard, duringRetry, withoutReply }

@Test(arguments: LastText.allCases, InputStart.allCases) @MainActor
func aDiscardLeavesTheNewestTextOfAnEditorWithMoreInput(last: LastText, start: InputStart)
  async throws
{
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  try type("Newer", at: 3, in: second)
  vault.loseJournalReply = start == .withoutReply
  try? await second.checkpoint()
  #expect(try await relaunched(vault) == ["Newer"])
  repository.autosaveDelay = .milliseconds(20)
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 4)
  let change = { if last != .typed { try second.edit(last == .undone ? draft : shown) } }
  let hide = { second.collectText = { false } }
  switch start {
  case .beforeDiscard:
    try change()
    hide()
    try await second.checkpoint()
  case .duringDiscard, .withoutReply:
    vault.beforeCommit = {
      try change()
      hide()
    }
  case .duringRetry:
    if last != .undone { try change() }
    vault.beforeCommit = {
      vault.afterRecoveries = {
        if last == .undone { try change() }
        hide()
      }
    }
  }
  try await third.close(discard: true)
  // The next read is that of the first window, not one of this test.
  try await waitUntil { vault.afterRecoveries == nil }
  var offered = [String]()
  try await waitUntil {
    offered = try await relaunched(vault)
    return !offered.isEmpty
  }
  #expect(offered == ["Newer"])
}

// The other Draft has a record with the same text, and its editor holds more input.
@Test @MainActor func inputInAnotherDraftHoldsUpNoRetry() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let separate = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(separate, profile: "personal")
  let other = try await repository.open(id: separate.id, profile: "personal")
  for (window, time) in [(first, 2.0), (second, 3), (other, 4)] {
    try type("Shared", at: time, in: window)
    try await window.checkpoint()
  }
  var shown = separate
  (shown.copies, shown.updatedAt) = (true, 5)
  try other.edit(shown)
  vault.beforeCommit = { other.collectText = { false } }
  repository.autosaveDelay = .milliseconds(20)
  try await second.close(discard: true)
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal")
      .contains { $0.id == draft.id && $0.subject == "Shared" }
  }
}

// Storage never had the undone text. The person undoes it during the first or second read of the
// retry, and then starts input that the editor cannot report.
@Test(arguments: [1, 2]) @MainActor
func aRetryLeavesATextThatWasUndoneMeanwhile(read: Int) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  try type("Refused", at: 3, in: first)
  vault.journalFailures = [DraftFailure.unavailable]
  await #expect(throws: DraftFailure.unavailable) { try await first.checkpoint() }
  repository.autosaveDelay = .milliseconds(20)
  let undo = {
    try first.edit(draft)
    first.collectText = { false }
  }
  vault.beforeCommit = {
    vault.afterRecoveries = read == 1 ? undo : { vault.afterRecoveries = undo }
  }
  try await second.close(discard: true)
  try await waitUntil { first.hidesText }
  var offered = [String]()
  try await waitUntil {
    offered = try await relaunched(vault)
    return !offered.isEmpty
  }
  #expect(offered == ["Kept"])
}

// The same during an autosave, while it finds out whether storage kept the refused write.
// The person can also go back to the text that storage has.
@Test(arguments: ["", "Kept"]) @MainActor
func anAutosaveLeavesATextThatWasUndoneMeanwhile(undone: String) async throws {
  let vault = DraftFixture()
  let (_, _, first, _) = try await twoWindows(vault)
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  try type("Refused", at: 3, in: first)
  vault.journalFailures = [DraftFailure.unavailable]
  await #expect(throws: DraftFailure.unavailable) { try await first.checkpoint() }
  vault.afterRecoveries = {
    try type(undone, at: 4, in: first)
    first.collectText = { false }
  }
  try await first.checkpoint()
  #expect(try await relaunched(vault) == ["Kept"])
  try await first.checkpoint()
  #expect(try await relaunched(vault) == ["Kept"])
}

// The window moved to its conflict copy, undid its text there and holds input that it cannot report.
// Only the record of the original has the text, and the original can end.
@Test(arguments: [false, true]) @MainActor
func aMovedWindowWithMoreInputKeepsItsRecordedText(discards: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  repository.autosaveDelay = .milliseconds(20)
  first.follow(draft, to: copy)
  try first.edit(copy)
  first.collectText = { false }
  if discards { try await second.close(discard: true) } else { try await first.checkpoint() }
  let isMoved = { (edit: Draft) in edit.id == copy.id && edit.subject == "Kept" }
  try await waitUntil {
    let offered = try await DraftRepository(vault, automaticSync: false)
      .recovered(profile: "personal")
    return offered.count == 1 && offered.allSatisfy(isMoved)
  }
  first.collectText = { true }
  try await first.checkpoint()
  try await waitUntil { vault.recovery.isEmpty }
}

// Another window of the copy recorded the same text first, which also stands for this one.
@Test @MainActor func aMovedWindowWithMoreInputSharesTheRecordOfTheCopy() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  repository.autosaveDelay = .milliseconds(20)
  first.follow(draft, to: copy)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Kept", at: 3, in: second)
  first.collectText = { false }
  try first.edit(copy)
  try await second.checkpoint()
  try await waitUntil { Array(vault.recovery.keys) == [copy.id] }
  #expect(try await relaunched(vault) == ["Kept"])
  try second.edit(copy)
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["Kept"])
  first.collectText = { true }
  try await waitUntil { vault.recovery.isEmpty }
}

// The other window can go on typing. Its record then no longer stands for the first one.
@Test(arguments: [nil, DraftSession.Close.saved, .discard]) @MainActor
func aMovedWindowWithMoreInputKeepsItsTextWithoutTheSharedRecord(_ end: DraftSession.Close?)
  async throws
{
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Kept", at: 3, in: second)
  try await second.checkpoint()
  repository.autosaveDelay = .milliseconds(20)
  first.collectText = { false }
  try first.edit(copy)
  try await first.checkpoint()
  try #require(first.records.isEmpty && Array(vault.recovery.keys) == [copy.id])
  try type("Replacement", at: 4, in: second)
  try await second.checkpoint()
  if let end {
    try await second.close(end)
  } else {
    try second.edit(copy)
    try await second.checkpoint()
  }
  try await waitUntil { Array(vault.recovery.keys) == [copy.id] && !first.records.isEmpty }
  #expect(try await relaunched(vault) == ["Kept"])
}

// The removal comes before the first window could store its text with the copy, which the other window
// has too. Storage can refuse that window's text until later.
@Test(arguments: [false, true], [false, true]) @MainActor
func aRemovalOffersAMovedTextOnce(hidesBoth: Bool, refused: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Kept", at: 3, in: second)
  if hidesBoth {
    try await second.checkpoint()
    try second.edit(copy)
  }
  try first.edit(copy)
  vault.refuseJournal = refused
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(copy, hidesText: true), second.retire(second.value, hidesText: hidesBoth)]
      .compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting() == (hidesBoth || !refused))
  #expect(try await next.recovered(profile: "personal").map(\.id) == [copy.id])
  #expect(try await relaunched(vault) == ["Kept"])
  try await next.discardRecovery(id: copy.id, profile: "personal")
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

/// How the other window gave up the record that had the text of the first one too.
enum SharedRecordEnd: CaseIterable { case undone, replaced, discarding }

// The first window has more input in its editor, so it waits for its next autosave to record the text
// again. The removal comes before that.
@Test(arguments: SharedRecordEnd.allCases, [false, true]) @MainActor
func aRemovalKeepsARecordedTextWithoutItsRecord(_ end: SharedRecordEnd, moved: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, third) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  let home = moved ? copy : draft
  if moved { first.follow(draft, to: copy) }
  let second = moved ? try await repository.open(id: copy.id, profile: "personal") : third
  if end != .replaced {
    try type("Kept", at: 3, in: second)
    try await second.checkpoint()
  }
  first.collectText = { false }
  try first.edit(home)
  try await first.checkpoint()
  try type("Other", at: 4, in: second)
  try await second.checkpoint()
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  let replace = {
    next.adopt(
      [first.retire(home, hidesText: true), second.retire()].compactMap(\.self),
      replacing: repository)
  }
  if end == .discarding {
    vault.beforeCommit = { replace() }
    try await second.close(discard: true)
  } else {
    try second.edit(home)
    try await second.checkpoint()
    replace()
  }
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Kept"])
  #expect(try await relaunched(vault) == ["Kept"])
}

// The other window saved the text with the copy, which can be sent or discarded since. So the record of
// the original, which the first window wrote before it moved, is not offered.
@Test(arguments: [false, true]) @MainActor
func aRemovalOffersNoMovedTextThatTheCopyHad(ended: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  try first.edit(copy)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Kept", at: 3, in: second)
  _ = try await second.save()
  if ended { try await second.close(discard: true) }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire(copy, hidesText: true)].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// The window recorded newer text with the copy, but storage did not remove its older record of the
// original. The removal comes before the next try.
@Test @MainActor func aRemovalOffersNoOlderTextOfAMovedWindow() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  try type("Kept", at: 3, in: first)
  vault.refuseForget = true
  try? await first.checkpoint()
  vault.refuseForget = false
  try #require(Set(vault.recovery.keys) == [draft.id, copy.id])
  try first.edit(copy)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire(copy, hidesText: true)].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Kept"])
  #expect(try await relaunched(vault) == ["Kept"])
}

/// Why storage cannot tell yet that the copy has the newer text.
enum LateCopy: CaseIterable { case lostReply, discarded }

// The same while the record of the copy cannot replace the older one yet.
@Test(arguments: LateCopy.allCases) @MainActor
func aRemovalOffersNoOlderTextOnceTheCopyHasItsRecord(_ late: LateCopy) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  try type("Kept", at: 3, in: first)
  vault.loseJournalReply = late == .lostReply
  vault.refuseForget = true
  try? await first.checkpoint()
  vault.refuseForget = false
  try #require(Set(vault.recovery.keys) == [draft.id, copy.id])
  try first.edit(copy)
  if late == .discarded {
    let second = try await repository.open(id: copy.id, profile: "personal")
    vault.refuseJournal = true
    try await second.close(discard: true)
  }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire(copy, hidesText: true)].compactMap(\.self), replacing: repository)
  if late == .discarded {
    #expect(await !next.finishAdopting())
    // Until storage takes the text of the copy, the older one is all that a relaunch has.
    #expect(try await relaunched(vault) == ["Older"])
    vault.refuseJournal = false
  }
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Kept"])
  #expect(try await relaunched(vault) == ["Kept"])
  try await next.discardRecovery(id: copy.id, profile: "personal")
  #expect(try await relaunched(vault).isEmpty)
}

/// What storage did with the text that the moved window gave it last.
enum MovedWrite: CaseIterable { case stored, lostReply, refused, refusedLater }

/// What another window of the copy did after that.
enum CopyPeer: CaseIterable {
  case none, typed, typedLostReply, recorded, saved, discarded, savedSame, endedSame
}

// The last text that the moved window gave to storage stands for its hidden input. Whatever storage and
// the other window did, the older text of the original is obsolete.
@Test(arguments: MovedWrite.allCases, CopyPeer.allCases) @MainActor
func aRemovalOffersNoTextThatAMovedWindowReplaced(_ write: MovedWrite, peer: CopyPeer) async throws
{
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  try type("Kept", at: 3, in: first)
  vault.loseJournalReply = write == .lostReply
  vault.refuseJournal = write == .refused
  vault.refuseForget = true
  try? await first.checkpoint()
  if write == .refusedLater {
    try type("Last", at: 4, in: first)
    vault.refuseJournal = true
    try? await first.checkpoint()
  }
  (vault.refuseForget, vault.refuseJournal) = (false, false)
  try first.edit(copy)
  first.collectText = { false }
  let last = write == .refusedLater ? "Last" : "Kept"
  var (offered, other) = ([last], DraftSession?.none)
  if peer != .none {
    let second = try await repository.open(id: copy.id, profile: "personal")
    let isSame = peer == .savedSame || peer == .endedSame
    try type(isSame ? "Kept" : "Later", at: 5, in: second)
    switch peer {
    case .none, .typed: break
    // The removal gets no reply to its write of this text.
    case .typedLostReply: vault.loseJournalReply = true
    case .recorded: try? await second.checkpoint()
    case .saved, .savedSame: _ = try await second.save()
    case .discarded: try await second.close(discard: true)
    case .endedSame:
      _ = try await second.save()
      try await second.close(discard: true)
    }
    if [.typed, .typedLostReply, .recorded].contains(peer) {
      (offered, other) = (["Later"], second)
    }
    if isSame, last == "Kept" { offered = [] }
  }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(copy, hidesText: true), other?.retire()].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == offered)
  #expect(try await relaunched(vault) == offered)
  if !offered.isEmpty { try await next.discardRecovery(id: copy.id, profile: "personal") }
  #expect(try await relaunched(vault).isEmpty)
}

// The first window needs the text, which another window recorded later and then gave up. The time of
// that window does not put it before the text that the third window typed in between.
@Test(arguments: [false, true]) @MainActor
func aRemovalIgnoresTheTimeOfTextThatAnotherWindowGaveUp(discards: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  try type("Shared", at: 2, in: first)
  try await first.checkpoint()
  try type("Newest", at: 4, in: third)
  try await third.checkpoint()
  try type("Shared", at: 5, in: second)
  try await second.checkpoint()
  try first.edit(draft)
  first.collectText = { false }
  if discards { try await second.close(discard: true) } else { try second.edit(draft) }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(draft, hidesText: true), second.retire(), third.retire()].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Newest"])
  #expect(try await relaunched(vault) == ["Newest"])
}

// Storage refused the newest text before the window moved to its conflict copy. A retry then stores the
// older one with the copy, which is no new typing.
@Test(arguments: [false, true]) @MainActor
func aRemovalOffersTheNewestTextThatStorageRefusedBeforeAMove(retried: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  try type("Newest", at: 3, in: first)
  vault.refuseJournal = true
  try? await first.checkpoint()
  vault.refuseJournal = false
  try first.edit(draft)
  first.collectText = { false }
  first.follow(draft, to: copy)
  if retried {
    try await first.checkpoint()
    try #require(try await relaunched(vault) == ["Older"])
  }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire(copy, hidesText: true)].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Newest"])
  #expect(try await relaunched(vault) == ["Newest"])
}

// The first window replaced the older text. Another one saved the later text, and can have ended the
// Draft since.
@Test(arguments: [false, true]) @MainActor
func aRemovalOffersNoTextReplacedByASavedOne(ended: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  try type("Last", at: 4, in: first)
  vault.refuseJournal = true
  try? await first.checkpoint()
  vault.refuseJournal = false
  try first.edit(draft)
  first.collectText = { false }
  try type("Last", at: 5, in: second)
  _ = try await second.save()
  if ended { try await second.close(discard: true) }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire(draft, hidesText: true)].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// The write of the older text got no reply, and another window recorded that text too before both moved.
@Test @MainActor func aRemovalOffersNoReplacedTextThatAnotherWindowRecorded() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Older", at: 2, in: first)
  vault.loseJournalReply = true
  try? await first.checkpoint()
  try type("Older", at: 3, in: second)
  try await second.checkpoint()
  repository.follow(draft, to: copy)
  try type("Kept", at: 4, in: first)
  vault.refuseJournal = true
  try? await first.checkpoint()
  vault.refuseJournal = false
  try first.edit(copy)
  first.collectText = { false }
  try second.edit(copy)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(copy, hidesText: true), second.retire()].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Kept"])
  try await next.discardRecovery(id: copy.id, profile: "personal")
  #expect(try await relaunched(vault).isEmpty)
}

// The editor of the first window opened too late for the removal, so its older text comes back after the
// newer text of the other window is stored.
@Test(arguments: [false, true], [false, true]) @MainActor
func textTakenBackLateLeavesANewerRecord(ended: Bool, unread: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  if ended {
    try await repository.open(id: draft.id, profile: "personal").close(discard: true)
  }
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([try #require(second.retire())], replacing: repository)
  #expect(await next.finishAdopting())
  // Storage can fail the read that compares them.
  if unread { vault.afterRecoveries = { throw DraftFailure.unavailable } }
  next.takeBack(first.retire())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Newer"])
  #expect(await next.finishAdopting())
  #expect(try await relaunched(vault) == ["Newer"])
}

// The first window typed its text last, but the record with the same text is the older one of another
// window. So a third window with text from between must not replace it.
@Test @MainActor func aRemovalKeepsTheOrderOfATextThatTwoWindowsRecorded() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  try type("Final", at: 2, in: second)
  try type("Middle", at: 3, in: third)
  try type("Final", at: 4, in: first)
  try await first.checkpoint()
  try await second.checkpoint()
  try first.edit(draft)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(draft, hidesText: true), second.retire(), third.retire()].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Final"])
  #expect(try await relaunched(vault) == ["Final"])
}

// The other window discarded the copy, and storage is full. The record of the copy cannot say yet that
// its Draft is gone, so until then a relaunch has only the one of the original.
@Test @MainActor func aRemovalKeepsTheOlderRecordOfADiscardedCopy() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 2, in: first)
  try await first.checkpoint()
  first.follow(draft, to: copy)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Kept", at: 3, in: second)
  try await second.checkpoint()
  vault.refuseJournal = true
  try await second.close(discard: true)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire()].compactMap(\.self), replacing: repository)
  #expect(await !next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.id) == [copy.id])
  #expect(try await relaunched(vault) == ["Kept"])
  vault.refuseJournal = false
  #expect(await next.finishAdopting())
  #expect(try await next.recovered(profile: "personal").map(\.id) == [copy.id])
  #expect(try await relaunched(vault) == ["Kept"])
}

// A Send saves the Draft first and can then be refused, so the composer stays open.
@Test @MainActor func aSavedWindowForgetsTheTextItShared() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  for (window, time) in [(first, 2.0), (second, 3)] {
    try type("Old", at: time, in: window)
    try await window.checkpoint()
  }
  repository.retryAutosaves()
  try await waitUntil { first.gaveWay }
  try type("New", at: 4, in: first)
  try second.edit(draft)
  try await second.checkpoint()
  let saved = try await first.save(.send).draft
  try type("Newer", at: 5, in: first)
  try first.edit(saved)
  first.collectText = { false }
  try await first.checkpoint()
  #expect(try await relaunched(vault).isEmpty)
}

// A third window still has the original open with the same text, which needs the record there.
@Test @MainActor func aRemovalKeepsAMovedTextThatTheOriginalStillHas() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, third) = try await twoWindows(vault)
  let copy = draft.copyForConflict()
  _ = try await repository.create(copy, profile: "personal")
  for (window, time) in [(first, 2.0), (third, 3)] {
    try type("Kept", at: time, in: window)
    try await window.checkpoint()
  }
  first.follow(draft, to: copy)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Kept", at: 4, in: second)
  try first.edit(copy)
  try third.edit(draft)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [
      first.retire(copy, hidesText: true), second.retire(), third.retire(draft, hidesText: true),
    ].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await relaunched(vault) == ["Kept", "Kept"])
}

// The window undid its text before it moved, so only its record tells when that text was typed.
@Test(arguments: [false, true]) @MainActor
func aClockSetBackKeepsTheOrderOfEditsAfterAMove(undone: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, _) = try await twoWindows(vault)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(copy, profile: "personal")
  try type("Kept", at: 100, in: first)
  try await first.checkpoint()
  repository.autosaveDelay = .milliseconds(20)
  if undone { try first.edit(draft) }
  first.collectText = { false }
  first.follow(draft, to: copy)
  try await waitUntil { Array(vault.recovery.keys) == [copy.id] }
  repository.autosaveDelay = .seconds(600)
  let second = try await repository.open(id: copy.id, profile: "personal")
  try type("Newest", at: 40, in: second)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt(
    [first.retire(first.value, hidesText: true), second.retire()].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await relaunched(vault) == ["Newest"])
}

// The Draft is still there, so only the record tells that the other window has newer text.
@Test(arguments: [LastText.shownBcc, .undone], [false, true]) @MainActor
func aRemovalKeepsTheNewestTextOfAnEditorWithMoreInput(last: LastText, failing: Bool)
  async throws
{
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  try type("Newer", at: 3, in: second)
  try await second.checkpoint()
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 4)
  let edit = last == .undone ? draft : shown
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  if failing { vault.afterRecoveries = { throw DraftFailure.unavailable } }
  next.adopt(
    [second.retire(edit, hidesText: true), first.retire()].compactMap(\.self),
    replacing: repository)
  #expect(await next.finishAdopting())
  #expect(vault.afterRecoveries == nil)
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Newer"])
  #expect(try await relaunched(vault) == ["Newer"])
}

@Test(arguments: [false, true]) @MainActor
func aClockSetBackKeepsTheOrderOfEdits(removed: Bool) async throws {
  let vault = DraftFixture()
  let (repository, _, second, first) = try await twoWindows(vault)
  vault.refuseJournal = true
  try type("Older", at: 100, in: first)
  await #expect(throws: DraftFailure.stale) { try await first.checkpoint() }
  try type("Newer", at: 40, in: second)
  await #expect(throws: DraftFailure.stale) { try await second.checkpoint() }
  vault.refuseJournal = false
  if removed {
    let next = DraftRepository(vault, automaticSync: false)
    next.keepAssets(of: repository)
    next.adopt([second.retire(), first.retire()].compactMap(\.self), replacing: repository)
    #expect(await next.finishAdopting())
  } else {
    repository.retryAutosaves()
    try await waitUntil { try await !relaunched(vault).isEmpty }
  }
  #expect(try await relaunched(vault) == ["Newer"])
}

@Test @MainActor func aRepeatedTimeKeepsTheOrderOfEdits() async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  vault.refuseJournal = true
  try type("Oldest", at: 100, in: first)
  try type("Older", at: 40, in: second)
  try type("Newest", at: 100, in: first)
  vault.refuseJournal = false
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire(), second.retire()].compactMap(\.self), replacing: repository)
  #expect(await next.finishAdopting())
  #expect(try await relaunched(vault) == ["Newest"])
}

// The older text waits for the newest one, whose editor holds more input that it cannot report yet.
@Test @MainActor func moreInputDoesNotHoldUpTheRecordOfNewText() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 2)
  try third.edit(shown)
  try await third.checkpoint()
  vault.refuseJournal = true
  try type("Older", at: 3, in: first)
  await #expect(throws: DraftFailure.stale) { try await first.checkpoint() }
  try type("Newer", at: 4, in: second)
  await #expect(throws: DraftFailure.stale) { try await second.checkpoint() }
  second.collectText = { false }
  vault.refuseJournal = false
  repository.retryAutosaves()
  try await waitUntil { try await relaunched(vault) == ["Newer"] }
}

// A removal closes a window with a recorded text and a newer one. The sign-out comes before the next
// repository takes them over, which a send without an answer can keep.
@Test @MainActor func anAdoptionKeepsNoTextAfterASignOut() async throws {
  let vault = DraftFixture()
  let (repository, _, first, _) = try await twoWindows(vault)
  try type("Private", at: 2, in: first)
  try await first.checkpoint()
  try type("Private too", at: 3, in: first)
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([first.retire()].compactMap(\.self), replacing: repository)
  next.accountEnded()
  #expect(await next.finishAdopting())
  let shared = try #require(Mirror(reflecting: next).descendant("holders"))
  var kept = ""
  // Open windows keep their own text until they close.
  for field in Mirror(reflecting: shared).children
  where !["editors", "repositories"].contains(field.label) {
    dump(field, to: &kept)
  }
  #expect(kept.contains("claims") && !kept.contains("Private"))
}

/// What can go on with an adoption that could not read the Drafts.
enum AdoptionRetry: CaseIterable { case quit, recovery, autosave, signOut }

// A removal closes the window of the discarded Draft while storage cannot be read.
@Test(
  arguments: AdoptionRetry.allCases,
  [SessionFailure.locked, DraftFailure.unavailable] as [any Error & Sendable])
@MainActor
func aFailedReadLeavesUnreportedTextToTheNextTry(
  _ retry: AdoptionRetry, failure: any Error & Sendable
) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("First", at: 2, in: second)
  try await second.checkpoint()
  vault.beforeCommit = {
    try second.edit(draft)
    second.collectText = { false }
  }
  try await first.close(discard: true)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  var failures = 0
  func refuseReads() {
    vault.beforeRead = {
      refuseReads()
      failures += 1
      throw failure
    }
  }
  refuseReads()
  next.adopt([second.retire(draft, hidesText: true)].compactMap(\.self), replacing: repository)
  if retry == .signOut {
    next.accountEnded()
    #expect(await next.finishAdopting())
    return
  }
  if retry == .quit { #expect(await !next.finishAdopting()) }
  try await waitUntil { failures > 0 }
  vault.beforeRead = nil
  switch retry {
  case .quit: #expect(await next.finishAdopting())
  case .recovery: #expect(try await next.recovered(profile: "personal").map(\.subject) == ["First"])
  case .autosave, .signOut: next.retryAutosaves()
  }
  try await waitUntil { try await relaunched(vault) == ["First"] }
}

// A removal closes the window during its Discard, which fails. It recorded nothing.
@Test @MainActor func aFailedReadHoldsUpNoQuitWithoutARecord() async throws {
  let vault = DraftFixture()
  let (repository, _, first, _) = try await twoWindows(vault)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  func refuseReads() {
    vault.beforeRead = {
      refuseReads()
      throw DraftFailure.unavailable
    }
  }
  vault.beforeCommit = {
    remove([first], of: repository, adoptedBy: next)
    refuseReads()
    throw DraftFailure.unavailable
  }
  await #expect(throws: DraftFailure.unavailable) { try await first.close(discard: true) }
  #expect(await next.finishAdopting())
}

/// What can differ around the same text.
enum ComposerDifference: CaseIterable { case bcc, sender, recipient }

// The only record is the one of the first window, whose composer shows the same text differently.
@Test(arguments: ComposerDifference.allCases, [false, true]) @MainActor
func aRemovalKeepsTheSameTextOfAnotherComposer(_ difference: ComposerDifference, saves: Bool)
  async throws
{
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  var (plain, other) = (draft, draft)
  (plain.subject, plain.updatedAt) = ("First", 3)
  (other.subject, other.updatedAt) = ("First", 2)
  switch difference {
  case .bcc: other.copies = true
  case .sender: other.from = "b@example.org"
  case .recipient:
    plain[entry: .to] = "c@example.org"
    other.to = [Draft.Recipient("c@example.org", name: nil)]
  }
  try second.edit(other)
  try await second.checkpoint()
  try first.edit(plain)
  try await first.checkpoint()
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  let removal: () async throws -> Void = {
    remove([second, first], of: repository, adoptedBy: next)
    vault.refuseJournal = true
  }
  if saves {
    try type("Second", at: 4, in: first)
    vault.beforeCommit = removal
    _ = try await first.save()
  } else {
    try first.edit(draft)
    try await removal()
  }
  #expect(second.closed)
  _ = await next.finishAdopting()
  #expect(try await relaunched(vault) == ["First"])
}

// A removal closes the windows while a write of only a shown Bcc field waits for storage.
@Test @MainActor func aLateWriteGivesWayToTextThatARemovalKeeps() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Undone", at: 2, in: first)
  vault.loseJournalReply = true
  await #expect(throws: SessionFailure.locked) { try await first.checkpoint() }
  try type("First", at: 3, in: second)
  try await second.checkpoint()
  var shown = draft
  (shown.copies, shown.updatedAt) = (true, 4)
  try first.edit(shown)
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  vault.refusedTexts = ["First"]
  vault.afterRecoveries = { remove([first, second], of: repository, adoptedBy: next) }
  try await first.checkpoint()
  #expect(vault.afterRecoveries == nil)
  _ = await next.finishAdopting()
  #expect(try await relaunched(vault) == ["First"])
}

// Storage refused both texts. Another window discards the Draft, so nothing that is stored needs to stay.
@Test(arguments: [nil, "", "Older"]) @MainActor
func theNewestTextGoesFirstWithoutARecordToKeep(stored: String?) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  let third = try await repository.open(id: draft.id, profile: "personal")
  if stored == "" {
    var shown = draft
    (shown.copies, shown.updatedAt) = (true, 2)
    try first.edit(shown)
    try await first.checkpoint()
  } else if let stored {
    try type(stored, at: 2, in: first)
    try await first.checkpoint()
  }
  vault.refuseJournal = true
  for (window, subject, time) in [(first, "Older", 3.0), (second, "Newest", 4)] {
    try type(subject, at: time, in: window)
    try? await window.checkpoint()
  }
  let refusals = vault.journalRefusals
  try await third.close(discard: true)
  // The Discard asks both windows to try again.
  try await waitUntil { vault.journalRefusals > refusals }
  vault.refuseJournal = false
  repository.retryAutosaves()
  try await waitUntil { try await relaunched(vault) == ["Newest"] }
  // The older text does not replace it later.
  try await first.checkpoint(retrying: true)
  #expect(try await relaunched(vault) == ["Newest"])
}

// Storage did not remove the undone text of a window of the original. A window that moved to the
// conflict copy had the same text, and no longer needs that record either.
@Test @MainActor func anUndoneTextIsRemovedOnceAMovedWindowStoredIt() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let moved = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "Shared"
  try moved.edit(edit)
  repository.follow(draft, to: copy)
  try await moved.checkpoint()
  let other = try await repository.open(id: draft.id, profile: "personal")
  try other.edit(edit)
  try await other.checkpoint()
  vault.refuseForget = true
  try other.edit(draft)
  try? await other.checkpoint()
  vault.refuseForget = false
  #expect(vault.recovery.count == 2)
  repository.retryAutosaves()
  try await waitUntil { Array(vault.recovery.keys) == [copy.id] }
  #expect(moved.changed && !other.closed)
}

// The moved window stored its text in the copy, but storage did not remove the record of the original.
// Then another window of the copy recorded the same text.
@Test @MainActor func aRecordThatAnotherWindowReplacedDoesNotKeepTheOneOfTheOriginal() async throws
{
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let moved = try await repository.open(id: draft.id, profile: "personal")
  var edit = draft
  edit.subject = "First"
  try moved.edit(edit)
  try await moved.checkpoint()
  edit.subject = "Latest"
  try moved.edit(edit)
  repository.follow(draft, to: copy)
  vault.refuseForget = true
  try await moved.checkpoint()
  let other = try await repository.open(id: copy.id, profile: "personal")
  try other.edit(moved.value)
  try await other.checkpoint()
  #expect(vault.recovery.count == 2)
  vault.refuseForget = false
  repository.retryAutosaves()
  try await waitUntil { Array(vault.recovery.keys) == [copy.id] }
}

// The first window moved to its conflict copy and stored its text there. It left the record of the
// original, because the second window had the same text, which that one then undid. It may show Bcc
// instead. A mailbox can be removed before it stores that. The copy needs no other record then, so it
// does not matter that storage would refuse one.
@Test(arguments: [false, true], [false, true]) @MainActor
func textThatTheLastWindowUndidDoesNotReturnAfterAMove(copies: Bool, removed: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  var undone = draft
  undone.subject = "Undone"
  try first.edit(undone)
  try await first.checkpoint()
  var latest = first.value
  latest.subject = "Latest"
  try first.edit(latest)
  repository.follow(draft, to: copy)
  vault.journalFailures = [DraftFailure.unavailable]
  await #expect(throws: DraftFailure.unavailable) { try await first.checkpoint() }
  let second = try await repository.open(id: draft.id, profile: "personal")
  try second.edit(undone)
  repository.retryAutosaves()
  try await waitUntil { vault.recovery[copy.id] != nil }
  #expect(vault.recovery[draft.id]?.document.contains("Undone") == true)
  var edit = draft
  edit.copies = copies ? true : nil
  try second.edit(edit)
  if removed {
    vault.refusedTexts = [copy.id.rawValue]
    let replacement = DraftRepository(vault, automaticSync: false)
    replacement.adopt(try [first, second].map { try #require($0.retire()) }, replacing: repository)
    #expect(await replacement.finishAdopting())
  } else {
    try await second.checkpoint()
  }
  let left = edit
  try await waitUntil {
    let offered = try await DraftRepository(vault, automaticSync: false)
      .recovered(profile: "personal")
    return offered.count == (copies ? 2 : 1) && offered.contains { $0.subject == "Latest" }
      && offered.contains(left) == copies
  }
  #expect(first.closed == removed && second.closed == removed)
}

// An input method can hold text that a closing editor cannot report, so the record stays.
@Test(arguments: [false, true]) @MainActor
func textThatAClosingEditorCannotReportStays(copies: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let window = try await repository.open(id: draft.id, profile: "personal")
  var (edit, new) = (draft, draft)
  new.subject = "New"
  try window.edit(new)
  try await window.checkpoint()
  edit.copies = copies ? true : nil
  let replacement = DraftRepository(vault, automaticSync: false)
  replacement.adopt([try #require(window.retire(edit, hidesText: true))], replacing: repository)
  #expect(await replacement.finishAdopting())
  #expect(try await replacement.recovered(profile: "personal") == [new])
}

// The first window moved to its conflict copy. Until its text is stored there, it needs the record of
// the original, which storage can have refused to write, or refuse to remove at first.
enum MovedWindow: CaseIterable { case stored, waiting, unwritten, unsaved, unrecorded, unremoved }

@Test(arguments: MovedWindow.allCases) @MainActor
func aMovedWindowLeavesTheRecordOfTheOriginal(_ moved: MovedWindow) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(draft, profile: "personal")
  _ = try await repository.create(copy, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  var new = first.value
  new.subject = "New"
  try first.edit(new)
  vault.refuseJournal = [.unwritten, .unsaved].contains(moved)
  if moved != .unrecorded { try? await first.checkpoint() }
  vault.refuseJournal = false
  repository.follow(first.base, to: copy)
  #expect(first.value.id == copy.id)
  if moved == .stored { try await first.checkpoint() }
  let second = try await repository.open(id: draft.id, profile: "personal")
  var edit = second.value
  edit.copies = true
  try second.edit(edit)
  try await second.checkpoint()
  #expect(second.gaveWay == ![.stored, .unrecorded].contains(moved))
  vault.refuseForget = moved == .unremoved
  if moved == .unsaved {
    vault.beforeCommit = { throw DraftFailure.unavailable }
    await #expect(throws: DraftFailure.unavailable) { try await first.save() }
  } else if moved != .stored {
    try await first.checkpoint()
  }
  vault.refuseForget = false
  if moved == .unremoved { repository.retryAutosaves() }
  let kept = edit
  try await waitUntil { try await repository.recorded([kept.id]).map(\.version) == [kept] }
  #expect(try await repository.recorded([copy.id]).map(\.version.subject) == ["New"])
  #expect(!first.closed && !second.closed)
}

// Storage refused the second window's text, whose retry then left the record to the first window.
@Test(arguments: [false, true]) @MainActor
func newTextIsRecordedOnceAnotherWindowUndoesItsText(copies: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  var (edit, new) = (draft, draft)
  edit.subject = "First"
  try first.edit(edit)
  try await first.checkpoint()
  new.subject = "Second"
  try second.edit(new)
  vault.refuseJournal = true
  await #expect(throws: (any Error).self) { try await second.checkpoint() }
  vault.refuseJournal = false
  repository.retryAutosaves()
  try await waitUntil { second.gaveWay }
  edit = draft
  edit.copies = copies ? true : nil
  try first.edit(edit)
  try await first.checkpoint()
  let kept = new
  try await waitUntil {
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal") == [kept]
  }
  #expect(!first.closed && !second.closed)
}

// The first window undid its text, and the second one has the same text, so the record stays.
@Test @MainActor func aRetryThatRemovesNothingDoesNotRepeat() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  var new = draft
  new.subject = "New"
  try first.edit(new)
  try await first.checkpoint()
  try first.edit(draft)
  vault.refuseForget = true
  await #expect(throws: DraftFailure.unavailable) { try await first.checkpoint() }
  try second.edit(new)
  try await second.checkpoint()
  vault.refuseForget = false
  var retries = 0
  first.collectText = {
    retries += 1; return true
  }
  repository.retryAutosaves()
  try await waitUntil { retries > 0 }
  // This only shows that the retries do not go on.
  try await Task.sleep(for: .milliseconds(200))
  #expect(retries < 20)
  #expect(try await repository.vault.recoveries().count == 1)
  #expect(!second.closed)
}

// Storage keeps refusing the first window's text, for which the second one leaves the record.
@Test @MainActor func aRefusedWriteIsNotRepeatedWhileAnotherWindowWaits() async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  repository.autosaveDelay = .seconds(600)
  let draft = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  var (new, bcc) = (draft, draft)
  new.subject = "New"
  bcc.copies = true
  try first.edit(new)
  vault.refuseJournal = true
  await #expect(throws: DraftFailure.stale) { try await first.checkpoint() }
  var attempts = 0
  func count() {
    vault.beforeJournal = {
      attempts += 1
      count()
    }
  }
  count()
  try second.edit(bcc)
  try await second.checkpoint()
  #expect(second.gaveWay)
  // The second window tells the first one once.
  try await waitUntil { attempts > 0 }
  try await Task.sleep(for: .milliseconds(200))
  #expect(attempts == 1)
  repository.retryAutosaves()
  try await waitUntil { attempts > 1 }
  // This only shows that no other attempt follows.
  try await Task.sleep(for: .milliseconds(200))
  #expect(attempts == 2)
  #expect(!first.closed && !second.closed)
}

// Storage refused the text of a closed composer, so Restore takes the only copy. A sync changes the
// saved sender while the question is open, or the window is gone when the editor opens.
@Test(arguments: [false, true]) @MainActor
func restoredTextThatNoWindowShowsIsOfferedAgain(replaced: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let saved = try sender("one").message()
  _ = try await repository.create(saved, profile: "personal")
  let window = try await repository.open(id: saved.id, profile: "personal")
  let editor = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.changeSender(try sender("two"))
  edit.subject = "Unsaved"
  try editor.edit(edit)
  vault.refuseJournal = true
  vault.removedMailboxes = ["two"]
  repository.adopt([try #require(editor.retire(edit))])
  #expect(try await repository.recovered(profile: "personal").map(\.from) == ["one@example.org"])
  var changed = saved
  changed.changeSender(try sender("three"))
  try window.edit(changed)
  _ = try await window.save()
  let restored = try await repository.open(id: saved.id, profile: "personal", restoring: true)
  #expect(restored.value.subject == "Unsaved" && restored.value.from == "three@example.org")
  let next = DraftRepository(vault, automaticSync: false)
  if replaced { next.adopt([], replacing: repository) }
  repository.takeBack(restored.retire())
  let latest = replaced ? next : repository
  #expect(try await latest.recovered(profile: "personal").map(\.subject) == ["Unsaved"])
  vault.refuseJournal = false
  #expect(await latest.finishAdopting())
  let relaunched = DraftRepository(vault, automaticSync: false)
  #expect(try await relaunched.recovered(profile: "personal").map(\.subject) == ["Unsaved"])
}

// The Draft changed between its list and this open, so no window shows the editor. It has no text to
// offer, and the record is that of the other window.
@Test(arguments: [false, true]) @MainActor
func anUnchangedEditorThatNoWindowShowsLeavesTheOthersAlone(undone: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Typed", at: 2, in: first)
  try await first.checkpoint()
  try type("Saved", at: 3, in: second)
  _ = try await second.save()
  try await second.close()
  repository.takeBack(try await repository.open(id: draft.id, profile: "personal").retire())
  #expect(await repository.finishAdopting())
  if undone { try first.edit(draft) } else { try type("Newest", at: 4, in: first) }
  try await first.checkpoint()
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault) == (undone ? [] : ["Newest"]))
}

// Older text comes back from an editor that no window shows, while the record has the newer text of an
// open window. That window goes on with its autosaves, also when the reply to its last one was lost
// or storage fails once.
@Test(arguments: [false, true], [false, true]) @MainActor
func takenBackTextLeavesTheRecordOfAnOpenWindow(losesReply: Bool, fails: Bool) async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  vault.loseJournalReply = losesReply
  try? await second.checkpoint()
  if fails { vault.afterRecoveries = { throw SessionFailure.unavailable } }
  repository.takeBack(first.retire())
  #expect(await repository.finishAdopting())
  try type("Newest", at: 4, in: second)
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["Newest"])
}

// Storage fails once while the older text comes back. The open window goes on with its autosaves, also
// before anything tries the older text again.
@Test(arguments: [false, true], [false, true]) @MainActor
func aFailureWhileTextIsTakenBackLeavesTheOpenWindowAlone(
  writing: Bool, retried: Bool
) async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  var failed = false
  if writing {
    vault.beforeJournal = {
      try await second.checkpoint()
      failed = true
      throw SessionFailure.unavailable
    }
  } else {
    try await second.checkpoint()
    vault.afterRecoveries = {
      failed = true
      throw SessionFailure.unavailable
    }
  }
  repository.takeBack(first.retire())
  if retried { #expect(await repository.finishAdopting()) }
  try await waitUntil { failed }
  try type("Newest", at: 4, in: second)
  try await waitUntil { (try? await second.checkpoint()) != nil }
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault) == ["Newest"])
}

// The older text comes back while no read of the records works, and the open window stores newer text
// before the last of these reads. The older text then waits to be compared, also when the reply to that
// write was lost, and the window goes on with its autosaves.
@Test(arguments: [false, true]) @MainActor
func textTakenBackWhileStorageFailsLeavesTheOpenWindowAlone(losesReply: Bool) async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  func fail() async throws {
    vault.afterRecoveries = fail
    throw SessionFailure.unavailable
  }
  vault.afterRecoveries = {
    vault.afterRecoveries = {
      // The window asks for its record first when it has one without a reply.
      vault.loseJournalReply = losesReply
      try? await second.checkpoint()
      try await fail()
    }
    throw SessionFailure.unavailable
  }
  repository.takeBack(first.retire())
  #expect(await !repository.finishAdopting())
  try type("Newest", at: 4, in: second)
  try await second.checkpoint()
  vault.afterRecoveries = nil
  #expect(await repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault) == ["Newest"])
}

// The person undoes the newer text in the open window, whose cleanup is still due or ends while the
// older text that comes back is compared with the record. An empty Bcc field that still shows there is
// no text. The Draft can have had the older text before.
@Test(arguments: [
  (false, false, false, false), (true, false, false, false), (false, true, false, false),
  (false, true, true, false), (false, false, false, true), (true, false, false, true),
  (false, true, false, true),
])
@MainActor
func takenBackTextIsKeptInPlaceOfUndoneText(
  cleaned: Bool, bcc: Bool, gone: Bool, hadText: Bool
) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault, had: hadText ? "Older" : nil)
  if gone { try await repository.open(id: draft.id, profile: "personal").close(discard: true) }
  try type("Older", at: 2, in: first)
  try type("Undone", at: 3, in: second)
  try await second.checkpoint()
  var undone = second.base
  if bcc { (undone.copies, undone.updatedAt) = (true, 4) }
  try second.edit(undone)
  if cleaned { vault.afterRecoveries = { try await second.checkpoint() } }
  repository.takeBack(first.retire())
  #expect(await repository.finishAdopting())
  try? await second.checkpoint()
  #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Older"])
  #expect(try await relaunched(vault) == ["Older"])
}

// Text that comes back replaces the record of the open window, or is offered before that window has one.
// Once the person discards it, the window stores its own text without new typing, also when the device
// locked right after the write.
@Test(arguments: [(false, false), (true, false), (true, true)]) @MainActor
func anOpenWindowStoresItsTextOnceTakenBackTextIsDiscarded(
  recorded: Bool, locked: Bool
) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Own", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  if recorded { try await first.checkpoint() }
  vault.loseJournalReply = locked
  repository.takeBack(second.retire())
  #expect(await repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Newer"])
  if !recorded { await #expect(throws: DraftFailure.stale) { try await first.checkpoint() } }
  try await repository.discardRecovery(id: draft.id, profile: "personal")
  try await waitUntil { try await relaunched(vault) == ["Own"] }
}

enum LockedTextEnd: CaseIterable { case discarded, saved, undone, closed }

// The device locks right after it stored the text, and no read of the records works until the person
// answers the offer. Storage still has that record, which must not bring the text back, also when the
// restored editor opened too late for its window and gave the text back first.
@Test(arguments: LockedTextEnd.allCases, [(false, false), (true, false), (false, true)]) @MainActor
func textStoredBeforeALockDoesNotComeBack(
  end: LockedTextEnd, kept: (recorded: Bool, returned: Bool)
) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  try type("Saved", at: 2, in: first)
  _ = try await first.save()
  if kept.recorded {
    try type("Earlier", at: 3, in: first)
    try await first.checkpoint()
  }
  try type("Unsaved", at: 4, in: first)
  func fail() async throws {
    vault.afterRecoveries = fail
    throw SessionFailure.unavailable
  }
  vault.beforeJournal = { vault.afterRecoveries = fail }
  vault.loseJournalReply = true
  repository.takeBack(first.retire())
  #expect(await !repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Unsaved"])
  if kept.returned {
    let late = try await repository.open(id: draft.id, profile: "personal", restoring: true)
    repository.takeBack(late.retire())
    #expect(await !repository.finishAdopting())
  }
  if end == .discarded {
    // A Discard that cannot find the record fails, and the text stays offered.
    let discard = { try await repository.discardRecovery(id: draft.id, profile: "personal") }
    let isDiscarded = (try? await discard()) != nil
    vault.afterRecoveries = nil
    if !isDiscarded { try await discard() }
  } else {
    let restored = try await repository.open(id: draft.id, profile: "personal", restoring: true)
    #expect(restored.value.subject == "Unsaved")
    vault.afterRecoveries = nil
    switch end {
    case .saved:
      try type("Final", at: 5, in: restored)
      _ = try await restored.save()
    case .undone:
      try restored.edit(restored.base)
      try await restored.checkpoint()
    default: try await restored.close()
    }
  }
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// The device locks right after it stored the text, and storage names that record. No read of the records
// works until the person undid or discarded the text, which removes the record by its name.
@Test(arguments: [false, true], [false, true]) @MainActor
func aRecordNamedByALockIsRemovedWithoutAReadOfTheRecords(
  discarded: Bool, returned: Bool
) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  try type("Saved", at: 2, in: first)
  _ = try await first.save()
  try type("Unsaved", at: 3, in: first)
  func fail() async throws {
    vault.afterRecoveries = fail
    throw SessionFailure.unavailable
  }
  vault.beforeJournal = { vault.afterRecoveries = fail }
  vault.locksAfterJournal = true
  repository.takeBack(first.retire())
  #expect(await !repository.finishAdopting())
  if returned {
    let late = try await repository.open(id: draft.id, profile: "personal", restoring: true)
    repository.takeBack(late.retire())
    #expect(await !repository.finishAdopting())
  }
  if discarded {
    try await repository.discardRecovery(id: draft.id, profile: "personal")
  } else {
    let restored = try await repository.open(id: draft.id, profile: "personal", restoring: true)
    try restored.edit(restored.base)
    try await restored.close()
  }
  vault.afterRecoveries = nil
  #expect(vault.recovery.isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// A text is given back just before a removal closes the other window, whose newer text is on disk. The
// person undid that text, or the window still has it.
@Test(arguments: [false, true]) @MainActor
func textGivenBackDuringARemovalWaitsForTheOtherWindow(undone: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Returned", at: 2, in: first)
  repository.adopt([try #require(first.retire())])
  let late = try await repository.open(id: draft.id, profile: "personal", restoring: true)
  try type("Newer", at: 3, in: second)
  let returned = late.retire()
  try await second.checkpoint()
  if undone { try second.edit(second.base) }
  let closed = try #require(second.retire())
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  repository.takeBack(returned)
  next.adopt([closed], replacing: repository)
  #expect(await next.finishAdopting())
  let kept = [undone ? "Returned" : "Newer"]
  #expect(try await next.recovered(profile: "personal").map(\.subject) == kept)
  #expect(try await relaunched(vault) == kept)
}

// Storage refused the newer text of the first window. The second one had the recorded text, and then
// only the Bcc field, which leaves the record to the first.
@Test @MainActor func aWindowThatGivesWayLetsRefusedTextBeStored() async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try await first.checkpoint()
  vault.refuseJournal = true
  try type("Newer", at: 3, in: first)
  await #expect(throws: (any Error).self) { try await first.checkpoint() }
  try type("Older", at: 4, in: second)
  vault.refuseJournal = false
  for window in await repository.editorsToRetry() {
    try await window.checkpoint(retrying: true)
  }
  #expect(try await relaunched(vault) == ["Older"])
  var edit = second.base
  (edit.copies, edit.updatedAt) = (true, 5)
  try second.edit(edit)
  try await second.checkpoint()
  try await waitUntil { try await relaunched(vault) == ["Newer"] }
}

// Both windows had the same text, so the one that is still open did not wait for the record.
@Test @MainActor func aDiscardOfReturnedTextKeepsTheSameTextOfAnOpenWindow() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try type("Same", at: 2, in: first)
  try await first.checkpoint()
  try type("Same", at: 3, in: second)
  repository.takeBack(second.retire())
  #expect(await repository.finishAdopting())
  #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Same"])
  try await repository.discardRecovery(id: draft.id, profile: "personal")
  try await waitUntil { !vault.recovery.isEmpty }
  #expect(first.changed)
  #expect(try await relaunched(vault) == ["Same"])
}

// A slow read of the records starts after the first write failed. The same text is written again
// meanwhile, and storage keeps it without a reply, which the slow read does not tell about.
@Test @MainActor func aSlowReadDoesNotAnswerForALaterWriteOfTheSameText() async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  try type("Saved", at: 2, in: first)
  _ = try await first.save()
  try type("Unsaved", at: 3, in: first)
  vault.journalFailures = [SessionFailure.locked]
  repository.takeBack(first.retire())
  try await waitUntil { vault.journalFailures.isEmpty }
  var (reads, waits) = (false, true)
  vault.afterRecoveries = {
    reads = true
    try await waitUntil { !waits }
  }
  let other = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  let slow = Task { try await repository.create(other, profile: "personal") }
  try await waitUntil { reads }
  vault.loseJournalReply = true
  #expect(await !repository.finishAdopting())
  #expect(!vault.loseJournalReply)
  waits = false
  _ = try await slow.value
  func fail() async throws {
    vault.afterRecoveries = fail
    throw SessionFailure.unavailable
  }
  vault.afterRecoveries = fail
  let discard = { try await repository.discardRecovery(id: draft.id, profile: "personal") }
  await #expect(throws: SessionFailure.unavailable) { try await discard() }
  vault.afterRecoveries = nil
  try await discard()
  #expect(try await relaunched(vault).isEmpty)
}

// The open window undid its newer text while its editor could not tell. By the time the older text is
// compared with the record, it can again. The device can lock right after it stored the older text, while
// that window removes its own. The Draft can have had the older text before.
@Test(arguments: [false, true], [false, true]) @MainActor
func takenBackTextIsKeptOnceTheEditorCanTellThatItsTextIsUndone(
  locked: Bool, hadText: Bool
) async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault, had: hadText ? "Older" : nil)
  var marked = false
  second.collectText = { !marked }
  try type("Older", at: 2, in: first)
  vault.journalFailures = [SessionFailure.locked]
  repository.takeBack(first.retire())
  try await waitUntil { vault.journalFailures.isEmpty }
  try type("Newer", at: 3, in: second)
  try await second.checkpoint()
  marked = true
  try second.edit(second.base)
  try await second.checkpoint()
  #expect(second.hidesText)
  marked = false
  if locked {
    vault.loseJournalReply = true
    vault.beforeJournal = { vault.afterRecoveries = { try await second.checkpoint() } }
    #expect(await !repository.finishAdopting())
  }
  #expect(await repository.finishAdopting())
  try await second.checkpoint()
  #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Older"])
  #expect(try await relaunched(vault) == ["Older"])
}

// The open window moved to a conflict copy and needs the record of the original only until the copy
// has its own. Both texts stay, also while storage refuses that one.
@Test(arguments: [false, true], [false, true]) @MainActor
func takenBackTextIsKeptBesideAConflictCopy(refused: Bool, hadText: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault, had: hadText ? "Older" : nil)
  try type("Older", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  vault.journalFailures = [SessionFailure.locked]
  repository.takeBack(first.retire())
  try await waitUntil { vault.journalFailures.isEmpty }
  try await second.checkpoint()
  var copy = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  copy.conflict = true
  _ = try await repository.create(copy, profile: "personal")
  repository.follow(draft, to: copy)
  if refused {
    vault.refuseJournal = true
    #expect(await !repository.finishAdopting())
    #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Older"])
    #expect(try await relaunched(vault) == ["Newer"])
    vault.refuseJournal = false
  }
  #expect(await repository.finishAdopting())
  try await second.checkpoint()
  #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Older"])
  #expect(try await Set(relaunched(vault)) == ["Newer", "Older"])
}

// The open window stores newer text after the older one that comes back was compared with the record,
// or while that one is being written.
@Test(arguments: [false, true]) @MainActor
func takenBackTextDoesNotReplaceTextThatIsStoredMeanwhile(writing: Bool) async throws {
  let vault = DraftFixture()
  let (repository, _, first, second) = try await twoWindows(vault)
  try type("Older", at: 2, in: first)
  try type("Newer", at: 3, in: second)
  var (later, started) = (Task<Void, any Error>?.none, false)
  if writing {
    vault.beforeJournal = {
      vault.beforeJournal = {
        started = true
        for _ in 0..<100 where vault.recovery.isEmpty { await Task.yield() }
      }
      later = Task { try await second.checkpoint() }
      for _ in 0..<100 where !started { await Task.yield() }
    }
  } else {
    vault.afterRecoveries = { try await second.checkpoint() }
  }
  repository.takeBack(first.retire())
  #expect(await repository.finishAdopting())
  try await later?.value
  #expect(started == writing)
  #expect(try await repository.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault) == ["Newer"])
  try type("Newest", at: 4, in: second)
  try await second.checkpoint()
  #expect(try await relaunched(vault) == ["Newest"])
}

// The app's storage runs one write at a time, in the order they arrive.
@MainActor private final class SerialDrafts: DraftFixture {
  private var isWriting = false
  private var waiting = [CheckedContinuation<Void, Never>]()

  override func journal(id: Draft.ID, document: String, assets: [String]) async throws -> String {
    if isWriting { await withCheckedContinuation { waiting.append($0) } }
    isWriting = true
    defer { if waiting.isEmpty { isWriting = false } else { waiting.removeFirst().resume() } }
    await Task.yield()
    return try await super.journal(id: id, document: document, assets: assets)
  }
}

// The write of text whose Draft is gone starts in a task of its own. The open window can begin to
// store newer text at any point before or during it, and what it stored stays.
@Test(arguments: [false, true]) @MainActor
func takenBackTextNeverReplacesWhatAnOpenWindowStored(gone: Bool) async throws {
  var outcomes = Set<Bool>()
  for delay in 0..<20 {
    let vault = SerialDrafts()
    let (repository, draft, first, second) = try await twoWindows(vault)
    if gone {
      try await repository.open(id: draft.id, profile: "personal").close(discard: true)
    }
    try type("Older", at: 2, in: first)
    try type("Newer", at: 3, in: second)
    repository.takeBack(first.retire())
    for _ in 0..<delay { await Task.yield() }
    // An offer of the older text holds up the window.
    let isStored = (try? await second.checkpoint()) != nil
    #expect(await repository.finishAdopting())
    let offered = try await repository.recovered(profile: "personal").map(\.subject)
    #expect(offered == (isStored ? [] : ["Older"]), "after \(delay)")
    #expect(try await relaunched(vault) == (isStored ? ["Newer"] : ["Older"]), "after \(delay)")
    outcomes.insert(isStored)
  }
  #expect(outcomes == [false, true])
}

// Storage refused the text, and the app becomes active while the person restores it. The retry then
// has the text until it ends, so the editor waits for it.
@Test(arguments: [false, true]) @MainActor
func aRetryDuringARestoreOffersNoUndoneText(refused: Bool) async throws {
  let vault = DraftFixture()
  let (repository, draft, first, second) = try await twoWindows(vault)
  try await second.close()
  try type("Undone", at: 2, in: first)
  vault.refuseJournal = true
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  next.adopt([try #require(first.retire())], replacing: repository)
  #expect(try await next.recovered(profile: "personal").map(\.subject) == ["Undone"])
  var (retries, restored) = (false, false)
  // The first read is that of the retry which every Restore begins with.
  vault.beforeRead = {
    vault.beforeRead = {
      vault.refuseJournal = refused
      vault.beforeRead = {
        retries = true
        for _ in 0..<100 where !restored { await Task.yield() }
      }
      next.retryAutosaves()
      for _ in 0..<100 where !retries { await Task.yield() }
    }
  }
  let editor = try await next.open(id: draft.id, profile: "personal", restoring: true)
  restored = true
  #expect(retries)
  #expect(await next.finishAdopting())
  vault.refuseJournal = false
  try editor.edit(editor.base)
  try await editor.checkpoint()
  try await editor.close()
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(try await relaunched(vault).isEmpty)
}

// Storage refused the text before. Quit or a mailbox change stores what is left while the person
// discards it.
@Test(arguments: [false, true], [false, true]) @MainActor
func discardedTextIsNotStoredMeanwhile(replaced: Bool, failing: Bool) async throws {
  let vault = DraftFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await repository.create(saved, profile: "personal")
  let editor = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  try editor.edit(edit)
  vault.refuseJournal = true
  repository.adopt([try #require(editor.retire())])
  #expect(try await repository.recovered(profile: "personal") == [edit])
  vault.refuseJournal = false
  let latest = replaced ? DraftRepository(vault, automaticSync: false) : repository
  var quit: Task<Bool, Never>?
  vault.beforeForget = {
    if replaced { latest.adopt([], replacing: repository) }
    quit = Task { await latest.finishAdopting() }
    // Hold the Discard open long enough for a Quit that does not wait for it.
    for _ in 0..<50 { await Task.yield() }
    if failing { throw DraftFailure.unavailable }
  }
  do {
    try await repository.discardRecovery(id: saved.id, profile: "personal")
    #expect(!failing)
  } catch { #expect(failing) }
  #expect(await quit?.value == true)
  for repository in [latest, DraftRepository(vault, automaticSync: false)] {
    #expect(try await repository.recovered(profile: "personal") == (failing ? [edit] : []))
  }
}

// A mailbox change can replace the repository while its recovery is being discarded, after the
// next one has read the same checkpoint.
@Test(arguments: [false, true]) @MainActor
func discardedRecoveryIsNotOfferedByTheNextRepository(failing: Bool) async throws {
  let vault = DraftFixture()
  let author = DraftRepository(vault, automaticSync: false)
  var saved = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  saved.subject = "Saved"
  _ = try await author.create(saved, profile: "personal")
  let editor = try await author.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Unsaved"
  try editor.edit(edit)
  try await editor.checkpoint()
  let retired = DraftRepository(vault, automaticSync: false)
  let next = DraftRepository(vault, automaticSync: false)
  vault.beforeForget = {
    #expect(try await next.recovered(profile: "personal").isEmpty)
    if failing { throw DraftFailure.unavailable }
  }
  do {
    try await retired.discardRecovery(id: saved.id, profile: "personal")
    #expect(!failing)
  } catch { #expect(failing) }
  for repository in [retired, next] {
    #expect(
      try await repository.recovered(profile: "personal").map(\.subject)
        == (failing ? ["Unsaved"] : []))
  }
  guard !failing else { return }
  // The discarded checkpoint does not block new edits either.
  let window = try await next.open(id: saved.id, profile: "personal")
  try window.edit(edit)
  try await window.checkpoint()
}

@Test @MainActor func discardedRecoveryKeepsAnotherDevicesVersion() async throws {
  let left = DraftFixture()
  let right = DraftFixture()
  let author = DraftRepository(left, automaticSync: false)
  let blank = Draft(connection: "one", from: "a@example.org", updatedAt: 1)
  _ = try await author.create(blank, profile: "personal")
  try await author.synchronize()
  let editor = try await author.open(id: blank.id, profile: "personal")
  var edit = blank
  edit.subject = "Unsaved"
  try editor.edit(edit)
  try await editor.checkpoint()
  right.cloud = left.cloud
  let peer = DraftRepository(right, automaticSync: false)
  try await peer.synchronize()
  let phone = try await peer.open(id: blank.id, profile: "personal")
  var remote = blank
  remote.subject = "From another device"
  try phone.edit(remote)
  _ = try await phone.save()
  try await peer.synchronize()
  left.cloud = right.cloud
  let relaunched = DraftRepository(left, automaticSync: false)
  try await relaunched.synchronize()
  try await relaunched.discardRecovery(id: blank.id, profile: "personal")
  #expect(try await relaunched.list(profile: "personal").map(\.draft.subject) == [remote.subject])
  try await relaunched.synchronize()
  #expect(left.cloud[blank.id]?.draft == right.cloud[blank.id]?.draft)
}
