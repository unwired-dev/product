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

@Test @MainActor func encryptedGraphMailboxAndInterruptedSend() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let service = "dev.unwired.graph.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let microsoft = SyntheticMicrosoftMailProvider()
  microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read"]
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(directory: folder, service: service, protectedDataAvailable: { true }),
    microsoft: microsoft)
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.microsoft)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let mailbox = try adapter.mailbox(account: account, connection: connection, profile: "default")
  #expect(mailbox.isMicrosoft)
  await #expect(throws: MailboxFailure.invalidated) { try await mailbox.request(.profile) }
  let root = "https://graph.microsoft.com/v1.0/me/"
  let link = root + "mailFolders/inbox/messages/delta?$deltatoken=private"
  var submissions = 0, checks = 0, bodyReads = 0
  var messageID: String?
  microsoft.graphReply = { method, url, bytes in
    let body: String
    switch url.path {
    case "/v1.0/me/mailFolders": body = #"{"value":[]}"#
    case "/v1.0/me/mailFolders/inbox/messages":
      body = #"{"value":[{"id":"Msg-1=","subject":"Private trip","receivedDateTime":"2026-12-01T00:00:00Z"}]}"#
    case "/v1.0/me/mailFolders/inbox/messages/delta":
      body = #"{"value":[],"@odata.deltaLink":"\#(link)"}"#
    case "/v1.0/me/messages/Msg-1=":
      bodyReads += 1
      if bodyReads > 1 { return (403, Data()) }
      body = #"{"id":"Msg-1=","body":{"contentType":"text","content":"Private itinerary"}}"#
    case "/v1.0/me/sendMail":
      submissions += 1
      #expect(GmailTransport.submissionAllowed?() == true)
      #expect(method == "POST")
      let data = try #require(bytes.flatMap { Data(base64Encoded: $0) })
      messageID = String(decoding: data, as: UTF8.self).firstMatch(of: #/Message-ID: (<[^>]+>)/#).map { String($0.1) }
      throw URLError(.networkConnectionLost)
    case "/v1.0/me/mailFolders/sentitems/messages":
      checks += 1
      let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "$filter" }
      let expected = try #require(messageID)
      #expect(filter?.value == "internetMessageId eq '\(expected)'")
      body = checks == 1 ? #"{"value":[]}"# : #"{"value":[{"id":"Sent-1="}]}"#
    default:
      guard url.path.hasPrefix("/v1.0/me/mailFolders/") else { throw RegistrationError.unavailable }
      body = #"{"id":"Folder-\#(url.lastPathComponent)"}"#
    }
    return (200, Data(body.utf8))
  }
  let worker = MailboxWorker(mailbox: mailbox, profile: "default")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "default")
  var stream = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await stream.next()?.rows.first)
  #expect(try await worker.reader(row, in: inbox).plainText == "Private itinerary")
  let reopened = MailboxWorker(mailbox: mailbox, profile: "default")
  let window = try await reopened.open(profile: "default")
  var updates = window.snapshots.makeAsyncIterator()
  let cached = try #require(await updates.next()?.rows.first)
  #expect(try await reopened.reader(cached, in: window).plainText == "Private itinerary")
  #expect(bodyReads == 1)
  let encrypted = try Data(contentsOf: folder.appendingPathComponent("mailboxes/\(connection)/mailbox.enc"))
  #expect(encrypted.range(of: Data("Private trip".utf8)) == nil && encrypted.range(of: Data(link.utf8)) == nil)
  let stored = try await mailbox.read()
  #expect(try await store.openMailbox(connection)["document"] as? String == stored.document)

  let access = try adapter.drafts(account: account)
  let repository = DraftRepository(access)
  let outbox = try repository.outbox()
  var draft = Draft(connection: connection, from: microsoft.address, updatedAt: 1)
  draft.to = try JSONDecoder().decode([Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  _ = try await outbox.admit(revision, profile: "default")
  let saved = try await access.read()
  let text = try #require(saved.document)
  var fields = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  var rows = try #require(fields["outbox"] as? [[String: Any]])
  rows[0]["sendAt"] = 1
  fields["outbox"] = rows
  _ = try await access.commit(String(decoding: JSONSerialization.data(withJSONObject: fields), as: UTF8.self),
    expected: saved.revision, keep: [], consuming: nil, closingEmpty: nil)
  store.deliveryAllowed = { true }
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: "default").first?.state == .unknown)
  let restarted = try DraftRepository(adapter.drafts(account: account)).outbox()
  await restarted.resume()
  restarted.pause()
  #expect(try await restarted.list(profile: "default").isEmpty)
  #expect(submissions == 1 && checks == 2)
}

