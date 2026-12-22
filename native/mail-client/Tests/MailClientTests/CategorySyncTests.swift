import Foundation
import MailDomain
@testable import MailEngine
import MailScenarios
import Testing

/// Private Sync's Category records, as the devices of one account see them.
actor CategoryRecords {
  private var records = [String: CollectionRecord]()
  private var clock = 0.0
  private var unreadable = Set<String>()
  private(set) var pushes = 0
  private(set) var reads = 0
  private var reachable = true
  private var revoked = false
  private var losesReplies = false
  private var beforePull: (@Sendable () async -> Void)?
  private var beforePush: (@Sendable () async throws -> Void)?

  func reach(_ reachable: Bool) { self.reachable = reachable }
  func revoke() { revoked = true }
  func loseReplies(_ loses: Bool) { losesReplies = loses }
  func corrupt(_ message: String) { unreadable.insert(message) }
  func beforeNextPull(_ work: @escaping @Sendable () async -> Void) { beforePull = work }
  func beforeNextPush(_ work: @escaping @Sendable () async throws -> Void) { beforePush = work }
  func content(_ message: String) -> String? { records[message]?.content }

  func pull(_ messages: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) {
    let work = beforePull
    beforePull = nil
    await work?()
    if revoked { throw MailboxFailure.deviceRevoked }
    guard reachable, messages.count <= 100 else { throw MailboxFailure.unavailable }
    reads += 1
    return (
      messages.filter { !unreadable.contains($0) }.compactMap { records[$0] },
      messages.filter(unreadable.contains)
    )
  }

  func push(_ content: String, message: String, over stored: CollectionRecord?) async throws
    -> Bool
  {
    let work = beforePush
    beforePush = nil
    try await work?()
    if revoked { throw MailboxFailure.deviceRevoked }
    guard reachable else { throw MailboxFailure.unavailable }
    guard records[message]?.updatedAt == stored?.updatedAt else { return false }
    clock += 1
    pushes += 1
    records[message] = (message, (stored?.version ?? 0) + 1, clock, content)
    if losesReplies { throw MailboxFailure.unavailable }
    return true
  }
}

// Message 10 arrives at `start`; the fixture dates each message by its number of seconds.
private let start: Int64 = 1_797_242_410_000

/// One trusted device, with its own copy of the mailbox.
private struct Device {
  let gmail: Gmail
  let worker: MailboxWorker
  let window: SearchCoordinator

  init(_ records: CategoryRecords, count: Int = 1) async throws {
    let gmail = Gmail(count: count)
    await gmail.share(records)
    try self.init(reopening: gmail)
    try await refresh()
  }

  /// The device after a restart, with what it had saved.
  init(reopening gmail: Gmail) throws {
    self.gmail = gmail
    worker = MailboxWorker(mailbox: gmail, profile: "personal", now: { start })
    window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
  }

  /// An open window lists the mailbox before a refresh ends. Private Sync compares what it shows.
  func refresh() async throws {
    _ = try await window.project(.inboxes)
    try await worker.refresh(allowBackfill: { false })
  }

  func receipt(_ id: String) async {
    await gmail.deliver(
      id, from: "Blue Fern <orders@bluefern.example>", subject: "Your order receipt")
  }

  func categories(_ id: String) async throws -> Set<SystemCategory>? {
    try await window.project(.inboxes).rows.first { $0.message.id == id }?.categories
  }

  func correct(_ id: String, to categories: Set<SystemCategory>) async throws {
    let rows = try await window.project(.inboxes).rows
    try await window.correct(
      try #require(rows.first { $0.message.id == id }).id, to: categories)
    await worker.categorizationEnds()
  }
}

@Test func categoriesAndCorrectionsReachAnotherDevice() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records), phone = try await Device(records)
  await mac.receipt("11")
  try await mac.refresh()
  try await mac.correct("11", to: [.orders, .flights])
  // Mail from before categorization began is Uncategorized until a person changes it.
  try await mac.correct("1", to: [.invites])

  // The phone's own rules would only find Orders.
  await phone.receipt("11")
  let pushes = await records.pushes
  try await phone.refresh()
  #expect(try await phone.categories("11") == [.orders, .flights])
  #expect(try await phone.categories("1") == [.invites])
  #expect(await records.pushes == pushes)

  try await phone.correct("11", to: [.flights])
  try await mac.refresh()
  #expect(try await mac.categories("11") == [.flights])
}

