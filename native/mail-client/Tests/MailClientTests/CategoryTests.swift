import Foundation
import MailDomain
@testable import MailEngine
import Testing

// Message 10 arrives at `start`; the fixture dates each message by its number of seconds.
private let start: Int64 = 1_797_242_410_000

private func worker(_ gmail: Gmail) -> MailboxWorker {
  MailboxWorker(mailbox: gmail, profile: "personal", now: { start })
}

private func inbox(_ workers: MailboxWorker...) async throws -> MailboxProjection {
  let window = try SearchCoordinator(
    account: workers[0].scope.account, profile: "personal", workers: workers)
  let projection = try await window.project(.inboxes)
  await window.close()
  return projection
}

private func categories(_ projection: MailboxProjection) -> [String: Set<SystemCategory>] {
  Dictionary(uniqueKeysWithValues: projection.rows.map { ($0.message.id, $0.categories) })
}

private let receipt = (from: "Blue Fern <orders@bluefern.example>", subject: "Your order receipt")

@Test func categorizesOnlyNewMailOnDevice() async throws {
  let gmail = Gmail(count: 3)
  await gmail.deliver("4", from: receipt.from, subject: receipt.subject)
  let first = worker(gmail)
  try await first.refresh(allowBackfill: { false })
  #expect(categories(try await inbox(first)).values.allSatisfy(\.isEmpty))
  // Downloaded history also records mail outside the Inbox.
  try await first.backfillStep()

  await gmail.deliver("11", from: receipt.from, subject: receipt.subject)
  await gmail.deliver("12", from: "Ada Byron <ada@example.org>", subject: "Lunch on Friday?")
  await gmail.deliver(
    "13", from: "Sky Air <booking@skyair.example>",
    subject: "Flight itinerary, boarding pass and payment receipt")
  await gmail.deliver(
    "14", from: "me@example.org", subject: "Lunch on Friday?", labels: ["SENT", "Label_2"])
  await gmail.deliver(
    "15", from: "me@example.org", subject: "Note to self", labels: ["SENT", "INBOX", "UNREAD"])
  // A shared mailbox is no person, and nothing here says what it sent.
  await gmail.deliver("16", from: "Info <info@bluefern.example>", subject: "An update")
  // Old mail that returns to the Inbox is not new.
  await gmail.change(["2"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  try await first.refresh(allowBackfill: { false })
  let expected: [String: Set<SystemCategory>] = [
    "1": [], "2": [], "3": [], "4": [], "11": [.orders], "12": [.people],
    "13": [.flights, .orders], "15": [], "16": [],
  ]
  #expect(categories(try await inbox(first)) == expected)
  #expect(try await !#require(gmail.categories().document).contains(#""14""#))
  // A new process reads the saved Categories without a provider request.
  await gmail.failRequests(.unavailable)
  #expect(categories(try await inbox(worker(gmail))) == expected)
  #expect(await gmail.bodyRequests == 0)
}

@Test func aCorrectionBeforeTheFirstSyncLeavesOlderMailUncategorized() async throws {
  let gmail = Gmail(count: 1)
  await gmail.deliver("4", from: receipt.from, subject: receipt.subject)
  try await worker(gmail).refresh(allowBackfill: { false })
  await gmail.forgetCategories()
  let offline = MailboxWorker(mailbox: gmail, profile: "personal", now: { 0 })
  let window = try SearchCoordinator(
    account: offline.scope.account, profile: "personal", workers: [offline])
  let row = try #require(try await window.project(.inboxes).rows.first { $0.message.id == "1" })
  try await window.correct(row.id, to: [.orders])

  // The receipt arrived after the correction, but before this first synchronization.
  let next = worker(gmail)
  try await next.refresh(allowBackfill: { false })
  #expect(categories(try await inbox(next)) == ["1": [.orders], "4": []])
  await gmail.deliver("11", from: receipt.from, subject: receipt.subject)
  try await next.refresh(allowBackfill: { false })
  #expect(categories(try await inbox(next))["11"] == [.orders])
}

@Test func readsOnlyASavedBodyWhenTheRestIsNotEnough() async throws {
  let gmail = Gmail(count: 1)
  let worker = worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  for id in ["11", "12"] {
    await gmail.deliver(id, from: "No Reply <noreply@bluefern.example>", subject: "An update")
  }
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  let before = try await window.project(.inboxes)
  #expect(categories(before)["11"] == [] && categories(before)["12"] == [])
  #expect(await gmail.bodyRequests == 0)

  // Opening the message saves its body, which the next pass may read.
  await gmail.supplyMessage(
    #"{"id":"11","threadId":"11","payload":{"mimeType":"text/plain","body":{"size":43,"data":"\#(Data("Thank you for your order. Order number 4417".utf8).base64EncodedString())"}}}"#
  )
  _ = try await window.reader(try #require(before.rows.first { $0.message.id == "11" }).id)
  let opened = await gmail.bodyRequests, checked = await gmail.checkedBodyReads
  try await worker.refresh(allowBackfill: { false })
  let after = categories(try await window.project(.inboxes))
  #expect(after["11"] == [.orders] && after["12"] == [])
  #expect(await gmail.bodyRequests == opened)
  // Categorizing asks no server, not even whether this device is still trusted.
  #expect(await gmail.checkedBodyReads == checked)
}

@Test func aCorrectionOutlivesLaterPassesAndMergesWithAnotherWriter() async throws {
  let gmail = Gmail(count: 1)
  let first = worker(gmail), second = worker(gmail)
  try await first.refresh(allowBackfill: { false })
  await gmail.deliver("11", from: receipt.from, subject: receipt.subject)
  await gmail.deliver("12", from: receipt.from, subject: receipt.subject)
  try await first.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: [first])
  let other = try SearchCoordinator(
    account: second.scope.account, profile: "personal", workers: [second])
  func id(_ message: String, _ window: SearchCoordinator) async throws -> MailboxProjection.ID {
    try #require(try await window.project(.inboxes).rows.first { $0.message.id == message }).id
  }
  let old = try await id("1", other), new = try await id("11", window)
  // Offline, and each from what its own process last read.
  await gmail.failRequests(.unavailable)
  try await window.correct(new, to: [.people, .flights])
  try await other.correct(old, to: [.invites])
  await gmail.failRequests(nil)
  try await first.refresh(allowBackfill: { false })
  let saved = categories(try await inbox(worker(gmail)))
  #expect(saved == ["1": [.invites], "11": [.people, .flights], "12": [.orders]])
  // A refresh also shows the other writer's correction where nothing was written.
  #expect(categories(try await inbox(first)) == saved)
}

@Test func concurrentCorrectionsOfOneMessageMergePerCategory() async throws {
  let gmail = Gmail(count: 1)
  let first = worker(gmail), second = worker(gmail)
  try await first.refresh(allowBackfill: { false })
  await gmail.deliver("11", from: receipt.from, subject: receipt.subject)
  try await first.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: [first])
  let other = try SearchCoordinator(
    account: second.scope.account, profile: "personal", workers: [second])
  func id(in window: SearchCoordinator) async throws -> MailboxProjection.ID {
    try #require(try await window.project(.inboxes).rows.first { $0.message.id == "11" }).id
  }
  // Both show Orders. Neither sees the other's choice before its own.
  let shown = try await id(in: window), stale = try await id(in: other)
  try await window.correct(shown, to: [.people])
  try await window.correct(try await id(in: window), to: [.people, .flights])
  try await window.correct(try await id(in: window), to: [.people])
  try await other.correct(stale, to: [.orders, .invites, .flights])
  // Both additions stay, Orders stays removed, and so does Flights, which the second writer had
  // not seen removed.
  #expect(categories(try await inbox(worker(gmail)))["11"] == [.people, .invites])
  // Having seen the removal, the person can add Orders again.
  try await other.correct(try await id(in: other), to: [.people, .invites, .orders])
  try await first.refresh(allowBackfill: { false })
  #expect(categories(try await inbox(first))["11"] == [.people, .invites, .orders])

  // Both see Orders removed. One adds and removes it again before the other adds it.
  try await window.correct(try await id(in: window), to: [.people])
  try await second.refresh(allowBackfill: { false })
  let removed = try await id(in: other)
  try await window.correct(try await id(in: window), to: [.people, .orders])
  try await window.correct(try await id(in: window), to: [.people])
  try await other.correct(removed, to: [.people, .orders])
  #expect(categories(try await inbox(worker(gmail)))["11"] == [.people])
}

@Test func categorizesNewMailThatOnlyDownloadedHistoryHolds() async throws {
  let gmail = Gmail(count: 1)
  // Every listed message is new to this connection.
  let worker = MailboxWorker(mailbox: gmail, profile: "personal", now: { 0 })
  await gmail.deliver("1", from: "Ada Byron <ada@example.org>", subject: "Lunch on Friday?")
  await gmail.deliver("4", from: receipt.from, subject: receipt.subject, labels: ["Label_1"])
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  func archived() async throws -> [String: Set<SystemCategory>] {
    categories(try await window.savedMail(.unified(.archive)))
  }
  #expect(try await archived() == ["4": [.orders]])
  // A page is read once, also by the next process.
  let reopened = MailboxWorker(mailbox: gmail, profile: "personal", now: { 0 })
  let reads = await gmail.segmentReads
  try await reopened.refresh(allowBackfill: { false })
  #expect(await gmail.segmentReads == reads)
}

@Test func aFailedWriteLeavesHistoryMailToTheNextPass() async throws {
  let gmail = Gmail(count: 1)
  let worker = MailboxWorker(mailbox: gmail, profile: "personal", now: { 0 })
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver("4", from: receipt.from, subject: receipt.subject, labels: ["Label_1"])
  // This one waits for a body, so its page stays open.
  await gmail.deliver(
    "5", from: "No Reply <noreply@bluefern.example>", subject: "An update", labels: ["Label_1"])
  await gmail.failNextCategoryCommit()
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  func archived() async throws -> MailboxProjection {
    try await window.savedMail(.unified(.archive))
  }
  #expect(categories(try await archived()) == ["4": [], "5": []])
  #expect(try await archived().coverage.first?.categoryFailure == .unavailable)
  try await worker.refresh(allowBackfill: { false })
  #expect(categories(try await archived()) == ["4": [.orders], "5": []])
  #expect(try await archived().coverage.first?.categoryFailure == nil)

  // Its body is saved by the next launch, but it is in Trash before that launch categorizes.
  let body = CachedBody(
    version: 2, id: "5", text: "Thank you for your order. Order number 4417", html: nil,
    excluded: nil, images: nil, attachments: [])
  try await gmail.cache(
    String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "5", protectedIDs: [],
    revision: gmail.read().revision)
  await gmail.change(["5"], to: ["TRASH"], event: "labelsAdded")
  try await MailboxWorker(mailbox: gmail, profile: "personal", now: { 0 })
    .refresh(allowBackfill: { false })
  #expect(try await !#require(gmail.categories().document).contains(#""5""#))
}

@Test func countsIncludeMailBeforeAHistoryPageExists() async throws {
  let gmail = Gmail(count: 1)
  await gmail.change(["1"], to: ["TRASH"], event: "messagesAdded")
  let worker = worker(gmail)
  try await worker.refresh()
  await gmail.deliver(
    "11", from: receipt.from, subject: receipt.subject, labels: ["Label_1", "UNREAD"])
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  let saved = try await window.savedMail(.unified(.archive))
  #expect(saved.unreadThreads(in: .init())[.category(.orders)] == 1)
  #expect(saved.coverage.first?.complete == true)
}

@Test func unreadableCategoriesAreReportedAndNeverReplaced() async throws {
  let gmail = Gmail(count: 1)
  _ = try await gmail.commitCategories(#"{"version":2}"#, expectedRevision: 0)
  let worker = worker(gmail)
  await gmail.deliver("11", from: receipt.from, subject: receipt.subject)
  try await worker.refresh(allowBackfill: { false })
  let projection = try await inbox(worker)
  #expect(projection.rows.count == 2)
  #expect(projection.coverage.first?.categoryFailure == .unavailable)
  #expect(try await gmail.categories().document == #"{"version":2}"#)
}

@Test func categoriesThatBecomeUnreadableStayReported() async throws {
  let gmail = Gmail(count: 1)
  let worker = worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  let revision = try await gmail.categories().revision
  _ = try await gmail.commitCategories(#"{"version":2}"#, expectedRevision: revision)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await inbox(worker).coverage.first?.categoryFailure == .unavailable)
}

@Test func mailViewsFilterAndCountThreadsAcrossMailboxes() async throws {
  let home = Gmail(count: 1), work = Gmail(count: 1)
  let workers = (worker(home), worker(work))
  try await workers.0.refresh(allowBackfill: { false })
  try await workers.1.refresh(allowBackfill: { false })
  // The receipt is read. The unread reply in its Thread still counts the Thread in Orders.
  await home.deliver(
    "11", from: receipt.from, subject: receipt.subject, thread: "order", labels: ["INBOX"])
  await home.deliver(
    "12", from: "Ada Byron <ada@example.org>", subject: "Re: Your order receipt", thread: "order")
  await home.deliver(
    "16", from: "Ada Byron <ada@example.org>", subject: "Re: Your order receipt", thread: "order",
    labels: ["INBOX"])
  await work.deliver(
    "13", from: "Sky Air <booking@skyair.example>",
    subject: "Flight itinerary, boarding pass and payment receipt")
  await work.deliver("14", from: receipt.from, subject: receipt.subject, labels: ["INBOX"])
  await work.deliver(
    "15", from: "Shop News <newsletter@shop.example>", subject: "Weekly newsletter: 20% off sale",
    list: "<news.shop.example>")
  try await workers.0.refresh(allowBackfill: { false })
  try await workers.1.refresh(allowBackfill: { false })
  let all = try await inbox(workers.0, workers.1)
  let views = MailViews()
  func shown(_ view: MailView) -> [String] {
    all.filtered(by: view, in: views).rows.map(\.message.id)
  }
  #expect(views.ordered.first == .all && shown(.all) == all.rows.map(\.message.id))
  #expect(shown(.important) == ["16", "14", "13", "12", "11"])
  #expect(shown(.category(.orders)) == ["16", "14", "13", "12", "11"])
  #expect(shown(.category(.flights)) == ["13"])
  #expect(shown(.category(.promotions)) == ["15"])
  #expect(
    all.unreadThreads(in: views) == [
      .all: 5, .important: 2, .category(.orders): 2, .category(.promotions): 1,
      .category(.flights): 1,
    ])
  // Another mailbox scope changes only which Threads count.
  let one = try await inbox(workers.0)
  #expect(one.unreadThreads(in: views)[.category(.flights)] == 0)
  #expect(one.unreadThreads(in: views)[.important] == 1)
}

@Test func countsCoverSavedMailTheListHasNotRevealed() async throws {
  let gmail = Gmail(count: 240), failing = Gmail(count: 1)
  // The oldest message, which only downloaded history holds.
  _ = try await gmail.commitCategories(
    #"{"version":1,"since":"2026","messages":{"1":{"system":["system:flights"],"added":[],"removed":[]}},"pages":[],"moved":{}}"#,
    expectedRevision: 0)
  let worker = worker(gmail)
  try await worker.refresh()
  await failing.lock(true)
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal",
    workers: [worker, MailboxWorker(mailbox: failing, profile: "personal")])
  let listed = try await window.project(.inboxes)
  #expect(listed.unreadThreads(in: .init())[.category(.flights)] == 0)
  let saved = try await window.savedMail(.inboxes)
  let counts = saved.unreadThreads(in: .init())
  #expect(counts[.all] == 240 && counts[.important] == 1 && counts[.category(.flights)] == 1)
  #expect(saved.coverage.map(\.complete) == [true, false])
  #expect(saved.coverage.last?.failure == .locked)
}

@Test func categoriesFollowAnIMAPMessageToItsNewFolder() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  #expect(row.categories == [.people])
  try await window.correct(row.id, to: [.people, .invites])
  try await window.select([row.id])
  _ = try await window.apply(.archive)
  try await worker.reconnect()
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Saved", in: inbox)
  await worker.categorizationEnds()
  let moved = try await window.project(.unified(.archive)).rows
  #expect(moved.count == 1 && moved.first?.message.id != row.message.id)
  #expect(moved.first?.categories == [.people, .invites])
}

