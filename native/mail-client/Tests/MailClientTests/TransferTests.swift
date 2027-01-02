import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
import Synchronization
import Testing

// A Gmail message moved into an iCloud folder of the same Profile. The bytes include a Latin-1
// body, which must arrive unchanged.
private let original =
  Data(
    """
    Message-ID: <trip@example.org>\r
    From: Pat <pat@example.org>\r
    Subject: Lisbon\r
    Content-Type: text/plain; charset=iso-8859-1\r
    Content-Transfer-Encoding: 8bit\r
    \r
    Caf
    """.utf8) + Data([0xE9, 0x0D, 0x0A])

// Each test has its own Product Account: queued moves find their destination by connection.
private func connections(count: Int = 1) async throws -> (
  gmail: Gmail, source: MailboxWorker, icloud: IMAPFixture, target: MailboxWorker
) {
  let account = UUID().uuidString
  let gmail = Gmail(count: count, account: account)
  await gmail.supplyRaw("1", original)
  let source = await gmail.worker()
  try await source.refresh()
  let icloud = IMAPFixture(account: account)
  await icloud.allowMoves()
  let target = MailboxWorker(mailbox: icloud, profile: "personal")
  try await target.refresh()
  return (gmail, source, icloud, target)
}

private func firstRow(_ worker: MailboxWorker) async throws -> (
  MailboxWorker.Inbox, MailboxWorker.Row
) {
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  return (inbox, try #require(await snapshots.next()?.rows.first))
}

@Test(arguments: [false, true]) func gmailMessageMovesIntoICloudByteForByteAndUndoes(
  archivedSince: Bool
) async throws {
  let (gmail, source, icloud, target) = try await connections()
  let (inbox, row) = try await firstRow(source)
  let id = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()

  let copy = try #require(await icloud.appended.first)
  #expect(await icloud.appended.count == 1)
  #expect(copy.folder == "Saved" && copy.bytes == original)
  #expect(copy.flags.isEmpty && copy.date != nil)
  let trashed = await gmail.state("1")
  #expect(trashed.contains("TRASH") && !trashed.contains("INBOX"))
  // Undo returns the original even after another client took it out of Trash.
  if archivedSince { await gmail.change(["1"], to: [], event: "labelsRemoved") }

  #expect(try await source.permitsTransferUndo(id))
  try await source.undoTransfer(id)
  try await source.reconnect()
  let restored = await gmail.state("1")
  #expect(restored.contains("INBOX") && !restored.contains("TRASH"))
  let pending = try IMAPState.decode(await icloud.read().document).pending
  #expect(pending?.map(\.message.uid) == [4] && pending?.first?.action.kind == .trash)
}

@Test(.hangLimit) func aBatchFromAnotherConnectionReadsItsDestinationOnce() async throws {
  let account = UUID().uuidString
  let gmail = Gmail(count: 2, account: account)
  await gmail.supplyRaw("1", original)
  await gmail.supplyRaw("2", Data("Message-ID: <second@example.org>\r\n\r\nHi\r\n".utf8))
  let source = await gmail.worker()
  try await source.refresh()
  let icloud = IMAPFixture(account: account)
  let target = MailboxWorker(mailbox: icloud, profile: "personal")
  try await target.refresh()
  let inbox = try await source.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let rows = try #require(await updates.next()?.rows)
  try #require(rows.count == 2)
  for row in rows { _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved") }

  let copies = Mutex(0), reads = Mutex([Int]())
  await icloud.beforeRequest { request in
    switch request {
    case .examine("Saved"): reads.withLock { $0.append(copies.withLock { $0 }) }
    case .append:
      // A read after the first copy would start meanwhile, also from the destination's own queue.
      if copies.withLock({ $0 }) == 1 {
        try await target.reconnect()
        try await Task.sleep(for: .milliseconds(200))
      }
      copies.withLock { $0 += 1 }
    default: break
    }
  }
  try await source.reconnect()
  // Each copy first opens the folder itself.
  try await waitUntil { reads.withLock { $0.count >= 3 } }
  try await waitUntil { await target.reads.joinable["Saved"] == nil }
  #expect(reads.withLock { $0 } == [0, 1, 2])
}

// A move waits with Gmail on either side, without asking Gmail or spending an attempt.
@Test(arguments: [false, true]) func moveWaitsForGmailsTime(destination: Bool) async throws {
  let limit = GmailReply(
    status: 429, body: #"{"error":{"message":"Retry after 2100-01-01T00:00:00Z"}}"#)
  let gmail: Gmail, source: MailboxWorker, target: MailboxWorker
  if destination {
    let account = UUID().uuidString
    source = try await icloudSource(account: account).worker
    (gmail, target) = try await gmailDestination(account: account)
  } else {
    (gmail, source, _, target) = try await connections()
  }
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(
    row, in: inbox, to: target, folder: destination ? "Label_1" : "Saved")
  await gmail.failLabels(limit)
  await #expect(throws: MailboxFailure.gmailLimit(until: 4_102_444_800_000)) {
    try await (destination ? target : source).refresh()
  }
  let asked = await gmail.labelReads
  try await source.reconnect()
  #expect(await gmail.sourceReads == 0)
  #expect(await gmail.labelReads == asked)
  #expect(await gmail.imported.isEmpty)
  #expect(try await source.read().1.transfers?.map(\.attempts) == [0])
}

// A limit that a move meets first at its destination holds back every later request there.
@Test func moveRecordsGmailsTimeAtItsDestination() async throws {
  let account = UUID().uuidString
  let source = try await icloudSource(account: account).worker
  let (gmail, target) = try await gmailDestination(account: account)
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Label_1")
  await gmail.failLabels(
    .init(status: 429, body: #"{"error":{"message":"Retry after 2100-01-01T00:00:00Z"}}"#))
  let before = await gmail.labelReads
  for _ in 0..<2 { try? await source.reconnect() }
  #expect(await gmail.labelReads == before + 1)
  #expect(await gmail.imported.isEmpty)
  await #expect(throws: MailboxFailure.gmailLimit(until: 4_102_444_800_000)) {
    try await target.scheduledRefresh { true }
  }
}

// Another request can meet the limit while a move prepares its copy.
@Test func moveStopsWhenAWaitStartsWhileItPrepares() async throws {
  let account = UUID().uuidString
  let source = try await icloudSource(account: account).worker
  let gmail = Gmail(count: 1, account: account)
  let waits = GmailWaits()
  let target = MailboxWorker(mailbox: gmail, profile: "personal", waits: waits)
  try await target.refresh()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Label_1")
  await gmail.beforeLabels { waits.pause(gmail.scope, until: 4_102_444_800_000, at: 0) }
  let before = await gmail.profileReads
  try? await source.reconnect()
  #expect(waits.connections(in: gmail.scope.account) == [gmail.scope.connection.id])
  #expect(await gmail.profileReads == before)
  #expect(await gmail.imported.isEmpty)
}

// One read of several pages stops at a time that another request learned between them.
@Test func laterPagesWaitForATimeGmailNamed() async throws {
  let gmail = Gmail(count: 1)
  let waits = GmailWaits()
  let worker = MailboxWorker(mailbox: gmail, profile: "personal", waits: waits)
  try await worker.refresh()
  let history = try await worker.gmail.profile().historyId
  await gmail.change(["2"], to: ["INBOX"], event: "messagesAdded")
  await gmail.change(["3"], to: ["INBOX"], event: "messagesAdded")
  let before = await gmail.histories
  await gmail.beforeHistory { waits.pause(gmail.scope, until: 4_102_444_800_000, at: 0) }
  await #expect(throws: MailboxFailure.gmailLimit(until: 4_102_444_800_000)) {
    try await worker.findCopy("INBOX", messageID: "copy@example.com", mark: .init(history: history))
  }
  #expect(await gmail.histories == before + 1)
}

// The APPEND lands but its reply is lost, and the app restarts. The folder already held the same
// message at UID 2. The restarted queue finds the copy at UID 4 instead of appending again.
@Test func interruptedCopyResumesWithoutAnotherAppend() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.holdCopy(of: "trip@example.org", uid: 2)
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  let id = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()
  #expect(await gmail.state("1").contains("INBOX"))
  #expect(!(try await source.permitsTransferUndo(id)))

  let restarted = await gmail.worker()
  try await restarted.reconnect()
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("TRASH"))
  #expect(try await restarted.permitsTransferUndo(id))
  try await restarted.undoTransfer(id)
  let pending = try IMAPState.decode(await icloud.read().document).pending
  #expect(pending?.map(\.message.uid) == [4])
}

// The Inbox already held the message, and a Mail Rule moves that one to the folder before the move
// makes its copy. Nothing tells it from the copy, so the person decides. Another move can have brought
// the same message into the Inbox again.
@Test(arguments: [nil, 50]) func aMessageThatARuleMovedToTheFolderIsNotTakenForTheCopy(
  later: UInt32?
) async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.holdCopy(of: "trip@example.org", uid: 2)
  await icloud.beforeRequest { if case .append = $0 { throw MailboxFailure.unavailable } }
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.mark != nil)
  await icloud.holdCopy(of: "trip@example.org", uid: 30)
  await icloud.fileCopies(in: "Saved", leaving: later)
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.isEmpty)
  #expect(await gmail.state("1").contains("INBOX"))
}

// An app from before Mail Rules did not save what the Inbox held, so a message in the folder proves
// nothing. Without one there, no copy was made.
@Test func anOlderMarkNeverClaimsAMessageInTheFolder() async throws {
  let (_, _, icloud, target) = try await connections()
  let id = "trip@example.org"
  var mark = try await target.copyMark("Saved", messageID: id)
  mark.inbox = nil
  #expect(try await target.findCopy("Saved", messageID: id, mark: mark) == nil)
  await icloud.holdCopy(of: id, uid: 30)
  await icloud.fileCopies(in: "Saved")
  await #expect(throws: (any Error).self) {
    try await target.findCopy("Saved", messageID: id, mark: mark)
  }
}

// The reply to the APPEND is lost, and a Mail Rule of another device archives the copy. Nothing
// proves which message it is now, so the person decides and no second copy is made. The server can
// also leave the folder out of its list.
@Test(arguments: [true, false]) func aCopyThatARuleMovedStopsTheMove(listed: Bool) async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  let id = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.fileCopies(in: "Saved")
  await icloud.skipShared(!listed)
  try await source.reconnect()
  let stopped = try await source.read().1.transfers?.first
  #expect(stopped?.id == id && stopped?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// As above, but the folder then becomes one where a move does not look, because the message can be
// there for another reason. An `older` app did not save which folders a rule could use.
@Test(arguments: ["\\Sent", "\\Noselect"], [false, true])
func aFolderThatARuleCanNoLongerUseStopsTheMove(attribute: String, older: Bool) async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.fileCopies(in: "Saved")
  await icloud.markSaved(as: [attribute])
  if older { try await source.update { $0.transfers?[0].mark?.folders = nil } }
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// As above, but the server left that folder out of its list when the copy was made.
@Test func aFolderThatWasNotListedStopsTheMove() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.skipShared()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.fileCopies(in: "Saved")
  await icloud.skipShared(false)
  await icloud.markSaved(as: ["\\Sent"])
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// A folder is new since the move was saved. The first attempt ended before the APPEND, so nothing can be
// in that folder. With `filed`, its reply was lost, a rule moved the copy into the new folder, that
// became Sent, and another move brought the same message into the Inbox.
@Test(arguments: [false, true]) func aNewFolderStopsAMoveWithALostReply(filed: Bool) async throws {
  let (gmail, source, icloud, target) = try await connections()
  if filed {
    await icloud.loseAppend()
  } else {
    await icloud.beforeRequest {
      if case .append = $0 { throw MailboxFailure.unavailable }
    }
  }
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.beforeRequest { _ in }
  await icloud.listFolder("New", as: filed ? ["\\Sent"] : [])
  if filed { await icloud.fileCopies(in: "New", leaving: 50) }
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == (filed ? true : nil))
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX") == filed)
}

