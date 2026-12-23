import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import Testing

@testable import PrivateInbox

// The same Inbox of 2,000 messages at three controlled providers. Message n arrives at minute n.
@MainActor private final class LongHistory {
  static let count = 2000
  // Every connection has saved these before its download stops. They leave during the relaunch,
  // and 200 changes are enough to rewrite saved Gmail and Microsoft segments.
  static let removed = 1501...1700
  let sync = SyncFixture()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let microsoft = SyntheticMicrosoftMailProvider()
  let imap = ControlledImap()
  private let service = "dev.unwired.history.tests.\(UUID().uuidString)"
  private var messages = Array((1...count).reversed())
  private(set) var relaunched = false
  // The history pages each provider was asked for.
  private var gmailPages = [String](), graphPages = [String]()
  var pages: [[String]] {
    // A completed IMAP pass checks its saved UIDs at the floor, UID 1.
    let imapPages = imap.requests().map(\.0).filter {
      $0.hasPrefix("history") && $0 != "history INBOX 1"
    }
    return [gmailPages, graphPages, imapPages]
  }

  init() {
    microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read"]
    microsoft.graphReply = graph
    imap.inbox = messages.map(Self.envelope)
  }

  func cleanup() {
    microsoft.graphReply = nil
    sync.cleanup()
    try? DeviceKeychain(service: service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }

  // Each launch opens the vault again. Only its files and Keychain items carry progress.
  func device(reopening previous: RegistrationStore? = nil) throws
    -> (RegistrationStore, AppleSession, SessionCoordinator)
  {
    let (store, adapter, session) = sync.device(
      reopening: previous,
      cache: PrivateInboxStore(
        directory: folder, service: service, protectedDataAvailable: { true }),
      microsoft: microsoft, imap: imap, smtp: ControlledSmtp())
    let google = try #require(store.provider as? SyntheticGoogleRegistrationProvider)
    google.gmailReply = { [self] url, _ in try gmail(url) }
    return (store, adapter, session)
  }

  func relaunch() {
    relaunched = true
    messages.removeAll(where: Self.removed.contains)
    imap.inbox = messages.map(Self.envelope)
    imap.failure = nil
  }

  private static func envelope(_ id: Int) -> ImapEnvelope {
    ImapEnvelope(
      uid: UInt32(id), flags: ["\\Seen"], received: Double(id) * 60_000, sent: nil, size: 120,
      sender: "Synthetic Sender", address: "sender@example.invalid", subject: "Message \(id)",
      recipients: [], messageId: nil, references: [], contentTypes: [], listIds: [])
  }

  private static func received(_ id: Int) -> String {
    Date(timeIntervalSince1970: Double(id) * 60).ISO8601Format(
      .init(includingFractionalSeconds: true))
  }

  private func json(_ value: Any) throws -> (Int, Data) {
    (200, try JSONSerialization.data(withJSONObject: value))
  }

  private func gmail(_ url: URL) throws -> (Int, Data) {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func query(_ name: String) -> String? { items.first { $0.name == name }?.value }
    let name = url.lastPathComponent
    switch name {
    case "profile":
      return try json([
        "emailAddress": "same@example.invalid", "historyId": "1", "messagesTotal": messages.count,
      ])
    case "labels": return try json(["labels": [Any]()])
    case "history":
      guard relaunched, query("startHistoryId") == "1" else {
        return try json(["historyId": relaunched ? "2" : "1"])
      }
      let left = Self.removed.map { ["message": ["id": String($0)]] }
      return try json(["historyId": "2", "history": [["id": "2", "messagesDeleted": left]]])
    case "messages":
      let token = query("pageToken")
      if query("labelIds") == nil { gmailPages.append(token ?? "") }
      let older = messages.filter { $0 <= token.flatMap(Int.init) ?? .max }
      let size = try #require(query("maxResults").flatMap(Int.init))
      var reply: [String: Any] = ["messages": older.prefix(size).map { ["id": String($0)] }]
      if older.count > size { reply["nextPageToken"] = String(older[size]) }
      return try json(reply)
    default:
      let id = try #require(Int(name))
      // The connection drops halfway through the seventh history page.
      if !relaunched && id <= 1350 { throw URLError(.networkConnectionLost) }
      return try json([
        "id": name, "threadId": name, "internalDate": String(id * 60_000), "labelIds": ["INBOX"],
        "payload": ["headers": [["name": "Subject", "value": "Message \(id)"]]],
      ])
    }
  }

  private func graph(_ method: String, _ url: URL, _ body: Data?) throws -> (Int, Data) {
    #expect(method == "GET" && body == nil)
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func query(_ name: String) -> String? { items.first { $0.name == name }?.value }
    let path = url.path.split(separator: "/").dropFirst(2).map(String.init)
    guard path.first == "mailFolders" else { throw RegistrationError.unavailable }
    guard path.count > 1 else { return try json(["value": [Any]()]) }
    let listed = path[1] == "inbox" ? messages : []
    if path.count == 2 {
      return try json(["id": "Folder-\(path[1])", "totalItemCount": listed.count])
    }
    let root = "https://graph.microsoft.com/v1.0/me/" + path.prefix(3).joined(separator: "/")
    if path.count == 3 {
      let until = query("$filter")?.split(separator: " ").last.map(String.init)
      let size = try #require(query("$top").flatMap(Int.init))
      if path[1] == "inbox" && size == 50 {
        graphPages.append(until ?? "")
        if !relaunched && graphPages.count == 12 { throw URLError(.networkConnectionLost) }
      }
      let older = listed.filter { id in until.map { Self.received(id) <= $0 } ?? true }
      var reply: [String: Any] = [
        "value": older.prefix(size).map {
          ["id": String($0), "subject": "Message \($0)", "receivedDateTime": Self.received($0)]
        }
      ]
      if older.count > size { reply["@odata.nextLink"] = root + "?$skiptoken=\(older[size])" }
      return try json(reply)
    }
    // A removed message no longer answers.
    guard path[3] == "delta" else { return (404, Data()) }
    let left = relaunched && path[1] == "inbox" && query("$deltatoken") == "before"
    return try json([
      "value": left ? Self.removed.map { ["id": String($0), "@removed": [String: String]()] } : [],
      "@odata.deltaLink": root + "/delta?$deltatoken=" + (relaunched ? "after" : "before"),
    ])
  }
}

@Test @MainActor func longHistoriesResumeFromTheVaultAfterInterruption() async throws {
  let server = LongHistory()
  defer { server.cleanup() }
  let (store, adapter, session) = try server.device()
  guard case .account(let signedIn) = try await session.signIn(.google) else {
    Issue.record("Missing account")
    return
  }
  let account = signedIn.account
  let recovery = try #require(adapter.backupPrompt(account: account).recovery)
  _ = try await session.synchronize(.confirmBackup(String(recovery.suffix(4))), for: account)
  _ = try await session.authorize(.gmail)
  _ = try await session.authorize(.microsoft)
  let setup = IMAPSetup(
    address: "alex@example.invalid", host: "imap.example.invalid", port: 993,
    username: "alex", smtpHost: "smtp.example.invalid", smtpPort: 465, startTLS: false,
    smtpUsername: "")
  _ = try await session.connectIMAP(
    AppleSession.imapLogin(setup, password: "synthetic"), for: account)
  let connections = try adapter.localMailboxes().connections.map(\.id)
  try #require(connections.count == 3)

  func worker(_ adapter: AppleSession, _ connection: MailboxScope.Connection.ID) throws
    -> MailboxWorker
  {
    MailboxWorker(
      mailbox: try adapter.mailbox(account: account, connection: connection, profile: "default"),
      profile: "default")
  }
  func snapshot(_ worker: MailboxWorker) async throws -> MailboxWorker.Snapshot {
    let inbox = try await worker.open(profile: "default")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let snapshot = try #require(await snapshots.next())
    await worker.close(inbox)
    return snapshot
  }

  var saved = [MailboxScope.Connection.ID: Int]()
  for connection in connections {
    let worker = try worker(adapter, connection)
    try await worker.refresh(allowBackfill: { false })
    // The newest mail is usable before any history arrives.
    let first = try await snapshot(worker)
    #expect(first.rows.count == 200 && first.downloaded == 0 && !first.complete)
    // IMAP reads 500 messages at a time. Its connection drops after the second page.
    try await worker.backfillStep()
    try await worker.backfillStep()
    server.imap.failure = .offline
    await #expect(throws: MailboxFailure.unavailable) {
      while try await worker.backfillStep() {}
    }
    server.imap.failure = nil
    let stopped = try await snapshot(worker)
    #expect(stopped.downloaded >= 500 && !stopped.complete)
    saved[connection] = stopped.downloaded
  }

