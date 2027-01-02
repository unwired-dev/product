import Foundation
import MailDomain
@testable import MailEngine
import Synchronization
import Testing

// The provider accepts duplicate COPY and APPEND. Only the worker and Outbox
// prevent repeats. A new worker sees just the encrypted-store contract.
actor IMAPFixture: IMAPTransport, GmailHistoryStore, CategorySync {
  private var categoryFile: (revision: Int, document: String?) = (0, nil)
  func categories() -> (revision: Int, document: String?) { categoryFile }
  func commitCategories(_ document: String, expectedRevision: Int) throws(MailboxFailure) -> Int {
    guard expectedRevision == categoryFile.revision else { throw .conflict }
    categoryFile = (expectedRevision + 1, document)
    return categoryFile.revision
  }
  // The records every trusted device shares. Without them Private Sync cannot be reached.
  private var sharedCategories: CategoryRecords?
  func share(_ records: CategoryRecords) { sharedCategories = records }
  func pullCategories(_ messages: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) {
    guard let sharedCategories else { throw MailboxFailure.unavailable }
    return try await sharedCategories.pull(messages)
  }
  func pushCategories(_ content: String, message: String, over stored: CollectionRecord?)
    async throws -> Bool
  {
    guard let sharedCategories else { throw MailboxFailure.unavailable }
    return try await sharedCategories.push(content, message: message, over: stored)
  }

  nonisolated let scope: MailboxScope
  nonisolated let isIMAP = true
  nonisolated let imapChoices: [String: String]
  init(
    choices: [String: String] = [:], profile: String = "personal", account: String = "a",
    connection: String = "imap"
  ) {
    imapChoices = choices
    scope = MailboxScope(
      account: account, connection: .init(stringLiteral: connection), epoch: "original",
      generation: "session",
      profile: profile)
  }
  private var document: String?
  private var revision = 0
  private var files = [String: String]()
  private var validity = 7
  private var archiveValidity = 9
  private var mode = "MOVE"
  private var closed = 0
  nonisolated let idle = AsyncStream.makeStream(of: Void.self)
  private var signalIdle = false
  func announceChange() { signalIdle = true }
  var invitationSequence = 1
  func reviseInvitation() { invitationSequence += 1 }
  var invitationOrganizer: String?
  func reviseInvitation(organizer: String?) { invitationOrganizer = organizer }
  private var sent = 0
  private var autoFiled: String?
  private var ambiguous = false
  private var combined = false
  private var skipped = false
  private var absent = false
  private var next = 4
  private var flags = [String]()
  private var selected = [IMAPSession.ID: String]()
  private var overrides = [String: [String]]()
  private var expunged = Set<String>()
  private var clearBeforeExpunge = false
  private var uid = 3
  private var acceptsMoves = false
  private var receipt: (id: String, validity: UInt32)?
  func confirmMove(_ id: String, validity: UInt32) { receipt = (id, validity) }
  private var failRefresh = false
  private var cancelReply = false
  private var rejectDeletion = false
  private var interruptRead = false
  private var failSegment = false
  func interruptSegment() { failSegment = true }
  func refuseDeletion(_ value: Bool) { rejectDeletion = value }
  private(set) var changes = [String]()
  // Each MOVE as "<uid> <from> -> <to>".
  private(set) var moved = [String]()
  // Messages moved in from another connection, and the UIDs each Message-ID has here.
  typealias Appended = (folder: String, bytes: Data, flags: [IMAPRequest.Flag], date: Date?)
  private(set) var appended = [Appended]()
  private var copies = [String: [UInt32]]()
  private var loseAppendReply = false
  func holdCopy(of messageID: String, uid: UInt32) { copies[messageID, default: []].append(uid) }
  func loseAppend() { loseAppendReply = true }
  private var namesAppend = true
  func confirmAppendWithoutUID() { namesAppend = false }
  // Another device's Mail Rule moved every copy into this folder. `leaving` is the UID of a later one
  // in the Inbox.
  private var copiesIn: String?, copyLeft: UInt32?
  func fileCopies(in folder: String, leaving uid: UInt32? = nil) {
    (copiesIn, copyLeft) = (folder, uid)
  }
  private var refuseSearch = false
  func refuseNextSearch() { refuseSearch = true }
  private var searchFails = false, lostFolder: String?
  func failSearch(_ value: Bool) { searchFails = value }
  func loseFolder(_ name: String) { lostFolder = name }
  // The Inbox matches with these many UIDs, among more folders than one page of a search reads.
  private var found: Int?, newestFound: UInt32 = 0, ignoresBound = false
  private(set) var searched = [(folder: String, below: UInt32?)]()
  func find(_ count: Int, newest: UInt32? = nil) {
    (found, newestFound) = (count, newest ?? UInt32(count))
  }
  func ignoreBound(_ value: Bool) { ignoresBound = value }
  private var marked: (folder: String, attribute: String)?
  func mark(_ folder: String, as attribute: String) { marked = (folder, attribute) }
  private var findsNothing = false
  func findNothing() { findsNothing = true }

  func cancelOnReply() { cancelReply = true }
  func setFlags(_ values: [String]) { flags = values }
  private var filedAttribute: String?
  func markFiledAsDrafts() { filedAttribute = "\\Drafts" }
  func markFiled(as attribute: String) { filedAttribute = attribute }
  private var savedAttributes = ["\\Archive"]
  func markSaved(as attributes: [String]) { savedAttributes = attributes }
  private var inboxAttributes = [String]()
  func markInbox(as attribute: String) { inboxAttributes = [attribute] }
  func setFlags(_ values: [String], in folder: String, uid: UInt32) {
    overrides["\(uid).\(folder)"] = values
  }
  func undeleteBeforeExpunge() { clearBeforeExpunge = true }
  func allowMoves(_ value: Bool = true) { acceptsMoves = value }
  private var rejectMoves = false
  func refuseMoves() { rejectMoves = true }
  // While held, a MOVE signals `moving` and waits for the returned continuation.
  private var moveGate: AsyncStream<Void>?
  nonisolated let moving = AsyncStream.makeStream(of: Void.self)
  func holdMoves() -> AsyncStream<Void>.Continuation {
    let gate = AsyncStream.makeStream(of: Void.self)
    moveGate = gate.stream
    return gate.continuation
  }
  func interruptRefresh() { failRefresh = true }
  func reset(to value: Int? = nil) { validity = value ?? validity + 1 }
  func resetArchive() { archiveValidity += 1 }
  private var trashValidity: Int?
  func resetTrash() { trashValidity = validity + 1 }
  private func validity(of folder: String) -> Int {
    folder == "Saved" ? archiveValidity : folder == "Bin" ? trashValidity ?? validity : validity
  }
  private var lastCopy = 19
  func useCopy() { mode = "UIDPLUS" }
  func moves(_ enabled: Bool) { mode = enabled ? "MOVE" : "IDLE" }
  func copies(_ count: Int) { sent = count }
  func autoFile(_ id: String) { autoFiled = id }
  func duplicateRole() { ambiguous = true }
  func combineSentAndAll(_ value: Bool) { combined = value }
  func skipShared(_ value: Bool = true) { skipped = value }
  private var extra: String?
  private var extraAttributes = [String]()
  func listFolder(_ name: String?, as attributes: [String] = []) {
    (extra, extraAttributes) = (name, attributes)
  }
  private var archiveRemoved = false
  // Other writers can win this many commits right after the first read that finds a folder gone.
  private var conflicts = 0, conflictsLeft = 0
  var conflictsPending: Int { conflicts + conflictsLeft }
  func removeArchive(conflicts: Int = 0) {
    archiveRemoved = true
    self.conflicts = conflicts
  }
  // Each listing gives the archive another name, and no name can be opened.
  private var archiveNames: Int?
  func renameArchiveInEachListing() { archiveNames = 0 }
  private var inboxRefused = false
  func refuseInbox() { inboxRefused = true }
  func expungeSource() { absent = true }
  private var emptied = false
  /// As `expungeSource`, and the download of older mail finds no mail in the Inbox either.
  func emptyInbox() { (absent, emptied) = (true, true) }
  func expunge(_ uid: UInt32, in folder: String) { expunged.insert("\(uid).\(folder)") }
  func putBack(_ uid: UInt32, in folder: String) { expunged.remove("\(uid).\(folder)") }
  private var messageID = "<reply@example.org>"
  private var received = 2000
  func present(_ messageID: String, uid: Int, received: Int = 2000) {
    absent = false
    self.received = received
    self.messageID = messageID
    self.uid = uid
    next = uid + 1
  }
  func loseSegments() { files.removeAll() }
  func reportNext(_ uid: Int) { next = uid }
  func closes() -> Int { closed }
  // Without Message-ID and References, a message's UID also names its Thread.
  private var threadHeaders = true
  func omitThreadHeaders() { threadHeaders = false }

  private var losesCommitReply = false, unreadable = false
  // `overtaking` runs while the mailbox looks for that save.
  private var overtaking: (@Sendable () async -> Void)?
  func loseCommitReply(
    unreadable: Bool = false, overtaking: (@Sendable () async -> Void)? = nil
  ) {
    losesCommitReply = true
    self.overtaking = overtaking
    self.unreadable = unreadable
  }
  private var rejectCommit = false
  func failCommit(unreadable: Bool = false) {
    rejectCommit = true
    self.unreadable = unreadable
  }
  private var cacheOnly = false
  func useCache(_ value: Bool) { cacheOnly = value }
  // Runs once, when a read already holds its document.
  private var onceRead: (@Sendable () async -> Void)?
  func duringRead(_ action: @Sendable @escaping () async -> Void) { onceRead = action }
  func read() async -> MailboxDocument {
    let document = saved(), action = onceRead
    onceRead = nil
    await action?()
    return document
  }
  private func saved() -> MailboxDocument {
    defer { interruptRead = false }
    return MailboxDocument(
      revision: .init(scope: scope, number: revision), document: interruptRead ? nil : document,
      cacheOnly: cacheOnly)
  }

  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  {
    if conflictsLeft > 0 {
      conflictsLeft -= 1
      throw .conflict
    }
    guard expectedRevision == saved().revision else { throw .conflict }
    if rejectCommit {
      rejectCommit = false
      interruptRead = unreadable
      throw .unavailable
    }
    revision += 1
    self.document = document
    if losesCommitReply {
      losesCommitReply = false
      interruptRead = unreadable
      onceRead = overtaking ?? onceRead
      throw .unavailable
    }
    // Fail the next read after the rejection is persisted, before the tail drains.
    interruptRead = rejectDeletion && changes.count == 2
    return .init(scope: scope, number: revision)
  }

  func segment(_ name: String) throws(MailboxFailure) -> String {
    if failSegment {
      failSegment = false
      throw .unavailable
    }
    guard let file = files[name] else { throw .unavailable }
    return file
  }

  func commit(
    document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>
  ) throws(MailboxFailure) -> MailboxRevision {
    let next = try commit(document: document, expectedRevision: expectedRevision)
    files.merge(segments) { _, value in value }
    files = files.filter { keep.contains($0.key) }
    return next
  }

  func closeIMAP(_ session: IMAPSession.ID) {
    selected[session] = nil
    closed += 1
  }

  private var onRequest: (@Sendable (IMAPRequest) async throws -> Void)?
  func beforeRequest(_ action: @Sendable @escaping (IMAPRequest) async throws -> Void) {
    onRequest = action
  }

  func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data {
    try await onRequest?(request)
    func json(_ value: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: value)
    }
    var row: [String: Any] = [
      "uid": uid, "flags": flags, "received": received,
      "sender": "Pat", "address": "pat@example.org",
      "subject": "status", "recipients": ["sam@example.org"],
      "addressees": ["pat@example.org", "sam@example.org"],
    ]
    if threadHeaders {
      row["references"] = ["<bad..id@invalid>", "<root+tag=42@[127.0.0.1]>"]
      row["messageId"] = messageID
    }
    switch request {
    case .open: return try json(["session": UUID().uuidString])
    case .capabilities: return try json(["capabilities": [mode, "idle"]])
    case .list:
      var folders: [[String: Any]] = [
        ["name": "inbox", "attributes": inboxAttributes],
        ["name": "Saved", "attributes": savedAttributes],
        ["name": "Filed", "attributes": ["\\Sent"]], ["name": "Bin", "attributes": ["\\Trash"]],
        ["name": "Other", "attributes": ["\\Sent", "\\Noselect"]],
      ]
      if ambiguous { folders.append(["name": "Second", "attributes": ["\\Sent"]]) }
      if let extra { folders.append(["name": extra, "attributes": extraAttributes]) }
      if combined { folders[2]["attributes"] = ["\\Sent", "\\All"] }
      if let filedAttribute { folders[2]["attributes"] = [filedAttribute] }
      if let number = archiveNames {
        archiveNames = number + 1
        folders[1]["name"] = "Renamed \(number)"
      }
      if archiveRemoved { folders.remove(at: 1) }
      if found != nil {
        for number in 1...50 {
          let name = "Extra \(number)"
          let attributes = marked.flatMap { $0.folder == name ? [$0.attribute] : nil } ?? []
          folders.append(["name": name, "attributes": attributes])
        }
      }
      if skipped {
        folders.remove(at: 1)
        return try json(["folders": folders, "skippable": ["s%v*D"]])
      }
      return try json(["folders": folders, "skippable": []])
    case .examine("INBOX") where inboxRefused: throw IMAPFailure.missingFolder
    case .examine where failRefresh:
      failRefresh = false
      throw MailboxFailure.unavailable
    case .examine(let name), .select(let name):
      selected[try #require(session)] = name
      return try json([
        "uidValidity": validity(of: name), "uidNext": next,
        "messages": 450,
      ])
    case .from:
      var arrival = row
      arrival["uid"] = acceptsMoves ? uid : next
      return try json(["messages": absent ? [] : [arrival]])
    case .newest(let count, _):
      #expect(count == 200)
      return try json(["messages": absent ? [] : [row]])
    case .envelopes(let uids) where found != nil:
      return try json(["messages": uids.map { uid in row.merging(["uid": uid]) { $1 } }])
    case .envelopes(let uids):
      #expect(uids == [UInt32(uid)])
      return try json(["messages": [row]])
    case .history(let folder, _, _, _)
    where folder == "Saved" && archiveRemoved || folder == "INBOX" && inboxRefused
      || folder.hasPrefix("Renamed"):
      (conflictsLeft, conflicts) = (conflicts, 0)
      throw IMAPFailure.missingFolder
    case .history(let folder, _, _, _):
      return try json([
        "uidValidity": folder == "Saved" ? archiveValidity : validity, "uidNext": 4,
        "total": emptied && folder == "INBOX" ? 0 : 1,
        "messages": emptied && folder == "INBOX" ? [] : [row], "below": 1, "present": [],
      ])
    case .search where searchFails: throw MailboxFailure.unavailable
    case .search(let folder, _, _, _) where folder == lostFolder: throw IMAPFailure.missingFolder
    case .search(let folder, _, _, let below) where found != nil:
      searched.append((folder, below))
      let uids = (0..<UInt32(folder == "INBOX" ? found ?? 0 : 0)).map { newestFound - $0 }
        .filter { uid in below.map { uid < $0 || ignoresBound && uid == $0 } ?? true }
      return try json([
        "uidValidity": validity, "uids": Array(uids.prefix(50)), "total": uids.count,
      ])
    case .search(let folder, let text, let fields, _):
      // A window's own search asks the server too. Without fields, only these two get an answer.
      if !["is:unread status", "(is:unread status)"].contains(text) {
        if text == "invoice" || fields.isEmpty { throw MailboxFailure.unavailable }
        #expect(text == "status before:2026-02-30")
        #expect(fields.map(\.key) == ["from", "since"])
        #expect(fields.map(\.value) == ["pat", "2026-01-01"])
      }
      #expect(["INBOX", "Filed", "Saved"].contains(folder))
      let left = findsNothing || folder == "INBOX" && !moved.isEmpty
      return try json([
        "uidValidity": folder == "Saved" ? archiveValidity : validity, "uids": left ? [] : [uid],
        "total": left ? 0 : 1,
      ])
    case .sent(let folder, _) where folder != "Filed" && refuseSearch:
      refuseSearch = false
      throw IMAPFailure.rejected
    case .sent(let folder, let id) where folder != "Filed":
      let uids =
        copiesIn == nil || copiesIn == folder
        ? (copies[id] ?? []).sorted(by: >)
        : folder == "INBOX" ? [copyLeft].compactMap(\.self) : []
      return try json([
        "uidValidity": folder == "Saved" ? archiveValidity : validity,
        "uids": Array(uids.prefix(2)), "total": uids.count,
      ])
    case .append(let folder, let message, let flags, let date):
      appended.append((folder, message, flags, date))
      let assigned = UInt32(next)
      next += 1
      let header = String(decoding: message, as: UTF8.self).firstMatch(of: #/Message-ID: <(.+?)>/#)
      copies[String(try #require(header).1), default: []].append(assigned)
      if loseAppendReply {
        loseAppendReply = false
        throw MailboxFailure.unavailable
      }
      guard namesAppend else { return try json([:]) }
      return try json([
        "uidValidity": folder == "Saved" ? archiveValidity : validity, "uid": assigned,
      ])
    case .sent(let folder, let id):
      #expect(folder == "Filed")
      let sent = id == autoFiled ? 1 : self.sent
      return try json([
        "uidValidity": 8, "uids": Array(0..<min(sent, 2)).map { $0 + 1 }, "total": sent,
      ])
    case .idle:
      idle.continuation.yield(())
      if signalIdle {
        signalIdle = false
        return try json(["events": ["exists"]])
      }
      try await Task.sleep(for: .seconds(600))
      throw MailboxFailure.unavailable
    case .flags(let uids):
      let folder = try #require(session.flatMap { selected[$0] })
      let current = uids.compactMap { uid -> [String: Any]? in
        let key = "\(uid).\(folder)"
        guard !absent, !expunged.contains(key) else { return nil }
        return ["uid": uid, "flags": overrides[key] ?? flags]
      }
      return try json(["flags": current])
    case .receipt(let id):
      guard let receipt, receipt.id == id else { return try json([:]) }
      return try json(["uidValidity": receipt.validity, "uid": 20, "copied": false])
    case .move(let source, let destination, _):
      if let gate = moveGate {
        moveGate = nil
        moving.continuation.yield()
        for await _ in gate { break }
      }
      if rejectMoves { throw IMAPFailure.rejected }
      changes.append("move")
      moved.append("\(source) \(session.flatMap { selected[$0] } ?? "?") -> \(destination)")
      if cancelReply { withUnsafeCurrentTask { $0?.cancel() } }
      if acceptsMoves {
        uid += 1
        next = uid + 1
        return try json([
          "uidValidity": destination == "Saved" ? archiveValidity : validity, "uid": uid,
        ])
      }
      if destination == imapChoices["junk"] { return try json([:]) }
      throw MailboxFailure.unavailable
    case .copy(_, let destination, _):
      changes.append("copy")
      if cancelReply { withUnsafeCurrentTask { $0?.cancel() } }
      lastCopy += 1
      return try json(["uidValidity": validity(of: destination), "uid": lastCopy])
    case .mark(let uid, .deleted, _):
      changes.append("delete \(uid)")
      if rejectDeletion { throw IMAPFailure.rejected }
      if changes.count == 2 { throw MailboxFailure.unavailable }
      setFlags(["\\Deleted"], in: try #require(session.flatMap { selected[$0] }), uid: uid)
    case .mark(let uid, .seen, let set):
      changes.append("flag")
      let folder = try #require(session.flatMap { selected[$0] })
      let others = (overrides["\(uid).\(folder)"] ?? flags).filter { $0 != "\\Seen" }
      setFlags(others + (set ? ["\\Seen"] : []), in: folder, uid: uid)
    case .mark: changes.append("flag")
    case .expunge(let uid):
      changes.append("expunge \(uid)")
      let folder = try #require(session.flatMap { selected[$0] })
      let key = "\(uid).\(folder)"
      if clearBeforeExpunge { overrides[key] = [] }
      if overrides[key]?.contains("\\Deleted") == true { expunged.insert(key) }
    }
    return try json([:])
  }
}

@Test func imapLinkFollowsOnlyOneSavedCopyAfterAnExternalMove() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await store.expungeSource()
  try await worker.refresh(allowBackfill: { false })

  // Relaunch before downloading the destination. A reply with the same References,
  // sender, subject and date isn't the message the notification named.
  let reopened = MailboxWorker(mailbox: store, profile: "personal")
  let inbox = try await reopened.open(profile: "personal")
  func locate() async throws -> MailboxProjection.Row? {
    try await reopened.located("7.3.INBOX", thread: false, in: inbox)
  }
  await store.present("<other@example.org>", uid: 5)
  _ = try await reopened.folder("Filed", in: inbox)
  #expect(try await locate() == nil)

  await store.present("<reply@example.org>", uid: 8)
  _ = try await reopened.folder("Saved", in: inbox)
  let match = try await locate()
  #expect(match?.message.id == "9.8.Saved")
  #expect(match?.folder == "Saved")

  _ = try await reopened.folder("Bin", in: inbox)
  #expect(try await locate() == nil)
  // A partial LIST keeps Saved on disk. Its copy still makes Bin ambiguous.
  await store.skipShared()
  await store.expungeSource()
  await store.reportNext(4)
  try await reopened.refresh(allowBackfill: { false })
  #expect(try await locate() == nil)
  await reopened.close(inbox)
}

private enum DepartureSource: CaseIterable {
  case window, history, interruptedHistory
}

@Test(arguments: DepartureSource.allCases)
private func imapLinkSurvivesPruningOlderInboxDepartures(source: DepartureSource) async throws {
  let identityOnlyInHistory = source != .window
  let store = IMAPFixture()
  await store.present("<recent@example.org>", uid: 201)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  // The latest message either leaves before backfill or has a pre-upgrade window
  // whose missing Message-ID was learned during backfill.
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let box = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
  let latest = try #require(state.mailboxes[box].cache.messages.first)
  state.mailboxes[box].cache.departures = (1...200).map {
    .init(uid: $0, messageID: "<old-\($0)@example.org>")
  }
  if identityOnlyInHistory { state.mailboxes[box].cache.messages[0].messageID = nil }
  let older = (1...200).map { (uid: UInt32) in
    IMAPState.Message(
      id: "7.\(uid).INBOX", folder: "INBOX", uidValidity: 7, uid: uid,
      sender: "Pat", address: "pat@example.org", subject: "older", preview: "",
      receivedAt: "2026-01-01T00:00:00.000Z", unread: false,
      messageID: "<old-\(uid)@example.org>", left: true)
  }
  var files = [String: String]()
  let segment = try IMAPState.History.segment(
    identityOnlyInHistory ? [latest] + older : older, files: &files)
  state.history = [
    .init(
      folder: "INBOX", uidValidity: 7, top: identityOnlyInHistory ? 202 : 201, above: 1, below: 1,
      total: 0,
      segments: [segment], checking: 0)
  ]
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision,
    segments: files, keep: state.names)
  await store.expungeSource()
  if source == .interruptedHistory { await store.interruptSegment() }
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  await store.present("<recent@example.org>", uid: 8)
  _ = try await worker.folder("Saved", in: inbox)
  func locate() async throws -> MailboxProjection.Row? {
    try await worker.located("7.201.INBOX", thread: false, in: inbox)
  }
  #expect(try await locate()?.message.id == "9.8.Saved")
  try await worker.backfillStep()
  #expect(try await locate()?.message.id == "9.8.Saved")
  await worker.close(inbox)
}

@Test func imapLinkReconcilesAnOlderWindowWithHistory() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Saved", in: inbox)
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let index = try #require(state.mailboxes.firstIndex { $0.name == "Saved" })
  // A v1 window from before the upgrade has no Message-ID. Backfill learns it later.
  state.mailboxes[index].cache.messages[0].messageID = nil
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  try await worker.backfillStep()
  try await worker.backfillStep()
  await store.expungeSource()
  try await worker.refresh(allowBackfill: { false })
  func locate() async throws -> MailboxProjection.Row? {
    try await worker.located("7.3.INBOX", thread: false, in: inbox)
  }
  #expect(try await locate()?.message.id == "9.3.Saved")

  // Refresh the window, then let history confirm the expunge before the next window refresh.
  await store.present("<reply@example.org>", uid: 3)
  _ = try await worker.folder("Saved", in: inbox)
  await store.expungeSource()
  let latest = await store.read()
  var checking = try IMAPState.decode(latest.document)
  let pass = try #require(checking.history?.firstIndex { $0.folder == "Saved" })
  checking.history?[pass].checking = 0
  _ = try await store.commit(
    document: checking.encoded(over: latest.document), expectedRevision: latest.revision)
  try await worker.backfillStep()
  try await worker.backfillStep()
  #expect(try await locate() == nil)
  await worker.close(inbox)
}

@Test func imapLinkKeepsTheIdentityOfAnAbsentQueuedSourceOutsideTheWindow() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let original = try #require(await snapshots.next()?.rows.first)
  try await worker.organize(.read, original, in: inbox)
  // The flag read still finds the source, but it no longer fits the newest window.
  await store.present("<newer@example.org>", uid: 300)
  try await worker.refresh(allowBackfill: { false })
  await store.expungeSource()
  try await worker.reconnect()
  await store.present("<reply@example.org>", uid: 8)
  _ = try await worker.folder("Saved", in: inbox)
  let found = try await worker.located(original.message.id, thread: false, in: inbox)
  #expect(found?.message.id == "9.8.Saved")
  await worker.close(inbox)
}