// Saved was Sent when the move was saved and is again. A rule of another device moved the copy there in
// between, which no list of folders shows.
@Test func aCopyInAFolderThatWasBrieflyUsableStopsTheMove() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.markSaved(as: ["\\Sent"])
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.fileCopies(in: "Saved")
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// As above, and then another move brings the same message into the Inbox. That copy is not this move's,
// also when the server confirmed the APPEND but did not name its UID.
@Test(arguments: [true, false])
func anotherMovesCopyIsNotTakenForOneThatARuleMoved(confirmed: Bool) async throws {
  let (gmail, source, icloud, target) = try await connections()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  if confirmed {
    await icloud.confirmAppendWithoutUID()
    await icloud.beforeRequest {
      if case .sent("INBOX", _) = $0 { await icloud.fileCopies(in: "Saved", leaving: 50) }
    }
  } else {
    await icloud.loseAppend()
    try await source.reconnect()
    await icloud.fileCopies(in: "Saved", leaving: 50)
  }
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// The copy is found, and then the server renumbers the Inbox, so its UID no longer names the copy.
@Test func anInboxRenumberedAfterTheSearchStopsTheMove() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.fileCopies(in: "INBOX")
  let searched = Mutex(false)
  await icloud.beforeRequest {
    if case .sent("INBOX", _) = $0 { searched.withLock { $0 = true } }
    if case .examine("INBOX") = $0, searched.withLock({ $0 }) { await icloud.reset(to: 99) }
  }
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// As above, but the server lists the folder and then does not open it.
@Test func aFolderThatCannotBeSearchedStopsTheMove() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  await icloud.fileCopies(in: "Saved", leaving: 50)
  await icloud.beforeRequest {
    if case .sent("Saved", _) = $0 { throw IMAPFailure.missingFolder }
  }
  try await source.reconnect()
  // The search can still work later, so it does not stop the move at once.
  #expect(try await source.read().1.transfers?.first?.isBlocked == false)
  for _ in 0..<4 { try await source.reconnect() }
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
}

// Sent and All Mail can hold a message that is also elsewhere, so a move cannot tell a rule's copy
// there. No rule can name them, and every folder that a rule can use is searched. Nor can one name Trash
// or Junk, also if the person chose them.
@Test func rulesUseOnlyFoldersThatAMoveSearches() async throws {
  let (_, _, icloud, _) = try await connections()
  var state = try IMAPState.decode(await icloud.read().document).snapshot()
  let roles = [
    "Sent": ["sent"], "All": ["all", "archive"], "Drafts": ["drafts"], "Work": [], "Bin": [],
  ]
  state.imap?.folders = roles.map {
    .init(name: $0.key, roles: $0.value, selectable: true, delimiter: "/")
  }
  #expect(roles.keys.filter { state.takes($0, choices: ["trash": "Bin"]) } == ["Work"])
}

// Without a Message-ID no copy could be proven ours, so nothing is appended or trashed.
@Test func messageWithoutMessageIDStaysAtTheSource() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await gmail.supplyRaw("1", Data("From: pat@example.org\r\n\r\nbody\r\n".utf8))
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()
  #expect(await icloud.appended.isEmpty)
  #expect(await gmail.state("1").contains("INBOX"))
  #expect(try await source.read().1.transfers?.isEmpty != false)
}

// A Profile window lists the other provider's folders for a Gmail message, none for the iCloud
// one, and its Undo reverses the move.
@Test func profileWindowOffersOtherProviderFoldersAndUndoes() async throws {
  let (gmail, source, icloud, target) = try await connections()
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source, target])
  let rows = try await window.project(.inboxes).rows
  let local = try #require(rows.first { $0.id.thread.scope == target.scope })
  try await window.select([local.id])
  #expect(await window.moveTargets().isEmpty)
  let row = try #require(rows.first { $0.message.id == "1" })
  try await window.select([row.id])
  let targets = await window.moveTargets()
  #expect(Set(targets.map(\.folder)) == ["INBOX", "Saved", "Filed"])
  let outcome = try await window.move(to: try #require(targets.first { $0.folder == "Saved" }))
  #expect(outcome.changed == 1 && outcome.hasUndo)
  _ = try await window.reconnect()
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("TRASH"))
  #expect(await window.canUndo())
  #expect(try await window.undo().changed == 1)
  #expect(!(await window.canUndo()))
}

// A window listing only the Gmail mailbox offers the saved folders of a connection no window has
// opened, and a refused move reaches that window.
@Test func mailboxWindowOffersPeerFoldersAndReportsRefusal() async throws {
  let (gmail, source, icloud, _) = try await connections()
  await gmail.supplyRaw("1", Data("From: pat@example.org\r\n\r\nbody\r\n".utf8))
  let peer = MailboxWorker(mailbox: icloud, profile: "personal")
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [peer])
  let rows = try await window.project(.inboxes).rows
  #expect(rows.allSatisfy { $0.id.thread.scope == source.scope })
  try await window.select([try #require(rows.first).id])
  let targets = await window.moveTargets()
  #expect(Set(targets.map(\.folder)) == ["INBOX", "Saved", "Filed"])
  _ = try await window.move(to: try #require(targets.first { $0.folder == "Saved" }))
  #expect(try await window.reconnect()[source.scope] == .unavailable)
  #expect(await icloud.appended.isEmpty)
  #expect(await gmail.state("1").contains("INBOX"))
}

// Whether a move can be undone may be the first read to find that this device was removed.
// The check reads the source again after it has read both mailboxes.
@Test(arguments: [(false, false), (true, false), (false, true)])
func movesUndoFindsTheRemovedDevice(sent: Bool, betweenReads: Bool) async throws {
  let (gmail, source, _, target) = try await connections()
  let undo = WindowUndo()
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [target],
    undo: undo)
  let other = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [target])
  _ = try await other.project(.inboxes)
  try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
  let targets = await window.moveTargets()
  _ = try await window.move(to: try #require(targets.first { $0.folder == "Saved" }))
  if sent { try await source.reconnect() }
  await window.close()
  #expect(await undo.offered())
  if betweenReads {
    await gmail.beforeRead { [gmail] in
      await gmail.beforeRead { [gmail] in await gmail.removeDevice() }
    }
  } else {
    await gmail.removeDevice()
  }
  #expect(await !undo.offered())
  await #expect(throws: MailboxFailure.deviceRevoked) { try await other.project(.inboxes) }
}

// Undo of a sent move also trashes the copy, so it needs both mailboxes. Before that it only drops
// the move.
@Test(arguments: [false, true]) func movesUndoNeedsTheMailboxesItChanges(sent: Bool) async throws {
  let (gmail, source, icloud, target) = try await connections()
  let undo = WindowUndo()
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [target],
    undo: undo)
  try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
  let targets = await window.moveTargets()
  _ = try await window.move(to: try #require(targets.first { $0.folder == "Saved" }))
  if sent { try await source.reconnect() }
  await icloud.useCache(true)
  #expect(await undo.offered() == !sent)
  await icloud.useCache(false)
  await gmail.useCache(true)
  #expect(await !undo.offered())
  await gmail.useCache(false)
  #expect(await undo.offered())
}

// Dropping a move that was not sent changes nothing at the destination, so its lock is no failure.
@Test func undoOfAWaitingMoveIgnoresItsLockedDestination() async throws {
  let account = UUID().uuidString
  let source = try await icloudSource(account: account).worker
  let (gmail, target) = try await gmailDestination(account: account)
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [target])
  try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
  _ = try await window.move(to: try #require(await window.moveTargets().first))
  await gmail.lock(true)
  let outcome = try await window.undo()
  #expect(outcome.changed == 1 && outcome.failures.isEmpty)
  #expect(try await source.read().1.transfers?.isEmpty != false)
}

// Undo in a window that does not list the destination still trashes the copy at once.
@Test func mailboxWindowUndoTrashesThePeerCopy() async throws {
  let (gmail, source, icloud, target) = try await connections()
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [target])
  try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
  let targets = await window.moveTargets()
  _ = try await window.move(to: try #require(targets.first { $0.folder == "Saved" }))
  _ = try await window.reconnect()
  #expect(await gmail.state("1").contains("TRASH"))
  let undone = try await window.undo()
  #expect(undone.changed == 1)
  #expect(await window.send(undone).isEmpty)
  #expect(await icloud.moved == ["4 Saved -> Bin"])
}

// The iPhone and iPad Inbox of one connection offers the Profile's other connections' folders, and
// Undo returns a message moved into one of them.
@Test(.hangLimit) @MainActor
func mobileInboxMovesIntoAnotherConnectionAndUndoes() async throws {
  let (gmail, source, icloud, target) = try await connections()
  // Another Profile's mailbox of the same account is never a destination.
  let other = IMAPFixture(profile: "work", account: source.scope.account.id, connection: "work")
  await other.allowMoves()
  let work = MailboxWorker(mailbox: other, profile: "work")
  try await work.refresh()
  let strings = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let scene = MobileScene(
    connections: [
      InboxConnection(address: "pat@gmail.com", worker: source) {},
      InboxConnection(address: "pat@icloud.com", worker: target) {},
      InboxConnection(address: "pat@work.example", worker: work) {},
    ],
    drafts: DraftRepository(DraftFixture()), outbox: nil,
    catalog: InterfaceCatalog(directory: strings))
  let inbox = scene.inbox
  var observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
  let rows = try #require(inbox.snapshot?.rows)
  #expect(rows.allSatisfy { $0.id.thread.scope == source.scope })
  let id = try #require(rows.first).id
  inbox.select(id)
  let targets = await inbox.moveTargets(for: id)
  #expect(Set(targets.map(\.folder)) == ["INBOX", "Saved", "Filed"])
  #expect(targets.allSatisfy { $0.scope == target.scope })
  inbox.move(id, to: try #require(targets.first { $0.folder == "Saved" }))
  try await waitUntil { inbox.canUndo }
  _ = try await source.reconnect()
  #expect(await gmail.state("1").contains("TRASH"))
  // A search in the same mailbox keeps the Undo of a move into another one.
  observing.cancel()
  observing = Task { await inbox.observe(profile: "personal", query: "invoice") }
  try await waitUntil { inbox.loadedQuery == "invoice" }
  #expect(inbox.canUndo)
  inbox.restore()
  try await waitUntil { await icloud.moved == ["4 Saved -> Bin"] }
  // Rows name their mailbox only in a view of several, by its provider.
  #expect(scene.rowMailbox(for: id) == nil)
  scene.navigate(.allInboxes)
  #expect(scene.rowMailbox(for: id) == "Gmail")
  // Another Gmail mailbox that waits for sign-in still makes the provider ambiguous.
  scene.signedOut = ["personal": ["Gmail"]]
  #expect(scene.rowMailbox(for: id) == scene.connection.address)
  scene.signedOut = ["personal": ["iCloud"], "work": ["Gmail"]]
  #expect(scene.rowMailbox(for: id) == "Gmail")
  scene.signedOut = nil
  #expect(scene.rowMailbox(for: id) == scene.connection.address)
}

// A renumbered destination folder cannot prove the lost APPEND's outcome: the move stops for the
// person, the source stays, and discarding it returns the message.
@Test func renumberedDestinationStopsTheMoveUntilDiscarded() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  let id = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()
  await icloud.resetArchive()
  try await source.reconnect()
  let blocked = try await source.read().1.transfers?.first
  #expect(blocked?.id == id && blocked?.isBlocked == true)
  #expect(await source.savedInbox().coverage.blocked)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
  try await source.recover(id, .discard)
  #expect(await !source.savedInbox().coverage.blocked)
  #expect(try await source.read().1.transfers?.isEmpty == true)
  #expect(try await source.read().1.projected.contains { $0.id == "1" })
}

// A selected message alone is not enough for V. The server must offer a destination, and
// the shortcut must leave text entry and a palette already in use alone.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func mobileMoveShortcutRespectsAvailabilityAndFocus(offersMove: Bool) async throws {
  let store = IMAPFixture(account: UUID().uuidString)
  await store.moves(offersMove)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let scene = MobileScene(
    connections: [InboxConnection(address: "pat@example.org", worker: worker) {}],
    drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
  let id = try #require(inbox.snapshot?.rows.first?.id)
  inbox.select(id)

  #expect(scene.offersMove == offersMove)
  await scene.openMovePicker(for: id)
  #expect(scene.palette == offersMove)
  guard offersMove else { return }
  #expect(scene.requestedMove?.target == id)
  scene.palette = false
  #expect(scene.requestedMove == nil)

  scene.searchFocused = true
  await scene.openMovePicker(for: id)
  #expect(!scene.palette)
  // Unlike V, a tap means the message even while Search has the keyboard.
  scene.openMovePicker()
  #expect(scene.requestedMove?.target == id)
  scene.palette = false
  scene.searchFocused = false
  scene.palette = true
  await scene.openMovePicker(for: id)
  #expect(scene.requestedMove == nil)
  scene.palette = false

  inbox.select(nil)
  await scene.openMovePicker(for: id)
  #expect(!scene.palette)

  inbox.select(id)
  scene.open()
  // The Draft is still being created: the picker must not open over its composer.
  #expect(scene.composer == nil && !scene.offersMove)
  try await waitUntil { scene.composer != nil || scene.failure }
  _ = try #require(scene.composer)
  #expect(!scene.offersMove)
  await scene.openMovePicker(for: id)
  #expect(!scene.palette)
}

// Undo Send reopens its Draft after a write, so Move waits as it does for a new Draft.
@Test(.hangLimit) @MainActor func moveWaitsForUndoSend() async throws {
  let store = IMAPFixture(account: UUID().uuidString)
  await store.moves(true)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let scene = MobileScene(
    connections: [InboxConnection(address: "pat@example.org", worker: worker) {}],
    drafts: DraftRepository(vault), outbox: vault.reopen(), catalog: InterfaceCatalog())
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
  inbox.select(inbox.snapshot?.rows.first?.id)
  #expect(scene.offersMove && scene.moveShortcutTarget != nil)

  scene.undo = entry
  scene.undoSend(entry)
  #expect(scene.composer == nil && !scene.offersMove && scene.moveShortcutTarget == nil)
  try await waitUntil { scene.composer != nil || scene.failure }
  #expect(scene.composer != nil && !scene.offersMove)
}

// Another connection alone does not make a message movable: this server cannot take its own message
// out, so no other connection's folder is a destination and the reader's button stays disabled.
@Test(.hangLimit) @MainActor
func anotherConnectionAloneDoesNotOfferMove() async throws {
  let account = UUID().uuidString
  let server = IMAPFixture(account: account)
  await server.moves(false)
  let source = MailboxWorker(mailbox: ICloudSource(server), profile: "personal")
  try await source.refresh()
  let (_, target) = try await gmailDestination(account: account)
  let scene = MobileScene(
    connections: [
      InboxConnection(address: "pat@icloud.com", worker: source) {},
      InboxConnection(address: "pat@gmail.com", worker: target) {},
    ],
    drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
  let id = try #require(inbox.snapshot?.rows.first?.id)
  inbox.select(id)
  #expect(scene.profileMailboxes.count == 2)
  #expect(!scene.offersMove)
  scene.openMovePicker()
  #expect(!scene.palette)
}

// The APPEND landed but its reply was lost, then the server refused the reconciling SEARCH. That
// proves nothing, so the move keeps its mark and the next attempt finds the copy.
@Test func refusedReconciliationKeepsTheMoveUnresolved() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await icloud.loseAppend()
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()
  await icloud.refuseNextSearch()
  try await source.reconnect()
  #expect(try await source.read().1.transfers?.first?.mark != nil)
  #expect(await gmail.state("1").contains("INBOX"))
  try await source.reconnect()
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("TRASH"))
}

