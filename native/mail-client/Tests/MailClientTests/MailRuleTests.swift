import Foundation
import MailDomain
import MailScenarios
import Synchronization
import Testing

@testable import MailEngine

private func rule(
  _ name: String, from: String = "@alza.cz", _ actions: MailRule.Action...
) -> MailRule {
  var rule = MailRule()
  rule.name = name
  rule.conditions = [.init(value: from)]
  rule.actions = actions
  return rule
}

/// The rules a worker reads, which a test can edit or make unreadable.
private final class Rules: Sendable {
  let current: Mutex<[MailRule]?>
  let announced = Mutex([String]())
  let reads = Mutex(0)
  init(_ rules: [MailRule]?) { current = Mutex(rules) }

  /// The clock is just before the mail that `Gmail` delivers.
  func worker(
    _ mailbox: some MailboxStore, profile: String = "personal",
    now: Date = Date(timeIntervalSince1970: 1_797_242_400)
  ) -> MailboxWorker {
    MailboxWorker(
      mailbox: mailbox, profile: profile,
      arrived: { rows in self.announced.withLock { $0 += rows.map(\.subject) } },
      rules: {
        self.reads.withLock { $0 += 1 }
        guard let rules = self.current.withLock({ $0 }) else { throw SyncFailure.rejected }
        return rules
      }, now: { Int64(now.timeIntervalSince1970 * 1000) })
  }
}

// The Mac can quit between any two steps, and a lost commit reply looks like a failed commit.
@Test(arguments: [false, true]) func aRuleHandlesAnArrivalOnceAcrossARelaunch(saved: Bool)
  async throws
{
  let gmail = Gmail(count: 2)
  let rules = Rules([rule("Receipts", .move(to: "Work"), .read)])
  let first = rules.worker(gmail)
  try await first.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "Alza <info@alza.cz>", subject: "Receipt")
  await gmail.deliver("11", from: "alza.cz <pat@example.org>", subject: "Lunch")
  if saved { await gmail.loseCommitReply() } else { await gmail.failCommit() }
  _ = try? await first.refresh(allowBackfill: { false })
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !snapshot(inbox).rows.contains { $0.message.id == "10" })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["Label_2"])
  #expect(await gmail.state("11") == ["INBOX", "UNREAD"])
  let effects = await gmail.effects
  #expect(effects == 2)
  // The person moves it back, unread. The rule does not take it again.
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == effects)
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(!rules.announced.withLock { $0 }.contains("Receipt"))
}

// Another device marked the message as read before the Mac saw it, and then the person marked it as
// unread.
@Test func aRuleLeavesMailThatThePersonMarkedAsUnread() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .read)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.change(["10"], to: ["INBOX"], event: "labelsRemoved")
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// The Mac quits after the first listing of the Inbox is saved. Mail that comes before the next launch
// is new, and mail that the listing found is not.
@Test(arguments: [false, true])
func aRuleTakesMailThatCameAfterAnInterruptedFirstListing(offline: Bool) async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  // The next launch is a minute or a day later.
  let worker = rules.worker(
    gmail, now: Date(timeIntervalSince1970: offline ? 1_797_242_460 : 1_797_328_800))
  if offline {
    // The rules cannot be read yet, and the next page of the history has no arrival.
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    let saved = rules.current.withLock { current in
      defer { current = nil }
      return current
    }
    try await worker.refresh(allowBackfill: { false })
    rules.current.withLock { $0 = saved }
  }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The app that was interrupted is one from before Mail Rules.
@Test func aRuleTakesMailThatCameAfterAnOlderAppsInterruptedFirstListing() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await MailboxWorker(mailbox: gmail, profile: "personal").refresh(allowBackfill: { false })
  }
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The person restored an old message before the first refresh, so the Inbox has mail but was never listed.
@Test func rulesLeaveMailFromBeforeTheFirstRefreshAfterARestore() async throws {
  let gmail = Gmail(count: 1)
  await gmail.change(["1"], to: ["TRASH"], event: "labelsAdded")
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  let rules = Rules([rule("Receipts", .archive)])
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("TRASH", in: inbox).first)
  try await worker.organize(.restore(from: "TRASH"), row, in: inbox)
  try await worker.reconnect()
  #expect(await gmail.state("1").contains("INBOX"))
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(rules.announced.withLock { $0 }.isEmpty)
}

// What the rules hear of mail that was read or archived elsewhere must not take its saved body, which
// still opens offline.
@Test(arguments: [["INBOX"], ["UNREAD"]]) func mailChangedElsewhereKeepsItsSavedBody(
  labels: [String]
) async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  let revision = try await worker.read().0.revision
  try await gmail.cache("body", id: "1", protectedIDs: [], revision: revision)
  await gmail.change(["1"], to: labels, event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await gmail.body(id: "1", readOnly: true) == "body")
}

// Gmail forgets its history before the next launch, so only a new list shows what came.
@Test func aRuleTakesMailThatCameBeforeTheFirstHistoryExpired() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The full Inbox first leaves out a message that came just before. A newer one then goes, and Gmail
// forgets its history, so the new list shows it.
@Test func aRuleLeavesMailThatTheFirstListingLeftOut() async throws {
  let gmail = Gmail(count: 201)
  await gmail.deliver("1", from: "info@alza.cz", subject: "Receipt")
  let worker = Rules([rule("Receipts", .archive)])
    .worker(gmail, now: Date(timeIntervalSince1970: 1_797_242_650))
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !worker.read().1.messages.contains { $0.id == "1" })
  await gmail.change(["201"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.change(["200"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.deliver("260", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("1").contains("INBOX"))
  #expect(await gmail.state("260") == ["UNREAD"])
}

// Another device archives a message while the Inbox is first listed. The person takes it back, and then
// Gmail forgets its history.
@Test func aRuleLeavesMailThatLeftDuringTheFirstListing() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.beforeHistory { await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved") }
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !worker.read().1.messages.contains { $0.id == "10" })
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The app quits during the first refresh. The person archives a listed message, then takes it back on
// another device, and Gmail forgets its history.
@Test func aRuleLeavesMailThatWasFiledAfterAnInterruptedFirstListing() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "10" })
  try await worker.organize(.archive, row, in: inbox)
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["UNREAD"])
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The app quits during the first refresh, and again during the one that lists the Inbox anew.
@Test func aRuleTakesMailThatCameBeforeTheFirstHistoryExpiredTwice() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  await gmail.beforeCommitReply { await gmail.beforeHistory { await gmail.failCommit() } }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  let worker = rules.worker(gmail)
  #expect(try await worker.read().1.messages.contains { $0.id == "11" })
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// Before the next launch the full Inbox loses a message, so it is listed again before the history names
// the new one.
@Test func aRuleTakesMailThatASecondListingShowsFirst() async throws {
  let gmail = Gmail(count: 201)
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.change(["150"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.deliver("1000", from: "info@alza.cz", subject: "Receipt")
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("1000") == ["UNREAD"])
}

// As above, but the app quits again once that list shows the message. The person moves it to another
// account and takes that back before the history names it.
@Test func aRuleLeavesListedMailWhoseTransferWasUndone() async throws {
  let gmail = Gmail(count: 201)
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.change(["150"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.deliver("1000", from: "info@alza.cz", subject: "Receipt")
  await gmail.beforeCommitReply { await gmail.beforeHistory { await gmail.failCommit() } }
  let worker = rules.worker(gmail)
  await #expect(throws: (any Error).self) {
    try await worker.refresh(allowBackfill: { false })
  }
  #expect(try await worker.read().1.rules?.relisting == nil)
  try await undoTransfer(of: "1000", in: worker)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("1000") == ["INBOX", "UNREAD"])
}

// The app quit before the history of the first listing. That history then names so much new mail that
// the message it also says was filed is older than all of the full Inbox.
@Test func aRuleLeavesMailThatWasFiledAsTheInboxFilled() async throws {
  let gmail = Gmail(count: 5)
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.deliver("1000", from: "info@alza.cz", subject: "Receipt")
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.change(
    (1001..<1201).map(String.init), to: ["INBOX", "UNREAD"], event: "messagesAdded")
  await gmail.change(["1000"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.joinHistory()
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["1000"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  await gmail.change(["1001"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("1000") == ["INBOX", "UNREAD"])
}

// As `aRuleTakesMailThatCameAfterAnInterruptedFirstListing`, but the app quits during that list, and so much mail follows that the full Inbox no longer
// shows the new message when the history names it.
@Test(arguments: [1001, 1000])
func aRuleTakesMailThatNewerMailPushedOutOfAListing(nextReceived: Int) async throws {
  let gmail = Gmail(count: 201)
  await gmail.received("1001", at: nextReceived)
  let rules = Rules([rule("Receipts", .archive)])
  await gmail.beforeHistory { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.change(["150"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.deliver("1000", from: "info@alza.cz", subject: "Receipt")
  await gmail.beforeCommitReply { await gmail.beforeCommitReply { await gmail.failCommit() } }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  let worker = rules.worker(gmail)
  #expect(try await worker.read().1.messages.contains { $0.id == "1000" })
  await gmail.change(
    (1001..<1201).map(String.init), to: ["INBOX", "UNREAD"], event: "messagesAdded")
  await gmail.expireToken()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("1000") == ["UNREAD"])
}

// The server names the copy of each message that the person moves into the Inbox.
@Test func rulesRemember500MessagesOfAnIMAPInbox() {
  var run = RuleRun()
  run.handle(["first"])
  for number in 1..<500 { run.handle(["message \(number)", "7.\(number).INBOX"]) }
  run.trim()
  #expect(run.handled.contains("first"))
}

// An app from before Mail Rules saved the Inbox, and then the provider forgot what changed. A move from
// another mailbox can come before the first refresh.
@Test(arguments: [false, true])
func rulesLeaveMailFromBeforeTheUpdate(importing: Bool) async throws {
  let gmail = Gmail(count: 2)
  let now: @Sendable () -> Int64 = { 1_797_242_400_000 }
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await MailboxWorker(mailbox: gmail, profile: "personal", now: now)
    .refresh(allowBackfill: { false })
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  if importing {
    let other = try #require(try await worker.read().1.messages.first { $0.id == "1" })
    try await worker.expectImport(UUID(), of: other, messageID: "other@example.org")
  }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// That full Inbox has no recent mail. It loses a message, so it is listed again before the history
// names the new one.
@Test func aRuleTakesMailThatCameAfterTheUpdate() async throws {
  let gmail = Gmail(count: 201)
  try await MailboxWorker(mailbox: gmail, profile: "personal", now: { 1_797_252_400_000 })
    .refresh(allowBackfill: { false })
  await gmail.change(["150"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.deliver("20000", from: "info@alza.cz", subject: "Receipt")
  let worker = Rules([rule("Receipts", .archive)])
    .worker(gmail, now: Date(timeIntervalSince1970: 1_797_252_400))
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("20000") == ["UNREAD"])
}

/// How a message that an older app saved leaves the Inbox before the rules first run.
private enum Departure: CaseIterable {
  case elsewhere, queued
  /// As `queued`, from a cache that does not say when it was last refreshed.
  case undated
  /// The download of older mail finds it gone before a refresh does.
  case history
  /// As `elsewhere`, after another app saved it there as a draft.
  case draft
  /// The older app moved it, but never read the destination. With `downloaded`, the download of older
  /// mail does before a refresh.
  case moved, downloaded
  /// As `elsewhere`, and the older app saw it leave. With `unnamed`, it did not save its Message-ID.
  case departed, unnamed
  /// It came while the older app last refreshed, and then that app moved it and read the destination.
  case filed
}

extension IMAPState {
  fileprivate mutating func undateInbox() throws {
    let index = try #require(mailboxes.firstIndex { $0.name == "INBOX" })
    let cache = mailboxes[index].cache
    mailboxes[index].cache = .init(
      uidValidity: cache.uidValidity, uidNext: cache.uidNext, messages: cache.messages,
      whole: cache.whole, synchronizedAt: nil)
  }
}

// An app from before Mail Rules saved the Inbox. Then the person moved the message away and back.
@Test(arguments: ["<reply@example.org>", "<new@example.org>"], Departure.allCases)
private func imapRuleLeavesMailFromBeforeTheUpdate(messageID: String, departure: Departure)
  async throws
{
  let store = IMAPFixture()
  await store.allowMoves()
  let refreshed: Int64 = departure == .filed ? 1_000 : 2_000
  let older = MailboxWorker(mailbox: store, profile: "personal", now: { refreshed })
  if departure == .draft { await store.setFlags(["\\Draft"]) }
  try await older.refresh(allowBackfill: { false })
  await store.setFlags([])
  if departure == .queued || departure == .undated {
    let inbox = try await older.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    try await older.organize(.archive, row, in: inbox)
  }
  if departure == .history { try await older.backfillStep() }
  if departure == .departed || departure == .unnamed {
    await store.expungeSource()
    try await older.refresh(allowBackfill: { false })
  }
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  if departure == .undated {
    try state.undateInbox()
  }
  if departure == .unnamed {
    let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
    #expect(state.mailboxes[index].cache.departures?.count == 1)
    state.mailboxes[index].cache.departures?[0].messageID = nil
  }
  if departure == .moved || departure == .downloaded {
    let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
    let message = try #require(state.mailboxes[index].cache.messages.first)
    state.mailboxes[index].cache.messages = []
    state.arrivals = [.init(folder: "Saved", message: message, id: nil)]
  }
  if departure == .filed {
    let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
    state.mailboxes[index].cache.messages = []
  }
  if departure == .history {
    let index = try #require(state.history?.firstIndex { $0.folder == "INBOX" })
    state.history?[index].checking = 0
  }
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  let worker = Rules([rule("Status", from: "pat@example.org", .archive)])
    .worker(store, now: Date(timeIntervalSince1970: 2))
  let inbox = try await worker.open(profile: "personal")
  if departure == .downloaded {
    while try await worker.backfillStep() {}
    #expect(try await worker.read().1.imap?.arrivals?.isEmpty != false)
  }
  if [.queued, .undated, .history].contains(departure) {
    if departure == .history {
      await store.expungeSource()
      try await worker.backfillStep()
    } else {
      try await worker.reconnect()
    }
    #expect(try await worker.read().1.imap?.cache("INBOX")?.messages.isEmpty == true)
  }
  // The first refresh of an undated cache only dates it.
  if departure == .undated {
    await store.expungeSource()
    try await worker.refresh(allowBackfill: { false })
  }
  let new = messageID == "<new@example.org>"
  await store.present(messageID, uid: 90, received: new ? 3_000 : 2_000)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).pending == (new ? 1 : 0))
}

// An imported message can have a date far ahead, and that cache does not say when it was refreshed.
@Test func imapRuleTakesNewMailAfterAMessageFromTheFuture() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  await store.present("<future@example.org>", uid: 3, received: 4_070_908_800_000)
  try await MailboxWorker(mailbox: store, profile: "personal", now: { 2_000 })
    .refresh(allowBackfill: { false })
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  try state.undateInbox()
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  let worker = Rules([rule("Status", from: "pat@example.org", .archive)])
    .worker(store, now: Date(timeIntervalSince1970: 2))
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await store.present("<new@example.org>", uid: 90, received: 3_000)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).pending == 1)
}

// An app from before Mail Rules saw a message leave. Some senders use its Message-ID again.
@Test func imapRuleTakesNewMailWithTheMessageIDOfOldMail() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let older = MailboxWorker(mailbox: store, profile: "personal", now: { 2_000 })
  try await older.refresh(allowBackfill: { false })
  await store.expungeSource()
  try await older.refresh(allowBackfill: { false })
  let worker = Rules([rule("Status", from: "pat@example.org", .archive)])
    .worker(store, now: Date(timeIntervalSince1970: 2))
  let inbox = try await worker.open(profile: "personal")
  await store.present("<reply@example.org>", uid: 90, received: 3_000)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).pending == 1)
}

@Test func rulesRunInOrderAndTheFirstMoveWins() async throws {
  let gmail = Gmail(count: 1)
  var off = rule("Off", .read)
  off.enabled = false
  var elsewhere = rule("Another mailbox", .read)
  elsewhere.mailbox = .init(Gmail(count: 1).scope)
  let rules = Rules([
    off, elsewhere, rule("Missing folder", .move(to: "Gone"), .read),
    rule("Label", .label("Work")), rule("Archive", .archive), rule("Move", .move(to: "Work")),
  ])
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  // A rule that this mailbox cannot complete does none of it, so the message stays unread.
  #expect(Set(await gmail.state("10")) == ["UNREAD", "Label_2"])
  #expect(await gmail.effects == 2)
}

@Test func arrivalsWaitForRulesThatCannotBeRead() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  #expect(rules.announced.withLock { $0 } == ["Receipt"])
  // A worker that has no rules, such as one that only files Sent mail, leaves it waiting.
  try await MailboxWorker(mailbox: gmail, profile: "personal").refresh(allowBackfill: { false })
  rules.current.withLock { $0 = [rule("Receipts", .archive)] }
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["UNREAD"])
  #expect(rules.announced.withLock { $0 } == ["Receipt"])
}

