import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
import Testing

// Counts UIDs once for the whole account, as Seznam does: a moved message keeps its UID, so it
// arrives below the UIDNEXT that its new folder reported before.
private actor KeptUIDServer: IMAPBodyStore, IMAPBodyCache, MessageSource, GmailHistoryStore {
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
  func omitMessageID(of uid: UInt32) { nameless.insert(uid) }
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

  private var originals = [UInt32: UInt32]()
  /// A message returns to the Inbox under a new UID.
  func restore(_ uid: UInt32, as new: UInt32) {
    folders["INBOX"]?.insert(new)
    originals[new] = uid
    next = new + 1
  }

  private var shared = [UInt32: UInt32]()
  /// Another message that names the same Message-ID.
  func share(_ uid: UInt32, with other: UInt32) { shared[uid] = other }
  private func name(_ uid: UInt32) -> String {
    "\(shared[uid] ?? originals[uid] ?? uid)@example.org"
  }

  /// Messages that the server received in the second of another one.
  private var moments = [UInt32: UInt32]()
  func receive(_ uid: UInt32, with other: UInt32) { moments[uid] = other }

  private var replies = [UInt32: UInt32]()
  /// New mail, the first of which answers `message`.
  func deliver(_ uids: ClosedRange<UInt32>, answering message: UInt32) {
    folders["INBOX"]?.formUnion(uids)
    replies[uids.lowerBound] = message
    next = uids.upperBound + 1
  }

  private var seen = Set<UInt32>()
  /// Another client marks a message as read.
  func see(_ uid: UInt32) { seen.insert(uid) }

  private var drafts = Set<UInt32>()
  /// Another client saves an unsent reply in the Inbox.
  func draft(_ uid: UInt32, answering message: UInt32) {
    drafts.insert(uid)
    deliver(uid...uid, answering: message)
  }

  /// A message that answers another one and that no device has read yet.
  func file(_ uid: UInt32, in folder: String, answering message: UInt32) {
    folders[folder]?.insert(uid)
    replies[uid] = message
    next = max(next, uid + 1)
  }

  // The folders that were opened to read their newest messages.
  private(set) var opened = [String]()
  private var unavailable: String?
  func fail(_ folder: String?) { unavailable = folder }
  private var opening: Gate?, held: String?
  func hold(_ gate: Gate?, of folder: String? = nil) { (opening, held) = (gate, folder) }
  private var unread: (folder: String, gate: Gate, failure: any Error)?
  /// The history of a folder fails once the gate opens.
  func failHistory(of folder: String, after gate: Gate, with failure: any Error) {
    unread = (folder, gate, failure)
  }
  /// The history of a folder fails at once. Opening the folder waits for a history read under way.
  func failHistory(of folder: String) {
    let gate = Gate()
    gate.open()
    failHistory(of: folder, after: gate, with: MailboxFailure.unavailable)
  }
  func readHistory() { unread = nil }
  private var heldMove: (uid: UInt32, gate: Gate)?
  func hold(_ gate: Gate, moving uid: UInt32) { heldMove = (uid, gate) }
  private var lookup: Gate?
  /// Holds the next read of the saved mailbox.
  func holdLookup(_ gate: Gate) { lookup = gate }
  private var lost: UInt32?
  func loseMove(of uid: UInt32) { lost = uid }
  private var offline = false
  func setOffline(_ value: Bool) { offline = value }
  private var locked = false
  func lock() { locked = true }

  func afterPages(of folder: String, _ next: [Step]) { steps = (folder, next) }

  func setReadable(_ value: Bool) { readable = value }
  /// The history files that list this message can no longer be opened.
  func damage(_ id: String) { files = files.mapValues { $0.contains("\"\(id)\"") ? "" : $0 } }
  /// These parts of the saved history cannot be read anymore.
  func lose(_ names: [String]) { for name in names { files[name] = nil } }

  func read() async throws(MailboxFailure) -> MailboxDocument {
    if let gate = lookup {
      lookup = nil
      do { try await gate.hold() } catch { throw .cancelled }
    }
    return try stored()
  }
  private var localLookup: Gate?
  /// Holds the next read of this device's own files.
  func holdLocalLookup(_ gate: Gate) { localLookup = gate }
  func readLocally() async throws(MailboxFailure) -> MailboxDocument {
    if let gate = localLookup {
      localLookup = nil
      do { try await gate.hold() } catch { throw .cancelled }
    }
    return try stored()
  }

  private func stored() throws(MailboxFailure) -> MailboxDocument {
    if locked { throw .locked }
    return .init(
      revision: .init(scope: scope, number: saved.revision), document: saved.document,
      cacheOnly: offline)
  }

  private var heldSave: (id: String, gate: Gate)?
  /// Holds a save that has this message.
  func hold(_ gate: Gate?, saving id: String) { heldSave = gate.map { (id, $0) } }
  private func hold(_ text: String) async throws(MailboxFailure) {
    guard let heldSave, text.contains(heldSave.id) else { return }
    do { try await heldSave.gate.hold() } catch { throw .cancelled }
  }

  func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
  {
    try await hold(document)
    return try save(document, over: expectedRevision)
  }

  private func save(_ document: String, over expectedRevision: MailboxRevision)
    throws(MailboxFailure) -> MailboxRevision
  {
    guard expectedRevision == (try stored()).revision else { throw .conflict }
    saved = (saved.revision + 1, document)
    documents.append(document)
    return try stored().revision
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
  ) async throws(MailboxFailure) -> MailboxRevision {
    try await hold(document + segments.values.joined())
    let revision = try save(document, over: expectedRevision)
    files = files.merging(segments) { $1 }.filter { keep.contains($0.key) }
    return revision
  }

  private(set) var bodies = [String: String]()
  func body(id: String, readOnly: Bool) -> String? { bodies[id] }
  func cache(
    _ document: String, id: String, preflight: Bool, protectedIDs: [String],
    revision: MailboxRevision
  ) throws(MailboxFailure) -> Bool {
    guard revision == (try stored()).revision else { throw .conflict }
    bodies[id] = document
    return true
  }
  func commit(
    document: String, expectedRevision: MailboxRevision,
    history: (segments: [String: String], keep: Set<String>)?, removing: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    let revision =
      if let history {
        try await commit(
          document: document, expectedRevision: expectedRevision, segments: history.segments,
          keep: history.keep)
      } else { try await commit(document: document, expectedRevision: expectedRevision) }
    for id in removing { bodies[id] = nil }
    return revision
  }

  func closeIMAP(_ session: IMAPSession.ID) { selected[session] = nil }

  func source() -> any MessageSource { self }
  func validate() {}
  func read(_ message: IMAPMessageID) throws(MailboxFailure) -> MIMEInput {
    guard folders[message.folder]?.contains(message.uid) == true else { throw .unavailable }
    let text = "Subject: \(message.uid)\r\n\r\nText \(message.uid)"
    do { return try .init(message: message, bytes: Data(text.utf8)) } catch { throw .unavailable }
  }
  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    throws(MailboxFailure) -> String
  { throw .unavailable }
  func discard(_ file: String) {}

  func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data {
    func json(_ value: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: value)
    }
    func flags(of uid: UInt32) -> [String] {
      (drafts.contains(uid) ? ["\\Draft"] : []) + (seen.contains(uid) ? ["\\Seen"] : [])
    }
    func rows(_ uids: some Sequence<UInt32>) -> [[String: Any]] {
      uids.map {
        let original = originals[$0] ?? $0
        var row: [String: Any] = [
          "uid": $0, "flags": flags(of: $0), "received": Int(moments[original] ?? original) * 1000,
          "sender": "Pat", "address": "pat@example.org", "subject": "\(original)",
          "recipients": [String](),
        ]
        if !nameless.contains($0) { row["messageId"] = "<\(name($0))>" }
        if let message = replies[original] { row["references"] = ["<\(message)@example.org>"] }
        return row
      }
    }
    var open: Set<UInt32> { session.flatMap { selected[$0] }.flatMap { folders[$0] } ?? [] }
    switch request {
    case .open: return try json(["session": UUID().uuidString])
    case .capabilities: return try json(["capabilities": ["MOVE", "UIDPLUS"]])
    case .list:
      let roles = [
        "Archive": "\\Archive", "Spam": "\\Junk", "Trash": "\\Trash",
        "Drafts": "\\Drafts", "All": "\\All",
      ]
      return try json([
        "folders": folders.keys.sorted().map {
          ["name": $0, "attributes": roles[$0].map { [$0] } ?? []]
        }, "skippable": [String](),
      ])
    case .examine(let folder), .select(let folder):
      if case .examine = request {
        opened.append(folder)
        if folder != "INBOX", held == nil || held == folder { try await opening?.hold() }
        if folder == unavailable { throw MailboxFailure.unavailable }
      }
      selected[try #require(session)] = folder
      return try json([
        "uidValidity": validities[folder] ?? 7, "uidNext": next,
        "messages": open.count + unlisted,
      ])
    case .mark: return try json([:])
    // It has no record of a move that was lost.
    case .receipt: return try json([:])
    case .newest(let count, let total):
      // As the vault does.
      guard (1...200).contains(count), total > 0 else { throw MailboxFailure.unavailable }
      return try json(["messages": rows(open.sorted().suffix(count))])
    case .envelopes(let uids):
      return try json(["messages": rows(uids.filter(open.contains))])
    case .from(let uid): return try json(["messages": rows(open.filter { $0 >= uid })])
    case .flags(let uids):
      return try json([
        "flags": uids.filter(open.contains).map { ["uid": $0, "flags": flags(of: $0)] }
      ])
    case .sent(let folder, let id, let newest):
      // As the vault does, this opens the folder and takes only an ID without its angle brackets.
      if let session { selected[session] = folder }
      let found = (folders[folder] ?? []).filter {
        !nameless.contains($0) && name($0) == id
      }
      return try json([
        "uidValidity": validities[folder] ?? 7, "uids": Array(found.sorted(by: >).prefix(newest)),
        "total": found.count,
      ])
    case .move(let uid, let destination, _):
      if uid == lost { throw MailboxFailure.unavailable }
      if let heldMove, heldMove.uid == uid { try await heldMove.gate.hold() }
      move(uid, from: selected[try #require(session)] ?? "", to: destination)
      return try json(names ? ["uidValidity": 7, "uid": uid] : [:])
    case .history(let folder, let above, let below, let known):
      if let unread, unread.folder == folder {
        try await unread.gate.hold()
        throw unread.failure
      }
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

private struct NoImages: RemoteImages {
  func image(_ url: URL) throws(MailboxFailure) -> Data? { nil }
}

/// A mailbox that has read these folders with their history.
@MainActor private func keptUIDs(_ folders: [String: Set<UInt32>], names: Bool = true) async throws
  -> (KeptUIDServer, MailboxWorker, MailboxWorker.Inbox, MailCollections)
{
  let server = KeptUIDServer(folders, names: names)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  return (
    server, worker, try await worker.open(profile: "personal"),
    MailCollections(Collections(server.scope), profile: "personal", workers: [worker])
  )
}

extension MailboxWorker {
  /// Reads again when a commit overtakes the read, as a window does.
  private func rows(_ view: MailboxSelection, in inbox: Inbox, pages: Int = 0) async throws
    -> [MailboxProjection.Row]
  {
    for _ in 0..<100 {
      do {
        return try await saved(view, in: inbox, query: nil, pins: [], pages: pages).rows
      } catch MailboxFailure.conflict { await Task.yield() }
    }
    throw MailboxFailure.conflict
  }

  fileprivate func row(_ uid: UInt32, _ view: MailboxSelection, in inbox: Inbox) async throws
    -> MailboxProjection.Row
  {
    try await #require(rows(view, in: inbox).first { $0.source.imap?.uid == uid })
  }

  /// The UIDs that a view lists after it loaded so many pages of saved history.
  fileprivate func uids(_ view: MailboxSelection, in inbox: Inbox, pages: Int = 1) async throws
    -> [UInt32]
  {
    try await rows(view, in: inbox, pages: pages).compactMap(\.source.imap?.uid).sorted()
  }
}

@Test @MainActor private func imapSnoozeLeavesTheInboxAloneUntilHistoryFindsAReply() async throws {
  // All Mail has no folder but the Inbox.
  let server = KeptUIDServer(["INBOX": [1, 2], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 2 }), .reply)
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
  #expect(
    try await worker.uids(.folder(connection: server.scope.connection.id, name: "INBOX"), in: inbox)
      == [1])
  #expect(try await worker.uids(.unified(.all), in: inbox) == [1, 2])

  // The reply never reaches the newest 200 messages.
  await server.deliver(3...260, answering: 2)
  try await worker.refresh()
  while try await worker.backfillStep() {}
  #expect(try await worker.uids(.inboxes, in: inbox, pages: .max) == Array(1...260))
}

@Test(.hangLimit) @MainActor
private func imapReplyThatComesAndLeavesWhileASnoozeIsSavedEndsIt() async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  let store = MailCollections(vault, profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  let row = try #require(rows.first { $0.source.imap?.uid == 2 })
  let gate = Gate()
  vault.nextSave = (gate, nil)
  let snoozing = Task { try await store.snooze(row, .reply) }
  await gate.entered()

  await server.deliver(3...3, answering: 2)
  let refreshing = Task {
    try await worker.refresh()
    await server.move(3, from: "INBOX", to: "Archive")
    try await worker.refresh()
  }
  // Long enough for both, had they not waited.
  try await Task.sleep(for: .milliseconds(300))
  gate.open()
  try await snoozing.value
  try await refreshing.value
  #expect(try await worker.uids(.inboxes, in: inbox) == [1, 2])
  #expect(try await worker.uids(.snoozed, in: inbox).isEmpty)
}

@Test @MainActor private func imapSnoozedListsAnArchivedMessage() async throws {
  let server = KeptUIDServer([
    "INBOX": [1, 4], "Archive": [2], "Drafts": [], "Spam": [], "Trash": [],
  ])
  // Another client saved a reply without the flag of a draft.
  await server.deliver(5...5, answering: 4)
  await server.move(5, from: "INBOX", to: "Drafts")
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  let row = try #require(rows.first { $0.source.imap?.uid == 4 })
  try await store.snooze(row, .reply)
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
  try await worker.refresh()
  #expect(try await worker.uids(.snoozed, in: inbox) == [4])
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
}

@Test @MainActor private func imapSnoozedListsAMessageWhoseArchiveWaits() async throws {
  let server = KeptUIDServer(["INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 4 }), .reply)
  let listed = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
  // No connection answers, so the archive waits.
  try await worker.organize(.archive, #require(listed.first).source, in: inbox)
  let snoozed = try await worker.saved(.snoozed, in: inbox, query: nil, pins: [])
  let waiting = snoozed.rows
  #expect(waiting.map(\.source.imap?.uid) == [4])
  // The mailbox takes no other change of it until then.
  #expect(waiting.allSatisfy { !snoozed.takesFlags($0) && !snoozed.canTrash($0) })
  // Its Snooze still ends from there.
  try await store.snooze(#require(waiting.first), nil)
  #expect(try await worker.uids(.snoozed, in: inbox).isEmpty)
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
}

@Test @MainActor private func imapSnoozeFollowsAMessageThatOnlyItsUIDNames() async throws {
  let server = KeptUIDServer(["INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": []])
  await server.omitMessageID(of: 4)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  let row = try #require(rows.first { $0.source.imap?.uid == 4 })
  try await store.snooze(row, .reply)
  try await worker.organize(.archive, row.source, in: inbox)
  #expect(try await worker.uids(.snoozed, in: inbox) == [4])
  try await worker.reconnect()
  #expect(try await worker.uids(.snoozed, in: inbox) == [4])
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let moved = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
  #expect(moved.map(\.source.imap?.folder) == ["Archive"])
  // Its Snooze still ends from there.
  try await store.snooze(#require(moved.first), nil)
  #expect(try await worker.uids(.snoozed, in: inbox).isEmpty)
}

@Test(arguments: [true, false]) @MainActor
private func imapSnoozedOpensAMovedMessageBeforeItsNewFolderIsRead(named: Bool) async throws {
  let server = KeptUIDServer(
    ["INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": []], names: named)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  let row = try #require(rows.first { $0.source.imap?.uid == 4 })
  try await store.snooze(row, .reply)
  let gate = Gate()
  await server.hold(gate, of: "Archive")
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()

  let snoozed = try await worker.saved(.snoozed, in: inbox, query: nil, pins: [])
  let moved = try #require(snoozed.rows.first)
  let reader = try await worker.presentation(moved.source, in: inbox) { NoImages() }
  #expect(reader.body.plainText == "Text 4")
  #expect(try await worker.text(moved.source, in: inbox).body.plainText == "Text 4")
  try await reader.follow(moved.source, in: inbox)
  // Nothing would remove a body under the UID that it no longer has.
  #expect(await server.bodies.keys.elementsEqual(named ? ["7.4.Archive"] : []))
  // Without its new UID, nothing can change it there.
  #expect(snoozed.takesFlags(moved) == named)
  guard named else { return gate.open() }
  #expect(moved.message.id == "7.4.Archive")
  #expect(try await worker.located(row.message.id, thread: false, in: inbox)?.id == moved.id)
  #expect(try await worker.spamTargets([moved], in: inbox).map(\.message.id) == [moved.message.id])
  try await worker.organize(.star, moved.source, in: inbox)
  try await worker.reconnect()
  let starred = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
  #expect(starred.map(\.message.starred) == [true])
  await server.hold(nil)
  gate.open()
  try await worker.refresh()
  #expect(try await worker.uids(.snoozed, in: inbox) == [4])
}

@Test @MainActor private func imapReaderLeavesAMessageThatMovedWithoutANewUID() async throws {
  let (server, worker, inbox, store) = try await keptUIDs(
    ["INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": []], names: false)
  let row = try await worker.row(4, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  let gate = Gate()
  await server.hold(gate, of: "Archive")
  defer { gate.open() }
  try await worker.organize(.archive, row.source, in: inbox)
  let waiting = try await worker.row(4, .snoozed, in: inbox)
  let reader = try await worker.presentation(waiting.source, in: inbox) { NoImages() }
  try await reader.follow(waiting.source, in: inbox)
  try await worker.reconnect()
  // Its files are no longer where this reader asks for them.
  let moved = try await worker.row(4, .snoozed, in: inbox)
  await #expect(throws: MailboxFailure.invalidated) {
    try await reader.follow(moved.source, in: inbox)
  }
}

@Test @MainActor private func imapSnoozedListsAWaitingMessageBeforeItsVirtualCopy() async throws {
  let (_, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 4], "All": [1, 2, 4], "Archive": [2], "Spam": [], "Trash": [],
  ])
  let row = try await worker.row(4, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  // No connection answers, so the archive waits.
  try await worker.organize(.archive, row.source, in: inbox)
  let snoozed = try await worker.saved(.snoozed, in: inbox, query: nil, pins: [])
  let waiting = try #require(snoozed.rows.first)
  #expect(snoozed.rows.count == 1 && waiting.source.imap?.folder == "INBOX")
  #expect(!snoozed.takesFlags(waiting) && !snoozed.canTrash(waiting))
  #expect(snoozed.destinations(for: waiting).isEmpty)
  try await worker.reconnect()
  #expect(try await worker.row(4, .snoozed, in: inbox).message.id == "7.4.Archive")
}

@Test(arguments: [true, false]) @MainActor
private func imapSnoozedListsAMessageWhoseUndoWaits(read: Bool) async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": [],
  ])
  let row = try await worker.row(4, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  let gate = Gate()
  if !read { await server.hold(gate, of: "Archive") }
  defer { gate.open() }
  let undo = try #require(try await worker.organize(.archive, row.source, in: inbox))
  try await worker.reconnect()
  if read { try await worker.refresh() }
  #expect(try await worker.undo(undo, in: inbox) == 1)
  // No connection answers, so the restore waits.
  #expect(try await worker.row(4, .snoozed, in: inbox).message.inView("INBOX"))
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
}

@Test @MainActor private func imapInboxLeavesOutDueMailThatAnotherClientRemoved() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  for uid: UInt32 in [1, 2] {
    try await store.snooze(worker.row(uid, .inboxes, in: inbox), .reply)
  }
  await server.deliver(201...202, answering: 150)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox) == [1, 2])
  await server.move(1, from: "INBOX", to: "Trash")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox) == [2])
  try await store.snooze(worker.row(2, .snoozed, in: inbox), nil)
  let listed = try await worker.uids(.inboxes, in: inbox)
  #expect(!listed.contains(1) && listed.contains(2))
}