@Test func theFirstSystemCategorizationStandsWhenPrivateSyncWasUnreachable() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records), phone = try await Device(records)
  await mac.gmail.deliver("11", from: "Ada Byron <ada@example.org>", subject: "Lunch on Friday?")
  try await mac.refresh()
  await records.reach(false)
  await phone.receipt("11")
  await phone.receipt("12")
  try await phone.refresh()
  // New mail does not wait for Private Sync.
  #expect(try await phone.categories("11") == [.orders])
  try await phone.correct("11", to: [.orders, .invites])

  await records.reach(true)
  try await phone.refresh()
  #expect(try await phone.categories("11") == [.people, .invites])
  await mac.receipt("12")
  try await mac.refresh()
  #expect(try await mac.categories("11") == [.people, .invites])
  #expect(try await mac.categories("12") == [.orders])
}

@Test func concurrentCorrectionsOnTwoDevicesMergePerCategory() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records), phone = try await Device(records)
  for device in [mac, phone] {
    await device.receipt("11")
    try await device.refresh()
  }
  try await mac.correct("11", to: [.orders, .flights])
  try await phone.refresh()

  // The phone adds Flights again without knowing that the Mac has removed it once more.
  await records.reach(false)
  try await phone.correct("11", to: [.invites])
  try await phone.correct("11", to: [.invites, .flights])
  await records.reach(true)
  try await mac.correct("11", to: [.orders, .people])
  try await phone.refresh()
  try await mac.refresh()
  #expect(try await phone.categories("11") == [.people, .invites])
  #expect(try await mac.categories("11") == [.people, .invites])

  // Having seen both removals, either device can add the Categories again.
  try await phone.correct("11", to: [.people, .invites, .flights, .orders])
  try await mac.refresh()
  #expect(try await mac.categories("11") == [.people, .invites, .flights, .orders])
}

@Test func aCorrectionStoredBetweenReadAndWriteIsMerged() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records), phone = try await Device(records)
  for device in [mac, phone] {
    await device.receipt("11")
    try await device.refresh()
  }
  await records.beforeNextPush { try await mac.correct("11", to: [.orders, .flights]) }
  try await phone.correct("11", to: [.orders, .invites])
  try await phone.refresh()
  try await mac.refresh()
  #expect(try await phone.categories("11") == [.orders, .flights, .invites])
  #expect(try await mac.categories("11") == [.orders, .flights, .invites])
}

@Test func aLostReplyNeverUndoesALaterCorrection() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records)
  await mac.receipt("11")
  try await mac.refresh()
  await records.loseReplies(true)
  try await mac.correct("11", to: [])
  // The stored removal is this person's own, so adding the Category again replaces it.
  await records.reach(false)
  try await mac.correct("11", to: [.orders])
  await records.loseReplies(false)
  await records.reach(true)
  try await mac.refresh()
  #expect(try await mac.categories("11") == [.orders])
  let phone = try await Device(records)
  await phone.receipt("11")
  try await phone.refresh()
  #expect(try await phone.categories("11") == [.orders])

  // The same for a Category that the person had added.
  try await mac.correct("11", to: [.orders, .flights])
  await records.loseReplies(true)
  try await mac.correct("11", to: [.orders])
  await records.reach(false)
  try await mac.correct("11", to: [.orders, .flights])
  await records.loseReplies(false)
  await records.reach(true)
  try await mac.refresh()
  #expect(try await mac.categories("11") == [.orders, .flights])
}

@Test(arguments: [false, true])
func aLostReplyNeverUndoesAnotherDevicesLaterCorrection(restarts: Bool) async throws {
  let records = CategoryRecords()
  let mac = try await Device(records), phone = try await Device(records)
  for device in [mac, phone] {
    await device.receipt("11")
    try await device.refresh()
  }
  await records.loseReplies(true)
  try await mac.correct("11", to: [])
  await records.loseReplies(false)
  try await phone.refresh()
  #expect(try await phone.categories("11") == [])
  try await phone.correct("11", to: [.orders])

  let later = restarts ? try Device(reopening: mac.gmail) : mac
  try await later.refresh()
  try await phone.refresh()
  #expect(try await later.categories("11") == [.orders])
  #expect(try await phone.categories("11") == [.orders])
}