// A rule's queued move is no automatic read, so Mark as Read must still send its own.
@Test func markAsReadDoesNotClaimARulesMove() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules([rule("Receipts", .label("Work"))])
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.claimRead("10", in: inbox) == .none)
}

// A server gives a message that returns to the Inbox another UID, which looks like new mail.
@Test func imapRuleLeavesAMessageThatReturns() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let rules = Rules([])
  let worker = rules.worker(store)
  try await worker.refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let message = try #require(state.messages.first)
  let owner = MailboxOwner(store.scope, profile: "personal")
  func run(_ state: inout InboxState, _ message: InboxMessage) -> [InboxMessage] {
    state.run(
      [rule("Status", from: "pat@example.org", .archive)], on: [message], owner: owner, roles: [],
      choices: [:])
  }
  #expect(run(&state, message).isEmpty)
  #expect(state.imap?.pending?.map(\.action.destination) == ["Saved"])
  var box = try #require(state.imap?.mailboxes.first)
  let old = try #require(box.cache.messages.first)
  let returned = try JSONDecoder().decode(
    IMAPState.Message.self,
    from: Data(
      String(decoding: JSONEncoder().encode(old), as: UTF8.self)
        .replacing("\"uid\":\(old.uid)", with: "\"uid\":90")
        .replacing("\"\(old.id)\"", with: "\"7.90.INBOX\"").utf8))
  #expect(returned.valid && returned.id != old.id)
  box.cache.messages = [returned]
  state.imap?.mailboxes[0] = box
  state.imap?.pending = nil
  // The handled mail is part of the saved document.
  let text = try #require(try state.imap?.encoded(over: nil))
  var reopened = try IMAPState.decode(text).snapshot()
  #expect(run(&reopened, returned.row).map(\.id) == ["7.90.INBOX"])
  #expect(reopened.imap?.pending == nil)
}

// The server lists what the person just moved into the Inbox like new mail, such as a message that
// was delivered to Junk. It never was in the Inbox before, and a refresh can find it there before the
// move is settled.
@Test(arguments: [nil, false, true])
func imapRuleLeavesMailMovedIntoTheInbox(settled: Bool?) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let message = try #require(state.imap?.cache("INBOX")?.messages.first)
  let junk = try JSONDecoder().decode(
    IMAPState.Message.self,
    from: Data(
      String(decoding: JSONEncoder().encode(message), as: UTF8.self)
        .replacing("INBOX", with: "Junk").utf8))
  #expect(junk.valid)
  let owner = MailboxOwner(store.scope, profile: "personal")
  let item = IMAPState.Intent(
    id: UUID().uuidString, action: .init(kind: .restore, destination: "INBOX"), message: junk,
    attempts: 1, owner: owner)
  state.imap?.rules = nil
  if let settled {
    state.imap?.pending = [item]
    if settled {
      state.imap?.finish(
        .init(
          item: item, absent: false,
          moved: .init(uidValidity: message.uidValidity, uid: message.uid)
        ))
    }
  }
  let text = try #require(try state.imap?.encoded(over: nil))
  state = try IMAPState.decode(text).snapshot()
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [message.row], owner: owner, roles: [],
    choices: [:])
  // A rule takes the same message when nobody moved it.
  #expect(state.imap?.pending?.contains { $0.rule != nil } ?? false == (settled == nil))
}

// The Undo of an Archive knows the message by its looks, and a refresh can find the message in the Inbox
// before the Undo is settled.
@Test(arguments: [false, true]) func imapRuleLeavesMailWhoseUndoIsNotSettled(undone: Bool)
  async throws
{
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let message = try #require(state.imap?.cache("INBOX")?.messages.first)
  #expect(message.messageID != nil)
  let owner = MailboxOwner(store.scope, profile: "personal")
  state.imap?.rules = nil
  if undone {
    let archive = UUID()
    try state.imap?.enqueue(.archive, id: archive, message: message, owner: owner)
    let item = try #require(state.imap?.pending?.first)
    let box = state.imap?.mailboxes
    state.imap?.finish(.init(item: item, absent: false, moved: .init(uidValidity: 7, uid: 90)))
    _ = try state.imap?.undo(
      archive, original: message.row, owner: owner, spam: false, notSpam: false)
    #expect(state.imap?.pending?.map(\.action.destination) == ["INBOX"])
    // The Inbox lists it again. Nothing that is seen there names the Undo.
    if let box { state.imap?.mailboxes = box }
    state.imap?.relocations = nil
  }
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [message.row], owner: owner, roles: [],
    choices: [:])
  #expect(state.imap?.pending?.contains { $0.rule != nil } ?? false == !undone)
}

// Without MOVE, each of two devices would leave its own copy.
@Test func imapRuleMovesNothingWithoutMove() async throws {
  let store = IMAPFixture()
  await store.useCopy()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  // The person can archive there, but the editor offers no rule that would never run.
  let coverage = await worker.coverage(state, cacheOnly: false)
  #expect(coverage.canArchive && !coverage.rulesArchive)
  let message = try #require(state.messages.first)
  let rules = [rule("Status", from: "pat@example.org", .archive, .read)]
  let owner = MailboxOwner(store.scope, profile: "personal")
  #expect(state.run(rules, on: [message], owner: owner, roles: [], choices: [:]).count == 1)
  #expect(state.imap?.pending == nil)
}

// The rule marked the message as read, and the person marked it as unread before the archive was sent.
// With `lost`, the Mac first had to find out that its own mark arrived.
@Test(arguments: [false, true])
func imapRuleLeavesMailThatThePersonMarkedAsUnread(lost: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive, .read)], on: [message],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  // How often the Mac still sees the message as read.
  let reads = Mutex<Int?>(nil)
  await store.beforeRequest {
    if case .mark(_, .seen, _) = $0 {
      reads.withLock { $0 = lost ? 1 : 0 }
      guard lost else { return }
      await store.setFlags(["\\Seen"], in: "INBOX", uid: 3)
      throw MailboxFailure.unavailable
    }
    guard case .flags = $0, let left = reads.withLock({ $0 }) else { return }
    if left == 0 { await store.setFlags([], in: "INBOX", uid: 3) }
    reads.withLock { $0 = left - 1 }
  }
  if lost { await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() } }
  try await worker.reconnect()
  #expect(await store.changes == (lost ? [] : ["flag"]))
  let settled = try await worker.read().1
  #expect(settled.imap?.pending?.isEmpty != false)
  #expect(settled.messages.first?.unread == true)
}

// Another device read or moved the message, or it became a Draft, before the rule's first change was
// sent. None of the rule is left, also if that is undone before the next refresh.
@Test(arguments: ["\\Seen", "\\Draft", nil])
func imapRuleStopsAtMailThatChangedFirst(flag: String?) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive, .read)], on: [message],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  let checks = Mutex(0)
  await store.beforeRequest {
    guard case .flags = $0 else { return }
    let first = checks.withLock {
      $0 += 1; return $0 == 1
    }
    if let flag { return await store.setFlags(first ? [flag] : [], in: "INBOX", uid: 3) }
    // Some servers keep the UID of a message that returns.
    if first { await store.expunge(3, in: "INBOX") } else { await store.putBack(3, in: "INBOX") }
  }
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  let settled = try #require(try await worker.read().1.imap)
  #expect(settled.pending?.isEmpty != false)
  let row = settled.cache("INBOX")?.messages.first
  #expect(row?.unread == flag.map { $0 == "\\Draft" })
  #expect((row?.draft == true) == (flag == "\\Draft"))
}

// The message waits for the rules. On this Mac the person marks it as read and then as unread, or
// archives it and takes that back before it is sent. IMAP does not report either.
@Test(arguments: [false, true])
func imapRuleLeavesWaitingMailThatThePersonChanged(moved: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let rules = Rules(nil)
  let worker = rules.worker(store, now: Date(timeIntervalSince1970: 2))
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await store.present("<new@example.org>", uid: 4, received: 3_000)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.read().1.imap?.rules?.waiting.count == 1)
  func row() async throws -> MailboxWorker.Row {
    try #require(try await snapshot(inbox).rows.first { $0.message.id == "7.4.INBOX" })
  }
  if moved {
    try await worker.undo(try await worker.archive(row(), in: inbox), in: inbox)
  } else {
    for action in [GmailAction.read, .unread] {
      try await worker.organize(action, row(), in: inbox)
      try await worker.reconnect()
    }
  }
  let changes = await store.changes
  rules.current.withLock { $0 = [rule("Status", from: "pat@example.org", .archive)] }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await store.changes == changes)
  #expect(try await row().message.unread)
}

// The first Mark as Read never reached the server. The second did, so the rule can take it back.
@Test func imapRuleTakesBackARetriedRead() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive, .read)], on: [message],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  let marks = Mutex([Bool]())
  await store.beforeRequest {
    guard case .mark(_, .seen, let set) = $0 else { return }
    if marks.withLock({
      $0.append(set); return $0.count == 1
    }) {
      throw MailboxFailure.unavailable
    }
  }
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await store.refuseMoves()
  try await worker.reconnect()
  #expect(marks.withLock { $0 } == [true, true, false])
}

// Another app marked the message as deleted, and the server has not removed it yet.
@Test(arguments: [MailRule.Action.archive, .read])
func imapRuleLeavesMailThatIsBeingDeleted(action: MailRule.Action) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  let original = try #require(state.imap?.cache("INBOX")?.messages.first { $0.id == message.id })
  let owner = MailboxOwner(store.scope, profile: "personal")
  let rules = [rule("Status", from: "pat@example.org", action)]
  #expect(state.run(rules, on: [message], owner: owner, roles: [], choices: [:]).isEmpty)
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  await store.setFlags(["\\Deleted"], in: "INBOX", uid: original.uid)
  let before = await store.changes
  try await worker.reconnect()
  #expect(await store.changes == before)
  #expect(await store.moved.isEmpty)
  #expect(try await worker.read().1.imap?.pending?.isEmpty != false)
}

// A move that searches for its copy leaves Sent out, so no rule may file mail there. Nor may one
// discard mail. The server can also give the archive folder a second role.
@Test(arguments: [MailRule.Action.move(to: "Filed"), .archive], ["\\Sent", "\\Trash", "\\Junk"])
func imapRuleLeavesMailWhenItsFolderChangesRole(action: MailRule.Action, role: String)
  async throws
{
  let store = IMAPFixture()
  await store.allowMoves()
  await store.markFiled(as: "\\HasNoChildren")
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  let rules = [rule("Status", from: "pat@example.org", action)]
  let owner = MailboxOwner(store.scope, profile: "personal")
  #expect(state.run(rules, on: [message], owner: owner, roles: [], choices: [:]).isEmpty)
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  await store.markFiled(as: action == .archive ? "\\HasNoChildren" : role)
  await store.markSaved(as: ["\\Archive", role])
  try await worker.reconnect()
  #expect(await store.moved.isEmpty)
  // Once that is known, the rule does not run and the editor does not offer it.
  try await worker.refresh(allowBackfill: { false })
  var known = try await worker.read().1
  known.ruleRun = nil
  #expect(state.ruleRun != nil)
  #expect(known.run(rules, on: [message], owner: owner, roles: [], choices: [:]).count == 1)
  #expect(await !worker.coverage(known, cacheOnly: false).rulesArchive)
}

// A server can mark the Inbox as its archive. Archive then does nothing, and the next rule still runs.
@Test func imapRuleArchivesNothingIntoTheInbox() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  await store.markInbox(as: "\\Archive")
  await store.markSaved(as: ["\\HasNoChildren"])
  await store.markFiled(as: "\\HasNoChildren")
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  var state = try await worker.read().1
  let message = try #require(state.messages.first)
  let rules = [
    rule("Archive", from: "pat@example.org", .archive),
    rule("Status", from: "pat@example.org", .move(to: "Filed")),
  ]
  state.ruleRun = nil
  let owner = MailboxOwner(store.scope, profile: "personal")
  #expect(state.run(rules, on: [message], owner: owner, roles: [], choices: [:]).isEmpty)
  #expect(state.imap?.pending?.map(\.action.destination) == ["Filed"])
  #expect(await !worker.coverage(state, cacheOnly: false).rulesArchive)
}

// The person's own move into the Inbox is queued while the provider already lists the message there.
@Test(arguments: [true, false])
func aRuleLeavesMailThatIsBeingMovedIntoTheInbox(moving: Bool) async throws {
  let gmail = Gmail(count: 1)
  // A worker without rules handles nothing.
  let worker = MailboxWorker(mailbox: gmail, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  var state = try await worker.read().1
  let message = try #require(state.messages.first { $0.id == "10" })
  let owner = MailboxOwner(gmail.scope, profile: "personal")
  let restore = Pending(
    id: UUID(), owner: owner, message: message,
    action: .init(kind: .restore, add: ["INBOX"], remove: ["SPAM"]))
  state.pending = moving ? [restore] : nil
  let new = state.run(
    [rule("Receipts", .archive)], on: [message], owner: owner, roles: [], choices: [:])
  #expect(new.map(\.id) == (moving ? [message.id] : []))
  #expect(state.pending?.contains { $0.rule != nil } == !moving)
}

// The rule's move failed, and the person files the message on another device while it waits to try
// again, or while the labels are read.
@Test(arguments: [true, false]) func aRetriedRuleLeavesMailThatWasFiled(waiting: Bool)
  async throws
{
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .move(to: "Work"))]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let file: @Sendable () async -> Void = {
    await gmail.change(["10"], to: ["UNREAD", "Label_1"], event: "labelsRemoved")
  }
  if waiting {
    // The fifth attempt waits for at least 640 ms.
    try await worker.update { state in
      state.pending?[0].attempts = (0..<4).map { _ in .init(id: UUID(), at: 0) }
    }
    async let retry: Void = worker.reconnect()
    try await Task.sleep(for: .milliseconds(100))
    await file()
    try await retry
  } else {
    await gmail.beforeLabels(file)
    try await worker.reconnect()
  }
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("10") == ["UNREAD", "Label_1"])
}

// Two devices queued the same change, and the other one sent it first. The person took it back before
// this one reconnects, or between two changes of the rule.
@Test(
  arguments: [[.archive], [.read, .archive], [.label("Work"), .archive]] as [[MailRule.Action]],
  [false, true])