@Test @MainActor private func imapDueMailReturnsToTheInboxAfterOlderMailIsRead() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  try await store.snooze(worker.row(1, .inboxes, in: inbox), .reply)
  await server.deliver(201...201, answering: 150)
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let unread = try #require(await worker.savedInbox().unread)
  try await store.snooze(worker.row(1, .snoozed, in: inbox), nil)
  #expect(try await worker.uids(.inboxes, in: inbox).contains(1))
  #expect(await worker.savedInbox().unread == unread + 1)
  await server.deliver(202...202, answering: 150)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.inboxes, in: inbox).contains(1))
  #expect(await worker.savedInbox().unread == unread + 1)
  // Older mail that was read before still has it as unread.
  await server.see(1)
  try await worker.refresh(allowBackfill: { false })
  #expect(await worker.savedInbox().unread == unread)
  let older = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: .max).rows
  #expect(older.filter { $0.source.imap?.uid == 1 }.map(\.message.unread) == [false])
  await server.move(1, from: "INBOX", to: "Trash")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !worker.uids(.inboxes, in: inbox, pages: .max).contains(1))
  #expect(await worker.savedInbox().unread == unread)
}

@Test @MainActor private func imapSnoozedAgreesWithOlderMail() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  for uid: UInt32 in [1, 2] {
    try await store.snooze(worker.row(uid, .inboxes, in: inbox), .reply)
  }
  await server.deliver(201...202, answering: 150)
  try await worker.refresh(allowBackfill: { false })
  // Older mail is read after another client changed what is kept.
  await server.see(1)
  while try await worker.backfillStep() {}
  let unread = try #require(await worker.savedInbox().unread)
  #expect(try await !worker.row(1, .snoozed, in: inbox).message.unread)
  try await store.snooze(worker.row(1, .snoozed, in: inbox), nil)
  #expect(await worker.savedInbox().unread == unread)
  // And it is changed after that mail was read.
  await server.move(2, from: "INBOX", to: "Trash")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox, pages: .max).isEmpty)
  #expect(try await !worker.uids(.unified(.all), in: inbox, pages: .max).contains(2))
}

