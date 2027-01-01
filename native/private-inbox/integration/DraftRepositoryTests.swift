import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import MailPresentation
import Synchronization
import Testing

@testable import PrivateInbox

// Separate registrations, Keychains and encrypted stores. Only the identity
// provider and the server behind the signed-in Convex operations are synthetic.
@Test @MainActor func draftsSurviveInterruptionAndCompetingDevices() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.drafts.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    for device in ["first", "second"] {
      try? DeviceKeychain(service: service + device + ".database").remove("encryption-key")
    }
    try? FileManager.default.removeItem(at: folder)
  }
  let failing = Mutex<String?>(nil)
  func cache(_ device: String) -> PrivateInboxStore {
    PrivateInboxStore(
      directory: folder.appending(path: device), service: service + device,
      protectedDataAvailable: { true },
      sync: { url in
        let interrupted = failing.withLock { target in
          guard target == url.lastPathComponent else { return false }
          target = nil
          return true
        }
        if interrupted { throw PrivateInboxError.unavailable }
      })
  }
  let (store, adapter, first) = fixture.device(cache: cache("first"))
  guard case .account(let session) = try await first.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = session.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await first.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await first.authorize(.gmail)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let repository = DraftRepository(try adapter.drafts(account: account), automaticSync: false)
  // Discarding a recovered New Message leaves no empty Draft and no record behind.
  let blank = Draft(connection: connection, from: "from@example.invalid", updatedAt: 1)
  _ = try await repository.create(blank, profile: "default")
  let unsent = try await repository.open(id: blank.id, profile: "default")
  var typed = blank
  typed.subject = "Never saved"
  try unsent.edit(typed)
  try await unsent.checkpoint()
  let relaunched = DraftRepository(try adapter.drafts(account: account), automaticSync: false)
  try await relaunched.discardRecovery(id: blank.id, profile: "default")
  #expect(try await relaunched.list(profile: "default").isEmpty)
  #expect(try await store.openComposerRecovery()["records"] as? [[String: String]] == [])
  let original = Draft(connection: connection, from: "from@example.invalid", updatedAt: 1)
  let created = try await repository.create(original, profile: "default")
  let editor = try await repository.open(id: original.id, profile: "default")
  let asset = DraftAsset(name: "private.bin", type: "application/octet-stream")
  let bytes = Data(repeating: 91, count: DraftSync.chunkSize + 11)
  var edit = original
  edit.subject = "Unsent private edit"
  edit.attachments = [asset]
  try editor.edit(edit)
  failing.withLock { $0 = asset.id }
  await #expect(throws: SessionFailure.unavailable) {
    try await editor.complete(asset, bytes: bytes)
  }
  let interrupted = DraftRepository(try adapter.drafts(account: account), automaticSync: false)
  #expect(try await interrupted.recovered(profile: "default") == [edit])
  #expect(try await interrupted.list(profile: "default").first?.number == created.number)
  await #expect(throws: DraftFailure.missingAsset) { try await editor.bytes(for: asset) }
  try await editor.complete(asset, bytes: bytes)
  let complete = try #require(editor.value.attachments?.first)
  failing.withLock { $0 = "drafts.enc" }
  await #expect(throws: SessionFailure.unavailable) { try await editor.save() }
  #expect(try await repository.list(profile: "default").first?.draft == original)
  try await repository.synchronize()

  let (_, remoteAdapter, second) = fixture.device(cache: cache("second"))
  _ = try await second.signIn(.google)
  #expect(throws: SessionFailure.unavailable) { _ = try remoteAdapter.drafts(account: account) }
  _ = try await second.synchronize(.recover(recovery), for: account)
  _ = try await second.authorize(.gmail)
  let other = DraftRepository(try remoteAdapter.drafts(account: account), automaticSync: false)
  try await other.synchronize()
  #expect(try await other.list(profile: "default").first?.draft == original)
  #expect(try await other.recovered(profile: "default").isEmpty)

  // Relaunch with no live session. Neither the old bridge nor the second device
  // has seen the authored edit, and its asset survived the sync-only file commit.
  let (reopened, restarted, restart) = fixture.device(reopening: store, cache: cache("first"))
  let local = DraftRepository(try restarted.drafts(account: account), automaticSync: false)
  #expect(try await local.recovered(profile: "work").isEmpty)
  let restored = try await local.open(id: original.id, profile: "default", restoring: true)
  #expect(restored.value == editor.value)
  #expect(try await restored.bytes(for: complete) == bytes)
  let saved = try await restored.save()
  let bridge = try await reopened.openDrafts()
  #expect(bridge["revision"] as? Int == saved.number)
  #expect(try await local.list(profile: "default").first?.draft == saved.draft)
  #expect(try await reopened.openComposerRecovery()["records"] as? [[String: String]] == [])
  _ = try await restart.restore()
  fixture.backend.beforePut = { _, id in
    if id.hasPrefix("draft-asset."), id.hasSuffix(".1") { throw RegistrationError.unavailable }
  }
  await #expect(throws: SessionFailure.unavailable) { try await local.synchronize() }
  try await other.synchronize()
  #expect(try await other.list(profile: "default").first?.draft == original)
  fixture.backend.beforePut = nil
  try await local.synchronize()
  try await other.synchronize()
  let peer = try await other.open(id: original.id, profile: "default")
  #expect(peer.value == saved.draft)
  #expect(try await peer.bytes(for: complete) == bytes)
  var left = restored.value
  left.subject = "First edit"
  try restored.edit(left)
  _ = try await restored.save()
  var right = peer.value
  right.subject = "Second edit"
  try peer.edit(right)
  _ = try await peer.save()
  try await local.synchronize()
  try await other.synchronize()
  try await local.synchronize()
  let versions = try await local.list(profile: "default").map(\.draft)
  #expect(Set(versions.map(\.subject)) == ["First edit", "Second edit"])
  #expect(versions.first { $0.id == original.id } == left)
  #expect(peer.value.conflict == true && versions.contains(peer.value))
  #expect(try await other.list(profile: "default").map(\.draft) == versions)
  fixture.backend.offline = true
  let offline = DraftRepository(try restarted.drafts(account: account), automaticSync: false)
  let copy = try await offline.open(id: peer.value.id, profile: "default")
  #expect(try await copy.bytes(for: complete) == bytes)
  #expect(try await copy.save().draft == peer.value)
  fixture.backend.offline = false
  // An import belongs to its journal until Save. Closing without Save must
  // let the next file commit reclaim it without restarting the process.
  let abandoned = DraftAsset(name: "abandoned", type: "")
  var unfinished = copy.value
  unfinished.attachments = [complete, abandoned]
  try copy.edit(unfinished)
  try await copy.complete(abandoned, bytes: bytes)
  let unused = try #require(copy.value.attachments?.last?.digest)
  try await copy.close()
  let survivor = try await offline.open(id: original.id, profile: "default")
  let rival = try await offline.open(id: original.id, profile: "default")
  var changed = survivor.value
  changed.subject = "Still here"
  try survivor.edit(changed)
  _ = try await survivor.save()
  await #expect(throws: PrivateInboxError.attachmentMissing) {
    try await reopened.draftAssetBytes(owner: account.id, id: abandoned.id, digest: unused)
  }
  #expect(try await survivor.bytes(for: complete) == bytes)

  // The other window keeps the shared journal file through conflict Save.
  // Reopen before last-window cleanup, on both sides of the durable commit.
  var competing = rival.value
  competing.subject = "Competing offline save"
  try rival.edit(competing)
  try await rival.checkpoint()
  failing.withLock { $0 = "drafts.enc" }
  await #expect(throws: SessionFailure.unavailable) { try await rival.save() }
  let beforeSave = DraftRepository(try restarted.drafts(account: account), automaticSync: false)
  #expect(try await beforeSave.recovered(profile: "default") == [competing])
  let conflict = try await rival.save().draft
  #expect(conflict.conflict == true && conflict.id != original.id)
  let afterSave = DraftRepository(try restarted.drafts(account: account), automaticSync: false)
  #expect(try await afterSave.recovered(profile: "default").isEmpty)
  #expect(try await afterSave.list(profile: "default").contains { $0.draft == conflict })
  try await rival.close()

  changed.subject = "Recover after mailbox removal"
  try survivor.edit(changed)
  try await survivor.checkpoint()
  let registration = try reopened.saved()
  var removed = registration
  removed.connections = []
  try reopened.save(removed)
  await #expect(throws: SessionFailure.unavailable) { try await offline.list(profile: "default") }
  guard case .inbox(let retained) = MacRegistration(read: { try restarted.state() }) else {
    Issue.record("Removing the last mailbox hid local Drafts")
    return
  }
  #expect(retained.account == account && retained.mailboxes.isEmpty)
  let remaining = DraftRepository(try restarted.drafts(account: account), automaticSync: false)
  #expect(try await remaining.recovered(profile: "default") == [changed])
  #expect(try await remaining.list(profile: "work").isEmpty)

  // A concurrent projection change invalidates this handle but cannot mask
  // the server's revocation of this same account and device.
  fixture.backend.beforeList = { _, _ in
    try reopened.save(registration)
    throw RegistrationError.revoked
  }
  await #expect(throws: SessionFailure.revoked) { try await remaining.synchronize() }
  #expect(try reopened.load() == nil)
  #expect(throws: SessionFailure.unavailable) { _ = try restarted.drafts(account: account) }
  await #expect(throws: DraftFailure.stale) { try await survivor.bytes(for: complete) }
}

