import Foundation
import MailDomain
@testable import MailEngine
import Testing

// Counts UIDs once for the whole account, as Seznam does: a moved message keeps its UID, so it
// arrives below the UIDNEXT that its new folder reported before.
private actor KeptUIDServer: IMAPTransport, GmailHistoryStore {
  nonisolated let scope = MailboxScope(
    account: "a", connection: "imap", epoch: "original", generation: "session",
    profile: "personal")
  nonisolated let isIMAP = true
  nonisolated let imapChoices = [String: String]()
  // Whether MOVE names the UID in COPYUID.
  let names: Bool
  // Messages that a folder counts but never lists.
  let unlisted: Int
  // How many messages a page of history lists. The vault lists 500.
  let limit: Int
  private var folders: [String: Set<UInt32>]
  private var next: UInt32
  private(set) var pages = 0
  private(set) var segmentReads = 0
  private var readable = true
  // How many of the next segment reads fail.
  var failures = 0
  func fail(_ count: Int) { failures = count }
  // What happens after each page of the next reread of a folder.
  private var steps: (folder: String, next: [Step]) = ("", [])
  typealias Step = @Sendable (isolated KeptUIDServer) -> Void
  private(set) var documents = [String]()
  // Messages whose sender named no Message-ID.
  private var nameless = Set<UInt32>()
  // The UIDs of each answered envelope read.
  private(set) var envelopeReads = [[UInt32]]()
  // How many more envelope reads are answered.
  private var answers = Int.max
  func answer(_ count: Int) { answers = count }
  private var selected = [IMAPSession.ID: String]()
  private var saved: (revision: Int, document: String?) = (0, nil)
  private(set) var files = [String: String]()

  init(_ folders: [String: Set<UInt32>], names: Bool = true, unlisted: Int = 0, limit: Int = 100) {
    self.folders = folders
    self.names = names
    self.unlisted = unlisted
    self.limit = limit
    next = (folders.values.joined().max() ?? 0) + 1
  }

  /// Opens what another app saved on this device.
  func open(_ document: String, files: [String: String], nameless: Set<UInt32>) {
    saved = (saved.revision + 1, document)
    self.files = files
    self.nameless = nameless
  }

  /// A move by another mail client.
  func move(_ uid: UInt32, from: String, to: String) {
    folders[from]?.remove(uid)
    folders[to]?.insert(uid)
  }

  func afterPages(of folder: String, _ next: [Step]) { steps = (folder, next) }

  func setReadable(_ value: Bool) { readable = value }

  func read() -> MailboxDocument {
    .init(
      revision: .init(scope: scope, number: saved.revision), document: saved.document,
      cacheOnly: false)
  }

  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  {
    guard expectedRevision == read().revision else { throw .conflict }
    saved = (saved.revision + 1, document)
    documents.append(document)
    return read().revision
  }

  func segment(_ name: String) throws(MailboxFailure) -> String {
    segmentReads += 1
    if failures > 0 {
      failures -= 1
      throw .unavailable
    }
    guard readable, let file = files[name] else { throw .unavailable }
    return file
  }

  func commit(
    document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>
  ) throws(MailboxFailure) -> MailboxRevision {
    let revision = try commit(document: document, expectedRevision: expectedRevision)
    files = files.merging(segments) { $1 }.filter { keep.contains($0.key) }
    return revision
  }

  func closeIMAP(_ session: IMAPSession.ID) { selected[session] = nil }

  func imap(_ request: IMAPRequest, session: IMAPSession.ID?) throws -> Data {
    func json(_ value: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: value)
    }
    func rows(_ uids: some Sequence<UInt32>) -> [[String: Any]] {
      uids.map {
        var row: [String: Any] = [
          "uid": $0, "flags": [String](), "received": Int($0) * 1000, "sender": "Pat",
          "address": "pat@example.org", "subject": "\($0)", "recipients": [String](),
        ]
        if !nameless.contains($0) { row["messageId"] = "<\($0)@example.org>" }
        return row
      }
    }
    var open: Set<UInt32> { session.flatMap { selected[$0] }.flatMap { folders[$0] } ?? [] }
    switch request {
    case .open: return try json(["session": UUID().uuidString])
    case .capabilities: return try json(["capabilities": ["MOVE", "UIDPLUS"]])
    case .list:
      let roles = ["Archive": "\\Archive", "Spam": "\\Junk", "Trash": "\\Trash"]
      return try json([
        "folders": folders.keys.sorted().map {
          ["name": $0, "attributes": roles[$0].map { [$0] } ?? []]
        }, "skippable": [String](),
      ])
    case .examine(let folder), .select(let folder):
      selected[try #require(session)] = folder
      return try json([
        "uidValidity": 7, "uidNext": next, "messages": open.count + unlisted,
      ])
    case .mark: return try json([:])
    case .newest(let count, let total):
      // As the vault does.
      guard (1...200).contains(count), total > 0 else { throw MailboxFailure.unavailable }
      return try json(["messages": rows(open.sorted().suffix(count))])
    case .from(let uid): return try json(["messages": rows(open.filter { $0 >= uid })])
    case .envelopes(let uids):
      // As the vault does.
      guard (1...200).contains(uids.count), answers > 0 else { throw MailboxFailure.unavailable }
      answers -= 1
      envelopeReads.append(uids)
      return try json(["messages": rows(uids.filter(open.contains))])
    case .flags(let uids):
      return try json([
        "flags": uids.filter(open.contains).map { ["uid": $0, "flags": [String]()] }
      ])
    case .move(let uid, let destination, _):
      move(uid, from: selected[try #require(session)] ?? "", to: destination)
      return try json(names ? ["uidValidity": 7, "uid": uid] : [:])
    case .history(let folder, let above, let below, let known):
      pages += 1
      defer {
        if folder == steps.folder, above < below ?? next, !steps.next.isEmpty {
          steps.next.removeFirst()(self)
        }
      }
      let held = folders[folder] ?? []
      let found = held.filter { $0 >= above && $0 < below ?? next }.sorted().suffix(limit)
      return try json([
        "uidValidity": 7, "uidNext": next, "total": held.count + unlisted,
        "messages": rows(found), "below": found.count == limit ? found.first ?? above : above,
        "present": known.filter(held.contains),
      ])
    default: throw MailboxFailure.unavailable
    }
  }
}

extension MailboxWorker {
  /// The UIDs that a view lists after it loaded so many pages of saved history.
  fileprivate func uids(_ view: MailboxSelection, in inbox: Inbox, pages: Int = 1) async throws
    -> [UInt32]
  {
    try await saved(view, in: inbox, query: nil, pins: [], pages: pages).rows
      .compactMap(\.source.imap?.uid).sorted()
  }
}

@Test(arguments: [MailboxSelection.Role.archive, .spam, .trash], [true, false])
private func imapListsMailThatKeptItsUID(role: MailboxSelection.Role, named: Bool) async throws {
  let server = KeptUIDServer(
    ["INBOX": [1, 4, 6], "Archive": [2, 9], "Spam": [3, 10], "Trash": [5, 11]], names: named)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let view = MailboxSelection.unified(role)
  let before = try await worker.uids(view, in: inbox, pages: .max)

  // The second round moves it under IDs that it had before. UID 1 has nothing below it.
  for uid: UInt32 in [4, 4, 1] {
    let others = [1, 4, 6].filter { $0 != uid }
    let listed = try await worker.saved(
      .inboxes, in: inbox, query: nil, pins: [], pages: 1)
    let row = try #require(listed.rows.first { $0.source.imap?.uid == uid }).source
    let action: GmailAction = role == .archive ? .archive : role == .spam ? .spam : .trash
    try await worker.organize(action, row, in: inbox)
    try await worker.reconnect()
    try await worker.refresh()
    #expect(try await worker.uids(view, in: inbox, pages: .max) == (before + [uid]).sorted())
    #expect(try await worker.uids(.inboxes, in: inbox) == others)

    let moved = try await worker.saved(view, in: inbox, query: nil, pins: [], pages: .max)
    let source = try #require(moved.rows.first { $0.source.imap?.uid == uid }).source
    try await worker.organize(
      .restore(from: try #require(source.imap?.folder)), source, in: inbox)
    try await worker.reconnect()
    try await worker.refresh()
    #expect(try await worker.uids(view, in: inbox, pages: .max) == before)
    #expect(try await worker.uids(.inboxes, in: inbox) == [1, 4, 6])
  }
}

@Test private func imapFindsMailThatAnotherClientMovedInUnderItsUID() async throws {
  // An Inbox larger than the 200 messages of its window, and a folder of several history pages.
  let server = KeptUIDServer([
    "INBOX": Set((1001...1250).filter { $0 != 1200 }), "Archive": Set(2...450).union([1200]),
    "Trash": [1],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  #expect(try await !worker.uids(.inboxes, in: inbox, pages: 0).contains(1200))

  await server.move(1200, from: "Archive", to: "INBOX")
  try await worker.refresh()
  // The Inbox shows it without a page of history.
  #expect(try await worker.uids(.inboxes, in: inbox, pages: 0).contains(1200))

  await server.move(1240, from: "INBOX", to: "Archive")
  await server.move(1241, from: "INBOX", to: "Archive")
  try await worker.refresh()
  // The first page lists them.
  #expect(try await worker.uids(.unified(.archive), in: inbox).suffix(2) == [1240, 1241])
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: .max) == Array(2...450) + [
      1240, 1241,
    ])
  #expect(try await worker.uids(.inboxes, in: inbox, pages: 0).contains(1200))

  // Below everything saved, which takes every page of the folder, once.
  await server.move(1, from: "Trash", to: "Archive")
  let commits = await server.documents.count
  try await worker.refresh()
  // The React Native app downloads again whatever `above` and `below` still cover.
  let passes = try await server.documents.dropFirst(commits).compactMap {
    try IMAPState.decode($0).pass("Archive")
  }
  #expect(passes.contains { $0.rereading != nil })
  #expect(passes.allSatisfy { $0.above == $0.below })
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: .max) == Array(1...450) + [
      1240, 1241,
    ])
  let pages = await server.pages
  try await worker.refresh()
  #expect(await server.pages == pages + 3)
}

@Test private func imapReadsAFolderOnceMoreForMailItsServerNeverLists() async throws {
  let server = KeptUIDServer(["INBOX": [1], "Archive": Set(2...250), "Trash": [300]], unlisted: 2)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  var pages = await server.pages
  try await worker.refresh()
  #expect(await server.pages == pages + 3)

  // That shortfall does not hide a message that comes later.
  await server.move(300, from: "Trash", to: "Archive")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  #expect(try await worker.uids(.unified(.archive), in: inbox).last == 300)
  pages = await server.pages
  try await worker.refresh()
  #expect(await server.pages == pages + 3)
}

@Test private func imapRefreshesAnInboxThatEmptiedAgainAfterAMessageReturned() async throws {
  let server = KeptUIDServer(["INBOX": [4], "Archive": [2, 9], "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows[0]
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
  try await worker.refresh()
  let archived = try await worker.saved(
    .unified(.archive), in: inbox, query: nil, pins: [], pages: .max)
  let source = try #require(archived.rows.first { $0.source.imap?.uid == 4 }).source
  try await worker.organize(.restore(from: "Archive"), source, in: inbox)
  try await worker.reconnect()
  await server.move(4, from: "INBOX", to: "Trash")
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox, pages: .max).isEmpty)
  #expect(try await worker.uids(.unified(.trash), in: inbox, pages: .max) == [1, 4])
}

@Test private func imapListsAMoveThatLeavesTheFolderAsLargeAsBefore() async throws {
  let server = KeptUIDServer(["INBOX": [1, 6], "Archive": [2, 9], "Trash": [5]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let listed = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1)
  let row = try #require(listed.rows.first { $0.source.imap?.uid == 1 }).source
  try await worker.organize(.archive, row, in: inbox)
  await server.move(2, from: "Archive", to: "Trash")
  try await worker.reconnect()
  try await worker.refresh()
  #expect(try await worker.uids(.unified(.archive), in: inbox, pages: .max).contains(1))
}

@Test private func imapFindsMailThatMovedInWhileItReadTheFolderAgain() async throws {
  let server = KeptUIDServer(["INBOX": [1000, 1001], "Archive": Set(2...450), "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  await server.move(1, from: "Trash", to: "Archive")
  await server.afterPages(of: "Archive", [{ $0.move(1000, from: "INBOX", to: "Archive") }])
  try await worker.refresh()
  try await worker.refresh()
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: .max) == Array(1...450) + [1000])
}

@Test private func imapKeepsAStarWhenItReadsTheFolderAgain() async throws {
  let server = KeptUIDServer(["INBOX": [300], "Archive": Set(2...250), "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  func starred() async throws -> [UInt32] {
    try await worker.saved(.unified(.archive), in: inbox, query: nil, pins: [], pages: .max).rows
      .compactMap(\.source.imap).filter { $0.flagged == true }.map(\.uid)
  }
  let listed = try await worker.saved(
    .unified(.archive), in: inbox, query: nil, pins: [], pages: .max)
  let row = try #require(listed.rows.first { $0.source.imap?.uid == 200 }).source
  try await worker.organize(.star, row, in: inbox)
  await server.setReadable(false)
  try await worker.reconnect()
  await server.setReadable(true)
  #expect(try await starred() == [200])

  await server.move(1, from: "Trash", to: "Archive")
  try await worker.refresh()
  #expect(try await starred() == [200])
}

@Test private func imapDecodesEachSavedPageOnceWhenItReadsTheFolderAgain() async throws {
  let server = KeptUIDServer(["INBOX": [3000], "Archive": Set(2...2000), "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  await server.move(1, from: "Trash", to: "Archive")
  let reads = await server.segmentReads
  try await worker.refresh()
  // 20 pages of 100 messages.
  #expect(await server.segmentReads - reads <= 20 + 2)
}

@Test private func imapFindsMovesOnSeparatePagesAfterADeparture() async throws {
  let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(2...450), "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  await server.move(2, from: "Archive", to: "Trash")
  await server.move(1, from: "Trash", to: "Archive")
  await server.move(1000, from: "INBOX", to: "Archive")
  try await worker.refresh()
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: .max)
      == [1] + Array(3...450) + [1000])
}

@Test private func imapFindsMailThatMovedInWhileAnotherMessageCameAndWent() async throws {
  let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(2...450), "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  await server.move(1, from: "Trash", to: "Archive")
  await server.afterPages(
    of: "Archive",
    [
      { $0.move(1000, from: "INBOX", to: "Archive") }, { _ in },
      { $0.move(1, from: "Archive", to: "Trash") },
    ])
  try await worker.refresh()
  try await worker.refresh()
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: .max) == Array(2...450) + [1000])
}

@Test private func imapKeepsTheSavedFolderWhenAPageOfItFailsToOpenOnce() async throws {
  let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(2...450), "Trash": [1]])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  // Its old row stays in the history, because the folder is as large as before.
  let listed = try await worker.saved(
    .unified(.archive), in: inbox, query: nil, pins: [], pages: .max)
  let row = try #require(listed.rows.first { $0.source.imap?.uid == 3 }).source
  try await worker.organize(.trash, row, in: inbox)
  try await worker.reconnect()
  await server.move(1000, from: "INBOX", to: "Archive")
  try await worker.refresh()

  await server.move(3, from: "Trash", to: "Archive")
  await server.move(1, from: "Trash", to: "Archive")
  // The last page, which lists it, cannot open the segment of its old row.
  await server.afterPages(
    of: "Archive", [{ _ in }, { _ in }, { _ in }, { _ in }, { $0.failures = 1 }])
  let commits = await server.documents.count
  try await worker.refresh()
  #expect(await server.failures == 0)
  let saved = try await server.documents.dropFirst(commits).map {
    try IMAPState.decode($0).pass("Archive")?.saved ?? 0
  }
  #expect(saved.allSatisfy { $0 >= 449 })
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: .max) == Array(1...450) + [1000])
}