@Test func imapLinkRequiresReadableHistoryAndTheOriginalInboxGeneration() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  try await worker.backfillStep()
  await store.expungeSource()
  try await worker.refresh(allowBackfill: { false })
  // Finish checking the Inbox and download Saved, without opening its folder window.
  try await worker.backfillStep()
  try await worker.backfillStep()
  let inbox = try await worker.open(profile: "personal")
  func locate() async throws -> MailboxProjection.Row? {
    try await worker.located("7.3.INBOX", thread: false, in: inbox)
  }
  #expect(try await locate()?.message.id == "9.3.Saved")
  await store.interruptSegment()
  #expect(try await locate() == nil)
  await store.reset()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await locate() == nil)
  await worker.close(inbox)
}

@Test func imapRefreshRevisesDownloadedSent() async throws {
  let store = IMAPFixture()
  await store.setFlags(["\\Draft"])
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let initial = try #require(try await worker.folder("Filed", in: inbox).first)
  #expect(initial.message.draft == true)
  #expect(initial.message.thread == "<root+tag=42@[127.0.0.1]>")
  await store.setFlags([])
  _ = try await worker.folder("Filed", in: inbox)
  let updated = try #require(try await worker.historyPage(0, in: inbox, folder: "Filed").first)
  #expect(updated.message.draft != true)
  await store.setFlags(["\\Seen", "\\Flagged"])
  _ = try await worker.folder("Filed", in: inbox)
  let changed = try #require(try await worker.historyPage(0, in: inbox, folder: "Filed").first)
  #expect(!changed.message.unread && changed.message.labels.contains("STARRED"))
  await store.expungeSource()
  await store.interruptSegment()
  _ = try await worker.folder("Filed", in: inbox)
  #expect(try await worker.historyPage(0, in: inbox, folder: "Filed").isEmpty)
  _ = try await worker.folder("Filed", in: inbox)
  let saved = try IMAPState.decode(await store.read().document)
  let pass = try #require(saved.history?.first { $0.folder == "Filed" })
  #expect(pass.departed == nil)
  #expect(try await pass.page(0, from: store).first?.left == true)
}