// A Draft sync's local read can hold the registration when the Outbox checks its sender.
@Test @MainActor func deliveryCheckWaitsForTheRegistrationAndRemovesARevokedDevice() async throws {
  let fixture = SyncFixture()
  defer { fixture.cleanup() }
  let (store, _, session) = fixture.device()
  let vault = SessionVault(store)
  let adapter = AppleSession(vault)
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  _ = try await session.authorize(.gmail)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  try store.markMailbox(connection.rawValue, access: "cached")
  let delivery = try #require(
    try adapter.drafts(account: signedIn.account) as? any DeliveryOperations)
  let mailbox = try #require(try delivery.sender(connection))
  fixture.backend.revoked.insert(try #require(try store.saved().product?.trustedDeviceId))

  try adapter.beginCommand()
  var finished = false
  let check = Task {
    defer { finished = true }
    try await delivery.verify(mailbox)
  }
  // Release the registration only once the check waits for it, or gave up.
  do {
    defer { adapter.endCommand() }
    try await waitUntil { !vault.gate.waiting.isEmpty || finished }
    #expect(!finished)
  }
  await #expect(throws: SessionFailure.revoked) { try await check.value }
  #expect(try store.load() == nil)
}

// Real encrypted document, device proof and credential renewal. Only Convex
// and Gmail are synthetic. Move the durable deadline into the past on disk.
@Test(arguments: [true, false]) @MainActor
func encryptedOutboxFencesExpiryAndRevocationDuringRenewal(cacheOnly: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.delivery.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(directory: folder, service: service, protectedDataAvailable: { true }))
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.gmail)
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let device = try #require(try store.saved().product?.trustedDeviceId)
  let access = try adapter.drafts(account: account)
  // An automatic sync could change the document or hold the gate while this test uses them.
  let repository = DraftRepository(access, automaticSync: false)
  let outbox = try repository.outbox()
  var draft = Draft(connection: connection, from: google.address, updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  let entry = try await outbox.admit(revision, profile: "default")
  #expect(try await repository.list(profile: "default").isEmpty)
  let snapshot = try await access.read()
  let text = try #require(snapshot.document)
  var fields = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  var rows = try #require(fields["outbox"] as? [[String: Any]])
  #expect(rows.first?["sendAt"] as? Double == entry.sendAt)
  rows[0]["sendAt"] = 1
  if cacheOnly {
    rows[0]["state"] = "unknown"
    rows[0]["claim"] = "held"
  }
  fields["outbox"] = rows
  _ = try await access.commit(
    String(decoding: JSONSerialization.data(withJSONObject: fields), as: UTF8.self),
    expected: snapshot.revision, keep: [], consuming: nil, closingEmpty: nil)

  store.session = nil
  store.deliveryAllowed = { true }
  google.gmailRequests = []
  let reopened = try DraftRepository(
    adapter.drafts(account: account), automaticSync: false
  ).outbox()
  if cacheOnly {
    try store.markMailbox(connection.rawValue, access: "cached")
    fixture.backend.revoked.insert(device)
    let refreshes = google.refreshes
    await reopened.resume()
    reopened.pause()
    #expect(google.refreshes == refreshes && google.gmailRequests.isEmpty)
    #expect(try store.load() == nil)
    return
  }
  google.beforeRefresh = { reopened.pause() }
  await reopened.resume()
  #expect(google.gmailRequests.isEmpty)
  let claims = try #require(fixture.backend.claims[account.id])
  let ring = try #require(store.loadVault(account.id)?.ring)
  let claim = try ring.identifier("draft-delivery", entry.id.rawValue)
  #expect(claims == [claim: device] && claim != entry.id.rawValue)
  #expect(try await reopened.list(profile: "default").first?.state == .queued)

  // Both provider waits must leave the registration gate available to
  // other Draft operations. A rate limit keeps the same entry for retry.
  var available = 0
  func checkGate() {
    do {
      try adapter.beginCommand()
      adapter.endCommand()
      available += 1
    } catch { Issue.record("Registration gate held during Gmail transport") }
  }
  google.beforeRefresh = { checkGate() }
  google.beforeGmail = {
    checkGate()
    #expect(GmailTransport.submissionAllowed?() == true)
  }
  google.gmailResponse = (429, Data())
  await reopened.resume()
  #expect(available == 2 && google.gmailRequests.count == 1)
  google.gmailRequests = []

  google.beforeRefresh = { fixture.backend.revoked.insert(device) }
  await reopened.resume()
  reopened.pause()
  #expect(google.gmailRequests.isEmpty)
  #expect(try store.load() == nil)
}