@Test(arguments: [true, false]) @MainActor
private func imapDueMailWithoutAPlaceOutlivesARelaunch(pushedOutBefore: Bool) async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  let store = MailCollections(vault, profile: "personal", workers: [worker])
  try await store.snooze(worker.row(1, .inboxes, in: inbox), .reply)
  if pushedOutBefore {
    await server.deliver(201...201, answering: 150)
    try await worker.refresh(allowBackfill: { false })
  }
  try await store.snooze(worker.row(1, .snoozed, in: inbox), nil)

  // The system refreshes the mail before any window opens.
  let relaunched = MailboxWorker(mailbox: server, profile: "personal")
  await relaunched.adopt(snoozes: vault.open(.snoozes))
  await server.deliver(202...202, answering: 150)
  try await relaunched.refresh(allowBackfill: { false })
  let window = try await relaunched.open(profile: "personal")
  #expect(try await relaunched.uids(.inboxes, in: window).contains(1))
}

@Test @MainActor private func imapSnoozedOffersNoChangeWhileARestoreWaits() async throws {
  let server = KeptUIDServer(["INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  let row = try #require(rows.first { $0.source.imap?.uid == 4 })
  try await store.snooze(row, .reply)
  try await worker.organize(.trash, row.source, in: inbox)
  try await worker.reconnect()
  try await worker.refresh()
  let trash = try await worker.saved(.unified(.trash), in: inbox, query: nil, pins: [])
  let trashed = try #require(trash.rows.first)
  #expect(trash.canRestore(trashed))
  // No connection answers, so the restore waits.
  try await worker.organize(.restore(from: "Trash"), trashed.source, in: inbox)
  let snoozed = try await worker.saved(.snoozed, in: inbox, query: nil, pins: [])
  let waiting = try #require(snoozed.rows.first)
  #expect(waiting.message.inView("INBOX"))
  #expect(!snoozed.canRestore(waiting) && !snoozed.canArchive(waiting))
  #expect(snoozed.destinations(for: waiting).isEmpty && !snoozed.canTransfer(waiting))
}

@Test @MainActor private func imapOpenWindowListsADueMessageItHasNoPlaceFor() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 1 }), .reply)
  await server.deliver(201...201, answering: 150)
  try await worker.refresh(allowBackfill: { false })
  let snoozed = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(snoozed.first), nil)
  let window = try await worker.open(profile: "personal")
  var updates = window.snapshots.makeAsyncIterator()
  let listed = try #require(await updates.next()?.rows)
  #expect(listed.count == 201)
  let last = try #require(listed.last)
  #expect(last.imap?.uid == 1)
  try await worker.organize(.archive, last, in: window)
}

@Test @MainActor private func imapSnoozedListsWhatNewerMailPushedOutOfTheWindow() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 1 }), .reply)
  await server.deliver(201...201, answering: 150)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  while try await worker.backfillStep() {}
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
}

@Test(.hangLimit) @MainActor
private func imapSnoozedKeepsMailUntilHistoryHasDownloadedIt() async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  await server.deliver(201...201, answering: 201)
  try await worker.refresh(allowBackfill: { false })
  let row = try await worker.row(201, .inboxes, in: inbox)
  _ = try await worker.presentation(row.source, in: inbox) { NoImages() }
  try await store.snooze(row, .reply)
  await server.deliver(202...401, answering: 202)
  try await worker.refresh(allowBackfill: { false })
  // History reads the newest of the new mail first.
  var steps = 0
  while try await worker.backfillStep() {
    steps += 1
    #expect(try await worker.uids(.snoozed, in: inbox) == [201])
    #expect(await server.bodies.keys.elementsEqual(["7.201.INBOX"]))
  }
  #expect(steps > 2)
}

// The Archive's history has read past the UID that the message keeps there, or not as far.
@Test(.hangLimit, arguments: [4, 10] as [UInt32]) @MainActor
private func imapBodySavedAfterAMoveLeavesWithItsMessage(uid: UInt32) async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": [],
  ])
  await server.deliver(10...10, answering: 10)
  try await worker.refresh(allowBackfill: { false })
  let row = try await worker.row(uid, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  let gate = Gate()
  await server.hold(gate, of: "Archive")
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
  let moved = try await worker.row(uid, .snoozed, in: inbox)
  _ = try await worker.presentation(moved.source, in: inbox) { NoImages() }
  #expect(await server.bodies.keys.elementsEqual(["7.\(uid).Archive"]))
  // Another client deletes it before this device has read the folder.
  await server.move(uid, from: "Archive", to: "Trash")
  _ = try await worker.presentation(moved.source, in: inbox) { NoImages() }
  await server.hold(nil)
  gate.open()
  // The folder's list alone tells that it is gone.
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox).isEmpty)
  #expect(await server.bodies.isEmpty)
}

@Test(.hangLimit) @MainActor
private func imapSnoozedOpensAMovedMessageWhoseFolderIsNumberedAnew() async throws {
  let server = KeptUIDServer(["INBOX": [1, 4], "Archive": [2], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  let row = try await worker.row(4, .inboxes, in: inbox)
  try await MailCollections(vault, profile: "personal", workers: [worker]).snooze(row, .reply)
  let gate = Gate()
  await server.hold(gate, of: "Archive")
  defer { gate.open() }
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
  let moved = try await worker.row(4, .snoozed, in: inbox)
  _ = try await worker.presentation(moved.source, in: inbox) { NoImages() }
  #expect(await server.bodies.keys.elementsEqual(["7.4.Archive"]))

  await server.renumber("Archive")
  let relaunched = MailboxWorker(mailbox: server, profile: "personal")
  await relaunched.adopt(snoozes: vault.open(.snoozes))
  let window = try await relaunched.open(profile: "personal")
  while try await relaunched.backfillStep() {
    let listed = try await relaunched.row(4, .snoozed, in: window)
    let reader = try await relaunched.presentation(listed.source, in: window) { NoImages() }
    #expect(reader.body.plainText == "Text 4")
  }
  #expect(await server.bodies.keys.elementsEqual(["8.4.Archive"]))
}

// The server keeps a message's UID when another client moves it here, so history had read past it.
@Test(.hangLimit) @MainActor
private func imapSnoozedKeepsMailThatCameBelowWhatHistoryHadRead() async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": Set(2...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  await server.move(1, from: "", to: "INBOX")
  try await worker.refresh(allowBackfill: { false })
  let row = try await worker.row(1, .inboxes, in: inbox)
  _ = try await worker.presentation(row.source, in: inbox) { NoImages() }
  try await store.snooze(row, .reply)
  await server.deliver(201...201, answering: 201)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  #expect(await server.bodies.keys.elementsEqual(["7.1.INBOX"]))
  while try await worker.backfillStep() {
    #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  }
  #expect(await server.bodies.keys.elementsEqual(["7.1.INBOX"]))
}

@Test(.hangLimit, arguments: [true, false]) @MainActor
private func imapSnoozedKeepsMailThatIsBackBeforeHistoryKnows(stays: Bool) async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  await server.move(1, from: "INBOX", to: "")
  try await worker.refresh(allowBackfill: { false })
  await server.move(1, from: "", to: "INBOX")
  try await worker.refresh(allowBackfill: { false })
  try await store.snooze(worker.row(1, .inboxes, in: inbox), .reply)
  await server.deliver(201...201, answering: 201)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  if !stays { await server.move(1, from: "INBOX", to: "") }
  while try await worker.backfillStep() {
    if stays { #expect(try await worker.uids(.snoozed, in: inbox) == [1]) }
  }
  #expect(try await worker.uids(.snoozed, in: inbox) == (stays ? [1] : []))
}

/// Snoozes an Inbox message and archives it.
@MainActor private func archiveSnoozed(
  _ uid: UInt32, with worker: MailboxWorker, in inbox: MailboxWorker.Inbox, store: MailCollections
) async throws {
  let row = try await worker.row(uid, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
private func imapSnoozedTellsAMovedMessageFromAnotherOneWithItsName(downloaded: Bool) async throws {
  let server = KeptUIDServer(
    ["INBOX": [1], "Archive": Set(2...300), "Spam": [], "Trash": []], names: false)
  for uid: UInt32 in 5...6 { await server.share(uid, with: 1) }
  if !downloaded { await server.failHistory(of: "Archive") }
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  try await archiveSnoozed(1, with: worker, in: inbox, store: store)
  if downloaded { while try await worker.backfillStep() {} }
  _ = try await worker.folder("Archive", in: inbox)
  // All three are one Thread. Once it is downloaded, its newest message stands for it.
  #expect(try await worker.uids(.snoozed, in: inbox) == [downloaded ? 6 : 1])
}

@Test(.hangLimit) @MainActor
private func imapSnoozedOpensNoOtherMessageWithTheNameOfAMovedOne() async throws {
  let (server, worker, inbox, store) = try await keptUIDs(
    ["INBOX": [1], "Archive": [5], "Spam": [], "Trash": []], names: false)
  await server.share(5, with: 1)
  await server.fail("Archive")
  try await archiveSnoozed(1, with: worker, in: inbox, store: store)
  let row = try await worker.row(1, .snoozed, in: inbox)
  let located = try await worker.locatedID(row.source, in: inbox)
  #expect(located.uid == 1)
  await server.move(1, from: "Archive", to: "")
  await #expect(throws: MailboxFailure.unavailable) {
    try await worker.locatedID(row.source, in: inbox)
  }
}

@Test(.hangLimit) @MainActor
private func imapSnoozedShowsThatAMovedMessageWasRead() async throws {
  let server = KeptUIDServer([
    "INBOX": [1], "Archive": Set(2...201), "Spam": [], "Trash": [],
  ])
  // No later read brings downloaded mail up to date.
  await server.failHistory(of: "Archive")
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  try await archiveSnoozed(1, with: worker, in: inbox, store: store)
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await worker.row(1, .snoozed, in: inbox).message.unread)
  await server.see(1)
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await !worker.row(1, .snoozed, in: inbox).message.unread)
}

@Test(.hangLimit, arguments: [true, false], [true, false]) @MainActor
private func imapSnoozedShowsThatAMessageWasReadWhileItWasInTheInbox(
  listed: Bool, cached: Bool
) async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [300], "Archive": Set(1...(cached ? 200 : 201)), "Spam": [], "Trash": [],
  ])
  if cached { _ = try await worker.folder("Archive", in: inbox) }
  // The history of Archive still has it unread.
  await server.move(1, from: "Archive", to: "INBOX")
  await server.see(1)
  try await worker.refresh(allowBackfill: { false })
  await server.fail("Archive")
  try await archiveSnoozed(1, with: worker, in: inbox, store: store)
  #expect(try await !worker.row(1, .snoozed, in: inbox).message.unread)
  if listed {
    await server.fail(nil)
    _ = try await worker.folder("Archive", in: inbox)
    #expect(try await !worker.row(1, .snoozed, in: inbox).message.unread)
  }
  try await worker.refresh()
  while try await worker.backfillStep() {}
  #expect(await worker.published?.imap?.arrivals?.isEmpty != false)
  #expect(try await !worker.row(1, .snoozed, in: inbox).message.unread)
}