// The sidebar lists a server's folders without MOVE too, less those Favorites already lists.
@Test func imapSectionListsFoldersWithoutMove() async throws {
  let store = IMAPFixture()
  await store.moves(false)
  await store.duplicateRole()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  // Filed's saved unread message has no count either.
  #expect(try await worker.folder("Filed", in: inbox).first?.message.unread == true)
  var updates = inbox.snapshots.makeAsyncIterator()
  let coverage = try #require(await updates.next()).coverage
  #expect(coverage.destinations.isEmpty)
  // Saved is Archive and Bin is Trash. Two Sent folders leave Sent to neither.
  #expect(coverage.sectionFolders.map(\.name) == ["Filed", "Second"])
  // An IMAP folder has no count, as in the React Native sidebar.
  #expect(coverage.unread == ["INBOX": 1])
}

// A move the server is still answering is not a stopped change, so the Inbox shows no failure.
@Test func imapMoveInFlightIsNotBlocked() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  let release = await store.holdMoves()
  let drain = Task { try await worker.reconnect() }
  var signals = store.moving.stream.makeAsyncIterator()
  await signals.next()
  #expect(try IMAPState.decode(await store.read().document).pending?.first?.blocked == true)
  #expect(await !worker.savedInbox().coverage.blocked)
  release.finish()
  try await drain.value
  #expect(await store.changes == ["move"])
  #expect(await !worker.savedInbox().coverage.blocked)
}