  let interrupted = server.pages
  server.relaunch()
  let (_, reopened, restarted) = try server.device(reopening: store)
  _ = try await restarted.restore(resuming: true)
  let workers = try connections.map { try worker(reopened, $0) }
  for (connection, worker) in zip(connections, workers) {
    let kept = try await snapshot(worker)
    #expect(kept.downloaded == saved[connection] && kept.rows.count == 200 && !kept.complete)
  }
  // The connections finish together, sharing one vault and one read budget.
  try await withThrowingTaskGroup(of: Void.self) { group in
    for worker in workers { group.addTask { try await worker.refresh() } }
    try await group.waitForAll()
  }

  let expected = (1...LongHistory.count).reversed().filter { !LongHistory.removed.contains($0) }
    .map { "Message \($0)" }
  for (connection, worker) in zip(connections, workers) {
    let finished = try await snapshot(worker)
    #expect(finished.downloaded == expected.count && finished.complete)
    let inbox = try await worker.open(profile: "default")
    var subjects = [String]()
    var page = 0
    while true {
      let rows = try await worker.historyPage(page, in: inbox)
      if rows.isEmpty { break }
      subjects += rows.map(\.message.subject)
      page += 1
    }
    #expect(subjects == expected)
    await worker.close(inbox)
    let files = try FileManager.default.contentsOfDirectory(
      at: server.folder.appending(path: "mailboxes/\(connection)/history"),
      includingPropertiesForKeys: nil)
    // Rewritten and interrupted pages leave no file behind.
    #expect(files.count == page)
    for file in files {
      #expect(try Data(contentsOf: file).range(of: Data("Message ".utf8)) == nil)
    }
  }
  // Each download resumes with the interrupted page and asks for no other page again.
  for (before, pages) in zip(interrupted, server.pages) {
    #expect(pages.dropFirst(before.count).first == before.last)
    #expect(pages.count == Set(pages).count + 1)
  }
}