func aFirstAttemptLeavesMailThatThePersonTookBack(actions: [MailRule.Action], between: Bool)
  async throws
{
  let gmail = Gmail(count: 1)
  var receipts = rule("Receipts")
  receipts.actions = actions
  let worker = Rules([receipts]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let back: @Sendable () async -> Void = {
    await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  }
  if between, actions.count > 1 { await gmail.beforeReply(back) } else { await back() }
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// The person's own star from this Mac does not count as a change made elsewhere, unless the message was
// already changed elsewhere before it. Gmail can also refuse the star, while the change is made elsewhere.
@Test(arguments: [false, true], [false, true])
func aRuleFinishesAfterThePersonsOwnChange(elsewhere: Bool, refused: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .read, .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await worker.read().1.messages.first { $0.id == "10" })
  let owner = await worker.owner
  try await worker.update { state in
    state.pending?.insert(
      Pending(id: UUID(), owner: owner, message: row, action: .init(GmailAction.star)), at: 0)
  }
  let back: @Sendable () async -> Void = {
    guard elsewhere else { return }
    await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  }
  if refused {
    await gmail.duringWrite(back)
    await gmail.failWrite(GmailReply(status: 400, body: ""))
  } else {
    await back()
  }
  try await worker.reconnect()
  #expect(
    Set(await gmail.state("10"))
      == Set((elsewhere ? ["INBOX", "UNREAD"] : []) + (refused ? [] : ["STARRED"])))
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// As above, but the message still waited for the rules when the person starred it.
@Test(arguments: [false, true])
func aRuleTakesWaitingMailThatThePersonStarred(elsewhere: Bool) async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "10" })
  if elsewhere {
    await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  }
  try await worker.organize(.star, row, in: inbox)
  try await worker.reconnect()
  rules.current.withLock { $0 = [rule("Receipts", .read, .archive)] }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(
    Set(await gmail.state("10")) == (elsewhere ? ["INBOX", "UNREAD", "STARRED"] : ["STARRED"]))
}

// The message also has the rule's label, and waited for the rules when the person took that label off.
@Test(arguments: [GmailAction.move(to: "Label_1", from: "Label_2"), .unlabel("Label_2")])
func aRuleLeavesWaitingMailWhoseLabelThePersonTookOff(action: GmailAction) async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", labels: ["INBOX", "UNREAD", "Label_2"])
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "10" })
  try await worker.organize(action, row, in: inbox)
  try await worker.reconnect()
  let filed = await gmail.state("10")
  #expect(!filed.contains("Label_2"))
  rules.current.withLock { $0 = [rule("Receipts", .label("Work"))] }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == filed)
}

/// The person moves the message to another account and takes that back before a copy is made.
private func undoTransfer(of id: String, in worker: MailboxWorker) async throws {
  let row = try #require(try await worker.read().1.messages.first { $0.id == id })
  let owner = await worker.owner
  let item = Transfer(
    id: UUID(), owner: owner, message: row,
    destination: .init(
      account: owner.account, profile: "personal", folder: "INBOX", connection: "other", epoch: nil)
  )
  try await worker.update { $0.transfers = [item] }
  try await worker.update { $0.transfers = [] }
}

// The message waited for the rules. The person moved it to another account and took that back before a
// copy was made. With `relisted`, it waited for a new list of the Inbox that was cut short.
@Test(arguments: [false, true])
func aRuleLeavesWaitingMailWhoseTransferWasUndone(relisted: Bool) async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  if relisted {
    await gmail.expire()
    await gmail.beforeCommitReply { await gmail.beforeHistory { await gmail.failCommit() } }
  }
  _ = try? await worker.refresh(allowBackfill: { false })
  #expect(try await (worker.read().1.rules?.relisting != nil) == relisted)
  try await undoTransfer(of: "10", in: worker)
  rules.current.withLock { $0 = [rule("Receipts", .archive)] }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// Gmail did what the rule asked, but the reply was lost. The person takes it back on another device
// before the Mac tries again. Without that, or when Gmail did nothing, the rule finishes its work.
@Test(
  arguments: [[.archive], [.read, .archive], [.label("Work"), .read]] as [[MailRule.Action]],
  [false, true])
func aRetriedRuleLeavesMailThatThePersonTookBack(actions: [MailRule.Action], sent: Bool)
  async throws
{
  let gmail = Gmail(count: 1)
  var receipts = rule("Receipts")
  receipts.actions = actions
  let rules = Rules([receipts])
  let first = rules.worker(gmail)
  try await first.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await first.refresh(allowBackfill: { false })
  if sent { await gmail.loseReply() } else { await gmail.failWrites(1) }
  await #expect(throws: MailboxFailure.unavailable) { try await first.reconnect() }
  #expect(await gmail.effects == (sent ? 1 : 0))
  if sent { await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded") }
  let worker = rules.worker(gmail)
  try await worker.reconnect()
  #expect(await gmail.effects == (sent ? 1 : actions.count))
  #expect(await (gmail.state("10") == ["INBOX", "UNREAD"]) == sent)
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// The rule's label is on the message, so another device can have applied it and archived the message
// before the person moved it back. With `lost`, the Mac does not know whether its own label arrived.
@Test(arguments: [false, true], [false, true])
func aRuleLeavesLabelledMailThatThePersonTookBack(lost: Bool, returned: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Work"), .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let back: @Sendable () async -> Void = {
    guard returned else { return }
    await gmail.change(["10"], to: ["UNREAD", "Label_2"], event: "labelsRemoved")
    await gmail.change(["10"], to: ["INBOX", "UNREAD", "Label_2"], event: "labelsAdded")
  }
  if lost {
    await gmail.loseReply()
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    await back()
  } else {
    await gmail.beforeReply(back)
  }
  try await worker.reconnect()
  #expect(
    Set(await gmail.state("10"))
      == (returned ? ["INBOX", "UNREAD", "Label_2"] : ["UNREAD", "Label_2"]))
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// The person marked the message as unread before the Mac could archive it.
@Test func aRuleLeavesMailThatThePersonMarkedAsUnreadMeanwhile() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .read, .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.beforeReply {
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  }
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  let settled = try await worker.read().1
  #expect(settled.pending?.isEmpty != false)
  #expect(settled.messages.first { $0.id == "10" }?.unread == true)
}

// The label arrived but its reply was lost. Another device then marked the message as read, and the
// person marked it as unread again.
@Test func aRuleLeavesLabelledMailThatThePersonMarkedAsUnread() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Work"), .read)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.loseReply()
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await gmail.change(["10"], to: ["INBOX", "Label_2"], event: "labelsRemoved")
  await gmail.change(["10"], to: ["INBOX", "UNREAD", "Label_2"], event: "labelsAdded")
  try await worker.reconnect()
  #expect(Set(await gmail.state("10")) == ["INBOX", "UNREAD", "Label_2"])
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// The reply to the first label was lost. Another device applied the second, and the person took it off.
@Test func aRuleLeavesLabelledMailWhoseNextLabelWasTakenOff() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Travel"), .label("Work"))]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.loseReply()
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  let first = await gmail.state("10")
  #expect(first.count == 3)
  await gmail.change(["10"], to: first + ["Label_2"], event: "labelsAdded")
  await gmail.change(["10"], to: first, event: "labelsRemoved")
  try await worker.reconnect()
  #expect(await gmail.state("10") == first)
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// The iPhone applied the label and the person took it off, both before the Mac saw the message. Gmail
// says so on the page of its history that names the message or on the next.
@Test(arguments: [false, true])
func aRuleLeavesMailWhoseLabelWasTakenOffElsewhere(together: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Work"))]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", labels: ["INBOX", "UNREAD", "Label_2"])
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsRemoved")
  if together { await gmail.joinHistory() }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// Mail came into Spam, and the person moved it to the Inbox before the Mac saw it. Gmail names it as
// new mail and says later that it was moved, on the same page of its history or on the next.
@Test(arguments: [false, true]) func aRuleLeavesMailMovedOutOfSpam(together: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", labels: ["SPAM", "UNREAD"])
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  if together { await gmail.joinHistory() }
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// Between those two pages a full Inbox loses a message, so the Mac lists it again before it reads on.
@Test func rulesWaitForTheHistoryThatFollowsAnInboxListing() async throws {
  let gmail = Gmail(count: 201)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "1000", from: "info@alza.cz", subject: "Receipt", labels: ["SPAM", "UNREAD"])
  await gmail.change(["150"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.change(["1000"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  await gmail.deliver("1001", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("1000") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("1001") == ["UNREAD"])
}

// The rules and the announcement wait for the last page of the history. The Mac can quit before it, and
// the next launch may not be able to read the rules.
@Test(arguments: [false, true])
func mailIsAnnouncedOnceWhenTheHistoryIsCutShort(readable: Bool) async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules([rule("Receipts", .archive)])
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.deliver("11", from: "pat@example.org", subject: "Lunch")
  await gmail.beforeCommitReply { await gmail.failCommit() }
  await #expect(throws: (any Error).self) {
    try await worker.refresh(allowBackfill: { false })
  }
  #expect(rules.announced.withLock { $0 }.isEmpty)
  let saved = rules.current.withLock { $0 }
  if !readable { rules.current.withLock { $0 = nil } }
  let next = rules.worker(gmail)
  try await next.refresh(allowBackfill: { false })
  #expect(rules.announced.withLock { $0 } == (readable ? ["Lunch"] : ["Receipt", "Lunch"]))
  rules.current.withLock { $0 = saved }
  try await next.refresh(allowBackfill: { false })
  try await next.reconnect()
  #expect(rules.announced.withLock { $0 } == (readable ? ["Lunch"] : ["Receipt", "Lunch"]))
  #expect(await gmail.state("10") == ["UNREAD"])
  #expect(await gmail.state("11") == ["INBOX", "UNREAD"])
}

// The Mac saved two of three new messages and quit. Before the next launch the person filed one, and
// older mail took its place in the full Inbox.
@Test(arguments: [false, true]) func mailThatWasFiledIsNotAnnounced(expired: Bool) async throws {
  let gmail = Gmail(count: 250)
  let rules = Rules([rule("Receipts", .archive)])
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver("1000", from: "pat@example.org", subject: "Lunch")
  await gmail.deliver("1001", from: "pat@example.org", subject: "Dinner")
  await gmail.deliver("1002", from: "pat@example.org", subject: "Supper")
  await gmail.beforeCommitReply { await gmail.beforeCommitReply { await gmail.failCommit() } }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  await gmail.change(["1000"], to: ["UNREAD"], event: "labelsRemoved")
  // Gmail's list does not say that mail is new, so only what the Mac had saved is announced.
  if expired { await gmail.expire() }
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  #expect(rules.announced.withLock { $0 } == (expired ? ["Dinner"] : ["Dinner", "Supper"]))
}

// More mail comes at once than can wait for the rules. Meanwhile the person files the first message.
@Test func allMailIsAnnouncedWhenMoreComesThanTheRulesKeep() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules([])
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("1000", from: "pat@example.org", subject: "Lunch")
  for page in 11..<17 {
    await gmail.change(
      (page * 100..<(page + 1) * 100).map(String.init), to: ["INBOX", "UNREAD"],
      event: "messagesAdded")
  }
  await gmail.beforeCommitReply {
    await gmail.change(["1000"], to: ["UNREAD"], event: "labelsRemoved")
  }
  try await worker.refresh(allowBackfill: { false })
  #expect(rules.announced.withLock { $0 }.count == 600)
  #expect(rules.announced.withLock { !$0.contains("Lunch") })
}

// The message waits for the rules. The person reads it elsewhere, and newer mail pushes it out of the
// full Inbox.
@Test func imapRuleForgetsWaitingMailThatWasRead() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules(nil).worker(store, now: Date(timeIntervalSince1970: 2))
  try await worker.refresh(allowBackfill: { false })
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
  let cache = state.mailboxes[index].cache
  let first = try #require(cache.messages.first)
  let messages = try (UInt32(3)..<203).map { uid in
    var fields = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
    fields["uid"] = uid
    fields["id"] = "7.\(uid).INBOX"
    return try JSONDecoder().decode(
      IMAPState.Message.self, from: JSONSerialization.data(withJSONObject: fields))
  }
  state.mailboxes[index].cache = .init(
    uidValidity: cache.uidValidity, uidNext: 203, messages: messages, whole: nil,
    synchronizedAt: cache.synchronizedAt)
  state.rules?.waiting = [.init(message: messages[0].row, original: messages[0])]
  state.rules?.profile = "personal"
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  await store.setFlags(["\\Seen"], in: "INBOX", uid: 3)
  await store.present("<new@example.org>", uid: 203, received: 3_000)
  let next = Rules(nil).worker(store, now: Date(timeIntervalSince1970: 2))
  try await next.refresh(allowBackfill: { false })
  let imap = try #require(try await next.read().1.imap)
  #expect(imap.cache("INBOX")?.messages.contains { $0.uid == 3 } == false)
  #expect(imap.rules?.waiting.map(\.message.id) == ["7.203.INBOX"])
}

// More mail came than the rules remember, and then the person moved a message out of Spam.
// With `restored`, the person then moved much older mail into the Inbox too.
@Test(arguments: [false, true])
func aRuleLeavesMovedMailAfterManyChanges(restored: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  if restored {
    for page in 10..<20 {
      await gmail.change(
        (page * 100..<(page + 1) * 100).map(String.init), to: ["UNREAD"], event: "messagesAdded")
    }
  }
  try await worker.refresh(allowBackfill: { false })
  func fill() async {
    for page in 10..<20 {
      await gmail.change(
        (page * 100..<(page + 1) * 100).map(String.init), to: ["INBOX", "UNREAD"],
        event: restored ? "labelsAdded" : "messagesAdded")
    }
  }
  if !restored { await fill() }
  await gmail.deliver("2000", from: "info@alza.cz", subject: "Receipt", labels: ["SPAM", "UNREAD"])
  await gmail.change(["2000"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  if restored { await fill() }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("2000") == ["INBOX", "UNREAD"])
}

@Test func theNewestMailWaitsForRulesThatCannotBeRead() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules(nil).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  for first in stride(from: 1_000, to: 1_550, by: 100) {
    await gmail.change(
      (first..<min(first + 100, 1_550)).map(String.init), to: ["INBOX", "UNREAD"],
      event: "messagesAdded")
  }
  try await worker.refresh(allowBackfill: { false })
  let waiting = try await worker.read().1.ruleRun?.waiting.map(\.message.id) ?? []
  #expect(Set(waiting) == Set((1_050..<1_550).map(String.init)))
}

// The Mac queued the rule's changes and went offline. Then the person filed the message elsewhere.
@Test func aLateRuleLeavesMailThatWasFiled() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Work"), .read, .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["UNREAD", "Label_1"], event: "labelsRemoved")
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("10") == ["UNREAD", "Label_1"])
}

@Test func aRefusedRuleLeavesTheMessageNew() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .move(to: "Work"), .read)]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  // Gmail takes Mark as Read and refuses the move after it.
  await gmail.beforeReply { await gmail.failWrite(GmailReply(status: 400, body: "")) }
  try await worker.reconnect()
  #expect(Set(await gmail.state("10")) == ["INBOX", "UNREAD"])
  let rows = try await snapshot(inbox)
  #expect(rows.pending == 0)
  #expect(rows.rows.contains { $0.message.id == "10" && $0.message.unread })
}

// A star is no decision about whether the message is read.
@Test func aRefusedRuleLeavesAStarredMessageNew() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .move(to: "Work"), .read)]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await worker.read().1.messages.first { $0.id == "10" })
  let owner = await worker.owner
  await gmail.beforeReply {
    try? await worker.update { state in
      state.pending?.append(
        Pending(id: UUID(), owner: owner, message: row, action: .init(GmailAction.star)))
    }
    await gmail.failWrite(GmailReply(status: 400, body: ""))
  }
  try await worker.reconnect()
  #expect(Set(await gmail.state("10")) == ["INBOX", "UNREAD", "STARRED"])
  #expect(try await snapshot(inbox).pending == 0)
}

