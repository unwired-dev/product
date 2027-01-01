import AppleAdapters
import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
@testable import MessageEditor
import Testing
import UserNotifications

@testable import PrivateInbox

// The provider retains the upload when the client loses its reply. Sent becomes
// consistent later, and returns the header from that upload, never from the queue.
@MainActor private final class GmailBeta {
  let sync = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let service = "dev.unwired.gmail.tests.\(UUID().uuidString)"
  var offline = false
  var archives = 0
  var uploads = [String]()
  var sentChecks = 0
  var visible = false

  func cleanup() {
    sync.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }

  func device(reopening previous: RegistrationStore? = nil) throws
    -> (RegistrationStore, AppleSession, SessionCoordinator, SyntheticGoogleRegistrationProvider)
  {
    let (store, adapter, session) = sync.device(
      reopening: previous, cache: PrivateInboxStore(directory: folder, service: service))
    let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
    google.gmailReply = reply
    return (store, adapter, session, google)
  }

  private func reply(_ url: URL, body: Data?) throws -> (Int, Data) {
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
      #expect(
        try JSONDecoder().decode([String: [String]].self, from: #require(body)) == [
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
    case "messages" where url.query?.contains("q=Encrypted") == true:
      json = #"{"messages":[{"id":"101"}]}"#
    case "messages": json = "{}"
    case "202":
      let upload = try #require(uploads.first)
      let header = try #require(
        upload.components(separatedBy: "\r\n").first {
          $0.hasPrefix("Content-Type: multipart/mixed;")
        })
      let field = [
        "name": "Content-Type", "value": String(header.dropFirst("Content-Type: ".count)),
      ]
      return (
        200,
        try JSONSerialization.data(withJSONObject: ["id": "202", "payload": ["headers": [field]]])
      )
    default:
      Issue.record("Unexpected Gmail request")
      throw RegistrationError.unavailable
    }
    return (200, Data(json.utf8))
  }
}