@Test func correctionsToOlderMailKeepArriving() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records, count: 230), phone = try await Device(records, count: 230)
  let shown = try await mac.window.project(.inboxes).rows.map(\.message.id)
  let oldest = try #require(shown.last)
  #expect(shown.count > 100)
  try await mac.refresh()
  for wanted in [Set<SystemCategory>([.invites]), [.flights]] {
    try await phone.correct(oldest, to: wanted)
    for _ in 0..<3 { try await mac.refresh() }
    #expect(try await mac.categories(oldest) == wanted)
  }
}

// A server that never names where a moved message went leaves an unresolved move for each one.
@Test func aPassReadsABoundedShareOfTheMailThatLeft() async throws {
  let records = CategoryRecords()
  let (store, mac, _) = try await imapDevice(records)
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  state.relocations = (1000..<2000).map { .init(from: "7.\($0).INBOX", to: nil) }
  let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
  state.mailboxes[index].cache.departures = (2000..<2200).map { .init(uid: $0) }
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  for _ in 0..<4 { try await mac.refresh(allowBackfill: { false }) }
  let before = await records.reads
  try await mac.refresh(allowBackfill: { false })
  #expect(await records.reads - before <= 4)
}

// Mail that keeps leaving must not hold up later corrections to mail that left before it.
@Test(arguments: [false, true])
func aLateCorrectionFollowsAMoveWhileMailKeepsLeaving(movedHere: Bool) async throws {
  let records = CategoryRecords()
  let (store, mac, _) = try await imapDevice(records)
  let (_, phone, phoneWindow) = try await imapDevice(records)
  let inbox = try await mac.open(profile: "personal")
  _ = try await mac.folder("Saved", in: inbox)
  await mac.categorizationEnds()
  let row = try #require(try await phoneWindow.project(.inboxes).rows.first)
  await store.expungeSource()
  try await mac.refresh(allowBackfill: { false })
  // A restarted Mac never showed the message in the Inbox.
  let restarted = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  let window = try SearchCoordinator(
    account: restarted.scope.account, profile: "personal", workers: [restarted])
  var next: UInt32 = 5000
  // Moves without a destination keep growing by as many as a pass compares again.
  func leave() async throws {
    let uids = next..<(next + (movedHere ? 100 : 1))
    let base = await store.read()
    var state = try IMAPState.decode(base.document)
    let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
    if movedHere {
      state.mailboxes[index].cache.departures = nil
      state.relocations =
        (state.relocations ?? [.init(from: row.message.id, to: nil)])
        + uids.map { .init(from: "7.\($0).INBOX", to: nil) }
    } else {
      state.mailboxes[index].cache.departures?.insert(
        contentsOf: uids.map { .init(uid: $0) }, at: 0)
    }
    _ = try await store.commit(
      document: state.encoded(over: base.document), expectedRevision: base.revision)
    try await restarted.refresh(allowBackfill: { false })
    next = uids.upperBound
  }
  for _ in 0..<3 { try await leave() }
  try await phoneWindow.correct(row.id, to: [.people, .orders])
  await phone.categorizationEnds()
  for _ in 0..<5 { try await leave() }
  let moved = try await window.project(.unified(.archive)).rows
  #expect(moved.map(\.categories) == [[.people, .orders]])
}