// A list still shows the message as read, by the rule's Mark as Read that is no longer sent. Either
// Gmail refused the label before it, or the message was changed elsewhere first.
@Test(arguments: [false, true])
func markAsReadAsksAgainAfterARulesReadIsDropped(reversed: Bool) async throws {
  let gmail = Gmail(count: 1)
  let actions: [MailRule.Action] =
    reversed ? [.read, .archive] : [.label("Work"), .read, .archive]
  var receipts = rule("Receipts")
  receipts.actions = actions
  let worker = Rules([receipts]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let read = try #require(try await worker.read().1.pending?.first { $0.action.kind == .read })
  let shown = await worker.savedCoverage().reads["10"]
  #expect(shown == read.id.uuidString)
  if reversed {
    await gmail.change(["10"], to: ["INBOX", "UNREAD", "STARRED"], event: "labelsAdded")
  } else {
    await gmail.failWrite(GmailReply(status: 400, body: ""))
  }
  try await worker.reconnect()
  #expect(await gmail.state("10").contains("UNREAD"))
  #expect(try await worker.claimRead("10", in: inbox, shown: shown) == .refused)
}

// Gmail took the rule's Mark as Read and refuses the move after it. A list from before that still shows
// the message as read when the person chooses Mark as Read, after the refusal or while the move is sent.
@Test(arguments: [false, true])
func markAsReadOutlastsARuleThatTakesItsReadBack(sending: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .read, .archive)]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let shown = try #require(await worker.savedCoverage().reads["10"])
  await gmail.beforeReply {
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    await gmail.duringWrite {
      #expect(await worker.savedCoverage().reads["10"] == shown)
      guard sending else { return }
      let claim = try? await worker.claimRead("10", in: inbox, shown: shown)
      #expect(claim == .claimed)
    }
  }
  try await worker.reconnect()
  #expect(await gmail.state("10") == (sending ? ["INBOX"] : ["INBOX", "UNREAD"]))
  #expect(try await snapshot(inbox).pending == 0)
  if !sending {
    #expect(try await worker.claimRead("10", in: inbox, shown: shown) == .refused)
  }
}

// Gmail names the message with the label that another device applied. The person takes the label off
// before the Mac reads the message, so only later history says so.
@Test func aRuleLeavesMailWhoseLabelIsTakenOffWhileItIsRead() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Work"))]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", labels: ["INBOX", "UNREAD", "Label_2"])
  await gmail.duringMetadata {
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsRemoved")
  }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// As above, but the app quits before it reads that history, and Gmail then forgets it. Nothing tells
// what happened to the message, so it is only announced.
@Test func aRuleLeavesMailWhoseLaterHistoryExpired() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules([rule("Receipts", .label("Work"))])
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", labels: ["INBOX", "UNREAD", "Label_2"])
  await gmail.duringMetadata {
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsRemoved")
    await gmail.beforeHistory { await gmail.failCommit() }
  }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  #expect(rules.announced.withLock { $0 }.isEmpty)
  await gmail.expire()
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(rules.announced.withLock { $0 } == ["Receipt"])
}

// The label was taken off before the Mac saw the message, and the rules cannot be read yet. Then so
// much other mail goes that the Mac no longer remembers this message.
@Test func aRuleLeavesWaitingMailThatManyChangesFollowed() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", labels: ["INBOX", "UNREAD", "Label_2"])
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  #expect(rules.announced.withLock { $0 } == ["Receipt"])
  await gmail.change((1_000..<2_100).map(String.init), to: nil, event: "messagesDeleted")
  try await worker.refresh(allowBackfill: { false })
  rules.current.withLock { $0 = [rule("Receipts", .label("Work"))] }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
}

// As below, but another process claims the read before this one hears that its attempt is saved.
@Test func aReadClaimedInAnotherProcessBeforeTheMoveIsSentKeepsTheMessage() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules([rule("Receipts", .read, .move(to: "Work"))])
  let worker = rules.worker(gmail), other = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let claimed = Mutex(false)
  await gmail.beforeReply {
    await gmail.beforeLabels {
      await gmail.beforeCommitReply {
        guard let inbox = try? await other.open(profile: "personal") else { return }
        let claim = try? await other.claimRead("10", in: inbox)
        claimed.withLock { $0 = claim == .claimed }
      }
    }
  }
  try await worker.reconnect()
  #expect(claimed.withLock { $0 })
  #expect(await gmail.state("10") == ["INBOX"])
  #expect(try await snapshot(inbox).pending == 0)
}

// The person makes the rule's read theirs while the queue prepares the move, as it reads the labels or
// checks the message a last time. The message then stays, as when they did so before.
@Test(arguments: [false, true])
func aReadClaimedBeforeTheMoveIsSentKeepsTheMessage(checking: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .read, .move(to: "Work"))]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  let claimed = Mutex(false)
  @Sendable func claim() async {
    let claim = try? await worker.claimRead("10", in: inbox)
    claimed.withLock { $0 = claim == .claimed }
  }
  await gmail.beforeReply {
    await gmail.beforeLabels {
      if checking { await gmail.duringMetadata { await claim() } } else { await claim() }
    }
  }
  try await worker.reconnect()
  #expect(claimed.withLock { $0 })
  #expect(await gmail.state("10") == ["INBOX"])
  #expect(try await snapshot(inbox).pending == 0)
}

@Test func imapReadClaimedBeforeTheMoveIsSentKeepsTheMessage() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive, .read)], on: [message],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  let marked = Mutex(false), claimed = Mutex(false)
  await store.beforeRequest {
    if case .mark(_, .seen, _) = $0 { marked.withLock { $0 = true } }
    guard case .flags = $0, marked.withLock({ $0 }), !claimed.withLock({ $0 }) else { return }
    let claim = try? await worker.claimRead(message.id, in: inbox)
    claimed.withLock { $0 = claim == .claimed }
  }
  try await worker.reconnect()
  #expect(claimed.withLock { $0 })
  #expect(await store.moved.isEmpty)
  #expect(try await snapshot(inbox).pending == 0)
}

@Test(arguments: [false, true])
func imapMarkAsReadOutlastsARuleThatTakesItsReadBack(sending: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (base, saved) = try await worker.read()
  var state = saved
  let message = try #require(state.messages.first)
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive, .read)], on: [message],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  _ = try await store.commit(
    document: try #require(try state.imap?.encoded(over: nil)), expectedRevision: base.revision)
  let shown = try #require(await worker.savedCoverage().reads[message.id])
  await store.refuseMoves()
  let marks = Mutex([Bool]())
  await store.beforeRequest {
    if case .mark(_, .seen, let set) = $0 { marks.withLock { $0.append(set) } }
    guard case .move = $0 else { return }
    #expect(await worker.savedCoverage().reads[message.id] == shown)
    guard sending else { return }
    let claim = try? await worker.claimRead(message.id, in: inbox, shown: shown)
    #expect(claim == .claimed)
  }
  try await worker.reconnect()
  #expect(marks.withLock { $0 } == (sending ? [true] : [true, false]))
  #expect(try await snapshot(inbox).pending == 0)
  if !sending {
    #expect(try await worker.claimRead(message.id, in: inbox, shown: shown) == .refused)
  }
}

// The message was starred or filed elsewhere first, so the rule leaves it. Meanwhile the person makes
// the rule's Mark as Read theirs.
@Test(arguments: [["INBOX", "UNREAD", "STARRED"], ["UNREAD"]])
func aReadThatThePersonClaimsDuringTheCheckIsSent(labels: [String]) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .read, .archive)]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: labels, event: "labelsAdded")
  await gmail.duringMetadata {
    let claim = try? await worker.claimRead("10", in: inbox)
    #expect(claim == .claimed)
  }
  try await worker.reconnect()
  #expect(await gmail.state("10") == labels.filter { $0 != "UNREAD" })
  #expect(try await snapshot(inbox).pending == 0)
}

// The person chose Mark as Read while the rule's own was waiting behind a label that Gmail refuses.
@Test func aRefusedRuleKeepsThePersonsMarkAsRead() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .label("Work"), .read, .archive)]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.claimRead("10", in: inbox) == .claimed)
  await gmail.failWrite(GmailReply(status: 400, body: ""))
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX"])
  #expect(try await snapshot(inbox).pending == 0)
}

// Moving a mailbox to another Profile keeps its saved mail. With `expired`, Gmail then lists the
// Inbox again, which shows that mail once more.
@Test(arguments: [false, true])
func waitingMailNeverMeetsTheRulesOfAnotherProfile(expired: Bool) async throws {
  let gmail = Gmail(count: 1)
  try await Rules(nil).worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await Rules(nil).worker(gmail).refresh(allowBackfill: { false })
  if expired { await gmail.expire() }
  let work = Rules([rule("Receipts", .archive)]).worker(gmail, profile: "work")
  try await work.refresh(allowBackfill: { false })
  try await work.reconnect()
  #expect(await gmail.effects == 0)
}

// With `filed`, one leaves the full window elsewhere, which is then listed again. That one still looks
// like mail below the window, and is checked when the rule's change is sent.
@Test(arguments: [false, true]) func waitingMailOutlastsTheInboxWindow(filed: Bool) async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  for id in 10..<260 {
    await gmail.deliver(String(id), from: "info@alza.cz", subject: "Receipt")
  }
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  if filed { await gmail.change(["255"], to: ["UNREAD"], event: "labelsRemoved") }
  rules.current.withLock { $0 = [rule("Receipts", .archive)] }
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).pending == (filed ? 249 : 250))
}

// Connecting the same address again keeps the connection's ID.
@Test func aRuleForOneMailboxEndsWithItsConnection() {
  func scope(_ epoch: String) -> MailboxScope {
    MailboxScope(
      account: "account", connection: "mailbox", epoch: epoch, generation: "1", profile: nil)
  }
  var receipts = rule("Receipts", .archive)
  receipts.mailbox = .init(scope("1"))
  let message = InboxMessage(
    id: "1", thread: nil, sender: "Alza", address: "info@alza.cz", subject: "", preview: "",
    receivedAt: "", labels: ["INBOX"], recipients: nil, attachment: nil, list: nil)
  #expect(receipts.accepts(message, in: .init(scope("1"))))
  #expect(!receipts.accepts(message, in: .init(scope("2"))))
}

@Test func aFromHeaderWithSeveralAddressesMatchesNoSender() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "\"@alza.cz\" <a@example.org>, <b@example.org>", subject: "Receipt")
  await gmail.deliver(
    "11", from: "info@alza.cz", andFrom: "pat@example.org", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
}

/// Archives mail whose To or Cc has this text.
private func addressed(_ value: String, _ match: MailRule.Condition.Match = .contains) -> MailRule {
  var rule = rule("Addressed", .archive)
  rule.conditions = [.init(field: .to, match: match, value: value)]
  return rule
}

@Test(arguments: [
  (["To": "Mara+Receipts@example.org"], true),
  (["To": "pat@example.org", "Cc": "P <pat@example.net>,\r\n <mara+receipts@example.org>"], true),
  (["To": "\"Novak, Mara\" \"M\" <mara+receipts@example.org> (work)"], true),
  (["To": "Team: pat@example.org, mara+receipts@example.org;"], true),
  (["Bcc": "mara+receipts@example.org"], false),
  (["To": "\"mara+receipts@example.org\" <pat@example.org>"], false),
  (["To": "mara+receipts@example.org <pat@example.org>"], false),
  (["To": "pat@example.org (mara+receipts@example.org)"], false),
  (["To": "Mara <mara+receipts(work)@example.org>"], true),
  (["To": "\"mara+receipts\"@example.org"], true),
  (["To": "Mara mara+receipts@example.org"], false),
  (["To": "pat@[x,mara+receipts@example.org,y]"], false),
  (["To": "pat@[x;mara+receipts@example.org;y]"], false),
  (["To": "Not an address; mara+receipts@example.org"], false),
  (["To": "Not an address, mara+receipts@example.org"], false),
  (["To": "pat@example.org\nmara+receipts@example.org"], false),
  (["To": "pat@example..org, mara+receipts@example.org"], false),
  (["To": "pat@example.org., mara+receipts@example.org"], false),
  (["To": " :mara+receipts@example.org;"], false),
  (["To": "Pat) <pat@example.org>, mara+receipts@example.org"], false),
  (["To": "Team): mara+receipts@example.org;"], false),
  (["To": "Pat] <pat@example.org>, mara+receipts@example.org"], false),
  (["To": "Pat\\ <pat@example.org>, mara+receipts@example.org"], false),
  (["To": "Team]: mara+receipts@example.org;"], false),
  (["To": "pat@bad\u{0}domain, mara+receipts@example.org"], false),
  // Many apps repeat the address as the name.
  (["To": "mara+receipts@example.org <mara+receipts@example.org>"], true),
  (["To": "\"[Team]\" <mara+receipts@example.org>"], true),
  (["To": "\"mara\\+receipts\"@example.org"], true),
  (["To": "\"mara+receipts@example.org\\\"\"@example.net"], false),
  (["To": "pat@example.org,\nmara+receipts@example.org"], false),
  (["To": "pat@example.org (work\n), mara+receipts@example.org"], false),
  (["To": "alerts@[IPv6:2001:db8::1], , mara+receipts@example.org,"], true),
  (["To": "\"ops team\"@example.org, mara+receipts@example.org"], true),
  (["To": "\"\u{301},mara+receipts@example.org,M\" <pat@example.org>"], false),
  (["To": "a:b:mara+receipts@example.org"], false),
  (["To": "a:b:<mara+receipts@example.org>;"], false),
  (["To": "mailto:mara+receipts@example.org"], false),
  (["To": "pat@example.org, Team: mara+receipts@example.org"], false),
  (["To": "Team: pat@example.org;, mara+receipts@example.org"], true),
  (["To": "<\"x>\u{301},mara+receipts@example.org,y\"@example.org>"], false),
  (["To": "undisclosed-recipients:;"], false), ([:], false),
])
func aRuleMatchesTheAddressesInToAndCc(headers: [String: String], matches: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([addressed("mara+receipts@example.org", .equals)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt", addressed: headers)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == (matches ? ["UNREAD"] : ["INBOX", "UNREAD"]))
}

// The message waits in the saved mailbox, whose row must keep its To and Cc.
@Test func aRuleMatchesTheRecipientsOfWaitingMail() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", addressed: ["To": "mara+receipts@example.org"])
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  rules.current.withLock { $0 = [addressed("mara+receipts@")] }
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["UNREAD"])
}

@Test func imapRuleMatchesAnArrivalsRecipients() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([addressed("sam@example.org")])
    .worker(store, now: Date(timeIntervalSince1970: 2))
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await store.present("<new@example.org>", uid: 90, received: 3_000)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).pending == 1)
}

// History and queued changes outlive the message's time in the Inbox.
@Test func savedMailKeepsToAndCcOnlyInTheInbox() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", addressed: ["To": "mara@example.org"])
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "10" })
  try await worker.organize(.star, row, in: inbox)
  // A label's list can show the message after the Inbox window drops it.
  let base = try await gmail.read()
  var listed = try await worker.read().1
  listed.views = [.init(label: "Label_2", messages: listed.messages)]
  _ = try await gmail.commit(
    document: listed.encoded(over: base.document), expectedRevision: base.revision)
  try await worker.refresh(allowBackfill: { false })
  let shown = try #require(try await worker.read().1.views?.first?.messages)
  #expect(!shown.isEmpty && shown.allSatisfy { $0.addressees == nil })
  let held = try #require(try await gmail.read().document)
  #expect(held.contains("mara@example.org"))
  // Older builds refuse a mailbox whose messages have a field that they do not know.
  let saved = try #require(
    try JSONSerialization.jsonObject(with: Data(held.utf8)) as? [String: Any])
  let rows = try #require(saved["messages"] as? [[String: Any]])
  #expect(rows.allSatisfy { $0["addressees"] == nil })
  #expect((saved["addressees"] as? [String: [String]])?["10"] == ["mara@example.org"])
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  let left = try #require(try await gmail.read().document)
  let state = try await worker.read().1
  #expect(state.pending?.count == 1)
  let segments = try #require(state.history?.names)
  #expect(!segments.isEmpty && !left.contains("mara@example.org"))
  for name in segments { #expect(try await !gmail.segment(name).contains("mara@example.org")) }
}