// Once can pass, so the saved folder stays. A page that stays unreadable is downloaded again.
@Test(arguments: [1, 2])
private func imapReadsAFolderAgainAfterItsFirstPageFailsToOpen(failures: Int) async throws {
  let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(2...450)])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  await server.move(1, from: "Elsewhere", to: "Archive")
  await server.fail(failures)
  let commits = await server.documents.count
  try await worker.refresh()
  #expect(await server.failures == 0)
  let saved = try await server.documents.dropFirst(commits).map {
    try IMAPState.decode($0).pass("Archive")?.saved ?? 0
  }
  #expect(saved.allSatisfy { $0 >= 449 } == (failures == 1))
  #expect(try await worker.uids(.unified(.archive), in: inbox, pages: .max) == Array(1...450))
}

@Test(arguments: [100, 500])
private func imapKeepsTheNewestMailFirstAfterItReadsTheFolderAgain(limit: Int) async throws {
  let server = KeptUIDServer(["INBOX": [1001], "Archive": Set(501...599)], limit: limit)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  for uid: UInt32 in Array(1...300) + [1000] {
    await server.move(uid, from: "Elsewhere", to: "Archive")
  }
  try await worker.refresh()
  #expect(try await worker.uids(.unified(.archive), in: inbox).last == 1000)
  #expect(
    try await worker.uids(.unified(.archive), in: inbox, pages: 2)
      == Array(501...599) + [1000])
}

