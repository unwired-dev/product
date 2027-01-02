import Foundation
import MailDomain
@testable import MailEngine
import MailPresentation
import Synchronization
import Testing

// Message 10 arrives at `start`; the fixture dates each message by its number of seconds.
private let start: Int64 = 1_797_242_410_000

/// One device: its mailbox, its clock and its copy of the Product Account's Snoozes.
@MainActor private final class Device {
  let worker: MailboxWorker
  let vault: Collections
  let store: MailCollections
  let window: SearchCoordinator
  private let clock: Clock

  final class Clock: Sendable {
    let time = Mutex(start)
    /// What the clock says next, before `time`.
    let next = Mutex([Int64]())
  }

  private var watch: Task<Void, any Error>?
  private let shown = AsyncStream.makeStream(of: MailboxProjection.self)
  private(set) var latest: MailboxProjection?

  init(_ gmail: Gmail, vault: Collections? = nil, profile: String = "personal") throws {
    let clock = Clock()
    self.clock = clock
    worker = MailboxWorker(
      mailbox: gmail, profile: profile,
      now: {
        clock.next.withLock { $0.isEmpty ? nil : $0.removeFirst() } ?? clock.time.withLock { $0 }
      })
    self.vault = vault ?? Collections(gmail.scope)
    store = MailCollections(self.vault, profile: profile, workers: [worker])
    window = try SearchCoordinator(
      account: gmail.scope.account, profile: profile, workers: [worker])
  }

  /// Keeps the list open, for `next`.
  func open(_ view: MailboxSelection = .inboxes, query: String = "", pages: Int = 0) {
    watch = Task { [window, shown, weak self] in
      try await window.observe(
        view, pins: { [] }, query: query, initialPages: pages, openResult: { nil }
      ) { projection, _ in
        self?.latest = projection
        shown.continuation.yield(projection)
      }
    }
  }

  @discardableResult
  func next(_ matches: (MailboxProjection) -> Bool) async -> MailboxProjection? {
    for await projection in shown.stream where matches(projection) { return projection }
    return nil
  }

  func close() async {
    watch?.cancel()
    try? await watch?.value
    await window.close()
  }

  func wait(until date: Date) {
    clock.time.withLock { $0 = Int64(date.timeIntervalSince1970 * 1000) }
  }

  /// The next look at the clock is the last before `date`.
  func reach(_ date: Date) {
    clock.next.withLock { $0 = [Int64(date.timeIntervalSince1970 * 1000) - 1] }
    wait(until: date)
  }

  func ids(_ view: MailboxSelection, query: String = "") async throws -> [String] {
    try await window.project(view, query: query).rows.map(\.message.id)
  }

  /// The whole Inbox list, older pages included.
  func all() async throws -> [MailboxProjection.Row] {
    let inbox = try await worker.open(profile: "personal")
    return try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: .max).rows
  }

  func row(_ id: String, in view: MailboxSelection = .inboxes) async throws
    -> MailboxProjection.Row
  {
    try await #require(window.project(view).rows.first { $0.message.id == id })
  }
}

private let tonight = Date(timeIntervalSince1970: Double(start) / 1000 + 3600)

@Test @MainActor func snoozedThreadLeavesTheInboxUntilItsTime() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let listed = try await mac.ids(.inboxes)
  let unread = try #require(await mac.worker.savedInbox().unread)
  let effects = await gmail.effects

  try await mac.store.snooze(mac.row("2"), .until(tonight))
  #expect(try await mac.ids(.inboxes) == listed.filter { $0 != "2" })
  #expect(try await mac.ids(.snoozed) == ["2"])
  #expect(try await mac.row("2", in: .snoozed).snooze == .until(tonight))
  #expect(await mac.worker.savedInbox().unread == unread - 1)
  // All Mail and search still list it, and the provider was told nothing.
  #expect(try await mac.ids(.unified(.all)).contains("2"))
  #expect(try await mac.ids(.inboxes, query: "is:unread").contains("2"))
  #expect(await gmail.effects == effects)
  #expect(await gmail.state("2").contains("INBOX"))

  // Another time replaces the first one.
  let later = tonight.addingTimeInterval(3600)
  try await mac.store.snooze(mac.row("2", in: .snoozed), .until(later))
  mac.wait(until: tonight)
  #expect(try await mac.ids(.snoozed) == ["2"])
  mac.wait(until: later)
  #expect(try await mac.ids(.snoozed).isEmpty)
  #expect(try await mac.ids(.inboxes) == listed)
  #expect(await mac.worker.savedInbox().unread == unread)
  await mac.window.close()
}

extension Gmail: SnoozeStore {
  func keep(snoozes: StoredPreferences) { savedSnoozes = snoozes }
  func refuseSnoozes(_ refuses: Bool) { refusesSnoozes = refuses }
  func failSnoozes(_ failure: MailboxFailure?) { snoozeFailure = failure }
  func snoozes() async throws(MailboxFailure) -> StoredPreferences {
    if let snoozeFailure { throw snoozeFailure }
    return savedSnoozes
  }
  func saveSnoozes(_ document: String, expected: Int) async throws(MailboxFailure) -> Int {
    guard !refusesSnoozes else { throw .locked }
    guard savedSnoozes.revision == expected else { throw .conflict }
    savedSnoozes = (expected + 1, document)
    return expected + 1
  }
}

@Test @MainActor func relaunchNeverListsASnoozedThread() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .until(tonight))
  await gmail.keep(snoozes: mac.vault.open(.snoozes))
  await mac.window.close()

  // The first list comes from saved mail, before any refresh or sync.
  let relaunched = try Device(gmail)
  let inbox = try await relaunched.worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let first = try #require(await snapshots.next())
  #expect(first.rows.map(\.message.id).contains("3"))
  #expect(!first.rows.map(\.message.id).contains("2"))
  #expect(try await relaunched.ids(.snoozed) == ["2"])
  await relaunched.window.close()
}

@Test @MainActor func unsnoozedThreadReturnsAtOnce() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let listed = try await mac.ids(.inboxes)
  try await mac.store.snooze(mac.row("2"), .reply)
  #expect(try await mac.row("2", in: .snoozed).snooze == .reply)
  try await mac.store.snooze(mac.row("2", in: .snoozed), nil)
  #expect(try await mac.ids(.inboxes) == listed)
  #expect(try await mac.ids(.snoozed).isEmpty)
  await mac.window.close()
}

@Test(arguments: [nil, tonight]) @MainActor func newMessageEndsTheSnooze(until: Date?)
  async throws
{
  let gmail = Gmail(count: 1)
  await gmail.deliver("2", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  await gmail.deliver("3", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  // Snoozing an earlier message waits for one newer than the whole Thread.
  try await mac.store.snooze(mac.row("2"), until.map(Snooze.until) ?? .reply)
  #expect(try await mac.ids(.inboxes) == ["1"])
  // Snoozed lists the Thread once.
  #expect(try await mac.ids(.snoozed) == ["3"])

  // Another Thread's mail and an own reply, which never reaches the Inbox, change nothing.
  await gmail.deliver("4", from: "jonas@example.org", subject: "Climbing", thread: "gym")
  await gmail.deliver(
    "5", from: "me@example.org", subject: "Lisbon", thread: "trip", labels: ["SENT"])
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["4", "1"])
  #expect(try await mac.ids(.snoozed) == ["3"])

  await gmail.deliver("6", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["6", "4", "3", "2", "1"])
  #expect(try await mac.ids(.snoozed).isEmpty)

  // The end is kept, so a device that has not seen the message yet stops hiding the Thread, and
  // removing the message does not hide it again.
  try await mac.store.synchronizeSnoozes()
  await gmail.change(["6"], to: nil, event: "messagesDeleted")
  let phone = try Device(gmail)
  try await phone.worker.refresh(allowBackfill: { false })
  phone.vault.records = mac.vault.records
  try await phone.store.synchronizeSnoozes()
  #expect(try await phone.ids(.snoozed).isEmpty)
  #expect(try await phone.ids(.inboxes) == ["4", "3", "2", "1"])
  await mac.window.close()
  await phone.window.close()
}

@Test(arguments: [true, false]) @MainActor
func replyArchivedElsewhereBeforeARefreshEndsTheSnooze(inOnePart: Bool) async throws {
  let gmail = Gmail(count: 1)
  for id in ["2", "3"] {
    await gmail.deliver(id, from: "ana@example.org", subject: id, thread: "thread" + id)
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  for id in ["2", "3"] { try await mac.store.snooze(mac.row(id), .reply) }
  await gmail.deliver("4", from: "ana@example.org", subject: "2", thread: "thread2")
  if inOnePart {
    await gmail.archiveAlongsideChange("4")
  } else {
    await gmail.change(["4"], to: ["UNREAD"], event: "labelsRemoved")
  }
  // Mail that a filter archived loses other labels, and was never in the Inbox.
  await gmail.deliver(
    "5", from: "ana@example.org", subject: "3", thread: "thread3", labels: ["UNREAD"])
  await gmail.change(["5"], to: [], event: "labelsRemoved")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["2", "1"])
  #expect(try await mac.ids(.snoozed) == ["3"])
  await mac.close()
}

@Test @MainActor func replyArchivedElsewhereWhileItIsReadEndsTheSnooze() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("2", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  await gmail.deliver("3", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  await gmail.duringMetadata {
    await gmail.change(["3"], to: ["UNREAD"], event: "labelsRemoved")
  }
  for _ in 0...1 { try await mac.worker.refresh(allowBackfill: { false }) }
  #expect(try await mac.ids(.inboxes) == ["2", "1"])
  #expect(try await mac.ids(.snoozed).isEmpty)
  await mac.close()
}

@Test @MainActor func newDraftInTheInboxDoesNotEndTheSnooze() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("2", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  await gmail.deliver(
    "3", from: "me@example.org", subject: "Lisbon", thread: "trip", labels: ["INBOX", "DRAFT"])
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["2"])
  #expect(try await mac.ids(.inboxes) == ["1"])
  await mac.close()
}

// Snoozed lists no draft, so a Thread of drafts alone would be nowhere.
@Test @MainActor func draftInTheInboxOffersNoSnooze() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver(
    "2", from: "me@example.org", subject: "Lisbon", thread: "trip", labels: ["INBOX", "DRAFT"])
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let list = try await mac.window.project(.inboxes)
  #expect(list.rows.filter(list.canSnooze).map(\.message.id) == ["1"])
  await mac.close()
}