@Test(.hangLimit) @MainActor
private func imapSnoozedFindsAMovedMessageThatNoCountShows() async throws {
  let (server, worker, inbox, store) = try await keptUIDs(
    ["INBOX": [202], "Archive": Set(1...201), "Spam": [], "Trash": []], names: false)
  _ = try await worker.folder("Archive", in: inbox)
  await server.move(1, from: "Archive", to: "")
  try await archiveSnoozed(202, with: worker, in: inbox, store: store)
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await worker.uids(.snoozed, in: inbox) == [202])
  while try await worker.backfillStep() {}
  #expect(try await worker.uids(.snoozed, in: inbox) == [202])
}

@Test(.hangLimit) @MainActor
private func imapHistoryFindsAMovedMessageThatTheServerDidNotName() async throws {
  let (server, worker, inbox, _) = try await keptUIDs(
    ["INBOX": [1], "Archive": Set(2...202), "Spam": [], "Trash": []], names: false)
  let vault = Collections(server.scope)
  let store = MailCollections(vault, profile: "personal", workers: [worker])
  await server.move(2, from: "Archive", to: "")
  // The app quits before it has read the folder.
  await server.fail("Archive")
  try await archiveSnoozed(1, with: worker, in: inbox, store: store)
  await server.fail(nil)
  let relaunched = MailboxWorker(mailbox: server, profile: "personal")
  await relaunched.adopt(snoozes: vault.open(.snoozes))
  try await relaunched.refresh(allowBackfill: { false })
  let window = try await relaunched.open(profile: "personal")
  while try await relaunched.backfillStep() {}
  #expect(try await relaunched.uids(.snoozed, in: window) == [1])
}

@Test(.hangLimit) @MainActor
private func imapSnoozedLosesAMovedMessageThatLeavesBelowTheWindow() async throws {
  let server = KeptUIDServer([
    "INBOX": [1], "Archive": Set(2...200), "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  try await archiveSnoozed(1, with: worker, in: inbox, store: store)
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  await server.move(1, from: "Archive", to: "")
  for uid: UInt32 in 201...202 { await server.file(uid, in: "Archive", answering: uid) }
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await worker.uids(.snoozed, in: inbox) == [])
}

@Test(.hangLimit) @MainActor
private func imapSnoozedFindsAMovedMessageThatTheServerDidNotName() async throws {
  let (server, worker, inbox, store) = try await keptUIDs(
    ["INBOX": [1], "Archive": Set(2...202), "Spam": [], "Trash": []], names: false)
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let row = try await worker.row(1, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  // The folder holds as much as before, and the message is below its window.
  await server.move(2, from: "Archive", to: "")
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
  try await worker.refresh()
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  while try await worker.backfillStep() {}
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
}

@Test(.hangLimit, arguments: [200, 201]) @MainActor
private func imapSnoozedKeepsAMovedMessageBelowTheWindowOfItsFolder(newest: UInt32) async throws {
  let server = KeptUIDServer([
    "INBOX": [1], "Archive": Set(2...newest), "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let row = try await worker.row(1, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  let gate = Gate()
  await server.hold(gate, of: "Archive")
  defer { gate.open() }
  try await worker.organize(.archive, row.source, in: inbox)
  try await worker.reconnect()
  let moved = try await worker.row(1, .snoozed, in: inbox)
  _ = try await worker.presentation(moved.source, in: inbox) { NoImages() }
  await server.hold(nil)
  gate.open()
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  // Newer mail can take its place in the window before history has read it.
  await server.file(newest + 1, in: "Archive", answering: newest + 1)
  _ = try await worker.folder("Archive", in: inbox)
  #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  #expect(await server.bodies.keys.elementsEqual(["7.1.Archive"]))
  while try await worker.backfillStep() {
    #expect(try await worker.uids(.snoozed, in: inbox) == [1])
  }
  #expect(await server.bodies.keys.elementsEqual(["7.1.Archive"]))
}

@Test(.hangLimit) @MainActor
private func imapSavedBodyStaysAsLongAsSnoozedNeedsIt() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(Collections(server.scope), profile: "personal", workers: [worker])
  for uid: UInt32 in [1, 2] {
    let row = try await worker.row(uid, .inboxes, in: inbox)
    _ = try await worker.presentation(row.source, in: inbox) { NoImages() }
  }
  try await store.snooze(worker.row(1, .inboxes, in: inbox), .reply)
  await server.deliver(201...202, answering: 201)
  try await worker.refresh(allowBackfill: { false })
  await server.deliver(203...203, answering: 203)
  try await worker.refresh(allowBackfill: { false })
  #expect(await server.bodies.keys.elementsEqual(["7.1.INBOX"]))
  // The server no longer has the text, which only this device's copy can show.
  await server.move(1, from: "INBOX", to: "Trash")
  let snoozed = try await worker.row(1, .snoozed, in: inbox)
  let reader = try await worker.presentation(snoozed.source, in: inbox) { NoImages() }
  #expect(reader.body.plainText == "Text 1")
  try await worker.refresh(allowBackfill: { false })
  #expect(await server.bodies.isEmpty)
}

@Test(arguments: ["Trash", "Drafts", nil]) @MainActor
private func imapSnoozedLeavesOutWhatAllMailRepeatsFromTrash(folder: String?) async throws {
  let server = KeptUIDServer([
    "INBOX": [1, 4], "All": [1, 4], "Drafts": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 4 }), .reply)
  // Archived mail is only in All Mail.
  await server.move(4, from: "INBOX", to: folder ?? "")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  #expect(try await worker.uids(.snoozed, in: inbox) == (folder == nil ? [4] : []))
}

@Test @MainActor private func imapSnoozedSaysThatItCannotReadTrash() async throws {
  let (server, worker, inbox, _) = try await keptUIDs([
    "INBOX": [1, 4], "All": [1, 4], "Spam": [], "Trash": [],
  ])
  let vault = Collections(server.scope)
  try await MailCollections(vault, profile: "personal", workers: [worker])
    .snooze(worker.row(4, .inboxes, in: inbox), .reply)
  await server.move(4, from: "INBOX", to: "Trash")
  // Only history has it there.
  for uid: UInt32 in 10...260 { await server.move(uid, from: "", to: "Trash") }
  try await worker.refresh()
  while try await worker.backfillStep() {}
  func failed() async throws -> Set<String>? {
    // Another process has not read that history yet.
    let next = MailboxWorker(mailbox: server, profile: "personal")
    let window = try await next.open(profile: "personal")
    await next.adopt(snoozes: vault.open(.snoozes))
    return try await next.saved(.snoozed, in: window, query: nil, pins: [])
      .coverage.first?.failedFolders
  }
  #expect(try await failed() == [])
  let saved = try await IMAPState.decode(server.read().document)
  await server.lose(try #require(saved.pass("Trash")).segments.map(\.name))
  #expect(try await failed() == ["Trash"])
}

@Test @MainActor private func imapReplyWithoutAMessageIDEndsTheSnoozeOfAMovedMessage()
  async throws
{
  let (server, worker, window, store) = try await keptUIDs([
    "INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": [],
  ])
  try await store.snooze(worker.row(2, .inboxes, in: window), .reply)
  await server.move(2, from: "INBOX", to: "")
  try await worker.refresh()
  await server.restore(2, as: 3)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: window) == [1])
  await server.omitMessageID(of: 4)
  await server.deliver(4...4, answering: 2)
  await server.receive(4, with: 2)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: window) == [1, 3, 4])
}

@Test(.hangLimit) @MainActor
private func imapReplyWithoutAMessageIDEndsTheSnoozeOfAnotherBelowMuchNewerMail() async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []])
  for uid: UInt32 in [2, 3] {
    await server.omitMessageID(of: uid)
    await server.deliver(uid...uid, answering: 1)
    await server.move(3, from: "INBOX", to: "")
  }
  await server.receive(3, with: 2)
  // History has the snoozed message before newer mail takes its place.
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let window = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  try await store.snooze(worker.row(2, .inboxes, in: window), .reply)
  await server.restore(3, as: 3)
  await server.deliver(10...208, answering: 10)
  try await worker.refresh()
  try await waitUntil { try await worker.uids(.snoozed, in: window).isEmpty }
}

@Test(.hangLimit) @MainActor
private func imapMessageSnoozedWhileASaveTakesItsPlaceStaysInSnoozed() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let window = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  let store = MailCollections(vault, profile: "personal", workers: [worker])
  // Before it has read the Snoozes, a commit keeps all mail.
  await worker.adopt(snoozes: vault.open(.snoozes))
  let row = try await worker.row(1, .inboxes, in: window)
  let gate = Gate()
  defer { gate.open() }
  await server.deliver(201...201, answering: 201)
  await server.hold(gate, saving: "7.201.INBOX")
  let refresh = Task { try await worker.refresh(allowBackfill: { false }) }
  await gate.entered()
  try await store.snooze(row, .reply)
  gate.open()
  try await refresh.value
  #expect(try await worker.uids(.snoozed, in: window) == [1])
  await server.deliver(202...202, answering: 202)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.uids(.snoozed, in: window) == [1])
}

