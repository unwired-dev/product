import Foundation
import MailDomain
import MailEngine
import MailScenarios
import Testing

@MainActor final class TemplateFixture: TemplateOperations, TemplateAccess {
  var owner = "account"
  var document: String?
  var revision = 0
  var records = [String: CollectionRecord]()
  var beforeCommit: (() throws -> Void)?
  var loseReply = false
  var unreadable: [String] = []

  var store: TemplateStore {
    let scope = MailboxScope(account: "account", connection: "mail", epoch: nil, generation: "one")
    return TemplateStore(self, account: scope.account)
  }

  func templateAccess(account: String, profile: String) throws -> any TemplateAccess {
    guard account == owner, ["home", "work"].contains(profile) else { throw SyncFailure.changed }
    return self
  }

  func read() -> (revision: Int, document: String?) { (revision, document) }

  func commit(_ document: String, expected: Int) throws {
    try beforeCommit?()
    guard revision == expected else { throw SyncFailure.changed }
    revision += 1
    self.document = document
  }

  func pull(known: [String]) -> TemplatePull {
    (records.values.filter { !unreadable.contains($0.id) }, unreadable)
  }

  func push(id: String, version: Int, content: String, expected: Double?) throws -> Double? {
    guard records[id]?.updatedAt == expected else { return nil }
    let at = (expected ?? 0) + 1
    records[id] = (id, version, at, content)
    if loseReply {
      loseReply = false
      throw DraftFailure.unavailable
    }
    return at
  }
}

@MainActor struct TemplateStoreTests {
  private func template(_ subject: String) throws -> Draft.Template {
    try Draft.Template(id: "intro", name: "Intro", subject: subject, body: Draft.paragraphs("Hi"))
  }

  @Test func preservesRecipientsAndRejectsStaleOrForeignEdits() async throws {
    let vault = TemplateFixture()
    vault.document = """
      {"templates":[{"id":"intro","name":"Intro","profile":"work","subject":"Hello",
        "body":[{"kind":"paragraph","spans":[{"text":"Hi"}]}],
        "to":[{"name":"Sam","address":"sam@example.org"}],"cc":[{"address":"cc@example.org"}],
        "bcc":[{"address":"private@example.org"}]}]}
      """
    let store = vault.store
    let original = try #require(try await store.templates(profile: "work").first)
    #expect(original.pending)
    #expect(try await store.templates(profile: "home").isEmpty)
    let edit = try template("Edited")
    await #expect(throws: SyncFailure.changed) {
      try await store.save(edit, profile: "home", replacing: nil)
    }
    vault.document = vault.document?.replacing("private@", with: "changed@")
    await #expect(throws: SyncFailure.changed) {
      try await store.save(edit, profile: "work", replacing: original)
    }
    let latest = try #require(try await store.templates(profile: "work").first)
    try await store.save(edit, profile: "work", replacing: latest)
    try await store.synchronize(profile: "home")
    #expect(vault.records.isEmpty)
    try await store.synchronize(profile: "work")
    let content = try #require(vault.records["intro"]?.content)
    let payload = try #require(
      try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
    let item = try #require(payload["template"] as? [String: Any])
    #expect(item["to"] as? [[String: String]] == [["name": "Sam", "address": "sam@example.org"]])
    #expect(item["cc"] as? [[String: String]] == [["address": "cc@example.org"]])
    #expect(item["bcc"] as? [[String: String]] == [["address": "changed@example.org"]])
    #expect(item["subject"] as? String == "Edited")
    #expect(item["pending"] == nil)
    vault.records["intro"] = ("intro", 2, 2, #"{"template":null,"write":"peer-delete"}"#)
    try await store.synchronize(profile: "work")
    #expect(try await store.templates(profile: "work").isEmpty)
    let copy = try Draft.Template(id: "copy", name: "Intro", subject: "Edited", body: edit.body)
    await #expect(throws: SyncFailure.changed) {
      try await store.save(copy, profile: "home", replacing: nil, recovering: latest)
    }
    try await store.save(copy, profile: "work", replacing: nil, recovering: latest)
    try await store.synchronize(profile: "work")
    let recovered = try #require(vault.records["copy"]?.content)
    for address in ["sam@example.org", "cc@example.org", "changed@example.org"] {
      #expect(recovered.contains(address))
    }
    vault.owner = "other"
    await #expect(throws: SyncFailure.changed) { try await store.templates(profile: "work") }
    await #expect(throws: SyncFailure.changed) { try await store.synchronize(profile: "work") }
  }

  @Test func preservesCompetingEditAndPublishesConflictCopy() async throws {
    let mac = TemplateFixture()
    let phone = TemplateFixture()
    try await mac.store.save(template("Mac"), profile: "work", replacing: nil)
    try await mac.store.synchronize(profile: "work")
    try await phone.store.save(template("Phone"), profile: "work", replacing: nil)
    phone.records = mac.records
    try await phone.store.synchronize(profile: "work")
    let values = try await phone.store.templates(profile: "work")
    #expect(values.map(\.subject) == ["Mac", "Phone"])
    #expect(values.map(\.conflict) == [false, true])
    #expect(values.allSatisfy { !$0.pending })
    mac.records = phone.records
    try await mac.store.synchronize(profile: "work")
    #expect(try await mac.store.templates(profile: "work") == values)
  }

  @Test func foreignOrMalformedRecordCannotOverwriteOrPublishPendingEdit() async throws {
    let vault = TemplateFixture()
    try await vault.store.save(template("Work"), profile: "work", replacing: nil)
    let remote = """
      {"write":"peer","template":{"id":"intro","name":"Intro","profile":"home",
      "subject":"Home","body":[{"kind":"paragraph","spans":[]}]}}
      """
    for content in [remote, #"{"write":"missing-template"}"#] {
      vault.records["intro"] = ("intro", 1, 1, content)
      try await vault.store.synchronize(profile: "work")
      try await vault.store.synchronize(profile: "home")
      #expect(vault.records["intro"]?.content == content)
      #expect(try await vault.store.templates(profile: "home").isEmpty)
      let stored = try await vault.store.templates(profile: "work")
      #expect(stored.map(\.subject) == ["Work"])
      #expect(stored.first?.pending == true)
    }
  }

  @Test func lostReplyDoesNotForkLaterEditAndUnreadableRecordsWait() async throws {
    let vault = TemplateFixture()
    try await vault.store.save(template("First"), profile: "work", replacing: nil)
    vault.loseReply = true
    await #expect(throws: DraftFailure.unavailable) {
      try await vault.store.synchronize(profile: "work")
    }
    let first = try #require(try await vault.store.templates(profile: "work").first)
    try await vault.store.save(template("Second"), profile: "work", replacing: first)
    vault.unreadable = ["intro"]
    try await vault.store.synchronize(profile: "work")
    #expect(vault.records["intro"]?.version == 1)
    vault.unreadable = []
    try await vault.store.synchronize(profile: "work")
    #expect(vault.records["intro"]?.version == 2)
    let values = try await vault.store.templates(profile: "work")
    #expect(values.map(\.subject) == ["Second"])
    #expect(values.first?.pending == false)
    vault.records["intro"] = ("intro", 3, 3, #"{"template":null,"write":"removed"}"#)
    try await vault.store.synchronize(profile: "work")
    #expect(try await vault.store.templates(profile: "work").isEmpty)
    await #expect(throws: SyncFailure.changed) {
      try await vault.store.save(template("Revive"), profile: "work", replacing: values.first)
    }
  }
}