@Test @MainActor func ownReplyInTheInboxDoesNotEndTheSnooze() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("2", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  // The person sent themselves a copy, and archives it.
  await gmail.deliver(
    "3", from: "me@example.org", subject: "Lisbon", thread: "trip", labels: ["SENT", "INBOX"])
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["1"])
  await gmail.change(["3"], to: ["SENT"], event: "labelsRemoved")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["1"])
  #expect(try await mac.ids(.snoozed) == ["2"])
  await mac.close()
}

@Test @MainActor func snoozesReachEveryTrustedDevice() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail), phone = try Device(gmail)
  for device in [mac, phone] { try await device.worker.refresh(allowBackfill: { false }) }
  func exchange(_ from: Device, _ to: Device) async throws {
    try await from.store.synchronizeSnoozes()
    to.vault.records = from.vault.records
    try await to.store.synchronizeSnoozes()
    from.vault.records = to.vault.records
  }
  try await mac.store.snooze(mac.row("2"), .until(tonight))
  try await mac.store.snooze(mac.row("3"), .reply)
  // Each Thread has its own record.
  try await exchange(mac, phone)
  #expect(phone.vault.records[.snoozes]?.count == 2)
  #expect(try await phone.ids(.inboxes) == ["1"])
  #expect(try await phone.row("2", in: .snoozed).snooze == .until(tonight))

  // A device that was offline keeps the later of two changes, whichever is sent first.
  let stale = try await mac.row("2", in: .snoozed)
  try await phone.store.snooze(phone.row("2", in: .snoozed), nil)
  try await exchange(mac, phone)
  try await exchange(phone, mac)
  #expect(try await mac.ids(.snoozed) == ["3"])
  let later = tonight.addingTimeInterval(3600)
  try await mac.store.snooze(stale, .until(later))
  try await exchange(phone, mac)
  try await exchange(mac, phone)
  #expect(try await phone.row("2", in: .snoozed).snooze == .until(later))

  // A lost race is reported, and the next pass settles it.
  try await mac.store.snooze(mac.row("2", in: .snoozed), nil)
  mac.vault.rejectNext = true
  await #expect(throws: SyncFailure.changed) { try await mac.store.synchronizeSnoozes() }
  try await exchange(mac, phone)
  #expect(try await phone.ids(.snoozed) == ["3"])

  // A relaunched app hides the saved Snoozes without Private Sync.
  phone.vault.offline = true
  let relaunched = try Device(gmail, vault: phone.vault)
  try await relaunched.worker.refresh(allowBackfill: { false })
  await #expect(throws: MailboxFailure.unavailable) {
    try await relaunched.store.synchronizeSnoozes()
  }
  #expect(try await relaunched.ids(.inboxes) == ["2", "1"])
  for device in [mac, phone, relaunched] { await device.window.close() }
}

@Test(arguments: [nil, tonight]) @MainActor
func newTimeFromADeviceWithOlderMailKeepsTheSnooze(until: Date?) async throws {
  let gmail = Gmail(count: 1, connection: "shared"), earlier = Gmail(count: 1, connection: "shared")
  for mailbox in [gmail, earlier] {
    await mailbox.deliver("2", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  await gmail.deliver("3", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  // The phone did not read the latest message yet.
  let mac = try Device(gmail), phone = try Device(earlier)
  for device in [mac, phone] { try await device.worker.refresh(allowBackfill: { false }) }
  try await mac.store.snooze(mac.row("3"), .until(tonight.addingTimeInterval(3600)))
  try await mac.store.synchronizeSnoozes()
  phone.vault.records = mac.vault.records
  try await phone.store.synchronizeSnoozes()
  try await phone.store.snooze(
    phone.row("2", in: .snoozed), until.map(Snooze.until) ?? .reply)
  try await phone.store.synchronizeSnoozes()
  mac.vault.records = phone.vault.records
  try await mac.store.synchronizeSnoozes()
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.row("3", in: .snoozed).snooze == until.map(Snooze.until) ?? .reply)
  #expect(try await mac.ids(.inboxes) == ["1"])
  await earlier.deliver("3", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  try await phone.worker.refresh(allowBackfill: { false })
  #expect(try await phone.ids(.snoozed) == ["3"])

  // A new message still ends it.
  await gmail.deliver("4", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed).isEmpty)
  for device in [mac, phone] { await device.close() }
}

@Test @MainActor func unreadableSnoozeIsLeftToTheDeviceThatWroteIt() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .until(tonight))
  try await mac.store.synchronizeSnoozes()
  let record = try #require(mac.vault.records[.snoozes]?.first)
  let newer = try #require(record.content).replacing(
    "{", with: #"{"shade":"blue","#, maxReplacements: 1)
  mac.vault.records[.snoozes] = [(record.id, 2, 2, newer)]
  try await mac.store.snooze(mac.row("2", in: .snoozed), nil)
  try await mac.store.synchronizeSnoozes()
  #expect(mac.vault.records[.snoozes]?.first?.content == newer)
  #expect(try await mac.ids(.snoozed).isEmpty)
  await mac.window.close()
}

@Test(.hangLimit) @MainActor func openWindowFollowsASnooze() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let row = try await mac.row("2")
  mac.open()
  func next(_ expected: [String]) async {
    await mac.next { $0.rows.map(\.message.id) == expected }
  }
  await next(["2", "1"])
  // The clock of this device stands still, so only the real time that passes wakes it.
  try await mac.store.snooze(row, .until(Date(timeIntervalSince1970: Double(start) / 1000 + 0.3)))
  await next(["1"])
  mac.wait(until: tonight)
  await next(["2", "1"])
  await mac.close()
}

private let soon = Date(timeIntervalSince1970: Double(start) / 1000 + 0.3)

@Test(.hangLimit) @MainActor func olderPagesListAThreadAgainWhenItsSnoozeEnds() async throws {
  let gmail = Gmail(count: 450)
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  mac.open(pages: 20)
  // Only the history still holds this message.
  let listed = try #require(
    await mac.next { $0.rows.contains { $0.message.id == "20" } && $0.rows.count == 450 })
  let row = try #require(listed.rows.first { $0.message.id == "20" })
  // None of it waits for Unwired's server.
  let server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  try await mac.store.snooze(row, .until(soon))
  await mac.next { $0.rows.count == 449 && !$0.rows.contains { $0.message.id == "20" } }
  mac.wait(until: tonight)
  await mac.next { $0.rows.contains { $0.message.id == "20" } }
  server.open()
  await mac.close()
}

@Test(.hangLimit) @MainActor func openSnoozedFollowsAChangeWhileTheServerIsSlow() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  try await mac.store.snooze(mac.row("3"), .reply)
  mac.open(.snoozed)
  let listed = try #require(await mac.next { $0.rows.count == 2 })
  let row = try #require(listed.rows.first { $0.message.id == "2" })
  let server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  try await mac.store.snooze(row, .until(tonight))
  await mac.next { $0.row(row.id)?.snooze == .until(tonight) }
  try await mac.store.snooze(row, nil)
  await mac.next { $0.rows.map(\.message.id) == ["3"] }
  server.open()
  await mac.close()
}

