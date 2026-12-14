import AppleAdapters
import Foundation
import MailDomain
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
    let store = google.store(keys: keys, mailCache: cache, deviceRevoked: { _ in false })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let id = MailboxConnection.id(subject: google.subject)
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
    #expect(opened.revision == 1)
    #expect(try await adapter.commit(document: "{}", expectedRevision: opened.revision) == 2)
    let legacy = try await store.openMailbox(id)
    #expect(legacy["document"] as? String == "{}")
    #expect(legacy["revision"] as? Int == 2)

    let ciphertext = try Data(contentsOf: file)
    await #expect(throws: MailboxFailure.conflict) {
      try await adapter.commit(document: document, expectedRevision: 1)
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
      try await adapter.commit(document: document, expectedRevision: 2)
    }
    await #expect(throws: PrivateInboxError.locked) { _ = try await store.openMailbox(id) }
    await #expect(throws: PrivateInboxError.locked) {
      _ = try await store.commitMailbox(
        connection: id, address: google.address, expectedRevision: 2, document: document,
        generation: generation)
    }
    available.withLock { $0 = true }
    #expect(try Data(contentsOf: file) == ciphertext)

    let message = GmailMessageID(scope: adapter.scope, id: "101")
    store.verifiedMailboxes.remove(id)
    store.cacheOnlyMailboxes.insert(id)
    #expect(try await adapter.read().cacheOnly)
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.commit(document: document, expectedRevision: 2)
    }
    await #expect(throws: MailboxFailure.unavailable) { try await adapter.request(.archive(message)) }
    store.cacheOnlyMailboxes.remove(id)
    store.verifiedMailboxes.insert(id)

    _ = try await adapter.request(.inbox(pageToken: "a+b"))
    #expect(google.gmailRequests.last?.absoluteString.hasSuffix("labelIds=INBOX&maxResults=50&pageToken=a%2Bb") == true)
    _ = try await adapter.request(.metadata(message))
    #expect(google.gmailRequests.last?.absoluteString.hasSuffix("/messages/101?format=metadata") == true)
    let reply = try await adapter.request(.archive(message))
    #expect(reply.status == 200)
    #expect(google.gmailRequests.last?.path.hasSuffix("/messages/101/modify") == true)
    let body = try #require(google.gmailBodies.last ?? nil)
    #expect(try JSONDecoder().decode([String: [String]].self, from: body) == [
      "addLabelIds": [], "removeLabelIds": ["INBOX"],
    ])
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.request(.metadata(GmailMessageID(scope: adapter.scope, id: "101/attachments/a")))
    }
    // A provider subject can change while the address stays the same. Even the current
    // revision cannot authorize replacing that other owner's encrypted record.
    _ = try cache.commitMailbox(
      connection: id, address: google.address, subject: "another-subject", expectedRevision: 2,
      document: document)
    let foreign = try Data(contentsOf: file)
    #expect(try await store.openMailbox(id)["document"] is NSNull)
    await #expect(throws: MailboxFailure.invalidated) { try await adapter.read() }
    await #expect(throws: MailboxFailure.invalidated) {
      try await adapter.commit(document: "{}", expectedRevision: 3)
    }
    #expect(try Data(contentsOf: file) == foreign)

    try database.remove("encryption-key")
    await #expect(throws: MailboxFailure.unavailable) { try await adapter.read() }
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.commit(document: document, expectedRevision: 3)
    }
    await #expect(throws: PrivateInboxError.unavailable) { _ = try await store.openMailbox(id) }
    #expect(try database.read("encryption-key") == nil)
    #expect(try Data(contentsOf: file) == foreign)
    store.mailboxGenerations[id] = UUID()
    await #expect(throws: MailboxFailure.invalidated) { try await adapter.request(.archive(message)) }
    #expect(google.gmailRequests.count == 3)
  }
}