@Test func aCorrectionBelongsToOneIMAPCopyAndFollowsItWhenItLeaves() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.correct(row.id, to: [.people, .invites])
  // Another copy with the same Message-ID is another message.
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Saved", in: inbox)
  await worker.categorizationEnds()
  #expect(try await worker.folder("Saved", in: inbox).map(\.categories) == [[.people]])
  #expect(try await window.project(.inboxes).rows.map(\.categories) == [[.people, .invites]])
  // Once the corrected message leaves the Inbox, that copy is the only one it can be.
  await store.expungeSource()
  try await worker.refresh(allowBackfill: { false })
  let archived = try await window.project(.unified(.archive)).rows
  #expect(archived.map(\.categories) == [[.people, .invites]])
}

@Test func aStaleCorrectionJoinsTheMessageWhereItMoved() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let first = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  let second = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  try await first.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: [first])
  let other = try SearchCoordinator(
    account: second.scope.account, profile: "personal", workers: [second])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.correct(row.id, to: [])
  try await second.refresh(allowBackfill: { false })
  // The other window has seen People removed, but not Invites added or the move.
  let stale = try #require(try await other.project(.inboxes).rows.first)
  #expect(stale.categories == [])
  try await window.correct(
    try #require(try await window.project(.inboxes).rows.first).id, to: [.invites])
  try await window.select([row.id])
  _ = try await window.apply(.archive)
  try await first.reconnect()
  let inbox = try await first.open(profile: "personal")
  _ = try await first.folder("Saved", in: inbox)
  await first.categorizationEnds()
  try await other.correct(stale.id, to: [.people, .flights])
  _ = try await first.refresh(allowBackfill: { false })
  let moved = try await window.project(.unified(.archive)).rows
  #expect(moved.map(\.categories) == [[.people, .invites, .flights]])
}