@Test(.hangLimit) @MainActor func openSearchOfSnoozedFindsWhatIsSnoozedWhileTheServerIsSlow()
  async throws
{
  // Bodies that other tests save in the same account would have this search read its own again.
  let gmail = Gmail(count: 3, account: #function)
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  for id in ["1", "2"] { await gmail.saveBody(id, text: "The timetable") }
  let row = try await mac.row("2"), other = try await mac.row("3")
  try await mac.store.snooze(mac.row("1"), .reply)
  mac.open(.snoozed, query: "timetable")
  await mac.next {
    $0.rows.map(\.message.id) == ["1"] && $0.coverage.first?.searchPending == false
  }
  let server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  // Its body is among those that this search has not asked for. The other one has none.
  try await mac.store.snooze(other, .reply)
  try await mac.store.snooze(row, .reply)
  await mac.next { $0.rows.map(\.message.id).sorted() == ["1", "2"] }
  server.open()
  await mac.close()
}

@Test(.hangLimit) @MainActor func mailSavedDuringASnoozeIsListedAfterTheServersCheck() async throws
{
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  mac.open(pages: 1)
  let listed = try #require(await mac.next { $0.rows.count == 3 })
  let row = try #require(listed.rows.first { $0.message.id == "3" })
  await gmail.deliver("4", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  // A refresh saves new mail while the list is read for the Snooze.
  let server = Gate()
  defer { server.open() }
  await gmail.duringLocalReads { [worker = mac.worker] in
    await gmail.duringLocalReads(nil)
    try? await worker.refresh(allowBackfill: { false })
    await gmail.beforeDeviceCheck { try? await server.hold() }
  }
  try await mac.store.snooze(row, .reply)
  await server.entered()
  #expect(mac.latest?.rows.contains { $0.message.id == "4" } == false)
  server.open()
  await mac.next { $0.rows.map(\.message.id).sorted() == ["1", "2", "4"] }
  await mac.close()
}

@Test(.hangLimit) @MainActor func mailOfAnotherProcessIsListedAfterTheServersCheck() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let row = try await mac.row("3")
  try await mac.store.snooze(mac.row("2"), .reply)
  mac.open()
  await mac.next { $0.rows.count == 2 }
  // Another window shows Snoozed, which reads the saved mail itself.
  let other = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [mac.worker])
  let snoozed = AsyncStream.makeStream(of: [String].self)
  let watch = Task {
    try await other.observe(.snoozed, pins: { [] }, query: "", openResult: { nil }) { shown, _ in
      snoozed.continuation.yield(shown.rows.map(\.message.id))
    }
  }
  for await ids in snoozed.stream where ids == ["2"] { break }
  await gmail.deliver("4", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let process = MailboxWorker(mailbox: gmail, profile: "personal")
  try await process.refresh(allowBackfill: { false })
  let server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  try await mac.store.snooze(row, .reply)
  await mac.next { !$0.rows.contains { $0.message.id == "3" } }
  await server.entered()
  for _ in 0..<100 { await Task.yield() }
  #expect(mac.latest?.rows.map(\.message.id) == ["1"])
  server.open()
  await mac.next { $0.rows.contains { $0.message.id == "4" } }
  watch.cancel()
  try? await watch.value
  await other.close()
  await mac.close()
}

@Test(arguments: [MailboxSelection.snoozed, .inboxes]) @MainActor
func changeOfMailPickedInASearchReachesAllOfASnoozedThread(view: MailboxSelection) async throws {
  let gmail = Gmail(count: 1)
  for id in ["2", "3"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  let picked = try await mac.window.project(view, query: "Lisbon").rows
  try #require(picked.count == 2)
  // The person edits the search before the change is made.
  _ = try await mac.window.project(view, query: "Porto")
  let outcome = try await mac.window.apply(.archive, to: picked) { _ in }
  #expect(outcome.changed == 2 && outcome.failures.isEmpty)
  await mac.close()
}

@Test(.hangLimit) @MainActor func threadReturnsWhenItsTimeComesDuringAnotherChange() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let other = try await mac.row("3")
  try await mac.store.snooze(mac.row("2"), .until(tonight))
  mac.open()
  await mac.next { $0.rows.map(\.message.id).sorted() == ["1", "3"] }
  let save = Gate()
  defer { save.open() }
  mac.vault.nextSave = (save, nil)
  mac.reach(tonight)
  let snoozing = Task { try await mac.store.snooze(other, .reply) }
  await mac.next { $0.rows.map(\.message.id).sorted() == ["1", "2"] }
  save.open()
  try await snoozing.value
  await mac.close()
}

@Test(.hangLimit) @MainActor func openMessageShowsItsNewTime() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .until(tonight))
  mac.open()
  await mac.next { $0.rows.map(\.message.id) == ["1"] }
  let id = try #require(await mac.window.hold("2", thread: false, in: gmail.scope))
  let open = try #require(await mac.next { $0.row(id)?.snooze == .until(tonight) }?.row(id))
  let later = tonight.addingTimeInterval(3600), server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  try await mac.store.snooze(open, .until(later))
  await mac.next { $0.row(id)?.snooze == .until(later) }
  server.open()
  await mac.close()
}

@Test(.hangLimit) @MainActor func badgeLeavesSnoozedMailOut() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .until(soon))
  await gmail.keep(snoozes: mac.vault.open(.snoozes))
  await mac.close()

  // A push launches the app. Nothing has opened or refreshed this mailbox.
  let woken = try Device(gmail, vault: mac.vault)
  let (counts, counted) = AsyncStream.makeStream(of: Int?.self)
  let runtime = RefreshCoordinator(
    outbox: DeliveryFixture().reopen(), workers: [woken.worker], hold: { _ in false },
    release: {}, route: { _ in nil }, reconcile: { counted.yield($0.first?.1) })
  func next(_ expected: Int) async {
    for await count in counts where count == expected { return }
  }
  await runtime.updateNotifications()
  var first = counts.makeAsyncIterator()
  #expect(await first.next() == 2)
  // No refresh follows the due time or a change made here, and neither waits for Unwired's server,
  // not even while a refresh does.
  let answered = try await woken.row("1"), row = try await woken.row("3")
  let server = Gate()
  await gmail.beforeDeviceCheck { try? await server.hold() }
  let checking = Task { await runtime.updateNotifications() }
  await server.entered()
  woken.wait(until: tonight)
  await next(3)
  try await woken.store.snooze(answered, .reply)
  await next(2)
  // The badge follows a change before it is saved, and goes back when it fails.
  let gate = Gate()
  mac.vault.nextSave = (gate, .locked)
  let refused = Task { try await woken.store.snooze(row, .reply) }
  await gate.entered()
  await next(1)
  gate.open()
  await #expect(throws: MailboxFailure.locked) { try await refused.value }
  await next(2)
  // A time that comes while the change is still being saved ends it too.
  let due = tonight.addingTimeInterval(0.1), slow = Gate()
  mac.vault.nextSave = (slow, nil)
  let late = Task { try await woken.store.snooze(row, .until(due)) }
  await slow.entered()
  await next(1)
  woken.wait(until: due)
  await next(2)
  slow.open()
  try await late.value
  server.open()
  await checking.value
  await runtime.updateNotifications()
  counted.finish()
  for await count in counts { #expect(count == 2) }
  runtime.retire()
  await woken.close()
}

