import Foundation
import MailDomain
import MailPresentation
import Synchronization
import Testing

@testable import AppleAdapters
@testable import MailEngine
@testable import PrivateInbox

extension PrivateInboxTests {
  @Test(.timeLimit(.minutes(2))) @MainActor
  func clearingDownloadsPreservesListsOutgoingMailAndPresentedFiles() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    let available = Mutex(true)
    let cache = PrivateInboxStore(
      directory: directory, service: service, protectedDataAvailable: { available.withLock { $0 } })
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let queries = Mutex(0)
    let held = Mutex<AsyncStream<Void>?>(nil)
    let store = google.store(
      keys: keys, mailCache: cache,
      deviceRevoked: { _ in
        queries.withLock { $0 += 1 }
        if let answer = held.withLock({ $0 }) { for await _ in answer {} }
        return false
      })
    defer {
      try? keys.remove("registration")
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let id = MailboxConnection.id(subject: google.subject)
    let account = try store.mailboxAccount(id).productAccountId
    let session = SessionVault(store)
    let access = try session.mailbox(
      account: account, connection: id, profile: try session.assignedProfile(id))
    let list = #"{"messages":[{"id":"101"}],"pending":[{"id":"local"}]}"#
    _ = try cache.commitMailbox(
      connection: id, address: google.address, subject: google.subject,
      expectedRevision: 0, document: list)
    _ = try cache.commitDrafts(owner: account, expectedRevision: 0, document: "draft and outbox")
    _ = try cache.commitPinDocument(owner: account, expectedRevision: 0, document: "pinned thread")
    _ = try cache.commitMessageBody(
      connection: id, address: google.address, subject: google.subject,
      id: "101", document: "contents", tier: .prefetched, protectedIds: [])
    _ = try cache.commitMessageBody(
      connection: id, address: google.address, subject: google.subject,
      id: "102", document: "excluded", tier: .excluded, protectedIds: [])
    // A search lists the saved bodies and reads them with one question about this device.
    let asked = queries.withLock { $0 }
    #expect(try await access.savedBodies(["102", "101", "missing"]) == ["101"])
    #expect(try await access.bodies(["missing", "101"]) == [nil, "contents"])
    #expect(queries.withLock { $0 } == asked + 1)
    // The next search lists saved mail while the server still answers for the one before.
    let (answer, reply) = AsyncStream.makeStream(of: Void.self)
    held.withLock { $0 = answer }
    let earlier = Task { try await access.read() }
    while queries.withLock({ $0 }) == asked + 1 { await Task.yield() }
    #expect(try await access.exportSnapshot().snapshot.document == list)
    held.withLock { $0 = nil }
    reply.finish()
    #expect(try await earlier.value.document == list)
    let active = try await access.save(
      name: "open", bytes: Data("presentation".utf8), message: "101", protecting: [])
    let url = try await access.exportURL(active)
    let before = queries.withLock { $0 }
    let first = try await session.downloads(account: account)
    #expect(first.mailboxes[id]?.messages == 1)
    #expect(first.mailboxes[id]?.attachments == 0)
    // Clearing leaves the open attachment, but it still takes space.
    #expect(first.mailboxes[id]?.bytes == 8 + 28)
    #expect(first.mailboxes[id]?.stored == 8 + 28 + 12)
    #expect(first.mailboxes[id]?.lists ?? 0 > list.utf8.count)
    let usage = first.usage(of: ["101", "102", "missing"], in: id)
    #expect(usage.attachments == 1 && usage.bodies == 8 + 28 && usage.bytes == 8 + 28 + 12)
    let loose = try cache.saveAttachment(
      connection: id, name: "file", bytes: Data([1, 2]), protectedFiles: [])
    await #expect(throws: PrivateInboxError.conflict) {
      try await session.downloads(account: account, clearing: first)
    }
    let shown = try await session.downloads(account: account)
    #expect(shown.mailboxes[id]?.attachments == 1)
    #expect(shown.mailboxes[id]?.bytes == 8 + 28 + 2)
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try await session.downloads(account: "foreign", clearing: shown)
    }
    available.withLock { $0 = false }
    await #expect(throws: PrivateInboxError.locked) {
      try await session.downloads(account: account, clearing: shown)
    }
    available.withLock { $0 = true }
    _ = try await session.downloads(account: account, clearing: shown)
    let cleared = try await session.downloads(account: account)
    #expect(cleared.mailboxes[id]?.bytes == 0)
    #expect(try await access.exportBody(id: "101") == nil)
    let remaining = try cache.listMessageBodies(
      connection: id, address: google.address,
      subject: google.subject, ids: ["101", "102"])
    #expect(remaining.stored == ["102"] && remaining.excluded == ["102"])
    #expect(try cache.attachmentFile(connection: id, file: loose) == nil)
    #expect(try Data(contentsOf: url) == Data("presentation".utf8))
    #expect(try await access.exportSnapshot().snapshot.document == list)
    #expect(try cache.openDraftDocument(owner: account).document == "draft and outbox")
    #expect(try cache.openPinDocument(owner: account).document == "pinned thread")
    #expect(queries.withLock { $0 } == before)
    try await access.discard(active)
  }

  @Test @MainActor func gmailAliasesRequireAnAcceptedAddressAndCurrentOwner() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let keys = DeviceKeychain(service: service)
    defer { try? keys.remove("registration") }
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let store = google.store(keys: keys, deviceRevoked: { _ in false })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let id = MailboxConnection.id(subject: google.subject)
    let account = try store.mailboxAccount(id).productAccountId
    let session = SessionVault(store)
    let mailbox = try AppleMailbox(
      try session.mailbox(
        account: account, connection: id,
        profile: session.assignedProfile(id)))
    let response = #"""
      {"sendAs":[
        {"sendAsEmail":"same@example.invalid","isPrimary":true},
        {"sendAsEmail":"work@example.invalid","verificationStatus":"accepted"},
        {"sendAsEmail":"WORK@example.invalid","verificationStatus":"accepted"},
        {"sendAsEmail":"other@example.invalid","verificationStatus":"pending"},
        {"sendAsEmail":"unknown@example.invalid"},
        {"sendAsEmail":"invalid\r\nBcc: extra@example.invalid","verificationStatus":"accepted"}
      ]}
      """#
    google.gmailResponse = (200, Data(response.utf8))
    let accepted = try await mailbox.acceptedGmailAliases()
    #expect(accepted == ["work@example.invalid"])
    #expect(google.gmailRequests.last?.path.hasSuffix("/settings/sendAs") == true)
    #expect(google.gmailMethods.last == "GET")
    #expect(google.gmailBodies.count == 1 && google.gmailBodies.allSatisfy { $0 == nil })
    google.gmailResponse = (
      200, Data(response.replacing("same@", with: "foreign@").utf8)
    )
    await #expect(throws: MailboxFailure.invalidated) { try await mailbox.acceptedGmailAliases() }
    for status in [401, 403] {
      google.gmailResponse = (status, Data())
      await #expect(throws: MailboxFailure.authorizationRequired) {
        try await mailbox.acceptedGmailAliases()
      }
    }
    for status in [403, 429, 503] {
      google.gmailResponse = (
        status, Data(#"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#.utf8)
      )
      await #expect(throws: MailboxFailure.unavailable) { try await mailbox.acceptedGmailAliases() }
    }
    google.gmailResponse = (200, Data(response.utf8))
    google.beforeGmail = { try? store.markMailbox(id, access: "authorization") }
    await #expect(throws: MailboxFailure.invalidated) { try await mailbox.acceptedGmailAliases() }
  }

  @Test @MainActor func swiftAndBridgeShareOneEncryptedMailbox() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
    let queries = Mutex(0)
    let store = google.store(
      keys: keys, mailCache: cache,
      deviceRevoked: { _ in
        queries.withLock { $0 += 1 }
        return revoked
      })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let subject = google.subject
    let id = MailboxConnection.id(subject: subject)
    let gate = RegistrationOperationGate()
    let account = try store.mailboxAccount(id).productAccountId
    let access = try GmailMailboxAccess(store: store, gate: gate, account: account, connection: id)
    let adapter = try AppleMailbox(access)
    let generation = store.generation(google.subject)
    let document = #"{"messages":[{"id":"101","subject":"Private pilot fixture"}]}"#
    try await store.prepareMailbox(id)
    _ = try await store.commitMailbox(
      connection: id, address: google.address, expectedRevision: 0, document: document,
      generation: generation)
    let file = directory.appending(path: "mailboxes/\(id)/mailbox.enc")
    #expect(try Data(contentsOf: file).range(of: Data("Private pilot fixture".utf8)) == nil)
    let opened = try await adapter.read()
    #expect(opened.document == document)
    #expect(opened.revision.number == 1)
    let beforeExport = queries.withLock { $0 }
    let (address, exported) = try await adapter.exportSnapshot()
    #expect(address == google.address && exported.document == document)
    let missing = try await adapter.exportBody(id: "101")
    #expect(missing == nil)
    // So does the access check of a link in a message.
    #expect(try await adapter.readLocally().revision == opened.revision)
    // On-device categorization reads and saves without asking the server anything.
    #expect(try await adapter.categories().document == nil)
    #expect(try await adapter.commitCategories("{}", expectedRevision: 0) == 1)
    #expect(try await adapter.categories().document == "{}")
    #expect(queries.withLock { $0 } == beforeExport)
    google.subject = "second-mailbox"
    _ = try await store.authorizeGmail(chooseAccount: true)
    let otherID = MailboxConnection.id(subject: google.subject)
    let otherAccess = try GmailMailboxAccess(
      store: store, gate: gate, account: account, connection: otherID)
    let other = try AppleMailbox(otherAccess)
    let empty = try await other.read()
    let otherRevision = try await other.commit(document: "{}", expectedRevision: empty.revision)
    #expect(otherRevision.number == opened.revision.number)
    let sources = [access, otherAccess]
    let staged = try otherAccess.exportStaging()
    let beforePublish = queries.withLock { $0 }
    try await access.publishExport(sources) {
      MainActor.assumeIsolated {
        if gate.tryAcquire() {
          gate.release()
          Issue.record("Registration could be replaced during publication")
        }
      }
    }
    #expect(queries.withLock { $0 } == beforePublish)
    let otherFile = directory.appending(path: "mailboxes/\(otherID)/mailbox.enc")
    let before = try Data(contentsOf: file)
    let otherBefore = try Data(contentsOf: otherFile)
    await #expect(throws: MailboxFailure.invalidated) {
      try await other.commit(document: document, expectedRevision: opened.revision)
    }
    #expect(try Data(contentsOf: file) == before)
    #expect(try Data(contentsOf: otherFile) == otherBefore)
    let committed = try await adapter.commit(
      document: "{}", expectedRevision: opened.revision, segments: ["page1": document],
      keep: ["page1"])
    // Mail that arrives during an export is left for the next one.
    var published = false
    try await otherAccess.publishExport(sources) { MainActor.assumeIsolated { published = true } }
    #expect(published)
    let segment = try await store.openMailboxSegment(
      connection: id, name: "page1", generation: generation)
    #expect(segment["document"] as? String == document)
    #expect(try await adapter.segment("page1") == document)
    let encrypted = file.deletingLastPathComponent().appending(path: "history/page1.enc")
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
    await #expect(throws: MailboxFailure.locked) { try await adapter.exportSnapshot() }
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

    let thread = try #require(ProviderThread.ID(rawValue: "2"))
    let message = GmailMessageID(scope: adapter.scope, id: "101", threadId: thread)
    let session = SessionVault(store)
    try session.mark(id, cached: true, refused: false)
    #expect(try await adapter.read().cacheOnly)
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.commit(document: document, expectedRevision: committed)
    }
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.request(.modify(message, add: [], remove: ["INBOX"]))
    }
    try await session.verify(id)

    _ = try await adapter.request(.list(label: "INBOX", pageToken: "a+b"))
    #expect(
      google.gmailRequests.last?.absoluteString.hasSuffix(
        "labelIds=INBOX&maxResults=50&pageToken=a%2Bb") == true)
    _ = try await adapter.request(.metadata(message))
    #expect(
      google.gmailRequests.last?.absoluteString.contains(
        "/messages/101?format=metadata&metadataHeaders=From") == true)
    _ = try await adapter.request(.body(message, part: nil))
    #expect(
      google.gmailRequests.last?.absoluteString.hasSuffix("/messages/101?format=full") == true)
    _ = try await adapter.request(.body(message, part: "part_1"))
    #expect(google.gmailRequests.last?.path.hasSuffix("/messages/101/attachments/part_1") == true)
    _ = try await adapter.request(.history(after: "123"))
    #expect(
      google.gmailRequests.last?.absoluteString.hasSuffix(
        "/history?startHistoryId=123&maxResults=100") == true)
    _ = try await adapter.request(.list(label: nil, pageToken: "a+b"))
    #expect(
      google.gmailRequests.last?.absoluteString.hasSuffix(
        "/messages?maxResults=100&pageToken=a%2Bb") == true)
    google.gmailResponse = (
      200, Data(#"{"emailAddress":"wrong@example.test","historyId":"9"}"#.utf8)
    )
    await #expect(throws: MailboxFailure.invalidated) { try await adapter.request(.profile) }
    google.gmailResponse = (200, Data(#"{"historyId":"7"}"#.utf8))
    let reply = try await adapter.request(.modify(message, add: [], remove: ["INBOX"]))
    #expect(reply.status == 200)
    #expect(google.gmailRequests.last?.path.hasSuffix("/messages/101/modify") == true)
    let body = try #require(google.gmailBodies.last ?? nil)
    #expect(
      try JSONDecoder().decode([String: [String]].self, from: body) == [
        "addLabelIds": [], "removeLabelIds": ["INBOX"],
      ])
    await #expect(throws: MailboxFailure.unavailable) {
      try await adapter.request(
        .metadata(GmailMessageID(scope: adapter.scope, id: "101/attachments/a", threadId: thread)))
    }
    _ = try await adapter.request(.modify(message, add: ["INBOX"], remove: []))
    let undoBody = try #require(google.gmailBodies.last ?? nil)
    #expect(
      try JSONDecoder().decode([String: [String]].self, from: undoBody) == [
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
    let current = MailboxRevision(
      scope: adapter.scope, number: try #require(replaced["revision"] as? Int))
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
    let replacement = try AppleMailbox(
      try GmailMailboxAccess(
        store: store, gate: gate, account: account, connection: id))
    try store.markMailbox(id, access: "authorization")
    await #expect(throws: MailboxFailure.invalidated) {
      try await adapter.request(.modify(message, add: [], remove: ["INBOX"]))
    }
    await #expect(throws: MailboxFailure.authorizationRequired) { try await replacement.read() }
    await #expect(throws: MailboxFailure.authorizationRequired) {
      try await replacement.exportSnapshot()
    }
    google.refreshFailure = RegistrationError.gmailUnavailable
    await #expect(throws: MailboxFailure.authorizationRequired) {
      try await other.request(.list(label: "INBOX", pageToken: nil))
    }
    google.refreshFailure = nil
    try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
    try Data("interrupted".utf8).write(to: staged.appending(path: "1.eml"))
    revoked = true
    await #expect(throws: MailboxFailure.deviceRevoked) { try await other.read() }
    await #expect(throws: MailboxFailure.deviceRevoked) { try await other.exportSnapshot() }
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    await #expect(throws: GmailMailboxAccess.AuthorizationFailure.deviceRevoked) {
      try await otherAccess.publishExport([otherAccess]) {
        Issue.record("A revoked device published a saved export")
      }
    }
    #expect(try store.load() == nil)
    #expect(google.gmailRequests.count == 9)
  }

  // Nothing else closes the windows until the purge succeeds, so they would keep showing mail.
  @Test(.timeLimit(.minutes(1)), arguments: [false, true])
  @MainActor func aFailedPurgeStillClosesEveryWindow(mailboxAccessEnds: Bool) async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    var revoked = false
    let store = google.store(
      keys: keys, mailCache: PrivateInboxStore(directory: directory, service: service),
      deviceRevoked: { _ in revoked })
    defer {
      try? keys.remove("registration")
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    _ = try await store.signIn()
    let session = SessionVault(store)
    // The windows show different mailboxes of one account.
    var windows = [(SearchCoordinator, MailboxProjection.ID)]()
    for subject in ["first-mailbox", "second-mailbox"] {
      google.subject = subject
      _ = try await store.authorizeGmail(chooseAccount: true)
      let id = MailboxConnection.id(subject: subject)
      let mailbox = try AppleMailbox(
        session.mailbox(
          account: store.mailboxAccount(id).productAccountId, connection: id,
          profile: session.assignedProfile(id)))
      _ = try await mailbox.commit(
        document: """
          {"version":1,"checkpoint":{"kind":"current","historyId":"1"},"messages":[
          {"id":"101","threadId":"101","sender":"Sam","address":"sam@example.invalid",
          "subject":"\(subject)","preview":"","receivedAt":"2026-12-14T10:00:00.000Z",
          "unread":false,"labels":["INBOX"]}]}
          """, expectedRevision: try await mailbox.read().revision)
      let profile = try #require(mailbox.scope.profile)
      let window = try SearchCoordinator(
        account: mailbox.scope.account, profile: profile,
        workers: [MailboxWorker(mailbox: mailbox, profile: profile)])
      let row = try #require(try await window.project(.inboxes).rows.first)
      #expect(row.message.subject == subject)
      try await window.select([row.id])
      windows.append((window, row.id))
    }
    revoked = true
    let lock = directory.appending(path: "store.lock")
    if mailboxAccessEnds {
      // The caches cannot be removed while their lock file cannot be opened.
      try FileManager.default.removeItem(at: lock)
      try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    } else {
      store.stopErrorReporting = { throw PrivateInboxError.locked }
    }
    await #expect(throws: MailboxFailure.deviceRevoked) {
      try await windows[0].0.project(.inboxes)
    }
    // Neither window reads here, so only the first read's answer can have emptied them.
    for (window, row) in windows {
      #expect(await window.selection.isEmpty)
      await #expect(throws: MailboxFailure.invalidated) { try await window.select([row]) }
    }
    #expect((try store.load()?.accountRemoval != nil) == mailboxAccessEnds)
    // The session's next restoration purges what remains.
    store.stopErrorReporting = {}
    try? FileManager.default.removeItem(at: lock)
    let restored = try await SessionCoordinator(AppleSession(session)).restore(resuming: true)
    #expect(restored == .signedOut(.revoked))
    #expect(try store.load() == nil)
  }
}

@Test(arguments: [false, true])
@MainActor func onlyLatestSelfAddressedCodeVerifiesAnAlias(graph: Bool) async throws {
  let fixture = SyncFixture()
  defer { fixture.cleanup() }
  let microsoft = SyntheticMicrosoftMailProvider()
  microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read"]
  let smtp = ControlledSmtp()
  let (store, adapter, session) = fixture.device(
    microsoft: microsoft, imap: ControlledImap(), smtp: smtp)
  store.deliveryAllowed = { true }
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  if graph {
    _ = try await session.authorize(.microsoft)
  } else {
    let login = AppleSession.imapLogin(.iCloud(address: "alex@icloud.com"), password: "synthetic")
    _ = try await session.connectIMAP(login, for: account)
  }
  let mailboxes = try adapter.localMailboxes()
  let connection = try #require(mailboxes.connections.first).id
  let scope = try adapter.mailbox(account: account, connection: connection, profile: "default")
    .scope
  let alias = "work@example.invalid"
  var messages = [Data]()
  var status = 202
  microsoft.graphReply = { method, url, bytes in
    #expect(method == "POST" && url.path == "/v1.0/me/sendMail")
    #expect(GmailTransport.submissionAllowed?() == true)
    messages.append(try #require(bytes.flatMap { Data(base64Encoded: $0) }))
    return (status, Data())
  }
  func submitted() -> [Data] { graph ? messages : smtp.submissions().map(\.message) }
  func latestCode(for address: String = "work@example.invalid") throws -> String {
    let email = try #require(submitted().last)
    let message = String(decoding: email, as: UTF8.self)
    #expect(message.hasPrefix("From: \(address)\r\nTo: \(address)\r\n"))
    let code = try #require(message.components(separatedBy: "\r\n\r\n").last)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(code.count == 6 && code.allSatisfy(\.isNumber))
    return code
  }
  let primary = try adapter.identity(in: scope).address
  let identity = store.session
  store.session = nil
  await #expect(throws: SessionFailure.staleAuthentication) {
    try await adapter.verifyAlias(alias, in: scope)
  }
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  let expires = google.tokenExpiresAt
  google.tokenExpiresAt = 1
  store.session = try await store.productIdentity(.google, hint: nil)
  await #expect(throws: SessionFailure.staleAuthentication) {
    try await adapter.verifyAlias(alias, in: scope)
  }
  _ = try await store.renewIdentity()
  store.session = store.identity
  store.identity = nil
  await #expect(throws: SessionFailure.staleAuthentication) {
    try await adapter.verifyAlias(alias, in: scope)
  }
  google.tokenExpiresAt = expires
  guard case .account(let renewed) = try await session.renewSignIn(for: account) else {
    Issue.record("Missing account")
    return
  }
  #expect(renewed.account == account && store.session?.subject == identity?.subject)
  for bad in [primary, "a@b.invalid\r\nBcc: other@example.invalid"] {
    await #expect(throws: SessionFailure.self) { try await adapter.verifyAlias(bad, in: scope) }
  }
  #expect(submitted().isEmpty)
  let interrupted = try await adapter.verifyAlias(alias, in: scope)
  let interruptedCode = try latestCode()
  fixture.onRevocationCheck = { interrupted.cancel() }
  defer { fixture.onRevocationCheck = nil }
  await #expect(throws: SessionFailure.self) { try await interrupted.verify(interruptedCode) }
  fixture.onRevocationCheck = nil
  #expect(
    fixture.backend.records[account.id, default: [:]].keys.allSatisfy {
      !$0.hasPrefix("mailbox-alias.")
    })
  let first = try await adapter.verifyAlias(alias, in: scope)
  let stale = try latestCode()
  let second = try await adapter.verifyAlias(alias, in: scope)
  let code = try latestCode()
  #expect(submitted().count == 3)
  #expect(smtp.submissions().allSatisfy { $0.from == alias && $0.to == [alias] })
  let replaced = try await first.verify(stale)
  let mismatch = try await second.verify("wrong")
  #expect(replaced == .expired && mismatch == .mismatch)
  let unverified = try await adapter.manualAliases(in: scope)
  #expect(unverified.isEmpty)
  // The reply to the save is lost, and the same code finishes it.
  fixture.backend.afterPut = { throw URLError(.timedOut) }
  await #expect(throws: SessionFailure.self) { try await second.verify(code) }
  fixture.backend.afterPut = nil
  let verified = try await second.verify(code)
  let reused = try await second.verify(code)
  #expect(verified == .verified && reused == .expired)
  let aliases = try await adapter.manualAliases(in: scope)
  #expect(aliases == [alias])
  let rows = fixture.backend.records[account.id, default: [:]].filter {
    $0.key.hasPrefix("mailbox-alias.")
  }
  #expect(rows.count == 1)
  let row = try #require(rows.values.first)
  #expect(!row.payloadIdentifier.contains(alias))
  let sealed = try JSONEncoder().encode(row.encryptedPayload)
  #expect(sealed.range(of: Data(alias.utf8)) == nil)
  #expect(
    !fixture.backend.records[account.id, default: [:]].keys.contains { $0.hasPrefix("draft.") })
  // Relaunch can verify the device and mailbox without a renewable Product Sign-In.
  let (reopened, _, _) = fixture.device(reopening: store)
  reopened.verifiedMailboxes.insert(connection.rawValue)
  let access = try SessionVault(reopened).drafts(account: account.id)
  let generation = reopened.mailboxGeneration(connection.rawValue).uuidString
  #expect(reopened.session == nil)
  var checkedDevice = false
  fixture.onRevocationCheck = { checkedDevice = true }
  let resumed = try await access.manualAliases(
    connection: connection.rawValue, generation: generation)
  #expect(checkedDevice && resumed == [alias])
  fixture.onRevocationCheck = nil
  fixture.backend.records[account.id]?[row.payloadIdentifier] = nil
  let withdrawn = try await adapter.manualAliases(in: scope)
  #expect(withdrawn.isEmpty)
  let afterWithdrawal = try await access.manualAliases(
    connection: connection.rawValue, generation: generation)
  #expect(afterWithdrawal.isEmpty)
  fixture.backend.records[account.id]?[row.payloadIdentifier] = row
  let cancelled = try await adapter.verifyAlias(alias, in: scope)
  cancelled.cancel()
  let cancelledCode = try latestCode()
  let afterCancel = try await cancelled.verify(cancelledCode)
  #expect(afterCancel == .expired)
  let guessed = try await adapter.verifyAlias("guess@example.invalid", in: scope)
  let guessedCode = try latestCode(for: "guess@example.invalid")
  var guesses = [AliasOutcome]()
  for _ in 1...5 { guesses.append(try await guessed.verify("wrong")) }
  #expect(guesses == [.mismatch, .mismatch, .mismatch, .mismatch, .exhausted])
  let afterGuesses = try await guessed.verify(guessedCode)
  #expect(afterGuesses == .exhausted)
  let late = try await SessionVault(store).drafts(account: account.id).startVerification(
    connection: connection.rawValue,
    generation: store.mailboxGeneration(connection.rawValue).uuidString,
    alias: "late@example.invalid")
  late.deadline = .now
  let expired = try await late.verify(latestCode(for: "late@example.invalid"))
  #expect(expired == .expired)
  status = 403
  smtp.failure = SmtpFailure.rejected
  await #expect(throws: SessionFailure.self) { try await adapter.verifyAlias(alias, in: scope) }
  status = 202
  smtp.failure = nil
  let old = try await adapter.verifyAlias("new@example.invalid", in: scope)
  let oldCode = try latestCode(for: "new@example.invalid")
  try store.markMailbox(connection.rawValue, access: "authorization")
  await #expect(throws: SessionFailure.self) { try await old.verify(oldCode) }
  #expect(
    fixture.backend.records[account.id, default: [:]].keys.filter { $0.hasPrefix("mailbox-alias.") }
      .count == 1)
}

@Test @MainActor func encryptedGraphMailboxAndInterruptedSend() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
      body =
        #"{"value":[{"id":"Msg-1=","subject":"Private trip","receivedDateTime":"2026-12-01T00:00:00Z"}]}"#
    case "/v1.0/me/mailFolders/inbox/messages/delta":
      body = #"{"value":[],"@odata.deltaLink":"\#(link)"}"#
    case "/v1.0/me/messages/Msg-1=":
      bodyReads += 1
      if bodyReads > 1 { return (403, Data()) }
      body =
        #"{"id":"Msg-1=","isDraft":false,"body":{"contentType":"text","content":"Private itinerary"}}"#
    case "/v1.0/me/sendMail":
      submissions += 1
      #expect(GmailTransport.submissionAllowed?() == true)
      #expect(method == "POST")
      let data = try #require(bytes.flatMap { Data(base64Encoded: $0) })
      messageID = String(decoding: data, as: UTF8.self).firstMatch(of: #/Message-ID: (<[^>]+>)/#)
        .map { String($0.1) }
      throw URLError(.networkConnectionLost)
    case "/v1.0/me/mailFolders/sentitems/messages":
      checks += 1
      let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first {
        $0.name == "$filter"
      }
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
  let directory = folder.appending(path: "mailboxes/\(connection)/bodies")
  let file = try #require(
    FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
  func modified() throws -> Date? {
    try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
  }
  let old = Date(timeIntervalSince1970: 1234567890)
  try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
  try #require(try modified() == old)
  let files = try adapter.collections(account: account)
  let collections = MailCollections(files, profile: "default", workers: [reopened])
  try await collections.save(name: "Trips", query: "itinerary", view: .inboxes)
  let search = try #require(try await collections.searches().first)
  let coordinator = try SearchCoordinator(account: account, profile: "default", workers: [reopened])
  let match = try #require(try await coordinator.project(search, online: false).rows.first)
  #expect(try modified() == old)
  #expect(try await coordinator.reader(match.id).plainText == "Private itinerary")
  #expect(try modified() != old)
  try await collections.pin(match.pin, pinned: true)
  let pins = try await coordinator.project(.pins, pins: collections.pinned())
  #expect(pins.rows.map(\.id) == [match.id])
  #expect(
    try await store.openSavedSearches()["document"] as? String == files.open(.searches).document)
  #expect(try await store.openPins()["document"] as? String == files.open(.pins).document)
  await coordinator.close()
  #expect(bodyReads == 1)
  let encrypted = try Data(
    contentsOf: folder.appending(path: "mailboxes/\(connection)/mailbox.enc"))
  #expect(
    encrypted.range(of: Data("Private trip".utf8)) == nil
      && encrypted.range(of: Data(link.utf8)) == nil)
  let stored = try await mailbox.read()
  #expect(
    try await store.openMailbox(connection.rawValue)["document"] as? String == stored.document)

  let access = try adapter.drafts(account: account)
  let repository = DraftRepository(access)
  let outbox = try repository.outbox()
  var draft = Draft(connection: connection, from: microsoft.address, updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  _ = try await outbox.admit(revision, profile: "default")
  try await expireUndoDelay(access)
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

@Test @MainActor func imapSetupChecksAppleBeforeContactingEitherServer() async throws {
  let fixture = SyncFixture()
  defer { fixture.cleanup() }
  let imap = ControlledImap()
  let smtp = ControlledSmtp()
  let (_, _, session) = fixture.device(imap: imap, smtp: smtp)
  guard case .account(let signedIn) = try await session.signIn(.apple) else {
    Issue.record("Missing account")
    return
  }
  fixture.apple.state = .unavailable
  let login = AppleSession.imapLogin(.iCloud(address: "alex@icloud.com"), password: "synthetic")
  guard case .account(let paused) = try await session.connectIMAP(login, for: signedIn.account)
  else {
    Issue.record("Missing retained account")
    return
  }
  #expect(paused.setupReason == "unavailable" && paused.mailboxes.isEmpty)
  #expect(imap.requests().isEmpty && smtp.logins().isEmpty)
}

@Test @MainActor func firstIMAPLoginRequiresBothServersAndRetriesOnlyICloudRefusal() async throws {
  let fixture = SyncFixture()
  defer { fixture.cleanup() }
  let imap = ControlledImap()
  let smtp = ControlledSmtp()
  let (store, adapter, session) = fixture.device(imap: imap, smtp: smtp)
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let address = "alex@icloud.com"
  let login = AppleSession.imapLogin(.iCloud(address: address), password: "synthetic")
  let other = try MailboxScope(
    account: "other", connection: #require(.init(rawValue: "other")), epoch: nil, generation: ""
  ).account
  await #expect(throws: SessionFailure.invalidIdentity) {
    try await session.connectIMAP(login, for: other)
  }
  #expect(imap.requests().isEmpty)

  imap.failure = .offline
  func expectPaused(_ operation: IMAPLogin, _ reason: String) async throws {
    guard case .account(let paused) = try await session.connectIMAP(operation, for: account) else {
      Issue.record("Missing setup state")
      return
    }
    #expect(paused.setupReason == reason && paused.mailboxes.isEmpty)
  }
  try await expectPaused(login, "imap-offline")
  #expect(imap.requests().count == 1 && smtp.logins().isEmpty)
  imap.failure = nil
  smtp.failure = SmtpFailure.authentication
  try await expectPaused(login, "smtp-refused")
  #expect(imap.requests().count == 2 && smtp.logins().count == 1)
  #expect(try store.saved().connections.isEmpty)
  let (_, _, restored) = fixture.device(reopening: store)
  guard case .account(let paused) = try await restored.restore() else {
    Issue.record("Missing restored setup state")
    return
  }
  #expect(paused.setupReason == "smtp-refused")

  smtp.failure = nil
  imap.refusedUsername = "other@icloud.com"
  let manual = IMAPSetup(
    address: address, host: "imap.mail.me.com", port: 993, username: "other@icloud.com",
    smtpHost: "smtp.mail.me.com", smtpPort: 587, startTLS: true, smtpUsername: address)
  try await expectPaused(AppleSession.imapLogin(manual, password: "synthetic"), "imap-refused")
  #expect(imap.requests().count == 3 && smtp.logins().count == 1)
  imap.failure = .insecure
  try await expectPaused(login, "imap-insecure")
  imap.failure = .changed
  try await expectPaused(login, "imap-offline")
  guard case .account(let retry) = try await restored.restore() else {
    Issue.record("Missing restored IMAP failure")
    return
  }
  #expect(retry.setupReason == "imap-offline")
  imap.failure = nil
  smtp.failure = SmtpFailure.insecure
  try await expectPaused(login, "smtp-insecure")
  smtp.failure = nil
  imap.refusedUsername = "alex"
  _ = try await session.connectIMAP(login, for: account)
  #expect(imap.requests().count == 8 && smtp.logins().count == 3)
  let saved = try #require(store.saved().connections.first)
  #expect(try saved.imap == ImapAccount(host: "imap.mail.me.com", port: 993, username: address))
  #expect(
    try saved.smtp
      == SmtpAccount(host: "smtp.mail.me.com", port: 587, startTLS: true, username: address))
  #expect(smtp.logins().last?.1 == "synthetic")
  #expect(saved.smtpCredential == nil)

  // A mailbox that only receives has no sender, but keeps its address while it waits for sign-in.
  var older = try store.saved()
  older.connections[0].smtp = nil
  older.connections[0].authorizationNeeded = true
  try store.save(older)
  let connection = try #require(MailboxScope.Connection.ID(rawValue: saved.id))
  let access = try #require(adapter.drafts(account: account) as? any DeliveryOperations)
  #expect(try access.sender(connection) == nil)
  #expect(try adapter.mailboxAddress(connection) == address)
  #expect(try adapter.imapRepair(connection) == nil)
}

/// Microsoft keeps a permission that can read but no longer send, which a restoration accepts.
@Test @MainActor func microsoftSendRefusedAfterStart() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.graph.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let microsoft = SyntheticMicrosoftMailProvider()
  microsoft.scopes = ["Mail.ReadWrite", "User.Read"]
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
  func saved() throws -> SessionMailbox {
    guard case .account(let current) = try adapter.state() else { throw SessionFailure.unavailable }
    return try #require(current.mailboxes.first)
  }
  let id = try saved().id
  func open(
    _ session: SessionCoordinator, replacing previous: RefreshCoordinator? = nil
  ) throws -> RefreshCoordinator {
    try deliveryRuntime(
      adapter, session, adapter.mailbox(account: account, connection: id, profile: "default"),
      replacing: previous)
  }
  microsoft.graphReply = { _, url, _ in
    #expect(url.path == "/v1.0/me/sendMail")
    return (403, Data())
  }
  store.deliveryAllowed = { true }
  let runtime = try open(session)
  defer { runtime.retire() }
  var draft = Draft(connection: id, from: microsoft.address, updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await runtime.drafts.create(draft, profile: "default")
  _ = try await runtime.outbox.admit(revision, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))
  let before = try saved()
  await runtime.resumeDelivery(foreground: true)
  #expect(try await runtime.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(before.access == .verified && runtime.access(before) == .authorizationRequired)

  // A restoration that verifies reading does not hide that sending still needs permission.
  try store.markMailbox(id.rawValue, access: "unverified")
  try await adapter.vault.verify(id.rawValue)
  let restored = try open(session, replacing: runtime)
  defer { restored.retire() }
  #expect(try saved().access == .verified)
  #expect(restored.access(try saved()) == .authorizationRequired)

  // A new permission that still cannot send does not answer the refusal.
  _ = try await session.authorize(.microsoft, connection: id)
  #expect(try saved().access == .verified)
  #expect(restored.access(try saved()) == .authorizationRequired)

  // One that can does, also when the person chose the account in Add a Mailbox, although the
  // message waits for the person's retry.
  let sending = "https://graph.microsoft.com/Mail.Send"
  microsoft.scopes.insert(sending)
  _ = try await session.authorize(.microsoft)
  #expect(restored.access(try saved()) == .verified)

  // A later permission without sending takes that back.
  microsoft.scopes.remove(sending)
  _ = try await session.authorize(.microsoft)
  #expect(restored.access(try saved()) == .authorizationRequired)
  microsoft.scopes.insert(sending)
  _ = try await session.authorize(.microsoft)
  #expect(restored.access(try saved()) == .verified)
  #expect(try await restored.outbox.list(profile: "default").map(\.problem) == [.authorization])

  // After a cold launch, that sign-in can also come before a runtime reports the refusal.
  let relaunched = SessionCoordinator(adapter)
  _ = try await relaunched.authorize(.microsoft, connection: id)
  let cold = try open(relaunched, replacing: restored)
  defer { cold.retire() }
  await cold.resumeDelivery(foreground: true)
  #expect(cold.access(try saved()) == .verified)

  // Microsoft refuses what a retried message was sent with after the person signed in again.
  microsoft.duringGraph = {
    microsoft.duringGraph = nil
    await #expect(throws: Never.self) {
      _ = try await relaunched.authorize(.microsoft, connection: id)
    }
  }
  func retry() async throws {
    let refused = try #require(try await cold.outbox.list(profile: "default").first)
    let edited = try await cold.outbox.undo(refused, profile: "default")
    let resent = try #require(
      try await cold.drafts.list(profile: "default").first { $0.draft == edited })
    _ = try await cold.outbox.admit(resent, profile: "default")
    try await expireUndoDelay(adapter.drafts(account: account))
    await cold.resumeDelivery(foreground: true)
  }
  try await retry()
  #expect(microsoft.duringGraph == nil)
  #expect(try await cold.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(cold.access(try saved()) == .verified)

  // The next retry is sent with the new permission, so its refusal counts.
  try await retry()
  #expect(cold.access(try saved()) == .authorizationRequired)
}

@MainActor private func deliveryRuntime(
  _ adapter: AppleSession, _ session: SessionCoordinator, _ mailboxes: AppleMailbox...,
  replacing previous: RefreshCoordinator? = nil
) throws -> RefreshCoordinator {
  RefreshCoordinator(
    outbox: try session.outbox {
      try DraftRepository(
        adapter.drafts(account: mailboxes[0].scope.account), automaticSync: false)
    },
    workers: mailboxes.map { MailboxWorker(mailbox: $0, profile: "default") }, replacing: previous,
    refusals: session.refusals, hold: { _ in false }, release: {}, route: { _ in nil },
    reconcile: { _ in })
}

@Test @MainActor func imapPasswordRefusedAfterStart() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
  func setup(smtpHost: String, name: String = "alex") -> IMAPSetup {
    IMAPSetup(
      address: name + "@example.invalid", host: "imap.example.invalid", port: 993,
      username: name, smtpHost: smtpHost, smtpPort: 465, startTLS: false, smtpUsername: "")
  }
  func saved() throws -> SessionMailbox {
    guard case .account(let current) = try adapter.state() else { throw SessionFailure.unavailable }
    return try #require(
      try current.mailboxes.first { try adapter.mailboxAddress($0.id) == "alex@example.invalid" })
  }
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(setup(smtpHost: "smtp.example.invalid"), password: "original"),
    for: account)
  let id = try saved().id
  let mailbox = try adapter.mailbox(account: account, connection: id, profile: "default")
  let runtime = try deliveryRuntime(adapter, session, mailbox)
  defer { runtime.retire() }
  #expect(await runtime.handleWake(.foreground) == .synchronized)
  #expect(runtime.access(try saved()) == .verified)

  // The server stops accepting the password. Nothing restores the session.
  imap.failure = .authentication
  #expect(await runtime.handleWake(.foreground) == .failed)
  #expect(try saved().access == .verified)
  #expect(runtime.access(try saved()) == .authorizationRequired)
  let repair = try #require(try adapter.imapRepair(id))

  // SMTP refuses: the old passwords and the saved mail stay.
  imap.failure = nil
  smtp.failure = SmtpFailure.authentication
  let mail = try await mailbox.read().document
  #expect(mail?.contains("Synthetic Sender") == true)
  await #expect(throws: SessionFailure.smtpRefused) {
    try await session.repairIMAP(
      AppleSession.imapLogin(repair, password: "wrong"), for: account)
  }
  #expect(try store.saved().connection(id.rawValue)?.credential == Data("original".utf8))
  #expect(try await mailbox.read().document == mail)

  smtp.failure = nil
  _ = try await session.repairIMAP(
    AppleSession.imapLogin(repair, password: "second"), for: account)
  let repaired = try adapter.mailbox(account: account, connection: id, profile: "default")
  let second = try deliveryRuntime(adapter, session, repaired, replacing: runtime)
  defer { second.retire() }
  // A message that another mailbox is sending keeps its Outbox.
  #expect(second.drafts === runtime.drafts)
  #expect(second.access(try saved()) == .verified)
  #expect(try await repaired.read().document == mail)

  // Only SMTP refuses the password now, when a message is due.
  smtp.failure = SmtpFailure.authentication
  var draft = Draft(connection: id, from: "alex@example.invalid", updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await second.drafts.create(draft, profile: "default")
  _ = try await second.outbox.admit(revision, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))
  store.deliveryAllowed = { true }
  await second.resumeDelivery(foreground: true)
  #expect(try await second.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(await second.handleWake(.foreground) == .synchronized)
  #expect(try saved().access == .verified)
  #expect(second.access(try saved()) == .authorizationRequired)

  // SMTP's own new password answers that refusal, although the message waits for the person's retry.
  smtp.failure = nil
  _ = try await session.repairIMAP(
    AppleSession.imapLogin(repair, password: "second", smtpPassword: "third"), for: account)
  #expect(imap.requests().last?.1 == "second" && smtp.logins().last?.1 == "third")
  #expect(try adapter.imapRepair(id)?.separateSMTPPassword == true)
  let third = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: id, profile: "default"),
    replacing: second)
  defer { third.retire() }
  await third.resumeDelivery(foreground: true)
  #expect(try await third.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(third.access(try saved()) == .verified)

  // Removing another mailbox on another device, or a failed restoration, drops the runtime without
  // a replacement. The next one does not ask for the new password again.
  third.retire()
  let later = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: id, profile: "default"))
  defer { later.retire() }
  #expect(later.access(try saved()) == .verified)
  await later.resumeDelivery(foreground: true)
  #expect(try await later.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(later.access(try saved()) == .verified)

  // The server refuses that password too when the person retries the message.
  smtp.failure = SmtpFailure.authentication
  let refused = try #require(try await later.outbox.list(profile: "default").first)
  let returned = try await later.outbox.undo(refused, profile: "default")
  let again = try #require(
    try await later.drafts.list(profile: "default").first { $0.draft == returned })
  _ = try await later.outbox.admit(again, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))
  await later.resumeDelivery(foreground: true)
  #expect(later.access(try saved()) == .authorizationRequired)

  // A failed Product Sign-In forgets every mailbox's access. The password is still the refused one.
  smtp.failure = nil
  try adapter.forgetAccess()
  _ = try await session.restore()
  let restored = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: id, profile: "default"),
    replacing: later)
  defer { restored.retire() }
  #expect(try saved().access == .verified)
  #expect(restored.access(try saved()) == .authorizationRequired)
  await restored.resumeDelivery(foreground: true)
  #expect(restored.access(try saved()) == .authorizationRequired)

  // After a cold launch, the new password is accepted before a runtime reports that refusal.
  let relaunched = SessionCoordinator(adapter)
  _ = try await relaunched.repairIMAP(
    AppleSession.imapLogin(
      try #require(try adapter.imapRepair(id)), password: "second", smtpPassword: "fourth"),
    for: account)
  let cold = try deliveryRuntime(
    adapter, relaunched, adapter.mailbox(account: account, connection: id, profile: "default"))
  defer { cold.retire() }
  await cold.resumeDelivery(foreground: true)
  #expect(try await cold.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(cold.access(try saved()) == .verified)

  // A failed restoration drops the runtime while a retried message is being sent. A new password
  // is tried meanwhile, and refused before that refusal is saved. The next one answers it.
  let form = try #require(try adapter.imapRepair(id))
  func repairAgain(_ password: String) async throws {
    _ = try await relaunched.repairIMAP(
      AppleSession.imapLogin(form, password: "second", smtpPassword: password), for: account)
  }
  smtp.failure = SmtpFailure.authentication
  var early: Task<Void, any Error>?
  smtp.duringSend = {
    cold.retire()
    early = Task { try await repairAgain("wrong") }
    _ = await early?.result
  }
  let retried = try #require(try await cold.outbox.list(profile: "default").first)
  let edited = try await cold.outbox.undo(retried, profile: "default")
  let resent = try #require(
    try await cold.drafts.list(profile: "default").first { $0.draft == edited })
  _ = try await cold.outbox.admit(resent, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))
  await cold.resumeDelivery(foreground: true)
  #expect(try await cold.outbox.list(profile: "default").map(\.problem) == [.authorization])
  await #expect(throws: SessionFailure.self) { try await early?.value }
  smtp.failure = nil
  smtp.duringSend = nil
  try await repairAgain("fifth")
  let next = try deliveryRuntime(
    adapter, relaunched, adapter.mailbox(account: account, connection: id, profile: "default"))
  defer { next.retire() }
  await next.resumeDelivery(foreground: true)
  #expect(try await next.outbox.list(profile: "default").map(\.problem) == [.authorization])
  #expect(next.access(try saved()) == .verified)

  // Another mailbox replaces every worker, but this one's password is still refused.
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(
      setup(smtpHost: "smtp.example.invalid", name: "sam"), password: "other"),
    for: account)
  guard case .account(let both) = try adapter.state() else { throw SessionFailure.unavailable }
  let other = try #require(both.mailboxes.first { $0.id != id }).id
  #expect(restored.reusable.isEmpty)
  var fourth: RefreshCoordinator? = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: id, profile: "default"),
    adapter.mailbox(account: account, connection: other, profile: "default"),
    replacing: restored)
  weak let outbox = fourth?.outbox
  #expect(outbox !== restored.outbox)
  #expect(fourth?.access(try saved()) == .authorizationRequired)
  await fourth?.resumeDelivery(foreground: true)
  #expect(fourth?.access(try saved()) == .authorizationRequired)

  // Without a runtime, the session keeps the Outbox until the account ends.
  fourth?.retire()
  fourth = nil
  #expect(try session.outbox { throw SessionFailure.unavailable } === outbox)

  // The mailbox is removed and added again with another SMTP server while its form is open.
  try await store.removeMailbox(id.rawValue)
  _ = try await session.synchronize(for: account)
  #expect(try adapter.imapRepair(id) == nil)
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(setup(smtpHost: "other.example.invalid"), password: "original"),
    for: account)
  #expect(try saved().id == id)
  let logins = (imap.requests().count, smtp.logins().count)
  await #expect(throws: SessionFailure.unavailable) {
    try await session.repairIMAP(
      AppleSession.imapLogin(repair, password: "secret"), for: account)
  }
  #expect((imap.requests().count, smtp.logins().count) == logins)
  #expect(try store.saved().connection(id.rawValue)?.credential == Data("original".utf8))

  // The next account does not inherit what this one's servers refused.
  #expect(session.refusals.needsSignIn(mailbox.scope.connection))
  #expect(outbox != nil)
  fixture.backend.revoked.insert(try #require(store.saved().product?.trustedDeviceId))
  #expect(try await session.restore() == .signedOut(.revoked))
  #expect(!session.refusals.needsSignIn(mailbox.scope.connection))
  #expect(outbox == nil)
}

@Test @MainActor func removingAMailboxLeavesNothingOfItAndKeepsTheOther() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let keychain = InterruptedKeychain()
  fixture.items = DeviceKeychain.Items(keychain)
  let failing = Mutex<String?>(nil)
  let stopsAfterDiscard = Mutex(false)
  let imap = ControlledImap()
  imap.sentFolder = true
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true },
      sync: { url in
        if url.lastPathComponent == "drafts.enc", stopsAfterDiscard.withLock({ $0 }) {
          keychain.stopped.withLock { $0 = true }
        }
        let interrupted = failing.withLock { target in
          guard target == url.lastPathComponent else { return false }
          target = nil
          return true
        }
        if interrupted { throw PrivateInboxError.unavailable }
      }),
    imap: imap, smtp: ControlledSmtp())
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  // A delivery in the background may be reading the Outbox, which refuses a command.
  func unrefused(_ command: () async throws -> SessionState) async throws -> SessionState {
    let limit = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < limit {
      do { return try await command() } catch SessionFailure.busy { await Task.yield() }
    }
    Issue.record("The Outbox stayed busy")
    throw SessionFailure.busy
  }
  func connect(_ name: String) async throws {
    let setup = IMAPSetup(
      address: name + "@example.invalid", host: "imap.example.invalid", port: 993,
      username: name, smtpHost: "smtp.example.invalid", smtpPort: 465, startTLS: false,
      smtpUsername: "")
    let login = AppleSession.imapLogin(setup, password: name + "-secret")
    _ = try await unrefused { try await session.connectIMAP(login, for: account) }
  }
  try await connect("alex")
  try await connect("sam")
  func mailboxes() throws -> [MailboxScope.Connection.ID] {
    guard case .account(let current) = try adapter.state() else { throw SessionFailure.unavailable }
    return current.mailboxes.map(\.id)
  }
  func saved(_ id: MailboxScope.Connection.ID) -> Bool {
    FileManager.default.fileExists(atPath: folder.appending(path: "mailboxes/\(id.rawValue)").path)
  }
  let removed = try #require(
    try mailboxes().first { try adapter.mailboxAddress($0) == "alex@example.invalid" })
  let kept = try #require(try mailboxes().first { $0 != removed })
  let runtime = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: removed, profile: "default"),
    adapter.mailbox(account: account, connection: kept, profile: "default"))
  defer { runtime.retire() }
  #expect(await runtime.handleWake(.foreground) == .synchronized)
  #expect(saved(removed) && saved(kept))
  func send(
    _ id: MailboxScope.Connection.ID, from address: String, in runtime: RefreshCoordinator
  ) async throws {
    var draft = Draft(connection: id, from: address, updatedAt: 1)
    draft.to = try JSONDecoder().decode(
      [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
    let revision = try await runtime.drafts.create(draft, profile: "default")
    _ = try await runtime.outbox.admit(revision, profile: "default")
  }
  let earlier = try await session.unsent(removed, for: account)
  #expect(earlier.messages.isEmpty)
  try await send(removed, from: "alex@example.invalid", in: runtime)
  try await send(kept, from: "sam@example.invalid", in: runtime)
  _ = try await runtime.drafts.create(
    Draft(connection: removed, from: "alex@example.invalid", updatedAt: 2), profile: "default")
  let reviewed = try await session.unsent(removed, for: account)
  #expect(reviewed.messages.map(\.outcome) == [.waiting])

  // Another window sent a message while the question was open, so nothing changes.
  await #expect(throws: DraftFailure.stale) {
    try await session.removeMailbox(removed, discarding: earlier, for: account)
  }
  #expect(try mailboxes().contains(removed) && saved(removed))
  #expect(try await session.unsent(removed, for: account) == reviewed)

  // The server accepted a message while the question was open, and that is not saved yet.
  let waiting = try #require(
    try await runtime.drafts.read().document.entries.first { $0.draft.connection == removed })
  let asked = waiting.moving(to: .unknown)
  _ = try await runtime.drafts.update { try $0.replace(waiting, with: asked) }
  let unknown = try await session.unsent(removed, for: account)
  #expect(unknown.messages.map(\.outcome) == [.uncertain])
  runtime.outbox.live.answers[asked.id] = .init(
    .accepted, to: asked.fingerprint, in: .unknown, at: 1)
  #expect(try await session.unsent(removed, for: account).messages.map(\.outcome) == [.unfiled])
  await #expect(throws: DraftFailure.stale) {
    try await session.removeMailbox(removed, discarding: unknown, for: account)
  }
  #expect(try mailboxes().contains(removed) && saved(removed))
  runtime.outbox.live.answers = [:]
  _ = try await runtime.drafts.update { try $0.replace(asked, with: waiting) }

  // Storage refuses the Outbox write, so the mailbox stays with its messages.
  failing.withLock { $0 = "drafts.enc" }
  await #expect(throws: (any Error).self) {
    try await session.removeMailbox(removed, discarding: reviewed, for: account)
  }
  #expect(failing.withLock { $0 } == nil)
  #expect(try mailboxes().contains(removed) && saved(removed))
  #expect(try await session.unsent(removed, for: account) == reviewed)

  // Offline, the mailbox leaves this device at once. The other devices learn of it later.
  fixture.backend.offline = true
  guard
    case .account(let after) = try await session.removeMailbox(
      removed, discarding: reviewed, for: account)
  else {
    Issue.record("Missing account")
    return
  }
  #expect(after.mailboxes.map(\.id) == [kept] && after.mailboxRemovalPending)
  #expect(!saved(removed) && saved(kept))
  let registration = try #require(try store.keys.read("registration"))
  let record = String(decoding: registration, as: UTF8.self)
  for secret in ["alex-secret", Data("alex-secret".utf8).base64EncodedString()] {
    #expect(!record.contains(secret))
  }
  #expect(record.contains(Data("sam-secret".utf8).base64EncodedString()))
  #expect(try store.saved().mailboxCacheRemovals == nil)
  #expect(try store.saved().mailboxRemovals?.count == 1)
  let document = try await DraftRepository(adapter.drafts(account: account)).read().document
  #expect(try document.entries.map(\.draft.connection) == [kept])
  #expect(document.drafts.map(\.connection) == [removed])
  #expect(try document.removals.isEmpty)
  // A second window's confirmation arrives late.
  #expect(
    try await session.removeMailbox(removed, discarding: reviewed, for: account) == .account(after))

  fixture.backend.offline = false
  let synchronized = try await unrefused { try await session.synchronize(for: account) }
  guard case .account(let settled) = synchronized else {
    Issue.record("Missing account")
    return
  }
  #expect(!settled.mailboxRemovalPending)
  #expect(try store.saved().mailboxRemovals == nil)
  #expect(try mailboxes() == [kept])
  let next = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: kept, profile: "default"),
    replacing: runtime)
  defer { next.retire() }
  #expect(await next.handleWake(.foreground) == .synchronized)
  #expect(imap.requests().last?.1 == "sam-secret")

  // Another device's removal arrives while the question is open. Confirming still discards.
  try await connect("kim")
  let elsewhere = try #require(try mailboxes().first { $0 != kept })
  let added = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: elsewhere, profile: "default"),
    replacing: next)
  defer { added.retire() }
  try await send(elsewhere, from: "kim@example.invalid", in: added)
  let open = try await session.unsent(elsewhere, for: account)
  try await store.purgeMailbox(elsewhere.rawValue)
  #expect(try await session.unsent(elsewhere, for: account).messages == open.messages)
  #expect(open.messages.count == 1)
  // Confirming twice, or with a review that names more, never discards what was not reviewed.
  let more = UnsentMail(open.messages + [.init(id: "undone", subject: "", outcome: .waiting)])
  _ = try await session.removeMailbox(elsewhere, discarding: UnsentMail([]), for: account)
  #expect(try await session.unsent(elsewhere, for: account).messages == open.messages)
  _ = try await session.removeMailbox(elsewhere, discarding: more, for: account)
  #expect(try await session.unsent(elsewhere, for: account).messages.isEmpty)

  // The app ends after it discarded the messages and before it removes the mailbox.
  try await connect("lee")
  let interrupted = try #require(try mailboxes().first { $0 != kept })
  let before = try deliveryRuntime(
    adapter, session,
    adapter.mailbox(account: account, connection: interrupted, profile: "default"),
    replacing: added)
  defer { before.retire() }
  try await send(interrupted, from: "lee@example.invalid", in: before)
  let discarded = try await session.unsent(interrupted, for: account)
  stopsAfterDiscard.withLock { $0 = true }
  await #expect(throws: (any Error).self) {
    try await session.removeMailbox(interrupted, discarding: discarded, for: account)
  }
  stopsAfterDiscard.withLock { $0 = false }
  keychain.stopped.withLock { $0 = false }
  #expect(try mailboxes().contains(interrupted) && saved(kept))
  #expect(try await session.unsent(interrupted, for: account).messages.isEmpty)
  await #expect(throws: DraftFailure.stale) {
    try await send(interrupted, from: "lee@example.invalid", in: before)
  }
  func removals() async throws -> [ConfirmedRemoval] {
    try await DraftRepository(adapter.drafts(account: account)).read().document.removals
  }
  func current(_ state: SessionState) throws -> AccountSession {
    guard case .account(let account) = state else { throw SessionFailure.unavailable }
    return account
  }
  // The Keychain refuses the removal again, so Settings says that it has not finished.
  keychain.refusal.withLock { $0 = {} }
  let relaunched = SessionCoordinator(adapter)
  let refused = try current(try await relaunched.restore())
  #expect(refused.mailboxes.map(\.id).contains(interrupted) && refused.mailboxRemovalPending)
  #expect(try current(adapter.state()).mailboxRemovalPending)
  #expect(try await removals().map(\.connection) == [interrupted])
  // Nor does signing out forget it.
  await #expect(throws: SessionFailure.unavailable) {
    try await unrefused { try await relaunched.signOut() }
  }
  #expect(try await removals().map(\.connection) == [interrupted])
  keychain.refusal.withLock { $0 = nil }
  // Try Again finishes it.
  let resumed = try current(try await unrefused { try await relaunched.synchronize(for: account) })
  #expect(resumed.mailboxes.map(\.id) == [kept] && !resumed.mailboxRemovalPending)
  #expect(!saved(interrupted) && saved(kept))
  #expect(try await removals().isEmpty)

  // The Keychain refuses the removal, which changes nothing else.
  try await connect("max")
  let stays = try #require(try mailboxes().first { $0 != kept })
  let nothing = try await session.unsent(stays, for: account)
  keychain.refusal.withLock { $0 = {} }
  await #expect(throws: SessionFailure.unavailable) {
    try await session.removeMailbox(stays, discarding: nothing, for: account)
  }
  #expect(try await removals().isEmpty)
  #expect(try !current(adapter.state()).mailboxRemovalPending)
  // Storage also refuses to take the confirmation back, so nothing may say that the mailbox stays.
  keychain.refusal.withLock { $0 = { failing.withLock { $0 = "drafts.enc" } } }
  await #expect(throws: SessionFailure.invalidIdentity) {
    try await session.removeMailbox(stays, discarding: nothing, for: account)
  }
  keychain.refusal.withLock { $0 = nil }
  #expect(failing.withLock { $0 } == nil)
  #expect(try await removals().map(\.connection) == [stays])
  #expect(try current(adapter.state()).mailboxRemovalPending && mailboxes().contains(stays))
  let retried = try current(try await unrefused { try await session.synchronize(for: account) })
  #expect(retried.mailboxes.map(\.id) == [kept] && !retried.mailboxRemovalPending)
  #expect(try await removals().isEmpty)

  // Connected again, it is not the mailbox that the person was asked about.
  try await connect("max")
  await #expect(throws: DraftFailure.stale) {
    try await session.removeMailbox(stays, discarding: nothing, for: account)
  }
  #expect(try mailboxes().contains(stays))
  #expect(try await removals().isEmpty)
  let again = try await session.unsent(stays, for: account)
  _ = try await session.removeMailbox(stays, discarding: again, for: account)
  #expect(try mailboxes() == [kept])

  // The Keychain refuses the removal and then answers nothing. Once it answers again, the mailbox is
  // still there, but the confirmation is too, so nothing may say that it stays.
  let unread = try await session.unsent(kept, for: account)
  keychain.refusal.withLock { $0 = { keychain.stopped.withLock { $0 = true } } }
  await #expect(throws: SessionFailure.invalidIdentity) {
    try await session.removeMailbox(kept, discarding: unread, for: account)
  }
  keychain.refusal.withLock { $0 = nil }
  keychain.stopped.withLock { $0 = false }
  #expect(try current(adapter.state()).mailboxRemovalPending && mailboxes() == [kept])
  #expect(try await removals().map(\.connection) == [kept])

  // The Keychain fails right after it stored the removal, so nothing may claim a connected mailbox.
  let last = try await session.unsent(kept, for: account)
  keychain.stopsAfterRemoval.withLock { $0 = true }
  await #expect(throws: SessionFailure.invalidIdentity) {
    try await session.removeMailbox(kept, discarding: last, for: account)
  }
  keychain.stopsAfterRemoval.withLock { $0 = false }
  keychain.stopped.withLock { $0 = false }
  #expect(try mailboxes().isEmpty)

  // The same when a removal is tried again. Whose meetings its answers were about goes with it.
  try await connect("noa")
  let tried = try #require(try mailboxes().first)
  let review = try await session.unsent(tried, for: account)
  keychain.refusal.withLock { $0 = { keychain.stopped.withLock { $0 = true } } }
  await #expect(throws: SessionFailure.invalidIdentity) {
    try await session.removeMailbox(tried, discarding: review, for: account)
  }
  keychain.refusal.withLock { $0 = nil }
  keychain.stopped.withLock { $0 = false }
  #expect(try mailboxes() == [tried])
  let outbox = try session.outbox { try DraftRepository(adapter.drafts(account: account)) }
  outbox.live.organizers = [[tried.rawValue, "message"]: "pat@example.org"]
  keychain.stopsAfterRemoval.withLock { $0 = true }
  await #expect(throws: (any Error).self) { try await session.finishRemoval(for: account) }
  #expect(outbox.live.organizers.isEmpty)
  keychain.stopsAfterRemoval.withLock { $0 = false }
  keychain.stopped.withLock { $0 = false }
  #expect(try mailboxes().isEmpty)
}

/// Connects a mailbox and ends the app between the confirmation and the removal.
@MainActor private func interruptedRemoval(
  in fixture: SyncFixture, cache: PrivateInboxStore, signIn: ProductProvider = .google
) async throws -> (RegistrationStore, AppleSession, MailboxScope.Account) {
  let (store, adapter, session) = fixture.device(
    cache: cache, imap: ControlledImap(), smtp: ControlledSmtp())
  guard case .account(let signedIn) = try await session.signIn(signIn) else {
    throw SessionFailure.unavailable
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(.iCloud(address: "alex@icloud.com"), password: "synthetic"),
    for: account)
  guard case .account(let connected) = try adapter.state() else {
    throw SessionFailure.unavailable
  }
  let mailbox = try #require(connected.mailboxes.first)
  _ = try await DraftRepository(adapter.drafts(account: account)).update {
    try $0.setRemovals([.init(connection: mailbox.id, epoch: mailbox.epoch)])
  }
  return (store, adapter, account)
}

/// A new launch cannot read the confirmation at first, and a newer version wrote a Draft beside it.
@Test(arguments: [false, true]) @MainActor
func aConfirmedRemovalThatCannotBeReadIsNotForgotten(signsOut: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let (store, _, account) = try await interruptedRemoval(in: fixture, cache: cache)
  let opened = try cache.openDraftDocument(owner: account.id)
  let text = try #require(opened.document)
  var fields = try #require(
    JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  fields["drafts"] = [["newer": true]]
  _ = try cache.commitDraftDocument(
    owner: account.id, expectedRevision: opened.revision,
    document: String(decoding: JSONSerialization.data(withJSONObject: fields), as: UTF8.self))
  let file = folder.appending(path: "drafts.enc")
  let stored = try Data(contentsOf: file)

  try Data("unreadable".utf8).write(to: file)
  let (_, adapter, relaunched) = fixture.device(
    reopening: store, cache: cache, imap: ControlledImap(), smtp: ControlledSmtp())
  guard case .account(let unread) = try await relaunched.restore() else {
    Issue.record("Missing account")
    return
  }
  #expect(unread.mailboxes.count == 1 && !unread.mailboxRemovalPending)
  #expect(unread.removalNotice == "mailboxes.removal.unread")
  // Meanwhile an open invitation finds out whose meeting an earlier answer was about.
  let outbox = try relaunched.outbox { try DraftRepository(adapter.drafts(account: account)) }
  outbox.live.organizers = [[unread.mailboxes[0].id.rawValue, "message"]: "pat@example.org"]

  try stored.write(to: file)
  var left: SavedRegistration?
  fixture.onRequest = { path in
    if path == "productAccount:unregisterTrustedDevice" { left = try? store.saved() }
  }
  if signsOut {
    #expect(try await relaunched.signOut() == .signedOut(.signOut))
    let registration = try #require(left)
    #expect(registration.connections.isEmpty && !registration.mailboxRemovalPending)
  } else {
    _ = try await relaunched.finishRemoval(for: account)
    guard case .account(let finished) = try adapter.state() else {
      Issue.record("Missing account")
      return
    }
    #expect(finished.mailboxes.isEmpty && finished.removalNotice == nil)
  }
  #expect(outbox.live.organizers.isEmpty)
}

/// Another device removed this one, whose confirmed removals cannot be read.
@Test @MainActor func signingOutOfARemovedDeviceNeedsNoConfirmedRemovals() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let unlocked = Mutex(true)
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { unlocked.withLock { $0 } })
  let (store, adapter, _) = try await interruptedRemoval(in: fixture, cache: cache)
  unlocked.withLock { $0 = false }
  let relaunched = SessionCoordinator(adapter)
  await #expect(throws: (any Error).self) { try await relaunched.signOut() }
  #expect(try store.load() != nil)

  fixture.backend.revoked.insert(try #require(store.saved().product?.trustedDeviceId))
  #expect(try await relaunched.signOut() == .signedOut(.revoked))
  #expect(try store.load() == nil)
}

/// Another device removed this one while the person was asked, and the Outbox cannot be written.
@Test @MainActor func removingAMailboxOnARemovedDeviceEndsItFirst() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let unlocked = Mutex(true)
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { unlocked.withLock { $0 } })
  let (store, adapter, account) = try await interruptedRemoval(in: fixture, cache: cache)
  let session = SessionCoordinator(adapter)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let reviewed = try await session.unsent(connection, for: account)

  unlocked.withLock { $0 = false }
  fixture.backend.revoked.insert(try #require(store.saved().product?.trustedDeviceId))
  #expect(
    try await session.removeMailbox(connection, discarding: reviewed, for: account)
      == .signedOut(.revoked))
  #expect(try store.load() == nil)
}

/// The device loses its key before it can publish a removal, so it has to enroll again. Offline, it
/// removed the mailbox, or it only confirmed that before the app ended.
@Test(arguments: [false, true]) @MainActor
func aPendingDeviceKeepsARemovalTheOthersDoNotKnowOf(confirmedOnly: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let unlocked = Mutex(true)
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { unlocked.withLock { $0 } })
  let (store, adapter, account) = try await interruptedRemoval(in: fixture, cache: cache)
  let recovery = try #require(store.publishedVault().recoveryKey.map { try RecoveryKey(bytes: $0) })
  let session = SessionCoordinator(adapter)
  if !confirmedOnly {
    let connection = try #require(adapter.localMailboxes().connections.first).id
    let reviewed = try await session.unsent(connection, for: account)
    fixture.backend.offline = true
    _ = try await session.removeMailbox(connection, discarding: reviewed, for: account)
    fixture.backend.offline = false
  }
  try store.keys.remove(store.deviceKeyAccount(account.id))
  // A confirmed removal that can be read would finish first.
  unlocked.withLock { $0 = !confirmedOnly }
  _ = try? await session.synchronize(for: account)
  guard case .account(let enrolling) = try adapter.state() else { throw SessionFailure.unavailable }
  #expect(enrolling.pendingDevice && enrolling.mailboxes.isEmpty)
  #expect(
    enrolling.removalNotice == "mailboxes.removal." + (confirmedOnly ? "unread" : "pending"))
  unlocked.withLock { $0 = true }
  let pending = try store.saved()
  #expect(pending.product?.pending == true)
  #expect(pending.mailboxRemovals?.count ?? 0 == (confirmedOnly ? 0 : 1))
  #expect(pending.connections.count == (confirmedOnly ? 1 : 0))

  // A new launch knows only what is saved.
  let (reopened, _, relaunched) = fixture.device(
    reopening: store, cache: cache, imap: ControlledImap(), smtp: ControlledSmtp())
  await #expect(throws: SessionFailure.removalUnpublished) { try await relaunched.signOut() }
  let kept = try reopened.saved()
  #expect(kept.product?.pending == true)
  #expect(kept.connections.isEmpty && kept.mailboxRemovals?.count == 1)

  var left: SavedRegistration?
  fixture.onRequest = { path in
    if path == "productAccount:unregisterTrustedDevice" { left = try? reopened.saved() }
  }
  _ = try await relaunched.synchronize(.recover(recovery.display), for: account)
  #expect(try await relaunched.signOut() == .signedOut(.signOut))
  let registration = try #require(left)
  #expect(registration.connections.isEmpty && !registration.mailboxRemovalPending)
}

/// Another device admits this one before its next launch, which knows of the confirmed removal only
/// from what is saved, or cannot read it at first. Nothing signs out.
@Test(arguments: [false, true]) @MainActor
func anAdmittedDeviceDoesNotReopenAConfirmedRemoval(locked: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let unlocked = Mutex(true)
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { unlocked.withLock { $0 } })
  let (store, adapter, account) = try await interruptedRemoval(in: fixture, cache: cache)
  let recovery = try #require(store.publishedVault().recoveryKey.map { try RecoveryKey(bytes: $0) })
  let (_, _, other) = fixture.device()
  _ = try await other.signIn(.google)
  _ = try await other.synchronize(.recover(recovery.display), for: account)

  // A confirmed removal that can be read would finish before the device enrolls again.
  try store.keys.remove(store.deviceKeyAccount(account.id))
  unlocked.withLock { $0 = false }
  _ = try? await SessionCoordinator(adapter).synchronize(for: account)
  let pending = try store.saved()
  #expect(pending.product?.pending == true && pending.connections.count == 1)
  let code = try #require(adapter.backupPrompt(account: account).enrollment)
  _ = try await other.synchronize(
    .approve(request: #require(pending.product?.trustedDeviceId), code: code), for: account)

  unlocked.withLock { $0 = !locked }
  let imap = ControlledImap()
  let (reopened, _, relaunched) = fixture.device(
    reopening: store, cache: cache, imap: imap, smtp: ControlledSmtp())
  guard case .account(var opened) = try await relaunched.restore() else {
    Issue.record("Missing account")
    return
  }
  #expect(!opened.pendingDevice)
  if locked {
    #expect(opened.mailboxes.count == 1 && opened.removalNotice == "mailboxes.removal.unread")
    unlocked.withLock { $0 = true }
    guard case .account(let finished) = try await relaunched.finishRemoval(for: account) else {
      Issue.record("Missing account")
      return
    }
    opened = finished
  } else {
    #expect(imap.requests().isEmpty)
  }
  #expect(opened.mailboxes.isEmpty && opened.removalNotice == nil)
  let saved = try reopened.saved()
  #expect(saved.connections.isEmpty && !saved.mailboxRemovalPending)
}

/// One account's two devices, which share its keys. The first one has the mailbox, and the second
/// one has read that.
@MainActor private final class PairedDevices {
  typealias Device = (
    store: RegistrationStore, adapter: AppleSession, session: SessionCoordinator
  )
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let services = (1...2).map { _ in "dev.unwired.imap.tests.\(UUID().uuidString)" }
  let caches: [PrivateInboxStore]
  let first, second: Device
  private(set) var account: MailboxScope.Account! = nil

  init() {
    caches = services.map { [folder] in
      PrivateInboxStore(
        directory: folder.appending(path: $0), service: $0, protectedDataAvailable: { true })
    }
    first = fixture.device(cache: caches[0], imap: ControlledImap(), smtp: ControlledSmtp())
    second = fixture.device(cache: caches[1], imap: ControlledImap(), smtp: ControlledSmtp())
  }

  func pair() async throws {
    guard case .account(let signedIn) = try await first.session.signIn(.google) else {
      throw SessionFailure.unavailable
    }
    account = signedIn.account
    let recovery = try #require(first.adapter.backupPrompt(account: account).recovery)
    _ = try await first.session.synchronize(
      .confirmBackup(String(recovery.suffix(4))), for: account)
    try await connect(first)
    _ = try await second.session.signIn(.google)
    _ = try await second.session.synchronize(.recover(recovery), for: account)
  }

  func connect(_ device: Device) async throws {
    _ = try await device.session.connectIMAP(
      AppleSession.imapLogin(.iCloud(address: "alex@icloud.com"), password: "synthetic"),
      for: account)
  }

  func remove(_ device: Device) async throws {
    let id = try #require(
      device.store.saved().connections.first.flatMap {
        MailboxScope.Connection.ID(rawValue: $0.id)
      })
    let reviewed = try await device.session.unsent(id, for: account)
    _ = try await device.session.removeMailbox(id, discarding: reviewed, for: account)
  }

  func cleanup() {
    fixture.cleanup()
    for service in services {
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    }
    try? FileManager.default.removeItem(at: folder)
  }
}

/// Offline, a device connects a mailbox that it had read from the other one, and removes it before
/// the first synchronization. The other device still has it, or connected it anew meanwhile.
@Test(arguments: [false, true]) @MainActor
func removingAMailboxBeforeItSynchronizesReachesTheOtherDevice(superseded: Bool) async throws {
  let devices = PairedDevices()
  defer { devices.cleanup() }
  try await devices.pair()
  let (first, second) = (devices.first, devices.second)
  devices.fixture.backend.offline = true
  try await devices.connect(second)
  try await devices.remove(second)
  devices.fixture.backend.offline = false
  if superseded {
    try await devices.remove(first)
    try await devices.connect(first)
  }
  _ = try await second.session.synchronize(for: devices.account)
  #expect(try second.store.saved().mailboxRemovals == nil)
  _ = try await first.session.synchronize(for: devices.account)
  #expect(try first.store.saved().connections.count == (superseded ? 1 : 0))
}

/// The app ends between the confirmation and the removal. At the next launch the confirmation
/// cannot be read, and the mailbox gets the epoch of the other device.
@Test(arguments: [false, true]) @MainActor
func aConfirmedRemovalOutlastsANewEpoch(signsOut: Bool) async throws {
  let devices = PairedDevices()
  defer { devices.cleanup() }
  try await devices.pair()
  let (account, store) = (try #require(devices.account), devices.second.store)
  devices.fixture.backend.offline = true
  try await devices.connect(devices.second)
  guard case .account(let connected) = try devices.second.adapter.state() else {
    Issue.record("Missing account")
    return
  }
  let mailbox = try #require(connected.mailboxes.first)
  _ = try await DraftRepository(devices.second.adapter.drafts(account: account)).update {
    try $0.setRemovals([.init(connection: mailbox.id, epoch: mailbox.epoch)])
  }
  devices.fixture.backend.offline = false
  let file = devices.folder.appending(path: devices.services[1] + "/drafts.enc")
  let stored = try Data(contentsOf: file)
  try Data("unreadable".utf8).write(to: file)

  let (_, adapter, relaunched) = devices.fixture.device(
    reopening: store, cache: devices.caches[1], imap: ControlledImap(), smtp: ControlledSmtp())
  _ = try await relaunched.restore()
  let adopted = try #require(try store.saved().connections.first?.epoch)
  #expect(adopted != mailbox.epoch)
  #expect(try devices.first.store.saved().connections.first?.epoch == adopted)
  try stored.write(to: file)
  if signsOut {
    #expect(try await relaunched.signOut() == .signedOut(.signOut))
  } else {
    _ = try await relaunched.finishRemoval(for: account)
    guard case .account(let finished) = try adapter.state() else {
      Issue.record("Missing account")
      return
    }
    #expect(finished.mailboxes.isEmpty && finished.removalNotice == nil)
  }
  _ = try await devices.first.session.synchronize(for: account)
  #expect(try devices.first.store.saved().connections.isEmpty)
}

/// Two windows edit a Draft of the mailbox that stays. One saved it without its attachment, which
/// only the unsaved edit of the other still has. The removal ends the access of both, and the app
/// may close them before it finishes, or quit while the synchronization still waits for an answer.
@Test(arguments: [(false, false), (true, false), (true, true)]) @MainActor
func removingAMailboxKeepsTheAttachmentOfAnUnsavedEdit(closesFirst: Bool, quits: Bool) async throws
{
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    imap: ControlledImap(), smtp: ControlledSmtp())
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  for name in ["alex", "sam"] {
    _ = try await session.connectIMAP(
      AppleSession.imapLogin(.iCloud(address: name + "@icloud.com"), password: "synthetic"),
      for: account)
  }
  guard case .account(let connected) = try adapter.state() else {
    Issue.record("Missing account")
    return
  }
  let removed = try #require(connected.mailboxes.first?.id)
  let kept = try #require(connected.mailboxes.last?.id)
  func drafts() throws -> DraftRepository {
    try session.outbox {
      try DraftRepository(adapter.drafts(account: account), automaticSync: false)
    }.repository
  }
  let repository = try drafts()
  let bytes = Data("attached".utf8)
  var file = DraftAsset(name: "private.bin", type: "application/octet-stream")
  file.digest = try await repository.vault.store(id: file.id, bytes: bytes)
  file.size = bytes.count
  file.state = .complete
  let digest = try #require(file.digest)
  var draft = Draft(connection: kept, from: "sam@icloud.com", updatedAt: 1)
  draft.attachments = [file]
  _ = try await repository.create(draft, profile: "default")
  let saving = try await repository.open(id: draft.id, profile: "default")
  let editing = try await repository.open(id: draft.id, profile: "default")
  var without = draft
  without.attachments = []
  try saving.edit(without)
  _ = try await saving.save()
  var edit = draft
  edit.subject = "Unsaved"
  try editing.edit(edit)

  let reviewed = try await session.unsent(removed, for: account)
  var unsaved = [UnsavedDraft]()
  if closesFirst {
    fixture.onRequest = { _ in
      guard let retired = editing.retire(edit) else { return }
      unsaved.append(retired)
    }
  }
  var quit: DraftRepository?
  if quits {
    let close = fixture.onRequest
    fixture.onRequest = { path in
      close?(path)
      guard quit == nil, (try? store.saved().connections.count) == 1 else { return }
      quit = try? DraftRepository(adapter.drafts(account: account), automaticSync: false)
      quit?.adopt(unsaved, replacing: repository)
    }
  }
  _ = try await session.removeMailbox(removed, discarding: reviewed, for: account)
  fixture.onRequest = nil
  #expect(unsaved.count == (closesFirst ? 1 : 0))
  if let retired = editing.retire(edit) { unsaved.append(retired) }

  if quits {
    #expect(try await #require(quit).finishAdopting())
    let relaunched = try DraftRepository(adapter.drafts(account: account), automaticSync: false)
    #expect(try await relaunched.recovered(profile: "default") == [edit])
  }
  let next = try drafts()
  #expect(next !== repository)
  // The app can go on after it saved the edit, as another window can refuse Quit.
  next.adopt(quits ? [] : unsaved, replacing: quit ?? repository)
  #expect(try await next.recovered(profile: "default") == [edit])
  let restored = try await next.open(id: draft.id, profile: "default", restoring: true)
  #expect(try await next.vault.bytes(id: file.id, digest: digest) == bytes)
  #expect(restored.value == edit)
}

/// Offline, a device removes a mailbox, connects it again and removes it again. The other device still
/// has the first one, or connected it anew meanwhile.
@Test(arguments: [false, true]) @MainActor
func removingAMailboxTwiceOfflineReachesTheOtherDevice(superseded: Bool) async throws {
  let devices = PairedDevices()
  defer { devices.cleanup() }
  try await devices.pair()
  let (fixture, account) = (devices.fixture, try #require(devices.account))
  let (store, adapter, session) = devices.first
  let (otherStore, _, other) = devices.second
  try await devices.connect(devices.second)
  let shared = try #require(store.saved().connections.first?.epoch)
  #expect(try otherStore.saved().connections.first?.epoch == shared)

  fixture.backend.offline = true
  try await devices.remove(devices.first)
  try await devices.connect(devices.first)
  #expect(try store.saved().connections.first?.epoch != shared)
  try await devices.remove(devices.first)
  fixture.backend.offline = false
  #expect(try store.saved().mailboxRemovals?.count == 2)
  if superseded {
    try await devices.remove(devices.second)
    try await devices.connect(devices.second)
  }

  _ = try await session.synchronize(for: account)
  #expect(try store.saved().mailboxRemovals == nil && store.saved().connections.isEmpty)
  _ = try await other.synchronize(for: account)
  #expect(try otherStore.saved().connections.count == (superseded ? 1 : 0))

  // The server has the epoch of the last removal, and its row changes just before that is published.
  // The earlier removal must not settle the one that is still live.
  try await devices.connect(devices.first)
  fixture.backend.offline = true
  try await devices.remove(devices.first)
  fixture.backend.offline = false
  var saved = try store.saved()
  let last = try #require(saved.mailboxRemovals?.first)
  saved.mailboxRemovals = [
    MailboxRemoval(
      subject: last.subject, address: last.address, epoch: "earlier", provider: last.provider),
    last,
  ]
  try store.save(saved)
  let record = try #require(adapter.localMailboxes().removals.first).record
  fixture.onRequest = { path in
    guard path == "productSync:putEncryptedPayloadIfUnchanged",
      let row = fixture.backend.records[fixture.account]?[record]
    else { return }
    fixture.onRequest = nil
    fixture.backend.clock += 1
    fixture.backend.records[fixture.account]?[record] = StoredPayload(
      payloadIdentifier: record, encryptedPayload: row.encryptedPayload,
      updatedAt: fixture.backend.clock)
  }
  _ = try await session.synchronize(for: account)
  #expect(try store.saved().mailboxRemovals?.count == 2)
  _ = try await session.synchronize(for: account)
  #expect(try store.saved().mailboxRemovals == nil)
}

/// The Keychain is read again in the background after an unlock. Until then a read on the main
/// actor could block it (#4357).
@Test @MainActor func restorationAfterAnUnlockReadsNoKeychainItemOnTheMainThread() async throws {
  let fixture = SyncFixture()
  let keychain = RecordingKeychain()
  fixture.items = .init(keychain)
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let (store, adapter, _) = try await interruptedRemoval(in: fixture, cache: cache)
  await store.keychain.warm()
  fixture.items.protectedData(available: false)
  let reload = DispatchSemaphore(value: 0)
  DeviceKeychain.Items.queue.async { reload.wait() }
  fixture.items.protectedData(available: true)
  let reads = keychain.mainThreadReads
  let restoring = Task.immediate { try await SessionCoordinator(adapter).restore() }
  reload.signal()
  guard case .account(let restored) = try await restoring.value else {
    throw SessionFailure.unavailable
  }
  #expect(restored.mailboxes.isEmpty)
  #expect(keychain.mainThreadReads == reads)
}

/// The app ended between the confirmation and the removal, and the person signs out.
@Test @MainActor func signingOutFinishesAConfirmedRemovalFirst() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let unlocked = Mutex(true)
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { unlocked.withLock { $0 } })
  let (store, adapter, _) = try await interruptedRemoval(in: fixture, cache: cache)

  var left: SavedRegistration?
  fixture.onRequest = { path in
    if path == "productAccount:unregisterTrustedDevice" { left = try? store.saved() }
  }
  let relaunched = SessionCoordinator(adapter)
  // Saved mail that cannot be read may hold a confirmed removal.
  unlocked.withLock { $0 = false }
  await #expect(throws: (any Error).self) { try await relaunched.signOut() }
  unlocked.withLock { $0 = true }
  #expect(try left == nil && store.saved().connections.count == 1)
  // A newer version wrote the mailbox's record, so this one cannot tell the other devices.
  fixture.fractionalSchemas = [try #require(adapter.localMailboxes().connections.first).record]
  await #expect(throws: SessionFailure.unavailable) { try await relaunched.signOut() }
  #expect(try left == nil && store.saved().mailboxRemovalPending)
  fixture.fractionalSchemas = []
  #expect(try await relaunched.signOut() == .signedOut(.signOut))
  // The synchronization read the removal back before this device left.
  let registration = try #require(left)
  #expect(registration.connections.isEmpty && !registration.mailboxRemovalPending)
}

/// Apple renews a Product Sign-In only with a prompt, so a relaunch holds none.
@Test @MainActor func tryAgainRenewsAnAppleSignIn() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let (store, _, account) = try await interruptedRemoval(in: fixture, cache: cache, signIn: .apple)

  let (_, _, relaunched) = fixture.device(
    reopening: store, cache: cache, imap: ControlledImap(), smtp: ControlledSmtp())
  guard case .account(let restored) = try await relaunched.restore() else {
    Issue.record("Missing account")
    return
  }
  #expect(restored.mailboxes.isEmpty && restored.mailboxRemovalPending)
  let prompts = fixture.apple.signIns
  guard case .account(let finished) = try await relaunched.finishRemoval(for: account) else {
    Issue.record("Missing account")
    return
  }
  #expect(!finished.mailboxRemovalPending && fixture.apple.signIns == prompts + 1)
}

/// Apple does not answer the restoration that a confirmed removal waits for.
@Test(.timeLimit(.minutes(1))) @MainActor func appleCannotHoldUpARemoval() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (_, _, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }))
  _ = try await session.signIn(.apple)
  var held: CheckedContinuation<Void, Never>?
  fixture.apple.duringState = { await withCheckedContinuation { held = $0 } }
  let restoration = Task { try await session.restore() }
  try await waitUntil { held != nil }
  await session.interruptingProviders { _ = await restoration.result }
  held?.resume()
  guard case .account = try await restoration.value else {
    Issue.record("Missing account")
    return
  }
}

/// Another operation holds the registration for its provider, first when the person tries a removal
/// again and then when the finished removal is to be forgotten.
@Test(.timeLimit(.minutes(1))) @MainActor func noProviderHoldsUpARemovalTriedAgain() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let (store, adapter, account) = try await interruptedRemoval(in: fixture, cache: cache)
  let gate = try #require(store.gate)
  var held = [CheckedContinuation<Void, Never>]()
  func occupy() -> Task<Void, Never> {
    Task {
      await gate.perform {
        try? await store.answer { await withCheckedContinuation { held.append($0) } }
      }
    }
  }
  var others = [occupy()]
  try await waitUntil { !held.isEmpty }
  fixture.onRequest = { _ in if others.count == 1 { others.append(occupy()) } }

  let session = SessionCoordinator(adapter)
  guard case .account(let finished) = try await session.finishRemoval(for: account) else {
    Issue.record("Missing account")
    return
  }
  #expect(others.count == 2)
  #expect(finished.mailboxes.isEmpty)
  #expect(try await DraftRepository(adapter.drafts(account: account)).removals().isEmpty)
  for answer in held { answer.resume() }
  for other in others { await other.value }
}

/// The server tells that this device was removed while the rest of a mailbox's removal runs, and
/// then does not answer again, so nothing else would tell.
@Test(arguments: [false, true]) @MainActor
func aRemovedDeviceEndsWhileItFinishesARemoval(retries: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }))
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  guard case .account(let connected) = try await session.authorize(.gmail) else {
    Issue.record("Missing account")
    return
  }
  let mailbox = try #require(connected.mailboxes.first)
  _ = try await DraftRepository(adapter.drafts(account: account)).update {
    try $0.setRemovals([.init(connection: mailbox.id, epoch: mailbox.epoch)])
  }
  fixture.revokesDuring = "pushRelay:shouldStopGmailWatch"
  let ended =
    retries
    ? try await session.finishRemoval(for: account) : try await session.restore()
  #expect(ended == .signedOut(.revoked))
  #expect(try store.load() == nil)
}

/// The mailbox is gone here and for the other devices, but the server still holds its registration.
@Test @MainActor func aRemovalIsNotFinishedWhileTheServerKeepsTheMailbox() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }))
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.gmail)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  fixture.unanswered = "pushRelay:removeGmailConnection"
  let reviewed = try await session.unsent(connection, for: account)
  guard
    case .account(let removed) = try await session.removeMailbox(
      connection, discarding: reviewed, for: account)
  else {
    Issue.record("Missing account")
    return
  }
  #expect(removed.mailboxes.isEmpty && removed.mailboxRemovalPending)
  #expect(try !store.saved().mailboxRemovalPending)

  fixture.unanswered = nil
  guard case .account(let finished) = try await session.finishRemoval(for: account) else {
    Issue.record("Missing account")
    return
  }
  #expect(!finished.mailboxRemovalPending)
}

/// Trying a removal again can first need a new Product Sign-In, which the server then refuses for good.
@Test(arguments: [RegistrationError.revoked, .deleted]) @MainActor
func aRemovalTriedAgainTellsThatAccessEnded(refusal: RegistrationError) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let (store, adapter, account) = try await interruptedRemoval(in: fixture, cache: cache)
  store.session = nil
  fixture.refusesSignIn = refusal
  let ended = try await SessionCoordinator(adapter).finishRemoval(for: account)
  #expect(ended == .signedOut(refusal == .revoked ? .revoked : .deletion))
  #expect(try store.load() == nil)
}

/// Trying a removal again can first need a new Product Sign-In, which Google then does not answer.
@Test(.timeLimit(.minutes(1))) @MainActor func googleCannotHoldUpARemovalTriedAgain() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let (store, adapter, account) = try await interruptedRemoval(in: fixture, cache: cache)
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  store.session = nil
  adapter.vault.verificationLimit = .milliseconds(200)
  var held: CheckedContinuation<Void, Never>?
  google.beforeRefresh = { await withCheckedContinuation { held = $0 } }
  let session = SessionCoordinator(adapter)
  await #expect(throws: SessionFailure.offline) {
    try await session.finishRemoval(for: account)
  }
  #expect(held != nil)
  google.beforeRefresh = nil
  _ = try await DraftRepository(adapter.drafts(account: account)).list(profile: "default")
  guard case .account(let finished) = try await session.finishRemoval(for: account) else {
    Issue.record("Missing account")
    return
  }
  #expect(!finished.mailboxRemovalPending)
  held?.resume()
}

/// Microsoft keeps a request, even one that was cancelled, past the time a removal waits for it.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
@MainActor func microsoftCannotHoldUpARemoval(preparing: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let microsoft = SyntheticMicrosoftMailProvider()
  microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read"]
  let (store, adapter, session) = fixture.device(cache: cache, microsoft: microsoft)
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.microsoft)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let repository = try DraftRepository(adapter.drafts(account: account))
  if !preparing {
    let id = Draft(connection: connection, from: microsoft.address, updatedAt: 1).id
    _ = try await repository.update {
      try $0.setCleanup(
        .init(
          id: id, connection: connection, address: microsoft.address,
          messageId: "m1.b1@example.invalid"), for: id)
    }
  }
  var held: CheckedContinuation<Void, Never>?
  var requests = [String]()
  microsoft.graphReply = { method, _, _ in
    requests.append(method)
    return (200, Data(#"{"value":[{"id":"AAMk-draft="}]}"#.utf8))
  }
  microsoft.duringGraph = { await withCheckedContinuation { held = $0 } }

  // A message too large for one request is being saved in Outlook.
  let delivery = try #require(
    try adapter.drafts(account: account) as? any DeliveryOperations)
  let sender = try #require(try delivery.sender(connection))
  let message = try JSONDecoder().decode(
    FrozenMessage.self,
    from: Data(#"{"segments":[{"text":"From: casey@example.invalid\r\n\r\nPlan"}],"size":37}"#.utf8)
  )
  let upload =
    preparing
    ? Task {
      await delivery.prepare(
        message, messageId: "m1.b1@example.invalid", files: [], from: sender)
    } : nil
  try await waitUntil { !preparing || held != nil }

  let reviewed = try await session.unsent(connection, for: account)
  guard
    case .account(let after) = try await session.removeMailbox(
      connection, discarding: reviewed, for: account)
  else {
    Issue.record("Missing account")
    return
  }
  // Microsoft has still not answered.
  #expect(held != nil && requests.isEmpty)
  #expect(after.mailboxes.isEmpty)
  #expect(try store.saved().connections.isEmpty)
  let record = String(decoding: try #require(try store.keys.read("registration")), as: UTF8.self)
  #expect(!record.contains(Data("microsoft#".utf8).base64EncodedString().prefix(12)))

  held?.resume()
  microsoft.duringGraph = nil
  _ = await upload?.value
  try await waitUntil { !requests.isEmpty }
  // The late answer starts no other request and brings nothing back.
  try await Task.sleep(for: .milliseconds(50))
  #expect(requests == ["GET"])
  #expect(try store.saved().connections.isEmpty)
}

/// A message can wait for a new access token while the removal that discards it waits for Outlook.
@Test(.timeLimit(.minutes(1))) @MainActor func aDiscardedMessageIsNotSentAfterItsTokenRenews()
  async throws
{
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let cache = PrivateInboxStore(
    directory: folder, service: service, protectedDataAvailable: { true })
  let microsoft = SyntheticMicrosoftMailProvider()
  microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read"]
  let (store, adapter, session) = fixture.device(cache: cache, microsoft: microsoft)
  store.deliveryAllowed = { true }
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.microsoft)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let outbox = try session.outbox { try DraftRepository(adapter.drafts(account: account)) }
  let repository = outbox.repository
  var draft = Draft(connection: connection, from: microsoft.address, updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  _ = try await outbox.admit(revision, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))

  var renewal: CheckedContinuation<Void, Never>?
  microsoft.beforeRefresh = { await withCheckedContinuation { renewal = $0 } }
  let pass = Task { await outbox.resume() }
  try await waitUntil { renewal != nil }
  #expect(try await repository.read().document.entries.map(\.state) == [.sending])

  // Outlook does not answer about the draft of another message.
  let other = Draft(connection: connection, from: microsoft.address, updatedAt: 1).id
  _ = try await repository.update {
    try $0.setCleanup(
      .init(
        id: other, connection: connection, address: microsoft.address,
        messageId: "m1.renewal@example.invalid"), for: other)
  }
  var requests = [String]()
  microsoft.graphReply = { method, _, _ in
    requests.append(method)
    return (200, Data(#"{"value":[]}"#.utf8))
  }
  var held: CheckedContinuation<Void, Never>?
  microsoft.duringGraph = { await withCheckedContinuation { held = $0 } }
  // A busy test run must not end the wait for Outlook before it starts.
  outbox.cleanupLimit = .seconds(600)
  let reviewed = try await session.unsent(connection, for: account)
  #expect(reviewed.messages.map(\.outcome) == [.uncertain])
  let removal = Task {
    try await session.removeMailbox(connection, discarding: reviewed, for: account)
  }
  try await waitUntil { held != nil }
  microsoft.duringGraph = nil
  // The mailbox is still connected, so only the discard can stop the message.
  #expect(try adapter.localMailboxes().connections.map(\.id) == [connection])
  #expect(try await repository.read().document.entries.isEmpty)

  renewal?.resume()
  await pass.value
  #expect(requests.isEmpty)

  held?.resume()
  guard case .account(let after) = try await removal.value else {
    Issue.record("Missing account")
    return
  }
  #expect(after.mailboxes.isEmpty && !requests.contains("POST"))
}

/// Outlook refuses a message after the removal that discarded it. No Outbox took over, so only the
/// answer can record the draft that Outlook keeps, and never in the account's next registration.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
@MainActor func aLateRefusalIsSavedOnlyForItsOwnDevice(signsInAgain: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let microsoft = SyntheticMicrosoftMailProvider()
  microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read"]
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    microsoft: microsoft)
  store.deliveryAllowed = { true }
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.microsoft)
  let connection = try #require(adapter.localMailboxes().connections.first).id

  // Outlook keeps a message of this size as a draft before it sends it.
  let outbox = try session.outbox {
    try DraftRepository(adapter.drafts(account: account), automaticSync: false)
  }
  var draft = Draft(connection: connection, from: microsoft.address, updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  _ = try await outbox.repository.create(draft, profile: "default")
  let editor = try await outbox.repository.open(id: draft.id, profile: "default")
  let file = DraftAsset(name: "plan.pdf", type: "application/pdf")
  draft.attachments = [file]
  try editor.edit(draft)
  try await editor.complete(file, bytes: Data(repeating: 42, count: 2_900_000))
  try await editor.save()
  let revision = try #require(try await outbox.repository.list(profile: "default").first)
  let entry = try await outbox.admit(revision, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account), keeping: [file.id])
  var held: CheckedContinuation<Void, Never>?
  microsoft.graphReply = { [weak microsoft] method, url, _ in
    switch (method, url.lastPathComponent) {
    case ("GET", _): return (200, Data(#"{"value":[]}"#.utf8))
    case (_, "attachments"):
      microsoft?.duringGraph = { await withCheckedContinuation { held = $0 } }
      return (201, Data("{}".utf8))
    case (_, "send"): return (400, Data())
    default: return (201, Data(#"{"id":"AAMk-draft="}"#.utf8))
    }
  }
  let sending = Task { await outbox.resume() }
  try await waitUntil { held != nil }
  microsoft.duringGraph = nil

  let reviewed = try await session.unsent(connection, for: account)
  _ = try await session.removeMailbox(connection, discarding: reviewed, for: account)
  if signsInAgain {
    #expect(try await session.signOut() == .signedOut(.signOut))
    _ = try await session.signIn(.google)
    _ = try await session.synchronize(.recover(recovery), for: account)
  }
  held?.resume()
  await sending.value
  let kept = try await DraftRepository(adapter.drafts(account: account)).read().document.abandoned
  #expect(kept.map(\.messageId) == (signsInAgain ? [] : [entry.messageId]))
}

/// Another device moved the mailbox to a Profile that this device cannot read, or a known move
/// starts to count as the mailbox `adopts` the connection it was for. A question that names its
/// messages must go at once, though restoration still waits for the mail server.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
@MainActor func aMovedMailboxIsHiddenBeforeItsServerAnswers(adopts: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let imap = ControlledImap()
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    imap: imap, smtp: ControlledSmtp())
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  let setup = IMAPSetup(
    address: "alex@example.invalid", host: "imap.example.invalid", port: 993, username: "alex",
    smtpHost: "smtp.example.invalid", smtpPort: 465, startTLS: false, smtpUsername: "")
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(setup, password: "secret"), for: account)
  let local = try #require(adapter.localMailboxes().connections.first)
  let epoch = try #require(local.epoch)
  if adopts {
    var saved = try store.saved()
    saved.update(local.id.rawValue) {
      $0.epoch = "unpublished"
      $0.published = nil
    }
    try store.save(saved)
    store.newlyAuthorizedMailboxes.insert(local.id.rawValue)
    try store.recordProfiles([
      "profiles": [],
      "owners": [
        [
          "profile": "work", "record": local.record, "epoch": epoch, "version": 1, "updatedAt": 1,
        ]
      ],
    ])
  } else {
    let moved = try fixture.row(
      store.sealProfileRecord([
        "kind": "mailbox", "record": local.record, "epoch": epoch, "profile": "work", "version": 2,
      ]))
    fixture.backend.records[account.id, default: [:]][moved.payloadIdentifier] = moved
  }
  #expect(try adapter.assignedProfile(local.id) == "default")

  var held: CheckedContinuation<Void, Never>?
  imap.duringVerify = { await withCheckedContinuation { held = $0 } }
  var hidden = false
  adapter.onProfilesChanged {
    if (try? adapter.assignedProfile(local.id)) == nil { hidden = true }
  }
  let restoration = Task { try await session.restore() }
  try await waitUntil { held != nil }
  #expect(hidden)
  held?.resume()
  _ = try await restoration.value
  #expect(try adapter.assignedProfile(local.id) == nil)
}

/// Another window adds a mailbox whose server does not answer. Without that wait's end, the person
/// could not even be asked about the removal.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
@MainActor func aMailboxBeingAddedCannotHoldUpARemoval(outgoing: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let imap = ControlledImap(), smtp = ControlledSmtp()
  let (_, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    imap: imap, smtp: smtp)
  let (account, connections) = try await connected(["alex"], adapter, session)
  var held: CheckedContinuation<Void, Never>?
  let hold: @MainActor @Sendable () async -> Void = {
    await withCheckedContinuation { held = $0 }
  }
  if outgoing { smtp.duringVerify = hold } else { imap.duringVerify = hold }
  let adding = Task { try await session.connectIMAP(syntheticLogin("sam"), for: account) }
  try await waitUntil { held != nil }

  let reviewed = try await session.unsent(connections[0], for: account)
  await #expect(throws: SessionFailure.offline) { try await adding.value }
  _ = try await session.removeMailbox(connections[0], discarding: reviewed, for: account)
  held?.resume()
  #expect(try adapter.localMailboxes().connections.isEmpty)
}

/// Another mailbox's server answers neither before the removal nor after it. The app then opens the
/// mailboxes that stay from their saved access, and the next restoration, which waits for that server
/// again, keeps none of them from reading its mail for long.
@Test(.timeLimit(.minutes(1))) @MainActor
func theOtherMailboxesOpenWhileAServerDoesNotAnswer() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let imap = ControlledImap()
  let (_, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    imap: imap, smtp: ControlledSmtp())
  let (account, connections) = try await connected(["alex", "sam", "kim"], adapter, session)
  adapter.vault.verificationLimit = .milliseconds(200)
  var held = [CheckedContinuation<Void, Never>]()
  imap.duringVerify = {
    guard imap.requests().last?.1 == "sam-secret" else { return }
    await withCheckedContinuation { held.append($0) }
  }
  let launch = Task { try await session.restore() }
  try await waitUntil { !held.isEmpty }
  func named(_ name: String) throws -> MailboxScope.Connection.ID {
    try #require(
      try connections.first { try adapter.mailboxAddress($0) == name + "@example.invalid" })
  }
  let removed = try named("alex"), healthy = try named("kim")
  let others = Set(connections).subtracting([removed])
  let reviewed = try await session.unsent(removed, for: account)
  await session.interruptingProviders { _ = await launch.result }
  _ = try await session.removeMailbox(removed, discarding: reviewed, for: account)

  func opens() throws -> [MailboxScope.Connection.ID] {
    guard case .account(let current) = try adapter.state() else { throw SessionFailure.unavailable }
    return try current.mailboxes.filter { $0.access != .unverified }.map {
      try adapter.mailbox(account: account, connection: $0.id, profile: "default").scope.connection
        .id
    }
  }
  #expect(try Set(opens()) == others)
  let asked = held.count
  let next = Task { try await session.restore(resuming: true) }
  try await waitUntil { held.count != asked }
  #expect(try Set(opens()) == others)
  let mailbox = try adapter.mailbox(account: account, connection: healthy, profile: "default")
  _ = try await mailbox.read()
  #expect(held.count == asked + 1)
  guard case .account(let current) = try await next.value else { throw SessionFailure.unavailable }
  #expect(current.mailboxes.first { $0.id == healthy }?.access == .verified)
  #expect(current.mailboxes.first { $0.id != healthy }?.access == .cached)

  // A message that is due asks the silent server again.
  let silent = try named("sam")
  let runtime = try deliveryRuntime(
    adapter, session, adapter.mailbox(account: account, connection: silent, profile: "default"),
    mailbox)
  defer { runtime.retire() }
  var draft = Draft(connection: silent, from: "sam@example.invalid", updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await runtime.drafts.create(draft, profile: "default")
  _ = try await runtime.outbox.admit(revision, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))
  let sending = Task { await runtime.resumeDelivery(foreground: true) }
  try await waitUntil { held.count != asked + 1 }
  _ = try await mailbox.read()
  #expect(held.count == asked + 2)
  for answer in held { answer.resume() }
  _ = await sending.value
}

@MainActor private func syntheticLogin(_ name: String) -> IMAPLogin {
  AppleSession.imapLogin(
    IMAPSetup(
      address: name + "@example.invalid", host: "imap.example.invalid", port: 993, username: name,
      smtpHost: "smtp.example.invalid", smtpPort: 465, startTLS: false, smtpUsername: ""),
    password: name + "-secret")
}

/// Signs in and connects an IMAP mailbox of each name.
@MainActor private func connected(
  _ names: [String], _ adapter: AppleSession, _ session: SessionCoordinator
) async throws -> (MailboxScope.Account, [MailboxScope.Connection.ID]) {
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    throw SessionFailure.unavailable
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  for name in names { _ = try await session.connectIMAP(syntheticLogin(name), for: account) }
  return (account, try adapter.localMailboxes().connections.map(\.id))
}

/// The Keychain refuses a removal after its messages are discarded, while another mailbox's server
/// holds the delivery up. The Outbox stays in use, and keeps the other mailbox's message only.
@Test(.timeLimit(.minutes(1))) @MainActor
func aRefusedRemovalKeepsNoDiscardedMessageInMemory() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.imap.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let keychain = InterruptedKeychain()
  fixture.items = DeviceKeychain.Items(keychain)
  let imap = ControlledImap(), smtp = ControlledSmtp()
  imap.sentFolder = true
  let (_, adapter, session) = fixture.device(
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    imap: imap, smtp: smtp)
  let (account, connections) = try await connected(["alex", "sam"], adapter, session)
  let runtime = try deliveryRuntime(
    adapter, session,
    adapter.mailbox(account: account, connection: connections[0], profile: "default"),
    adapter.mailbox(account: account, connection: connections[1], profile: "default"))
  defer { runtime.retire() }
  for connection in connections {
    var draft = Draft(
      connection: connection, from: try #require(try adapter.mailboxAddress(connection)),
      updatedAt: 1)
    draft.to = try JSONDecoder().decode(
      [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
    let revision = try await runtime.drafts.create(draft, profile: "default")
    _ = try await runtime.outbox.admit(revision, profile: "default")
  }
  try await expireUndoDelay(adapter.drafts(account: account))
  var held: CheckedContinuation<Void, Never>?
  smtp.beforeSend = { await withCheckedContinuation { held = $0 } }
  let sending = Task { await runtime.resumeDelivery(foreground: true) }
  try await waitUntil { held != nil }
  let removed = try #require(runtime.outbox.upcoming.first).draft.connection

  let reviewed = try await session.unsent(removed, for: account)
  #expect(reviewed.messages.count == 1)
  keychain.refusal.withLock { $0 = {} }
  await #expect(throws: SessionFailure.unavailable) {
    try await session.removeMailbox(removed, discarding: reviewed, for: account)
  }
  keychain.refusal.withLock { $0 = nil }
  #expect(runtime.outbox.upcoming.isEmpty)
  smtp.beforeSend = nil
  held?.resume()
  _ = await sending.value
  #expect(smtp.submissions().count == 1)
}

enum ServerWait: CaseIterable { case verifying, connecting, submitting, filing }

/// A mail server keeps a message, or its copy for Sent, while the person removes the mailbox.
@Test(.timeLimit(.minutes(1)), arguments: ServerWait.allCases)
@MainActor func aMailServerCannotHoldUpARemoval(while waiting: ServerWait) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
    cache: PrivateInboxStore(
      directory: folder, service: service, protectedDataAvailable: { true }),
    imap: imap, smtp: smtp)
  store.deliveryAllowed = { true }
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  let setup = IMAPSetup(
    address: "alex@example.invalid", host: "imap.example.invalid", port: 993, username: "alex",
    smtpHost: "smtp.example.invalid", smtpPort: 465, startTLS: false, smtpUsername: "")
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(setup, password: "secret"), for: account)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let outbox = try session.outbox { try DraftRepository(adapter.drafts(account: account)) }
  var draft = Draft(connection: connection, from: "alex@example.invalid", updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await outbox.repository.create(draft, profile: "default")
  _ = try await outbox.admit(revision, profile: "default")
  try await expireUndoDelay(adapter.drafts(account: account))

  var held: CheckedContinuation<Void, Never>?
  let hold: @MainActor @Sendable () async -> Void = {
    await withCheckedContinuation { held = $0 }
  }
  switch waiting {
  case .verifying:
    imap.duringVerify = hold
    try adapter.mark(
      .init(id: connection, consent: nil, access: .verified), offline: true)
  case .connecting: smtp.beforeSend = hold
  case .submitting: smtp.duringSend = hold
  case .filing: imap.duringAppend = hold
  }
  let pass = Task { await outbox.resume() }
  try await waitUntil { held != nil }

  let reviewed = try await session.unsent(connection, for: account)
  let outcome: UnsentMail.Outcome =
    switch waiting {
    case .verifying: .waiting
    case .connecting, .submitting: .uncertain
    case .filing: .unfiled
    }
  #expect(reviewed.messages.map(\.outcome) == [outcome])
  guard
    case .account(let after) = try await session.removeMailbox(
      connection, discarding: reviewed, for: account)
  else {
    Issue.record("Missing account")
    return
  }
  // The server has still not answered.
  #expect(after.mailboxes.isEmpty)
  #expect(try store.saved().connections.isEmpty)
  #expect(smtp.submissions().count == (waiting == .filing ? 1 : 0))

  held?.resume()
  await pass.value
  #expect(smtp.submissions().count == (waiting == .submitting || waiting == .filing ? 1 : 0))
  let saved = try await DraftRepository(adapter.drafts(account: account)).read().document
  #expect(try saved.entries.isEmpty)
  #expect(try store.saved().connections.isEmpty)
}

// Answers nothing about the registration once it stored a mailbox's removal.
private final class InterruptedKeychain: DeviceKeychain.Store {
  let stopsAfterRemoval = Mutex(false)
  // Refuses to store a removal, and then runs.
  let refusal = Mutex<(@Sendable () -> Void)?>(nil)
  let stopped = Mutex(false)
  private let system = DeviceKeychain.SystemKeychain()

  private func check(_ account: String) throws {
    if account == "registration", stopped.withLock({ $0 }) { throw RegistrationError.unavailable }
  }
  func read(service: String, account: String) throws -> Data? {
    try check(account)
    return try system.read(service: service, account: account)
  }
  func accounts(service: String) throws -> [String] { try system.accounts(service: service) }
  func insert(_ data: Data, service: String, account: String) throws {
    try check(account)
    try system.insert(data, service: service, account: account)
  }
  func update(_ data: Data, service: String, account: String) throws -> Bool {
    try check(account)
    if account == "registration", let refused = refusal.withLock({ $0 }),
      String(decoding: data, as: UTF8.self).contains("mailboxCacheRemovals")
    {
      refused()
      throw RegistrationError.unavailable
    }
    let updated = try system.update(data, service: service, account: account)
    if account == "registration", stopsAfterRemoval.withLock({ $0 }),
      String(decoding: data, as: UTF8.self).contains("mailboxCacheRemovals")
    {
      stopped.withLock { $0 = true }
    }
    return updated
  }
  func remove(service: String, account: String) throws {
    try system.remove(service: service, account: account)
  }
}

@Test @MainActor func encryptedIMAPRepairAndSMTPFiling() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
  let setup = IMAPSetup(
    address: "alex@example.invalid", host: "imap.example.invalid", port: 993,
    username: "alex", smtpHost: "smtp.example.invalid", smtpPort: 465, startTLS: false,
    smtpUsername: "")
  let login = AppleSession.imapLogin(setup, password: "original", smtpPassword: "outgoing")
  guard case .account(let connected) = try await session.connectIMAP(login, for: account) else {
    Issue.record("Missing IMAP connection")
    return
  }
  let connection = try #require(connected.mailboxes.first?.id)
  #expect(connected.mailboxes.first?.access == .verified)
  await #expect(throws: SessionFailure.alreadyConnected) {
    try await session.connectIMAP(login, for: account)
  }
  #expect(imap.requests().count == 1 && smtp.logins().count == 1)
  let stale = try adapter.mailbox(account: account, connection: connection, profile: "default")
  imap.failure = .authentication
  await #expect(throws: MailboxFailure.authorizationRequired) {
    try await stale.imap(.open, session: nil)
  }
  _ = try await session.restore()
  let repair = try #require(try adapter.imapRepair(connection))
  #expect(repair.setup == setup && repair.separateSMTPPassword)
  await #expect(throws: SessionFailure.imapRefused) {
    try await session.repairIMAP(
      AppleSession.imapLogin(repair, password: "wrong"), for: account)
  }
  guard case .account(let refused) = try adapter.state() else {
    Issue.record("Missing refused account")
    return
  }
  #expect(refused.mailboxes.map(\.access) == [.authorizationRequired])
  #expect(refused.setupReason == nil)
  imap.failure = nil
  guard
    case .account(let repaired) = try await session.repairIMAP(
      AppleSession.imapLogin(repair, password: "replacement"), for: account)
  else {
    Issue.record("Missing repaired account")
    return
  }
  #expect(repaired.mailboxes.map(\.id) == [connection] && repaired.mailboxes[0].access == .verified)
  #expect(smtp.logins().last?.1 == "replacement")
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
  let encrypted = try Data(
    contentsOf: folder.appending(path: "mailboxes/\(connection)/mailbox.enc"))
  #expect(encrypted.range(of: Data("Synthetic Sender".utf8)) == nil)
  let access = try adapter.drafts(account: account)
  let repository = DraftRepository(access)
  let outbox = try repository.outbox()
  var draft = Draft(connection: connection, from: "alex@example.invalid", updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  draft.bcc = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"hidden@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  _ = try await outbox.admit(revision, profile: "default")
  try await expireUndoDelay(access)
  store.deliveryAllowed = { true }
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: "default").isEmpty)
  let submissions = smtp.submissions()
  #expect(submissions.count == 1)
  let submission = try #require(submissions.first)
  #expect(submission.from == "alex@example.invalid")
  #expect(submission.to == ["to@example.invalid", "hidden@example.invalid"])
  #expect(submission.message.range(of: Data("hidden@example.invalid".utf8)) == nil)
  let appended = imap.sessions().flatMap { $0.appended() }
  #expect(appended.count == 1)
  let filed = try #require(appended.first)
  #expect(filed.range(of: Data("Bcc: hidden@example.invalid".utf8)) != nil)

  // The server answers after a remote Profile reassignment invalidates this handle.
  let savedProfiles = try store.saved().profiles
  imap.didMove = { [weak store] in
    let store = try #require(store)
    var saved = try store.saved()
    let registered = try #require(saved.connection(connection.rawValue))
    let record = try store.publishedVault().ring.identifier("mailbox", registered.receipt.account)
    let epoch = try #require(registered.epoch)
    saved.profiles = try JSONSerialization.data(withJSONObject: [
      "profiles": [["id": "work", "name": "Work", "version": 1, "updatedAt": 1]],
      "owners": [
        ["profile": "work", "record": record, "epoch": epoch, "version": 1, "updatedAt": 1]
      ],
    ])
    try store.save(saved)
  }
  try await worker.organize(.move(to: "Filed", from: "INBOX"), row, in: inbox)
  await #expect(throws: MailboxFailure.invalidated) { try await worker.reconnect() }
  var transferred = try store.saved()
  let registered = try #require(transferred.connection(connection.rawValue))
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

@MainActor private func expireUndoDelay(
  _ access: any DraftOperations, keeping files: [String] = []
) async throws {
  let saved = try await access.read()
  let text = try #require(saved.document)
  var fields = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  var rows = try #require(fields["outbox"] as? [[String: Any]])
  rows[0]["sendAt"] = 1
  fields["outbox"] = rows
  _ = try await access.commit(
    String(decoding: JSONSerialization.data(withJSONObject: fields), as: UTF8.self),
    expected: saved.revision, keep: files, consuming: nil, closingEmpty: nil)
}

@Test(arguments: [false, true])
@MainActor func gmailAliasHTTPRefusalStopsQueuedDelivery(afterClaim: Bool) async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(
    cache: PrivateInboxStore(directory: folder, service: service, protectedDataAvailable: { true }))
  guard case .account(let active) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = active.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.gmail)
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  let id = try #require(adapter.localMailboxes().connections.first).id
  let access = try adapter.drafts(account: account)
  let repository = DraftRepository(access)
  let outbox = try repository.outbox()
  var draft = Draft(connection: id, from: "work@example.invalid", updatedAt: 1)
  draft.to = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"to@example.invalid"}]"#.utf8))
  let revision = try await repository.create(draft, profile: "default")
  let accepted = #"""
    {"sendAs":[{"sendAsEmail":"same@example.invalid","isPrimary":true},
      {"sendAsEmail":"work@example.invalid","verificationStatus":"accepted"}]}
    """#
  google.gmailResponse = (200, Data(accepted.utf8))
  _ = try await outbox.admit(revision, profile: "default")
  try await expireUndoDelay(access)
  google.gmailReply = { url, body in
    #expect(url.path.hasSuffix("/settings/sendAs") && body == nil)
    if afterClaim && fixture.backend.claims[account.id] == nil { return (200, Data(accepted.utf8)) }
    return (afterClaim ? 403 : 401, Data())
  }
  store.deliveryAllowed = { true }
  await outbox.resume()
  outbox.pause()
  let entry = try await outbox.list(profile: "default").first
  #expect(entry?.state == .failed && entry?.problem == .authorization)
  #expect((fixture.backend.claims[account.id] != nil) == afterClaim)
}