@Test func anUnreadableRecordLeavesItsMessageUncategorizedAndIsNeverReplaced() async throws {
  let records = CategoryRecords()
  _ = try await records.push(
    #"{"system":["custom:later"],"added":[],"removed":{},"replaced":[]}"#, message: "11", over: nil)
  _ = try await records.push("sealed with another key", message: "12", over: nil)
  await records.corrupt("12")
  let mac = try await Device(records)
  for id in ["11", "12", "13"] { await mac.receipt(id) }
  try await mac.refresh()
  #expect(try await mac.categories("11") == [])
  #expect(try await mac.categories("12") == [])
  #expect(try await mac.categories("13") == [.orders])
  try await mac.correct("12", to: [.people])
  #expect(try await mac.categories("12") == [.people])
  #expect(await records.content("11")?.contains("custom:later") == true)
  #expect(await records.content("12") == "sealed with another key")
}

@Test func anUnreadableRecordWithdrawsWhatWasCategorizedOffline() async throws {
  let records = CategoryRecords()
  _ = try await records.push(
    #"{"system":["custom:later"],"added":[],"removed":{},"replaced":[]}"#, message: "11", over: nil)
  let mac = try await Device(records)
  await records.reach(false)
  for id in ["11", "12"] { await mac.receipt(id) }
  try await mac.refresh()
  #expect(try await mac.categories("11") == [.orders])
  await records.reach(true)
  try await mac.refresh()
  #expect(try await mac.categories("11") == [])
  #expect(try await mac.categories("12") == [.orders])
  try await mac.refresh()
  #expect(try await mac.categories("11") == [])
  #expect(await records.content("11")?.contains("custom:later") == true)
}

@Test(.timeLimit(.minutes(1))) func aSlowPrivateSyncHoldsUpNoCorrection() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  await records.beforeNextPull { for await _ in gate { break } }
  let rows = try await mac.window.project(.inboxes).rows
  try await mac.window.correct(try #require(rows.first).id, to: [.people])
  let inbox = try await mac.worker.open(profile: "personal")
  _ = try await mac.worker.folder("Label_1", in: inbox)
  #expect(try await mac.categories("1") == [.people])
  #expect(await records.content("1") == nil)
  release.finish()
  await mac.worker.categorizationEnds()
  #expect(await records.content("1") != nil)
}

@Test func categoriesSavedBeforePrivateSyncCarriedThemAreSent() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records)
  _ = try await mac.gmail.commitCategories(
    #"{"version":1,"since":"2026","messages":{"1":{"system":["system:people"],"added":[],"removed":[]},"2":{"system":[],"added":[],"removed":[]}},"pages":[],"moved":{}}"#,
    expectedRevision: mac.gmail.categories().revision)
  try await mac.refresh()
  #expect(await records.content("1")?.contains("system:people") == true)
  #expect(await records.content("2") == nil)
}

@Test func aMovedMessageIsSharedUnderItsNewIdentity() {
  var saved = CategoryAssignments()
  saved.correct("7.1.INBOX", .init(), to: [.people], messageID: "<a@example.org>")
  saved.settle(saved.messages["7.1.INBOX"] ?? .init(), for: "7.1.INBOX")
  #expect(saved.unsent?.isEmpty == true)
  saved.move("7.1.INBOX", to: "9.4.Saved")
  #expect(saved.unsent == ["9.4.Saved"])
  // A record for the earlier place does not bring its entry back.
  saved.receive(.init(added: [.flights]), for: "7.1.INBOX")
  #expect(saved.messages.keys.sorted() == ["9.4.Saved"])
  #expect(saved.messages["9.4.Saved"]?.categories == [.people, .flights])
}

@Test func correctionsMergeAlikeInAnyOrder() {
  typealias Assignment = CategoryAssignments.Assignment
  var original = Assignment()
  original.correct(original, to: [.flights])
  // Two devices remove Flights, then each adds it again knowing only its own removal.
  let removals = (0..<2).map { _ in
    var copy = original
    copy.correct(copy, to: [])
    return copy
  }
  let copies = removals.map { shown in
    var copy = removals[0].merged(with: removals[1])
    copy.correct(shown, to: [.flights])
    #expect(copy.categories == [])
    return copy
  }
  let stale = original
  let last = copies[0].merged(with: copies[1]).merged(with: stale)
  let first = copies[0].merged(with: stale).merged(with: copies[1])
  #expect(copies[0].merged(with: copies[1]).categories == [.flights])
  #expect(last == first && last.categories == [.flights])
  #expect(last.merged(with: last) == last)
}

/// An IMAP device whose message can be archived, which gives it a new identity.
private func imapDevice(_ records: CategoryRecords) async throws -> (
  store: IMAPFixture, worker: MailboxWorker, window: SearchCoordinator
) {
  let store = IMAPFixture()
  await store.allowMoves()
  await store.share(records)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  try await worker.refresh(allowBackfill: { false })
  return (store, worker, window)
}

