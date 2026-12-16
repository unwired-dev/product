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
    case "101":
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
  // The Swift Gmail reader currently consumes v2 bodies cached by the maintained path.
  _ = try await store.commitMessageBody(connection: connection, address: "same@example.invalid",
    generation: first.scope.generation, id: "101",
    admission: ["document": #"{"version":2,"id":"101","text":"Cached text"}"#,
      "tier": "opened", "protectedIds": [String]()])
  let inbox = try await first.open(profile: profile)
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  #expect(row.message.subject == "Encrypted test")
  gmail.offline = true
  #expect(try await first.reader(row, in: inbox).plainText == "Cached text")
  _ = try await first.archive(row, in: inbox)
  await first.close(inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await first.reconnect() }
  let encrypted = try Data(contentsOf: folder.appendingPathComponent("mailboxes/\(connection)/mailbox.enc"))
  #expect(encrypted.range(of: Data("Encrypted test".utf8)) == nil)

  let (reopened, restored, restart) = try device(store)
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