// A destination with no worker, such as one awaiting reauthorization after a restart, blocks the
// move after five attempts, so the person can discard it and see the message again.
@Test func unreachableDestinationBlocksTheMoveForDiscard() async throws {
  let account = UUID().uuidString
  let gmail = Gmail(count: 1, account: account)
  await gmail.supplyRaw("1", original)
  let source = await gmail.worker()
  try await source.refresh()
  let (inbox, row) = try await firstRow(source)
  let id = try await {
    let target = MailboxWorker(mailbox: IMAPFixture(account: account), profile: "personal")
    try await target.refresh()
    return try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  }()
  for _ in 0..<5 { try await source.reconnect() }
  #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  await #expect(throws: MailboxFailure.unavailable) { try await source.recover(id, .retry) }
  #expect(await source.savedInbox().coverage.blocked)
  try await source.recover(id, .discard)
  #expect(try await source.read().1.projected.contains { $0.id == "1" })
}

// Undo can take another change out of the queue while it is prepared. The move had its attempt.
@Test(.hangLimit) func anUndoneChangeCostsAWaitingMoveOneAttempt() async throws {
  let account = UUID().uuidString
  let gmail = Gmail(count: 2, account: account)
  await gmail.supplyRaw("1", original)
  let source = await gmail.worker()
  try await source.refresh()
  let inbox = try await source.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let rows = try #require(await updates.next()?.rows)
  let first = try #require(rows.first { $0.message.id == "1" })
  let second = try #require(rows.first { $0.message.id == "2" })
  // No queue can find this destination.
  let target = MailboxWorker(
    mailbox: IMAPFixture(account: account), profile: "personal", transferPeer: false)
  try await target.refresh()
  _ = try await source.transfer(first, in: inbox, to: target, folder: "Saved")
  let undo = try #require(try await source.organize(.spam, second, in: inbox))
  let check = Gate()
  defer { check.open() }
  await gmail.duringMetadata { try? await check.hold() }
  let sending = Task { try await source.reconnect() }
  await check.entered()
  try await source.undo(undo, in: inbox)
  check.open()
  try await sending.value
  #expect(try await source.read().1.transfers?.map(\.attempts) == [1])
  #expect(await gmail.requests == 0)
}

// A cancelled drain ends the move, also once it has sent the message's own change.
@Test func aCancelledDrainEndsTheMove() async throws {
  let gmail = Gmail(count: 2)
  let source = await gmail.worker()
  try await source.refresh()
  let inbox = try await source.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let rows = try #require(await updates.next()?.rows)
  let first = try #require(rows.first { $0.message.id == "1" })
  let second = try #require(rows.first { $0.message.id == "2" })
  try await source.organize(.star, first, in: inbox)
  try await source.organize(.star, second, in: inbox)
  await gmail.beforeReply { [gmail] in await gmail.failRequests(.cancelled) }
  await #expect(throws: MailboxFailure.cancelled) { try await source.sendChange(to: first) }
  #expect(await gmail.effects == 1)
}

// A search row of a message in the Inbox that the cached Inbox does not list yet can move.
@Test func searchRowOutsideTheCachedInboxMoves() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await gmail.change(["2"], to: ["INBOX"], event: "messagesAdded")
  await gmail.supplyRaw("2", original)
  let inbox = try await source.open(profile: "personal")
  #expect(try await !source.read().1.projected.contains { $0.id == "2" })
  let row = try #require(
    try await source.search("invoice", in: inbox).first { $0.message.id == "2" })
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
  try await source.reconnect()
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("2").contains("TRASH"))
}

@Test func imapSourceIsTheMessageTheRowNames() async throws {
  let icloud = IMAPFixture(account: UUID().uuidString)
  let mailbox = ICloudSource(icloud)
  let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
  try await worker.refresh()
  let (inbox, row) = try await firstRow(worker)
  #expect(try await worker.source(of: row.message) == original)
  #expect(try await mailbox.reads == [worker.imapID(row, in: inbox)])
}

// An iCloud connection that also serves its messages' original bytes, as the vault's IMAP source
// does, and keeps the bodies saved on this device. The bytes of every message are `original`.
actor ICloudSource: IMAPTransport, GmailHistoryStore, IMAPBodyStore, MessageSource,
  IMAPBodyCache, MailExportSource
{
  private(set) var saved = [String: String]()
  private var onBody: (@Sendable () async throws -> Void)?
  func duringBody(_ action: (@Sendable () async throws -> Void)?) { onBody = action }
  func body(id: String, readOnly: Bool) async throws -> String? {
    let body = saved[id]
    try await onBody?()
    return body
  }
  func exportSnapshot() async -> (address: String, snapshot: MailboxDocument) {
    ("sam@example.org", await server.read())
  }
  func exportBody(id: String) -> String? { saved[id] }
  func cache(
    _ document: String, id: String, preflight: Bool, protectedIDs: [String],
    revision: MailboxRevision
  ) async throws(MailboxFailure) -> Bool {
    guard await server.read().revision == revision else { throw .conflict }
    saved[id] = document
    return true
  }
  func commit(
    document: String, expectedRevision: MailboxRevision,
    history: (segments: [String: String], keep: Set<String>)?, removing bodies: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    await onRemoval?()
    let revision =
      if let history {
        try await server.commit(
          document: document, expectedRevision: expectedRevision, segments: history.segments,
          keep: history.keep)
      } else {
        try await server.commit(document: document, expectedRevision: expectedRevision)
      }
    for id in bodies { saved[id] = nil }
    return revision
  }
  private var onRemoval: (@Sendable () async -> Void)?
  func beforeRemoval(_ action: @escaping @Sendable () async -> Void) { onRemoval = action }
  private var unreachable = false
  func disconnect() { unreachable = true }
  private var onRead: (@Sendable () async -> Void)?
  func duringRead(_ action: @escaping @Sendable () async -> Void) { onRead = action }

  let server: IMAPFixture
  nonisolated let scope: MailboxScope
  nonisolated let isIMAP = true
  nonisolated let imapChoices: [String: String] = [:]
  private(set) var reads = [IMAPMessageID]()
  private let bytes: Data
  private let firstFailure: MailboxFailure?
  private var validationFailures = 0

  init(_ server: IMAPFixture, bytes: Data = original, firstFailure: MailboxFailure? = nil) {
    self.server = server
    self.bytes = bytes
    self.firstFailure = firstFailure
    scope = server.scope
  }

  private(set) var backendChecks = 0
  func read() async -> MailboxDocument {
    backendChecks += 1
    return await server.read()
  }
  func readLocally() async -> MailboxDocument { await server.read() }
  func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
  {
    try await server.commit(document: document, expectedRevision: expectedRevision)
  }
  private(set) var segmentReads = 0
  func segment(_ name: String) async throws(MailboxFailure) -> String {
    segmentReads += 1
    return try await server.segment(name)
  }
  func commit(
    document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    try await server.commit(
      document: document, expectedRevision: expectedRevision, segments: segments, keep: keep)
  }
  func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data {
    try await server.imap(request, session: session)
  }
  func closeIMAP(_ session: IMAPSession.ID) async { await server.closeIMAP(session) }

  func source() async throws -> any MessageSource {
    guard await !server.read().cacheOnly else { throw MailboxFailure.invalidated }
    return self
  }
  func failValidations(_ count: Int) { validationFailures = count }
  func validate() throws(MailboxFailure) {
    if validationFailures > 0 {
      validationFailures -= 1
      throw .invalidated
    }
  }
  private var firstRead: (@Sendable () async -> Void)?
  func duringFirstRead(_ action: @escaping @Sendable () async -> Void) { firstRead = action }
  func read(_ message: IMAPMessageID) async throws(MailboxFailure) -> MIMEInput {
    reads.append(message)
    let first = reads.count == 1
    if first { await firstRead?() }
    await onRead?()
    if unreachable { throw .unavailable }
    if let firstFailure, first { throw firstFailure }
    do { return try MIMEInput(message: message, bytes: bytes) } catch { throw .unavailable }
  }
  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    throws(MailboxFailure) -> String
  {
    throw .unavailable
  }
  func discard(_ file: String) {}
}