@Test @MainActor func endOfASnoozeOutlivesTheMessageThatEndedIt() async throws {
  let gmail = Gmail(count: 2)
  await gmail.deliver("3", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("3"), .reply)
  let saved = mac.vault.open(.snoozes)
  await gmail.keep(snoozes: saved)
  await gmail.deliver("4", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh(allowBackfill: { false })
  try await waitUntil { await gmail.savedSnoozes.revision > saved.revision }
  await mac.close()

  // The app quits without Private Sync, and the reply is deleted elsewhere.
  await gmail.change(["4"], to: nil, event: "messagesDeleted")
  let relaunched = try Device(gmail)
  try await relaunched.worker.refresh(allowBackfill: { false })
  #expect(try await relaunched.ids(.inboxes) == ["3", "2", "1"])
  await relaunched.close()
}

@Test @MainActor func refusedEndOutlivesTheMessageThatEndedIt() async throws {
  let gmail = Gmail(count: 2)
  await gmail.deliver("3", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("3"), .reply)
  let saved = mac.vault.open(.snoozes)
  await gmail.keep(snoozes: saved)
  await gmail.refuseSnoozes(true)
  await gmail.deliver("4", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh(allowBackfill: { false })
  await gmail.change(["4"], to: nil, event: "messagesDeleted")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["3", "2", "1"])
  #expect(await gmail.savedSnoozes.revision == saved.revision)
  await mac.close()

  // Without Private Sync and the reply, only the mailbox knows of the end, and it saves it now.
  let relaunched = try Device(gmail)
  let inbox = try await relaunched.worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  #expect(await snapshots.next()?.rows.map(\.message.id) == ["3", "2", "1"])
  await gmail.refuseSnoozes(false)
  try await relaunched.worker.refresh(allowBackfill: { false })
  try await waitUntil { await gmail.savedSnoozes.revision > saved.revision }
  // The mailbox forgets it once it is saved.
  await gmail.deliver("5", from: "jonas@example.org", subject: "Climbing")
  try await relaunched.worker.refresh(allowBackfill: { false })
  #expect(try await gmail.read().document?.contains("snoozesAnswered") == false)
  #expect(try await relaunched.ids(.inboxes) == ["5", "3", "2", "1"])
  await relaunched.close()
}

@Test(arguments: [false, true]) @MainActor func replyBelowTheNewestMailEndsTheSnooze(
  expired: Bool
) async throws {
  let gmail = Gmail(count: 250)
  await gmail.deliver("300", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  await gmail.deliver(
    "301", from: "jonas@example.org", subject: "Lisbon", thread: "trip", labels: [])
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  try await mac.store.snooze(mac.row("300"), .reply)

  // The reply and more mail than the Inbox window keeps come at once.
  let arrivals = ["301"] + (400..<650).map(String.init)
  await gmail.change(arrivals, to: ["INBOX", "UNREAD"], event: "messagesAdded")
  if expired { await gmail.expire() }
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed).isEmpty)
  let listed = try await mac.all().map(\.message.id)
  #expect(listed.contains("300") && listed.contains("301"))
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func snoozeOfOlderMailWaitsForMailNewerThanItsWholeThread(archiving: Bool) async throws {
  let gmail = Gmail(count: 450)
  for id in ["20", "30"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  let rows = try await mac.all()
  if archiving {
    // A waiting Archive leaves the recent mail one short, which says nothing of older mail.
    await gmail.failRequests(.unavailable)
    let inbox = try await mac.worker.open(profile: "personal")
    let recent = try #require(
      await mac.worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows.first)
    _ = try await mac.worker.archive(recent.source, in: inbox)
  }
  let older = try #require(rows.first { $0.message.id == "20" })
  // The Thread's newest message cannot be told without the older mail.
  await gmail.loseFiles(true)
  await #expect(throws: MailboxFailure.unavailable) { try await mac.store.snooze(older, .reply) }
  await gmail.loseFiles(false)
  #expect(try await mac.all().contains { $0.id == older.id })
  try await mac.store.snooze(older, .reply)
  let document = try #require(mac.vault.open(.snoozes).document)
  #expect(try decode(Snoozes.self, document).snoozes.map(\.message) == ["30"])
  #expect(try await mac.ids(.snoozed) == ["30"])
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func laterUnsnoozeWinsOverASnoozeThatReadsOlderMail(failing: Bool) async throws {
  let gmail = Gmail(count: 450)
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  let row = try #require(await mac.all().first { $0.message.id == "20" })
  let gate = await gmail.holdNextSegment()
  let snoozing = Task { try await mac.store.snooze(row, .reply) }
  await gate.entered()
  // Each change is listed before it is saved.
  func isListed() async throws -> Bool { try await mac.all().contains { $0.id == row.id } }
  #expect(try await !isListed())
  let ending = Task { try await mac.store.snooze(row, nil) }
  try await waitUntil { try await isListed() }
  await gmail.loseFiles(failing)
  gate.open()
  if failing {
    await #expect(throws: MailboxFailure.unavailable) { try await snoozing.value }
    await gmail.loseFiles(false)
  } else {
    try await snoozing.value
  }
  #expect(try await isListed())
  try await ending.value
  #expect(try await isListed())
  #expect(try await mac.ids(.snoozed).isEmpty)
  await mac.close()
}

@Test(arguments: ["4", "6"]) @MainActor
func snoozeKnowsAReplyThatOnlyHistoryHas(reply: String) async throws {
  let gmail = Gmail(count: 2)
  await gmail.deliver("5", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  // It comes after the window was read and before history is, perhaps with an earlier date.
  await gmail.deliver(reply, from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  while try await mac.worker.backfillStep() {}
  try await mac.store.snooze(mac.row("5"), .reply)
  try await mac.worker.refresh()
  #expect(try await mac.ids(.inboxes) == ["2", "1"])
  await gmail.deliver("7", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh()
  #expect(try await Set(mac.ids(.inboxes)) == ["7", reply, "5", "2", "1"])
  await mac.close()
}

@Test @MainActor func snoozedListsAThreadThatLeftTheInbox() async throws {
  let gmail = Gmail(count: 2)
  for id in ["3", "4"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  try await mac.store.snooze(mac.row("4"), .until(tonight))
  // Another client archives it, one message at a time.
  await gmail.change(["4"], to: [], event: "labelsRemoved")
  try await mac.worker.refresh()
  #expect(try await mac.ids(.snoozed) == ["3"])
  await gmail.change(["3"], to: [], event: "labelsRemoved")
  try await mac.worker.refresh()
  #expect(try await mac.ids(.snoozed) == ["4"])
  #expect(try await mac.row("4", in: .snoozed).snooze == .until(tonight))
  #expect(try await Set(mac.ids(.snoozed, query: "lisbon")) == ["3", "4"])
  await gmail.change(["3", "4"], to: ["TRASH"], event: "labelsAdded")
  try await mac.worker.refresh()
  #expect(try await mac.ids(.snoozed).isEmpty)
  await mac.close()
}

@Test @MainActor func snoozedListsAThreadWhoseArchiveWaits() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let inbox = try await mac.worker.open(profile: "personal")
  let row = try #require(
    await mac.worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
      .first { $0.message.id == "2" })
  try await mac.store.snooze(row, .reply)
  // No history has it yet, and Gmail does not answer.
  await gmail.failRequests(.unavailable)
  _ = try await mac.worker.archive(row.source, in: inbox)
  #expect(try await mac.ids(.snoozed) == ["2"])
  // Gmail then confirms it, still before older mail is read.
  await gmail.failRequests(nil)
  try await mac.worker.reconnect()
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(await gmail.state("2").contains("INBOX") == false)
  #expect(try await mac.ids(.snoozed) == ["2"])
  #expect(try await mac.ids(.inboxes) == ["1"])
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["2"])
  await mac.close()
}

@Test @MainActor func snoozedListsWhatNewerMailPushedOutOfTheWindow() async throws {
  let gmail = Gmail(count: 200)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("1"), .reply)
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["1"])
  // All Mail, search and Report Spam have it too.
  #expect(try await mac.ids(.unified(.all)).contains("1"))
  #expect(try await mac.ids(.inboxes, query: "is:unread").contains("1"))
  let inbox = try await mac.worker.open(profile: "personal")
  let snoozed = try await mac.worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
  #expect(try await mac.worker.spamTargets(snoozed, in: inbox).map(\.message.id) == ["1"])
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["1"])
  #expect(try await mac.all().count == 200)
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func snoozedLosesWhatWasDeletedBeforeGmailsHistoryExpired(pushedOut: Bool) async throws {
  let gmail = Gmail(count: 200)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  for id in ["1", "2"] { try await mac.store.snooze(mac.row(id), .reply) }
  for id in ["300", "301"] {
    await gmail.deliver(id, from: "jonas@example.org", subject: "Climbing")
  }
  if pushedOut { try await mac.worker.refresh(allowBackfill: { false }) }
  await gmail.change(["1"], to: nil, event: "messagesDeleted")
  await gmail.expire()
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["2"])
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["2"])
  await mac.close()
}

private enum Asking: CaseIterable { case relaunch, expiry, listing }

/// What Gmail does not say of snoozed mail does not keep new mail out, and is asked again.
@Test(.hangLimit, arguments: Asking.allCases, [false, true]) @MainActor
private func snoozedMailThatGmailCannotReadDoesNotHoldUpTheInbox(
  asking: Asking, deleted: Bool
) async throws {
  let gmail = Gmail(count: 200)
  let vault = Collections(gmail.scope)
  var mac = try Device(gmail, vault: vault)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("1"), .reply)
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  if asking != .listing { try await mac.worker.refresh(allowBackfill: { false }) }
  if asking == .relaunch {
    await gmail.keep(snoozes: vault.open(.snoozes))
    await mac.close()
    mac = try Device(gmail, vault: vault)
    await mac.worker.adopt(snoozes: vault.open(.snoozes))
  } else {
    if deleted { await gmail.change(["1"], to: nil, event: "messagesDeleted") }
    await gmail.expire()
  }
  await gmail.failMetadata(of: "1")
  for id in ["301", "302"] {
    await gmail.deliver(id, from: "jonas@example.org", subject: "Ropes")
    try await mac.worker.refresh(allowBackfill: { false })
    #expect(try await mac.ids(.inboxes).first == id)
    #expect(try await mac.ids(.snoozed) == ["1"])
    #expect(try await gmail.read().document?.contains("unplacedMail") == true)
  }
  if deleted && asking == .relaunch {
    await gmail.change(["1"], to: nil, event: "messagesDeleted")
  }
  await gmail.failMetadata(of: nil)
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == (deleted ? [] : ["1"]))
  #expect(try await gmail.read().document?.contains("unplacedMail") == false)
  await mac.close()
}

/// The downloaded mail is from before Gmail's history expired, and only the new list has the message.
@Test(.hangLimit) @MainActor func snoozedKeepsWhatOnlyGmailsNewListHad() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  while try await mac.worker.backfillStep() {}
  for id in 300..<500 {
    await gmail.deliver("\(id)", from: "jonas@example.org", subject: "Climbing")
  }
  await gmail.expire()
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("300"), .reply)
  for id in ["500", "501", "502"] {
    await gmail.deliver(id, from: "jonas@example.org", subject: "Ropes")
    try await mac.worker.refresh(allowBackfill: { false })
    #expect(try await mac.ids(.snoozed) == ["300"])
  }
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["300"])
  await mac.close()
}

