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
  // Messages that a page leaves out, although the folder holds them.
  private var withheld = Set<UInt32>()
  func withhold(_ uids: Set<UInt32>) { withheld = uids }
  // The first page of this folder finds it deleted.
  private var deleted: String?
  func delete(_ folder: String) { deleted = folder }
  // The first page of this folder finds its messages numbered anew.
  private var renumbered: String?
  func renumber(_ folder: String) { renumbered = folder }
  private var validities = [String: UInt32]()
  // How many UIDs a page covers at most.
  private var reach = UInt32.max
  func reach(_ count: UInt32) { reach = count }
  // Whether another commit comes before the one after the next page.
  private var contested = false
  func contest() { contested = true }
  // The UIDs that each answered page was asked for.
  private(set) var ranges = [Range<UInt32>]()
  // Pages that start below this UID fail.
  private var refused = UInt32.min
  func refuse(below uid: UInt32) { refused = uid }
  // How many more pages are answered.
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
    case .flags(let uids):
      return try json([
        "flags": uids.filter(open.contains).map { ["uid": $0, "flags": [String]()] }
      ])
    case .move(let uid, let destination, _):
      move(uid, from: selected[try #require(session)] ?? "", to: destination)
      return try json(names ? ["uidValidity": 7, "uid": uid] : [:])
    case .history(let folder, let above, let below, let known):
      pages += 1
      if above < below ?? next {
        if folder == deleted { folders[folder] = nil }
        guard folders[folder] != nil else { throw IMAPFailure.missingFolder }
        guard answers > 0, above >= refused else { throw MailboxFailure.unavailable }
        answers -= 1
        ranges.append(above..<(below ?? next))
        if folder == renumbered {
          validities[folder] = 8
          renumbered = nil
        }
        if contested {
          contested = false
          saved.revision += 1
        }
      }
      defer {
        if folder == steps.folder, above < below ?? next, !steps.next.isEmpty {
          steps.next.removeFirst()(self)
        }
      }
      let held = folders[folder] ?? []
      let end = below ?? next, start = max(above, end - min(end, reach))
      let found = held.filter { $0 >= start && $0 < end }.sorted().suffix(limit)
      return try json([
        "uidValidity": validities[folder] ?? 7, "uidNext": next, "total": held.count + unlisted,
        "messages": rows(found.filter { !withheld.contains($0) }),
        "below": found.count == limit ? found.first ?? start : start,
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
  private struct Saved: Codable {
    var document: String
    var files: [String: String]

    var named: Bool { ([document] + files.values).contains { $0.contains("messageID") } }
  }

  /// Runs the React Native app's own code.
  private func reactNative(_ script: String, _ input: Data) async throws -> Saved {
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
      import {applyFolderRead, decodeDocument, decodeSegment, encodeDocument, encodeSegment, folderListing}
        from './src/imap-model.ts'
      import {applyHistoryRead} from './src/imap-history.ts'
      const input = JSON.parse(readFileSync(0, 'utf8'))
      \(script)
      process.stdout.write(JSON.stringify({document: Effect.runSync(encodeDocument(document)), files}))
      """,
    ]
    let (status, output) = try await process.finish(input: input)
    try #require(status == 0)
    return try JSONDecoder().decode(Saved.self, from: output)
  }

  /// What it saves of folders with history pages of 250 messages, and a body kept from Archive.
  /// `window` replaces the messages that the Archive's window was read from.
  private func savedByReactNative(
    _ folders: [String: [UInt32]], nameless: Set<UInt32> = [], window: [UInt32]? = nil
  ) async throws -> Saved {
    let input: [String: Any] = [
      "folders": folders, "nameless": nameless.sorted(),
      "windows": window.map { ["Archive": $0] } ?? [:],
      "next": (folders.values.joined().max() ?? 0) + 1,
    ]
    return try await reactNative(
      """
      const files = {}, mailboxes = [], history = []
      const envelope = (uid) => ({
        uid, flags: [], received: uid * 1000, size: 1, sender: 'Pat', address: 'pat@example.org',
        subject: `${uid}`,
        ...(input.nameless.includes(uid) ? {} : {messageId: `<${uid}@example.org>`}),
      })
      for (const [folder, uids] of Object.entries(input.folders)) {
        const messages = uids.map(envelope)
        const read = {uidValidity: 7, uidNext: input.next, total: uids.length, present: []}
        mailboxes.push({name: folder, cache: applyFolderRead(folder, undefined, {
          ...read, reset: true, examinedNext: input.next, flags: [],
          messages: (input.windows[folder] ?? uids).slice(-200).map(envelope),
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
        history.push(folder === 'Archive' ? {...step.history, bodies: ['7.10.Archive']} : step.history)
      }
      const {folders, ...capabilities} = folderListing([
        {name: 'Archive', attributes: ['\\\\Archive']}, {name: 'INBOX', attributes: []},
      ], ['MOVE', 'UIDPLUS'])
      const document = {version: 1, folders, capabilities, mailboxes, history}
      """, JSONSerialization.data(withJSONObject: input))
  }

  /// What it saves after it opened and rewrote what the Swift client saved.
  private func rewrittenByReactNative(_ saved: Saved) async throws -> Saved {
    try await reactNative(
      """
      const document = Effect.runSync(decodeDocument(input.document))
      const files = Object.fromEntries(Object.entries(input.files).map(([name, text]) =>
        [name, Effect.runSync(encodeSegment(Effect.runSync(decodeSegment(text))))]))
      """, JSONEncoder().encode(saved))
  }

  extension KeptUIDServer {
    fileprivate func contents() throws -> Saved {
      .init(document: try #require(read().document), files: files)
    }

    /// The saved rows of the windows and of history, and whether all history is marked.
    fileprivate func rows() async throws -> (
      windows: [IMAPState.Message], history: [IMAPState.Message], marked: Bool
    ) {
      let state = try IMAPState.decode(read().document)
      let passes = state.history ?? []
      var history = [IMAPState.Message]()
      for pass in passes {
        for index in pass.segments.indices { history += try await pass.page(index, from: self) }
      }
      return (
        state.mailboxes.flatMap(\.cache.messages), history,
        passes.allSatisfy { $0.segments.allSatisfy { $0.identified == true } }
      )
    }
  }

  private func launch(_ server: KeptUIDServer) async throws {
    try await MailboxWorker(mailbox: server, profile: "personal").refresh()
  }

  // Each segment takes one page, which also names the windows. The first launch can stop after any.
  @Test(.hangLimit, arguments: [Int.max, 0, 1, 2])
  private func imapNamesTheMailThatTheReactNativeAppSaved(answers: Int) async throws {
    let inbox = Array(UInt32(1001)...1210), archive = Array(UInt32(1)...450)
    let nameless: Set<UInt32> = [3, 440, 1100]
    let old = try await savedByReactNative(
      ["INBOX": inbox, "Archive": archive], nameless: nameless)
    #expect(old.files.count == 3 && !old.named)
    let server = KeptUIDServer(["INBOX": Set(inbox), "Archive": Set(archive)], limit: 500)
    await server.open(old.document, files: old.files, nameless: nameless)

    await server.answer(answers)
    if answers == .max {
      try await launch(server)
    } else {
      _ = try? await launch(server)
      #expect(await server.ranges.count == answers)
      await server.answer(.max)
      try await launch(server)
    }

    func check() async throws {
      // Every commit still had all saved mail and the kept body.
      for document in await server.documents {
        let state = try IMAPState.decode(document)
        #expect(state.pass("INBOX")?.saved == 210 && state.pass("Archive")?.saved == 450)
        #expect(state.pass("Archive")?.bodies == ["7.10.Archive"])
      }
      let (windows, history, marked) = try await server.rows()
      #expect(windows.count == 400 && history.count == 660 && marked)
      for row in windows + history {
        #expect(row.messageID == (nameless.contains(row.uid) ? nil : "<\(row.uid)@example.org>"))
      }
    }
    try await check()
    // Nothing is asked for twice, also by a later launch.
    try await launch(server)
    #expect(await server.ranges.count == 3)

    // The React Native app opens it and drops the IDs with their marks. The next upgrade reads them.
    let older = try await rewrittenByReactNative(server.contents())
    #expect(!older.named && !older.document.contains("identified"))
    await server.open(older.document, files: older.files, nameless: nameless)
    try await launch(server)
    try await check()
    #expect(await server.ranges.count == 6)
  }

  // Another commit can win while the server answers.
  @Test(.hangLimit, arguments: [false, true])
  private func imapAsksAgainForAMessageIDThatTheServerDidNotAnswer(contested: Bool) async throws {
    let old = try await savedByReactNative(
      ["INBOX": [1000], "Archive": Array(1...20)], nameless: [3])
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(1...20)], limit: 500)
    await server.open(old.document, files: old.files, nameless: [3])
    await server.withhold([2, 5])
    if contested { await server.contest() }
    let worker = MailboxWorker(mailbox: server, profile: "personal")
    try await worker.refresh()
    var (windows, history, marked) = try await server.rows()
    #expect(!marked)
    #expect((windows + history).filter(\.unidentified).map(\.uid).sorted() == [2, 2, 5, 5])
    // Not over and over by the same launch.
    let ranges = await server.ranges
    #expect(ranges.count == (contested ? 3 : 2))
    try await worker.refresh()
    #expect(await server.ranges == ranges)

    await server.withhold([])
    try await launch(server)
    (windows, history, marked) = try await server.rows()
    #expect(marked && !(windows + history).contains(where: \.unidentified))
    #expect((windows + history).filter { $0.messageID == nil }.map(\.uid) == [3, 3])
    // Nor for the message between them, which has none.
    #expect(await server.ranges.dropFirst(ranges.count) == [5..<6, 2..<3])
  }

  // The window has a message without a Message-ID between two that only history has, or the reverse.
  @Test(.hangLimit, arguments: [false, true])
  private func imapReadsNoOtherMessageWithOneThatHasLeft(swapped: Bool) async throws {
    let gone: [UInt32] = [2, 5, 10, 11], held: [UInt32] = [1, 3, 10, 11]
    let old = try await savedByReactNative(
      ["INBOX": [1000], "Archive": swapped ? held : gone], nameless: [3],
      window: swapped ? gone : held)
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(held)], limit: 500)
    await server.open(old.document, files: old.files, nameless: [3])
    try await launch(server)
    let first = await server.ranges.count
    for _ in 1...2 { try await launch(server) }
    #expect(await server.ranges.dropFirst(first) == [5..<6, 2..<3, 5..<6, 2..<3])
  }

  // Each synchronization of the Inbox checks every folder again, which takes more than one step.
  @Test(.hangLimit) private func imapNamesMailBetweenFrequentInboxSynchronizations() async throws {
    let old = try await savedByReactNative(["INBOX": [1000], "Archive": Array(1...20)])
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(1...20)], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    let worker = MailboxWorker(mailbox: server, profile: "personal")
    for _ in 1...6 {
      try await worker.refresh(allowBackfill: { false })
      try await worker.backfillStep()
    }
    let (windows, history, marked) = try await server.rows()
    #expect(marked && !(windows + history).contains(where: \.unidentified))
    #expect(await server.ranges == [1000..<1001, 1..<21])
  }

  @Test(.hangLimit) private func imapReadsNewMailWhenItCannotNameTheOld() async throws {
    let old = try await savedByReactNative(["INBOX": [1000], "Archive": Array(1...20)])
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(1...20).union([1001])], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    await server.refuse(below: 1000)
    await #expect(throws: MailboxFailure.unavailable) { try await launch(server) }
    #expect(try await server.rows().history.contains { $0.uid == 1001 })

    await server.refuse(below: 0)
    try await launch(server)
    let (windows, history, marked) = try await server.rows()
    #expect(marked && history.count == 22 && !(windows + history).contains(where: \.unidentified))
  }

  // Two steps are what one check of both folders takes.
  @Test(.hangLimit) private func imapReadsNewMailBetweenSynchronizationsWhenItCannotNameTheOld()
    async throws
  {
    let old = try await savedByReactNative(["INBOX": [1000], "Archive": Array(1...20)])
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(1...20).union([1001])], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    await server.refuse(below: 1000)
    let worker = MailboxWorker(mailbox: server, profile: "personal")
    func synchronize() async throws {
      for _ in 1...8 {
        try await worker.refresh(allowBackfill: { false })
        for _ in 1...2 { try await worker.backfillStep() }
      }
    }
    try await synchronize()
    #expect(try await server.rows().history.contains { $0.uid == 1001 })
    // It still asks for the old mail now and then.
    await server.refuse(below: 0)
    try await synchronize()
    #expect(try await !server.rows().history.contains(where: \.unidentified))
  }

  // The folder is as large as before and its UIDNEXT is the same, so history does not read it again.
  @Test(.hangLimit) private func imapNamesAWindowRowThatHistoryLacks() async throws {
    let old = try await savedByReactNative(
      ["INBOX": [1000], "Archive": [1] + Array(10...20)], window: [2] + Array(10...20))
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set([2] + Array(10...20))], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    try await launch(server)
    let (windows, history, _) = try await server.rows()
    #expect(windows.contains { $0.uid == 2 } && !history.contains { $0.uid == 2 })
    #expect(windows.allSatisfy { $0.messageID == "<\($0.uid)@example.org>" })
  }

  @Test(.hangLimit) private func imapNamesWindowRowsThatAreFarApart() async throws {
    let old = try await savedByReactNative(
      ["INBOX": [6_000_000], "Archive": [1, 10]], window: [2, 5_000_000])
    let server = KeptUIDServer(["INBOX": [6_000_000], "Archive": [2, 5_000_000]], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    await server.reach(300_000)
    try await launch(server)
    #expect(try await server.rows().windows.allSatisfy { $0.messageID != nil })
    // It skips what lies between them.
    #expect(
      await server.ranges == [6_000_000..<6_000_001, 1..<11, 2..<5_000_001, 2..<3])
  }

  @Test(.hangLimit) private func imapReadsAFolderAgainThatWasNumberedAnew() async throws {
    let old = try await savedByReactNative(["INBOX": [1000], "Archive": Array(1...20)])
    let server = KeptUIDServer(["INBOX": [1000], "Archive": Set(1...20)], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    await server.renumber("Archive")
    try await launch(server)
    let (windows, history, marked) = try await server.rows()
    let archive = (windows + history).filter { $0.folder == "Archive" }
    #expect(marked && archive.count == 20)
    #expect(archive.allSatisfy { $0.uidValidity == 8 && $0.messageID != nil })
  }

  @Test(.hangLimit) private func imapNamesOtherMailWhenAFolderIsGone() async throws {
    let old = try await savedByReactNative(
      ["INBOX": [1000], "Archive": Array(1...20), "Work": Array(500...520)])
    let server = KeptUIDServer(
      ["INBOX": [1000], "Archive": Set(1...20), "Work": Set(500...520)], limit: 500)
    await server.open(old.document, files: old.files, nameless: [])
    await server.delete("Archive")
    try await launch(server)
    let (windows, history, marked) = try await server.rows()
    #expect(marked && history.count == 22)
    #expect((windows + history).allSatisfy { $0.messageID != nil && $0.folder != "Archive" })
  }
#endif