@Test func savedIMAPMailKeepsToAndCcOnlyInTheInbox() async throws {
  let store = IMAPFixture()
  let worker = Rules([]).worker(store)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let row = try #require(try await snapshot(inbox).rows.first)
  try await worker.organize(.star, row, in: inbox)
  let held = try IMAPState.decode(await store.read().document)
  #expect(held.cache("INBOX")?.messages.first?.addressees?.isEmpty == false)
  #expect(!held.names.isEmpty)
  // An older build would drop them from a message when it saves the mailbox.
  let document = try #require(await store.read().document)
  let saved = try #require(
    try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any])
  #expect((saved["addressees"] as? [String: [String]])?.keys.sorted() == ["7.3.INBOX"])
  #expect(document.ranges(of: "addressees").count == 1)
  for name in held.names { #expect(try await !store.segment(name).contains("addressees")) }
  await store.expungeSource()
  try await worker.refresh(allowBackfill: { false })
  let left = await store.read().document
  #expect(try IMAPState.decode(left).pending?.count == 1)
  #expect(left?.contains("addressees") == false)
}

// The person's own change can find first that mail which waits for the rules has gone.
@Test func aQueuedChangeDropsWaitingMailThatIsGone() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules(nil).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", addressed: ["To": "mara@example.org"])
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "10" })
  try await worker.organize(.star, row, in: inbox)
  #expect(try await worker.read().1.rules?.waiting.count == 1)
  await gmail.change(["10"], to: nil, event: "messagesDeleted")
  try await worker.reconnect()
  #expect(try await worker.read().1.rules?.waiting.isEmpty == true)
  #expect(try await gmail.read().document?.contains("mara@example.org") == false)
}

@Test func aQueuedIMAPChangeDropsWaitingMailThatIsGone() async throws {
  let store = IMAPFixture()
  let worker = Rules(nil).worker(store, now: Date(timeIntervalSince1970: 2))
  await store.allowMoves()
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await store.present("<new@example.org>", uid: 90, received: 3_000)
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await snapshot(inbox).rows.first)
  try await worker.organize(.star, row, in: inbox)
  #expect(try await worker.read().1.imap?.rules?.waiting.count == 1)
  await store.expungeSource()
  try await worker.reconnect()
  #expect(try await worker.read().1.imap?.rules?.waiting.isEmpty == true)
  // Those of the other message, which is still in the Inbox.
  #expect(await store.read().document?.ranges(of: "addressees").count == 1)
}

// Older mail is still loading when another device archives or deletes mail that waits for the rules.
@Test(arguments: [false, true])
func olderMailDropsWaitingMailThatLeft(deleted: Bool) async throws {
  let (gmail, worker) = try await waiting()
  // Gmail can delete a message after it listed it.
  await gmail.duringMetadata {
    await gmail.change(
      ["10"], to: deleted ? nil : ["UNREAD"], event: deleted ? "messagesDeleted" : "labelsRemoved")
  }
  _ = try await worker.backfillStep()
  #expect(try await worker.read().1.rules?.waiting.isEmpty == true)
  #expect(try await gmail.read().document?.contains("mara@example.org") == false)
}

// A quarantined mailbox still synchronizes, but runs no rules.
@Test(arguments: [false, true])
func aQuarantinedMailboxDropsWaitingMailThatLeft(left: Bool) async throws {
  let (gmail, _) = try await waiting()
  if left { await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved") }
  let worker = MailboxWorker(
    mailbox: gmail, profile: "personal", quarantined: true, rules: { [rule("Receipts", .archive)] },
    now: { 1_797_242_400_000 })
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.read().1.rules?.waiting.isEmpty == left)
  #expect(try await gmail.read().document?.contains("mara@example.org") == !left)
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// The app can quit between the list of a label and the history that follows it.
@Test func aLabelListDropsWaitingMailThatLeft() async throws {
  let (gmail, worker) = try await waiting()
  let base = try await gmail.read()
  var state = try await worker.read().1
  state.views = [
    .init(
      label: "ALL_MAIL", messages: [],
      listing: .init(historyId: try #require(state.checkpoint.historyId), seen: []))
  ]
  _ = try await gmail.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  let listed = Mutex<String?>(nil)
  await gmail.beforeHistory {
    let document = try? await gmail.read().document
    listed.withLock { $0 = document }
  }
  try await worker.refresh(allowBackfill: { false })
  let document = try #require(listed.withLock { $0 })
  #expect(document.contains("ALL_MAIL") && !document.contains("mara@example.org"))
}

// Gmail forgot what changed, so only the new list can tell. The app can quit before the history.
@Test func aNewListingDropsWaitingMailThatLeft() async throws {
  let (gmail, worker) = try await waiting()
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.expire()
  let listed = Mutex<String?>(nil)
  await gmail.beforeHistory {
    await gmail.beforeHistory {
      let document = try? await gmail.read().document
      listed.withLock { $0 = document }
    }
  }
  try await worker.refresh(allowBackfill: { false })
  #expect(try #require(listed.withLock { $0 }).contains("mara@example.org") == false)
}

// A message leaves between two pages of the new list, so the second page skips one that is still there.
@Test func aNewListingKeepsWaitingMailThatItsPagesMissed() async throws {
  let gmail = Gmail(count: 150)
  let rules = Rules(nil)
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  for id in 151...201 {
    await gmail.deliver(String(id), from: "info@alza.cz", subject: "Receipt")
  }
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.expire()
  // The first save only begins the new list.
  await gmail.beforeCommitReply {
    await gmail.beforeCommitReply {
      await gmail.change(["201"], to: ["UNREAD"], event: "labelsRemoved")
    }
  }
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  rules.current.withLock { $0 = [rule("Receipts", .archive)] }
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  for id in 151...200 { #expect(await gmail.state(String(id)) == ["UNREAD"]) }
}

// The person files the message elsewhere while the labels are read, and the next request fails.
@Test func aRuleThatFindsItsMailFiledDropsTheRecipients() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .move(to: "Work"))]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", addressed: ["To": "mara@example.org"])
  try await worker.refresh(allowBackfill: { false })
  await gmail.beforeLabels {
    await gmail.change(["10"], to: ["UNREAD", "Label_1"], event: "labelsRemoved")
    await gmail.duringMetadata {
      await gmail.duringMetadata { () async throws(MailboxFailure) in throw .unavailable }
    }
  }
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  #expect(try await worker.read().1.pending?.count == 1)
  #expect(try await gmail.read().document?.contains("mara@example.org") == false)
}

// The person's change finds that the message left, and then fails.
@Test func aFailedChangeDropsTheRecipientsOfMailThatLeft() async throws {
  let (gmail, worker) = try await waiting()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first)
  try await worker.organize(.star, row, in: inbox)
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.failWrite(.init(status: 503, body: ""))
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  #expect(try await worker.read().1.pending?.count == 1)
  #expect(try await worker.read().1.rules?.waiting.isEmpty == true)
  #expect(try await gmail.read().document?.contains("mara@example.org") == false)
}

/// A mailbox whose only message waits for the rules.
private func waiting() async throws -> (Gmail, MailboxWorker) {
  let gmail = Gmail(count: 1)
  let worker = Rules(nil).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["1"], to: nil, event: "messagesDeleted")
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", addressed: ["To": "mara@example.org"])
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.read().1.rules?.waiting.count == 1)
  return (gmail, worker)
}

// Gmail refuses the person's star while the message waits for the rules.
@Test func aRefusedChangeKeepsTheRecipientsOfWaitingMail() async throws {
  let gmail = Gmail(count: 1)
  let rules = Rules(nil)
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "10", from: "info@alza.cz", subject: "Receipt", addressed: ["To": "mara+receipts@example.org"])
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "10" })
  try await worker.organize(.star, row, in: inbox)
  await gmail.failWrite(.init(status: 400, body: ""))
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  rules.current.withLock { $0 = [addressed("mara+receipts@")] }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["UNREAD"])
}

// The history can find first that mail left the Inbox, also when the full window does not show it.
@Test func imapHistoryDropsWaitingMailThatLeft() async throws {
  let store = IMAPFixture()
  let older = Rules(nil).worker(store)
  try await older.refresh(allowBackfill: { false })
  try await older.backfillStep()
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let message = try #require(state.cache("INBOX")?.messages.first)
  #expect(message.row.addressees == ["pat@example.org", "sam@example.org"])
  state.rules = .init(waiting: [.init(message: message.row, original: message)])
  let index = try #require(state.history?.firstIndex { $0.folder == "INBOX" })
  state.history?[index].checking = 0
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  await store.expungeSource()
  try await Rules(nil).worker(store).backfillStep()
  let rules = try IMAPState.decode(await store.read().document).rules
  #expect(rules?.waiting.isEmpty == true)
  #expect(rules?.handled == [RuleRun.key(message)])
}

enum InboxChange: CaseIterable { case emptied, replaced, renumbered }

// The first download of older mail can find it before the window is read again.
@Test(arguments: InboxChange.allCases)
func imapDownloadDropsWaitingMailThatIsGone(change: InboxChange) async throws {
  let store = IMAPFixture()
  let worker = Rules(nil).worker(store)
  try await worker.refresh(allowBackfill: { false })
  if change == .renumbered { try await worker.backfillStep() }
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let message = try #require(state.cache("INBOX")?.messages.first)
  state.rules = .init(waiting: [.init(message: message.row, original: message)])
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  switch change {
  case .emptied: await store.emptyInbox()
  case .replaced: await store.present("<other@example.org>", uid: 2)
  case .renumbered: await store.reset()
  }
  try await Rules(nil).worker(store).backfillStep()
  let document = await store.read().document
  let rules = try IMAPState.decode(document).rules
  #expect(rules?.waiting.isEmpty == true && rules?.handled == [RuleRun.key(message)])
  #expect(document?.contains("addressees") == false)
}

@Test func mailFromBeforeTheInboxWasRenumberedNoLongerWaits() async throws {
  let store = IMAPFixture()
  let worker = Rules(nil).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let message = try #require(try await worker.read().1.imap?.cache("INBOX")?.messages.first)
  await store.reset()
  try await worker.refresh(allowBackfill: { false })
  let document = await store.read().document
  var state = try IMAPState.decode(document)
  state.rules = .init(waiting: [.init(message: message.row, original: message)])
  #expect(try IMAPState.decode(state.encoded(over: document)).rules?.waiting.isEmpty == true)
}