#if os(macOS)
  /// What the React Native app's own code saves of an Inbox and an Archive with history pages of
  /// 250 messages, and a body kept from Archive.
  private func savedByReactNative(_ folders: [String: [UInt32]], nameless: Set<UInt32>)
    async throws -> (document: String, files: [String: String])
  {
    struct Saved: Decodable {
      let document: String
      let files: [String: String]
    }
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL =
      URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/mail-core").standardizedFileURL
    process.arguments = [
      "node", "--input-type=module", "-e",
      """
      import {readFileSync} from 'node:fs'
      import * as Effect from 'effect/Effect'
      import {applyFolderRead, encodeDocument, encodeSegment, folderListing} from './src/imap-model.ts'
      import {applyHistoryRead} from './src/imap-history.ts'
      const input = JSON.parse(readFileSync(0, 'utf8'))
      const files = {}, mailboxes = [], histories = []
      for (const [folder, uids] of Object.entries(input.folders)) {
        const messages = uids.map((uid) => ({
          uid, flags: [], received: uid * 1000, size: 1, sender: 'Pat', address: 'pat@example.org',
          subject: `${uid}`,
          ...(input.nameless.includes(uid) ? {} : {messageId: `<${uid}@example.org>`}),
        }))
        const read = {uidValidity: 7, uidNext: input.next, total: uids.length, present: []}
        mailboxes.push({name: folder, cache: applyFolderRead(folder, undefined, {
          ...read, reset: true, examinedNext: input.next, messages: messages.slice(-200), flags: [],
        })})
        let step
        do {
          const below = step?.history.below ?? input.next
          const page = messages.filter(({uid}) => uid < below).slice(-250)
          step = applyHistoryRead(step?.history, {
            folder, name: `${folder}${below}`, checked: [],
            read: {...read, messages: page, below: page.length === 250 ? page[0].uid : 1},
          })
          for (const [name, rows] of step.written)
            files[name] = Effect.runSync(encodeSegment(rows))
        } while (!step.settled)
        histories.push(folder === 'Archive' ? {...step.history, bodies: ['7.2.Archive']} : step.history)
      }
      const {folders, ...capabilities} = folderListing([
        {name: 'Archive', attributes: ['\\\\Archive']}, {name: 'INBOX', attributes: []},
      ], ['MOVE', 'UIDPLUS'])
      const document = Effect.runSync(encodeDocument(
        {version: 1, folders, capabilities, mailboxes, history: histories}))
      process.stdout.write(JSON.stringify({document, files}))
      """,
    ]
    let input: [String: Any] = [
      "folders": folders, "nameless": nameless.sorted(),
      "next": (folders.values.joined().max() ?? 0) + 1,
    ]
    let (status, output) = try await process.finish(
      input: JSONSerialization.data(withJSONObject: input))
    try #require(status == 0)
    let saved = try JSONDecoder().decode(Saved.self, from: output)
    return (saved.document, saved.files)
  }

  // The first launch can stop after any answer. Three segments take two envelope reads each, or one.
  @Test(.hangLimit, arguments: [Int.max, 0, 1, 2, 3])
  private func imapNamesTheMailThatTheReactNativeAppSaved(answers: Int) async throws {
    let inbox = Array(UInt32(1001)...1210), archive = Array(UInt32(1)...450)
    let nameless: Set<UInt32> = [3, 440, 1100]
    let (document, files) = try await savedByReactNative(
      ["INBOX": inbox, "Archive": archive], nameless: nameless)
    #expect(files.count == 3)
    #expect(!document.contains("messageID") && !files.values.contains { $0.contains("messageID") })
    let server = KeptUIDServer(["INBOX": Set(inbox), "Archive": Set(archive)])
    await server.open(document, files: files, nameless: nameless)

    await server.answer(answers)
    let first = MailboxWorker(mailbox: server, profile: "personal")
    if answers == .max {
      try await first.refresh()
    } else {
      _ = try? await first.refresh()
      #expect(await server.envelopeReads.count == answers)
      await server.answer(.max)
      try await MailboxWorker(mailbox: server, profile: "personal").refresh()
    }

    // Every commit still had all saved mail and the kept body.
    for document in await server.documents {
      let state = try IMAPState.decode(document)
      #expect(state.pass("INBOX")?.saved == 210 && state.pass("Archive")?.saved == 450)
      #expect(state.pass("Archive")?.bodies == ["7.2.Archive"])
    }
    let state = try IMAPState.decode(await server.read().document)
    var rows = state.mailboxes.flatMap(\.cache.messages)
    #expect(rows.count == 400)
    for pass in state.history ?? [] {
      #expect(pass.segments.allSatisfy { $0.identified == true })
      for index in pass.segments.indices { rows += try await pass.page(index, from: server) }
    }
    #expect(rows.count == 400 + 660)
    for row in rows {
      #expect(row.messageID == (nameless.contains(row.uid) ? nil : "<\(row.uid)@example.org>"))
    }

    // Only a segment that was interrupted is asked for again, and a later launch asks for nothing.
    let reads = await server.envelopeReads
    #expect(reads.joined().count <= 660 + 200)
    if answers == .max { #expect(reads.joined().sorted() == archive + inbox) }
    try await MailboxWorker(mailbox: server, profile: "personal").refresh()
    #expect(await server.envelopeReads == reads)
  }
#endif