@Test(.hangLimit) @MainActor
private func imapMailWithoutAPlaceInTheWindowIsReadWithOtherMail() async throws {
  let server = KeptUIDServer([
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let window = try await worker.open(profile: "personal")
  let store = MailCollections(Collections(server.scope), profile: "personal", workers: [worker])
  try await store.snooze(worker.row(1, .inboxes, in: window), .reply)
  await server.deliver(201...201, answering: 201)
  try await worker.refresh(allowBackfill: { false })
  try await store.snooze(worker.row(1, .snoozed, in: window), nil)

  let list = try SearchCoordinator(
    account: server.scope.account, profile: "personal", workers: [worker])
  let (shown, show) = AsyncStream.makeStream(of: [MailboxProjection.Row].self)
  let watch = Task {
    try await list.observe(.inboxes, pins: { [] }, query: "", openResult: { nil }) { next, _ in
      show.yield(next.rows.filter { [1, 201].contains($0.source.imap?.uid) })
    }
  }
  defer { watch.cancel() }
  var rows = [MailboxProjection.Row]()
  for await next in shown where next.count == 2 { rows = next; break }
  let outcome = try await list.apply(.toggleRead, to: rows) { _ in }
  #expect(outcome.changed == 2 && outcome.failures.isEmpty)
  await list.close()
}

@Test(.hangLimit) @MainActor
private func imapSnoozeThatArrivesAfterItsReplyLostItsPlaceEnds() async throws {
  let mail: [String: Set<UInt32>] = [
    "INBOX": Set(1...200), "Archive": [], "Spam": [], "Trash": [],
  ]
  let (device, mac, inbox, _) = try await keptUIDs(mail)
  let vault = Collections(device.scope)
  let server = KeptUIDServer(mail), phone = MailboxWorker(mailbox: server, profile: "personal")
  try await phone.refresh(allowBackfill: { false })
  await phone.adopt(snoozes: vault.open(.snoozes))
  let window = try await phone.open(profile: "personal")
  await server.deliver(201...201, answering: 200)
  try await phone.refresh(allowBackfill: { false })
  await server.deliver(202...401, answering: 202)
  try await phone.refresh(allowBackfill: { false })
  let leaving = await phone.published?.imap?.leavingMail?.map(\.uid)
  try #require(leaving?.contains(201) == true)

  // The other device has not read the reply yet.
  try await MailCollections(vault, profile: "personal", workers: [mac])
    .snooze(mac.row(200, .inboxes, in: inbox), .reply)
  await phone.adopt(snoozes: vault.open(.snoozes))
  try await waitUntil { await !phone.snoozesUnexamined }
  #expect(try await phone.uids(.snoozed, in: window).isEmpty)
}

@Test(.hangLimit, arguments: [true, false]) @MainActor
private func imapSnoozeEndsAtASavedReplyThatTheFirstSyncTakesAway(readable: Bool) async throws {
  let mail: [String: Set<UInt32>] = ["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []]
  let (device, mac, inbox, _) = try await keptUIDs(mail)
  let vault = Collections(device.scope)
  let (server, phone, _, _) = try await keptUIDs(mail)
  await server.deliver(3...3, answering: 2)
  try await phone.refresh()
  // The other device has not read the reply yet.
  try await MailCollections(vault, profile: "personal", workers: [mac])
    .snooze(mac.row(2, .inboxes, in: inbox), .reply)

  // The system refreshes the mail before any window opens.
  let relaunched = MailboxWorker(mailbox: server, profile: "personal")
  await relaunched.adopt(snoozes: vault.open(.snoozes))
  await server.move(3, from: "INBOX", to: "Archive")
  await server.setReadable(readable)
  try await relaunched.refresh(allowBackfill: { readable })
  await server.setReadable(true)
  let window = try await relaunched.open(profile: "personal")
  #expect(try await relaunched.uids(.inboxes, in: window) == [1, 2])
}

@Test(.hangLimit, arguments: [true, false], [true, false]) @MainActor
private func imapSnoozeEndsAtAReplyThatAnotherProcessSaved(
  first: Bool, scheduled: Bool
) async throws {
  let mail: [String: Set<UInt32>] = ["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []]
  let (device, mac, inbox, _) = try await keptUIDs(mail)
  let vault = Collections(device.scope)
  let (server, phone, window, _) = try await keptUIDs(mail)
  try await MailCollections(vault, profile: "personal", workers: [mac])
    .snooze(mac.row(2, .inboxes, in: inbox), .reply)

  func snooze() async throws {
    await phone.adopt(snoozes: vault.open(.snoozes))
    try await waitUntil { await !phone.snoozesUnexamined }
  }
  if !first { try await snooze() }
  await server.deliver(3...3, answering: 2)
  // It does not know of the Snooze yet.
  try await MailboxWorker(mailbox: server, profile: "personal").refresh()
  if first { try await snooze() }
  await server.move(3, from: "INBOX", to: "Archive")
  if scheduled { try await phone.scheduledRefresh() } else { try await phone.refresh() }
  #expect(try await phone.uids(.inboxes, in: window) == [1, 2])
}

@Test(.hangLimit) @MainActor
private func imapSnoozeEndsAtAReplyThatAnotherProcessSavesAsASyncBegins() async throws {
  let (server, worker, window, store) = try await keptUIDs([
    "INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": [],
  ])
  try await store.snooze(worker.row(2, .inboxes, in: window), .reply)
  try await waitUntil { await !worker.snoozesUnexamined }
  let gate = Gate()
  defer { gate.open() }
  await server.holdLookup(gate)
  let refresh = Task { try await worker.refresh(allowBackfill: { false }) }
  await gate.entered()
  await server.deliver(3...3, answering: 2)
  try await MailboxWorker(mailbox: server, profile: "personal").refresh()
  await server.move(3, from: "INBOX", to: "Archive")
  gate.open()
  try await refresh.value
  #expect(try await worker.uids(.inboxes, in: window) == [1, 2])
}

@Test(.hangLimit) @MainActor
private func imapSnoozeEndsAtASavedReplyThatLeavesWhileItIsCompared() async throws {
  let mail: [String: Set<UInt32>] = ["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []]
  let (device, mac, inbox, _) = try await keptUIDs(mail)
  let vault = Collections(device.scope)
  let snoozes = MailCollections(vault, profile: "personal", workers: [mac])
  try await snoozes.snooze(mac.row(1, .inboxes, in: inbox), .reply)

  // Only history has the reply on the phone, below much newer mail.
  let server = KeptUIDServer(mail), phone = MailboxWorker(mailbox: server, profile: "personal")
  await server.deliver(3...3, answering: 2)
  await server.deliver(10...300, answering: 10)
  try await phone.refresh()
  while try await phone.backfillStep() {}
  let window = try await phone.open(profile: "personal")
  await phone.adopt(snoozes: vault.open(.snoozes))
  try await waitUntil { await !phone.snoozesUnexamined }

  try await snoozes.snooze(mac.row(2, .inboxes, in: inbox), .reply)
  let gate = Gate()
  defer { gate.open() }
  await server.holdLocalLookup(gate)
  await phone.adopt(snoozes: vault.open(.snoozes))
  await gate.entered()
  await server.move(3, from: "INBOX", to: "Archive")
  try await phone.refresh()
  while try await phone.backfillStep() {}
  gate.open()
  await phone.examineSnoozes()
  #expect(try await phone.uids(.snoozed, in: window) == [1])
}

@Test(.hangLimit) @MainActor
private func imapSnoozeKnowsMailThatJustLostItsPlace() async throws {
  let server = KeptUIDServer(["INBOX": [], "Archive": [], "Spam": [], "Trash": []])
  await server.deliver(1...1, answering: 1)
  await server.deliver(2...2, answering: 1)
  await server.receive(2, with: 1)
  await server.deliver(3...200, answering: 3)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  await worker.adopt(snoozes: vault.open(.snoozes))
  await server.deliver(201...201, answering: 3)
  try await worker.refresh(allowBackfill: { false })
  let leaving = await worker.published?.imap?.leavingMail?.map(\.uid)
  try #require(leaving == [1])

  try await MailCollections(vault, profile: "personal", workers: [worker])
    .snooze(worker.row(2, .inboxes, in: inbox), .reply)
  try await waitUntil { await !worker.snoozesUnexamined }
  #expect(try await worker.uids(.snoozed, in: inbox) == [2])
}

@Test(.hangLimit) @MainActor
private func imapSnoozeEndsAtAReplyThatAMailRuleFiles() async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []])
  var rule = MailRule()
  rule.name = "Replies"
  rule.conditions = [.init(field: .subject, value: "3")]
  rule.actions = [.archive]
  // The server dates its mail from 1970.
  let worker = MailboxWorker(
    mailbox: server, profile: "personal", rules: { [rule] in [rule] }, now: { 0 })
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  try await MailCollections(Collections(server.scope), profile: "personal", workers: [worker])
    .snooze(worker.row(2, .inboxes, in: inbox), .reply)
  await server.deliver(3...3, answering: 2)
  try await worker.refresh()
  #expect(try await !worker.uids(.inboxes, in: inbox).contains(3))
  try await waitUntil { try await worker.uids(.snoozed, in: inbox).isEmpty }
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
private func imapSnoozeThatArrivesWhileItsReplyIsSavedEnds(archived: Bool) async throws {
  let mail: [String: Set<UInt32>] = ["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []]
  let (device, mac, inbox, _) = try await keptUIDs(mail)
  let vault = Collections(device.scope)
  try await MailCollections(vault, profile: "personal", workers: [mac])
    .snooze(mac.row(2, .inboxes, in: inbox), .reply)

  // Only history has the reply on the phone, below much newer mail.
  let server = KeptUIDServer(mail), phone = MailboxWorker(mailbox: server, profile: "personal")
  await server.deliver(3...3, answering: 2)
  await server.deliver(10...300, answering: 10)
  let gate = Gate()
  defer { gate.open() }
  await server.hold(gate, saving: "7.3.INBOX")
  try await phone.refresh(allowBackfill: { false })
  let window = try await phone.open(profile: "personal")
  let backfill = Task { while try await phone.backfillStep() {} }
  await gate.entered()
  await phone.adopt(snoozes: vault.open(.snoozes))
  await phone.examineSnoozes()
  let examination = Gate()
  defer { examination.open() }
  if archived { await server.holdLocalLookup(examination) }
  gate.open()
  if archived {
    // Another mail app archives the reply before this device looks for it again.
    await examination.entered()
    await server.move(3, from: "INBOX", to: "Archive")
  }
  try await backfill.value
  if archived {
    try await phone.refresh()
    while try await phone.backfillStep() {}
    examination.open()
  }
  try await waitUntil { try await phone.uids(.snoozed, in: window).isEmpty }
}

@Test(arguments: [false, true]) @MainActor
private func imapSnoozeOutlivesANewUIDOfItsMessage(dated: Bool) async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 2 }), .reply)
  await server.move(2, from: "INBOX", to: "")
  try await worker.refresh()
  await server.restore(2, as: 3)
  // The server can date it anew.
  if dated { await server.receive(2, with: 3) }
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
  #expect(try await worker.uids(.snoozed, in: inbox) == [3])
  // A reply of the same moment has another Message-ID.
  await server.deliver(4...4, answering: 2)
  await server.receive(4, with: 2)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox) == [1, 3, 4])
}

@Test(arguments: [false, true]) @MainActor
private func imapSnoozeOutlivesANewUIDOfAnotherMessageOfItsMoment(deep: Bool) async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []])
  await server.deliver(3...3, answering: 2)
  await server.receive(3, with: 2)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  let store = MailCollections(vault, profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 2 }), .reply)
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
  // Another mail app archives the one that the Snooze is not anchored at, and brings it back.
  let saved = try decode(Snoozes.self, #require(vault.open(.snoozes).document))
  let anchor = try #require(saved.snoozes.first?.message)
  let beside: UInt32 = anchor.contains(".3.") ? 2 : 3
  await server.move(beside, from: "INBOX", to: "")
  try await worker.refresh()
  await server.restore(beside, as: 4)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
  guard deep else {
    // A reply of the same moment still ends it.
    await server.deliver(5...5, answering: 2)
    await server.receive(5, with: 2)
    try await worker.refresh()
    #expect(try await worker.uids(.inboxes, in: inbox).count == 4)
    return
  }
  // Another process reads both only from history.
  await server.deliver(10...260, answering: 1)
  try await worker.refresh()
  while try await worker.backfillStep() {}
  await worker.close(inbox)
  let next = MailboxWorker(mailbox: server, profile: "personal")
  let window = try await next.open(profile: "personal")
  await next.adopt(snoozes: vault.open(.snoozes))
  await next.examineSnoozes()
  #expect(try await next.uids(.snoozed, in: window) == [4])
  await server.deliver(261...261, answering: 2)
  try await next.refresh()
  #expect(try await next.uids(.snoozed, in: window).isEmpty)
}

@Test(arguments: [false, true]) @MainActor
private func imapSnoozeOutlivesALaterDateOfAnOlderMessage(deep: Bool) async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []])
  await server.deliver(3...3, answering: 2)
  // Only older history has the message when its Thread is snoozed.
  if deep {
    await server.receive(3, with: 300)
    await server.deliver(10...260, answering: 1)
  }
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let vault = Collections(server.scope)
  let store = MailCollections(vault, profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: .max).rows
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 3 }), .reply)
  await server.move(2, from: "INBOX", to: "")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  await server.restore(2, as: 301)
  await server.receive(2, with: 301)
  try await worker.refresh()
  #expect(try await worker.uids(.snoozed, in: inbox) == [301])
  await server.deliver(302...302, answering: 2)
  try await worker.refresh()
  #expect(try await worker.uids(.snoozed, in: inbox).isEmpty)
}