@Test(arguments: [true, false]) func imapUndoRequiresConfirmedMapping(mapped: Bool) async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  if mapped { await store.allowMoves() }
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  let undo = try await worker.archive(row, in: inbox)
  #expect(await updates.next()?.permits(undo) == true)
  try await worker.reconnect()
  #expect(await updates.next()?.permits(undo) == mapped)
  guard mapped else { return }
  await store.moves(false)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !worker.permits(undo, in: inbox))
  await store.moves(true)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.permits(undo, in: inbox))
  try await worker.undo(undo, in: inbox)
  await store.interruptRefresh()
  // The move itself did not fail.
  try await worker.reconnect()
  try await waitUntil {
    let saved = try? await worker.saved(.inboxes, in: inbox, query: nil, pins: [])
    return saved?.coverage.first?.failedFolders == ["INBOX"]
  }
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  try await worker.reconnect()
  try await waitUntil {
    let saved = try? await worker.saved(.inboxes, in: inbox, query: nil, pins: [])
    return saved?.rows.first?.message.id == "7.5.INBOX"
  }
  #expect(await store.changes == ["move", "move"])
}

// Undo takes the move out of the queue before its first attempt, which is no failure.
@Test(arguments: [false, true])
func imapUndoWhileTheMoveIsPreparedSendsNothing(failing: Bool) async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  let undo = try await worker.archive(row, in: inbox)
  let undone = Mutex(false)
  await store.beforeRequest { request in
    guard case .list = request, !undone.withLock({ $0 }) else { return }
    undone.withLock { $0 = true }
    try await worker.undo(undo, in: inbox)
    if failing { throw MailboxFailure.unavailable }
  }
  try await worker.reconnect()
  #expect(undone.withLock { $0 })
  #expect(await store.changes.isEmpty)
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  await worker.close(inbox)
}