private func icloudSource(account: String) async throws -> (
  server: IMAPFixture, source: ICloudSource, worker: MailboxWorker
) {
  let server = IMAPFixture(account: account)
  await server.allowMoves()
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh()
  return (server, source, worker)
}

private func gmailDestination(account: String) async throws -> (Gmail, MailboxWorker) {
  let gmail = Gmail(count: 1, account: account)
  let worker = await gmail.worker()
  try await worker.refresh()
  return (gmail, worker)
}

// An iCloud message moves into a Gmail label byte for byte, unread, through the IMAP source, and
// its source goes to iCloud's Trash through the IMAP queue. Undo returns it and trashes only the
// copy.
@Test func icloudMessageImportsIntoGmailAndUndoes() async throws {
  let account = UUID().uuidString
  let (server, icloud, source) = try await icloudSource(account: account)
  let (gmail, target) = try await gmailDestination(account: account)
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source, target])
  let row = try #require(
    try await window.project(.inboxes).rows.first { $0.id.thread.scope == source.scope })
  try await window.select([row.id])
  let targets = await window.moveTargets()
  #expect(targets.map(\.name) == ["INBOX", "Travel", "Work"])
  #expect(targets.allSatisfy { $0.scope == target.scope })
  let travel = try #require(targets.first { $0.name == "Travel" })
  #expect(travel.folder == "Label_1")
  _ = try await window.move(to: travel)
  _ = try await window.reconnect()

  #expect(await icloud.reads.map(\.uid) == [3])
  let copy = try #require(await gmail.imported["900"])
  #expect(copy.bytes == original && copy.labels == ["Label_1", "UNREAD"])
  #expect(await server.moved == ["3 INBOX -> Bin"])
  #expect(try await source.read().1.transfers?.isEmpty == true)

  #expect(await window.canUndo())
  #expect(try await window.undo().changed == 1)
  _ = try await window.reconnect()
  #expect(await server.moved == ["3 INBOX -> Bin", "4 Bin -> INBOX"])
  #expect(await gmail.state("900").contains("TRASH"))
  #expect(await gmail.imported.count == 1)
}

// Gmail's history lists an imported message like new mail. The person chose where it goes, also if
// they then gave up the move because its reply was lost.
@Test(arguments: [(false, false), (true, false), (true, true)])
func aMailRuleLeavesAnImportedMessage(lostReply: Bool, discards: Bool) async throws {
  let account = UUID().uuidString
  let server = IMAPFixture(account: account)
  await server.allowMoves()
  let headers = ["Message-ID: <s@example.org>", "From: Pat <pat@example.org>", "Subject: status"]
  let bytes = headers.joined(separator: "\r\n") + "\r\n\r\nHi"
  let icloud = ICloudSource(server, bytes: Data(bytes.utf8))
  let source = MailboxWorker(mailbox: icloud, profile: "personal")
  try await source.refresh()
  let gmail = Gmail(count: 1, account: account)
  var rule = MailRule()
  rule.name = "All"
  rule.conditions = [.init(field: .subject, value: "t")]
  rule.actions = [.archive]
  let rules = [rule]
  // Just before the time that the fixture gives an import.
  let target = MailboxWorker(
    mailbox: gmail, profile: "personal", rules: { rules }, now: { 1_797_242_400_000 })
  try await target.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source, target])
  let row = try #require(
    try await window.project(.inboxes).rows.first { $0.id.thread.scope == source.scope })
  try await window.select([row.id])
  let inbox = try #require(await window.moveTargets().first { $0.name == "INBOX" })
  if lostReply { await gmail.loseImport() }
  _ = try await window.move(to: inbox)
  _ = try? await window.reconnect()
  #expect(await gmail.imported.count == 1)
  if discards {
    await gmail.failRequests(.unavailable)
    for _ in 0..<4 { try await source.reconnect() }
    await gmail.failRequests(nil)
    let move = try #require(try await source.read().1.transfers?.first)
    try await source.recover(move.id, .discard)
    try await target.refresh(allowBackfill: { false })
  } else if lostReply {
    // The destination finds the copy before the move does.
    try await target.refresh(allowBackfill: { false })
    try await target.reconnect()
    #expect(await gmail.state("900").contains("INBOX"))
    let restarted = MailboxWorker(mailbox: icloud, profile: "personal")
    let peers = try SearchCoordinator(
      account: source.scope.account, profile: "personal", workers: [restarted, target])
    _ = try await peers.reconnect()
    #expect(await gmail.imported.count == 1)
  }
  await gmail.deliver("950", from: "pat@example.org", subject: "Invitation")
  try await target.refresh(allowBackfill: { false })
  try await target.reconnect()
  #expect(await gmail.state("900").contains("INBOX"))
  // New mail still meets the rule.
  #expect(await !gmail.state("950").contains("INBOX"))
}

// Two moves of mail with the same sender and subject can overlap. The end of one leaves the copy of
// the other, whose reply was lost, out of the rules.
@Test func overlappingImportsEachKeepTheirExclusion() async throws {
  let gmail = Gmail(count: 1)
  var rule = MailRule()
  rule.name = "All"
  rule.conditions = [.init(value: "@")]
  rule.actions = [.archive]
  let rules = [rule]
  let target = MailboxWorker(
    mailbox: gmail, profile: "personal", rules: { rules }, now: { 1_797_242_400_000 })
  try await target.refresh(allowBackfill: { false })
  let message = InboxMessage(
    id: "1", thread: nil, sender: "Pat", address: "pat@example.org", subject: "Status",
    preview: "", receivedAt: "", labels: ["INBOX"], recipients: nil, attachment: nil, list: nil)
  let (lost, done) = (UUID(), UUID())
  for id in [lost, done] {
    try await target.expectImport(id, of: message, messageID: "s@example.org")
  }
  try await target.settleImport(
    done, .gmail(.init(id: "900", thread: "900")), of: message, messageID: "s@example.org",
    mark: .init(history: "1"), in: "INBOX")
  await gmail.deliver("901", from: "pat@example.org", subject: "Status")
  try await target.refresh(allowBackfill: { false })
  try await target.reconnect()
  #expect(await gmail.state("901").contains("INBOX"))
}

// The reply to a move was lost, and many more moves follow before the destination refreshes.
@Test func aRuleLeavesAnImportThatManyOthersFollowed() async throws {
  let gmail = Gmail(count: 1)
  var rule = MailRule()
  rule.name = "All"
  rule.conditions = [.init(value: "@")]
  rule.actions = [.archive]
  let rules = [rule]
  let target = MailboxWorker(
    mailbox: gmail, profile: "personal", rules: { rules }, now: { 1_797_242_400_000 })
  try await target.refresh(allowBackfill: { false })
  for number in 0...50 {
    let message = InboxMessage(
      id: "\(number)", thread: nil, sender: "Pat", address: "pat@example.org",
      subject: "Status \(number)", preview: "", receivedAt: "", labels: ["INBOX"], recipients: nil,
      attachment: nil, list: nil)
    try await target.expectImport(UUID(), of: message, messageID: "s@example.org")
  }
  await gmail.deliver("901", from: "pat@example.org", subject: "Status 0")
  try await target.refresh(allowBackfill: { false })
  try await target.reconnect()
  #expect(await gmail.state("901").contains("INBOX"))
}

// A copy on its way into a label never reaches the Inbox, so new mail that looks the same is new.
@Test func aMoveIntoALabelLeavesTheInboxToTheRules() async throws {
  let account = UUID().uuidString
  let (_, _, source) = try await icloudSource(account: account)
  let gmail = Gmail(count: 1, account: account)
  var rule = MailRule()
  rule.name = "All"
  rule.conditions = [.init(value: "@")]
  rule.actions = [.archive]
  let rules = [rule]
  let target = MailboxWorker(
    mailbox: gmail, profile: "personal", rules: { rules }, now: { 1_797_242_400_000 })
  try await target.refresh(allowBackfill: { false })
  let (inbox, row) = try await firstRow(source)
  _ = try await source.transfer(row, in: inbox, to: target, folder: "Label_1")
  await gmail.loseImport()
  try await source.reconnect()
  #expect(await gmail.imported.count == 1)
  await gmail.deliver("901", from: row.message.address, subject: row.message.subject)
  try await target.refresh(allowBackfill: { false })
  try await target.reconnect()
  #expect(await !gmail.state("901").contains("INBOX"))
}

// The person gives up a move that never reached Gmail. Mail that looks the same is new once a
// refresh has shown that no copy came, also within the minutes allowed for a provider's clock. If the
// destination could not save the end of the move, the exclusion ends by itself.
@Test(arguments: [true, false]) func aDiscardedImportLeavesNoExclusion(saved: Bool) async throws {
  let account = UUID().uuidString
  let (_, _, source) = try await icloudSource(account: account)
  let gmail = Gmail(count: 1, account: account)
  var rule = MailRule()
  rule.name = "All"
  rule.conditions = [.init(value: "@")]
  rule.actions = [.archive]
  let rules = [rule]
  // The fixture delivers at a fixed time.
  let clock = Mutex<Int64>(1_797_242_280_000 - (saved ? 0 : 3_600_000))
  let target = MailboxWorker(
    mailbox: gmail, profile: "personal", rules: { rules }, now: { clock.withLock { $0 } })
  try await target.refresh(allowBackfill: { false })
  let (inbox, row) = try await firstRow(source)
  let id = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await target.expectImport(id, of: row.message, messageID: "s@example.org")
  await gmail.failRequests(.unavailable)
  for _ in 0..<5 { try await source.reconnect() }
  await gmail.failRequests(nil)
  if !saved { await gmail.failCommit() }
  try await source.recover(id, .discard)
  clock.withLock { $0 += saved ? 60_000 : 3_660_000 }
  try await target.refresh(allowBackfill: { false })
  clock.withLock { $0 += 60_000 }
  await gmail.deliver("901", from: row.message.address, subject: row.message.subject)
  try await target.refresh(allowBackfill: { false })
  try await target.reconnect()
  #expect(await gmail.imported.isEmpty)
  #expect(await !gmail.state("901").contains("INBOX"))
}