@Test @MainActor func gmailFromRegistrationThroughDelivery() async throws {
  let gmail = GmailBeta()
  defer { gmail.cleanup() }
  let (store, adapter, session, google) = try gmail.device()
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  #expect(MacRegistration { try adapter.state() } == .setup(.account(signedIn)))
  let account = signedIn.account
  let grant = try await session.authorize(.gmail)
  guard case .account(let connected) = grant else {
    Issue.record("Missing Gmail connection")
    return
  }
  #expect(MacRegistration { try adapter.state() } == .inbox(connected))
  let recovery = try #require(try adapter.firstRecoveryKey(account: account))
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  #expect(try adapter.firstRecoveryKey(account: account) == nil)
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
  google.refreshFailure = URLError(.notConnectedToInternet)
  guard case .account(let cachedSession) = try await session.restore(resuming: true) else {
    Issue.record("Missing cache-only session")
    return
  }
  #expect(cachedSession.mailboxes.map(\.access) == [.cached])
  let requests = google.gmailRequests.count
  let renewals = google.refreshes
  await #expect(throws: MailboxFailure.unavailable) {
    try await first.presentation(row, in: inbox) { AppleRemoteImages() }
  }
  #expect(google.gmailRequests.count == requests && google.refreshes == renewals)
  google.refreshFailure = nil
  _ = try await session.restore(resuming: true)
  let matches = try await first.search("Encrypted", in: inbox)
  #expect(matches.map(\.message.id) == [row.message.id])
  let beforeOpen = google.gmailRequests.count
  let reader = try await first.presentation(try #require(matches.first), in: inbox) {
    AppleRemoteImages()
  }
  #expect(reader.body.plainText == "Café")
  let attachment = try #require(reader.attachments.first)
  #expect(
    attachment.name == "report.pdf" && attachment.mimeType == "application/pdf"
      && attachment.size == 3)
  #expect(google.gmailRequests.count == beforeOpen + 2)
  let file = try await reader.download(at: 0)
  let mailbox = try adapter.mailbox(account: account, connection: connection, profile: profile)
  let url = try await mailbox.exportURL(file)
  #expect(try Data(contentsOf: url) == Data([0, 254, 255]))
  try await mailbox.discard(file)
  await reader.close()
  await first.close(inbox)
  let bodies = gmail.folder.appending(path: "mailboxes/\(connection)/bodies")
  let files = try FileManager.default.contentsOfDirectory(
    at: bodies, includingPropertiesForKeys: nil)
  let ciphertext = try Data(contentsOf: #require(files.first))
  #expect(ciphertext.range(of: Data("Café".utf8)) == nil)
  #expect(ciphertext.range(of: Data("report.pdf".utf8)) == nil)

  gmail.offline = true
  let (saved, local, launchReader, provider) = try gmail.device(reopening: store)
  provider.refreshFailure = URLError(.notConnectedToInternet)
  _ = try await launchReader.restore()
  let restoredReader = try worker(local)
  let reopenedInbox = try await restoredReader.open(profile: profile)
  var rows = reopenedInbox.snapshots.makeAsyncIterator()
  let cached = try #require(await rows.next()?.rows.first)
  let reads = provider.gmailRequests.count
  let refreshes = provider.refreshes
  let offlineReader = try await restoredReader.presentation(cached, in: reopenedInbox) {
    AppleRemoteImages()
  }
  #expect(offlineReader.body.plainText == "Café" && offlineReader.attachments == [attachment])
  #expect(provider.gmailRequests.count == reads && provider.refreshes == refreshes)
  await offlineReader.close()
  // Restore authorization before queueing. The Gmail transport is still offline.
  provider.refreshFailure = nil
  _ = try await launchReader.restore(resuming: true)
  _ = try await restoredReader.archive(cached, in: reopenedInbox)
  await restoredReader.close(reopenedInbox)
  await #expect(throws: MailboxFailure.unavailable) { try await restoredReader.reconnect() }
  let encrypted = try Data(
    contentsOf: gmail.folder.appending(path: "mailboxes/\(connection)/mailbox.enc"))
  #expect(encrypted.range(of: Data("Encrypted test".utf8)) == nil)

  let (reopened, restored, restart, _) = try gmail.device(reopening: saved)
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
  gmail.sync.backend.offline = true
  now = queued.sendAt
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: profile).first?.state == .queued)
  #expect(gmail.sync.backend.claims.isEmpty && gmail.uploads.isEmpty)
  gmail.sync.backend.offline = false
  let (retryStore, retryAdapter, retrySession, _) = try gmail.device(reopening: reopened)
  _ = try await retrySession.restore()
  let retry = try DraftRepository(retryAdapter.drafts(account: account)).outbox()
  #expect(try await retry.list(profile: profile).first?.state == .queued)
  await retry.resume()
  retry.pause()
  #expect(try await retry.list(profile: profile).first?.state == .unknown)
  #expect(gmail.sync.backend.claims[account.id]?.count == 1 && gmail.sentChecks == 1)
  let upload = try #require(gmail.uploads.first)
  let lines = upload.components(separatedBy: "\r\n")
  #expect(lines.contains("Content-Type: message/rfc822"))
  #expect(lines.contains("From: same@example.invalid"))
  #expect(lines.contains("To: to@example.invalid"))
  #expect(lines.contains("Cc: copy@example.invalid"))
  #expect(lines.contains("Bcc: blind@example.invalid"))
  #expect(lines.contains { $0.hasPrefix("Content-Type: multipart/alternative;") })
  #expect(lines.contains("Content-Type: text/plain; charset=UTF-8"))
  #expect(lines.contains("Content-Type: text/html; charset=UTF-8"))
  #expect(lines.contains(Data("Last edit".utf8).base64EncodedString()))
  #expect(lines.contains(#"Content-Disposition: attachment; filename="sample.bin""#))
  #expect(lines.contains(bytes.base64EncodedString()))

  let (unknownStore, again, launch, _) = try gmail.device(reopening: retryStore)
  _ = try await launch.restore()
  let disk = try again.drafts(account: account)
  let resumed = try DraftRepository(disk).outbox()
  #expect(try await resumed.list(profile: profile).first?.state == .unknown)
  gmail.visible = true
  await resumed.resume()
  resumed.pause()
  #expect(try await resumed.list(profile: profile).isEmpty)

  let (_, final, relaunch, _) = try gmail.device(reopening: unknownStore)
  _ = try await relaunch.restore()
  let repository = try DraftRepository(final.drafts(account: account))
  let settled = try repository.outbox()
  await settled.resume()
  settled.pause()
  let sent = try await repository.read().document.sent
  #expect(sent.map(\.id) == [queued.id] && sent.first?.message == "202")
  #expect(try await settled.list(profile: profile).isEmpty)
  #expect(gmail.uploads.count == 1 && gmail.sentChecks == 2)
}

@Test @MainActor func gmailRejectsBodyAfterProfileMove() async throws {
  let gmail = GmailBeta()
  defer { gmail.cleanup() }
  let (store, adapter, session, google) = try gmail.device()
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
        "owners": [
          [
            "record": local.record, "epoch": epoch, "profile": "work", "version": 1,
            "updatedAt": 1.0,
          ]
        ],
      ])
    } catch { Issue.record(error) }
  }
  await #expect(throws: MailboxFailure.invalidated) { try await worker.reader(row, in: inbox) }
  let moved = try adapter.mailbox(account: account, connection: local.id, profile: "work")
  #expect(try await moved.body(id: row.message.id, readOnly: true) == nil)
  #expect(google.gmailRequests.last?.query == "format=full")
}

