import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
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
private func connections() async throws -> (
  gmail: Gmail, source: MailboxWorker, icloud: IMAPFixture, target: MailboxWorker
) {
  let account = UUID().uuidString
  let gmail = Gmail(count: 1, account: account)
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

@Test func gmailMessageMovesIntoICloudByteForByteAndUndoes() async throws {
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

  #expect(await source.permitsTransferUndo(id))
  try await source.undoTransfer(id)
  try await source.reconnect()
  let restored = await gmail.state("1")
  #expect(restored.contains("INBOX") && !restored.contains("TRASH"))
  let pending = try IMAPState.decode(await icloud.read().document).pending
  #expect(pending?.map(\.message.uid) == [4] && pending?.first?.action.kind == .trash)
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
  #expect(!(await source.permitsTransferUndo(id)))

  let restarted = await gmail.worker()
  try await restarted.reconnect()
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("TRASH"))
  #expect(await restarted.permitsTransferUndo(id))
  try await restarted.undoTransfer(id)
  let pending = try IMAPState.decode(await icloud.read().document).pending
  #expect(pending?.map(\.message.uid) == [4])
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
  #expect(try await window.undo().changed == 1)
  #expect(await icloud.moved == ["4 Saved -> Bin"])
}

// The iPhone and iPad Inbox of one connection offers the Profile's other connections' folders, and
// Undo returns a message moved into one of them.
@Test(.timeLimit(.minutes(1))) @MainActor
func mobileInboxMovesIntoAnotherConnectionAndUndoes() async throws {
  let (gmail, source, icloud, target) = try await connections()
  // Another Profile's mailbox of the same account is never a destination.
  let other = IMAPFixture(profile: "work", account: source.scope.account.id, connection: "work")
  await other.allowMoves()
  let work = MailboxWorker(mailbox: other, profile: "work")
  try await work.refresh()
  let scene = MobileScene(
    connections: [
      InboxConnection(address: "pat@gmail.com", worker: source) {},
      InboxConnection(address: "pat@icloud.com", worker: target) {},
      InboxConnection(address: "pat@work.example", worker: work) {},
    ],
    drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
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
  inbox.restore()
  try await waitUntil { await icloud.moved == ["4 Saved -> Bin"] }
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
  #expect(await source.savedInbox().coverage.blockedMove)
  #expect(await icloud.appended.count == 1)
  #expect(await gmail.state("1").contains("INBOX"))
  try await source.recover(id, .discard)
  #expect(await !source.savedInbox().coverage.blockedMove)
  #expect(try await source.read().1.transfers?.isEmpty == true)
  #expect(try await source.read().1.projected.contains { $0.id == "1" })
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
  try await source.recover(id, .discard)
  #expect(try await source.read().1.projected.contains { $0.id == "1" })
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