// The import lands but its reply is lost, and the app restarts. Gmail's history since the mark
// names the copy, so nothing is imported again and the source goes to Trash once.
@Test func interruptedImportResumesWithoutAnotherImport() async throws {
  let account = UUID().uuidString
  let (server, icloud, source) = try await icloudSource(account: account)
  let (gmail, target) = try await gmailDestination(account: account)
  await gmail.loseImport()
  let (inbox, row) = try await firstRow(source)
  let id = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  try await source.reconnect()
  #expect(await gmail.imported.count == 1)
  #expect(await server.moved.isEmpty)
  #expect(!(try await source.permitsTransferUndo(id)))

  let restarted = MailboxWorker(mailbox: icloud, profile: "personal")
  try await restarted.reconnect()
  #expect(await gmail.imported.count == 1)
  #expect(await server.moved == ["3 INBOX -> Bin"])
  #expect(try await restarted.permitsTransferUndo(id))
  // Each list of a search asks this first, so it waits for no device check, also while the
  // destination has published nothing.
  let unopened = MailboxWorker(mailbox: gmail, profile: "personal")
  let checks = await gmail.deviceChecks
  #expect(try await restarted.permitsTransferUndo(id))
  #expect(await gmail.deviceChecks == checks)
  try await restarted.undoTransfer(id)
  try await unopened.reconnect()
  #expect(await gmail.state("900").contains("TRASH"))
}

#if os(macOS)
  /// What the React Native app saves after it opened what the Swift client saved.
  func documentSavedByReactNative(_ document: String?, model: String) async throws -> String {
    try await reactNative(
      """
      import * as Effect from 'effect/Effect'
      import {decodeDocument, encodeDocument} from './src/\(model).ts'
      const document = Effect.runSync(decodeDocument(input))
      process.stdout.write(Effect.runSync(encodeDocument(document)))
      """, input: document)
  }

  /// What a script in the React Native app's mail package writes.
  private func reactNative(_ script: String, input: String?) async throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL =
      URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/mail-core").standardizedFileURL
    process.arguments = [
      "node", "--input-type=module", "-e",
      """
      import {readFileSync} from 'node:fs'
      const input = readFileSync(0, 'utf8')
      \(script)
      """,
    ]
    let (status, output) = try await process.finish(input: Data(try #require(input).utf8))
    try #require(status == 0)
    return String(decoding: output, as: UTF8.self)
  }

  // The person goes back to the React Native app, which archives a message but cannot send that, even
  // when it tries again. More changes wait behind that one. The Swift client then finishes them all,
  // and the move from before.
  @Test(.hangLimit) func changesQueuedDuringARollbackLeaveTheMoveReadable() async throws {
    let (gmail, source, icloud, target) = try await connections(count: 5)
    await icloud.loseAppend()
    let inbox = try await source.open(profile: "personal")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first { $0.message.id == "1" })
    _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
    try await source.reconnect()
    let saved = try await gmail.read()
    let queued = try await reactNative(
      """
      import {gmailAction, restoreAfter} from './src/gmail-actions.ts'
      import {createInboxStore} from './src/inbox-store.ts'
      import {createSyntheticGmail} from './src/testing/gmail-mailbox.ts'
      const gmail = createSyntheticGmail()
      await gmail.native.commitMailbox(await gmail.native.openMailbox(), 0, input)
      const {messages, transfers: [{owner}]} = JSON.parse(input)
      const [message] = messages.filter(({id}) => id !== '1')
      const unavailable = () =>
        Promise.reject(Object.assign(new Error('Offline'), {code: 'unavailable'}))
      // At first, only the labels of the message can be read, which tell that the change was not made.
      let offline = false
      const labels = JSON.stringify(
        {id: message.id, threadId: message.threadId, labelIds: message.labels, historyId: '1'})
      const native = {
        ...gmail.native,
        gmailModify: unavailable,
        gmailRequest: async (path) =>
          !offline && path === `messages/${message.id}` ? {status: 200, body: labels} : unavailable(),
      }
      const open = () => createInboxStore(native, {queueOwner: () => owner})
      const inbox = open()
      await inbox.load()
      const shown = inbox.getSnapshot().messages.find(({id}) => id === message.id)
      await inbox.organize(shown, gmailAction.archive)
      const again = open()
      await again.load()
      const [moved, restored, read] =
        again.getSnapshot().messages.filter(({id}) => id !== '1')
      offline = true
      await again.organize(moved, gmailAction.move('Label_1', 'TRASH'))
      await again.organize(restored, gmailAction.trash)
      // As for mail that was not in the Inbox.
      await again.organize(restored, restoreAfter(gmailAction.trash, ['SENT']))
      await again.organize(read, gmailAction.read)
      const {document} = await gmail.native.openMailbox()
      const {pending} = JSON.parse(document)
      if (pending.length !== 5 || pending[0].attempts.length < 2) throw new Error('not queued')
      process.stdout.write(document)
      """, input: saved.document)
    _ = try await gmail.commit(document: queued, expectedRevision: saved.revision)
    let pending = try #require(try await gmail.worker().read().1.pending)
    let messages = pending.map(\.message.id)
    try await gmail.worker().reconnect()
    #expect(try await gmail.worker().read().1.pending?.isEmpty == true)
    #expect(await !gmail.state(messages[0]).contains("INBOX"))
    #expect(await gmail.state(messages[1]).contains("Label_1"))
    let restored = await gmail.state(messages[2])
    #expect(!restored.contains("INBOX") && !restored.contains("TRASH"))
    #expect(await !gmail.state(messages[4]).contains("UNREAD"))
    #expect(await icloud.appended.count == 1)
    #expect(await gmail.state("1").contains("TRASH"))
  }

  // Undo in the React Native app returns Microsoft mail to the folder that it was in.
  @Test(.hangLimit) func anUndoQueuedForMicrosoftDuringARollbackStaysReadable() async throws {
    let scope = MailboxScope(
      account: "test", connection: "outlook", epoch: "1", generation: UUID().uuidString)
    let queued = try await reactNative(
      """
      import {gmailAction} from './src/gmail-actions.ts'
      import {createInboxStore} from './src/inbox-store.ts'
      import {createSyntheticGraph} from './src/testing/graph-mailbox.ts'
      const graph = createSyntheticGraph({messages: 1})
      const travel = graph.createFolder('Travel')
      graph.deliver({subject: 'Trip', folder: travel})
      const inbox = createInboxStore(graph.native, {
        provider: 'microsoft-graph',
        queueOwner: () => JSON.parse(input),
      })
      await inbox.load()
      await inbox.openView(travel)
      const [trip] = (await inbox.searchGmail('trip')).messages
      for (let i = 0; i < 9; i++) graph.failModify({code: 'unavailable'})
      await inbox.organize(trip, gmailAction.trash)
      await inbox.undo()
      const {document} = await graph.native.openMailbox()
      process.stdout.write(document)
      """,
      input: String(
        decoding: JSONEncoder().encode(MailboxOwner(scope, profile: "personal")), as: UTF8.self))
    let pending = try #require(
      try InboxState.decode(
        queued, owner: MailboxOwner(scope, profile: "personal"), graph: true
      ).pending)
    let travel = try #require(pending.first?.message.labels.first)
    #expect(pending.map(\.action.destination) == ["TRASH", travel])
    #expect(travel != "INBOX")
  }

  // The copy lands but its reply is lost. The person goes back to the React Native app, which saves
  // the mailbox, and later to the Swift client. The move then ends without another copy.
  @Test(.hangLimit, arguments: [false, true])
  func aMoveSurvivesARollbackToTheReactNativeApp(imapSource: Bool) async throws {
    guard imapSource else {
      let (gmail, source, icloud, target) = try await connections()
      await icloud.loseAppend()
      let (inbox, row) = try await firstRow(source)
      _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
      try await source.reconnect()
      let saved = try await gmail.read()
      #expect(saved.document?.contains(#""transfers":[{"#) == true)
      _ = try await gmail.commit(
        document: documentSavedByReactNative(saved.document, model: "mailbox-document"),
        expectedRevision: saved.revision)
      try await gmail.worker().reconnect()
      #expect(await icloud.appended.count == 1)
      #expect(await gmail.state("1").contains("TRASH"))
      return
    }
    let account = UUID().uuidString
    let (server, icloud, source) = try await icloudSource(account: account)
    let (gmail, target) = try await gmailDestination(account: account)
    await gmail.loseImport()
    let (inbox, row) = try await firstRow(source)
    _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
    try await source.reconnect()
    let saved = await server.read()
    #expect(saved.document?.contains(#""transfers":[{"#) == true)
    _ = try await server.commit(
      document: documentSavedByReactNative(saved.document, model: "imap-model"),
      expectedRevision: saved.revision)
    try await MailboxWorker(mailbox: icloud, profile: "personal").reconnect()
    #expect(await gmail.imported.count == 1)
    #expect(await server.moved == ["3 INBOX -> Bin"])
  }
#endif

// Undo restores the source and trashes the copy. Gmail is on either side and refuses its part once
// the list has closed.
@Test(arguments: [false, true])
func refusedMoveUndoReportsItsMailbox(copyInGmail: Bool) async throws {
  let account = UUID().uuidString
  let gmail: Gmail, source: MailboxWorker, target: MailboxWorker
  if copyInGmail {
    (_, _, source) = try await icloudSource(account: account)
    (gmail, target) = try await gmailDestination(account: account)
  } else {
    (gmail, source, _, target) = try await connections()
  }
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [target])
  try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
  _ = try await window.move(to: try #require(await window.moveTargets().last))
  _ = try await window.reconnect()
  let reports = Mutex([MailboxScope]())
  let undone = try await window.undo { scope in reports.withLock { $0.append(scope) } }
  await window.close()
  await gmail.failWrite(GmailReply(status: 400, body: ""))
  #expect(await window.send(undone).isEmpty)
  #expect(reports.withLock { $0 } == [gmail.scope])
}

// Another client can delete the copy first. Undo then has nothing left to trash, so it succeeded.
@Test(arguments: [false, true])
func moveUndoWithoutItsCopyReportsNothing(copyInGmail: Bool) async throws {
  let account = UUID().uuidString
  let source: MailboxWorker, target: MailboxWorker
  let delete: () async -> Void
  if copyInGmail {
    (_, _, source) = try await icloudSource(account: account)
    let gmail: Gmail
    (gmail, target) = try await gmailDestination(account: account)
    delete = { await gmail.change(["900"], to: nil, event: "messagesDeleted") }
  } else {
    let icloud: IMAPFixture
    (_, source, icloud, target) = try await connections()
    delete = { await icloud.expunge(4, in: "Saved") }
  }
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source], peers: [target])
  try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
  let folder = try #require(
    await window.moveTargets().first { $0.folder == (copyInGmail ? "Label_1" : "Saved") })
  _ = try await window.move(to: folder)
  _ = try await window.reconnect()
  let reports = Mutex([MailboxScope]())
  let undone = try await window.undo { scope in reports.withLock { $0.append(scope) } }
  await delete()
  #expect(await window.send(undone).isEmpty)
  #expect(await target.rejected != nil && reports.withLock { $0.isEmpty })
  await window.close()
}

// Gmail already holds a message with the same Message-ID, so it could merge the import with it:
// nothing is imported, the source stays and the window hears the refusal.
@Test func gmailHoldingTheMessageIDRefusesTheMove() async throws {
  let account = UUID().uuidString
  let (server, _, source) = try await icloudSource(account: account)
  let (gmail, target) = try await gmailDestination(account: account)
  await gmail.holdMessage("50", messageID: "trip@example.org")
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source, target])
  let row = try #require(
    try await window.project(.inboxes).rows.first { $0.id.thread.scope == source.scope })
  try await window.select([row.id])
  _ = try await window.move(to: try #require(await window.moveTargets().first))
  #expect(try await window.reconnect()[source.scope] == .unavailable)
  #expect(await gmail.imported.isEmpty)
  #expect(await server.moved.isEmpty)
  #expect(try await source.read().1.projected.contains { $0.id == row.message.id })
}