#if os(iOS)
  // Lets the system list alerts while the test host is open, as it does for an app in the background.
  private final class ListedAlerts: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
      _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { .list }
  }

  // Alerts depend on synchronized rules, and neither case has a current Product Sign-In to read them
  // (#4895). A push to an app still in memory reuses its runtime, which renews no Google sign-in. Sign
  // in with Apple can't renew one after a relaunch.
  @Test(arguments: [ProductProvider.google, .apple], ["allowed", "muted", "hidden"]) @MainActor
  func pushWithoutACurrentSignIn(provider: ProductProvider, mailbox choice: String) async throws {
    let center = UNUserNotificationCenter.current()
    let listed = ListedAlerts()
    center.delegate = listed
    // Provisional permission asks nothing.
    #expect(try await center.requestAuthorization(options: [.alert, .provisional]))
    let gmail = GmailBeta()
    defer { gmail.cleanup() }
    var delivered = false
    var failures = [any Error]()
    func device(reopening previous: RegistrationStore? = nil) throws
      -> (RegistrationStore, AppleSession, SessionCoordinator)
    {
      let (store, adapter, session, google) = try gmail.device(reopening: previous)
      let reply = try #require(google.gmailReply)
      google.gmailReply = { url, body in
        switch url.lastPathComponent {
        case "history" where !delivered: return (200, Data(#"{"historyId":"1"}"#.utf8))
        case "101":
          let (status, data) = try reply(url, body)
          let message = String(decoding: data, as: UTF8.self)
          return (status, Data(message.replacing(#"["INBOX"]"#, with: #"["INBOX","UNREAD"]"#).utf8))
        default: return try reply(url, body)
        }
      }
      return (store, adapter, session)
    }
    var (store, adapter, session) = try device()
    guard case .account(let signedIn) = try await session.signIn(provider) else {
      Issue.record("Missing account")
      return
    }
    let account = signedIn.account
    let key = try #require(try adapter.firstRecoveryKey(account: account))
    _ = try await session.synchronize(.confirmBackup(String(key.suffix(4))), for: account)
    _ = try await session.authorize(.gmail)
    let connection = try #require(adapter.localMailboxes().connections.first).id
    func runtime() throws -> RefreshCoordinator {
      let mailbox = try adapter.mailbox(
        account: account, connection: connection, profile: "default")
      let outbox = try session.outbox { try DraftRepository(adapter.drafts(account: account)) }
      let policy = NotificationPolicy(
        adapter, account: account, drafts: outbox.repository, failed: { failures.append($0) }
      ) { key, _ in key }
      return RefreshCoordinator(
        outbox: outbox,
        workers: [
          MailboxWorker(
            mailbox: mailbox, profile: "default",
            arrived: { await policy.arrived($0, in: mailbox.scope) })
        ],
        hold: { _ in false }, release: {}, route: { $0 == "route" ? connection : nil },
        reconcile: { _ in })
    }
    if choice != "muted" {
      let scope = try adapter.mailbox(
        account: account, connection: connection, profile: "default"
      ).scope
      _ = try await adapter.notificationChoice(in: scope, change: (true, 0))
    }
    if choice == "hidden" {
      let section = "sectionShown:" + connection.rawValue
      _ = try await store.draftSync(owner: account.id).writeRecord(
        InboxPreferencesRecord(
          id: "default", version: 1,
          content: #"{"profile":"default","fields":{"\#(section)":{"value":false,"at":1}}}"#),
        expected: nil)
    }

    var running = try runtime()
    defer { running.retire() }
    #expect(await running.handleWake(.foreground) == .synchronized)
    running.suspend()
    if provider == .google {
      store.session?.tokenExpiresAt = Date().timeIntervalSince1970 - 1
    } else {
      running.retire()
      (store, adapter, session) = try device(reopening: store)
      _ = try await session.restore(routed: connection)
      #expect(store.session == nil)
      running = try runtime()
    }
    delivered = true
    #expect(await running.handleWake(.push("route")) == .synchronized)

    #expect(failures.isEmpty)
    let alerts = await center.deliveredNotifications().map(\.request).filter {
      $0.content.userInfo["connection"] as? String == connection.rawValue
    }
    #expect(alerts.map(\.content.body) == (choice == "allowed" ? ["Encrypted test"] : []))
    center.removeAllDeliveredNotifications()
  }
#endif