@Test @MainActor func quarantinedMailboxKeepsItsMessagesOutOfEveryProfile() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.drafts.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(directory: folder, service: service, protectedDataAvailable: { true }))
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  _ = try await session.authorize(.gmail)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  let address = google.address
  func open() throws -> DraftRepository {
    DraftRepository(try adapter.drafts(account: account), automaticSync: false)
  }
  let original = try open()
  var draft = Draft(connection: connection, from: address, updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let entry = try await original.outbox().admit(
    original.create(draft, profile: "default"), profile: "default")
  // A removed mailbox's Draft stays in the Default Profile.
  let removed = try #require(MailboxScope.Connection.ID(rawValue: "removed"))
  let kept = Draft(connection: removed, from: address, updatedAt: 1)
  _ = try await original.create(kept, profile: "default")

  // The mailbox moved to a Profile that this device cannot read yet.
  var saved = try store.saved()
  let registered = try #require(saved.connection(connection.rawValue))
  let owner: [String: Any] = [
    "profile": "work", "epoch": try #require(registered.epoch), "version": 1, "updatedAt": 1,
    "record": try store.publishedVault().ring.identifier("mailbox", registered.receipt.account),
  ]
  saved.profiles = try JSONSerialization.data(
    withJSONObject: ["profiles": [], "owners": [owner]])
  try store.save(saved)
  await #expect(throws: (any Error).self) { try await original.list(profile: "default") }
  let quarantined = try open()
  let outbox = try quarantined.outbox()
  for profile in ["default", "work"] {
    #expect(try await outbox.list(profile: profile).isEmpty)
  }
  #expect(try await quarantined.list(profile: "default").map(\.draft) == [kept])
  // The mailbox still syncs and sends for the Profile that it is assigned to.
  #expect(try adapter.assignedProfile(connection) == nil)
  for profile in ["default", "work"] {
    #expect(throws: MailboxFailure.invalidated) {
      try adapter.mailbox(account: account, connection: connection, profile: profile)
    }
  }
  let mailbox = try adapter.mailbox(account: account, connection: connection, profile: nil)
  #expect(mailbox.scope.profile == nil && mailbox.assignment == "work")
  let empty = try await mailbox.read().revision
  _ = try await mailbox.commit(document: "{}", expectedRevision: empty)
  let access = try #require(adapter.drafts(account: account) as? any DeliveryOperations)
  #expect(try access.assignment(connection) == "work")
  let aliases = """
    {"sendAs":[{"sendAsEmail":"\(address)","isPrimary":true},
      {"sendAsEmail":"me@work.example","verificationStatus":"accepted"}]}
    """
  google.gmailResponse = (200, Data(aliases.utf8))
  let sender = try #require(try access.sender(connection))
  #expect(try await access.aliases(sender) == ["me@work.example"])
  #expect(try adapter.defaultSenders(account: account).isEmpty)
  let runtime = RefreshCoordinator(
    outbox: outbox,
    workers: [MailboxWorker(mailbox: mailbox, profile: mailbox.assignment, quarantined: true)],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  #expect(runtime.matches(account: account, scopes: [mailbox.scope]))
  #expect(runtime.reusable.count == 1)

  // Another assignment leaves the scope equal, but its worker's access ended with the runtime's.
  var moved = owner
  moved["profile"] = "home"
  saved.profiles = try JSONSerialization.data(
    withJSONObject: ["profiles": [], "owners": [moved]])
  try store.save(saved)
  let reassigned = try adapter.mailbox(account: account, connection: connection, profile: nil)
  #expect(reassigned.scope == mailbox.scope && reassigned.assignment == "home")
  #expect(!runtime.matches(account: account, scopes: [reassigned.scope]))
  #expect(runtime.reusable.isEmpty)

  saved.profiles = try JSONSerialization.data(withJSONObject: [
    "profiles": [["id": "work", "name": "Work", "version": 1, "updatedAt": 1]], "owners": [owner],
  ])
  try store.save(saved)
  let readable = try open()
  #expect(try await readable.outbox().list(profile: "work") == [entry])
  #expect(try adapter.assignedProfile(connection) == "work")
  await #expect(throws: MailboxFailure.invalidated) { try await mailbox.read() }
  let returned = try adapter.mailbox(account: account, connection: connection, profile: "work")
  #expect(try await returned.read().document == "{}")
  #expect(try await readable.list(profile: "default").map(\.draft) == [kept])
  // An unreadable registration fails instead of hiding the mailbox.
  saved.profiles = Data("{".utf8)
  try store.save(saved)
  #expect(throws: (any Error).self) { try adapter.assignedProfile(connection) }
}