// The pickers offer only pairs that both sides can complete: an IMAP source whose server cannot
// move its message to Trash offers no other connection's folders.
@Test func icloudSourceWithoutTrashMovesOffersNoDestinations() async throws {
  let account = UUID().uuidString
  let server = IMAPFixture(account: account)
  await server.moves(false)
  let source = MailboxWorker(mailbox: ICloudSource(server), profile: "personal")
  try await source.refresh()
  let (_, target) = try await gmailDestination(account: account)
  let window = try SearchCoordinator(
    account: source.scope.account, profile: "personal", workers: [source, target])
  let row = try #require(
    try await window.project(.inboxes).rows.first { $0.id.thread.scope == source.scope })
  try await window.select([row.id])
  #expect(await window.moveTargets().isEmpty)
}

// A queued move takes the iCloud message out of saved-mail search too, not just the Inbox.
@Test func movingICloudMessageLeavesSavedSearch() async throws {
  let account = UUID().uuidString
  let (_, _, source) = try await icloudSource(account: account)
  let (_, target) = try await gmailDestination(account: account)
  let (inbox, row) = try await firstRow(source)
  let before = try await source.saved(.inboxes, in: inbox, query: SavedQuery(""), pins: [])
  #expect(before.rows.contains { $0.message.id == row.message.id })
  _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
  let after = try await source.saved(.inboxes, in: inbox, query: SavedQuery(""), pins: [])
  #expect(!after.rows.contains { $0.message.id == row.message.id })

  // Undo before the copy returns the message to the open window at once, without a reconnect.
  var snapshots = inbox.snapshots.makeAsyncIterator()
  _ = await snapshots.next()
  try await source.undoTransfer(try #require(try await source.read().1.transfers?.first).id)
  let shown = try #require(await snapshots.next()?.rows.first { $0.message.id == row.message.id })
  _ = try await source.organize(.read, shown, in: inbox)
}

#if os(macOS)
  // With no Archive or user folder, V waits for the other mailbox's saved folders. Opening
  // and dismissing Commands during that read must not let the pending shortcut reopen it.
  @Test(.hangLimit) @MainActor
  func dismissedPaletteSupersedesPendingMoveShortcut() async throws {
    let source = try Outlook(moveFolders: false)
    defer { Task { await source.close() } }
    let destination = try Outlook()
    defer { Task { await destination.close() } }
    let worker = MailboxWorker(mailbox: source, profile: "personal")
    try await worker.refresh()
    await destination.grantImport()
    try await MailboxWorker(mailbox: destination, profile: "personal").refresh()
    let peer = MailboxWorker(mailbox: destination, profile: "personal")
    let scene = MobileScene(
      connections: [
        InboxConnection(address: "source@example.org", worker: worker) {},
        InboxConnection(address: "target@example.org", worker: peer) {},
      ],
      drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
    let inbox = scene.inbox
    let observing = Task { await inbox.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
    let id = try #require(inbox.snapshot?.rows.first?.id)
    inbox.select(id)
    try #require(!inbox.canArchive && inbox.destinations.isEmpty)
    await destination.onRead {
      await MainActor.run {
        scene.palette = true
        scene.palette = false
      }
    }
    await scene.openMovePicker(for: id)
    #expect(!scene.palette)
    await scene.openMovePicker(for: id)
    #expect(scene.requestedMove?.peers.first?.scope == peer.scope)
    // The reader's button opens the picker at once, and the folders load inside it.
    scene.palette = false
    #expect(scene.offersMove)
    scene.openMovePicker()
    #expect(scene.palette && scene.requestedMove?.target == id)
  }

  // A Microsoft message moves into an iCloud folder byte for byte, read from Graph's MIME, and the
  // Outlook message goes to Deleted Items. Undo returns it to the Inbox.
  @Test(.hangLimit) func outlookMessageMovesIntoICloudAndUndoes() async throws {
    let account = UUID().uuidString
    let outlook = try Outlook(
      scope: MailboxScope(
        account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
        generation: "1"))
    defer { Task { await outlook.close() } }
    let source = MailboxWorker(mailbox: outlook, profile: "personal")
    try await source.refresh()
    let icloud = IMAPFixture(account: account)
    await icloud.allowMoves()
    let target = MailboxWorker(mailbox: icloud, profile: "personal")
    try await target.refresh()
    let (inbox, row) = try await firstRow(source)
    await outlook.supplyRaw(row.message.id, original)
    func folder() async throws -> String? {
      struct Placement: Decodable { let parentFolderId: String }
      let reply = try await outlook.graph(
        .read(GraphReader.root + "messages/\(row.message.id)?$select=id,parentFolderId"))
      return try JSONDecoder().decode(Placement.self, from: Data(reply.body.utf8)).parentFolderId
    }
    let inboxFolder = try await folder()

    let id = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
    try await source.reconnect()
    #expect(await icloud.appended.map(\.bytes) == [original])
    #expect(try await folder() != inboxFolder)
    #expect(try await !source.read().1.projected.contains { $0.id == row.message.id })

    #expect(try await source.permitsTransferUndo(id))
    try await source.undoTransfer(id)
    try await source.reconnect()
    #expect(try await folder() == inboxFolder)
    let pending = try IMAPState.decode(await icloud.read().document).pending
    #expect(pending?.map(\.message.uid) == [4])
  }

  // A Microsoft account offers its folders as destinations only once its grant takes imported
  // mail. An iCloud message then imports into an Outlook folder, and Undo trashes that copy.
  @Test(.hangLimit) func icloudMessageImportsIntoOutlookOnlyWithTheGrant()
    async throws
  {
    let account = UUID().uuidString
    let (server, _, source) = try await icloudSource(account: account)
    let outlook = try Outlook(
      scope: MailboxScope(
        account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
        generation: "1"))
    defer { Task { await outlook.close() } }
    let target = MailboxWorker(mailbox: outlook, profile: "personal")
    try await target.refresh()
    #expect(await target.copyFolders().isEmpty)
    await outlook.grantImport()
    let work = try #require(await target.copyFolders().first { $0.name == "Work" })

    let (inbox, row) = try await firstRow(source)
    let id = try await source.transfer(row, in: inbox, to: target, folder: work.id)
    try await source.reconnect()
    #expect(await outlook.imports == 1)
    #expect(await server.moved == ["3 INBOX -> Bin"])
    // A retry of a finished move finds nothing more to do.
    try await source.reconnect()
    #expect(await outlook.imports == 1)

    try await source.undoTransfer(id)
    try await source.reconnect()
    #expect(await server.moved == ["3 INBOX -> Bin", "4 Bin -> INBOX"])
    let pending = try #require(try await target.read().1.pending)
    #expect(pending.map(\.action.kind) == [.trash])
    try await target.reconnect()
    #expect(try await target.read().1.pending?.isEmpty != false)
  }

  // The import lands but its reply is lost, and the app restarts. The folder's one message with the
  // Message-ID that the mark did not hold is the copy, so nothing is imported again.
  @Test(.hangLimit) func interruptedOutlookImportResumesWithoutAnotherImport()
    async throws
  {
    let account = UUID().uuidString
    let (server, icloud, source) = try await icloudSource(account: account)
    let outlook = try Outlook(
      scope: MailboxScope(
        account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
        generation: "1"))
    defer { Task { await outlook.close() } }
    let target = MailboxWorker(mailbox: outlook, profile: "personal")
    try await target.refresh()
    await outlook.grantImport()
    await outlook.loseImport()
    let (inbox, row) = try await firstRow(source)
    let id = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
    try await source.reconnect()
    #expect(await outlook.imports == 1)
    #expect(await server.moved.isEmpty)

    let restarted = MailboxWorker(mailbox: icloud, profile: "personal")
    try await restarted.reconnect()
    #expect(await outlook.imports == 1)
    #expect(await server.moved == ["3 INBOX -> Bin"])
    #expect(try await restarted.permitsTransferUndo(id))
  }

  // As above, but a Mail Rule of another device archives the copy before this one finds it. Another
  // move can have made that copy too, so the person decides.
  @Test(.hangLimit) func anOutlookImportThatARuleMovedStopsTheMove() async throws {
    let (gmail, source, _, _) = try await connections()
    let outlook = try Outlook(
      scope: MailboxScope(
        account: source.scope.account.id, connection: .init(stringLiteral: UUID().uuidString),
        epoch: "1", generation: "1"))
    defer { Task { await outlook.close() } }
    let target = MailboxWorker(mailbox: outlook, profile: "personal")
    try await target.refresh()
    await outlook.grantImport()
    await outlook.loseImport()
    let (inbox, row) = try await firstRow(source)
    _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
    try await source.reconnect()
    #expect(await gmail.state("1").contains("INBOX"))
    let graph = try #require(await target.graph)
    let copy = try #require(try await graph.copies("trip@example.org", in: nil)?.first)
    _ = try await outlook.graph(.move(message: copy, folder: "archive"))
    #expect(try await graph.copies("trip@example.org", in: "INBOX") == [])
    try await source.reconnect()
    #expect(await outlook.imports == 1)
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(try await source.read().1.transfers?.first?.isBlocked == true)
  }

  // Outlook's Inbox already held the message, and a Mail Rule moves that one to the folder before the
  // move makes its copy.
  @Test(.hangLimit) func aMessageThatARuleMovedToTheOutlookFolderIsNotTakenForTheCopy() async throws
  {
    let outlook = try Outlook()
    defer { Task { await outlook.close() } }
    let target = MailboxWorker(mailbox: outlook, profile: "personal")
    try await target.refresh()
    await outlook.grantImport()
    let graph = try #require(await target.graph)
    let message = Data(
      "From: pat@example.org\r\nMessage-ID: <trip@example.org>\r\n\r\nTrip\r\n".utf8)
    let held = try #require(try await graph.importCopy(message, into: "INBOX"))
    let mark = try await target.copyMark("archive", messageID: "trip@example.org")
    _ = try await outlook.graph(.move(message: held, folder: "archive"))
    #expect(try await graph.copies("trip@example.org", in: "archive") == [held])
    #expect(
      try await target.findCopy("archive", messageID: "trip@example.org", mark: mark) == nil)
    // An older app's mark does not tell that the Inbox held it.
    let older = try JSONDecoder().decode(Transfer.Mark.self, from: Data(#"{"held":[]}"#.utf8))
    await #expect(throws: (any Error).self) {
      try await target.findCopy("archive", messageID: "trip@example.org", mark: older)
    }
    let copy = try #require(try await graph.importCopy(message, into: "archive"))
    #expect(
      try await target.findCopy("archive", messageID: "trip@example.org", mark: mark)
        == .graph(copy))
  }

  // An older app's mark names only the copies in the Inbox. One elsewhere can be this move's or one
  // that Outlook already held, so it is neither taken for this move's nor copied again.
  @Test(.hangLimit) func anOlderMarkNeverClaimsACopyElsewhere() async throws {
    let (_, source, _, _) = try await connections()
    let outlook = try Outlook(
      scope: MailboxScope(
        account: source.scope.account.id, connection: .init(stringLiteral: UUID().uuidString),
        epoch: "1", generation: "1"))
    defer { Task { await outlook.close() } }
    let target = MailboxWorker(mailbox: outlook, profile: "personal")
    try await target.refresh()
    await outlook.grantImport()
    let (inbox, row) = try await firstRow(source)
    _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
    try await source.reconnect()
    let graph = try #require(await target.graph)
    let copy = try #require(try await graph.copies("trip@example.org", in: nil)?.first)
    _ = try await outlook.graph(.move(message: copy, folder: "archive"))
    let older = try JSONDecoder().decode(Transfer.Mark.self, from: Data(#"{"held":[]}"#.utf8))
    await #expect(throws: (any Error).self) {
      try await target.findCopy("INBOX", messageID: "trip@example.org", mark: older)
    }
    // Another move's copy in the Inbox does not stand for the one that a rule filed.
    let other = Data("From: pat@example.org\r\nMessage-ID: <trip@example.org>\r\n\r\nTrip\r\n".utf8)
    let second = try #require(try await graph.importCopy(other, into: "INBOX"))
    #expect(try await graph.copies("trip@example.org", in: "INBOX") == [second])
    await #expect(throws: (any Error).self) {
      try await target.findCopy("INBOX", messageID: "trip@example.org", mark: older)
    }
    #expect(
      try await target.findCopy(
        "INBOX", messageID: "trip@example.org", mark: .init(held: [copy])) == .graph(second))
    let mark = try await target.copyMark("INBOX", messageID: "trip@example.org")
    #expect(Set(mark.held ?? []) == [copy, second])
    #expect(
      try await target.findCopy("INBOX", messageID: "trip@example.org", mark: mark) == nil)
  }

  // A Gmail message imports into an Outlook folder whose account holds the grant.
  @Test(.hangLimit) func gmailMessageImportsIntoOutlook() async throws {
    let (gmail, source, _, _) = try await connections()
    let outlook = try Outlook(
      scope: MailboxScope(
        account: source.scope.account.id, connection: .init(stringLiteral: UUID().uuidString),
        epoch: "1", generation: "1"))
    defer { Task { await outlook.close() } }
    let target = MailboxWorker(mailbox: outlook, profile: "personal")
    try await target.refresh()
    await outlook.grantImport()
    let (inbox, row) = try await firstRow(source)
    _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
    try await source.reconnect()
    #expect(await outlook.imports == 1)
    #expect(await gmail.state("1").contains("TRASH"))
  }

  // An Outlook message's APPEND lands but its reply is lost. The next attempt reads the Microsoft
  // source again, finds the copy and moves the Outlook message to Deleted Items once.
  @Test(.hangLimit) func interruptedCopyFromOutlookResumes() async throws {
    let account = UUID().uuidString
    let outlook = try Outlook(
      scope: MailboxScope(
        account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
        generation: "1"))
    defer { Task { await outlook.close() } }
    let source = MailboxWorker(mailbox: outlook, profile: "personal")
    try await source.refresh()
    let icloud = IMAPFixture(account: account)
    await icloud.allowMoves()
    await icloud.loseAppend()
    let target = MailboxWorker(mailbox: icloud, profile: "personal")
    try await target.refresh()
    let (inbox, row) = try await firstRow(source)
    await outlook.supplyRaw(row.message.id, original)
    _ = try await source.transfer(row, in: inbox, to: target, folder: "Saved")
    try await source.reconnect()
    #expect(try await source.read().1.transfers?.first?.mark != nil)
    try await source.reconnect()
    #expect(await icloud.appended.count == 1)
    #expect(try await source.read().1.transfers?.isEmpty == true)
    #expect(try await !source.read().1.projected.contains { $0.id == row.message.id })
    #expect(await outlook.writes == 1)
  }

  // A Microsoft message moves into a Gmail label, and Gmail's copy keeps it unread.
  @Test(.hangLimit) func outlookMessageImportsIntoGmail() async throws {
    let account = UUID().uuidString
    let outlook = try Outlook(
      scope: MailboxScope(
        account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
        generation: "1"))
    defer { Task { await outlook.close() } }
    let source = MailboxWorker(mailbox: outlook, profile: "personal")
    try await source.refresh()
    let (gmail, target) = try await gmailDestination(account: account)
    let inbox = try await source.open(profile: "personal")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first { $0.message.unread })
    await outlook.supplyRaw(row.message.id, original)
    _ = try await source.transfer(row, in: inbox, to: target, folder: "Label_2")
    try await source.reconnect()
    #expect(await gmail.imported["900"]?.labels == ["Label_2", "UNREAD"])
    #expect(try await !source.read().1.projected.contains { $0.id == row.message.id })
  }

  // Microsoft's lists do not tell that a message has two senders, and Gmail does. The reply to the
  // import was lost.
  @Test(.hangLimit) func aMailRuleLeavesAnOutlookImportFromSeveralSenders() async throws {
    let account = UUID().uuidString
    let outlook = try Outlook(
      scope: MailboxScope(
        account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
        generation: "1"))
    defer { Task { await outlook.close() } }
    let source = MailboxWorker(mailbox: outlook, profile: "personal")
    try await source.refresh()
    let gmail = Gmail(count: 1, account: account)
    let (inbox, row) = try await firstRow(source)
    let message = row.message
    #expect(message.severalSenders == nil)
    var rule = MailRule()
    rule.name = "All"
    rule.conditions = [.init(field: .subject, value: message.subject)]
    rule.actions = [.archive]
    let rules = [rule]
    // Just before the time that the fixture gives an import.
    let target = MailboxWorker(
      mailbox: gmail, profile: "personal", rules: { rules }, now: { 1_797_242_400_000 })
    try await target.refresh(allowBackfill: { false })
    let headers = [
      "Message-ID: <s@example.org>", "From: \(message.address), sam@example.org",
      "Subject: \(message.subject)",
    ]
    await outlook.supplyRaw(
      message.id, Data((headers.joined(separator: "\r\n") + "\r\n\r\nHi").utf8))
    await gmail.loseImport()
    _ = try await source.transfer(row, in: inbox, to: target, folder: "INBOX")
    try await source.reconnect()
    #expect(await gmail.imported.count == 1)
    try await target.refresh(allowBackfill: { false })
    try await target.reconnect()
    #expect(await gmail.state("900").contains("INBOX"))
    // New mail still meets the rule.
    await gmail.deliver("950", from: "new@example.org", subject: message.subject)
    try await target.refresh(allowBackfill: { false })
    try await target.reconnect()
    #expect(await !gmail.state("950").contains("INBOX"))
  }
