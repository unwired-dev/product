import AppleAdapters
import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
import Testing

@testable import PrivateInbox

// The provider retains the upload when the client loses its reply. Sent becomes
// consistent later, and returns the header from that upload, never from the queue.
@MainActor private final class GmailBeta {
  var offline = false
  var archives = 0
  var uploads = [String]()
  var sentChecks = 0
  var visible = false

  func reply(_ url: URL, body: Data?) throws -> (Int, Data) {
    guard !offline else {
      #expect(body == nil)
      throw RegistrationError.unavailable
    }
    let json: String
    switch url.lastPathComponent {
    case "profile": json = #"{"emailAddress":"same@example.invalid","historyId":"1"}"#
    case "labels": json = #"{"labels":[]}"#
    case "history":
      #expect(url.query?.contains("startHistoryId=1&") == true)
      json = #"{"historyId":"2","history":[{"id":"2","messagesAdded":[{"message":{"id":"101"}}]}]}"#
    case "101" where url.query == "format=full":
      json = """
        {"id":"101","threadId":"2","internalDate":"1000","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/plain","headers":[{"name":"Content-Type","value":"text/plain; charset=iso-8859-1"}],
           "body":{"attachmentId":"body_1","size":4}},
          {"mimeType":"application/pdf","filename":"report.pdf","body":{"attachmentId":"file_1","size":3}}
        ]}}
        """
    case "body_1":
      #expect(url.path.hasSuffix("/messages/101/attachments/body_1"))
      json = #"{"size":4,"data":"Q2Fm6Q=="}"#
    case "file_1":
      #expect(url.path.hasSuffix("/messages/101/attachments/file_1"))
      json = #"{"size":3,"data":"AP7_"}"#
    case "101":
      #expect(url.query?.contains("format=metadata") == true)
      json = """
        {"id":"101","threadId":"2","internalDate":"1000","labelIds":["INBOX"],
        "payload":{"headers":[{"name":"Subject","value":"Encrypted test"},{"name":"From","value":"to@example.invalid"}]}}
        """
    case "modify":
      #expect(url.path.hasSuffix("/messages/101/modify"))
      #expect(try JSONDecoder().decode([String: [String]].self, from: #require(body)) == [
        "addLabelIds": [], "removeLabelIds": ["INBOX"],
      ])
      archives += 1
      json = #"{"id":"101","threadId":"2","labelIds":[]}"#
    case "send":
      uploads.append(String(decoding: try #require(body), as: UTF8.self))
      throw URLError(.networkConnectionLost)
    case "messages" where url.query?.contains("labelIds=SENT") == true:
      sentChecks += 1
      json = visible ? #"{"messages":[{"id":"202"}]}"# : "{}"
    case "messages": json = "{}"
    case "202":
      let upload = try #require(uploads.first)
      let header = try #require(upload.components(separatedBy: "\r\n").first { $0.hasPrefix("Content-Type: multipart/mixed;") })
      let field = ["name": "Content-Type", "value": String(header.dropFirst("Content-Type: ".count))]
      return (200, try JSONSerialization.data(withJSONObject: ["id": "202", "payload": ["headers": [field]]]))
    default:
      Issue.record("Unexpected Gmail request")
      throw RegistrationError.unavailable
    }
    return (200, Data(json.utf8))
  }
}