@Test @MainActor private func imapSnoozeEndsAtAReplyWithTheNameOfAnOlderMessage() async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 2], "Spam": [], "Trash": [],
  ])
  await server.deliver(3...3, answering: 2)
  try await worker.refresh()
  try await store.snooze(worker.row(3, .inboxes, in: inbox), .reply)
  #expect(try await worker.uids(.snoozed, in: inbox) == [3])
  await server.deliver(4...4, answering: 2)
  await server.share(4, with: 2)
  try await worker.refresh()
  #expect(try await worker.uids(.snoozed, in: inbox).isEmpty)
}

@Test @MainActor private func imapSnoozeNeedsNoOlderMail() async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Spam": [], "Trash": []])
  await server.deliver(10...260, answering: 1)
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh()
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let row = try await worker.row(260, .inboxes, in: inbox)
  await server.damage("7.1.INBOX")
  try await MailCollections(Collections(server.scope), profile: "personal", workers: [worker])
    .snooze(row, .reply)
  #expect(try await worker.uids(.snoozed, in: inbox) == [260])
}

@Test @MainActor private func imapSnoozeKnowsAReplyOfItsMomentBelowMuchNewerMail() async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": [],
  ])
  try await store.snooze(worker.row(2, .inboxes, in: inbox), .reply)
  // Only older history has the snoozed message when its reply is saved.
  await server.deliver(3...3, answering: 2)
  await server.receive(3, with: 2)
  await server.deliver(10...266, answering: 1)
  try await worker.refresh()
  while try await worker.backfillStep() {}
  try await waitUntil { try await worker.uids(.snoozed, in: inbox).isEmpty }
}

@Test @MainActor private func imapSnoozeOfAnotherDeviceEndsBeforeItsMessageIsRead() async throws {
  let (server, worker, inbox, _) = try await keptUIDs([
    "INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": [],
  ])
  let vault = Collections(server.scope)
  try await MailCollections(vault, profile: "personal", workers: [worker])
    .snooze(worker.row(2, .inboxes, in: inbox), .reply)
  // This device reads older mail one message at a time, the reply of the same moment first.
  let other = KeptUIDServer(
    ["INBOX": [1, 2], "Archive": [], "Spam": [], "Trash": []], limit: 1)
  await other.deliver(3...3, answering: 2)
  await other.receive(3, with: 2)
  await other.deliver(10...215, answering: 1)
  let late = MailboxWorker(mailbox: other, profile: "personal")
  try await late.refresh(allowBackfill: { false })
  await late.adopt(snoozes: vault.open(.snoozes))
  let window = try await late.open(profile: "personal")
  while try await late.backfillStep() {}
  let listed = try await late.uids(.inboxes, in: window, pages: .max)
  #expect(listed.prefix(3) == [1, 2, 3])
}

@Test @MainActor private func openIMAPMessageThatOnlyItsServerHasFollowsASnooze() async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 2], "Filed": [], "Archive": [], "Spam": [], "Trash": [],
  ])
  let row = try await worker.row(2, .inboxes, in: inbox)
  try await store.snooze(row, .reply)
  // An invitation that the Outbox answers opens without a saved copy.
  await server.file(3, in: "Filed", answering: 2)
  let window = try SearchCoordinator(
    account: server.scope.account, profile: "personal", workers: [worker])
  var shown = MailboxProjection()
  let observing = Task {
    try await window.observe(.inboxes, pins: { [] }, openResult: { nil }) { list, _ in
      shown = list
    }
  }
  defer { observing.cancel() }
  try await waitUntil { shown.rows.count == 1 }
  let id = try #require(
    await window.hold("7.3.Filed", thread: false, in: server.scope, online: true))
  try await waitUntil { shown.row(id)?.snooze == .reply }
  let gate = Gate()
  defer { gate.open() }
  await server.holdLookup(gate)
  try await store.snooze(row, nil)
  try await waitUntil { shown.row(id).map { $0.snooze == nil } == true && shown.rows.count == 2 }
}

@Test @MainActor private func imapSnoozeOutlivesADraftInTheInbox() async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 2], "Spam": [], "Trash": [],
  ])
  try await store.snooze(worker.row(2, .inboxes, in: inbox), .reply)
  await server.draft(3, answering: 2)
  try await worker.refresh()
  while try await worker.backfillStep() {}
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
  await server.deliver(4...4, answering: 2)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox).contains(2))
}

// A new time, or another Snooze that is chosen from the draft itself.
@Test(arguments: [false, true]) @MainActor
private func imapSnoozeChosenAfterADraftKnowsItsMessage(fromDraft: Bool) async throws {
  let (server, worker, inbox, store) = try await keptUIDs([
    "INBOX": [1, 2], "Spam": [], "Trash": [],
  ])
  try await store.snooze(worker.row(2, .inboxes, in: inbox), .reply)
  await server.draft(3, answering: 2)
  try await worker.refresh()
  if fromDraft {
    try await store.snooze(worker.row(2, .snoozed, in: inbox), nil)
    try await store.snooze(worker.row(3, .inboxes, in: inbox), .reply)
  } else {
    let later = Date(timeIntervalSinceNow: 86_400)
    try await store.snooze(worker.row(2, .snoozed, in: inbox), .until(later))
  }
  await server.move(2, from: "INBOX", to: "")
  try await worker.refresh()
  await server.restore(2, as: 4)
  await server.receive(2, with: 4)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox) == [1])
}

// The first read of older mail can fail once.
@Test(arguments: [0, 1]) @MainActor
private func imapSnoozeKnowsAReplyThatOnlyHistoryHas(failures: Int) async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Spam": [], "Trash": []])
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  // It comes after the window was read and before history is.
  await server.deliver(3...3, answering: 2)
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let store = MailCollections(
    Collections(server.scope), profile: "personal", workers: [worker])
  let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: .max).rows
  await server.fail(failures)
  try await store.snooze(#require(rows.first { $0.source.imap?.uid == 2 }), .reply)
  #expect(await server.failures == 0)
  #expect(try await worker.uids(.inboxes, in: inbox, pages: .max) == [1])

  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox, pages: .max) == [1])
  await server.deliver(4...4, answering: 2)
  try await worker.refresh()
  #expect(try await worker.uids(.inboxes, in: inbox, pages: .max) == [1, 2, 3, 4])
}

// The IMAP server stops the first of two moves, and Gmail answers last. The person discards that move
// meanwhile, and the second one is still being sent.
@Test(.hangLimit) private func aDiscardedMoveIsNotReportedForTheOneBehindIt() async throws {
  let server = KeptUIDServer(["INBOX": [1, 2], "Archive": []])
  let gmail = Gmail(count: 1, account: server.scope.account.id)
  let imap = MailboxWorker(mailbox: server, profile: "personal"), write = Gate(), move = Gate()
  defer {
    write.open()
    move.open()
  }
  let workers = [imap, await gmail.worker()]
  for worker in workers { try await worker.refresh(allowBackfill: { false }) }
  let list = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: workers)
  await gmail.duringWrite { try? await write.hold() }
  var archived = try await list.apply(.archive, to: try await list.project(.inboxes).rows) { _ in }
  archived.saved.sort { first, _ in first === imap }
  let queued = await imap.published?.imap?.pending?.map(\.message.uid) ?? []
  try #require(queued.count == 2)
  await server.loseMove(of: queued[0])
  await server.hold(move, moving: queued[1])
  let sent = Task { [archived] in await list.send(archived) }
  await write.entered()
  let stopped = try #require(await imap.savedCoverage().changes.first)
  let discarding = Task { try await imap.recover(stopped.token, .discard) }
  await move.entered()
  write.open()
  #expect(await sent.value.isEmpty)
  move.open()
  try await discarding.value
  await list.close()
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

extension InboxModel {
  fileprivate var uids: [UInt32] { snapshot?.rows.compactMap(\.source.imap?.uid).sorted() ?? [] }
}

// Each test lists a folder as a window does. Nothing refreshes the mailbox after the first
// synchronization, so only the opening or the move can show the new mail.
@Suite(.hangLimit) @MainActor struct IMAPOpenedFolderTests {
  private func synchronized(
    _ folders: [String: Set<UInt32>], names: Bool = true, saving folder: String? = nil
  ) async throws -> (KeptUIDServer, MailboxWorker) {
    let server = KeptUIDServer(folders, names: names)
    let worker = MailboxWorker(mailbox: server, profile: "personal")
    try await worker.refresh()
    if let folder {
      let inbox = try await worker.open(profile: "personal")
      _ = try await worker.folder(folder, in: inbox)
      await worker.close(inbox)
    }
    return (server, worker)
  }

