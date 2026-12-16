import Foundation
import MailDomain
import MailEngine
import Testing

// The provider accepts duplicate COPY and APPEND. Only the worker and Outbox
// prevent repeats. A new worker sees just the encrypted-store contract.
actor IMAPFixture: IMAPTransport, GmailHistoryStore {
  nonisolated let scope = MailboxScope(account: "a", connection: "imap", epoch: "original", generation: "session")
  nonisolated let isIMAP = true
  private var document: String?
  private var revision = 0
  private var files = [String: String]()
  private var validity = 7
  private var mode = "MOVE"
  private var closed = 0
  private var idle = false
  private var sent = 0
  private var ambiguous = false
  private(set) var changes = [String]()

  func reset() { validity += 1 }
  func useCopy() { mode = "UIDPLUS" }
  func copies(_ count: Int) { sent = count }
  func duplicateRole() { ambiguous = true }
  func waiting() -> Bool { idle }
  func closes() -> Int { closed }

  func read() -> MailboxDocument {
    MailboxDocument(revision: .init(scope: scope, number: revision), document: document, cacheOnly: false)
  }

  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure) -> MailboxRevision {
    guard expectedRevision == read().revision else { throw .conflict }
    revision += 1
    self.document = document
    return read().revision
  }

  func segment(_ name: String) throws(MailboxFailure) -> String {
    guard let file = files[name] else { throw .unavailable }
    return file
  }

  func commit(document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>) throws(MailboxFailure) -> MailboxRevision
  {
    let next = try commit(document: document, expectedRevision: expectedRevision)
    files.merge(segments) { _, value in value }
    files = files.filter { keep.contains($0.key) }
    return next
  }

  func closeIMAP(_ session: String) { closed += 1 }

  func imap(_ request: IMAPRequest, session: String) async throws -> Data {
    func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    let row: [String: Any] = ["uid": 3, "flags": [], "received": 2000, "sender": "Pat", "address": "pat@example.org",
      "subject": "status", "recipients": ["sam@example.org"]]
    switch request {
    case .open: return try json(["session": "live"])
    case .capabilities: return try json(["capabilities": [mode, "idle"]])
    case .list:
      var folders: [[String: Any]] = [
        ["name": "inbox", "attributes": []], ["name": "Saved", "attributes": ["\\Archive"]],
        ["name": "Filed", "attributes": ["\\Sent"]], ["name": "Bin", "attributes": ["\\Trash"]],
        ["name": "Other", "attributes": ["\\Sent", "\\Noselect"]],
      ]
      if ambiguous { folders.append(["name": "Second", "attributes": ["\\Sent"]]) }
      return try json(["folders": folders, "skippable": []])
    case .examine(let name), .select(let name):
      return try json(["uidValidity": name == "Saved" ? 9 : validity, "uidNext": 4, "messages": 450])
    case .from: return try json(["messages": []])
    case .newest(let count, _):
      #expect(count == 200)
      return try json(["messages": [row]])
    case .envelopes(let uids):
      #expect(uids == [3])
      return try json(["messages": [row]])
    case .history(let folder, _, _, _):
      return try json(["uidValidity": folder == "Saved" ? 9 : validity, "uidNext": 4, "total": 1,
        "messages": [row], "below": 1, "present": []])
    case .search(let folder, let text, let fields):
      #expect(text == "status before:2026-02-30")
      #expect(fields.map(\.key) == ["from", "since"])
      #expect(fields.map(\.value) == ["pat", "2026-01-01"])
      #expect(["INBOX", "Filed", "Saved"].contains(folder))
      return try json(["uidValidity": folder == "Saved" ? 9 : validity, "uids": [3], "total": 1])
    case .sent(let folder, _):
      #expect(folder == "Filed")
      return try json(["uidValidity": 8, "uids": Array(0..<min(sent, 2)).map { $0 + 1 }, "total": sent])
    case .idle:
      idle = true
      try await Task.sleep(for: .seconds(600))
      throw MailboxFailure.unavailable
    case .flags(let uids): return try json(["flags": [["uid": uids[0], "flags": []]]])
    case .move:
      changes.append("move")
      throw MailboxFailure.unavailable
    case .copy:
      changes.append("copy")
      return try json(["uidValidity": 9, "uid": 20])
    case .mark(let uid, .deleted, _):
      changes.append("delete \(uid)")
      if changes.count == 2 { throw MailboxFailure.unavailable }
    case .mark: changes.append("flag")
    case .expunge(let uid): changes.append("expunge \(uid)")
    }
    return try json([:])
  }
}