/// The downloaded mail still notes that it left, and only the new list says that it is back.
@Test(.hangLimit, arguments: [["TRASH"], nil]) @MainActor
func snoozedListsWhatReturnedBeforeGmailsHistoryExpired(left: [String]?) async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  while try await mac.worker.backfillStep() {}
  await gmail.change(["2"], to: left, event: left == nil ? "messagesDeleted" : "labelsAdded")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["1"])
  await gmail.change(["2"], to: ["INBOX"], event: "labelsAdded")
  await gmail.expire()
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["2", "1"])
  try await mac.store.snooze(mac.row("2"), .reply)
  #expect(try await mac.ids(.inboxes) == ["1"])
  #expect(try await mac.ids(.snoozed) == ["2"])
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["2"])
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["2"])
  await mac.close()
}

/// Another device restores it, and Gmail does not list the folder that still has it here.
@Test(.hangLimit, arguments: ["TRASH", "SPAM"], [false, true]) @MainActor
func snoozedListsWhatWasRestoredFromAGmailFolderThatCannotBeRead(
  folder: String, downloaded: Bool
) async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  if downloaded { while try await mac.worker.backfillStep() {} }
  await gmail.change(["2"], to: [folder], event: "labelsAdded")
  try await mac.worker.refresh(allowBackfill: { false })
  let inbox = try await mac.worker.open(profile: "personal")
  #expect(try await mac.worker.folder(folder, in: inbox).map(\.message.id) == ["2"])
  await gmail.change(["2"], to: ["INBOX"], event: "labelsAdded")
  await gmail.expire()
  await gmail.failListing(folder)
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["2", "1"])
  try await mac.store.snooze(mac.row("2"), .reply)
  #expect(try await mac.ids(.snoozed) == ["2"])
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["2"])
  #expect(try await mac.ids(.inboxes) == ["1"])
  await gmail.failListing(nil)
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["2"])
  await mac.close()
}

/// Another device trashes it, it is snoozed while this device saves the new list, and Gmail does not
/// say what became of it.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func trashedGmailSnoozedDuringANewListingStaysOutOfTheInbox(savingTheList: Bool) async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let row = try await mac.row("2"), save = Gate()
  defer { save.open() }
  await gmail.change(["2"], to: ["TRASH"], event: "labelsAdded")
  await gmail.expire()
  await gmail.failMetadata(of: "2")
  if savingTheList {
    await gmail.duringCommit { await gmail.duringCommit { try? await save.hold() } }
  } else {
    await gmail.duringCommit { try? await save.hold() }
  }
  let refreshing = Task { try await mac.worker.refresh(allowBackfill: { false }) }
  await save.entered()
  try await mac.store.snooze(row, .reply)
  save.open()
  try await refreshing.value
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(row, nil)
  #expect(try await mac.ids(.inboxes) == ["1"])
  try await mac.store.snooze(row, .reply)
  await gmail.failMetadata(of: nil)
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == [])
  await mac.close()
}