#if os(macOS)
  // The person archived the message elsewhere. Archive, or a new list of the Inbox, can show that
  // before Microsoft names the change.
  @Test(.hangLimit, arguments: [false, true])
  func graphListDropsWaitingMailThatLeft(expired: Bool) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    let worker = Rules(nil).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("cc")
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.read().1.rules?.waiting.count == 1)
    #expect(await store.read().document?.contains("Sam@example.org") == true)
    try await store.command("fileArrival")
    let listed = Mutex<String?>(nil)
    if expired {
      try await store.command("expire")
      await store.raceCommit {
        await store.raceCommit {
          let document = await store.read().document
          listed.withLock { $0 = document }
        }
      }
      try await worker.refresh(allowBackfill: { false })
    } else {
      _ = try await worker.folder("ARCHIVE", in: inbox)
      let document = await store.read().document
      listed.withLock { $0 = document }
    }
    #expect(try #require(listed.withLock { $0 }).contains("Sam@example.org") == false)
  }

  // Microsoft's delta lists a message that comes back to the Inbox like a new one.
  @Test(.hangLimit) func graphRuleLeavesMailMovedIntoTheInbox() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var itinerary = rule("Itinerary", .read)
    itinerary.conditions = [.init(field: .subject, value: "Itinerary")]
    let worker = Rules([itinerary]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("move")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("moveBack")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.rows.contains { $0.message.subject == "Itinerary" && $0.message.unread })
    #expect(saved.pending == 0)
  }

  // Microsoft moved the message, but the reply was lost, and the person moved it back.
  @Test(.hangLimit, arguments: [true, false])
  func graphRuleLeavesMailThatThePersonTookBack(sent: Bool) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .move(to: "Projects"))
    arrival.conditions = [.init(field: .subject, value: "New arrival")]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await store.command("folder")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snapshot(inbox).pending == 1)
    // If not, another device did what the rule asks.
    if sent {
      try await store.command("lost")
      await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    }
    try await store.command("returnArrival")
    try await worker.reconnect()
    try await worker.refresh(allowBackfill: { false })
    let settled = try await snapshot(inbox)
    #expect(settled.pending == 0)
    #expect(settled.rows.contains { $0.message.subject == "New arrival" })
  }

  // Microsoft forgets a delta that nobody followed for long.
  @Test(.hangLimit) func graphRulesCatchUpAfterTheDeltaExpires() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .read)
    arrival.conditions = [.init(field: .subject, value: "Arrival")]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("expire")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.rows.contains { $0.message.subject == "Arrival" && !$0.message.unread })
    #expect(saved.pending == 1)
  }

  // The Mac quit once its first listing was saved, before it read what came after that.
  @Test(.hangLimit) func graphRuleTakesMailThatCameAfterTheFirstListing() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [.init(field: .subject, value: "e")]
    let rules = Rules([arrival])
    let now = try Date("2026-09-01T00:05:00Z", strategy: .iso8601)
    await store.raceCommit {
      await store.raceCommit {
        await store.raceCommit { throw MailboxFailure.unavailable }
      }
    }
    await #expect(throws: (any Error).self) {
      try await rules.worker(store, now: now).refresh(allowBackfill: { false })
    }
    let worker = rules.worker(store, now: now)
    let (_, state) = try await worker.read()
    #expect(state.checkpoint.kind == "graph-current" && state.synchronizedAt == nil)
    try await store.command("refill")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    // The first listing also has unread mail whose subject matches.
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 1)
    #expect(!saved.rows.contains { $0.message.subject == "New arrival" })
  }

  // The first refresh lists the Inbox twice, and no later change names what came in between.
  @Test(.hangLimit) func graphRuleTakesMailThatCameDuringTheFirstListing() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [
      .init(field: .subject, value: "Arrival"), .init(field: .subject, value: "e"),
    ]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    await store.raceCommit { try await store.command("expire") }
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 1)
    #expect(!saved.rows.contains { $0.message.subject == "Arrival" })
  }

  // The person opened a folder before the first refresh of the Inbox.
  @Test(.hangLimit) func graphRulesLeaveMailFromBeforeAFolderWasOpened() async throws {
    let store = try Outlook(messages: 4, pageSize: 1)
    defer { Task { await store.close() } }
    var all = rule("All", .archive)
    all.conditions = [.init(field: .subject, value: "e")]
    let rules = Rules([all])
    let worker = rules.worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 0)
    #expect(saved.rows.contains { $0.message.unread })
    #expect(rules.announced.withLock { $0 }.isEmpty)
  }

  // As `rulesLeaveMailFromBeforeTheFirstRefreshAfterARestore`, for Microsoft.
  @Test(.hangLimit) func graphRulesLeaveMailFromBeforeTheFirstRefreshAfterARestore() async throws {
    let store = try Outlook(messages: 4, pageSize: 1)
    defer { Task { await store.close() } }
    try await store.command("move")
    try await store.command("picture")
    var picture = rule("Pictures", .archive)
    picture.conditions = [.init(field: .subject, value: "Picture")]
    let rules = Rules([picture])
    let worker = rules.worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.folder("ARCHIVE", in: inbox).first { $0.message.subject == "Itinerary" })
    try await worker.organize(.restore(from: "ARCHIVE"), row, in: inbox)
    try await worker.reconnect()
    let (_, restored) = try await worker.read()
    #expect(restored.messages.map(\.subject) == ["Itinerary"] && restored.synchronizedAt == nil)
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 0)
    #expect(saved.rows.contains { $0.message.subject == "Picture" && $0.message.unread })
    #expect(rules.announced.withLock { $0 }.isEmpty)
  }

  // An app from before Mail Rules quit during its first listing. The person archived a message it had
  // saved, elsewhere or in that app, and took it back after the update.
  @Test(.hangLimit, arguments: [false, true])
  func graphRuleLeavesSavedMailThatReturnsAfterAnInterruptedFirstListing(queued: Bool) async throws
  {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var itinerary = rule("Itinerary", .archive)
    itinerary.conditions = [.init(field: .subject, value: "Itinerary")]
    let now = try Date("2026-09-01T00:05:00Z", strategy: .iso8601)
    await store.raceCommit {
      await store.raceCommit { throw MailboxFailure.unavailable }
    }
    let older = MailboxWorker(
      mailbox: store, profile: "personal", now: { Int64(now.timeIntervalSince1970 * 1000) })
    await #expect(throws: (any Error).self) { try await older.refresh(allowBackfill: { false }) }
    var (base, state) = try await older.read()
    #expect(state.checkpoint.kind == "graph-listing" && state.synchronizedAt == nil)
    #expect(state.messages.contains { $0.subject == "Itinerary" })
    // That app marks an Inbox as listed only after the full round.
    state.checkpoint.lists = nil
    _ = try await store.commit(
      document: String(decoding: JSONEncoder().encode(state), as: UTF8.self),
      expectedRevision: base.revision)
    if queued {
      let inbox = try await older.open(profile: "personal")
      let row = try #require(
        try await snapshot(inbox).rows.first { $0.message.subject == "Itinerary" })
      try await older.organize(.archive, row, in: inbox)
    } else {
      try await store.command("move")
    }
    let worker = Rules([itinerary]).worker(store, now: now)
    let inbox = try await worker.open(profile: "personal")
    try await worker.reconnect()
    let sent = try await snapshot(inbox)
    #expect(sent.rows.contains { $0.message.subject == "Itinerary" } == !queued)
    try await worker.refresh(allowBackfill: { false })
    try await store.command("moveBack")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 0)
    #expect(saved.rows.contains { $0.message.subject == "Itinerary" && $0.message.unread })
  }

  // As `mailThatWasFiledIsNotAnnounced`, for Microsoft.
  @Test(.hangLimit) func graphMailThatWasFiledIsNotAnnounced() async throws {
    let store = try Outlook(messages: 250, pageSize: 300)
    defer { Task { await store.close() } }
    let rules = Rules([rule("Receipts", .archive)])
    let now = try Date("2026-09-01T04:12:00Z", strategy: .iso8601)
    try await rules.worker(store, now: now).refresh(allowBackfill: { false })
    try await store.command("refill")
    await store.raceCommit {
      await store.raceCommit {
        await store.raceCommit { throw MailboxFailure.unavailable }
      }
    }
    let worker = rules.worker(store, now: now)
    await #expect(throws: (any Error).self) {
      try await worker.refresh(allowBackfill: { false })
    }
    #expect(try await worker.read().1.ruleRun?.waiting.map(\.message.subject) == ["New arrival"])
    try await store.command("fileArrival")
    try await rules.worker(store, now: now).refresh(allowBackfill: { false })
    #expect(rules.announced.withLock { $0 }.isEmpty)
  }

  // Each read can take three seconds, and a refresh has a step for every page of every folder.
  @Test(.hangLimit) func aGraphRefreshReadsTheRulesOnce() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    let rules = Rules(nil)
    let worker = rules.worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    rules.reads.withLock { $0 = 0 }
    try await worker.refresh(allowBackfill: { false })
    #expect(rules.reads.withLock { $0 } == 1)
    #expect(rules.announced.withLock { $0 } == ["New arrival"])
  }

  // An app from before Mail Rules saved the Inbox, and then Microsoft forgot what changed.
  @Test(.hangLimit) func graphRulesLeaveMailFromBeforeTheUpdate() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var found = rule("Found", .archive)
    found.conditions = [
      .init(field: .subject, value: "Itinerary"), .init(field: .subject, value: "Arrival"),
    ]
    let now = try Date("2026-09-01T00:05:00Z", strategy: .iso8601)
    try await MailboxWorker(
      mailbox: store, profile: "personal", now: { Int64(now.timeIntervalSince1970 * 1000) }
    ).refresh(allowBackfill: { false })
    try await store.command("expire")
    let worker = Rules([found]).worker(store, now: now)
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 1)
    #expect(saved.rows.contains { $0.message.subject == "Itinerary" && $0.message.unread })
  }

  // Microsoft names only the first sender. The From header names them all.
  @Test(.hangLimit, arguments: [false, true])
  func graphMailOfSeveralSendersMatchesNoSender(several: Bool) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    let worker = Rules([rule("Pat", from: "pat@example.org", .archive)]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    if several { try await store.command("several") }
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snapshot(inbox).pending == (several ? 0 : 1))
  }

  // The synthetic provider names each person "Person" and their address.
  @Test(
    .hangLimit,
    arguments: [("pat@example.org", 1), ("sam@example.org", 1), ("casey", 0), ("person", 0)])
  func graphRuleMatchesTheAddressesInToAndCc(text: String, pending: Int) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    let worker = Rules([addressed(text)]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("cc")
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snapshot(inbox).pending == pending)
  }

  // The message waited for the rules, and the Mac saw the person file it before they could be read, or
  // as they were.
  @Test(.hangLimit, arguments: [false, true])
  func graphRuleLeavesWaitingMailThatReturns(readable: Bool) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [.init(field: .subject, value: "New arrival")]
    let rules = Rules(nil)
    let worker = rules.worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("fileArrival")
    if readable { rules.current.withLock { $0 = [arrival] } }
    try await worker.refresh(allowBackfill: { false })
    rules.current.withLock { $0 = [arrival] }
    try await store.command("returnArrival")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.rows.contains { $0.message.subject == "New arrival" && $0.message.unread })
    #expect(saved.pending == 0)
  }

  // Another device filed the message before the Mac saw it, and then the person took it back. That can
  // also happen while the Mac reads the change.
  @Test(.hangLimit, arguments: [false, true])
  func graphRuleLeavesMailThatWasFiledBeforeItWasSeen(racing: Bool) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [.init(field: .subject, value: "New arrival")]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    await store.raceCommit {
      try await store.command("fileArrival")
      if racing { await store.raceRead("delta") { try await store.command("returnArrival") } }
    }
    try await worker.refresh(allowBackfill: { false })
    if !racing { try await store.command("returnArrival") }
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.rows.contains { $0.message.subject == "New arrival" && $0.message.unread })
    #expect(saved.pending == 0)
  }

  // The app quits after that new list is saved. Another device then does what the rule asks, and the
  // person takes it back.
  @Test(.hangLimit) func graphRulesLeaveMailThatThePersonTookBackDuringANewListing() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [.init(field: .subject, value: "Arrival")]
    let rules = Rules([arrival])
    let now = try Date("2026-09-01T00:05:00Z", strategy: .iso8601)
    try await rules.worker(store, now: now).refresh(allowBackfill: { false })
    try await store.command("expire")
    await store.raceCommit {
      await store.raceCommit { throw MailboxFailure.unavailable }
    }
    await #expect(throws: (any Error).self) {
      try await rules.worker(store, now: now).refresh(allowBackfill: { false })
    }
    try await store.command("returnArrival")
    let worker = rules.worker(store, now: now)
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await worker.reconnect()
    let settled = try await snapshot(inbox)
    #expect(settled.pending == 0)
    #expect(settled.rows.contains { $0.message.subject == "Arrival" })
  }

  // The new list is full without the message, and shows it once newer mail has left. Another device then
  // does what the rule asks, and the person takes it back.
  @Test(.hangLimit) func graphRuleLeavesMailThatRefilledANewListing() async throws {
    let store = try Outlook(messages: 4, pageSize: 250)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [.init(field: .subject, value: "Arrival")]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("expire")
    try await store.command("crowd")
    await store.raceRead("$top=200") {
      await store.raceRead("$top=200") { try await store.command("thin") }
    }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snapshot(inbox).pending == 1)
    try await store.command("fileArrival")
    try await store.command("returnArrival")
    try await worker.reconnect()
    try await worker.refresh(allowBackfill: { false })
    let settled = try await snapshot(inbox)
    #expect(settled.pending == 0)
    #expect(settled.rows.contains { $0.message.subject == "Arrival" && $0.message.unread })
  }

  // Microsoft forgot what changed. Another device files a message between the two lists that follow.
  @Test(.hangLimit) func graphRuleLeavesMailThatLeftDuringANewListing() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .archive)
    arrival.conditions = [.init(field: .subject, value: "Arrival")]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("expire")
    await store.raceCommit { try await store.command("fileArrival") }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await !snapshot(inbox).rows.contains { $0.message.subject == "Arrival" })
    try await store.command("returnArrival")
    try await worker.refresh(allowBackfill: { false })
    let saved = try await snapshot(inbox)
    #expect(saved.pending == 0)
    #expect(saved.rows.contains { $0.message.subject == "Arrival" && $0.message.unread })
  }

  // Microsoft marked the message as read, but the reply was lost. Another device can have moved it, and
  // the person moved it back an hour later.
  @Test(.hangLimit, arguments: [false, true])
  func graphRuleLeavesReadMailThatThePersonTookBack(returned: Bool) async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .read, .move(to: "Projects"))
    arrival.conditions = [.init(field: .subject, value: "New arrival")]
    let worker = Rules([arrival]).worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await store.command("folder")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("lost")
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    if returned { try await store.command("returnArrival") }
    try await worker.reconnect()
    try await worker.refresh(allowBackfill: { false })
    let settled = try await snapshot(inbox)
    #expect(settled.pending == 0)
    #expect(settled.rows.contains { $0.message.subject == "New arrival" } == returned)
  }

  @Test(.hangLimit) func graphRuleMovesAnArrival() async throws {
    let store = try Outlook(messages: 4, pageSize: 50)
    defer { Task { await store.close() } }
    var arrival = rule("Arrivals", .move(to: "Projects"), .read)
    arrival.conditions = [.init(field: .subject, match: .begins, value: "new ARRIVAL")]
    let rules = Rules([arrival])
    // Just before the fixture's mail of that day.
    let worker = rules.worker(
      store, now: try Date("2026-09-01T00:05:00Z", strategy: .iso8601))
    let inbox = try await worker.open(profile: "personal")
    try await store.command("folder")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    let queued = try await snapshot(inbox)
    #expect(!queued.rows.contains { $0.message.subject == "New arrival" })
    #expect(queued.pending == 2)
    try await worker.reconnect()
    try await worker.refresh(allowBackfill: { false })
    let settled = try await snapshot(inbox)
    #expect(settled.pending == 0)
    #expect(!settled.rows.contains { $0.message.subject == "New arrival" })
    #expect(rules.announced.withLock { $0 }.isEmpty)
  }
#endif

@Test(arguments: [
  ("pat@example.org", true), ("pat..lee@localhost", true), ("alerts@[192.0.2.1]", true),
  ("alerts@[IPv6:2001:db8::1]", true), ("[pat@example.org]", false), ("pat@example..org", false),
  ("pat@example.org.", false),
  // Else a sender could match a rule for another sender's address.
  ("\"pat@example.org\"@example.net", false),
  // A combining mark makes one character with what is before it.
  ("\"pat@\u{301}example.org\"@example.net", false), ("\"pat \u{301}lee\"@example.org", false),
  ("\"pat\\\"\u{301}lee\"@example.org", false),
  ("\"\u{301}pat\"\u{301}@example.org", false), ("pat@[192.0.2.1,\u{301}2]", false),
  ("pate\u{301}@example.org", true),
])
func toAndCcReadOnlyPlainAddresses(text: String, valid: Bool) {
  #expect(MailRule.address(text) == (valid ? text : nil))
  #expect(GmailReader.addresses("Pat <\(text)>") == (valid ? [text] : []))
}

// The cached window can lag behind the history, which then knows first that a message left the Inbox.
@Test func graphHistoryDropsTheRecipientsOfMailThatLeft() throws {
  var message = InboxMessage(
    id: "1", thread: nil, sender: "Pat", address: "pat@example.org", subject: "Lunch", preview: "",
    receivedAt: "2026-09-01T00:00:00Z", labels: ["INBOX"], recipients: nil, attachment: nil,
    list: nil)
  message.addressees = ["mara@example.org"]
  let empty = GraphHistory(folders: [.init(folder: "INBOX", history: .init())])
  var left = empty
  left.record("INBOX", ids: ["1"], rows: [])
  func adopting(_ next: GraphHistory, after previous: GraphHistory) -> InboxMessage {
    var state = InboxState(
      messages: [message], checkpoint: .init(kind: "graph-listing"), graphHistory: previous)
    state.adopt(next)
    return state.messages[0]
  }
  #expect(adopting(empty, after: empty).addressees == ["mara@example.org"])
  #expect(adopting(left, after: empty).addressees == nil)
  let folded = adopting(empty, after: left)
  #expect(folded.left == true && folded.addressees == nil)
  // The full window no longer shows mail that waits for the rules.
  var state = InboxState(
    checkpoint: .init(kind: "graph-listing"), graphHistory: empty,
    rules: .init(waiting: [.init(message: message)]))
  state.adopt(left)
  #expect(state.rules?.waiting.isEmpty == true && state.rules?.handled == ["1"])
  // An older build marks the row or only records the change, and keeps what it does not know.
  let owner = MailboxOwner(MacInboxFixture.personal.scope, profile: "personal")
  for marked in [false, true] {
    message.left = marked ? true : nil
    let saved = try InboxState(
      messages: [message], checkpoint: .init(kind: "graph-listing"),
      graphHistory: marked ? empty : left, rules: .init(waiting: [.init(message: message)])
    ).encoded(over: nil)
    #expect(saved.contains("mara@example.org"))
    let opened = try InboxState.decode(saved, owner: owner, graph: true)
    #expect(opened.messages.count == 1 && opened.rules?.waiting.isEmpty == true)
    #expect(try !opened.encoded(over: saved).contains("mara@example.org"))
  }
}

@Test func conditionsMatchWhatTheyName() {
  var message = InboxMessage(
    id: "1", thread: nil, sender: "Apple Support", address: "help@apple.com.example.org",
    subject: "Accepted: Lunch", preview: "", receivedAt: "", labels: ["INBOX"], recipients: nil,
    attachment: nil, list: "team.example.org")
  message.addressees = [
    "pat@example.org", "Mara+Receipts@example.net", "not an address", "[sam@example.org]",
  ]
  func matches(_ conditions: MailRule.Condition..., all: Bool = false) -> Bool {
    var rule = rule("Receipts", .read)
    rule.conditions = conditions
    rule.all = all
    return rule.accepts(message, in: .init(MacInboxFixture.personal.scope))
  }
  // Anyone can choose a display name.
  #expect(!matches(.init(value: "support")))
  #expect(matches(.init(value: "@apple.com")))
  #expect(!matches(.init(match: .equals, value: "help@apple.com")))
  #expect(matches(.init(field: .to, match: .begins, value: "mara+receipts@")))
  #expect(!matches(.init(field: .to, match: .equals, value: "receipts@example.net")))
  #expect(!matches(.init(field: .to, value: "not an")))
  #expect(!matches(.init(field: .to, value: "sam@example.org")))
  // A server quotes the odd dots, and also an address that a sender put before the @.
  message.addressees = ["\"pat..lee\"@example.org", "\"sam@example.org\"@example.net"]
  #expect(matches(.init(field: .to, match: .equals, value: "pat..lee@example.org")))
  #expect(!matches(.init(field: .to, value: "sam@example.org")))
  message.addressees = ["pat@example.org", "Mara+Receipts@example.net"]
  // Each condition can match another recipient.
  #expect(
    matches(.init(field: .to, value: "pat@"), .init(field: .to, value: "mara+"), all: true))
  #expect(matches(.init(field: .subject, match: .begins, value: "accepted:")))
  #expect(!matches(.init(field: .subject, match: .begins, value: "lunch")))
  #expect(matches(.init(field: .list, value: "team.example")))
  #expect(matches(.init(value: "nobody"), .init(field: .list, value: "team")))
  #expect(!matches(.init(value: "nobody"), .init(field: .list, value: "team"), all: true))
  // An empty condition would match all mail.
  #expect(!matches(.init(value: " ")))
}