@Test(.timeLimit(.minutes(1))) func imapResetSearchAndCancellation() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let snapshot = try #require(await updates.next())
  let row = try #require(snapshot.rows.first)
  #expect(snapshot.imapRoles["sent"] == "Filed")
  #expect(snapshot.downloaded == 4 && snapshot.complete)
  #expect(try await worker.historyPage(0, in: inbox).first?.message.id == "7.3.INBOX")
  #expect(try await worker.search("from:pat after:2026/01/01 status before:2026-02-30", in: inbox).count == 3)
  let before = await store.closes()
  let watch = Task { try await worker.watchIMAP() }
  while await !store.waiting() { await Task.yield() }
  watch.cancel()
  await #expect(throws: CancellationError.self) { try await watch.value }
  #expect(await store.closes() == before + 1)
  try await worker.organize(.read, row, in: inbox)
  await store.reset()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.historyPage(0, in: inbox).isEmpty)
  await #expect(throws: MailboxFailure.invalidated) { try await worker.imapID(row, in: inbox) }
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  let current = try #require(await updates.next())
  #expect(current.rows.first?.message.id == "8.3.INBOX" && current.pending == 0)
}

@Test(arguments: [true, false]) func imapInterruptedMove(copy: Bool) async throws {
  let store = IMAPFixture()
  if copy { await store.useCopy() }
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  let restarted = MailboxWorker(mailbox: store, profile: "personal")
  let reopened = try await restarted.open(profile: "personal")
  var results = reopened.snapshots.makeAsyncIterator()
  if copy {
    try await restarted.reconnect()
    #expect(await store.changes == ["copy", "delete 3", "delete 3", "expunge 3"])
    #expect(await results.next()?.pending == 0)
  } else {
    let token = try #require(await results.next()?.blocked)
    await #expect(throws: MailboxFailure.unavailable) { try await restarted.reconnect() }
    await #expect(throws: MailboxFailure.invalidated) { try await restarted.recover(token, .retry) }
    try await restarted.recover(token, .discard)
    #expect(await store.changes == ["move"])
    #expect(await results.next()?.pending == 0)
  }
}

#if os(macOS)
  // Rollback must preserve the no-replay marker and the exact COPYUID even
  // if the maintained client is the next process to open the document.
  @Test func imapRollbackReadsTheInterruptedCopy() async throws {
    let store = IMAPFixture()
    await store.useCopy()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await updates.next()?.rows.first)
    _ = try await worker.archive(row, in: inbox)
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    let text = try #require(await store.read().document)
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../packages/mail-core")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL = root.standardizedFileURL
    process.arguments = ["node", "--input-type=module", "-e", """
      import {readFileSync} from 'node:fs'
      import {deepStrictEqual, strictEqual} from 'node:assert'
      import * as Effect from 'effect/Effect'
      import {decodeDocument} from './src/imap-model.ts'
      const document = Effect.runSync(decodeDocument(readFileSync(0, 'utf8')))
      strictEqual(document.history.length, 4)
      strictEqual(document.pending[0].attempts, 1)
      deepStrictEqual(document.pending[0].copied, {uidValidity: 9, uid: 20})
      """]
    let input = Pipe()
    process.standardInput = input
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
  }
#endif