@Test func aCorrectionFollowsOnceOnlyOneCopyIsLeft() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.correct(row.id, to: [.people, .invites])
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Saved", in: inbox)
  await worker.categorizationEnds()
  _ = try await worker.folder("Bin", in: inbox)
  await worker.categorizationEnds()
  await store.expungeSource()
  try await worker.refresh(allowBackfill: { false })
  #expect(try await window.project(.unified(.archive)).rows.map(\.categories) == [[.people]])
  _ = try await worker.folder("Bin", in: inbox)
  await worker.categorizationEnds()
  #expect(
    try await window.project(.unified(.archive)).rows.map(\.categories)
      == [[.people, .invites]])
}

@Test func categorizesIMAPFoldersThatWereNeverOpened() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1000 })
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: worker.scope.account, profile: "personal", workers: [worker])
  #expect(
    try await window.savedMail(.unified(.archive)).rows.map(\.categories) == [[.people]])
  #expect(try await window.savedMail(.unified(.sent)).rows.map(\.categories) == [[]])
}

#if os(macOS)
  @Test func categorizesOutlookFoldersThatWereNeverOpened() async throws {
    let outlook = try Outlook()
    defer { Task { await outlook.close() } }
    try await outlook.command("trip")
    let worker = MailboxWorker(mailbox: outlook, profile: "personal", now: { 0 })
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    let folders = try await window.project(.inboxes).coverage.first?.destinations
    let travel = try #require(folders?.first { $0.name.contains("Travel") }).id
    let saved = try await window.savedMail(
      .folder(connection: worker.scope.connection.id, name: travel))
    #expect(saved.rows.map(\.message.subject) == ["Trip"])
    #expect(saved.rows.allSatisfy { !$0.categories.isEmpty })
  }