@MainActor private func device(_ sync: ScenarioPreferences.Sync, at time: Double) -> (
  ScenarioPreferences, PreferenceStore
) {
  let vault = ScenarioPreferences(sync: sync)
  return (
    vault, PreferenceStore(vault, account: MacInboxFixture.personal.scope.account, now: { time })
  )
}

@Test @MainActor func rulesOfTwoDevicesConverge() async throws {
  let sync = ScenarioPreferences.Sync()
  let (_, mac) = device(sync, at: 100)
  let (phoneVault, phone) = device(sync, at: 50)
  var receipts = rule("Receipts", .move(to: "Receipts"))
  let school = rule("School", .archive)
  let replies = rule("Replies", .read)
  for each in [receipts, school, replies] { try await mac.save(each, profile: "default") }
  try await mac.synchronize(.rules, profile: "default")
  try await phone.synchronize(.rules, profile: "default")
  #expect(try await phone.rules(profile: "default") == [receipts, school, replies])
  // The phone's clock is behind, and it is offline for its edits.
  phoneVault.offline = true
  receipts.enabled = false
  try await phone.setRule(receipts.id, enabled: false, profile: "default")
  try await phone.moveRule(replies.id, earlier: true, profile: "default")
  await #expect(throws: SyncFailure.rejected) {
    try await phone.synchronize(.rules, profile: "default")
  }
  try await mac.removeRule(school.id, profile: "default")
  try await mac.synchronize(.rules, profile: "default")
  phoneVault.offline = false
  try await phone.synchronize(.rules, profile: "default")
  try await mac.synchronize(.rules, profile: "default")
  #expect(try await mac.rules(profile: "default") == [receipts, replies])
  #expect(try await phone.rules(profile: "default") == [receipts, replies])
  #expect(try await mac.rules(profile: "work").isEmpty)
}

@Test func aRuleOfANewerAppSurvivesAnEdit() throws {
  let id = UUID()
  let record = """
    {"profile":"work","changes":[{"id":"\(id)","at":1,"enabled":true,"switched":1,"position":1,
    "placed":1,"rule":"{\\"future\\":true}"}]}
    """
  var rules = try MailRules(nil, profile: "work")
  #expect(try rules.merge(record) == nil)
  #expect(rules.rules.isEmpty)
  try rules.set(rule("Receipts", .read), over: nil, at: 2)
  let published = try #require(try rules.merge(record))
  #expect(published.contains("future") && published.contains("alza"))
  // Another Profile's record never mixes in.
  var other = try MailRules(rules.encoded(), profile: "home")
  #expect(other.rules.isEmpty)
  #expect(throws: SyncFailure.changed) { try other.merge(record) }
}

/// Two devices that hold the same rules and are offline.
private func offline(_ rules: [MailRule]) throws -> (mac: MailRules, phone: MailRules) {
  var mac = try MailRules(nil, profile: "work")
  for (index, rule) in rules.enumerated() { try mac.set(rule, over: nil, at: Double(index)) }
  var phone = try MailRules(nil, profile: "work")
  _ = try phone.merge(mac.merge(nil))
  return (mac, phone)
}

private func meet(_ mac: inout MailRules, _ phone: inout MailRules) throws {
  let record = try mac.merge(nil)
  let merged = try phone.merge(record)
  _ = try mac.merge(merged ?? record)
  #expect(mac.rules == phone.rules)
  #expect(try phone.merge(mac.merge(nil)) == nil)
}

@Test func movingARuleNeverTurnsItBackOn() throws {
  let rules = [rule("Receipts", .archive), rule("School", .read), rule("Replies", .read)]
  var (mac, phone) = try offline(rules)
  mac.turn(rules[0].id, on: false, at: 10)
  mac.remove(rules[1].id, at: 10)
  // The phone moves its old copies later.
  phone.move(rules[0].id, earlier: false, at: 20)
  phone.move(rules[1].id, earlier: false, at: 20)
  try meet(&mac, &phone)
  #expect(mac.rules.first { $0.id == rules[0].id }?.enabled == false)
  #expect(!mac.rules.contains { $0.id == rules[1].id })
}

@Test func editsOfTwoDevicesKeepBothTexts() throws {
  let receipts = rule("Receipts", .archive)
  var (mac, phone) = try offline([receipts])
  var onMac = receipts
  onMac.name = "Shopping"
  var onPhone = receipts
  onPhone.actions = [.read]
  mac.turn(receipts.id, on: false, at: 5)
  try mac.set(onMac, over: receipts, at: 10)
  try phone.set(onPhone, over: receipts, at: 20)
  try meet(&mac, &phone)
  // The later edit keeps the rule, which stays off. The other is a rule of its own, also off.
  #expect(mac.rules.count == 2 && mac.rules.allSatisfy { !$0.enabled })
  #expect(mac.rules.first { $0.id == receipts.id }?.actions == [.read])
  let copy = try #require(mac.rules.first { $0.id != receipts.id })
  #expect(copy.name == "Shopping")
  // An edit of the copy is no conflict of its own.
  try mac.set(copy, over: copy, at: 21)
  var shoes = copy
  shoes.name = "Shoes"
  try mac.set(shoes, over: copy, at: 22)
  #expect(Set(mac.rules.map(\.name)) == ["Receipts", "Shoes"])
  try meet(&mac, &phone)
  // Once deleted, it stays deleted.
  phone.remove(copy.id, at: 30)
  try meet(&mac, &phone)
  #expect(mac.rules.map(\.id) == [receipts.id])
  // An edit that saw the other device's is no conflict.
  var renamed = try #require(mac.rules.first)
  renamed.name = "Orders"
  try mac.set(renamed, over: mac.rules.first, at: 40)
  try meet(&mac, &phone)
  #expect(phone.rules.map(\.name) == ["Orders"])
}

@Test func anOpenEditorKeepsWhatSyncBrought() throws {
  let receipts = rule("Receipts", .archive)
  var (mac, phone) = try offline([receipts])
  var onPhone = receipts
  onPhone.name = "Shopping"
  try phone.set(onPhone, over: receipts, at: 10)
  phone.turn(receipts.id, on: false, at: 10)
  try meet(&mac, &phone)
  // The Mac's editor still shows the rule from before.
  var onMac = receipts
  onMac.actions = [.read]
  try mac.set(onMac, over: receipts, at: 20)
  #expect(Set(mac.rules.map(\.name)) == ["Receipts", "Shopping"])
  #expect(mac.rules.allSatisfy { !$0.enabled })
  mac.remove(receipts.id, at: 30)
  #expect(throws: SyncFailure.changed) { try mac.set(onMac, over: receipts, at: 40) }
}

// Both devices add a rule at the end, which gives the two the same place.
@Test func rulesInTheSamePlaceStillMoveOneStep() throws {
  let first = rule("First", .read)
  var (mac, phone) = try offline([first])
  try mac.set(rule("Mac", .read), over: nil, at: 10)
  try phone.set(rule("Phone", .read), over: nil, at: 10)
  try meet(&mac, &phone)
  let before = mac.rules.map(\.name)
  mac.move(first.id, earlier: false, at: 20)
  #expect(mac.rules.map(\.name) == [before[1], "First", before[2]])
  try meet(&mac, &phone)
  mac.move(first.id, earlier: false, at: 30)
  #expect(mac.rules.map(\.name) == [before[1], before[2], "First"])
  try meet(&mac, &phone)
}

// A resumed Mac can refresh its mail before its settings.
@Test @MainActor func rulesWaitUntilAnotherDevicesChangeIsKnown() async throws {
  let sync = ScenarioPreferences.Sync()
  let (macVault, mac) = device(sync, at: 100)
  let (_, phone) = device(sync, at: 200)
  // The other device can have added the first rule.
  macVault.offline = true
  await #expect(throws: SyncFailure.rejected) {
    try await mac.currentRules(profile: "default")
  }
  macVault.offline = false
  #expect(try await mac.currentRules(profile: "default").isEmpty)
  let receipts = rule("Receipts", .archive)
  try await mac.save(receipts, profile: "default")
  try await mac.synchronize(.rules, profile: "default")
  try await phone.synchronize(.rules, profile: "default")
  try await phone.setRule(receipts.id, enabled: false, profile: "default")
  try await phone.synchronize(.rules, profile: "default")
  macVault.offline = true
  await #expect(throws: SyncFailure.rejected) {
    try await mac.currentRules(profile: "default")
  }
  macVault.offline = false
  #expect(try await mac.currentRules(profile: "default").map(\.enabled) == [false])
}

// Another command can hold the session gate, which a cancelled caller still waits for.
@Test(.hangLimit) @MainActor func newMailNeverWaitsLongForTheRules() async throws {
  let (vault, mac) = device(ScenarioPreferences.Sync(), at: 100)
  let (held, release) = AsyncStream.makeStream(of: Void.self)
  vault.beforeAcquire = { await Task { for await _ in held {} }.value }
  await #expect(throws: SyncFailure.rejected) {
    try await mac.currentRules(profile: "default", within: .milliseconds(20))
  }
  release.finish()
}

// The three clocks can agree, such as when all edits follow the same saved version.
@Test func editsOfThreeDevicesAtTheSameTimeConverge() throws {
  let receipts = rule("Receipts", .archive)
  var (mac, phone) = try offline([receipts])
  var pad = try MailRules(nil, profile: "work")
  _ = try pad.merge(mac.merge(nil))
  func rename(_ rules: inout MailRules, _ name: String) throws {
    var edited = receipts
    edited.name = name
    try rules.set(edited, over: receipts, at: 10)
  }
  try rename(&mac, "Shopping")
  try rename(&phone, "Orders")
  try rename(&pad, "Invoices")
  for _ in 0..<3 {
    try meet(&mac, &phone)
    try meet(&phone, &pad)
    try meet(&pad, &mac)
  }
  #expect(mac.rules == phone.rules && phone.rules == pad.rules)
  #expect(mac.rules.map(\.name).sorted() == ["Invoices", "Orders", "Shopping"])
  #expect(mac.rules.filter(\.enabled).map(\.id) == [receipts.id])
}

@Test func aRuleLeavesMailThatThePersonRead() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .move(to: "Work"), .read)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["INBOX"], event: "labelsRemoved")
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("10") == ["INBOX"])
}

// A rule that never marks mail as read cannot have read this message.
@Test func aRetriedMoveLeavesMailThatThePersonRead() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.failWrites(1)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await gmail.change(["10"], to: ["INBOX"], event: "labelsRemoved")
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX"])
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

// A device can be away for longer than Gmail keeps its history.
// Gmail can also forget the history again before the rule's changes are sent.
@Test(arguments: [[.archive], [.read, .archive]] as [[MailRule.Action]], [false, true])
func rulesCatchUpAfterTheHistoryExpires(actions: [MailRule.Action], again: Bool) async throws {
  let gmail = Gmail(count: 2)
  var all = rule("All", from: "@")
  all.actions = actions
  let rules = Rules([all])
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  // The new list begins in one launch and ends in the next.
  await gmail.beforeCommitReply { await gmail.failCommit() }
  _ = try? await rules.worker(gmail).refresh(allowBackfill: { false })
  let saved = try await rules.worker(gmail).read().1
  #expect(saved.ruleRun?.relisting == "personal")
  #expect(await gmail.effects == 0)
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  if again { await gmail.expire() }
  try await worker.reconnect()
  #expect(await gmail.state("10") == (actions.contains(.read) ? [] : ["UNREAD"]))
  #expect(await gmail.effects == actions.count)
}

// The Mac saw the person move the message out of Spam, and then Gmail forgot its history.
@Test func rulesLeaveMailMovedOutOfSpamBeforeTheHistoryExpires() async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt", labels: ["SPAM", "UNREAD"])
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// Another device filed the message before this one saw it, and the person took that back before Gmail
// forgot its history.
@Test func rulesLeaveMailThatReturnsUnseenBeforeTheHistoryExpires() async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// The full Inbox did not show the message that the person moved out of Spam until other mail left.
@Test func rulesLeaveMailMovedOutOfSpamBelowTheSavedInbox() async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt", labels: ["SPAM", "UNREAD"])
  for id in 100..<300 {
    await gmail.deliver(String(id), from: "pat@example.org", subject: "Lunch")
  }
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !worker.read().1.messages.contains { $0.id == "10" })
  await gmail.change((100..<150).map(String.init), to: ["UNREAD"], event: "labelsRemoved")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await worker.read().1.messages.contains { $0.id == "10" })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// The message came as read, and the person marked it as unread before Gmail forgot its history.
@Test func rulesLeaveMailMarkedUnreadBeforeTheHistoryExpires() async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt", labels: ["INBOX"])
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The app quits after that list is saved. Another device then archives the message and the person moves it
// back. With `again`, Gmail has forgotten that too by the next launch.
@Test(arguments: [false, true])
func rulesLeaveMailThatThePersonTookBackDuringANewListing(again: Bool) async throws {
  let gmail = Gmail(count: 2)
  let rules = Rules([rule("Receipts", .archive)])
  try await rules.worker(gmail).refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  await gmail.beforeCommitReply { await gmail.beforeHistory { await gmail.failCommit() } }
  await #expect(throws: (any Error).self) {
    try await rules.worker(gmail).refresh(allowBackfill: { false })
  }
  #expect(try await rules.worker(gmail).read().1.messages.contains { $0.id == "10" })
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  if again { await gmail.expire() }
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  let worker = rules.worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
  #expect(try await worker.read().1.ruleRun?.listed == nil)
}

// The message came into Spam before Gmail's new history began, and the person moved it to the Inbox
// before the Mac listed that.
@Test func rulesLeaveMailMovedOutOfSpamBeforeANewListing() async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("Receipts", .archive)]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt", labels: ["SPAM", "UNREAD"])
  await gmail.deliver("11", from: "info@alza.cz", subject: "Receipt")
  await gmail.expire()
  await gmail.beforeCommitReply {
    await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  }
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
  #expect(await gmail.state("11") == ["UNREAD"])
}

// The Inbox was being listed again when the mailbox moved to another Profile.
@Test func aNewListingBelongsToTheProfileThatBeganIt() async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([]).worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  var state = try await worker.read().1
  for (began, found) in [("work", [String]()), ("personal", ["10"])] {
    state.ruleRun = RuleRun(relisting: began)
    let listed = state.relisted(since: "2000", profile: "personal").map(\.id)
    #expect(listed.filter { $0 == "10" } == found)
    #expect(state.ruleRun?.relisting == nil)
    #expect(state.ruleRun?.handled.contains("10") == found.isEmpty)
  }
}

// An attempt that was not sent and one whose reply was lost look the same after a relaunch, and the
// person can have read the message meanwhile.
@Test(arguments: [false, true]) func aRuleNeverTakesBackAReadThatMayBeThePersons(sent: Bool)
  async throws
{
  let gmail = Gmail(count: 1)
  let rules = Rules([rule("Receipts", .move(to: "Work"), .read)])
  let first = rules.worker(gmail)
  try await first.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await first.refresh(allowBackfill: { false })
  if sent { await gmail.loseReply() } else { await gmail.failWrites(1) }
  await #expect(throws: MailboxFailure.unavailable) { try await first.reconnect() }
  #expect(await gmail.state("10").contains("UNREAD") == !sent)
  await gmail.change(["10"], to: ["INBOX"], event: "labelsRemoved")
  await gmail.failWrite(GmailReply(status: 400, body: ""))
  let worker = rules.worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.reconnect()
  #expect(await gmail.state("10") == ["INBOX"])
  #expect(try await snapshot(inbox).pending == 0)
}

