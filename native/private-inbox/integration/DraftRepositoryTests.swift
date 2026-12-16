import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import Synchronization
import Testing

@testable import PrivateInbox

// Separate registrations, Keychains and encrypted stores. Only the identity
// provider and the server behind the signed-in Convex operations are synthetic.
@Test @MainActor func draftsSurviveInterruptionAndCompetingDevices() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
      directory: folder.appendingPathComponent(device), service: service + device,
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
  let repository = DraftRepository(try adapter.drafts(account: account))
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
  await #expect(throws: SessionFailure.unavailable) { try await editor.complete(asset, bytes: bytes) }
  let interrupted = DraftRepository(try adapter.drafts(account: account))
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
  let other = DraftRepository(try remoteAdapter.drafts(account: account))
  try await other.synchronize()
  #expect(try await other.list(profile: "default").first?.draft == original)
  #expect(try await other.recovered(profile: "default").isEmpty)

  // Relaunch with no live session. Neither the old bridge nor the second device
  // has seen the authored edit, and its asset survived the sync-only file commit.
  let (reopened, restarted, restart) = fixture.device(reopening: store, cache: cache("first"))
  let local = DraftRepository(try restarted.drafts(account: account))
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
  let offline = DraftRepository(try restarted.drafts(account: account))
  let copy = try await offline.open(id: peer.value.id, profile: "default")
  #expect(try await copy.bytes(for: complete) == bytes)
  #expect(try await copy.save().draft == peer.value)
  fixture.backend.offline = false
  let device = try #require(reopened.saved().product?.trustedDeviceId)
  fixture.backend.revoked.insert(device)
  await #expect(throws: SessionFailure.revoked) { try await offline.synchronize() }
  await #expect(throws: (any Error).self) { try await copy.bytes(for: complete) }
}