private func archiveMessage(on worker: MailboxWorker, _ window: SearchCoordinator) async throws {
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.archive)
  try await worker.reconnect()
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Saved", in: inbox)
  await worker.categorizationEnds()
}

@Test func anUnreadableRecordFromBeforeAMoveWithdrawsWhatWasCategorizedOffline() async throws {
  let records = CategoryRecords()
  await records.reach(false)
  let (_, mac, window) = try await imapDevice(records)
  let row = try #require(try await window.project(.inboxes).rows.first)
  #expect(row.categories == [.people])
  await records.reach(true)
  _ = try await records.push("sealed with another key", message: row.message.id, over: nil)
  await records.corrupt(row.message.id)
  await records.reach(false)
  try await archiveMessage(on: mac, window)
  await records.reach(true)
  for _ in 0..<2 {
    try await mac.refresh(allowBackfill: { false })
    let moved = try #require(try await window.project(.unified(.archive)).rows.first)
    #expect(moved.message.id != row.message.id)
    #expect(moved.categories == [])
    #expect(await records.content(moved.message.id) == nil)
  }
}

@Test(.timeLimit(.minutes(1)))
func aCancelledRefreshLeavesACorrectionToTheNextPass() async throws {
  let records = CategoryRecords()
  let mac = try await Device(records)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  let (pulling, started) = AsyncStream.makeStream(of: Void.self)
  await records.beforeNextPull {
    started.finish()
    for await _ in gate {}
  }
  let refresh = Task { try await mac.worker.refresh(allowBackfill: { false }) }
  for await _ in pulling {}
  let row = try #require(try await mac.window.project(.inboxes).rows.first)
  try await mac.window.correct(row.id, to: [.people])
  refresh.cancel()
  release.finish()
  _ = await refresh.result
  await mac.worker.categorizationEnds()
  #expect(await records.content("1") != nil)
}

@Test(arguments: [false, true])
func aCorrectionFollowsAMoveAnotherAppMadeBeforeARestart(namesMessage: Bool) async throws {
  let records = CategoryRecords()
  let (store, mac, _) = try await imapDevice(records)
  let (_, phone, phoneWindow) = try await imapDevice(records)
  let inbox = try await mac.open(profile: "personal")
  _ = try await mac.folder("Saved", in: inbox)
  await mac.categorizationEnds()
  await store.expungeSource()
  try await mac.refresh(allowBackfill: { false })
  // The phone still lists the message in the Inbox.
  let row = try #require(try await phoneWindow.project(.inboxes).rows.first)
  try await phoneWindow.correct(row.id, to: [.people, .invites])
  await phone.categorizationEnds()
  if !namesMessage {
    // A phone that saved the message before it read Message-IDs. The Mac knows this one's.
    let stored = try #require(try await records.pull([row.message.id]).records.first)
    _ = try await records.push(
      #"{"system":["system:people"],"added":["system:invites"],"removed":{},"replaced":[]}"#,
      message: row.message.id, over: stored)
  }

  let restarted = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  let window = try SearchCoordinator(
    account: restarted.scope.account, profile: "personal", workers: [restarted])
  for _ in 0..<2 { try await restarted.refresh(allowBackfill: { false }) }
  let moved = try await window.project(.unified(.archive)).rows
  #expect(moved.map(\.categories) == [[.people, .invites]])
}

