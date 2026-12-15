import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import Synchronization
import Testing

@testable import PrivateInbox

extension PrivateInboxTests {
  @Test @MainActor func swiftAndBridgeShareOneEncryptedMailbox() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    let database = DeviceKeychain(service: service + ".database")
    defer {
      try? keys.remove("registration")
      try? database.remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let available = Mutex(true)
    let cache = PrivateInboxStore(
      directory: directory, service: service, protectedDataAvailable: { available.withLock { $0 } })
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    var revoked = false
    let store = google.store(keys: keys, mailCache: cache, deviceRevoked: { _ in revoked })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let subject = google.subject
    let id = MailboxConnection.id(subject: subject)
    let gate = RegistrationOperationGate()
    let account = try store.mailboxAccount(id).productAccountId
    let access = try GmailMailboxAccess(store: store, gate: gate, account: account, connection: id)
    let adapter = AppleMailbox(access)
    let generation = store.generation(google.subject)
    let document = #"{"messages":[{"id":"101","subject":"Private pilot fixture"}]}"#
    try await store.prepareMailbox(id)
    _ = try await store.commitMailbox(
      connection: id, address: google.address, expectedRevision: 0, document: document,
      generation: generation)
    let file = directory.appendingPathComponent("mailboxes/\(id)/mailbox.enc")
    #expect(try Data(contentsOf: file).range(of: Data("Private pilot fixture".utf8)) == nil)
    let opened = try await adapter.read()
    #expect(opened.document == document)
    #expect(opened.revision.number == 1)
    google.subject = "second-mailbox"
    _ = try await store.authorizeGmail(chooseAccount: true)
    let otherID = MailboxConnection.id(subject: google.subject)
    let other = AppleMailbox(try GmailMailboxAccess(
      store: store, gate: gate, account: account, connection: otherID))
    let empty = try await other.read()
    let otherRevision = try await other.commit(document: "{}", expectedRevision: empty.revision)
    #expect(otherRevision.number == opened.revision.number)
    let otherFile = directory.appendingPathComponent("mailboxes/\(otherID)/mailbox.enc")
    let before = try Data(contentsOf: file)
    let otherBefore = try Data(contentsOf: otherFile)
    await #expect(throws: MailboxFailure.invalidated) {
      try await other.commit(document: document, expectedRevision: opened.revision)
    }
    #expect(try Data(contentsOf: file) == before)
    #expect(try Data(contentsOf: otherFile) == otherBefore)
    let committed = try await adapter.commit(
      document: "{}", expectedRevision: opened.revision, segments: ["page1": document], keep: ["page1"])
    let segment = try await store.openMailboxSegment(connection: id, name: "page1", generation: generation)
    #expect(segment["document"] as? String == document)
    #expect(try await adapter.segment("page1") == document)
    let encrypted = file.deletingLastPathComponent().appendingPathComponent("history/page1.enc")
    #expect(try Data(contentsOf: encrypted).range(of: Data("Private pilot fixture".utf8)) == nil)
    #expect(committed.number == 2)
    let legacy = try await store.openMailbox(id)
    #expect(legacy["document"] as? String == "{}")
    #expect(legacy["revision"] as? Int == 2)

