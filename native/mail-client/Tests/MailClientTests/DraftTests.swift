import Foundation
import MailDomain
import MailEngine
import Testing

// Exercise the maintained v1 document through the editor and a shared revision.
// The hosted suite covers the real registration, Keychain and encrypted storage.
@MainActor private final class DraftFixture: DraftOperations {
  var revision = 4
  var document: String?
  var recovery = [String: String]()
  var cloud = [String: DraftRecordValue]()
  var loseReply = false
  var stale = false
  var retained: [String] = []

  func profile(_ connection: String) throws -> String { "personal" }
  func read() async throws -> (revision: Int, document: String?) { (revision, document) }
  func commit(_ document: String, expected: Int, keep: [String]) async throws -> Int {
    guard revision == expected else { throw DraftFailure.stale }
    if stale {
      stale = false
      revision += 1
      self.document = self.document?.replacingOccurrences(of: "waiting", with: "queued")
      throw DraftFailure.stale
    }
    self.document = document
    retained = keep
    revision += 1
    return revision
  }

  func recoveries() async throws -> [DraftJournal] { recovery.map { ($0.key, $0.value) } }
  func journal(id: String, document: String?, assets: [String]) async throws { recovery[id] = document }
  func pull(known: [String]) async throws -> (records: [DraftRecordValue], unreadable: [String]) {
    (Array(cloud.values), [])
  }
  func push(id: String, version: Int, draft: String?, expected: Double?) async throws -> Double? {
    guard cloud[id]?.updatedAt == expected else { return nil }
    cloud[id] = (id, version, Double(version), draft)
    if loseReply {
      loseReply = false
      throw DraftFailure.unavailable
    }
    return Double(version)
  }
  func upload(id: String, digest: String, size: Int) async throws { throw DraftFailure.missingAsset }
  func download(id: String, digest: String, size: Int) async throws -> Data { throw DraftFailure.missingAsset }
  func bytes(id: String, digest: String) async throws -> Data { throw DraftFailure.missingAsset }
  func store(id: String, bytes: Data) async throws -> String { throw DraftFailure.unavailable }
}

@Test @MainActor func semanticSaveRebasesOverDeliveryAndPreservesCompetingEditors() async throws {
  let vault = DraftFixture()
  let header = #""connection":"one","from":"a@example.org","to":[],"cc":[],"bcc":[],"subject":"Test","updatedAt":1"#
  let paragraph = #"{"kind":"paragraph","spans":[{"text":"é","marks":["bold"],"link":"https://example.org","font":"Arial, sans-serif"}]}"#
  let image = #"{"id":"inline01","name":"pic","type":"image/png","state":"importing"}"#
  let file = #"{"id":"outbox01","name":"file","type":"","state":"complete","size":1,"digest":"\#(String(repeating: "a", count: 64))"}"#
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
  #expect(vault.document?.contains("queued") == true && vault.retained.contains("outbox01"))
  var stale = second.value
  stale.subject = "other"
  try second.edit(stale)
  let copy = try await second.save()
  #expect(copy.draft.conflict == true && copy.draft.id != "one")
  try await second.close(discard: true)
  try await first.close()
  let reopened = DraftRepository(vault)
  #expect(try await reopened.list(profile: "personal").map(\.draft) == [edit])
  #expect(vault.recovery.isEmpty)
  vault.document = vault.document?.replacingOccurrences(of: "https:", with: "javascript:")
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