@Test func aCorrectionThatLaterNamesItsMessageStartsANewSearchForIt() async throws {
  let records = CategoryRecords()
  let (store, mac, window) = try await imapDevice(records)
  let (_, phone, phoneWindow) = try await imapDevice(records)
  let inbox = try await mac.open(profile: "personal")
  _ = try await mac.folder("Saved", in: inbox)
  await mac.categorizationEnds()
  // The Mac saved the Inbox before it read Message-IDs, so the departure has none.
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let index = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
  state.mailboxes[index].cache.messages[0].messageID = nil
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  let row = try #require(try await phoneWindow.project(.inboxes).rows.first)
  _ = try await records.push(
    #"{"system":["system:people"],"added":["system:invites"],"removed":{},"replaced":[]}"#,
    message: row.message.id, over: try await records.pull([row.message.id]).records.first)
  await store.expungeSource()
  for _ in 0..<2 { try await mac.refresh(allowBackfill: { false }) }
  #expect(
    try await window.project(.unified(.archive)).rows.map(\.categories) != [[.people, .invites]])

  try await phoneWindow.correct(row.id, to: [.people, .orders])
  await phone.categorizationEnds()
  for _ in 0..<2 { try await mac.refresh(allowBackfill: { false }) }
  let moved = try await window.project(.unified(.archive)).rows
  #expect(moved.map(\.categories) == [[.people, .invites, .orders]])
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aRemovedDeviceClosesItsWindows(whileWriting: Bool) async throws {
  let records = CategoryRecords()
  let store = IMAPFixture(account: "removed-\(whileWriting)")
  await store.share(records)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  try await worker.refresh(allowBackfill: { false })
  let row = try #require(try await window.project(.inboxes).rows.first)
  // An open Original Message window has no coordinator of its own.
  let original = Task.immediate { await worker.revocation() }
  if whileWriting {
    await records.beforeNextPush { await records.revoke() }
  } else {
    await records.revoke()
  }
  try await window.correct(row.id, to: [.invites])
  await worker.categorizationEnds()
  await #expect(throws: MailboxFailure.deviceRevoked) { try await window.project(.inboxes) }
  #expect(await original.value)
}

@Test(arguments: [false, true])
func aCorrectionStoredBeforeAMoveWasKnownFollowsTheMessage(moveFirst: Bool) async throws {
  let records = CategoryRecords()
  let (store, mac, macWindow) = try await imapDevice(records)
  let (_, phone, phoneWindow) = try await imapDevice(records)
  func correct() async throws {
    let row = try #require(try await phoneWindow.project(.inboxes).rows.first)
    try await phoneWindow.correct(row.id, to: [.people, .invites])
    await phone.categorizationEnds()
  }
  if !moveFirst { try await correct() }
  try await archiveMessage(on: mac, macWindow)
  if moveFirst { try await correct() }
  // A restarted Mac lists the message only where it is now.
  let restarted = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  let window = try SearchCoordinator(
    account: restarted.scope.account, profile: "personal", workers: [restarted])
  _ = try await window.project(.unified(.archive))
  try await restarted.refresh(allowBackfill: { false })
  let moved = try await window.project(.unified(.archive)).rows
  #expect(moved.map(\.categories) == [[.people, .invites]])
  let id = try #require(moved.first?.message.id)
  #expect(await records.content(id)?.contains("system:invites") == true)
}

@Test @MainActor func mailViewsSyncPerProfileAndSurviveAnotherClientsPublish() async throws {
  let sync = ScenarioPreferences.Sync()
  let phone = ScenarioPreferences(sync: sync)
  let account = MacInboxFixture.personal.scope.account
  let store = PreferenceStore(phone, account: account)
  #expect(try await store.mailViews(profile: "default") == MailViews())
  try await store.selection(
    .importantCategories, profile: "default", setting: .importantCategories([.people, .flights]))
  try await store.selection(
    .mailViewSlots, profile: "default", setting: .mailViewSlots([.promotions, .people]))
  await #expect(throws: SyncFailure.rejected) {
    try await store.selection(
      .mailViewSlots, profile: "default", setting: .mailViewSlots([.people, .people]))
  }
  try await store.synchronize(.inbox, profile: "default")

  // Another client republishes the record with a Category this version does not know.
  let before = try #require(
    try phone.pull(.inbox, account: account.id, profile: "default"))
  let other = before.document.replacing(
    #"["system:promotions","#, with: #"["custom:trips","system:promotions","#)
  #expect(other != before.document)
  #expect(
    try await phone.push(
      .inbox, account: account.id, profile: "default", document: other, over: before))
  let mac = PreferenceStore(ScenarioPreferences(sync: sync), account: account)
  try await mac.synchronize(.inbox, profile: "default")
  #expect(
    try await mac.mailViews(profile: "default")
      == MailViews(important: [.people, .flights], configurable: [.promotions, .people]))
  #expect(try await mac.mailViews(profile: "work") == MailViews())
}