#endif

@Test func anOpenWindowShowsACorrectionWithoutAMailboxChange() async throws {
  let gmail = Gmail(count: 1)
  let worker = worker(gmail)
  try await worker.refresh(allowBackfill: { false })
  await gmail.deliver(
    "11", from: receipt.from, subject: receipt.subject, labels: ["INBOX", "Label_2"])
  try await worker.refresh(allowBackfill: { false })
  // The Inbox shows snapshots. Pins are read again from saved mail.
  let pin = MailboxProjection.PinID(scope: worker.scope, profile: "personal", key: "11")
  for view in [MailboxSelection.inboxes, .pins] {
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    let (shown, sink) = AsyncStream.makeStream(of: MailboxProjection.self)
    let observing = Task {
      try await window.observe(view, pins: { [pin] }, openResult: { nil }) { projection, _ in
        sink.yield(projection)
      }
    }
    var corrected = false
    let wanted: Set<SystemCategory> = view == .pins ? [.people] : [.flights]
    for await projection in shown {
      guard let row = projection.rows.first(where: { $0.message.id == "11" }) else { continue }
      if row.categories == wanted { break }
      if !corrected { try await window.correct(row.id, to: wanted) }
      corrected = true
    }
    #expect(corrected)
    observing.cancel()
    await window.close()
  }
}

@Test func mailViewConfigurationKeepsItsPositionsAndFallsBack() {
  let views = MailViews(configurable: [.flights, .flights, .people, .orders, .invites])
  #expect(
    views.ordered == [
      .all, .important, .category(.flights), .category(.people), .category(.orders),
    ])
  #expect(views.resolved(.category(.people)) == .category(.people))
  #expect(views.resolved(.category(.promotions)) == .all)
  #expect(MailView.label(unread: 99) == "99" && MailView.label(unread: 100) == "99+")
}