@Test(arguments: [false, true], [false, true])
func discardingARulesChangeDiscardsTheRest(offline: Bool, claimed: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = Rules([rule("Receipts", .move(to: "Work"), .read)]).worker(gmail)
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.failWrites(5)
  for _ in 0..<5 {
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  }
  // Mark as Read takes over the rule's own.
  if claimed { #expect(try await worker.claimRead("10", in: inbox) == .claimed) }
  let blocked = try #require(try await snapshot(inbox).blocked)
  if offline { await gmail.failRequests(.unavailable) }
  try await worker.recover(blocked, .discard)
  await gmail.failRequests(nil)
  try await worker.reconnect()
  let settled = try await snapshot(inbox)
  #expect(settled.pending == 0)
  #expect(settled.rows.contains { $0.message.id == "10" && $0.message.unread })
  #expect(await gmail.effects == 0)
}

// Gmail lists a message that comes back to the Inbox like a new one.
@Test func aRuleLeavesRecentMailOfTheFirstListing() async throws {
  let gmail = Gmail(count: 2)
  let worker = Rules([rule("All", from: "@", .archive)]).worker(gmail)
  await gmail.deliver("10", from: "info@alza.cz", subject: "Receipt")
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["UNREAD"], event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["10"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  try await worker.refresh(allowBackfill: { false })
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("10") == ["INBOX", "UNREAD"])
}

// More mail can come than the saved Inbox holds before the rules can be read. The newest in the
// folder can be an import of old mail.
@Test func imapWaitingMailOutlastsTheSavedInbox() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let owner = MailboxOwner(store.scope, profile: "personal")
  let old = try #require(state.imap?.cache("INBOX")?.messages.first)
  #expect(state.run(nil, on: [old.row], owner: owner, roles: [], choices: [:]).count == 1)
  let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
  state.imap?.mailboxes[0].cache.messages = try (100..<300).map { uid in
    try JSONDecoder().decode(
      IMAPState.Message.self,
      from: Data(
        text.replacing("\"uid\":\(old.uid)", with: "\"uid\":\(uid)")
          .replacing("\"\(old.id)\"", with: "\"7.\(uid).INBOX\"")
          .replacing(
            old.receivedAt,
            with: uid == 299 ? "1970-01-01T00:00:01.000Z" : "2099-01-01T00:00:00.000Z"
          ).utf8))
  }
  state = try #require(state.imap).snapshot()
  #expect(!state.messages.contains { $0.id == old.id })
  // The person is moving another message away, so the full window shows one less.
  let other = try #require(state.imap?.cache("INBOX")?.messages.last)
  try state.imap?.enqueue(.archive, id: UUID(), message: other, owner: owner, choices: [:])
  state = try #require(state.imap).snapshot()
  #expect(state.messages.count == 199)
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [], owner: owner, roles: [],
    choices: [:])
  #expect(state.imap?.pending?.map(\.message.id) == ["7.299.INBOX", old.id])
}

/// The message as the server gives it another UID.
private func copy(
  _ message: IMAPState.Message, uid: UInt32, folder: String = "INBOX", receivedAt: String? = nil
) throws -> IMAPState.Message {
  var row = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
  row["uid"] = uid
  row["folder"] = folder
  row["receivedAt"] = receivedAt ?? message.receivedAt
  row["id"] = "\(message.uidValidity).\(uid).\(folder)"
  return try JSONDecoder().decode(
    IMAPState.Message.self, from: JSONSerialization.data(withJSONObject: row))
}

// The message waited for the rules outside the full Inbox. Another app moved it away and back, which gave
// it another UID.
@Test(arguments: [false, true])
func imapRuleLeavesWaitingMailThatReturns(readable: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let owner = MailboxOwner(store.scope, profile: "personal")
  let first = try #require(state.imap?.cache("INBOX")?.messages.first)
  let returned = try copy(first, uid: 90)
  _ = state.run(nil, on: [first.row], owner: owner, roles: [], choices: [:])
  state.imap?.mailboxes[0].cache.messages = [returned]
  state = try #require(state.imap).snapshot()
  let rules = [rule("Status", from: "pat@example.org", .archive)]
  _ = state.run(
    readable ? rules : nil, on: [returned.row], owner: owner, roles: [], choices: [:])
  if !readable {
    state.settleWaiting(left: [], more: false)
    _ = state.run(rules, on: [], owner: owner, roles: [], choices: [:])
  }
  #expect(state.imap?.pending == nil)
}

// A sender can send the same text twice at once. Without a Message-ID, only the UID tells them apart.
// With `changed`, they wait for the rules and the person marks one as read: the other is still new.
@Test(arguments: [false, true])
func imapRuleTakesTwoMessagesThatLookTheSame(changed: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  var first = try #require(state.imap?.cache("INBOX")?.messages.first)
  first.messageID = nil
  let second = try copy(first, uid: 90)
  state.imap?.mailboxes[0].cache.messages = [second, first]
  let owner = MailboxOwner(store.scope, profile: "personal")
  if changed {
    _ = state.run(nil, on: [second.row, first.row], owner: owner, roles: [], choices: [:])
    try state.imap?.enqueue(.read, id: UUID(), message: first, owner: owner)
    state.settleChanged()
    state.imap?.pending = nil
    state = try #require(state.imap).snapshot()
  }
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)],
    on: changed ? [] : [second.row, first.row], owner: owner, roles: [], choices: [:])
  #expect(state.imap?.pending?.map(\.message.id) == [second.id] + (changed ? [] : [first.id]))
}

// The two came at the same second with the same sender and subject. The first waits for the rules, or the
// rules took it. Only the second surely has a Message-ID.
@Test(arguments: [false, true], [false, true])
func imapRuleTakesMailThatOnlyLooksLikeOtherMail(named: Bool, waits: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  var first = try #require(state.imap?.cache("INBOX")?.messages.first)
  first.messageID = named ? "<first@example.org>" : nil
  first.nameless = named ? nil : true
  var second = try copy(first, uid: 90)
  second.messageID = "<second@example.org>"
  second.nameless = nil
  let owner = MailboxOwner(store.scope, profile: "personal")
  let rules = [rule("Status", from: "pat@example.org", .archive)]
  state.imap?.mailboxes[0].cache.messages = [first]
  _ = state.run(waits ? nil : rules, on: [first.row], owner: owner, roles: [], choices: [:])
  state.imap?.mailboxes[0].cache.messages = [second, first]
  let folders = try #require(state.imap)
  state = folders.snapshot()
  _ = state.run(rules, on: [second.row], owner: owner, roles: [], choices: [:])
  #expect(state.imap?.pending?.map(\.message.id) == [first.id, second.id])
}

// An online search showed new mail before the Inbox did. The person archived it there, and another app
// moved it back, which gave it another UID. With `named`, the search result has its Message-ID.
@Test(arguments: [false, true])
func imapRuleLeavesMailThatThePersonFiledFromASearch(named: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  var first = try #require(state.imap?.cache("INBOX")?.messages.first)
  first.messageID = "<first@example.org>"
  let returned = try copy(first, uid: 90)
  if !named { first.messageID = nil }
  let owner = MailboxOwner(store.scope, profile: "personal")
  state.imap?.mailboxes[0].cache.messages = []
  try state.imap?.enqueue(.archive, id: UUID(), message: first, owner: owner)
  state.settleChanged()
  state.imap?.pending = nil
  state.imap?.mailboxes[0].cache.messages = [returned]
  state = try #require(state.imap).snapshot()
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [returned.row], owner: owner,
    roles: [], choices: [:])
  #expect(state.imap?.pending == nil)
}

// The person moved new mail from Junk into the Inbox. The reply was lost, and they gave up the move before
// a refresh showed that it had worked.
@Test func imapRuleLeavesMailWhoseMoveIntoTheInboxWasDiscarded() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let moved = try #require(state.imap?.cache("INBOX")?.messages.first)
  let owner = MailboxOwner(store.scope, profile: "personal")
  state.imap?.rules = nil
  state.imap?.pending = [
    .init(
      id: UUID().uuidString, action: .init(kind: .move, destination: "INBOX"),
      message: try copy(moved, uid: 90, folder: "Junk"), attempts: 1, owner: owner)
  ]
  state.settleChanged()
  state.imap?.pending = nil
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [moved.row], owner: owner, roles: [],
    choices: [:])
  #expect(state.imap?.pending == nil)
}

// The person moved mail here from another account. Before a refresh shows the copy, another app moves it
// away and back, which gives it another UID. The server need not read the Message-ID as the move did.
// Other mail from the same sender with the same subject is new, also if it came in the same second.
@Test(arguments: [false, true])
func imapRuleLeavesAnImportThatReturns(named: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let first = try #require(state.imap?.cache("INBOX")?.messages.first)
  var returned = try copy(first, uid: 91, receivedAt: "2026-12-14T10:00:05.000Z")
  returned.messageID = named ? "<trip@example.org>" : nil
  returned.nameless = named ? nil : true
  var other = try copy(first, uid: 92, receivedAt: "2026-12-14T10:00:05.000Z")
  other.messageID = "<other@example.org>"
  let original = try copy(first, uid: 1, receivedAt: "2026-12-14T10:00:05.678Z")
  let id = UUID()
  try await worker.expectImport(id, of: original.row, messageID: "trip@example.org")
  try await worker.settleImport(
    id, .uid(90), of: original.row, messageID: "trip@example.org",
    mark: .init(uidValidity: 7, uidNext: 90), in: "INBOX")
  state = try IMAPState.decode(await store.read().document).snapshot()
  state.imap?.mailboxes[0].cache.messages = [other, returned]
  state = try #require(state.imap).snapshot()
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [other.row, returned.row],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  #expect(state.imap?.pending?.map(\.message.id) == [other.id])
}

// The first refresh shows the copy and new mail that looks the same. Neither has a Message-ID that the
// device can read, so only the UID tells them apart.
@Test func imapRuleTakesNewMailThatLooksLikeAnImport() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let first = try #require(state.imap?.cache("INBOX")?.messages.first)
  func look(_ uid: UInt32) throws -> IMAPState.Message {
    var message = try copy(first, uid: uid, receivedAt: "2026-12-14T10:00:05.000Z")
    message.messageID = nil
    message.nameless = true
    return message
  }
  let (moved, new) = (try look(90), try look(91))
  try await worker.settleImport(
    UUID(), .uid(90), of: moved.row, messageID: "trip@example.org",
    mark: .init(uidValidity: 7, uidNext: 90), in: "INBOX")
  state = try IMAPState.decode(await store.read().document).snapshot()
  state.imap?.mailboxes[0].cache.messages = [new, moved]
  state = try #require(state.imap).snapshot()
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [new.row, moved.row],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  #expect(state.imap?.pending?.map(\.message.id) == [new.id])
}

// Another device archived the copy before a refresh could show it. The person moves it back after that
// refresh. With `confirmed` false, the move lost its reply and the person gave it up.
@Test(arguments: [false, true])
func imapRuleLeavesAnImportThatReturnsAfterARefresh(confirmed: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([rule("Status", from: "pat@example.org", .archive)]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  let moved = InboxMessage(
    id: "1", thread: nil, sender: "Pat", address: "pat@example.org", subject: "status", preview: "",
    receivedAt: "2026-12-14T10:00:05.678Z", labels: ["INBOX", "UNREAD"], recipients: nil,
    attachment: nil, list: nil)
  let id = UUID()
  try await worker.expectImport(id, of: moved, messageID: "trip@example.org")
  if confirmed {
    try await worker.settleImport(
      id, .uid(90), of: moved, messageID: "trip@example.org",
      mark: .init(uidValidity: 7, uidNext: 90), in: "INBOX")
  } else {
    try await worker.endImport(id)
  }
  await store.expungeSource()
  await store.reportNext(91)
  let later = Rules([rule("Status", from: "pat@example.org", .archive)])
    .worker(store, now: Date(timeIntervalSince1970: 1_797_242_430))
  try await later.refresh(allowBackfill: { false })
  await store.present("<trip@example.org>", uid: 91, received: 1_797_242_405_000)
  let last = Rules([rule("Status", from: "pat@example.org", .archive)])
    .worker(store, now: Date(timeIntervalSince1970: 1_797_242_460))
  try await last.refresh(allowBackfill: { false })
  try await last.reconnect()
  let state = try IMAPState.decode(await store.read().document)
  #expect(state.cache("INBOX")?.messages.map(\.uid) == [91])
  #expect(await store.moved.isEmpty)
  // New mail still meets the rule.
  await store.present("<new@example.org>", uid: 92, received: 1_797_242_450_000)
  try await last.refresh(allowBackfill: { false })
  try await last.reconnect()
  #expect(await store.moved == ["92 INBOX -> Saved"])
}

// Mail from two senders is being moved here, and the reply was lost. Gmail names both senders and IMAP the
// first. With `searched`, it comes from a Microsoft search, which does not tell that there are two.
@Test(arguments: [false, true])
func imapRuleLeavesAnImportFromSeveralSenders(searched: Bool) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = Rules([]).worker(store)
  try await worker.refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let first = try #require(state.imap?.cache("INBOX")?.messages.first)
  let gmail = Gmail(count: 1)
  await gmail.deliver("10", from: "pat@example.org, sam@example.org", subject: first.subject)
  let source = await gmail.worker()
  try await source.refresh(allowBackfill: { false })
  let listed = try #require(try await source.read().1.messages.first { $0.id == "10" })
  let original = searched ? first.row : listed
  try await worker.expectImport(UUID(), of: original, messageID: "trip@example.org")
  state = try IMAPState.decode(await store.read().document).snapshot()
  state.imap?.mailboxes[0].cache.messages[0].severalSenders = true
  state.imap?.mailboxes[0].cache.messages[0].messageID = searched ? "<trip@example.org>" : nil
  state.imap?.rules?.handled = []
  state = try #require(state.imap).snapshot()
  var subject = rule("Status", .archive)
  subject.conditions = [.init(field: .subject, value: first.subject)]
  _ = state.run(
    [subject], on: state.messages, owner: MailboxOwner(store.scope, profile: "personal"),
    roles: [], choices: [:])
  #expect(state.imap?.pending == nil)
}

// A rule archived a message. The person then moves much other new mail from Junk into the Inbox, and
// another app moves the first message back.
@Test func imapRuleRemembersMailWhileMuchIsMovedIn() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let first = try #require(state.imap?.cache("INBOX")?.messages.first)
  let owner = MailboxOwner(store.scope, profile: "personal")
  let rules = [rule("Status", from: "pat@example.org", .archive)]
  _ = state.run(rules, on: [first.row], owner: owner, roles: [], choices: [:])
  #expect(state.imap?.pending?.count == 1)
  for uid in UInt32(1000)..<1400 {
    var junk = try copy(first, uid: uid, folder: "Junk")
    junk.messageID = "<\(uid)@example.org>"
    state.imap?.pending = [
      .init(
        id: UUID().uuidString, action: .init(kind: .move, destination: "INBOX"), message: junk,
        attempts: 1)
    ]
    state.settleChanged()
    state.imap?.copied(.init(uidValidity: 7, uid: uid))
  }
  state.imap?.pending = nil
  state.ruleRun?.trim()
  let returned = try copy(first, uid: 90)
  state.imap?.mailboxes[0].cache.messages = [returned]
  state = try #require(state.imap).snapshot()
  _ = state.run(rules, on: [returned.row], owner: owner, roles: [], choices: [:])
  #expect(state.imap?.pending == nil)
}

@Test func imapMailOfSeveralSendersMatchesNoSender() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  try await Rules([]).worker(store).refresh(allowBackfill: { false })
  var state = try IMAPState.decode(await store.read().document).snapshot()
  let message = try #require(state.messages.first)
  state.imap?.mailboxes[0].cache.messages[0].severalSenders = true
  _ = state.run(
    [rule("Status", from: "pat@example.org", .archive)], on: [message],
    owner: MailboxOwner(store.scope, profile: "personal"), roles: [], choices: [:])
  #expect(state.imap?.pending == nil)
}