    let ciphertext = try Data(contentsOf: file)
    await #expect(throws: MailboxFailure.conflict) {
      try await adapter.commit(document: document, expectedRevision: opened.revision)
    }
    await #expect(throws: PrivateInboxError.conflict) {
      _ = try await store.commitMailbox(
        connection: id, address: google.address, expectedRevision: 1, document: document,
        generation: generation)
    }
    #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try GmailMailboxAccess(store: store, gate: gate, account: "wrong", connection: id)
    }
    available.withLock { $0 = false }
    await #expect(throws: MailboxFailure.locked) { try await adapter.read() }
    await #expect(throws: MailboxFailure.locked) {
      try await adapter.commit(document: document, expectedRevision: committed)
    }
    await #expect(throws: PrivateInboxError.locked) { _ = try await store.openMailbox(id) }
    await #expect(throws: PrivateInboxError.locked) {
      _ = try await store.commitMailbox(
        connection: id, address: google.address, expectedRevision: 2, document: document,
        generation: generation)
    }
    available.withLock { $0 = true }
    #expect(try Data(contentsOf: file) == ciphertext)

    let message = GmailMessageID(scope: adapter.scope, id: "101", threadId: "2")
    store.verifiedMailboxes.remove(id)
    store.cacheOnlyMailboxes.insert(id)
    #expect(try await adapter.read().cacheOnly)
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.commit(document: document, expectedRevision: committed)
    }
    await #expect(throws: MailboxFailure.unavailable) { try await adapter.request(.modify(message, add: [], remove: ["INBOX"])) }
    store.cacheOnlyMailboxes.remove(id)
    store.verifiedMailboxes.insert(id)

    _ = try await adapter.request(.list(label: "INBOX", pageToken: "a+b"))
    #expect(google.gmailRequests.last?.absoluteString.hasSuffix("labelIds=INBOX&maxResults=50&pageToken=a%2Bb") == true)
    _ = try await adapter.request(.metadata(message))
    #expect(google.gmailRequests.last?.absoluteString.contains("/messages/101?format=metadata&metadataHeaders=From") == true)
    _ = try await adapter.request(.history(after: "123"))
    #expect(google.gmailRequests.last?.absoluteString.hasSuffix("/history?startHistoryId=123&maxResults=100") == true)
    _ = try await adapter.request(.list(label: nil, pageToken: "a+b"))
    #expect(google.gmailRequests.last?.absoluteString.hasSuffix("/messages?maxResults=100&pageToken=a%2Bb") == true)
    google.gmailResponse = (200, Data(#"{"emailAddress":"wrong@example.test","historyId":"9"}"#.utf8))
    await #expect(throws: MailboxFailure.invalidated) { try await adapter.request(.profile) }
    google.gmailResponse = (200, Data(#"{"historyId":"7"}"#.utf8))
    let reply = try await adapter.request(.modify(message, add: [], remove: ["INBOX"]))
    #expect(reply.status == 200)
    #expect(google.gmailRequests.last?.path.hasSuffix("/messages/101/modify") == true)
    let body = try #require(google.gmailBodies.last ?? nil)
    #expect(try JSONDecoder().decode([String: [String]].self, from: body) == [
      "addLabelIds": [], "removeLabelIds": ["INBOX"],
    ])
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.request(.metadata(GmailMessageID(scope: adapter.scope, id: "101/attachments/a", threadId: "2")))
    }
    _ = try await adapter.request(.modify(message, add: ["INBOX"], remove: []))
    let undoBody = try #require(google.gmailBodies.last ?? nil)
    #expect(try JSONDecoder().decode([String: [String]].self, from: undoBody) == [
      "addLabelIds": ["INBOX"], "removeLabelIds": [],
    ])
    // A provider subject can change while the address stays the same. Even the current
    // revision cannot authorize replacing that other owner's encrypted record.
    _ = try cache.commitMailbox(
      connection: id, address: google.address, subject: "another-subject", expectedRevision: 2,
      document: document)
    let foreign = try Data(contentsOf: file)
    let replaced = try await store.openMailbox(id)
    #expect(replaced["document"] is NSNull)
    let current = MailboxRevision(scope: adapter.scope, number: try #require(replaced["revision"] as? Int))
    await #expect(throws: MailboxFailure.invalidated) { try await adapter.read() }
    await #expect(throws: MailboxFailure.invalidated) {
      try await adapter.commit(document: "{}", expectedRevision: current)
    }
    #expect(try Data(contentsOf: file) == foreign)

    try database.remove("encryption-key")
    await #expect(throws: MailboxFailure.unavailable) { try await adapter.read() }
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.commit(document: document, expectedRevision: current)
    }
    await #expect(throws: PrivateInboxError.unavailable) { _ = try await store.openMailbox(id) }
    #expect(try database.read("encryption-key") == nil)
    #expect(try Data(contentsOf: file) == foreign)
    google.subject = subject
    _ = try await store.authorizeGmail(connection: id)
    let replacement = AppleMailbox(try GmailMailboxAccess(
      store: store, gate: gate, account: account, connection: id))
    try store.markMailbox(id, access: "authorization")
    await #expect(throws: MailboxFailure.invalidated) { try await adapter.request(.modify(message, add: [], remove: ["INBOX"])) }
    await #expect(throws: MailboxFailure.authorizationRequired) { try await replacement.read() }
    google.refreshFailure = RegistrationError.gmailUnavailable
    await #expect(throws: MailboxFailure.authorizationRequired) {
      try await other.request(.list(label: "INBOX", pageToken: nil))
    }
    google.refreshFailure = nil
    revoked = true
    await #expect(throws: MailboxFailure.deviceRevoked) { try await other.read() }
    #expect(try store.load() == nil)
    #expect(google.gmailRequests.count == 7)
  }

  @Test @MainActor func offlineArchiveReopensTheEncryptedQueue() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    defer {
      try? keys.remove("registration")
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let cache = PrivateInboxStore(directory: directory, service: service)
    let store = google.store(keys: keys, mailCache: cache, deviceRevoked: { _ in false })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let id = MailboxConnection.id(subject: google.subject)
    let account = try store.mailboxAccount(id).productAccountId
    let gate = RegistrationOperationGate()
    func adapter() throws -> AppleMailbox {
      AppleMailbox(try GmailMailboxAccess(store: store, gate: gate, account: account, connection: id))
    }
    let first = try adapter()
    let document = """
      {"version":1,"checkpoint":{"kind":"current","historyId":"1"},"messages":[
        {"id":"101","threadId":"2","sender":"","address":"","subject":"Encrypted test","preview":"",
        "receivedAt":"2026-12-14T10:00:00.000Z","unread":false,"labels":["INBOX"]}]}
      """
    _ = try await first.commit(document: document, expectedRevision: first.read().revision)
    let worker = MailboxWorker(mailbox: first, profile: "default")
    let window = try await worker.open(profile: "default")
    var snapshots = window.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first)
    _ = try await worker.archive(row, in: window)
    await worker.close(window)
    google.gmailFailure = RegistrationError.unavailable
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    let file = directory.appendingPathComponent("mailboxes/\(id)/mailbox.enc")
    #expect(try Data(contentsOf: file).range(of: Data("Encrypted test".utf8)) == nil)

    google.gmailFailure = nil
    google.gmailResponse = (200, Data(#"{"id":"101","threadId":"2","labelIds":["INBOX"]}"#.utf8))
    google.beforeGmail = {
      google.beforeGmail = {
        google.gmailResponse = (200, Data(#"{"id":"101","threadId":"2","labelIds":[]}"#.utf8))
      }
    }
    let reopened = MailboxWorker(mailbox: try adapter(), profile: "default")
    try await reopened.reconnect()
    try await reopened.reconnect()
    #expect(google.gmailBodies.compactMap { $0 }.count == 1)
    let saved = try await first.read()
    #expect(saved.revision.number == 4)
    let inbox = try await reopened.open(profile: "default")
    var results = inbox.snapshots.makeAsyncIterator()
    let result = try #require(await results.next())
    #expect(result.pending == 0 && result.rows.isEmpty)
  }
}
