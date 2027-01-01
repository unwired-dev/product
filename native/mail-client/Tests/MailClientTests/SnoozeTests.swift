import Foundation
import MailDomain
@testable import MailEngine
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
  }

  init(_ gmail: Gmail, vault: Collections? = nil) throws {
    let clock = Clock()
    self.clock = clock
    worker = MailboxWorker(
      mailbox: gmail, profile: "personal", now: { clock.time.withLock { $0 } })
    self.vault = vault ?? Collections(gmail.scope)
    store = MailCollections(self.vault, profile: "personal", workers: [worker])
    window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
  }

  func wait(until date: Date) {
    clock.time.withLock { $0 = Int64(date.timeIntervalSince1970 * 1000) }
  }

  func ids(_ view: MailboxSelection, query: String = "") async throws -> [String] {
    try await window.project(view, query: query).rows.map(\.message.id)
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

  try await mac.store.snooze(mac.row("2"), until: tonight)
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
  try await mac.store.snooze(mac.row("2", in: .snoozed), until: later)
  mac.wait(until: tonight)
  #expect(try await mac.ids(.snoozed) == ["2"])
  mac.wait(until: later)
  #expect(try await mac.ids(.snoozed).isEmpty)
  #expect(try await mac.ids(.inboxes) == listed)
  #expect(await mac.worker.savedInbox().unread == unread)
  await mac.window.close()
}

@Test @MainActor func unsnoozedThreadReturnsAtOnce() async throws {
  let gmail = Gmail(count: 3)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  let listed = try await mac.ids(.inboxes)
  try await mac.store.snooze(mac.row("2"), until: nil)
  #expect(try await mac.row("2", in: .snoozed).snooze == .reply)
  try await mac.store.unsnooze(mac.row("2", in: .snoozed))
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
  try await mac.store.snooze(mac.row("2"), until: until)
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
  try await mac.store.snooze(mac.row("2"), until: tonight)
  try await mac.store.snooze(mac.row("3"), until: nil)
  // Each Thread has its own record.
  try await exchange(mac, phone)
  #expect(phone.vault.records[.snoozes]?.count == 2)
  #expect(try await phone.ids(.inboxes) == ["1"])
  #expect(try await phone.row("2", in: .snoozed).snooze == .until(tonight))

  // A device that was offline keeps the later of two changes, whichever is sent first.
  let stale = try await mac.row("2", in: .snoozed)
  try await phone.store.unsnooze(phone.row("2", in: .snoozed))
  try await exchange(mac, phone)
  try await exchange(phone, mac)
  #expect(try await mac.ids(.snoozed) == ["3"])
  let later = tonight.addingTimeInterval(3600)
  try await mac.store.snooze(stale, until: later)
  try await exchange(phone, mac)
  try await exchange(mac, phone)
  #expect(try await phone.row("2", in: .snoozed).snooze == .until(later))

  // A lost race is reported, and the next pass settles it.
  try await mac.store.unsnooze(mac.row("2", in: .snoozed))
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

@Test @MainActor func unreadableSnoozeIsLeftToTheDeviceThatWroteIt() async throws {
  let gmail = Gmail(count: 2)
  let mac = try Device(gmail)
  try await mac.worker.refresh(allowBackfill: { false })
  try await mac.store.snooze(mac.row("2"), until: tonight)
  try await mac.store.synchronizeSnoozes()
  let record = try #require(mac.vault.records[.snoozes]?.first)
  let newer = try #require(record.content).replacing("{", with: #"{"shade":"blue","#, maxReplacements: 1)
  mac.vault.records[.snoozes] = [(record.id, 2, 2, newer)]
  try await mac.store.unsnooze(mac.row("2", in: .snoozed))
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
  let (lists, shown) = AsyncStream.makeStream(of: [String].self)
  let watch = Task {
    try await mac.window.observe(.inboxes, pins: { [] }, openResult: { nil }) { projection, _ in
      shown.yield(projection.rows.map(\.message.id))
    }
  }
  func next(_ expected: [String]) async {
    for await ids in lists where ids == expected { return }
  }
  await next(["2", "1"])
  // The clock of this device stands still, so only the real time that passes wakes it.
  try await mac.store.snooze(row, until: Date(timeIntervalSince1970: Double(start) / 1000 + 0.3))
  await next(["1"])
  mac.wait(until: tonight)
  await next(["2", "1"])
  watch.cancel()
  try? await watch.value
  await mac.window.close()
}

@Test func snoozeDocumentKeepsItsFormat() throws {
  let text = #"""
    {"snoozes":[{"changedAt":1,"connection":"one","message":"m","receivedAt":"2026-10-12T08:12:00Z",
    "thread":"t","until":2},{"changedAt":3,"connection":"one","ended":true,"message":"n",
    "receivedAt":"2026-10-12T08:12:00Z","thread":"u"}]}
    """#
  let saved = try decode(Snoozes.self, text).snoozes
  #expect(saved.map(\.record) == ["one\nt", "one\nu"])
  #expect(saved.map { $0.isActive(at: 1) } == [true, false])
  #expect(saved.map { $0.isActive(at: 2) } == [false, false])
}