// The person chose Mark as Read while the automatic read was being sent. That is saved, so the
// server's refusal can also follow a lost connection and a restart.
@Test(arguments: [false, true], [false, true])
func imapRepeatsARefusedReadThePersonAskedFor(unreadSince: Bool, restarting: Bool) async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.organize(.read, rows: [row], in: inbox, quiet: true)
  let marks = Mutex([Bool]())
  await store.beforeRequest { request in
    guard case .mark(_, _, let set) = request else { return }
    let count = marks.withLock { marks in
      marks.append(set)
      return marks.count
    }
    if restarting && count == 2 { throw IMAPFailure.rejected }
    guard count == 1 else { return }
    #expect(try await worker.claimRead(row.message.id, in: inbox) == .claimed)
    // The TypeScript client reads only `quiet`, and announces the refusal without it.
    let saved = try IMAPState.decode(await store.read().document).pending?.first
    #expect(saved?.quiet == nil && saved?.claimed == true)
    if unreadSince { try await worker.organize(.unread, row, in: inbox) }
    if restarting { throw MailboxFailure.unavailable }
    throw IMAPFailure.rejected
  }
  if restarting {
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    try await MailboxWorker(mailbox: store, profile: "personal").reconnect()
  } else {
    try await worker.reconnect()
  }
  #expect(marks.withLock { $0 } == (restarting ? [true] : []) + [true, !unreadSince])
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  await worker.close(inbox)
}

// The save that sends the refused read once more gets no reply, and storage cannot be read then.
@Test(.hangLimit) func imapReportsARepeatedReadThatWasSavedWithoutAReply() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.organize(.read, rows: [row], in: inbox, quiet: true)
  let reports = Mutex([0, 0])
  for window in 0...1 {
    let claim = try await worker.claimRead(row.message.id, in: inbox) {
      reports.withLock { $0[window] += 1 }
    }
    #expect(claim == .claimed)
  }
  let marks = Mutex(0)
  await store.beforeRequest { [store] request in
    guard case .mark = request else { return }
    let first = marks.withLock { marks in
      marks += 1
      return marks == 1
    }
    if first { await store.loseCommitReply(unreadable: true) }
    throw IMAPFailure.rejected
  }
  try? await worker.reconnect()
  #expect(reports.withLock { $0 } == [0, 0] && marks.withLock { $0 } == 1)
  try await worker.reconnect()
  #expect(reports.withLock { $0 } == [1, 1] && marks.withLock { $0 } == 2)
  await worker.close(inbox)
}

// A list can still show the message as read. Mark as Read then has to ask the server again.
@Test(.hangLimit) func imapRemembersARefusedReadUntilSomeoneSetsIt() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.organize(.read, rows: [row], in: inbox, quiet: true)
  let shown = try #require(await worker.savedCoverage().reads[row.message.id])
  await store.beforeRequest { request in
    if case .mark = request { throw IMAPFailure.rejected }
  }
  try await worker.reconnect()
  #expect(try await worker.claimRead(row.message.id, in: inbox, shown: shown) == .refused)
  // The list that the person chose from did not show this read.
  #expect(try await worker.claimRead(row.message.id, in: inbox) == .none)
  try await worker.organize(.unread, row, in: inbox)
  #expect(try await worker.claimRead(row.message.id, in: inbox, shown: shown) == .none)
  await worker.close(inbox)
}

@Test(arguments: [true, false]) func imapSpamRefusesNewDraftOnReplay(copy: Bool) async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  if copy { await store.useCopy() }
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  try await worker.organize(.spam, row, in: inbox)
  await store.setFlags(["\\Draft"])
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  await worker.close(inbox)
}

@Test func imapSpamChecksTheSourceFolderAtAdmissionAndReplay() async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Filed", in: inbox).first)
  try await worker.organize(.spam, row, in: inbox)
  await store.markFiledAsDrafts()
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  try await worker.refresh()
  let current = try #require(try await worker.folder("Filed", in: inbox).first)
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.organize(.spam, current, in: inbox)
  }
  await worker.close(inbox)
}

@Test func imapSpamUndoTargetsTheOriginalSentFolder() async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Filed", in: inbox).first)
  let undo = try #require(try await worker.organize(.spam, row, in: inbox))
  try await worker.reconnect()
  try await worker.undo(undo, in: inbox)
  let pending = try IMAPState.decode(await store.read().document).pending
  #expect(pending?.first?.action.destination == "Filed")
  await store.setFlags(["\\Draft"])
  try await worker.reconnect()
  #expect(await store.changes == ["move"])
  #expect(await worker.takeRefusal(in: inbox))
  await worker.close(inbox)
}

@Test func imapSpamRetainsCopyWhenDraftSourceDeletionIsUncertain() async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  await store.useCopy()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Filed", in: inbox).first)
  try await worker.organize(.spam, row, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await store.setFlags(["\\Deleted"], in: "Filed", uid: 3)
  await store.markFiledAsDrafts()
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  #expect(try IMAPState.decode(await store.read().document).pending?.first?.copied != nil)
  await store.setFlags([], in: "Filed", uid: 3)
  try await worker.reconnect()
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  #expect(await store.changes == ["copy", "delete 3"])
  await worker.close(inbox)
}

@Test func imapHistorySettlementAndChosenSpam() async throws {
  let store = IMAPFixture(choices: ["junk": "Saved", "trash": "Filed"])
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let query = "from:pat after:2026/01/01 status before:2026-02-30"
  #expect(try await worker.search(query, in: inbox).count == 2)
  func sent() async throws -> MailboxWorker.Row {
    try #require(try await worker.historyPage(0, in: inbox, folder: "Filed").first)
  }
  let first = try await sent()
  #expect(first.message.recipients == ["sam@example.org"])
  try await worker.organize(.read, first, in: inbox)
  try await worker.reconnect()
  let fresh = try await sent()
  #expect(!fresh.message.unread)
  try await worker.organize(.spam, fresh, in: inbox)
  try await worker.reconnect()
  #expect(await store.changes == ["flag", "move"])
  #expect(try await worker.historyPage(0, in: inbox, folder: "Filed").isEmpty)
  await store.skipShared()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.historyPage(0, in: inbox, folder: "Saved").count == 1)
  var stream = inbox.snapshots.makeAsyncIterator()
  let visible = try #require(await stream.next())
  #expect(visible.downloaded == 3 && visible.total == 3)
}

@Test(arguments: [true, false]) func imapSettlementAfterExternalLoss(sourceGone: Bool) async throws
{
  let store = IMAPFixture(choices: ["junk": "Saved"])
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.historyPage(0, in: inbox, folder: "Filed").first)
  try await worker.organize(sourceGone ? .read : .spam, row, in: inbox)
  if sourceGone { await store.expungeSource() } else { await store.loseSegments() }
  try await worker.reconnect()
  let saved = try IMAPState.decode(await store.read().document)
  #expect(saved.pending?.isEmpty == true)
  if sourceGone {
    let pass = try #require(saved.history?.first { $0.folder == "Filed" })
    var departed = try #require(try await pass.page(0, from: store).first)
    #expect(departed.left == true && departed.recipients == [] && saved.relocations == nil)
    // An Inbox row also drops its To and Cc.
    departed.addressees = ["sam@example.org"]
    IMAPState.Revision.departed.apply(to: &departed)
    #expect(departed.addressees == nil)
    #expect(await store.changes.isEmpty)
  } else {
    #expect(await store.changes == ["move"])
    #expect(saved.relocations?.first?.from == row.message.id)
  }
}

@Test func imapHistoryTellsTheWindowOfALaterDraftFlag() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  func state() async throws -> IMAPState { try IMAPState.decode(await store.read().document) }
  #expect(try await state().listsAll == true)
  #expect(try await state().cache("INBOX")?.messages.first?.draft == nil)
  await store.setFlags(["\\Draft"])
  while try await state().pass("INBOX")?.segments.isEmpty != false {
    try #require(try await worker.backfillStep())
  }
  #expect(try await state().cache("INBOX")?.messages.first?.draft == true)
  // The window tells history of newer mail, in case it is evicted first.
  await store.reportNext(9)
  try await worker.refresh(allowBackfill: { false })
  let next = try await state().cache("INBOX")?.uidNext
  #expect(try await state().pass("INBOX")?.next.map(UInt64.init) == next)
  // A LIST with a name that cannot be read may have left out any folder.
  await store.skipShared()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await state().listsAll == false)
}