@Test @MainActor func encryptedIMAPRepairAndSMTPFiling() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let imap = ControlledImap()
  imap.sentFolder = true
  let smtp = ControlledSmtp()
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(directory: folder, service: service, protectedDataAvailable: { true }),
    imap: imap, smtp: smtp)
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  func connect(_ password: String) async throws -> String {
    let reply = try await store.connectImap(address: "alex@example.invalid",
      account: ImapAccount(host: "imap.example.invalid", port: 993, username: "alex"), password: password,
      smtp: SmtpAccount(host: "smtp.example.invalid", port: 465, startTLS: false, username: "alex"), smtpPassword: nil)
    return try #require(reply["connection"] as? String)
  }
  let connection = try await connect("original")
  let stale = try adapter.mailbox(account: account, connection: connection, profile: "default")
  imap.failure = .authentication
  await #expect(throws: MailboxFailure.authorizationRequired) {
    try await stale.imap(.open, session: "")
  }
  imap.failure = nil
  try await adapter.repairIMAP(account: account, connection: connection, profile: "default", password: "replacement")
  await #expect(throws: MailboxFailure.invalidated) { try await stale.read() }
  let mailbox = try adapter.mailbox(account: account, connection: connection, profile: "default")
  let worker = MailboxWorker(mailbox: mailbox, profile: "default")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "default")
  var stream = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await stream.next()?.rows.first)
  #expect(row.message.id == "7.11.INBOX")
  let reader = try await worker.presentation(row, in: inbox) { AppleRemoteImages() }
  #expect(reader.body.plainText.contains("Body"))
  await reader.close()
  #expect(imap.requests().last?.1 == "replacement")
  let encrypted = try Data(contentsOf: folder.appendingPathComponent("mailboxes/\(connection)/mailbox.enc"))
  #expect(encrypted.range(of: Data("Synthetic Sender".utf8)) == nil)
  let access = try adapter.drafts(account: account)
  let repository = DraftRepository(access)
  let outbox = try repository.outbox()
  var draft = Draft(connection: connection, from: "alex@example.invalid", updatedAt: 1)
  draft.to = try JSONDecoder().decode([Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  draft.bcc = try JSONDecoder().decode([Draft.Recipient].self, from: Data(#"[{"address":"hidden@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  _ = try await outbox.admit(revision, profile: "default")
  let saved = try await access.read()
  let text = try #require(saved.document)
  var fields = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  var rows = try #require(fields["outbox"] as? [[String: Any]])
  rows[0]["sendAt"] = 1
  fields["outbox"] = rows
  _ = try await access.commit(String(decoding: JSONSerialization.data(withJSONObject: fields), as: UTF8.self),
    expected: saved.revision, keep: [], consuming: nil, closingEmpty: nil)
  store.deliveryAllowed = { true }
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: "default").isEmpty)
  let submission = try #require(smtp.submissions().first)
  #expect(submission.from == "alex@example.invalid")
  #expect(submission.to == ["to@example.invalid", "hidden@example.invalid"])
  #expect(submission.message.range(of: Data("hidden@example.invalid".utf8)) == nil)
  let filed = try #require(imap.sessions().last?.appended().first)
  #expect(filed.range(of: Data("Bcc: hidden@example.invalid".utf8)) != nil)

  // The server answers after a remote Profile reassignment invalidates this handle.
  let savedProfiles = try store.saved().profiles
  imap.didMove = { [weak store] in
    let store = try #require(store)
    var saved = try store.saved()
    let registered = try #require(saved.connection(connection))
    let record = try store.publishedVault().ring.identifier("mailbox", registered.receipt.account)
    let epoch = try #require(registered.epoch)
    saved.profiles = try JSONSerialization.data(withJSONObject: [
      "profiles": [["id": "work", "name": "Work", "version": 1, "updatedAt": 1]],
      "owners": [["profile": "work", "record": record, "epoch": epoch, "version": 1, "updatedAt": 1]],
    ])
    try store.save(saved)
  }
  try await worker.organize(.move(to: "Filed", from: "INBOX"), row, in: inbox)
  await #expect(throws: MailboxFailure.invalidated) { try await worker.reconnect() }
  var transferred = try store.saved()
  let registered = try #require(transferred.connection(connection))
  #expect(try store.profile(of: registered, saved: transferred) == "work")
  transferred.profiles = savedProfiles
  try store.save(transferred)
  let reopened = try adapter.mailbox(account: account, connection: connection, profile: "default")
  try await MailboxWorker(mailbox: reopened, profile: "default").reconnect()
  let document = try #require(try await reopened.read().document)
  let restored = try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any]
  #expect((restored?["relocations"] as? [[String: String]])?.first?["to"] == "9.21.Filed")
  #expect(imap.sessions().flatMap(\.commands).filter { $0.hasPrefix("move ") }.count == 1)
}