@Test @MainActor func gmailFromRegistrationThroughDelivery() async throws {
  let fixture = SyncFixture()
  let gmail = GmailBeta()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let service = "dev.unwired.gmail.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  func device(_ previous: RegistrationStore? = nil) throws -> (RegistrationStore, AppleSession, SessionCoordinator) {
    let result = fixture.device(reopening: previous, cache: PrivateInboxStore(directory: folder, service: service))
    let google = try #require(result.0.provider as? SyntheticGoogleRegistrationProvider)
    google.gmailReply = gmail.reply
    result.0.deliveryAllowed = { true }
    return result
  }

  let (store, adapter, session) = try device()
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.gmail)
  let connection = try #require(adapter.localMailboxes().connections.first).id
  let profile = "default"
  func worker(_ adapter: AppleSession) throws -> MailboxWorker {
    let mailbox = try adapter.mailbox(account: account, connection: connection, profile: profile)
    return MailboxWorker(mailbox: mailbox, profile: profile)
  }
  let first = try worker(adapter)
  try await first.refresh(allowBackfill: { false })
  let inbox = try await first.open(profile: profile)
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  #expect(row.message.subject == "Encrypted test")
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  let requests = google.gmailRequests.count
  let renewals = google.refreshes
  try store.markMailbox(connection, access: "cached")
  await #expect(throws: MailboxFailure.unavailable) { try await first.presentation(row, in: inbox) { AppleRemoteImages() } }
  #expect(google.gmailRequests.count == requests && google.refreshes == renewals)
  store.cacheOnlyMailboxes.remove(connection)
  store.verifiedMailboxes.insert(connection)

  let reader = try await first.presentation(row, in: inbox) { AppleRemoteImages() }
  #expect(reader.body.plainText == "Café")
  let attachment = try #require(reader.attachments.first)
  #expect(attachment.name == "report.pdf" && attachment.mimeType == "application/pdf" && attachment.size == 3)
  #expect(google.gmailRequests.count == requests + 2)
  let file = try await reader.download(at: 0)
  let mailbox = try adapter.mailbox(account: account, connection: connection, profile: profile)
  let url = try await mailbox.exportURL(file)
  #expect(try Data(contentsOf: url) == Data([0, 254, 255]))
  try await mailbox.discard(file)
  await reader.close()
  await first.close(inbox)
  let bodies = folder.appendingPathComponent("mailboxes/\(connection)/bodies")
  let files = try FileManager.default.contentsOfDirectory(at: bodies, includingPropertiesForKeys: nil)
  let ciphertext = try Data(contentsOf: #require(files.first))
  #expect(ciphertext.range(of: Data("Café".utf8)) == nil)
  #expect(ciphertext.range(of: Data("report.pdf".utf8)) == nil)

  gmail.offline = true
  let (saved, local, launchReader) = try device(store)
  _ = try await launchReader.restore()
  let restoredReader = try worker(local)
  let reopenedInbox = try await restoredReader.open(profile: profile)
  var rows = reopenedInbox.snapshots.makeAsyncIterator()
  let cached = try #require(await rows.next()?.rows.first)
  let provider = try #require(saved.provider as? SyntheticGoogleRegistrationProvider)
  let reads = provider.gmailRequests.count
  let offlineReader = try await restoredReader.presentation(cached, in: reopenedInbox) { AppleRemoteImages() }
  #expect(offlineReader.body.plainText == "Café" && offlineReader.attachments == [attachment])
  #expect(provider.gmailRequests.count == reads)
  await offlineReader.close()
  _ = try await restoredReader.archive(cached, in: reopenedInbox)
  await restoredReader.close(reopenedInbox)
  await #expect(throws: MailboxFailure.unavailable) { try await restoredReader.reconnect() }
  let encrypted = try Data(contentsOf: folder.appendingPathComponent("mailboxes/\(connection)/mailbox.enc"))
  #expect(encrypted.range(of: Data("Encrypted test".utf8)) == nil)

  let (reopened, restored, restart) = try device(saved)
  _ = try await restart.restore()
  let second = try worker(restored)
  let window = try await second.open(profile: profile)
  var updates = window.snapshots.makeAsyncIterator()
  let pending = try #require(await updates.next())
  #expect(pending.pending == 1 && pending.rows.isEmpty)
  gmail.offline = false
  try await second.reconnect()
  try await second.reconnect()
  let result = try #require(await updates.next())
  #expect(result.pending == 0 && result.rows.isEmpty && gmail.archives == 1)
  await second.close(window)

  let access = try restored.drafts(account: account)
  let drafts = DraftRepository(access)
  let delivery = try #require(access as? any DeliveryOperations)
  var now = 1_000.0
  let outbox = OutboxProcessor(drafts, delivery: delivery, now: { now })
  let sender = Draft.Sender(connection: connection, address: "same@example.invalid")
  let draft = try await drafts.create(sender.message(), profile: profile)
  let edit = try await drafts.open(id: draft.draft.id, profile: profile)
  let composer = ComposerModel(session: edit, senders: [sender]) { saved in
    _ = try await outbox.admit(saved, profile: profile)
  }
  composer.editor.mount()
  composer.enter(row.message.address, in: .to)
  composer.enter("copy@example.invalid", in: .cc)
  composer.enter("blind@example.invalid", in: .bcc)
  let bytes = Data([0, 1, 254, 255])
  await composer.attach(DraftAsset(name: "sample.bin", type: "application/octet-stream")) { bytes }
  #if os(macOS)
    composer.editor.view.string = "Last edit"
  #else
    composer.editor.view.text = "Last edit"
  #endif
  await composer.perform(.send)
  try #require(composer.closed)
  let entry = try #require(try await outbox.list(profile: profile).first)
  #expect(entry.state == .waiting && entry.sendAt == now + 10_000)
  let undone = try await outbox.undo(entry, profile: profile)
  #expect(undone == composer.draft && gmail.uploads.isEmpty)
  let revision = try #require(try await drafts.list(profile: profile).first)
  let queued = try await outbox.admit(revision, profile: profile)
  fixture.backend.offline = true
  now = queued.sendAt
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: profile).first?.state == .queued)
  #expect(fixture.backend.claims.isEmpty && gmail.uploads.isEmpty)
  fixture.backend.offline = false
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: profile).first?.state == .unknown)
  #expect(fixture.backend.claims[account.id]?.count == 1 && gmail.sentChecks == 1)
  let upload = try #require(gmail.uploads.first)
  let lines = upload.components(separatedBy: "\r\n")
  #expect(lines.contains("Content-Type: message/rfc822"))
  #expect(lines.contains("From: same@example.invalid"))
  #expect(lines.contains("To: to@example.invalid"))
  #expect(lines.contains("Cc: copy@example.invalid"))
  #expect(lines.contains("Bcc: blind@example.invalid"))
  #expect(lines.contains(Data("Last edit".utf8).base64EncodedString()))
  #expect(lines.contains(#"Content-Disposition: attachment; filename="sample.bin""#))
  #expect(lines.contains(bytes.base64EncodedString()))

  let (_, again, launch) = try device(reopened)
  _ = try await launch.restore()
  let disk = try again.drafts(account: account)
  let resumed = try DraftRepository(disk).outbox()
  #expect(try await resumed.list(profile: profile).first?.state == .unknown)
  gmail.visible = true
  await resumed.resume()
  resumed.pause()
  #expect(try await resumed.list(profile: profile).isEmpty)
  let text = try #require(try await disk.read().document)
  let document = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  let sent = try #require(document["sent"] as? [[String: Any]])
  #expect(sent.first?["id"] as? String == entry.id && sent.first?["message"] as? String == "202")
  #expect(gmail.uploads.count == 1 && gmail.sentChecks == 2)
}