@Test func imapWindowTellsHistoryOnceOfAClearedDraftFlag() async throws {
  let store = IMAPFixture()
  await store.setFlags(["\\Draft"])
  try await MailboxWorker(mailbox: store, profile: "personal").refresh()
  func state() async throws -> IMAPState { try IMAPState.decode(await store.read().document) }
  func names() async throws -> [String]? { try await state().pass("INBOX")?.segments.map(\.name) }
  func draft() async throws -> Bool {
    let pass = try #require(try await state().pass("INBOX"))
    for page in pass.segments.indices
    where try await pass.page(page, from: store).contains(where: { $0.draft == true }) {
      return true
    }
    return false
  }
  #expect(try await draft())
  // An older app saved the flag in history alone.
  let base = await store.read()
  var older = try IMAPState.decode(base.document)
  let box = try #require(older.mailboxes.firstIndex { $0.name == "INBOX" })
  older.mailboxes[box].cache.messages[0].draft = nil
  older.mailboxes[box].cache.flagsRead = nil
  let row = older.mailboxes[box].cache.messages[0]
  older.arrivals = [.init(folder: "Saved", message: row, id: nil)]
  // The newest messages leave out this one, whose flags are read and did not change.
  var last = IMAPState.Message(
    id: "\(row.uidValidity).1.INBOX", folder: "INBOX", uidValidity: row.uidValidity, uid: 1,
    sender: "Ana", address: "ana@example.org", subject: "Before", preview: "",
    receivedAt: "2026-01-01T00:00:00.000Z", unread: true)
  last.flagged = false
  older.mailboxes[box].cache.messages.append(last)
  let pass = try #require(older.history?.firstIndex { $0.folder == "INBOX" })
  var files = [String: String]()
  let drafts = [row, last].map { message in
    var draft = message
    draft.draft = true
    return draft
  }
  // The React Native app could save a UID twice.
  older.history?[pass].segments = try [drafts, [drafts[1]]].map {
    try IMAPState.History.segment($0, files: &files)
  }
  await store.reportNext(500)
  _ = try await store.commit(
    document: older.encoded(over: base.document), expectedRevision: base.revision,
    segments: files, keep: older.names)
  await store.setFlags([])
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  // History that cannot be read is told later, also once its window is gone. The page that can
  // be read does not settle what the other one missed.
  await store.interruptSegment()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await state().pass("INBOX")?.missed?.count == 2)
  #expect(try await !draft())
  try await worker.refresh(allowBackfill: { false })
  #expect(try await state().pass("INBOX")?.missed == nil)
  #expect(try await !draft())
  let told = try await names()
  #expect(try await state().arrivals?.count == 1)
  // Nothing more is written, and a folder that is gone takes along what moved there.
  await store.removeArchive()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await names() == told)
  #expect(try await state().arrivals?.isEmpty == true)
}

@Test(arguments: [true, false])
func imapWindowTellsHistoryTheFlagsOfWhatComesBack(evicted: Bool) async throws {
  let store = IMAPFixture()
  try await MailboxWorker(mailbox: store, profile: "personal").refresh()
  func state() async throws -> IMAPState { try IMAPState.decode(await store.read().document) }
  let base = await store.read()
  var saved = try IMAPState.decode(base.document)
  let box = try #require(saved.mailboxes.firstIndex { $0.name == "INBOX" })
  let pass = try #require(saved.history?.firstIndex { $0.folder == "INBOX" })
  // Newer mail pushed the message out of the window while history could not be read.
  let row = try #require(saved.mailboxes[box].cache.messages.first)
  saved.mailboxes[box].cache.messages = []
  saved.history?[pass].missed = [.init(uid: row.uid, revision: .flags(of: row))]
  if evicted { saved.mailboxes.remove(at: box) }
  _ = try await store.commit(
    document: saved.encoded(over: base.document), expectedRevision: base.revision,
    segments: [:], keep: saved.names)
  await store.setFlags(["\\Draft"])
  try await MailboxWorker(mailbox: store, profile: "personal").refresh(allowBackfill: { false })
  #expect(try await state().pass("INBOX")?.page(0, from: store).first?.draft == true)
}

@Test func imapThreadLeavesOutTheMailOfAFolderMadeAnew() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let box = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
  let row = try #require(state.mailboxes[box].cache.messages.first)
  state.mailboxes[box].cache.messages.append(
    .init(
      id: "\(row.uidValidity).1.INBOX", folder: "INBOX", uidValidity: row.uidValidity, uid: 1,
      sender: "Ana", address: "ana@example.org", subject: "Before", preview: "",
      receivedAt: "2026-01-01T00:00:00.000Z", unread: false, messageID: "<before@example.org>",
      thread: row.thread))
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  let inbox = try await worker.open(profile: "personal")
  func companions() async throws -> [String] {
    let found = try await worker.search(
      "from:pat after:2026/01/01 status before:2026-02-30", in: inbox)
    let source = try #require(found.first { $0.imap?.folder == "INBOX" })
    let opened = MailboxProjection.Row(source, scope: worker.scope, profile: "personal")
    return try await worker.companions(of: opened, in: inbox).map(\.message.id)
  }
  #expect(try await companions().contains("\(row.uidValidity).1.INBOX"))
  await store.reset()
  #expect(try await companions().allSatisfy { !$0.hasSuffix(".INBOX") })
  await worker.close(inbox)
}

@Test func imapCombinedSentAndAllOmitsRecipients() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  #expect(try await worker.folder("Filed", in: inbox).first?.message.recipients != nil)
  await store.combineSentAndAll(true)
  let search = try await worker.search(
    "from:pat after:2026/01/01 status before:2026-02-30", in: inbox)
  try await worker.refresh()
  let rows = try await worker.folder("Filed", in: inbox)
  let history = try await worker.historyPage(0, in: inbox, folder: "Filed")
  #expect(rows.count == 1 && history.count == 1 && search.count == 3)
  #expect((rows + history + search).allSatisfy { $0.message.recipients == nil })
  await store.combineSentAndAll(false)
  let fresh = try await worker.search(
    "from:pat after:2026/01/01 status before:2026-02-30", in: inbox)
  #expect(fresh.compactMap { $0.message.recipients } == [["sam@example.org"]])
}

@Test(.hangLimit) @MainActor
func idleRefreshesReminderPreferencesBeforeReconciliation() async throws {
  let vault = DeliveryFixture()
  let store = IMAPFixture(account: vault.accountID)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  await store.announceChange()
  var refreshed = false
  var reconciled = false
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in nil },
    refreshReminderPreferences: { refreshed = true },
    reconcile: { _ in reconciled = refreshed })
  defer { runtime.retire() }
  var events = store.idle.stream.makeAsyncIterator()
  runtime.observe()
  // The second IDLE starts after processing the first one's change.
  try #require(await events.next() != nil)
  try #require(await events.next() != nil)
  #expect(reconciled)
}

// The server still answers for the newest mail when it refuses the password for older mail.
@Test(.hangLimit) @MainActor func aRefusalOfTheHistoryNeedsThePassword() async throws {
  let vault = DeliveryFixture()
  let store = IMAPFixture(account: vault.accountID)
  await store.beforeRequest {
    if case .history = $0 { throw MailboxFailure.authorizationRequired }
  }
  let mailbox = SessionMailbox(id: store.scope.connection.id, consent: nil, access: .verified)
  var access: (() -> SessionMailbox.Access)?
  var duringWake = [SessionMailbox.Access?]()
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [MailboxWorker(mailbox: store, profile: "personal")],
    hold: { _ in false }, release: {}, route: { _ in nil },
    refreshReminderPreferences: { duringWake.append(access?()) }, reconcile: { _ in })
  defer { runtime.retire() }
  access = { runtime.access(mailbox) }
  await runtime.resumeDelivery(foreground: true)
  await runtime.retry(mailbox.id)
  #expect(runtime.access(mailbox) == .authorizationRequired)
  // Settings also offers sign-in when a provider refuses the saved permission while mail runs.
  let gmail = SessionMailbox(id: mailbox.id, consent: .gmail, access: .verified)
  #expect(runtime.access(gmail) == .authorizationRequired)

  // The next pass for new mail succeeds, but the older mail still needs the password.
  #expect(await runtime.handleWake(.foreground) == .synchronized)
  #expect(duringWake.last == .authorizationRequired)
  #expect(runtime.access(mailbox) == .authorizationRequired)
}