#endif

// Another window reads the message and marks it unread while its move waits. The move then fails,
// and the message that returns is not read again.
@Test(.hangLimit) @MainActor func aFailedMoveKeepsAnotherWindowsMarkAsUnread() async throws {
  let (gmail, source, _, target) = try await connections()
  let (inbox, row) = try await firstRow(source)
  let presence = AppPresence(active: false)
  let model = InboxModel(
    workers: [source],
    readOnOpen: ReadOnOpen(presence: presence, delay: .milliseconds(1)) { _ in .afterTwoSeconds },
    peers: [source, target])
  let observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.count == 1 }
  let id = try #require(model.snapshot?.rows.first).id
  model.select(id)
  let write = Gate()
  defer { write.open() }
  await gmail.duringWrite { try? await write.hold() }
  await gmail.failWrites(5)
  try await source.organize(.star, row, in: inbox)
  let sending = Task { try await source.reconnect() }
  await write.entered()
  try await waitUntil { model.body != nil && model.snapshot?.pending == 1 }
  let saved = try #require(await model.moveTargets(for: id).first { $0.folder == "Saved" })
  model.move(id, to: saved)
  #expect(model.selection == nil)
  // This window need not see the message read in between.
  try await source.organize(.read, row, in: inbox)
  try await source.organize(.unread, row, in: inbox)
  try await waitUntil { model.snapshot?.pending == 3 }
  write.open()
  await #expect(throws: MailboxFailure.unavailable) { try await sending.value }
  try await waitUntil { !model.saving && model.selection == id && model.body != nil }
  #expect(model.actionFailed)
  presence.update(true)
  // The fixed sleep only shows that no read follows.
  try await Task.sleep(for: .milliseconds(200))
  #expect(model.selected?.message.unread == true)
  await source.close(inbox)
}

#if os(macOS)
  // The picker's folders are withdrawn with the row's other commands, and return with them. The
  // open message is older than the listed Inbox. A search would close it with its unreadable
  // mailbox.
  @Test(.hangLimit) @MainActor func aWithdrawnRowOffersNoOtherConnection() async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 310, account: account)
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    let source = await gmail.worker()
    try await source.refresh()
    let target = MailboxWorker(mailbox: IMAPFixture(account: account), profile: "personal")
    try await target.refresh()
    let mac = try #require(
      MacInbox(
        profile: "personal",
        connections: [
          InboxConnection(address: "pat@gmail.com", worker: source) {},
          InboxConnection(address: "pat@icloud.com", worker: target) {},
        ]))
    let observing = Task { await mac.observe() }
    defer { observing.cancel() }
    let model = mac.model
    try await waitUntil { model.snapshot?.rows.isEmpty == false }
    #expect(await model.reveal("1", thread: false, in: source.scope, since: model.selections))
    let id = try #require(mac.selectedID)
    #expect(model.snapshot?.rows.contains { $0.id == id } == false)
    await mac.loadMoveTargets(for: id)
    #expect(!mac.moveTargets(for: id).isEmpty)
    let inbox = try await source.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let other = try #require(await updates.next()?.rows.first { $0.message.id == "310" })
    await gmail.duringCommit { [gmail] in await gmail.failReads(true) }
    try await source.organize(.star, other, in: inbox)
    try await waitUntil { model.selected?.found == true }
    #expect(mac.moveTargets(for: id).isEmpty)
    await gmail.failReads(false)
    await model.window?.settleActions(in: source.scope)
    try await waitUntil { model.selected?.found == false }
    #expect(!mac.moveTargets(for: id).isEmpty)
    await source.close(inbox)
  }

  // Another device can archive the open message, which its own labels still take.
  @Test(.hangLimit) @MainActor func archivedMailOffersNoOtherConnection() async throws {
    let (gmail, source, _, target) = try await connections()
    let mac = try #require(
      MacInbox(
        profile: "personal",
        connections: [
          InboxConnection(address: "pat@gmail.com", worker: source) {},
          InboxConnection(address: "pat@icloud.com", worker: target) {},
        ]))
    mac.go(.unified(.all))
    let observing = Task { await mac.observe() }
    defer { observing.cancel() }
    let model = mac.model
    func row() -> MailboxProjection.Row? {
      model.snapshot?.rows.first { $0.id.thread.scope == source.scope }
    }
    try await waitUntil { row() != nil }
    let id = try #require(row()).id
    model.select(id)
    await mac.loadMoveTargets(for: id)
    #expect(!mac.moveTargets(for: id).isEmpty)
    await gmail.change(["1"], to: ["UNREAD"], event: "labelsRemoved")
    try await source.refresh()
    try await waitUntil { model.selected?.message.labels.contains("INBOX") == false }
    #expect(mac.selectedID == id && mac.allows(.moveTo))
    #expect(mac.moveTargets(for: id).isEmpty)
  }
#endif

// The move copies the message only once its own change is sent.
@Test(.hangLimit) @MainActor func moveWaitsForTheMessagesOwnChange() async throws {
  let (gmail, source, icloud, target) = try await connections()
  let model = InboxModel(workers: [source], peers: [source, target])
  let observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.count == 1 }
  let id = try #require(model.snapshot?.rows.first).id
  let write = Gate()
  defer { write.open() }
  await gmail.duringWrite { try? await write.hold() }
  model.change(.toggleRead, id)
  await write.entered()
  try await waitUntil { !model.saving && model.snapshot?.pending == 1 }
  let saved = try #require(await model.moveTargets(for: id).first { $0.folder == "Saved" })
  model.move(id, to: saved)
  // The fixed sleep only shows that the move keeps waiting.
  try await Task.sleep(for: .milliseconds(200))
  #expect(model.snapshot?.rows.isEmpty == true && model.saving && !model.actionFailed)
  write.open()
  try await waitUntil {
    await gmail.state("1").contains("TRASH") && !model.saving && model.snapshot?.pending == 0
      && model.canUndo
  }
  #expect(!model.actionFailed && model.snapshot?.rows.isEmpty == true)
  let copy = try #require(await icloud.appended.first)
  #expect(await icloud.appended.count == 1 && copy.flags == [.seen])
}