@Test @MainActor func gmailRejectsBodyAfterProfileMove() async throws {
  let fixture = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let service = "dev.unwired.gmail.tests.\(UUID().uuidString)"
  defer {
    fixture.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }
  let (store, adapter, session) = fixture.device(cache: PrivateInboxStore(directory: folder, service: service))
  let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
  google.gmailReply = GmailBeta().reply
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  _ = try await session.authorize(.gmail)
  let account = signedIn.account
  let local = try #require(adapter.localMailboxes().connections.first)
  let epoch = try #require(local.epoch)
  let mailbox = try adapter.mailbox(account: account, connection: local.id, profile: "default")
  let worker = MailboxWorker(mailbox: mailbox, profile: "default")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "default")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  google.beforeGmail = {
    do {
      try store.recordProfiles([
        "profiles": [["id": "work", "name": "Work", "version": 1, "updatedAt": 1.0]],
        "owners": [["record": local.record, "epoch": epoch, "profile": "work", "version": 1, "updatedAt": 1.0]],
      ])
    } catch { Issue.record(error) }
  }
  await #expect(throws: MailboxFailure.invalidated) { try await worker.reader(row, in: inbox) }
  let moved = try adapter.mailbox(account: account, connection: local.id, profile: "work")
  #expect(try await moved.body(id: row.message.id, readOnly: true) == nil)
  #expect(google.gmailRequests.last?.query == "format=full")
}