@Test(.hangLimit) func imapResetSearchAndCancellation() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1_000 })
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let snapshot = try #require(await updates.next())
  let row = try #require(snapshot.rows.first)
  #expect(snapshot.imapRoles["sent"] == "Filed")
  #expect(snapshot.downloaded == 4 && snapshot.complete)
  #expect(try await worker.historyPage(0, in: inbox).first?.message.id == "7.3.INBOX")
  #expect(
    try await worker.search("from:pat after:2026/01/01 status before:2026-02-30", in: inbox).count
      == 3)
  let before = await store.closes()
  let watch = Task {
    defer { store.idle.continuation.finish() }
    try await worker.watchIMAP()
  }
  defer { watch.cancel() }
  var events = store.idle.stream.makeAsyncIterator()
  try #require(await events.next() != nil)
  watch.cancel()
  await #expect(throws: CancellationError.self) { try await watch.value }
  #expect(await store.closes() == before + 1)
  // Retrying an older refresh over a newer commit preserves the notification
  // cutoff only within the same UIDVALIDITY.
  let newer = MailboxWorker(mailbox: store, profile: "personal", now: { 2_000 })
  try await newer.refresh(allowBackfill: { false })
  try await worker.refresh(allowBackfill: { false })
  let beforeReset = try IMAPState.decode(await store.read().document)
  #expect(beforeReset.cache("INBOX")?.synchronizedAt == "1970-01-01T00:00:02.000Z")
  try await worker.organize(.read, row, in: inbox)
  await store.reset()
  try await worker.refresh(allowBackfill: { false })
  let afterReset = try IMAPState.decode(await store.read().document)
  #expect(afterReset.cache("INBOX")?.synchronizedAt == "1970-01-01T00:00:01.000Z")
  #expect(try await worker.historyPage(0, in: inbox).isEmpty)
  await #expect(throws: MailboxFailure.invalidated) { try await worker.imapID(row, in: inbox) }
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  let current = try #require(await updates.next())
  #expect(current.rows.first?.message.id == "8.3.INBOX" && current.pending == 0)
  // The range FETCH sees UID 5 after EXAMINE. Neither that race nor a
  // subsequent missing UIDNEXT may cause a repeated arrival.
  for next in [5, 0] {
    await store.reportNext(next)
    try await worker.refresh(allowBackfill: { false })
    let state = try IMAPState.decode(await store.read().document)
    #expect(state.cache("INBOX")?.uidNext == 6)
  }
}

@Test(arguments: [true, false]) func imapCancellationKeepsDefinitiveReceipt(copy: Bool) async throws
{
  let store = IMAPFixture()
  if copy { await store.useCopy() } else { await store.allowMoves() }
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  await store.cancelOnReply()
  let dispatch = Task { try await worker.reconnect() }
  await #expect(throws: CancellationError.self) { try await dispatch.value }
  let saved = try IMAPState.decode(await store.read().document)
  if copy {
    #expect(saved.pending?.first?.copied?.uid == 20)
  } else {
    #expect(saved.relocations?.first?.to == "9.4.Saved")
  }
}

@Test func imapRestartsOnlyTheDamagedHistoryPass() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let i = try #require(state.history?.firstIndex { $0.folder == "INBOX" })
  state.history?[i].checking = 0
  let missing = try #require(state.history?[i].segments.first?.name)
  _ = try await store.commit(
    document: state.encoded(over: base.document),
    expectedRevision: base.revision, segments: [:], keep: state.names.subtracting([missing]))
  let reopened = MailboxWorker(mailbox: store, profile: "personal")
  _ = try await reopened.backfillStep()
  let rebuilt = try IMAPState.decode(await store.read().document)
  #expect(rebuilt.names.subtracting(state.names).count == 1)
  #expect(state.names.subtracting(rebuilt.names) == [missing])
}

@Test func imapHistoryRecordsNewerMailWhileItChecks() async throws {
  let store = IMAPFixture()
  try await MailboxWorker(mailbox: store, profile: "personal").refresh()
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let i = try #require(state.history?.firstIndex { $0.folder == "INBOX" })
  let row = try #require(state.cache("INBOX")?.messages.first)
  var files = [String: String]()
  state.history?[i].segments.append(try IMAPState.History.segment([row], files: &files))
  state.history?[i].checking = 0
  state.history?[i].top = 2
  state.history?[i].next = 2
  state.mailboxes.removeAll { $0.name == "INBOX" }
  // An older window could not name this moved message, which the check is about to drop.
  var unnamed = row
  unnamed.messageID = nil
  state.arrivals = [.init(folder: "INBOX", message: unnamed, id: nil)]
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision,
    segments: files, keep: state.names)
  func current() async throws -> IMAPState { try IMAPState.decode(await store.read().document) }
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  // One segment is still to be checked, so what came since is known but not downloaded.
  _ = try await worker.backfillStep()
  let checking = try await current()
  #expect(checking.pass("INBOX")?.top == 2 && checking.pass("INBOX")?.next == 4)
  #expect(!checking.holdsAll("INBOX") && checking.arrivals?.count == 1)
  #expect(row.messageID != nil && checking.arrivals?.first?.message.messageID == row.messageID)
  while try await !current().holdsAll("INBOX") {
    try #require(try await worker.backfillStep())
  }
  #expect(try await current().arrivals?.isEmpty != false)
}

@Test(arguments: [true, false]) func imapRejectedDeletionPublishesBeforeDrainingTheTail(reset: Bool)
  async throws
{
  let store = IMAPFixture()
  await store.useCopy()
  await store.refuseDeletion(true)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  let other = try #require(try await worker.folder("Filed", in: inbox).first)
  _ = try await worker.archive(row, in: inbox)
  try await worker.organize(.read, other, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  let refusal = try #require(await updates.next())
  #expect(
    refusal.rejected != nil && refusal.pending == 1
      && refusal.rows.first?.message.id == row.message.id)
  try await worker.reconnect()
  #expect(await store.changes == ["copy", "delete 3", "flag"])
  #expect(await updates.next()?.pending == 0)

  await store.refuseDeletion(false)
  if reset { await store.resetArchive() }
  let reopened = MailboxWorker(mailbox: store, profile: "personal")
  let window = try await reopened.open(profile: "personal")
  var snapshots = window.snapshots.makeAsyncIterator()
  let retry = try #require(await snapshots.next()?.rows.first)
  _ = try await reopened.archive(retry, in: window)
  try await reopened.reconnect()
  if reset {
    // A changed generation cannot prove whether the destination copy survived.
    _ = try await reopened.archive(retry, in: window)
    try await reopened.reconnect()
    #expect(await store.changes == ["copy", "delete 3", "flag"])
    #expect(
      try IMAPState.decode(await store.read().document).partialCopies?.first?.copied.uidValidity
        == 9)
  } else {
    #expect(await store.changes == ["copy", "delete 3", "flag", "delete 3", "expunge 3"])
  }
}

@Test func imapRemembersACopyWhoseSourceAnotherClientRemoved() async throws {
  let store = IMAPFixture()
  await store.useCopy()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await store.beforeRequest { request in
    // The folder's own list replaces the remembered copy, so that read must not come first.
    if case .newest = request { throw MailboxFailure.unavailable }
    guard case .mark(_, .deleted, _) = request else { return }
    await store.expunge(3, in: "INBOX")
    throw IMAPFailure.rejected
  }
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  try await worker.reconnect()
  let state = try IMAPState.decode(await store.read().document)
  #expect(state.pending?.isEmpty != false && state.relocations?.map(\.to) == ["9.20.Saved"])
  #expect(state.arrivals?.map(\.id) == ["9.20.Saved"])
}