/// The React Native apps save the mailbox again, and JavaScript rounds a large number.
@Test func gmailArrivalsSaveTheirHistoryAsText() throws {
  var state = try InboxState.decode(
    nil, owner: .init(Gmail(count: 1).scope, profile: "personal"), graph: false)
  state.note(
    [UInt64.max, 9_007_199_254_740_993, 7].map {
      GmailArrival(message: "\($0)", thread: "\($0)", history: String($0))
    }, left: [], more: false)
  let text = try state.encoded(over: nil)
  #expect(text.contains(#""history":"18446744073709551615""#))
  #expect(text.contains(#""history":"9007199254740993""#))
  let saved = try JSONDecoder().decode(InboxState.self, from: Data(text.utf8)).gmailArrivals
  #expect(saved?.map(\.message) == ["7", "9007199254740993", "18446744073709551615"])
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func threadSnoozedWhileASaveTakesItsPlaceReturns(relaunched: Bool) async throws {
  let gmail = Gmail(count: 200)
  let vault = Collections(gmail.scope)
  var mac = try Device(gmail, vault: vault)
  try await mac.worker.refresh(allowBackfill: { false })
  let row = try await mac.row("1"), save = Gate()
  defer { save.open() }
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  await gmail.duringCommit { try? await save.hold() }
  let refresh = Task { [worker = mac.worker] in
    try await worker.refresh(allowBackfill: { false })
  }
  await save.entered()
  try await mac.store.snooze(row, .until(tonight))
  save.open()
  try await refresh.value
  #expect(try await mac.ids(.snoozed) == ["1"])
  if relaunched {
    await gmail.keep(snoozes: vault.open(.snoozes))
    await mac.close()
    mac = try Device(gmail, vault: vault)
  } else {
    await gmail.deliver("301", from: "jonas@example.org", subject: "Ropes")
    try await mac.worker.refresh(allowBackfill: { false })
    #expect(try await mac.ids(.snoozed) == ["1"])
  }
  mac.wait(until: tonight)
  if relaunched { await mac.worker.adopt(snoozes: vault.open(.snoozes)) }
  #expect(try await mac.ids(.inboxes).contains("1"))
  await mac.close()
}

/// A mailbox whose oldest message has just lost its place to newer mail. Its Thread is still listed.
/// Bodies that other tests save in the same account would have an open search ask the server again.
@MainActor private func deviceWithoutAPlaceFor(
  _ oldest: String, of listed: String, account: String = #function
) async throws -> (Gmail, Device) {
  let gmail = Gmail(count: 200, account: account)
  for (id, subject) in [(oldest, "Tickets"), (listed, "Lisbon")] {
    await gmail.deliver(id, from: "ana@example.org", subject: subject, thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  // Before it has read the Snoozes, a commit keeps all mail.
  await mac.worker.adopt(snoozes: mac.vault.open(.snoozes))
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  try await mac.worker.refresh(allowBackfill: { false })
  let leaving = await mac.worker.published?.leavingMail?.map(\.id)
  try #require(leaving == [oldest])
  return (gmail, mac)
}

@Test(.hangLimit) @MainActor func messageDeletedWhileItsThreadIsSnoozedStaysDeleted() async throws {
  let (gmail, mac) = try await deviceWithoutAPlaceFor("1", of: "200")
  let row = try await mac.row("200"), server = Gate()
  defer { server.open() }
  await gmail.change(["1"], to: nil, event: "messagesDeleted")
  await gmail.beforeHistory { try? await server.hold() }
  let refresh = Task { try await mac.worker.refresh(allowBackfill: { false }) }
  await server.entered()
  try await mac.store.snooze(row, .reply)
  server.open()
  try await refresh.value
  #expect(try await mac.ids(.snoozed) == ["200"])
  try await mac.store.snooze(mac.row("200", in: .snoozed), nil)
  let inbox = try await mac.ids(.inboxes)
  #expect(inbox.contains("200") && !inbox.contains("1"))
  await mac.close()
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func refusedSnoozeAddsNoMailToTheInbox(openingAWindow: Bool) async throws {
  let (_, mac) = try await deviceWithoutAPlaceFor("1", of: "200")
  let row = try await mac.row("200"), save = Gate()
  let before = try await mac.ids(.inboxes)
  #expect(!before.contains("1"))
  mac.open()
  await mac.next { $0.rows.contains { $0.message.id == "200" } }
  mac.vault.nextSave = (save, .locked)
  let snooze = Task { try await mac.store.snooze(row, .reply) }
  await save.entered()
  await mac.next { !$0.rows.contains { $0.message.id == "200" } }
  if openingAWindow { _ = try await mac.worker.open(profile: "personal") }
  save.open()
  await #expect(throws: MailboxFailure.locked) { try await snooze.value }
  let list = await mac.next { $0.rows.contains { $0.message.id == "200" } }
  #expect(list?.rows.map(\.message.id) == before)
  await mac.close()
}

@Test(.hangLimit) @MainActor func openSearchFindsAllOfAThreadThatIsSnoozedNow() async throws {
  let (gmail, mac) = try await deviceWithoutAPlaceFor("1", of: "200")
  let row = try await mac.row("200")
  mac.open(.snoozed, query: "Tickets")
  await mac.next { $0.rows.isEmpty && $0.coverage.first?.searchPending == false }
  let server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  try await mac.store.snooze(row, .reply)
  await mac.next { $0.rows.map(\.message.id) == ["1"] }
  server.open()
  await mac.close()
}

@Test(.hangLimit) @MainActor func openSearchWithUnreadableHistoryFollowsAnUnsnooze() async throws {
  let gmail = Gmail(count: 3, account: #function)
  for id in ["1", "2"] { await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon") }
  let mac = try Device(gmail)
  try await mac.worker.refresh()
  while try await mac.worker.backfillStep() {}
  for id in ["1", "2"] { try await mac.store.snooze(mac.row(id), .reply) }
  let row = try await mac.row("2", in: .snoozed)
  await gmail.loseFiles(true)
  mac.open(.snoozed, query: "Lisbon")
  let listed = try #require(
    await mac.next { $0.rows.count == 2 && $0.coverage.first?.searchPending == false })
  #expect(listed.coverage.first?.partial == true)
  let server = Gate()
  defer { server.open() }
  await gmail.beforeDeviceCheck { try? await server.hold() }
  try await mac.store.snooze(row, nil)
  await mac.next { $0.rows.map(\.message.id) == ["1"] }
  server.open()
  await mac.close()
}

@Test(.hangLimit) @MainActor func refusedSnoozeAddsNoMailToAListOfOlderPages() async throws {
  let gmail = Gmail(count: 700)
  for id in ["501", "700"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  await mac.worker.adopt(snoozes: mac.vault.open(.snoozes))
  #expect(try await mac.worker.backfillStep())
  mac.open(.unified(.all), pages: 1)
  await mac.next { $0.coverage.first?.revealed == 1 && $0.coverage.first?.listed == true }
  await gmail.deliver("800", from: "jonas@example.org", subject: "Climbing")
  try await mac.worker.refresh(allowBackfill: { false })
  let listed = try #require(await mac.next { $0.rows.contains { $0.message.id == "800" } })
  #expect(!listed.rows.contains { $0.message.id == "501" })
  let leaving = await mac.worker.published?.leavingMail?.map(\.id)
  try #require(leaving == ["501"])

  let row = try #require(listed.rows.first { $0.message.id == "700" }), save = Gate()
  mac.vault.nextSave = (save, .locked)
  let snooze = Task { try await mac.store.snooze(row, .reply) }
  await save.entered()
  await mac.next { $0.rows.contains { $0.message.id == "501" } }
  save.open()
  await #expect(throws: MailboxFailure.locked) { try await snooze.value }
  await mac.next { !$0.rows.contains { $0.message.id == "501" } }
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func mailPushedOutWhileSnoozesAreUnreadableIsKeptOnlyForSnoozed(isSnoozed: Bool) async throws {
  let gmail = Gmail(count: 200)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  if isSnoozed { try await mac.store.snooze(mac.row("1"), .reply) }
  let saved = mac.vault.open(.snoozes)
  await mac.close()

  await gmail.failSnoozes(.locked)
  let relaunched = try Device(gmail)
  for id in ["300", "301"] {
    await gmail.deliver(id, from: "jonas@example.org", subject: "Climbing")
    try await relaunched.worker.refresh(allowBackfill: { false })
    let inbox = try await relaunched.ids(.inboxes)
    #expect(inbox.count == 200 && !inbox.contains("1"))
  }
  await gmail.failSnoozes(nil)
  await gmail.keep(snoozes: saved)
  await gmail.deliver("302", from: "jonas@example.org", subject: "Climbing")
  try await relaunched.worker.refresh(allowBackfill: { false })
  #expect(try await relaunched.ids(.snoozed) == (isSnoozed ? ["1"] : []))
  #expect(try await relaunched.ids(.inboxes).count == 200)
  await relaunched.close()
}

@Test @MainActor func earlierVersionsReadAMailboxWhoseHistoryIsStillRead() async throws {
  let gmail = Gmail(count: 700)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.worker.backfillStep())
  let text = try #require(try await gmail.read().document)
  let document = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
  let history = try #require(document?["history"] as? [String: Any])
  // They refuse a mailbox whose history has a field that they do not know.
  let known: Set = [
    "total", "current", "previous", "changes", "reconcilingThrough", "held", "folding", "bodies",
    "reconciling",
  ]
  #expect(known.isSuperset(of: history.keys))
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func snoozedThreadWithoutAPlaceInTheWindowReturnsAndStays(downloaded: Bool) async throws {
  let gmail = Gmail(count: 200)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("1"), .until(tonight))
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  try await mac.worker.refresh(allowBackfill: { false })
  if downloaded { while try await mac.worker.backfillStep() {} }
  #expect(try await !mac.ids(.inboxes).contains("1"))
  let unread = try #require(await mac.worker.savedInbox().unread)
  mac.wait(until: tonight)
  #expect(try await mac.ids(.inboxes).contains("1"))
  #expect(await mac.worker.savedInbox().unread == unread + 1)
  await gmail.deliver("301", from: "jonas@example.org", subject: "Ropes")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes).contains("1"))
  #expect(await mac.worker.savedInbox().unread == unread + 1)
  // It is listed once, also among the older mail, and leaves as any other mail.
  #expect(try await mac.all().filter { $0.message.id == "1" }.count == 1)
  await gmail.change(["1"], to: [], event: "labelsRemoved")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await !mac.all().contains { $0.message.id == "1" })
  #expect(await mac.worker.savedInbox().unread == unread)
  await mac.close()
}

@Test(arguments: [true, false]) @MainActor
func dueThreadWithoutAPlaceInTheWindowOutlivesARelaunch(pushedOutBefore: Bool) async throws {
  let gmail = Gmail(count: 200)
  let vault = Collections(gmail.scope)
  let mac = try Device(gmail, vault: vault)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("1"), .until(tonight))
  if pushedOutBefore {
    await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
    try await mac.worker.refresh(allowBackfill: { false })
  }
  await gmail.keep(snoozes: vault.open(.snoozes))
  await mac.close()

  // The system refreshes the mail before any window opens.
  let relaunched = try Device(gmail, vault: vault)
  relaunched.wait(until: tonight)
  await gmail.deliver("301", from: "jonas@example.org", subject: "Ropes")
  try await relaunched.worker.refresh(allowBackfill: { false })
  #expect(try await relaunched.ids(.inboxes).contains("1"))
  await relaunched.close()
}

@Test(.hangLimit) @MainActor
func openWindowListsADueThreadThatItsWindowHasNoPlaceFor() async throws {
  let gmail = Gmail(count: 200)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("1"), .until(soon))
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  try await mac.worker.refresh(allowBackfill: { false })
  let unread = try #require(await mac.worker.savedInbox().unread)
  mac.open()
  await mac.next { $0.rows.count == 200 && !$0.rows.contains { $0.message.id == "1" } }
  mac.wait(until: tonight)
  let due = try #require(await mac.next { $0.rows.last?.message.id == "1" })
  #expect(due.rows.count == 201)
  #expect(await mac.worker.savedInbox().unread == unread + 1)
  // The list changes it as any other mail.
  let inbox = try await mac.worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.last)
  #expect(row.message.id == "1")
  _ = try await mac.worker.archive(row, in: inbox)
  await mac.next { $0.rows.count == 200 && !$0.rows.contains { $0.message.id == "1" } }
  await mac.close()
}

@Test @MainActor func snoozedThreadOutlivesItsTrashedMessage() async throws {
  let gmail = Gmail(count: 200)
  for id in ["1", "2"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  try await mac.worker.refresh(allowBackfill: { false })
  let inbox = try await mac.worker.open(profile: "personal")
  let row = try #require(
    try await mac.worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.first)
  #expect(row.message.id == "2")
  // Gmail does not answer, so the change waits.
  await gmail.failRequests(.unavailable)
  try await mac.worker.organize(.trash, row.source, in: inbox)
  #expect(try await mac.ids(.snoozed) == ["1"])
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func snoozedListsWhatNewerMailPushedOutOfAllMail(atOnce: Bool) async throws {
  let gmail = Gmail(count: 200)
  for id in ["1", "2"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  await gmail.change(["1"], to: [], event: "labelsRemoved")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let inbox = try await mac.worker.open(profile: "personal")
  _ = try await mac.worker.folder("ALL_MAIL", in: inbox)
  try await mac.store.snooze(mac.row("2"), .reply)
  await gmail.change(["2"], to: ["TRASH"], event: "labelsAdded")
  for id in ["300", "301"] {
    await gmail.deliver(id, from: "jonas@example.org", subject: "Climbing")
    if !atOnce { try await mac.worker.refresh(allowBackfill: { false }) }
  }
  try await mac.worker.refresh(allowBackfill: { false })
  let all = try await mac.worker.read().1.views?.first { $0.label == "ALL_MAIL" }
  #expect(all?.messages.count == 200 && all?.messages.contains { $0.id == "1" } == false)
  #expect(try await mac.ids(.snoozed) == ["1"])
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["1"])
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func snoozedListsWhatWasArchivedBeforeGmailsHistoryExpired(deleted: Bool) async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  await gmail.change(["2"], to: [], event: "labelsRemoved")
  await gmail.expire()
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["2"])
  #expect(try await mac.ids(.inboxes) == ["1"])
  if deleted { await gmail.change(["2"], to: nil, event: "messagesDeleted") }
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == (deleted ? [] : ["2"]))
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == (deleted ? [] : ["2"]))
  await mac.close()
}