  private func scene(_ worker: MailboxWorker) -> MobileScene {
    MobileScene(
      connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
      drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
  }

  @Test(arguments: ["Archive", "Spam", "Trash", "Travel"])
  func anOpenedFolderReadsItsServer(_ folder: String) async throws {
    let (server, worker) = try await synchronized([
      "INBOX": [1, 4, 5], "Archive": [2], "Spam": [3], "Trash": [6], "Travel": [7],
    ])
    let saved = try #require(["Archive": 2, "Spam": 3, "Trash": 6, "Travel": 7][folder])
    let mobile = scene(worker)
    defer { mobile.retire() }
    // A combined mailbox, where the folder has that role.
    let destination: MailboxDestination =
      switch folder {
      case "Archive": .unified(.archive)
      case "Spam": .unified(.spam)
      case "Trash": .unified(.trash)
      default: .mailbox(worker.scope, folder: folder)
      }
    await server.move(4, from: "INBOX", to: folder)
    mobile.navigate(.list(destination))
    let watch = Task { await mobile.observe() }
    defer { watch.cancel() }
    try await waitUntil { mobile.inbox.uids == [UInt32(saved), 4].sorted() }

    // Choosing it again in Mailboxes reads it again.
    await server.move(5, from: "INBOX", to: folder)
    mobile.showsMailboxes = true
    mobile.navigate(.list(destination))
    try await waitUntil { mobile.inbox.uids == [UInt32(saved), 4, 5].sorted() }
    #expect(await server.opened == ["INBOX", folder, folder])

    // So does choosing it to leave a search.
    await server.move(1, from: "INBOX", to: folder)
    watch.cancel()
    await watch.value
    let after = try await leaveSearch(mobile, to: destination)
    defer { after.cancel() }
    try await waitUntil { mobile.inbox.uids == [UInt32(saved), 1, 4, 5].sorted() }
  }

  /// Searches the open folder, then chooses that folder again.
  private func leaveSearch(_ mobile: MobileScene, to destination: MailboxDestination) async throws
    -> Task<Void, Never>
  {
    mobile.searching = true
    mobile.query = "from:pat"
    let search = Task { await mobile.observe() }
    try await waitUntil { mobile.inbox.loadedQuery == "from:pat" }
    mobile.navigate(.list(destination))
    search.cancel()
    await search.value
    return Task { await mobile.observe() }
  }

  @Test func aRestoredFolderIsReadOnceAPersonChoosesIt() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4], "Archive": [2]], saving: "Archive")
    await server.move(4, from: "INBOX", to: "Archive")
    let first = scene(worker)
    first.navigate(.list(.unified(.archive)))
    let mobile = scene(worker)
    mobile.restore(try #require(first.place))
    first.retire()
    defer { mobile.retire() }
    let watch = Task { await mobile.observe() }
    try await waitUntil { mobile.inbox.uids == [2] }
    watch.cancel()
    await watch.value
    let after = try await leaveSearch(mobile, to: .unified(.archive))
    defer { after.cancel() }
    try await waitUntil { mobile.inbox.uids == [2, 4] }
    #expect(await server.opened == ["INBOX", "Archive", "Archive"])
  }

  @Test func choosingAFolderWhileItsListIsReplacedStillReadsIt() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4, 5], "Archive": [2]], saving: "Archive")
    let archive = InboxModel(workers: [worker])
    func observe() -> Task<Void, Never> {
      Task {
        await archive.observe(profile: "personal", view: .unified(.archive), automatic: true)
      }
    }
    // No list shows yet.
    await server.move(4, from: "INBOX", to: "Archive")
    archive.openAgain()
    let first = observe()
    try await waitUntil { archive.uids == [2, 4] }
    first.cancel()
    await first.value
    // The second choice comes before the next list has seen the first.
    await server.move(5, from: "INBOX", to: "Archive")
    archive.openAgain(relisting: true)
    archive.openAgain()
    let second = observe()
    defer { second.cancel() }
    try await waitUntil { archive.uids == [2, 4, 5] }
  }

  // As Refresh and Try Again do. History alone does not put new mail in the open list.
  @Test func aSynchronizationReadsAnOpenFolderAlsoAfterItFailed() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4, 5], "Archive": [2]], saving: "Archive")
    await server.move(4, from: "INBOX", to: "Archive")
    await server.fail("Archive")
    let archive = InboxModel(workers: [worker])
    let watch = Task { await archive.observe(profile: "personal", view: .unified(.archive)) }
    defer { watch.cancel() }
    try await waitUntil { archive.snapshot?.coverage.first?.failedFolders == ["Archive"] }
    #expect(archive.uids == [2])
    await server.fail(nil)
    try await worker.refresh(allowBackfill: { false })
    try await waitUntil {
      archive.uids == [2, 4] && archive.snapshot?.coverage.first?.failedFolders.isEmpty == true
    }
    await server.move(5, from: "INBOX", to: "Archive")
    try await worker.refresh(allowBackfill: { false })
    try await waitUntil { archive.uids == [2, 4, 5] }
    // A closed list asks for nothing.
    watch.cancel()
    await watch.value
    let reads = await server.opened
    try await worker.refresh(allowBackfill: { false })
    #expect(await server.opened == reads + ["INBOX"])
  }

  @Test func aFolderOpenedBeforeTheFirstSynchronizationIsReadByIt() async throws {
    let server = KeptUIDServer(["INBOX": [1], "Archive": [2]])
    let worker = MailboxWorker(mailbox: server, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try? await worker.openView(.unified(.archive), in: inbox)
    #expect(await server.opened.isEmpty)
    try await worker.refresh(allowBackfill: { false })
    #expect(await server.opened == ["INBOX", "Archive"])
    #expect(try await worker.uids(.unified(.archive), in: inbox) == [2])
  }

  // The synchronization read the folder after the move. The move's own read still asks the server,
  // for the person who opened the folder while it waits.
  @Test func anOpeningThatJoinsTheReadOfAMoveReadsTheServer() async throws {
    let (server, worker) = try await synchronized([
      "INBOX": [1, 4, 5], "Archive": [2], "Spam": [6], "Trash": [3],
    ])
    let archive = try await worker.open(profile: "personal")
    let spam = try await worker.open(profile: "personal")
    let trash = try await worker.open(profile: "personal")
    try await worker.openView(.unified(.archive), in: archive)
    try await worker.openView(.unified(.trash), in: trash)
    let first = Gate(), second = Gate()
    defer {
      first.open()
      second.open()
    }
    await server.hold(first)
    let opening = Task { try await worker.openView(.unified(.spam), in: spam) }
    await first.entered()
    // In line behind it: the synchronization, then the read of the move.
    let refresh = Task { try await worker.refresh(allowBackfill: { false }) }
    try await waitUntil { await worker.reads.requests != nil }
    let row = try #require(
      try await worker.saved(.inboxes, in: archive, query: nil, pins: [], pages: 1).rows
        .first { $0.source.imap?.uid == 4 })
    try await worker.organize(.archive, row.source, in: archive)
    try await worker.reconnect()
    try await waitUntil { await worker.reads.joinable["Archive"] != nil }
    await server.hold(second, of: "Trash")
    first.open()
    // The synchronization has read Archive and now reads Trash.
    await second.entered()
    await server.move(5, from: "INBOX", to: "Archive")
    let again = Task { try await worker.openView(.unified(.archive), in: archive) }
    try await waitUntil {
      await worker.reads.joinable["Archive"]?.requests.callers.withLock { $0.count } ?? 0 >= 2
    }
    second.open()
    try await opening.value
    try await refresh.value
    try await again.value
    #expect(try await worker.uids(.unified(.archive), in: archive) == [2, 4, 5])
    #expect(await server.opened.suffix(5) == ["INBOX", "Archive", "Spam", "Trash", "Archive"])
  }

  // Its synchronizations keep the label current.
  @Test func leavingASearchDoesNotReadAGmailLabelAgain() async throws {
    let gmail = Gmail(count: 2)
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { false })
    let mobile = scene(worker)
    defer { mobile.retire() }
    let label = MailboxDestination.mailbox(worker.scope, folder: "Label_2")
    mobile.navigate(.list(label))
    let watch = Task { await mobile.observe() }
    try await waitUntil {
      let view = try await worker.read().1.views?.first
      return view?.label == "Label_2" && view?.listing == nil
    }
    watch.cancel()
    await watch.value
    let reads = await gmail.labelReads
    let after = try await leaveSearch(mobile, to: label)
    defer { after.cancel() }
    try await waitUntil { mobile.inbox.loadedQuery == "" }
    try await Task.sleep(for: .milliseconds(200))
    #expect(await gmail.labelReads == reads)
  }

  // Its UID is below the newest messages of the folder, which history had already read.
  // A check of the Inbox alone, as new mail asks for, starts no history either.
  @Test(arguments: [false, true])
  func movedMailWithAnOldUIDShowsWithoutASynchronization(checked: Bool) async throws {
    let (server, worker) = try await synchronized(["INBOX": [1, 1000], "Archive": Set(2...450)])
    if checked { try await worker.refresh(allowBackfill: { false }) }
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows
        .first { $0.source.imap?.uid == 1 })
    try await worker.organize(.archive, row.source, in: inbox)
    try await worker.reconnect()
    // A commit can overtake this read.
    try await waitUntil {
      (try? await worker.uids(.unified(.archive), in: inbox, pages: .max)) == Array(1...450)
    }
    #expect(await server.opened == (checked ? ["INBOX"] : []) + ["INBOX", "Archive"])
  }

  // The synchronization finds the Inbox changed, but not where the mail is.
  @Test func mailRestoredWithAnUnnamedOldUIDShowsAlsoAfterASynchronization() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": Set(2...450), "Archive": [1], "Spam": [500]], names: false)
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.unified(.archive), in: inbox, query: nil, pins: [], pages: .max)
        .rows.first)
    let gate = Gate()
    defer { gate.open() }
    await server.hold(gate)
    let opening = Task { try await worker.openView(.unified(.spam), in: inbox) }
    await gate.entered()
    // In line behind it: the synchronization, then the read of the move.
    let refresh = Task { try await worker.refresh(allowBackfill: { false }) }
    try await waitUntil { await worker.reads.requests != nil }
    try await worker.organize(.restore(from: "Archive"), row.source, in: inbox)
    try await worker.reconnect()
    try await waitUntil { await worker.reads.joinable["INBOX"] != nil }
    gate.open()
    try await opening.value
    try await refresh.value
    try await waitUntil {
      (try? await worker.uids(.inboxes, in: inbox, pages: .max)) == Array(1...450)
    }
  }

  @Test func reconnectsDoNotRepeatTheReadOfABatch() async throws {
    let (server, worker) = try await synchronized([
      "INBOX": [1, 4, 5], "Archive": [2], "Spam": [6],
    ])
    let inbox = try await worker.open(profile: "personal")
    let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows
    let moved = [4, 5].compactMap { uid in rows.first { $0.source.imap?.uid == uid }?.source }
    try #require(moved.count == 2)
    _ = try await worker.organize(.archive, rows: moved, in: inbox)
    let move = Gate(), earlier = Gate(), lookup = Gate()
    defer { for gate in [move, earlier, lookup] { gate.open() } }
    await server.hold(move, moving: 5)
    let batch = Task { try await worker.reconnect() }
    await move.entered()
    // One that never had its turn in the queue.
    let cancelled = Task { try await worker.reconnect() }
    cancelled.cancel()
    _ = await cancelled.result
    // Mail from another connection, in another folder.
    await worker.received(in: ["Spam"])
    try await Task.sleep(for: .milliseconds(200))
    #expect(await server.opened == ["INBOX"])

    let reading = Task { try await worker.reads.refresh { _ in try await earlier.hold() } }
    await earlier.entered()
    move.open()
    try await batch.value
    try await waitUntil { await worker.reads.joinable["Archive"] != nil }
    // One that comes while the read of the batch looks up what is saved.
    await server.holdLookup(lookup)
    earlier.open()
    await lookup.entered()
    try await worker.reconnect()
    try await Task.sleep(for: .milliseconds(200))
    lookup.open()
    try await reading.value
    try await waitUntil {
      let line = await worker.reads.joinable
      return line["Archive"] == nil && line["Spam"] == nil
    }
    #expect(try await worker.uids(.unified(.archive), in: inbox) == [2, 4, 5])
    #expect(await server.opened.sorted() == ["Archive", "INBOX", "Spam"])
  }

  @Test func anOpeningThatIsCancelledLeavesTheReadOfAMove() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4, 5], "Archive": [2], "Trash": [3]])
    let inbox = try await worker.open(profile: "personal")
    for (uid, action) in [(UInt32(4), GmailAction.archive), (5, .trash)] {
      let row = try #require(
        try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows
          .first { $0.source.imap?.uid == uid })
      try await worker.organize(action, row.source, in: inbox)
    }
    let move = Gate(), read = Gate()
    defer { for gate in [move, read] { gate.open() } }
    await server.hold(move, moving: 5)
    let queue = Task { try await worker.reconnect() }
    await move.entered()
    await server.hold(read, of: "Archive")
    let opening = Task { try await worker.openView(.unified(.archive), in: inbox) }
    await read.entered()
    move.open()
    try await queue.value
    await server.hold(nil)
    opening.cancel()
    _ = await opening.result
    try await waitUntil { (try? await worker.uids(.unified(.archive), in: inbox)) == [2, 4] }
  }

  @Test func anOpenListKeepsItsMailWhileOtherFoldersAreRead() async throws {
    let others = (1...10).map { "Folder \($0)" }
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4], "Archive": []].merging(others.map { ($0, []) }) { $1 })
    await server.move(4, from: "INBOX", to: "Archive")
    await server.move(1, from: "INBOX", to: "Folder 3")
    let archive = try await worker.open(profile: "personal")
    let window = try await worker.open(profile: "personal")
    try await worker.openView(.unified(.archive), in: archive)
    func view(_ folder: String) -> MailboxSelection {
      .folder(connection: worker.scope.connection.id, name: folder)
    }
    for folder in others.dropLast() {
      try await worker.openView(view(folder), in: window)
      #expect(try await worker.uids(.unified(.archive), in: archive) == [4])
    }

    // The window changes to the folder read longest ago, during a read that needs its place.
    let gate = Gate()
    defer { gate.open() }
    await server.hold(gate, of: "Folder 10")
    let opening = Task { try await worker.openView(view("Folder 10"), in: window) }
    await gate.entered()
    await server.fail("Folder 3")
    let changing = Task { try await worker.openView(view("Folder 3"), in: archive) }
    try await waitUntil { await worker.reads.joinable["Folder 3"] != nil }
    gate.open()
    try await opening.value
    try await changing.value
    #expect(try await worker.uids(view("Folder 3"), in: archive) == [1])
  }

  // The server does not name the new UIDs, so nothing but the pass that failed knows of the mail.
  // A folder can be listed and still not open.
  @Test(arguments: [false, true])
  func historyThatFailsIsReadOnReconnectAndDoesNotHoldUpAnotherFolder(missing: Bool) async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 2, 1000], "Archive": Set(3...450), "Spam": Set(500...950)], names: false)
    let inbox = try await worker.open(profile: "personal")
    for (uid, action) in [(UInt32(1), GmailAction.archive), (2, .spam)] {
      let row = try #require(
        try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows
          .first { $0.source.imap?.uid == uid })
      try await worker.organize(action, row.source, in: inbox)
    }
    let reads = Gate(), gate = Gate()
    defer {
      reads.open()
      gate.open()
    }
    await server.hold(reads)
    await server.failHistory(
      of: "Archive", after: gate,
      with: missing ? IMAPFailure.missingFolder : MailboxFailure.unavailable)
    func listed(_ role: MailboxSelection.Role) async -> [UInt32]? {
      try? await worker.uids(.unified(role), in: inbox, pages: .max)
    }
    try await worker.reconnect()
    // Both folders are in line before either has history to read.
    try await waitUntil {
      let line = await worker.reads.joinable
      return line["Archive"] != nil && line["Spam"] != nil
    }
    reads.open()
    await gate.entered()
    // The other folder waits behind it, or was first.
    try await waitUntil {
      let waits = await worker.reads.speculative?.folder == "Spam"
      let listed = await listed(.spam) == [2] + Array(500...950)
      return waits || listed
    }
    gate.open()
    try await waitUntil { await listed(.spam) == [2] + Array(500...950) }
    try await waitUntil { await !worker.readingHistory.contains("Archive") }
    #expect(await listed(.archive) == Array(3...450))
    #expect(await worker.savedCoverage().failedFolders == ["Archive"])
    await server.readHistory()
    try await worker.reconnect()
    try await waitUntil { await listed(.archive) == [1] + Array(3...450) }
    #expect(await worker.savedCoverage().failedFolders.isEmpty)
  }

  @Test func aReconnectWhileFailedHistoryIsShownReadsItAgain() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 1000], "Archive": Set(3...450)], names: false)
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows
        .first { $0.source.imap?.uid == 1 })
    try await worker.organize(.archive, row.source, in: inbox)
    let history = Gate(), shown = Gate()
    defer { for gate in [history, shown] { gate.open() } }
    await server.failHistory(of: "Archive", after: history, with: MailboxFailure.unavailable)
    try await worker.reconnect()
    await history.entered()
    await server.holdLookup(shown)
    history.open()
    await shown.entered()
    await server.readHistory()
    try await worker.reconnect()
    try await waitUntil { await server.opened == ["INBOX", "Archive", "Archive"] }
    try await waitUntil { await worker.reads.joinable["Archive"] == nil }
    shown.open()
    try await waitUntil {
      (try? await worker.uids(.unified(.archive), in: inbox, pages: .max)) == [1] + Array(3...450)
    }
  }

  @Test func storageThatLocksDuringAReadWithdrawsTheMail() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1], "Archive": [2]], saving: "Archive")
    let gate = Gate()
    await server.hold(gate)
    let archive = InboxModel(workers: [worker])
    let watch = Task { await archive.observe(profile: "personal", view: .unified(.archive)) }
    defer { watch.cancel() }
    await gate.entered()
    try await waitUntil { archive.uids == [2] }
    await server.lock()
    gate.open()
    try await waitUntil {
      archive.uids.isEmpty && archive.snapshot?.coverage.first?.failure == .locked
    }
  }

  @Test func aLaterMoveThatFailsDoesNotHideTheFirst() async throws {
    let (server, worker) = try await synchronized(["INBOX": [1, 4, 5], "Archive": [2]])
    let inbox = try await worker.open(profile: "personal")
    let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: 1).rows
    let moved = [4, 5].compactMap { uid in rows.first { $0.source.imap?.uid == uid }?.source }
    try #require(moved.count == 2)
    _ = try await worker.organize(.archive, rows: moved, in: inbox)
    await server.loseMove(of: 5)
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    try await waitUntil { (try? await worker.uids(.unified(.archive), in: inbox)) == [2, 4] }
  }

  @Test func movedMailShowsInItsFolderAndInAnOpenListOfIt() async throws {
    let (server, worker) = try await synchronized([
      "INBOX": [1, 4, 5], "Archive": [2, 9], "Trash": [3],
    ])
    let inbox = InboxModel(workers: [worker])
    let watch = Task { await inbox.observe(profile: "personal") }
    defer { watch.cancel() }
    try await waitUntil { inbox.uids == [1, 4, 5] }
    // Its folder was never opened.
    inbox.select(inbox.snapshot?.rows.first { $0.source.imap?.uid == 4 }?.id)
    inbox.archive()
    try await waitUntil { await server.opened.count >= 2 }
    #expect(await server.opened == ["INBOX", "Archive"])
    try await waitUntil { try await worker.read().1.imap?.cache("Archive")?.messages.count == 3 }

    let archive = InboxModel(workers: [worker])
    let list = Task { await archive.observe(profile: "personal", view: .unified(.archive)) }
    defer { list.cancel() }
    try await waitUntil { archive.uids == [2, 4, 9] }
    try await waitUntil { await server.opened.count >= 3 }
    #expect(await server.opened.count == 3)
    try await waitUntil { inbox.uids == [1, 5] && !inbox.saving }
    inbox.select(inbox.snapshot?.rows.first { $0.source.imap?.uid == 5 }?.id)
    inbox.archive()
    try await waitUntil { archive.uids == [2, 4, 5, 9] }
    #expect(await server.opened == ["INBOX", "Archive", "Archive", "Archive"])
  }

  @Test func aFailedReadKeepsTheSavedMailAndTheMove() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4, 5], "Archive": [2]], saving: "Archive")
    await server.move(4, from: "INBOX", to: "Archive")
    await server.fail("Archive")
    let archive = InboxModel(workers: [worker])
    let watch = Task { await archive.observe(profile: "personal", view: .unified(.archive)) }
    defer { watch.cancel() }
    try await waitUntil { archive.snapshot?.coverage.first?.failedFolders == ["Archive"] }
    #expect(archive.uids == [2])
    let failed = await server.opened.count

    // The move itself succeeded, so no failure is reported for it.
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    let row = try #require(
      try await window.project(.inboxes).rows.first { $0.source.imap?.uid == 5 })
    try await window.select([row.id])
    #expect(try await window.apply(.archive).changed == 1)
    #expect(try await window.reconnect().isEmpty)
    // The read after the move fails too.
    try await waitUntil { await server.opened.count > failed }
    try await waitUntil { await worker.reads.joinable["Archive"] == nil }
    #expect(archive.uids == [2])

    // The next reconnect reads the folder without repeating the move.
    await server.fail(nil)
    #expect(try await window.reconnect().isEmpty)
    try await waitUntil {
      archive.uids == [2, 4, 5] && archive.snapshot?.coverage.first?.failedFolders.isEmpty == true
    }
    // It is read, so a later one asks for nothing.
    let reads = await server.opened
    #expect(try await window.reconnect().isEmpty)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await server.opened == reads)
    await window.close()
  }

  @Test func openingsShareOneReadAndOfflineAsksNothing() async throws {
    let (server, worker) = try await synchronized(
      ["INBOX": [1, 4], "Archive": [2]], saving: "Archive")
    await server.move(4, from: "INBOX", to: "Archive")
    let gate = Gate()
    defer { gate.open() }
    await server.hold(gate)
    let windows = (0..<3).map { _ in InboxModel(workers: [worker]) }
    let watches = windows.map { window in
      Task { await window.observe(profile: "personal", view: .unified(.archive)) }
    }
    defer { for watch in watches { watch.cancel() } }
    await gate.entered()
    try await waitUntil { windows.allSatisfy { $0.uids == [2] } }
    for _ in 0..<5 { windows[0].openAgain() }
    func waiting(for folder: String?) async -> Int? {
      await worker.reads.joinable[folder]?.requests.callers.withLock { $0.count }
    }
    try await waitUntil { await waiting(for: "Archive") ?? 0 >= 8 }
    #expect(await waiting(for: "Archive") == 8)
    // The mailbox's own check does not take the folder's read for its own.
    let refresh = Task { try await worker.refresh(allowBackfill: { false }) }
    try await waitUntil { await waiting(for: nil) ?? 0 >= 1 }
    #expect(await waiting(for: nil) == 1)
    // Its place in line does not start another read of the folder.
    windows[0].openAgain()
    try await waitUntil { await waiting(for: "Archive") ?? 0 >= 9 }
    #expect(await waiting(for: "Archive") == 9)
    gate.open()
    await server.hold(nil)
    try await refresh.value
    try await waitUntil { windows.allSatisfy { $0.uids == [2, 4] } }
    #expect(await server.opened == ["INBOX", "Archive", "Archive", "INBOX", "Archive"])

    // An edited query lists saved mail.
    let again = Task {
      await windows[0].observe(profile: "personal", view: .unified(.archive), query: "from:pat")
    }
    defer { again.cancel() }
    try await waitUntil { windows[0].uids == [2, 4] }
    await server.setOffline(true)
    let offline = InboxModel(workers: [worker])
    let reading = Task { await offline.observe(profile: "personal", view: .unified(.archive)) }
    defer { reading.cancel() }
    try await waitUntil { offline.uids == [2, 4] }
    // Nothing is asked.
    try await Task.sleep(for: .milliseconds(200))
    #expect(await server.opened == ["INBOX", "Archive", "Archive", "INBOX", "Archive"])
    // The next synchronization reads what was opened meanwhile.
    for watch in watches + [again] {
      watch.cancel()
      await watch.value
    }
    await server.setOffline(false)
    await server.move(1, from: "INBOX", to: "Archive")
    try await worker.refresh(allowBackfill: { false })
    try await waitUntil { offline.uids == [1, 2, 4] }
  }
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
      .init(document: try #require(stored().document), files: files)
    }

    /// The saved rows of the windows and of history, and whether all history is marked.
    fileprivate func rows() async throws -> (
      windows: [IMAPState.Message], history: [IMAPState.Message], marked: Bool
    ) {
      let state = try IMAPState.decode(stored().document)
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