// The connection drops once the source is gone. By the next one the server has a second Trash, so
// nothing more may be deleted, but the first one still holds the copy.
@Test func imapReturnsACopyFromAFolderThatIsNoLongerTheOnlyTrash() async throws {
  let store = IMAPFixture()
  await store.useCopy()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  let undo = try #require(try await worker.organize(.trash, row, in: inbox))
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await store.expunge(3, in: "INBOX")
  await store.markFiled(as: "\\Trash")
  try await worker.reconnect()
  #expect(
    try IMAPState.decode(await store.read().document).relocations?.map(\.to) == ["7.20.Bin"])
  #expect(try await worker.undo(undo, in: inbox) == 1)
  let restore = try #require(try IMAPState.decode(await store.read().document).pending?.first)
  #expect(restore.message.id == "7.20.Bin" && restore.action.destination == "INBOX")
  #expect(await store.changes == ["copy", "delete 3"])
}

// The name of a folder that is no longer listed can open another one, which can have a message with
// the same UID. Undo must not return that message, also if the list only skipped the folder.
@Test(arguments: [false, true])
func imapUndoLeavesTheMessagesOfAnotherFolderWithTheSameName(skipped: Bool) async throws {
  let store = IMAPFixture()
  await store.useCopy()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  let undo = try await worker.archive(row, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await store.expunge(3, in: "INBOX")
  await store.markFiled(as: "\\Archive")
  try await worker.reconnect()
  #expect(try await worker.undo(undo, in: inbox) == 1)
  if skipped { await store.skipShared() } else { await store.removeArchive() }
  try await worker.reconnect()
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty != false)
  #expect(await store.changes == ["copy", "delete 3"])
}

// The last two are still listed, but no longer as the only Trash.
enum LostCopyFolder: CaseIterable { case gone, replaced, unlistable, unopenable, unreadable }

// The connection drops once the source is gone, and the folder that has the copy can then no longer
// be checked. The changes after this one must still be sent.
@Test(arguments: LostCopyFolder.allCases, [false, true])
func imapGoesOnWhenTheFolderOfACopyCannotBeChecked(
  _ lost: LostCopyFolder, sourceReadOnly: Bool
) async throws {
  let store = IMAPFixture()
  await store.useCopy()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  let other = try #require(try await worker.folder("Filed", in: inbox).first)
  let trash = lost == .unopenable || lost == .unreadable
  _ = try await worker.organize(trash ? .trash : .archive, row, in: inbox)
  try await worker.organize(.read, other, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await store.expunge(3, in: "INBOX")
  if trash { await store.markFiled(as: "\\Trash") } else { await store.removeArchive() }
  let refused = Mutex(false)
  await store.beforeRequest { request in
    switch request {
    // What the Apple adapter reports if a folder is gone, has no UIDVALIDITY or refuses the read.
    // The name of the replaced one opens another folder, which has a message with the same UID.
    case .examine("Saved") where lost == .gone: throw MailboxFailure.unavailable
    case .examine("Bin") where lost == .unopenable: throw MailboxFailure.unavailable
    case .flags([20]) where lost == .unreadable: throw MailboxFailure.unavailable
    case .list where lost == .unlistable && refused.withLock { $0 }:
      throw MailboxFailure.unavailable
    case .select("INBOX") where sourceReadOnly:
      refused.withLock { $0 = true }
      throw IMAPFailure.rejected
    default: break
    }
  }
  try await worker.reconnect()
  let state = try IMAPState.decode(await store.read().document)
  #expect(state.pending?.isEmpty != false && state.relocations?.isEmpty != false)
  #expect(await store.changes == ["copy", "delete 3", "flag"])
}

@Test func imapExpungeCanSucceedWithoutRemovingTheSource() async throws {
  let store = IMAPFixture()
  await store.useCopy()
  await store.undeleteBeforeExpunge()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  try await worker.reconnect()
  let state = try IMAPState.decode(await store.read().document)
  #expect(state.partialCopies?.first?.copied.uid == 20)
  #expect(state.relocations?.first == nil)
  #expect(state.cache("INBOX")?.messages.first?.id == row.message.id)
}

@Test func explicitRetryChecksTheMoveReceiptAgainstTheLiveFolder() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  let item = try #require(try IMAPState.decode(await store.read().document).pending?.first)
  let change = try #require(await worker.savedInbox().coverage.changes.first)
  await store.confirmMove(item.id, validity: 8)
  await #expect(throws: MailboxFailure.unavailable) {
    try await worker.recover(change.token, .retry)
  }
  #expect(await worker.savedInbox().coverage.changes.first?.failed == true)
  await store.confirmMove(item.id, validity: 9)
  try await worker.recover(change.token, .retry)
  #expect(await worker.savedInbox().coverage.pending == 0)
  #expect(await store.changes == ["move"])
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
    // Deletion may have reached the server. Missing destination proof must
    // preserve the recorded copy while the source still carries the flag.
    await store.setFlags(["\\Deleted"], in: "INBOX", uid: 3)
    await store.skipShared()
    await #expect(throws: MailboxFailure.unavailable) { try await restarted.reconnect() }
    #expect(try IMAPState.decode(await store.read().document).pending?.first?.copied?.uid == 20)
    // A verified, live destination lets recovery finish the marked source.
    await store.skipShared(false)
    try await restarted.reconnect()
    #expect(await store.changes == ["copy", "delete 3", "delete 3", "expunge 3"])
    #expect(await results.next()?.pending == 0)
  } else {
    let token = try #require(await results.next()?.blocked)
    await #expect(throws: MailboxFailure.unavailable) { try await restarted.reconnect() }
    let checks = await store.closes()
    await #expect(throws: MailboxFailure.unavailable) { try await restarted.recover(token, .retry) }
    #expect(await store.closes() > checks)
    #expect(await restarted.savedInbox().coverage.blocked)
    #expect(await store.changes == ["move"])
    try await restarted.recover(token, .discard)
    #expect(await store.changes == ["move"])
    #expect(await results.next()?.pending == 0)
  }
}

#if os(macOS)
  // Rollback must preserve the no-replay marker and the exact COPYUID even
  // if the maintained client is the next process to open the document.
  @Test(.hangLimit) func imapRollbackReadsTheInterruptedCopy() async throws {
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
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../../../../packages/mail-core")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL = root.standardizedFileURL
    process.arguments = [
      "node", "--input-type=module", "-e",
      """
      import {readFileSync} from 'node:fs'
      import {deepStrictEqual, strictEqual} from 'node:assert'
      import * as Effect from 'effect/Effect'
      import {decodeDocument, encodeDocument} from './src/imap-model.ts'
      const document = Effect.runSync(decodeDocument(readFileSync(0, 'utf8')))
      strictEqual(document.history.length, 4)
      strictEqual(document.pending[0].attempts, 1)
      deepStrictEqual(document.pending[0].copied, {uidValidity: 9, uid: 20})
      strictEqual(document.pending[0].owner.profile, 'personal')
      process.stdout.write(Effect.runSync(encodeDocument(document)))
      """,
    ]
    let (status, output) = try await process.finish(input: Data(text.utf8))
    #expect(status == 0)
    let rewritten = String(decoding: output, as: UTF8.self)
    let moved = IMAPFixture(profile: "work")
    _ = try await moved.commit(document: rewritten, expectedRevision: moved.read().revision)
    let other = MailboxWorker(mailbox: moved, profile: "work")
    let window = try await other.open(profile: "work")
    var snapshots = window.snapshots.makeAsyncIterator()
    let snapshot = try #require(await snapshots.next())
    #expect(snapshot.rows.count == 1 && snapshot.pending == 0 && snapshot.cacheOnly)
    let saved = try await other.saved(.inboxes, in: window, query: SavedQuery(""), pins: [])
    #expect(saved.cacheOnly && saved.rows.count == 1)
    await #expect(throws: MailboxFailure.invalidated) { try await other.reconnect() }
    #expect(await moved.changes.isEmpty)
  }
#endif