@Test @MainActor func snoozedListsWhatARefillPushedOutOfTheWindow() async throws {
  let gmail = Gmail(count: 200)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let inbox = try await mac.worker.open(profile: "personal")
  try await mac.store.snooze(mac.row("1"), .reply)
  let rows = try await mac.worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
  let archived = try #require(rows.first { $0.message.id == "100" })
  _ = try await mac.worker.archive(archived.source, in: inbox)
  try await mac.worker.reconnect()
  await gmail.deliver("300", from: "jonas@example.org", subject: "Climbing")
  await gmail.deliver("301", from: "jonas@example.org", subject: "Ropes")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == ["1"])
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == ["1"])
  await mac.close()
}

/// An opened All Mail still has what was deleted before Gmail's history expired.
@Test(arguments: [false, true]) @MainActor
func snoozedLosesWhatAllMailHadBeforeGmailsHistoryExpired(returns: Bool) async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  _ = try await mac.worker.folder("ALL_MAIL", in: mac.worker.open(profile: "personal"))
  let row = try await mac.row("2")
  try await mac.store.snooze(row, .reply)
  await gmail.change(["2"], to: nil, event: "messagesDeleted")
  await gmail.expire()
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.snoozed) == [])
  if returns {
    try await mac.store.snooze(row, nil)
    #expect(try await mac.ids(.inboxes) == ["1"])
  }
  while try await mac.worker.backfillStep() {}
  #expect(try await mac.ids(.snoozed) == [])
  await mac.close()
}

private enum Relisting: CaseIterable { case history, save, list, saveOfList }

/// Another device changed the message, and it is snoozed here during a step of the new listing.
@Test(
  .hangLimit,
  arguments: [(false, false), (false, true), (true, false), (true, true)], Relisting.allCases)
@MainActor
private func snoozeDuringANewGmailListingKnowsWhatBecameOfItsMail(
  _ mail: (deleted: Bool, downloaded: Bool), step: Relisting
) async throws {
  let (deleted, downloaded) = mail
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  if downloaded { while try await mac.worker.backfillStep() {} }
  if deleted {
    _ = try await mac.worker.folder("ALL_MAIL", in: mac.worker.open(profile: "personal"))
  }
  let row = try await mac.row("2"), reply = Gate()
  defer { reply.open() }
  await gmail.change(
    ["2"], to: deleted ? nil : [], event: deleted ? "messagesDeleted" : "labelsRemoved")
  await gmail.expire()
  switch step {
  case .history: await gmail.beforeHistory { try? await reply.hold() }
  case .save: await gmail.duringCommit { try? await reply.hold() }
  case .saveOfList:
    await gmail.duringCommit { await gmail.duringCommit { try? await reply.hold() } }
  // Of All Mail, or else of the Inbox.
  case .list where deleted: await gmail.beforePage { try? await reply.hold() }
  case .list: await gmail.duringMetadata { try? await reply.hold() }
  }
  let refreshing = Task { try await mac.worker.refresh(allowBackfill: { false }) }
  await reply.entered()
  try await mac.store.snooze(row, .reply)
  reply.open()
  try await refreshing.value
  #expect(try await mac.ids(.snoozed) == (deleted ? [] : ["2"]))
  #expect(try await mac.ids(.inboxes) == ["1"])
  await mac.close()
}

@Test(.hangLimit) @MainActor
func snoozedListsWhatWasArchivedElsewhereBeforeItWasSnoozed() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let row = try await mac.row("2"), reply = Gate()
  await gmail.change(["2"], to: [], event: "labelsRemoved")
  await gmail.beforeHistory { try? await reply.hold() }
  let refreshing = Task { try await mac.worker.refresh(allowBackfill: { false }) }
  await reply.entered()
  try await mac.store.snooze(row, .reply)
  reply.open()
  try await refreshing.value
  #expect(try await mac.ids(.snoozed) == ["2"])
  #expect(try await mac.ids(.inboxes) == ["1"])
  await mac.close()
}

@Test(arguments: [false, true]) @MainActor
func unreadableSnoozesAreNotAnEmptyList(damaged: Bool) async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  let saved = mac.vault.open(.snoozes)
  await mac.close()

  func fail() async {
    if damaged {
      await gmail.keep(snoozes: (saved.revision + 1, "{"))
    } else {
      await gmail.failSnoozes(.locked)
    }
  }
  func failure(_ device: Device) async throws -> MailboxFailure? {
    try await device.window.project(.snoozed).coverage.first?.snoozeFailure
  }
  await fail()
  let relaunched = try Device(gmail)
  _ = try await relaunched.worker.open(profile: "personal")
  #expect(try await failure(relaunched) == (damaged ? .unavailable : .locked))
  #expect(await relaunched.worker.unreadInbox() == nil)
  // The next refresh reads them again.
  await gmail.failSnoozes(nil)
  await gmail.keep(snoozes: saved)
  try await relaunched.worker.refresh(allowBackfill: { false })
  #expect(try await failure(relaunched) == nil)
  #expect(try await relaunched.ids(.snoozed) == ["2"])
  #expect(await relaunched.worker.unreadInbox() == 1)
  // What was read before stays in force.
  await fail()
  try await relaunched.worker.refresh(allowBackfill: { false })
  #expect(try await failure(relaunched) != nil)
  #expect(try await relaunched.ids(.inboxes) == ["1"])
  #expect(await relaunched.worker.unreadInbox() == 1)
  await relaunched.close()
}