// A search closes one list before it opens the next, so for a moment no list hears a refusal.
@Test(.hangLimit) @MainActor func moveRefusedBetweenTwoListsIsReported() async throws {
  let (gmail, source, icloud, target) = try await connections()
  await gmail.supplyRaw("1", Data("From: pat@example.org\r\n\r\nbody\r\n".utf8))
  let model = InboxModel(workers: [source], peers: [source, target])
  let observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.count == 1 }
  let id = try #require(model.snapshot?.rows.first).id
  let saved = try #require(await model.moveTargets(for: id).first { $0.folder == "Saved" })
  let save = Gate()
  defer { save.open() }
  await gmail.duringCommit { try? await save.hold() }
  model.move(id, to: saved)
  await save.entered()
  observing.cancel()
  await observing.value
  save.open()
  try await waitUntil { model.actionFailed }
  #expect(await icloud.appended.isEmpty)
  #expect(await gmail.state("1").contains("INBOX"))
}

// The copy exists by then, so the message stays in both mailboxes and nothing may still say Moved.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func refusedSourceTrashEndsTheMovesConfirmation(imapSource: Bool) async throws {
  let source: MailboxWorker, target: MailboxWorker
  let copies: () async -> Int
  if imapSource {
    let account = UUID().uuidString
    let server: IMAPFixture, gmail: Gmail
    (server, _, source) = try await icloudSource(account: account)
    (gmail, target) = try await gmailDestination(account: account)
    await server.refuseMoves()
    copies = { await gmail.imported.count }
  } else {
    let gmail: Gmail, icloud: IMAPFixture
    (gmail, source, icloud, target) = try await connections()
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    copies = { await icloud.appended.count }
  }
  let model = InboxModel(workers: [source], peers: [source, target])
  let observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.count == 1 }
  let id = try #require(model.snapshot?.rows.first).id
  model.move(id, to: try #require(await model.moveTargets(for: id).last))
  try await waitUntil { model.actionFailed && !model.saving }
  #expect(!model.confirmsChange)
  try await waitUntil { model.snapshot?.row(id) != nil }
  #expect(await copies() == 1)
}

enum Unsent: CaseIterable { case unavailable, otherMessage, overtaken }

// Each attempt counts towards the change's limit, so a move that cannot send it tries only once,
// also when Gmail answers for another message or a commit overtakes the read of what is unsent.
@Test(.hangLimit, arguments: Unsent.allCases) @MainActor
func moveTriesTheMessagesOwnChangeOnce(failure: Unsent) async throws {
  let (gmail, source, icloud, target) = try await connections()
  let model = InboxModel(workers: [source], peers: [source, target])
  let observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.count == 1 }
  let id = try #require(model.snapshot?.rows.first).id
  await gmail.failWrites(failure == .otherMessage ? 1 : 5)
  model.change(.toggleRead, id)
  try await waitUntil { await gmail.requests == 1 && !model.saving }
  if failure == .otherMessage {
    let body = #"{"id":"1","threadId":"other","labelIds":[]}"#
    await gmail.failWrite(GmailReply(status: 200, body: body))
  } else if failure == .overtaken {
    let (inbox, row) = try await firstRow(source)
    await gmail.duringWrite { [gmail] in
      await gmail.duringRead {
        do { try await source.organize(.star, row, in: inbox) } catch { Issue.record(error) }
      }
    }
  }
  let saved = try #require(await model.moveTargets(for: id).first { $0.folder == "Saved" })
  model.move(id, to: saved)
  #expect(model.saving)
  try await waitUntil { !model.saving }
  #expect(model.actionFailed && model.snapshot?.rows.count == 1)
  #expect(await gmail.requests == 2)
  #expect(await icloud.appended.isEmpty)
}

// Another commit can overtake the read that looks for the message's own change.
@Test(.hangLimit) @MainActor func moveSurvivesACommitWhileItReadsTheQueue() async throws {
  let (gmail, source, icloud, target) = try await connections()
  let (inbox, row) = try await firstRow(source)
  let model = InboxModel(workers: [source], peers: [source, target])
  let observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.count == 1 }
  let id = try #require(model.snapshot?.rows.first).id
  let saved = try #require(await model.moveTargets(for: id).first { $0.folder == "Saved" })
  await gmail.duringRead {
    do { try await source.organize(.star, row, in: inbox) } catch { Issue.record(error) }
  }
  model.move(id, to: saved)
  try await waitUntil {
    await gmail.state("1").contains("TRASH") && !model.saving && model.snapshot?.pending == 0
      && model.canUndo
  }
  #expect(!model.actionFailed && model.snapshot?.rows.isEmpty == true)
  #expect(await gmail.state("1").contains("STARRED"))
  #expect(await icloud.appended.count == 1)
}

#if os(macOS)
  @Test(.hangLimit, arguments: [true, false]) @MainActor
  func recoveryFromAnotherMailboxHandlesRefusalAndRevocation(revoked: Bool) async throws {
    let (gmail, source, _, target) = try await connections()
    let (inbox, row) = try await firstRow(source)
    try await source.organize(.archive, row, in: inbox)
    await gmail.failWrites(5)
    for _ in 0..<5 {
      await #expect(throws: MailboxFailure.unavailable) { try await source.reconnect() }
    }
    let list = InboxModel(workers: [source])
    let other = try #require(
      MacInbox(
        profile: "personal",
        connections: [
          InboxConnection(address: "pat@example.org", worker: source) {},
          InboxConnection(address: "pat@icloud.com", worker: target) {},
        ]))
    other.choose(target.scope)
    let first = Task { await list.observe(profile: "personal") }
    let second = Task { await other.observe() }
    defer { first.cancel(); second.cancel() }
    try await waitUntil { list.snapshot != nil && !other.model.blockedChanges.isEmpty }
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    defer { release.finish() }
    if revoked {
      await gmail.failRequests(.deviceRevoked)
    } else {
      await gmail.failWrite(.init(status: 400, body: ""))
      await gmail.duringWrite { for await _ in gate { break } }
    }
    other.model.recover(try #require(other.model.blockedChanges.first), .retry)
    if revoked {
      try await waitUntil { list.snapshot == nil && other.model.snapshot == nil }
      #expect(await gmail.requests == 5)
    } else {
      try await waitUntil { other.model.blockedChanges.first?.recovery == .retry }
      other.search("is:unread")
      second.cancel()
      let replacement = Task { await other.observe() }
      defer { replacement.cancel() }
      try await waitUntil { other.model.blockedChanges.first?.recovery == .retry }
      release.finish()
      try await waitUntil { other.model.blockedChanges.isEmpty && other.model.otherFailure }
      try await waitUntil { list.snapshot?.rows.first?.message.id == row.message.id }
      #expect(await gmail.requests == 6)
    }
  }

  // Two windows share the stop and its recovery. The folder window lists the other
  // mailbox, so a change here must not leak the source's rows into that window.
  @Test(.hangLimit) @MainActor
  func recoveringOneOfSeveralChangesKeepsTheOthers() async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 2, account: account)
    let worker = await gmail.worker()
    try await worker.refresh()
    let server = IMAPFixture(account: account)
    await server.allowMoves()
    let peer = MailboxWorker(mailbox: server, profile: "personal")
    try await peer.refresh()
    let (inbox, first) = try await firstRow(worker)
    var updates = inbox.snapshots.makeAsyncIterator()
    try await worker.organize(.archive, first, in: inbox)
    let second = try #require(await updates.next()?.rows.first)
    await gmail.supplyRaw(second.message.id, original)
    await server.loseAppend()
    let transfer = try await worker.transfer(second, in: inbox, to: peer, folder: "Saved")
    await gmail.failWrites(6)
    for index in 0..<5 {
      if index == 1 { await server.resetArchive() }
      await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    }

    let all = InboxModel(workers: [worker, peer])
    // A folder-scoped Saved Search supplies all workers, then narrows its view.
    let other = InboxModel(workers: [worker, peer], peers: [worker, peer])
    let firstWindow = Task { await all.observe(profile: "personal") }
    defer { firstWindow.cancel() }
    try await waitUntil { all.blockedChanges.count == 2 }
    // The Saved Search can open its listed folder while the other store is locked.
    await gmail.lock(true)
    let secondWindow = Task {
      await other.observe(
        profile: "personal", view: .folder(connection: peer.scope.connection.id, name: "INBOX"),
        query: "is:unread", observeRecovery: true)
    }
    defer { secondWindow.cancel() }
    try await waitUntil { other.actionFailed }
    #expect(other.blockedChanges.isEmpty)
    await gmail.lock(false)
    await other.synchronize([InboxConnection(address: "", worker: peer) {}])
    try await waitUntil { other.blockedChanges.count == 2 }
    #expect(!other.otherFailure)
    let archive = try #require(all.blockedChanges.first { $0.operation == .archive })
    let move = try #require(other.blockedChanges.first { $0.token == transfer })
    #expect(archive.subject == first.message.subject)
    #expect(archive.scope == worker.scope && move.scope == worker.scope)
    let gate = Gate()
    defer { gate.open() }
    await gmail.duringWrite { try? await gate.hold() }
    let retry = Task { try await worker.recover(archive.token, .retry) }
    await gate.entered()
    try await waitUntil { other.blockedChanges.first?.recovery == .retry }
    #expect(!other.canRecover(archive) && other.canRecover(move))
    other.recover(archive, .discard)
    // Completing Retry while storage is locked must leave the failed read visible to Refresh.
    await gmail.lock(true)
    _ = await worker.savedInbox()
    try await waitUntil {
      other.otherFailure && other.blockedChanges.isEmpty && all.blockedChanges.isEmpty
    }
    gate.open()
    await #expect(throws: MailboxFailure.unavailable) { try await retry.value }
    try #require(await updates.next()?.coverage.failure == .locked)
    // Another refresh before unlock has no evidence that the failed change settled.
    #expect(await worker.savedInbox().coverage.failure == .locked)
    await gmail.lock(false)
    await other.synchronize([InboxConnection(address: "", worker: peer) {}])
    try await waitUntil { all.blockedChanges.count == 2 && other.blockedChanges.count == 2 }
    #expect(!other.otherFailure)
    #expect(all.blockedChanges.first?.failed == true)
    #expect(await gmail.requests == 6)
    other.recover(move, .discard)
    try await waitUntil { all.blockedChanges.count == 1 }
    #expect(all.blockedChanges.first?.token == archive.token)
    #expect(all.snapshot?.rows.contains { $0.message.id == second.message.id } == true)
    #expect(await server.appended.count == 1)
    #expect(other.snapshot?.rows.allSatisfy { $0.id.thread.scope == peer.scope } == true)
    let failed = try #require(all.blockedChanges.first)
    #expect(all.canRecover(failed))
    all.recover(failed, .discard)
    try await waitUntil { all.blockedChanges.isEmpty && other.blockedChanges.isEmpty }
    #expect(all.snapshot?.rows.contains { $0.message.id == first.message.id } == true)
  }
#endif