@Test(arguments: [false, true], [false, true])
@MainActor func snoozeThatArrivesAfterItsReplyEnds(archived: Bool, relaunched: Bool) async throws {
  let gmail = Gmail(count: 1)
  // The date of one that stays in the Inbox does not tell that it is new.
  if !archived { await gmail.received("9", at: 4) }
  await gmail.deliver("5", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("5"), .reply)
  try await mac.store.synchronizeSnoozes()
  await mac.close()

  // The phone has the reply before it has the Snooze.
  var phone = try Device(gmail)
  await gmail.deliver("9", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await phone.worker.refresh(allowBackfill: { false })
  await gmail.change(["9"], to: archived ? [] : ["INBOX"], event: "labelsRemoved")
  try await phone.worker.refresh(allowBackfill: { false })
  if relaunched {
    await phone.close()
    phone = try Device(gmail)
    try await phone.worker.refresh(allowBackfill: { false })
  }
  phone.vault.records = mac.vault.records
  try await phone.store.synchronizeSnoozes()
  #expect(try await phone.ids(.inboxes) == (archived ? ["5", "1"] : ["5", "9", "1"]))
  await phone.close()
}

private enum Obstacle: CaseIterable { case none, unreadableHistory, signedOut, signedOutAndLocked }

@Test(arguments: Obstacle.allCases) @MainActor
private func relaunchEndsASnoozeThatOlderMailAnswered(obstacle: Obstacle) async throws {
  let unreadable = obstacle == .unreadableHistory
  func gmail(_ connection: MailboxScope.Connection.ID?, _ thread: [String]) async throws -> Gmail {
    let gmail = Gmail(count: 450, connection: connection)
    for id in thread {
      await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
    }
    let device = try Device(gmail)
    try await device.worker.refresh()
    while try await device.worker.backfillStep() {}
    await device.close()
    return gmail
  }
  let first = try await gmail(nil, ["20"])
  let mac = try Device(first)
  try await mac.store.snooze(#require(mac.all().first { $0.message.id == "20" }), .reply)
  await mac.close()

  // This device has all the mail, with the reply among its older messages, and the Snooze is saved
  // before the app opens.
  let second = try await gmail(first.scope.connection.id, ["20", "30"])
  await second.keep(snoozes: mac.vault.open(.snoozes))
  await second.loseFiles(unreadable)
  // A mailbox that waits for a new sign-in lists its saved mail and saves nothing.
  await second.useCache(obstacle == .signedOut || obstacle == .signedOutAndLocked)
  await second.refuseSnoozes(obstacle == .signedOutAndLocked)
  let phone = try Device(second)
  _ = try await phone.worker.open(profile: "personal")
  if unreadable {
    try await waitUntil { await second.segmentReads > 0 }
    await second.loseFiles(false)
    try await phone.worker.refresh(allowBackfill: { false })
  }
  try await waitUntil { try await phone.ids(.snoozed).isEmpty }
  #expect(try await Set(phone.all().map(\.message.id)).isSuperset(of: ["20", "30"]))
  if obstacle != .signedOutAndLocked {
    try await waitUntil { try await second.snoozes().document?.contains(#""ended":true"#) == true }
  }
  await phone.close()
}

@Test(.hangLimit) @MainActor
func endOfASnoozeIsSavedOnceWhileOtherMailCannotBeRead() async throws {
  func gmail(_ connection: MailboxScope.Connection.ID?, _ thread: [String]) async throws -> Gmail {
    let gmail = Gmail(count: 450, connection: connection)
    for id in thread {
      await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
    }
    let device = try Device(gmail)
    try await device.worker.refresh()
    while try await device.worker.backfillStep() {}
    await device.close()
    return gmail
  }
  let first = try await gmail(nil, ["440"])
  let mac = try Device(first)
  for id in ["20", "440"] {
    try await mac.store.snooze(#require(mac.all().first { $0.message.id == id }), .reply)
  }
  await mac.close()

  let second = try await gmail(first.scope.connection.id, ["440", "445"])
  await second.keep(snoozes: mac.vault.open(.snoozes))
  await second.loseFiles(true)
  await second.refuseSnoozes(true)
  let phone = try Device(second)
  _ = try await phone.worker.open(profile: "personal")
  try await waitUntil { await phone.worker.published?.snoozesAnswered?.count == 1 }
  let saved = try await second.readLocally().revision.number
  try await Task.sleep(for: .milliseconds(300))
  #expect(try await second.readLocally().revision.number == saved)
  await phone.close()
}

@Test @MainActor func newMailWithAnEarlierDateEndsTheSnooze() async throws {
  let gmail = Gmail(count: 1)
  await gmail.received("8", at: 3)
  await gmail.received("9", at: 4)
  await gmail.deliver(
    "8", from: "ana@example.org", subject: "Lisbon", thread: "trip", labels: ["UNREAD"])
  await gmail.deliver("5", from: "ana@example.org", subject: "Lisbon", thread: "trip")
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("5"), .reply)
  // Older mail that another app moves back to the Inbox is not new.
  await gmail.change(["8"], to: ["INBOX", "UNREAD"], event: "labelsAdded")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["1"])
  await gmail.deliver("9", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await mac.ids(.inboxes) == ["5", "9", "8", "1"])
  await mac.close()
}

@Test @MainActor func replyOfTheSameSecondEndsTheSnooze() async throws {
  let gmail = Gmail(count: 1)
  for id in ["2", "3", "4"] { await gmail.received(id, at: 3) }
  for id in ["2", "3"] {
    await gmail.deliver(id, from: "ana@example.org", subject: "Lisbon", thread: "trip")
  }
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  #expect(try await mac.ids(.inboxes) == ["1"])
  await gmail.deliver("4", from: "jonas@example.org", subject: "Lisbon", thread: "trip")
  try await mac.worker.refresh(allowBackfill: { false })
  #expect(try await Set(mac.ids(.inboxes)) == ["1", "2", "3", "4"])
  await mac.close()
}

@Test @MainActor func damagedSavedSearchesDoNotKeepSnoozesFromBeingSent() async throws {
  let mac = try Device(Gmail(count: 2))
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  mac.vault.files[.searches] = (1, "damaged")
  await #expect(throws: (any Error).self) { try await mac.store.synchronize() }
  #expect(mac.vault.records[.snoozes]?.count == 1)
  await mac.close()
}

@Test @MainActor func snoozeStaysWithItsProfileAndConnection() async throws {
  // Snoozed before this device published the connection.
  let gmail = Gmail(count: 2, epoch: nil)
  let id = gmail.scope.connection.id
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  try await mac.store.synchronizeSnoozes()
  #expect(mac.vault.records[.snoozes] == nil)
  await mac.close()

  func inbox(
    _ epoch: String, _ profile: String, _ vault: Collections, former: [String] = []
  ) async throws -> [String] {
    let gmail = Gmail(count: 2, connection: id, epoch: epoch, formerEpochs: former)
    let device = try Device(gmail, vault: vault, profile: profile)
    try await device.worker.refresh(allowBackfill: { false })
    try await device.store.synchronizeSnoozes()
    let ids = try await device.ids(.inboxes)
    await device.close()
    return ids
  }
  // Removing it before it was published and adding it again leaves it no earlier epoch.
  #expect(try await inbox("1", "personal", mac.vault) == ["2", "1"])
  #expect(mac.vault.records[.snoozes] == nil)
  #expect(try await inbox("1", "personal", mac.vault, former: [""]) == ["1"])
  #expect(mac.vault.records[.snoozes]?.count == 1)
  // The saved document and the synchronized record agree.
  let phone = Collections(gmail.scope)
  phone.records = mac.vault.records
  for vault in [mac.vault, phone] {
    #expect(try await inbox("2", "personal", vault) == ["2", "1"])
    #expect(try await inbox("1", "work", vault) == ["2", "1"])
    #expect(try await inbox("1", "personal", vault) == ["1"])
  }
}

@Test @MainActor func snoozeFollowsItsConnectionToThePublishedEpoch() async throws {
  let gmail = Gmail(count: 2, epoch: "provisional")
  let id = gmail.scope.connection.id
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .reply)
  await mac.close()
  func inbox(_ vault: Collections, former: [String] = []) async throws -> [String] {
    let gmail = Gmail(count: 2, connection: id, epoch: "published", formerEpochs: former)
    let device = try Device(gmail, vault: vault)
    try await device.worker.refresh(allowBackfill: { false })
    try await device.store.synchronizeSnoozes()
    let ids = try await device.ids(.inboxes)
    await device.close()
    return ids
  }
  // A connection that was removed and added again knows nothing of its earlier epoch.
  let again = Collections(gmail.scope)
  _ = try await again.save(
    .snoozes, document: #require(mac.vault.open(.snoozes).document), expected: 0)
  #expect(try await inbox(again) == ["2", "1"])
  #expect(try await inbox(mac.vault, former: ["provisional"]) == ["1"])
  // Another device has only ever seen the published one.
  let phone = Collections(gmail.scope)
  phone.records = mac.vault.records
  #expect(try await inbox(phone) == ["1"])
}

@Test @MainActor func passedTimeKeepsTheSnoozeItWouldReplace() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), .until(tonight))
  let row = try await mac.row("2", in: .snoozed)
  let now = Date(timeIntervalSince1970: Double(start) / 1000)
  await #expect(throws: SnoozeTimePassed.self) { try await mac.store.snooze(row, .until(now)) }
  #expect(try await mac.row("2", in: .snoozed).snooze == .until(tonight))
  await mac.close()
}

@Test func changesOfTheSameMomentSettleTheSameWay() {
  func snooze(_ change: String, history: String) -> ThreadSnooze {
    ThreadSnooze(
      connection: "one", epoch: "1", profile: "personal", thread: "t", message: "m",
      receivedAt: "2026-10-12T08:12:00Z", history: history, until: nil, changedAt: 1,
      change: change)
  }
  let mac = snooze("a", history: "7"), phone = snooze("b", history: "8")
  var ended = mac
  ended.ended = true
  // An end takes effect on its own Snooze alone.
  for changes in [[mac, phone, ended], [phone, ended, mac], [ended, mac, phone]] {
    var snoozes = Snoozes()
    snoozes.merge(changes)
    #expect(snoozes.snoozes == [phone])
  }
  var snoozes = Snoozes(snoozes: [ended])
  snoozes.merge([mac])
  #expect(snoozes.snoozes == [ended])
}

@Test func snoozeDocumentKeepsItsFormat() throws {
  let text = #"""
    {"snoozes":[{"beside":["k"],"change":"a","changedAt":1,"connection":"one","epoch":"1",
    "history":"7","message":"m","profile":"personal","receivedAt":"2026-10-12T08:12:00Z","thread":"t","until":2},
    {"change":"b","changedAt":3,"connection":"one","ended":true,"message":"n","profile":"personal",
    "receivedAt":"2026-10-12T08:12:00Z","thread":"u"}]}
    """#
  let saved = try decode(Snoozes.self, text).snoozes
  #expect(saved.map(\.record) == ["one\n1\npersonal\nt", "one\n\npersonal\nu"])
  #expect(saved.map { $0.isActive(at: 1) } == [true, false])
  #expect(saved.map { $0.isActive(at: 2) } == [false, false])
}

@Test @MainActor func snoozeTimesSkipWhatHasPassed() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
  func times(_ day: Int, _ hour: Int) throws -> [String] {
    let now = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: 41)))
    return SnoozeTime.allCases.compactMap { time in
      time.date(after: now, calendar: calendar).map {
        let parts = calendar.dateComponents([.day, .hour, .minute], from: $0)
        return "\(time) \(parts.day ?? 0) \(parts.hour ?? 0):\(parts.minute ?? 0)"
      }
    }
  }
  // Monday morning.
  #expect(
    try times(12, 9) == [
      "laterToday 12 18:0", "tonight 12 21:0", "tomorrow 13 8:0", "weekend 17 9:0",
      "nextWeek 19 8:0",
    ])
  #expect(try times(12, 7).last == "nextWeek 19 8:0")
  #expect(try times(12, 19).first == "tonight 12 21:0")
  #expect(try times(12, 22).first == "tomorrow 13 8:0")
  // On Friday, tomorrow is not yet the weekend's hour, and Saturday offers no weekend.
  #expect(
    try times(16, 22) == ["tomorrow 17 8:0", "weekend 17 9:0", "nextWeek 19 8:0"])
  #expect(try times(17, 22) == ["tomorrow 18 8:0", "nextWeek 19 8:0"])
  // On Sunday, next week starts tomorrow. Clocks go back on 25 October.
  #expect(try times(25, 22) == ["tomorrow 26 8:0"])
  #expect(try times(24, 22) == ["tomorrow 25 8:0", "nextWeek 26 8:0"])
}
