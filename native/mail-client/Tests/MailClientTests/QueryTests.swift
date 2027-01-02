@testable import func AppleAdapters.failure
import Foundation
import MailDomain
import MailScenarios
import Observation
@testable import class PrivateInbox.GmailMailboxAccess
import Synchronization
@testable import MailEngine
@testable import MailPresentation
import Testing

#if os(macOS)
  import AppKit
#endif

// A partial replacement pass, a removal and one unreadable segment, like the paused history fixtures.
private struct Offline: GmailHistoryStore, CachedBodyStore {
  let scope: MailboxScope
  let failure: MailboxFailure?
  var readGate: Gate?
  var cachedResponse: String?

  init(
    _ connection: MailboxScope.Connection.ID, account: String = "test",
    profile: String = "personal",
    failure: MailboxFailure? = nil
  ) {
    self.failure = failure
    scope = .init(
      account: account, connection: connection, epoch: "1", generation: "session", profile: profile)
  }

  func worker() -> MailboxWorker {
    MailboxWorker(mailbox: self, profile: scope.profile ?? "personal")
  }

  private func row(_ id: String) -> InboxMessage {
    InboxMessage(
      id: id, thread: "shared", sender: "Óliver", address: "oliver@example.org",
      subject: "Café \(id)", preview: "", receivedAt: "2026-10-10T12:00:00.123Z",
      labels: ["INBOX", "UNREAD"], recipients: nil, attachment: true, list: nil)
  }

  func read() async throws(MailboxFailure) -> MailboxDocument {
    if let readGate { await withTaskCancellationShield { try? await readGate.hold() } }
    if let failure { throw failure }
    let history = GmailHistory(
      total: 100, current: .init(segments: [.init(name: "new", count: 1)]),
      previous: .init(segments: [
        .init(name: "old", count: 2), .init(name: "missing", count: 2),
        .init(name: "older", count: 1),
      ]),
      changes: [.init(id: "gone", message: nil), .init(id: "returned", message: row("returned"))])
    let state = InboxState(
      messages: [row("new"), row("returned")], checkpoint: .init(historyId: "1"), history: history)
    guard let text = try? state.encoded(over: nil) else { throw .unavailable }
    return MailboxDocument(
      revision: .init(scope: scope, number: 1), document: text, cacheOnly: true)
  }

  func segment(_ name: String) throws(MailboxFailure) -> String {
    guard name != "missing",
      let data = try? JSONEncoder().encode(name == "old" ? [row("old"), row("gone")] : [row(name)])
    else { throw .unavailable }
    return String(decoding: data, as: UTF8.self)
  }

  func savedBodies(_ ids: [String]) -> Set<String> {
    Set(ids).intersection(["old", "returned"])
  }
  func body(id: String, readOnly: Bool) throws -> String? {
    if id == "old" { throw MailboxFailure.unavailable }
    if id == "older" { return nil }
    if id == "new" { return #"{"version":2,"id":"new","excluded":true,"text":"invoice"}"# }
    return cachedResponse
      ?? #"{"version":2,"id":"returned","headers":{"from":"oliver@example.org","to":"home@example.org, needs-auth@example.org, guest@example.org"},"attachments":[],"text":"plain","html":"<p>Invoice</p><p hidden>private</p>"}"#
  }

  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  {
    throw .unavailable
  }
  func commit(
    document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>
  )
    throws(MailboxFailure) -> MailboxRevision
  { throw .unavailable }
}

@Test func partialHistoryKeepsMetadataAndDisclosesCoverage() async throws {
  let a = Offline("a"), b = Offline("b")
  let workers = [
    a.worker(), b.worker(), Offline("a", account: "other").worker(),
    Offline("locked", failure: .locked).worker(),
    MailboxWorker(mailbox: b, profile: "work"),
  ]
  let window = try SearchCoordinator(
    account: a.scope.account, profile: "personal", workers: workers)
  let result = try await window.project(
    .inboxes,
    query: "from:oliver subject:cafe is:unread has:attachment after:2026/10/09 before:2026/10/12")
  #expect(result.coverage.count == 3)
  #expect(result.coverage.last?.failure == .locked)
  #expect(result.threads.count == 2 && result.rows.count == 8)
  #expect(Set(result.rows.map(\.message.id)) == ["old", "older", "new", "returned"])
  let coverage = try #require(result.coverage.first)
  #expect(!coverage.complete && coverage.total == 100 && coverage.downloaded == 1)
  #expect(
    coverage.bodyFailure && coverage.failedFolders == ["ALL_MAIL"] && coverage.savedBodies == 1)
  let match = try await window.project(
    .folder(connection: "a", name: "INBOX"), query: "from:oliver invoice", online: true)
  #expect(match.rows.map(\.message.id) == ["returned"])
  // One body that cannot be read does not hide the others.
  #expect(match.coverage.first?.bodyFailure == true)
  try await window.select(Set(match.rows.map(\.id)))
  #expect(await !window.offers(.archive))
  #expect(match.rows.first?.savedBody == true && match.coverage.first?.server == .offline)
  #expect(try await window.project(.inboxes, query: "private").rows.isEmpty)
  #expect(try await window.project(.inboxes, query: "before:2026-02-30").rows.isEmpty)
  let dropped = try await window.project(.folder(connection: "a", name: "removed"))
  #expect(dropped.coverage.first?.dropped == true && dropped.coverage.first?.folders == ["INBOX"])
  let invalid = try await window.project(.folder(connection: "a", name: "removed"), query: "cafe")
  #expect(invalid.rows.isEmpty && invalid.coverage.first?.failure == .invalidated)
  await window.close()
}

@MainActor private func waitFor(_ ready: @escaping @MainActor @Sendable () -> Bool) async throws {
  for await value in Observations(ready) where value { return }
  throw CancellationError()
}

@Test(.hangLimit) @MainActor func historyContinuesPastMissingSegments() async throws {
  let list = InboxModel(workers: [Offline("gap").worker()])
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot != nil }
  while let page = list.snapshot?.nextPage {
    await list.showOlder(page)
    try await waitFor { list.snapshot?.nextPage != page }
  }
  #expect(Set(list.snapshot?.rows.map(\.message.id) ?? []) == ["new", "returned", "old", "older"])
  #expect(list.snapshot?.coverage.first?.failedFolders == ["ALL_MAIL"])
}

@Test(.hangLimit) @MainActor func loadedHistoryAndServerMatchesListTheirReaderText() async throws {
  let gmail = Gmail(count: 250)
  for id in ["1", "51", "52", "900"] { await gmail.preview(id, as: "Hidden Invoice \(id)") }
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let list = InboxModel(workers: [worker])
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitUntil { list.snapshot != nil }
  while let page = list.snapshot?.nextPage {
    await list.showOlder(page)
    try await waitUntil { list.snapshot?.nextPage != page }
  }
  func preview(_ rows: [MailboxProjection.Row]?, _ id: String) -> String? {
    rows?.first { $0.id.message == id }?.preview
  }
  let older = try #require(list.snapshot?.rows.first { $0.id.message == "1" })
  #expect(older.preview == "Hidden Invoice 1")
  list.select(older.id)
  try await waitUntil { preview(list.snapshot?.rows, "1") == "Invoice 1" }

  // The oldest cached messages keep it when newer mail moves them to the older mail, whether a
  // synchronization saved it before or not.
  for id in ["51", "52"] {
    let row = try #require(list.snapshot?.rows.first { $0.id.message == id })
    list.select(row.id)
    try await waitUntil { preview(list.snapshot?.rows, id) == "Invoice \(id)" }
    if id == "51" { try await worker.refresh(allowBackfill: { false }) }
  }
  #expect(try await gmail.read().document?.contains(#":"Invoice 51"#) == true)
  await gmail.change(["251", "252"], to: ["INBOX"], event: "messagesAdded")
  try await worker.refresh(allowBackfill: { false })
  try await waitUntil { preview(list.snapshot?.rows, "252") != nil }
  for id in ["51", "52"] { #expect(preview(list.snapshot?.rows, id) == "Invoice \(id)") }
  #expect(try await gmail.read().document?.contains(#":"Invoice 5"#) == false)

  // This device does not list the match, so opening it saves nothing.
  await gmail.change(["900"], to: ["Label_2"], event: "messagesAdded")
  await gmail.find(["900"])
  let search = InboxModel(workers: [worker])
  let searching = Task { await search.observe(profile: "personal", query: "invoice") }
  defer { searching.cancel() }
  try await waitUntil { search.snapshot?.online.isEmpty == false }
  let match = try #require(search.snapshot?.online.first)
  #expect(match.preview == "Hidden Invoice 900")
  search.select(match.id)
  try await waitUntil { preview(search.snapshot?.online, "900") == "Invoice 900" }
  #expect(await gmail.savedBodies["900"] == nil)
  #expect(await gmail.searches == ["invoice"])
}

@Test(.hangLimit) @MainActor func aMovedConnectionListsItsReaderText() async throws {
  let gmail = Gmail(count: 2, profile: "personal")
  await gmail.preview("1", as: "Hidden Invoice 1")
  let first = await gmail.worker()
  try await first.refresh(allowBackfill: { false })
  let inbox = try await first.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let rows = try #require(await snapshots.next()).rows
  try await first.organize(.read, rows[0], in: inbox)
  let queued = try #require(try await gmail.read().document)
  _ = try await first.reader(rows[1], in: inbox)
  await first.close(inbox)
  try await waitUntil { try await gmail.read().document?.contains(#":"Invoice 1"#) == true }
  // The change that another Profile queued leaves its mailbox read-only here.
  let moved = queued.replacing(#""personal""#, with: #""work""#)
  _ = try await gmail.commit(document: moved, expectedRevision: gmail.read().revision)

  let list = InboxModel(workers: [await gmail.worker()])
  let browsing = Task { await list.observe(profile: "personal", query: "invoice 1") }
  defer { browsing.cancel() }
  func match() -> MailboxProjection.Row? { list.snapshot?.rows.first { $0.id.message == "1" } }
  try await waitUntil { match() != nil }
  #expect(list.snapshot?.coverage.first?.cacheOnly == true)
  #expect(match()?.preview == "Hidden Invoice 1")
  list.select(try #require(match()).id)
  try await waitUntil { match()?.preview == "Invoice 1" }
}

@Test(.hangLimit) @MainActor func aMatchKeepsItsReaderTextWhenNewerMailReplacesItsRow() async throws
{
  let gmail = Gmail(count: 200)
  await gmail.preview("1", as: "Hidden Invoice 1")
  let worker = await gmail.worker()
  // No older mail is downloaded.
  try await worker.refresh(allowBackfill: { false })
  await gmail.find(["1"])
  let search = InboxModel(workers: [worker])
  let searching = Task { await search.observe(profile: "personal", query: "invoice 1") }
  defer { searching.cancel() }
  func match() -> MailboxProjection.Row? {
    ((search.snapshot?.rows ?? []) + (search.snapshot?.online ?? [])).first {
      $0.id.message == "1"
    }
  }
  try await waitUntil { match() != nil }
  search.select(try #require(match()).id)
  try await waitUntil { match()?.preview == "Invoice 1" }
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["201"], to: ["INBOX"], event: "messagesAdded")
  try await worker.refresh(allowBackfill: { false })
  try await waitUntil { search.snapshot?.online.contains { $0.id.message == "1" } == true }
  #expect(match()?.preview == "Invoice 1")
}

@Test(.hangLimit) @MainActor func pagedInboxAndLiveSearchAgreeAcrossMailboxHistory()
  async throws
{
  let workers = [Offline("z").worker(), Offline("a").worker()]
  let list = InboxModel(workers: workers), search = InboxModel(workers: workers)
  let browsing = Task { await list.observe(profile: "personal") }
  let searching = Task { await search.observe(profile: "personal", query: "is:unread") }
  defer { browsing.cancel(); searching.cancel() }
  try await waitFor {
    list.snapshot != nil && search.snapshot?.coverage.allSatisfy { !$0.searchPending } == true
  }
  let results = try #require(search.snapshot)
  #expect(results.nextPage == nil && results.syncStatus == .attention(count: 2))
  #expect(
    results.rows.map { $0.id.thread.scope.connection.id.rawValue + "/" + $0.id.message } == [
      "z/new", "z/old", "z/older", "z/returned", "a/new", "a/old", "a/older", "a/returned",
    ])
  #expect(list.snapshot?.rows.count == 4)
  while let page = list.snapshot?.nextPage {
    await list.showOlder(page)
    try await waitFor { list.snapshot?.nextPage != page }
  }
  #expect(list.snapshot?.rows.map(\.id) == results.rows.map(\.id))
  #expect(list.snapshot?.syncStatus == results.syncStatus)
}

@Test(.hangLimit) @MainActor func pagedInboxSettlesActionsBeforeReenablingRows()
  async throws
{
  let store = Gmail(count: 240)
  let worker = await store.worker()
  try await worker.refresh()
  let list = InboxModel(workers: [worker])
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot != nil }
  let page = try #require(list.snapshot?.nextPage)
  await list.showOlder(page)
  try await waitFor { list.snapshot?.coverage.first?.revealed == 1 }
  let id = try #require(list.snapshot?.rows.first?.id)
  for unread in [false, true] {
    list.change(.toggleRead, id)
    try await waitFor { !list.saving }
    try #require(!list.actionFailed)
    let snapshot = try #require(list.snapshot)
    #expect(snapshot.rows.first { $0.id == id }?.message.unread == unread)
    // The provider's reply saves again, and the list follows it.
    try await waitUntil {
      let saved = try await store.read().revision.number
      return list.snapshot?.pending == 0 && list.snapshot?.coverage.first?.revision == saved
    }
    #expect(list.snapshot?.rows.first { $0.id == id }?.message.unread == unread)
  }
}

@Test(.hangLimit) @MainActor func historyFollowsTheWindowAndProfile() async throws {
  let a = Gmail(count: 310), b = Gmail(count: 1)
  let personal = [await a.worker(), await b.worker()]
  for worker in personal { try await worker.refresh() }
  let work = MailboxWorker(mailbox: b, profile: "work")
  let list = InboxModel(workers: personal + [work]), pins = InboxModel(workers: personal)
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot != nil }
  #expect(list.snapshot?.rows.count == 201)
  let one = try #require(list.snapshot?.rows.first { $0.id.thread.scope == b.scope })
  let pinned = Task { await pins.observe(profile: "personal", view: .pins, pins: { [one.pin] }) }
  defer { pinned.cancel() }
  try await waitFor { pins.snapshot != nil }
  pins.select(one.id)
  list.select(list.snapshot?.rows.first?.id)
  let selected = try #require(list.selection)
  let pages = await a.pages
  // Two commits overtake the first read and its retry. Keep the selection during both.
  await a.advanceDuringPaging(2)
  for index in 1...4 {
    let page = try #require(list.snapshot?.nextPage)
    #expect(page.index == index)
    await list.showOlder(page)
    await list.showOlder(page)
    try await waitFor { list.snapshot?.coverage.first?.revealed == index }
  }
  #expect(await a.pages == pages)
  #expect(list.snapshot?.rows.count == 311)
  #expect(list.snapshot?.rows.filter { $0.message.id == "1" }.count == 2)
  #expect(list.selection == selected && pins.selection == one.id)
  #expect(pins.snapshot?.rows.map(\.id) == [one.id] && pins.snapshot?.nextPage == nil)

  // Two callbacks for one command, plus a commit while the other window is paged.
  pins.archive()
  pins.archive()
  try await waitFor { !pins.saving && list.snapshot?.rows.count == 310 }
  try await waitUntil { await b.effects == 1 }
  #expect(list.selection == selected && list.snapshot?.nextPage == nil)
  let replacement = Task { await list.observe(profile: "work") }
  defer { replacement.cancel() }
  await browsing.value
  try await waitFor { list.snapshot != nil }
  #expect(list.selection == nil && list.body == nil && list.snapshot?.rows.isEmpty == true)
  #expect(list.snapshot?.coverage.map(\.scope) == [b.scope])
  #expect(pins.selection == one.id && !pins.canArchive)
}

@Test(.hangLimit) @MainActor func cancelledBackfillKeepsTheOpenReader() async throws {
  let store = Gmail(count: 1, account: "suspension")
  let worker = await store.worker()
  try await worker.refresh()
  let list = InboxModel(workers: [worker])
  let browsing = Task {
    await list.observe(
      profile: "personal", view: .folder(connection: store.scope.connection.id, name: "INBOX"))
  }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot != nil }
  let id = try #require(list.snapshot?.rows.first?.id)
  let (pending, started) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforeReply {
    started.finish()
    for await _ in gate {}
  }
  list.select(id)
  for await _ in pending {}
  let backfill = Task { try await worker.backfillStep() }
  backfill.cancel()
  release.finish()
  await #expect(throws: CancellationError.self) { try await backfill.value }
  let saved = await worker.savedInbox()
  #expect(!saved.coverage.paused && saved.coverage.syncFailure == nil)
  try await waitFor { list.body != nil || list.selection == nil || list.readerFailed }
  #expect(list.selection == id && list.body?.plainText == "Invoice 1")
}

@Test(
  .hangLimit,
  arguments: [
    (429, #"{"error":{"message":"Retry after 1970-01-01T00:01:00Z"}}"#),
    (
      403,
      #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}],"message":"Retry after 1970-01-01T00:01:00Z"}}"#
    ),
  ]) func aLimitedSourceWaitsForGmailsDeadline(status: Int, body: String) async throws
{
  let store = Gmail(count: 1)
  let time = Mutex<Int64>(0)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { time.withLock { $0 } })
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let message = try #require(await updates.next()?.rows.first?.message)
  let original = Data("Subject: 1\r\n\r\nbody\r\n".utf8)
  await store.supplyRaw(message.id, original)
  await store.refuseSource(
    failure(GmailMailboxAccess.SourceRefusal(status: status, body: body)))
  let limit = MailboxFailure.gmailLimit(until: 60_000)
  await #expect(throws: limit) { try await worker.source(of: message) }
  // Gmail would answer now, but a second try before its deadline must not ask.
  await store.refuseSource(nil)
  await #expect(throws: limit) { try await worker.source(of: message) }
  #expect(await store.sourceReads == 1)
  time.withLock { $0 = 60_000 }
  #expect(try await worker.source(of: message) == original)
  await worker.close(inbox)
}

@Test(.hangLimit) func aRemovalReachesASourceWindow() async throws {
  let gmail = Gmail(count: 1)
  let removals = await gmail.worker().revocations()
  gmail.removal.continuation.yield()
  #expect(await removals.contains { true })
}

@Test(.hangLimit) @MainActor func backfillLimitSurvivesAStorageLock() async throws {
  let store = Gmail(count: 1)
  let time = Mutex<Int64>(0)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { time.withLock { $0 } })
  try await worker.refresh(allowBackfill: { false })
  await store.failLabels(
    .init(status: 429, body: #"{"error":{"message":"Retry after 1970-01-01T00:01:00Z"}}"#))
  await #expect(throws: MailboxFailure.gmailLimit(until: 60_000)) {
    try await worker.scheduledRefresh()
  }
  time.withLock { $0 = 60_000 }
  let window = InboxModel(workers: [worker])
  let browsing = Task { await window.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { window.snapshot?.rows.count == 1 }
  await store.failPage(
    .init(
      status: 429,
      body:
        #"{"error":{"message":"Retry after 2030-01-01T00:00:00Z"}}"#), lock: true)
  let limit = MailboxFailure.gmailLimit(until: 1_893_456_000_000)
  await #expect(throws: limit) { try await worker.backfillStep() }
  try await waitFor { window.snapshot?.coverage.first?.failure == .locked }
  #expect(window.snapshot?.coverage.first?.syncFailure == limit)
  // Try Again waits for Gmail's time behind the storage failure too.
  #expect(window.snapshot?.syncStatus == .attention(count: 1))
  #expect(window.snapshot?.coverage.first?.waitsForGmail == true)
  var asked = 0
  await window.synchronize([
    InboxConnection(address: "mara@novak.cz", worker: worker) { asked += 1 }
  ])
  #expect(asked == 0)
  // So does a window that opens while the saved mail cannot be read.
  let reopened = InboxModel(workers: [worker, await Gmail(count: 1).worker()])
  let opening = Task { await reopened.observe(profile: "personal") }
  defer { opening.cancel() }
  try await waitFor { reopened.snapshot?.coverage.count == 2 }
  let saved = reopened.snapshot?.coverage.first { $0.scope == store.scope }
  #expect(saved?.failure == .locked && saved?.waitsForGmail == true)
  await store.lock(false)
  await #expect(throws: limit) { try await worker.backfillStep() }
  await #expect(throws: limit) { try await worker.refresh() }
  #expect(await store.pages == [0])
  _ = await worker.savedInbox()
  try await waitFor { window.snapshot?.rows.count == 1 }
  #expect(window.snapshot?.syncStatus == .paused(count: 1, until: 1_893_456_000_000))
  let message = try #require(window.snapshot?.rows.first?.message)
  await #expect(throws: limit) { try await worker.source(of: message) }
  time.withLock { $0 = 1_893_456_000_000 }
  #expect(try await !worker.backfillStep())
  try await waitFor { window.snapshot?.syncStatus == .idle }
}

@Test @MainActor func automaticGmailRetriesWaitLongerUntilManualRecovery() async throws {
  let store = Gmail(count: 1)
  let clock = Mutex<Int64>(0)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { clock.withLock { $0 } })
  let vault = DeliveryFixture()
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in store.scope.connection.id },
    reconcile: { _ in })
  defer { runtime.retire() }
  await store.failLabels(
    .init(status: 403, body: #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#))
  #expect(await runtime.handleWake(.foreground) == .failed)
  await store.lock(true)
  await #expect(throws: MailboxFailure.locked) { try await worker.refresh() }
  await store.lock(false)
  #expect(await runtime.handleWake(.push("hint")) == .failed)
  #expect(await store.labelReads == 1)
  for (attempt, delay) in [60, 120, 240, 480, 960, 1800, 1800].enumerated() {
    clock.withLock { $0 += Int64(delay * 1000 - 1) }
    #expect(await runtime.handleWake(.push("hint")) == .failed)
    #expect(await store.labelReads == attempt + 1)
    #expect(runtime.progress[store.scope.connection.id]?.syncFailure == .gmailLimit(until: nil))
    clock.withLock { $0 += 1 }
    #expect(await runtime.handleWake(.background) == .failed)
    #expect(await store.labelReads == attempt + 2)
  }
  await store.failLabels(nil)
  try await worker.refresh(allowBackfill: { false })
  #expect(await runtime.handleWake(.foreground) == .synchronized)
  #expect(runtime.progress[store.scope.connection.id]?.syncFailure == nil)
  await store.failLabels(
    .init(status: 429, body: #"{"error":{"message":"Retry after 1970-01-01T00:01:00Z"}}"#))
  #expect(await runtime.handleWake(.foreground) == .failed)
  #expect(runtime.progress[store.scope.connection.id]?.syncFailure == .gmailLimit(until: nil))
  await store.failLabels(nil)
  #expect(await runtime.handleWake(.background) == .failed)
  clock.withLock { $0 += 60_000 }
  #expect(await runtime.handleWake(.background) == .synchronized)
  await store.failLabels(.init(status: 429, body: ""))
  #expect(await runtime.handleWake(.foreground) == .failed)
  await store.failLabels(.init(status: 401, body: ""))
  await #expect(throws: MailboxFailure.authorizationRequired) { try await worker.refresh() }
  #expect(await worker.savedInbox().coverage.syncFailure == .authorizationRequired)
  await store.failLabels(nil)
  #expect(await runtime.handleWake(.foreground) == .synchronized)
}

@Test(.hangLimit) @MainActor func tryAgainWaitsOnlyForATimeGmailNamed() async throws {
  let store = Gmail(count: 1)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 0 })
  try await worker.refresh()
  let vault = DeliveryFixture()
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  let id = store.scope.connection.id
  let connection = InboxConnection(address: "mara@novak.cz", worker: worker) {
    await runtime.retry(id)
  }
  let list = InboxModel(workers: [worker])
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.syncStatus == .idle }

  // A wait that Gmail did not name holds back automatic work only.
  await store.failLabels(.init(status: 429, body: ""))
  #expect(await runtime.handleWake(.foreground) == .failed)
  try await waitFor { list.syncStatus == .paused(count: 1, until: nil) }
  var reads = await store.labelReads
  #expect(await runtime.handleWake(.background) == .failed)
  #expect(await store.labelReads == reads)
  await list.synchronize([connection])
  #expect(await store.labelReads == reads + 1)
  try await waitFor { list.snapshot?.coverage.first?.limits == 2 }
  // The attempt after the first wait respects this newer one.
  await runtime.retry(id, automatic: true)
  #expect(await store.labelReads == reads + 1)

  // The mailbox counts as updating while the attempt runs.
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.failLabels(nil)
  await store.beforeLabels { for await _ in gate {} }
  let attempt = Task { await list.synchronize([connection]) }
  try await waitFor { list.syncStatus == .updating(count: 1, percent: nil) }
  release.finish()
  await attempt.value
  try await waitFor { list.syncStatus == .idle }
  #expect(list.asking.isEmpty && list.snapshot?.coverage.first?.synchronizedAt != nil)

  // Gmail's own time holds back a person's attempt too.
  await store.failLabels(
    .init(status: 429, body: #"{"error":{"message":"Retry after 2100-01-01T00:00:00Z"}}"#))
  await list.synchronize([connection])
  try await waitFor { list.syncStatus == .paused(count: 1, until: 4_102_444_800_000) }
  reads = await store.labelReads
  await list.synchronize([connection])
  await runtime.retry(id)
  #expect(await store.labelReads == reads)
}

// A wait that Gmail did not name refuses an automatic pass, but not one that a person joins first.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func tryAgainThatJoinsAPassBeforeItStartsIsNotRefused(expiredPush: Bool) async throws {
  let store = Gmail(count: 1)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 0 })
  try await worker.refresh()
  let id = store.scope.connection.id
  var route: MailboxScope.Connection.ID? = id
  let runtime = RefreshCoordinator(
    outbox: DeliveryFixture().reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in route }, reconcile: { _ in })
  defer { runtime.retire() }
  await store.failLabels(.init(status: 429, body: ""))
  #expect(await runtime.handleWake(.foreground) == .failed)
  await store.failLabels(nil)
  let reads = await store.labelReads
  let wake = Task.immediate {
    await runtime.handleWake(expiredPush ? .push("hint") : .foreground)
  }
  let tap = Task.immediate { await runtime.retry(id) }
  if expiredPush { route = nil }
  #expect(await wake.value == .synchronized)
  await tap.value
  #expect(await store.labelReads == reads + 1)
}

@Test(.hangLimit) func aWaitingReadSeesAPersonWhoJoinsIt() async throws {
  let reads = ReadScheduler()
  let (entered, enter) = AsyncStream.makeStream(of: Void.self)
  let automatic = Task {
    try await reads.refresh { manual in
      enter.finish()
      try await waitUntil { manual() }
    }
  }
  for await _ in entered {}
  try await reads.refresh(manual: { true }) { _ in Issue.record("The person joins the read.") }
  // Only the read that the person joined is theirs.
  try await reads.refresh(joining: false) { manual in #expect(!manual()) }
  try await automatic.value
}

enum Waiting: CaseIterable { case pass, replaced, folder, opened }

@Test(.hangLimit, arguments: Waiting.allCases) @MainActor
func aPersonWhoJoinsWaitingWorkIsNotRefused(_ waiting: Waiting) async throws {
  let store = Gmail(count: 150)
  let waits = GmailWaits()
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 0 }, waits: waits)
  try await worker.refresh(allowBackfill: { false })
  let id = store.scope.connection.id
  let vault = DeliveryFixture()
  func runtime(replacing previous: RefreshCoordinator? = nil) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: vault.reopen(), workers: [worker], replacing: previous,
      hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  }
  let first = runtime()
  defer { first.retire() }
  let (entered, enter) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforePage {
    enter.finish()
    for await _ in gate {}
  }
  let history = Task { try await worker.backfillStep() }
  for await _ in entered {}
  let reads = await store.labelReads
  let inbox = try await worker.open(profile: "personal")
  let label = MailboxSelection.folder(connection: id, name: "Label_2")
  let work = Task {
    if waiting == .folder {
      try? await worker.openView(label, in: inbox, automatic: true)
    } else {
      _ = await first.handleWake(.foreground)
    }
  }
  try await waitUntil { await worker.reads.requests?.callers.withLock(\.count) == 1 }
  // Another request meets a limit without a time while the work waits for the history page.
  waits.pause(store.scope, until: nil, at: 0)
  let runtime = waiting == .replaced ? runtime(replacing: first) : first
  defer { runtime.retire() }
  let tap = Task.immediate {
    if waiting == .opened {
      try? await worker.openView(label, in: inbox)
    } else {
      await runtime.retry(id)
    }
  }
  if waiting == .folder || waiting == .opened {
    try await waitUntil { await worker.reads.requests?.callers.withLock(\.count) == 2 }
  }
  release.finish()
  await work.value
  await tap.value
  _ = try? await history.value
  #expect(await store.labelReads == reads + 1)
}

@Test(.hangLimit) func automaticFolderReadKeepsAWaitThatStartsWithIt() async throws {
  let store = Gmail(count: 150)
  let waits = GmailWaits()
  // The first wait passes, and another request meets a limit while the read checks it.
  let armed = Mutex(false)
  let worker = MailboxWorker(
    mailbox: store, profile: "personal",
    now: {
      if armed.withLock({
        let was = $0; $0 = false; return was
      }) {
        waits.pause(store.scope, until: nil, at: 60_000)
      }
      return 60_000
    }, waits: waits)
  try await worker.refresh(allowBackfill: { false })
  let (entered, enter) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforePage {
    enter.finish()
    for await _ in gate {}
  }
  let history = Task { try await worker.backfillStep() }
  for await _ in entered {}
  let reads = await store.labelReads
  let inbox = try await worker.open(profile: "personal")
  let label = MailboxSelection.folder(
    connection: store.scope.connection.id, name: "Label_2")
  let opening = Task { try await worker.openView(label, in: inbox, automatic: true) }
  try await waitUntil { await worker.reads.requests != nil }
  waits.pause(store.scope, until: nil, at: 0)
  let first = try #require(waits[store.scope].pause?.id)
  armed.withLock { $0 = true }
  release.finish()
  _ = try? await history.value
  try await opening.value
  #expect(await store.labelReads == reads + 1)
  let pause = try #require(waits[store.scope].pause)
  #expect(pause.id != first)
}

@Test(.hangLimit) @MainActor func aRetiredRuntimeIsReleased() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  weak var released: RefreshCoordinator?
  do {
    let runtime = RefreshCoordinator(
      outbox: DeliveryFixture().reopen(), workers: [worker],
      hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
    released = runtime
    await runtime.retry(store.scope.connection.id)
    runtime.retire()
  }
  try await waitUntil { released == nil }
}

// A push during the pass still gets its own pass, unless the last runtime retires.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func theNextRuntimeOwnsAPassThatAReplacedOneStarted(retired: Bool) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  let vault = DeliveryFixture()
  let id = store.scope.connection.id
  func runtime(replacing previous: RefreshCoordinator? = nil) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: vault.reopen(), workers: [worker], replacing: previous,
      hold: { _ in false }, release: {}, route: { _ in id }, reconcile: { _ in })
  }
  let first = runtime()
  let (entered, enter) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforeLabels {
    enter.finish()
    for await _ in gate {}
  }
  let wake = Task { await first.handleWake(.foreground) }
  for await _ in entered {}
  // The middle runtime started nothing, but it still leads to the first one's pass.
  let middle = runtime(replacing: first)
  let last = runtime(replacing: middle)
  defer { last.retire() }
  let push = Task.immediate { await last.handleWake(.push("hint")) }
  if retired { last.retire() }
  release.finish()
  _ = await wake.value
  _ = await push.value
  #expect(await store.labelReads == (retired ? 1 : 2))
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func tryAgainSharesTheResultOfAPassUnderWay(automatic: Bool) async throws {
  let store = Gmail(count: 1)
  let runtime = RefreshCoordinator(
    outbox: DeliveryFixture().reopen(), workers: [await store.worker()],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  let id = store.scope.connection.id
  await store.failLabels(.init(status: 503, body: ""))
  let (entered, enter) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforeLabels {
    enter.yield()
    for await _ in gate { break }
  }
  let first = Task { await runtime.retry(id, automatic: automatic) }
  for await _ in entered { break }
  let second = Task.immediate { await runtime.retry(id) }
  release.finish()
  await first.value
  await second.value
  #expect(await store.labelReads == 1)
}

@Test(.hangLimit) @MainActor func tryAgainLeavesOtherConnectionsAlone() async throws {
  let store = Gmail(count: 1), other = Gmail(count: 150)
  let workers = [await store.worker(), await other.worker()]
  for worker in workers { try await worker.refresh(allowBackfill: { false }) }
  let vault = DeliveryFixture()
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: workers,
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  let connections = workers.map { worker in
    InboxConnection(address: "mara@novak.cz", worker: worker) {
      await runtime.retry(worker.scope.connection.id)
    }
  }
  let list = InboxModel(workers: workers)
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { (list.snapshot?.rows.count ?? 0) > 1 }

  // The other connection has a stopped history pass and a change that waits.
  await other.failPage(.init(status: 503, body: ""))
  await #expect(throws: MailboxFailure.unavailable) { try await workers[1].backfillStep() }
  await other.failWrites(1)
  let row = try #require(list.snapshot?.rows.first { $0.id.thread.scope == other.scope })
  list.change(.archive, row.id)
  try await waitUntil { await other.requests >= 1 }
  try await waitFor { !list.saving }
  let reads = await other.labelReads
  let pages = await other.pages

  await list.synchronize([connections[0]])
  #expect(await store.labelReads == 2)
  #expect(await store.pages == [0])
  #expect(await other.labelReads == reads)
  #expect(await other.pages == pages)
  #expect(await other.requests == 1)

  // Its own attempt sends the change once and downloads the rest of its history.
  await other.failWrites(1)
  await list.synchronize([connections[1]])
  #expect(await other.requests == 2)
  try await waitUntil { await other.pages.count == pages.count + 2 }
  await list.synchronize([connections[1]])
  #expect(await other.effects == 1)
}

@Test(.hangLimit) @MainActor func signalDuringTryAgainKeepsGmailsWait() async throws {
  let store = Gmail(count: 1)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 0 })
  let vault = DeliveryFixture()
  let id = store.scope.connection.id
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in id }, reconcile: { _ in })
  defer { runtime.retire() }
  let (started, start) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  await store.failLabels(.init(status: 429, body: ""))
  await store.beforeLabels {
    start.finish()
    for await _ in gate {}
  }
  let attempt = Task { await runtime.retry(id) }
  for await _ in started {}
  let second = Task.immediate { await runtime.retry(id) }
  let push = Task.immediate { await runtime.handleWake(.push("hint")) }
  release.finish()
  #expect(await push.value == .failed)
  await attempt.value
  await second.value
  #expect(await store.labelReads == 1)
}

@Test(.hangLimit) @MainActor func suspensionStopsHistoryThatTryAgainResumed()
  async throws
{
  let store = Gmail(count: 150)
  let worker = await store.worker()
  try await worker.refresh(allowBackfill: { false })
  let vault = DeliveryFixture()
  let id = store.scope.connection.id
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  let list = InboxModel(workers: [worker])
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot?.rows.isEmpty == false }

  // The attempt's history is under way when the app is suspended.
  let (started, start) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  await store.beforePage {
    start.finish()
    for await _ in gate {}
  }
  let attempt = Task { await runtime.retry(id) }
  for await _ in started {}
  runtime.suspend()
  release.finish()
  await attempt.value
  for _ in 0..<3 { try await worker.refresh(allowBackfill: { false }) }
  #expect(await store.pages == [0])
  await runtime.resumeDelivery(foreground: true)
  await runtime.retry(id)
  try await waitUntil { await store.pages.last == 100 }
}

@Test(.hangLimit) @MainActor func tryAgainRestartsHistoryBeforeNotificationsSettle()
  async throws
{
  let store = Gmail(count: 150)
  let worker = await store.worker()
  try await worker.refresh(allowBackfill: { false })
  let vault = DeliveryFixture()
  let id = store.scope.connection.id
  let (started, start) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in nil },
    reconcile: { _ in
      guard await store.pages == [0] else { return }
      start.finish()
      for await _ in gate {}
    })
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  await store.failPage(.init(status: 503, body: ""))
  runtime.observe()
  for await _ in started {}
  let attempt = Task { await runtime.retry(id) }
  try await waitUntil { await store.pages == [0, 0, 100] }
  release.finish()
  await attempt.value
}

// Another mailbox's attempt can find its grant refused, which replaces the runtime.
@Test(.hangLimit) @MainActor func aReplacedRuntimeKeepsUnchangedMailboxes()
  async throws
{
  let store = Gmail(count: 150), failing = Gmail(count: 1), changed = Gmail(count: 1)
  let running = Gmail(count: 150), stopped = Gmail(count: 150)
  let vault = DeliveryFixture()
  func runtime(
    _ workers: [MailboxWorker], replacing previous: RefreshCoordinator? = nil
  ) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: vault.reopen(), workers: workers, replacing: previous,
      hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  }
  let kept = [
    await store.worker(), await failing.worker(), await running.worker(), await stopped.worker(),
  ]
  for index in [0, 2, 3] { try await kept[index].refresh(allowBackfill: { false }) }
  let old = runtime(kept)
  await old.resumeDelivery(foreground: true)
  await failing.failLabels(.init(status: 503, body: ""))
  await old.retry(failing.scope.connection.id)
  await stopped.failPage(.init(status: 503, body: ""))
  await old.retry(stopped.scope.connection.id)
  let pages = await stopped.pages
  let (paging, page) = AsyncStream.makeStream(of: Void.self)
  await running.beforePage {
    page.finish()
    try? await Task.sleep(for: .seconds(600))
  }
  let history = Task { await old.retry(running.scope.connection.id) }
  for await _ in paging {}
  let (started, start) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  await store.beforeLabels {
    start.finish()
    for await _ in gate {}
  }
  let reads = await store.labelReads, failures = await failing.labelReads
  let updated = try #require(await kept[0].savedInbox().coverage.synchronizedAt)
  let attempt = Task { await old.retry(store.scope.connection.id) }
  for await _ in started {}

  // A second attempt can replace the runtime before the first one takes over.
  let middle = runtime(old.reusable, replacing: old)
  await running.beforePage {}
  let new = runtime(middle.reusable + [await changed.worker()], replacing: middle)
  defer { new.retire() }
  await new.takeOver(except: "refused")
  release.finish()
  await attempt.value
  await history.value
  // The attempt finishes once and its history resumes. A new worker asks for its mailbox.
  #expect(await store.labelReads == reads + 1)
  #expect(try #require(await kept[0].savedInbox().coverage.synchronizedAt) > updated)
  try await waitUntil { await store.pages.last == 100 }
  try await waitUntil { await running.pages.last == 100 }
  try await waitUntil { await changed.labelReads >= 1 }
  #expect(await changed.labelReads == 1)
  // History that stopped waits for its own attempt.
  #expect(await stopped.pages == pages)
  // The other failure stays reported without another request.
  #expect(await kept[1].savedInbox().coverage.syncFailure == .unavailable)
  #expect(await failing.labelReads == failures)
}

@Test(.hangLimit) func aWaitThatPassesAsksForAnotherAttempt() async throws {
  let store = Gmail(count: 1), later = Gmail(count: 1)
  let waits = GmailWaits()
  // A result or a longer wait replaces the first one.
  waits.pause(later.scope, until: 1, at: 0)
  waits.pause(later.scope, until: 4_102_444_800_000, at: 0)
  // Earlier limits make the app's own wait longer than this test may take, so only Gmail's time
  // can end it.
  for _ in 0..<3 { waits.pause(store.scope, until: nil, at: 0) }
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 0 }, waits: waits)
  await store.failLabels(
    .init(status: 429, body: #"{"error":{"message":"Retry after 1970-01-01T00:00:01Z"}}"#))
  await #expect(throws: MailboxFailure.gmailLimit(until: 1000)) { try await worker.refresh() }
  var ended = waits.ended.makeAsyncIterator()
  #expect(await ended.next() == store.scope.connection.id)
}

@Test @MainActor func aReplacedWorkerKeepsGmailsWait() async throws {
  let store = Gmail(count: 1)
  let waits = GmailWaits()
  let first = MailboxWorker(mailbox: store, profile: "personal", waits: waits)
  await store.failLabels(
    .init(status: 429, body: #"{"error":{"message":"Retry after 2100-01-01T00:00:00Z"}}"#))
  let limit = MailboxFailure.gmailLimit(until: 4_102_444_800_000)
  await #expect(throws: limit) { try await first.refresh() }
  let second = MailboxWorker(mailbox: store, profile: "personal", waits: waits)
  await #expect(throws: limit) { try await second.scheduledRefresh { true } }
  #expect(await store.labelReads == 1)
  let coverage = await second.savedInbox().coverage
  #expect(coverage.syncFailure == limit && coverage.limits == 1)
  #expect(waits.connections(in: store.scope.account) == [store.scope.connection.id])
  // Removing the connection, or adding it again, ends the wait.
  waits.keep([store.scope])
  #expect(!waits.connections(in: store.scope.account).isEmpty)
  waits.keep([])
  #expect(waits.connections(in: store.scope.account).isEmpty)
}

@Test(.hangLimit) @MainActor func tryAgainKeepsAnotherMailboxesRefusal() async throws {
  let store = Gmail(count: 1), other = Gmail(count: 1)
  let workers = [await store.worker(), await other.worker()]
  for worker in workers { try await worker.refresh() }
  let connections = workers.map { InboxConnection(address: "mara@novak.cz", worker: $0) {} }
  let list = InboxModel(workers: workers)
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot?.rows.count == 2 }
  await other.failWrite(.init(status: 400, body: ""))
  let row = try #require(list.snapshot?.rows.first { $0.id.thread.scope == other.scope })
  list.change(.spam, row.id)
  try await waitFor { !list.saving && list.otherFailure }
  await list.synchronize([connections[0]])
  #expect(list.otherFailure)
  // A window that moved on to the first mailbox still holds the other one's refusal.
  let single = InboxModel(workers: [workers[0]])
  single.notices.rejected = [other.scope]
  let reading = Task { await single.observe(profile: "personal") }
  defer { reading.cancel() }
  try await waitFor { single.snapshot?.rows.count == 1 }
  await single.synchronize([connections[0]])
  #expect(single.otherFailure)
  // The attempt can replace the runtime, and with it the window's scene.
  let vault = DeliveryFixture()
  func scene(_ connections: [InboxConnection], replacing previous: MobileScene?) -> MobileScene {
    MobileScene(
      connections: connections, drafts: DraftRepository(vault), outbox: nil,
      catalog: InterfaceCatalog(), replacing: previous)
  }
  let first = scene(connections, replacing: nil)
  first.inbox.notices.rejected = [other.scope]
  let second = scene(connections, replacing: first)
  #expect(second.inbox.otherFailure)
  // A failure that its own view reported stays too.
  let third = scene(connections, replacing: nil)
  third.inbox.actionRefused()
  #expect(scene(connections, replacing: third).inbox.otherFailure)
  #expect(!scene([connections[0]], replacing: second).inbox.otherFailure)
  await list.synchronize([connections[1]])
  #expect(!list.otherFailure)
}

@Test func gmailsLatestTimeOutlivesRequestsOfReplacedWorkers() async {
  let scope = Gmail(count: 1).scope
  let waits = GmailWaits()
  let start = Int64(Date.now.timeIntervalSince1970 * 1000)
  // A limit without a time still holds back the renewal of watches.
  waits.pause(scope, until: nil, at: start)
  let earlier = waits[scope].pause?.id
  #expect(waits.connections(in: scope.account).isEmpty && waits.paused(in: scope.account))
  // Closing the Inbox ends that wait, and never one that Gmail named.
  let closed = GmailWaits()
  closed.pause(scope, until: nil, at: start)
  closed.close()
  #expect(!closed.paused(in: scope.account))
  closed.pause(scope, until: start + 60_000, at: start)
  // Closing keeps the count that the status names.
  #expect(closed[scope].limits.count == 2)
  closed.close()
  #expect(closed.connections(in: scope.account) == [scope.connection.id])
  DispatchQueue.concurrentPerform(iterations: 10_000) { index in
    waits.pause(scope, until: start + 60_000 + Int64(index), at: start)
    waits.end(scope, earlier)
  }
  #expect(waits[scope].pause?.until == start + 69_999)
}

@Test @MainActor func syncStatusSaysWhatEachMailboxNeeds() throws {
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle")
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let until = Date(timeIntervalSince1970: 1_893_456_000)
  let deadline = Int64(1_893_456_000_000)

  let progress = SyncSummary(.updating(count: 2, percent: 64), catalog: catalog)
  #expect(progress?.label == "Updating 2 accounts · 64%")
  let paused = SyncSummary(.paused(count: 1, until: deadline), catalog: catalog)
  #expect(paused?.label == "Gmail paused" && paused?.detail == "until \(catalog.clock(until))")
  #expect(SyncSummary(.idle, catalog: catalog) == nil)

  let store = Gmail(count: 1)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  func row(_ change: (inout MailboxProjection.Coverage) -> Void) -> SyncRow {
    var coverage = MailboxProjection.Coverage(scope: store.scope)
    change(&coverage)
    let connection = InboxConnection(address: "mara@novak.cz", worker: worker) {}
    return SyncRow(connection: connection, coverage: coverage, sync: coverage.sync)
  }
  func status(_ change: (inout MailboxProjection.Coverage) -> Void) -> String {
    row(change).status(catalog, brief: true) { _ in "just now" }
  }
  #expect(
    status { $0.syncFailure = .gmailLimit(until: deadline) }
      == "Limited by Gmail until \(catalog.clock(until))")
  #expect(
    status {
      $0.syncFailure = .gmailLimit(until: nil)
      $0.limits = 3
    }.hasPrefix("Limited by Gmail, 3rd time today."))
  #expect(
    status {
      $0.downloading = true
      $0.downloaded = 12480
      $0.total = 19500
    } == "Downloading history · \(catalog.number(12480)) of \(catalog.number(19500)) messages")
  #expect(status { $0.synchronizedAt = until } == "Up to date · just now")
  // One mailbox that was never up to date leaves no time for all of them.
  let early = row { $0.synchronizedAt = until.addingTimeInterval(-60) }
  let late = row { $0.synchronizedAt = until }
  #expect([late, early].updated == until.addingTimeInterval(-60))
  #expect([late, row { $0.syncFailure = .unavailable }].updated == nil)
  // Try Again leaves out a mailbox that works and one that waits for a time that Gmail named.
  let past = row { $0.syncFailure = .gmailLimit(until: 1000) }
  let waits = row { $0.syncFailure = .gmailLimit(until: .max / 2) }
  let delayed = row { $0.syncFailure = .gmailLimit(until: nil) }
  #expect(
    [late, waits, past, delayed].retryable.map(\.coverage.syncFailure)
      == [.gmailLimit(until: 1000), .gmailLimit(until: nil)])
  // A refused grant offers authorization, also when a folder failed in the same pass.
  var refused = MailboxProjection.Coverage(scope: store.scope)
  refused.failedFolders = ["Label_1"]
  #expect(refused.sync == .failed)
  refused.syncFailure = .authorizationRequired
  #expect(refused.sync == .refused)
  // The Mac's capsule offers sign-in only when Try Again could not repair any of the accounts.
  let denied = row { $0.syncFailure = .authorizationRequired }
  #expect([late, denied].refused?.count == 1)
  #expect([denied, past].refused == nil)
  #expect([late].refused == nil)
}

// Reconnecting can also replace the worker between two limits.
@Test(arguments: [false, true])
func backfillWaitSurvivesSuccessfulInboxRefresh(replaced: Bool) async throws {
  let store = Gmail(count: 1)
  let clock = Mutex<Int64>(0)
  let waits = GmailWaits()
  func connect() -> MailboxWorker {
    MailboxWorker(
      mailbox: store, profile: "personal", now: { clock.withLock { $0 } }, waits: waits)
  }
  var worker = connect()
  let limit = MailboxFailure.gmailLimit(until: nil)
  for time: Int64 in [0, 60_000] {
    clock.withLock { $0 = time }
    if replaced { worker = connect() }
    try await worker.scheduledRefresh()
    await store.failPage(.init(status: 429, body: ""))
    await #expect(throws: limit) { try await worker.backfillStep() }
  }
  clock.withLock { $0 = 120_000 }
  await #expect(throws: limit) { try await worker.scheduledRefresh() }
  await #expect(throws: limit) { try await worker.backfillStep() }
  #expect(await store.pages == [0, 0])
  clock.withLock { $0 = 180_000 }
  try await worker.scheduledRefresh()
  #expect(try await !worker.backfillStep())
  #expect(await store.pages == [0, 0, 0])
}

@Test(.hangLimit, arguments: [false, true])
func queueWaitSurvivesPartialDrain(manualRefresh: Bool) async throws {
  let store = Gmail(count: 1)
  let clock = Mutex<Int64>(0)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { clock.withLock { $0 } })
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  try await worker.organize(.read, row, in: inbox)
  try await worker.organize(.star, row, in: inbox)
  let limit = MailboxFailure.gmailLimit(until: nil)
  await store.failWrite(.init(status: 429, body: ""))
  await #expect(throws: limit) { try await worker.reconnect() }
  clock.withLock { $0 = 60_000 }
  if manualRefresh { try await worker.refresh(allowBackfill: { false }) }
  await store.beforeReply { await store.failWrite(.init(status: 429, body: "")) }
  await #expect(throws: limit) { try await worker.reconnect() }
  clock.withLock { $0 = 120_000 }
  await #expect(throws: limit) { try await worker.reconnect() }
  #expect(await store.requests == 3)
  clock.withLock { $0 = 180_000 }
  try await worker.reconnect()
  #expect(await store.effects == 2)
  #expect(await worker.savedInbox().coverage.pending == 0)
  // A new limit after the drain starts at one minute again.
  await store.failLabels(.init(status: 429, body: ""))
  await #expect(throws: limit) { try await worker.scheduledRefresh() }
  await store.failLabels(nil)
  clock.withLock { $0 = 240_000 }
  try await worker.scheduledRefresh()
  await worker.close(inbox)
}

@Test(.hangLimit, arguments: [false, true])
func queuedWriteExtendsConcurrentBackfillLimit(refused: Bool) async throws {
  let store = Gmail(count: 1)
  let clock = Mutex<Int64>(0)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { clock.withLock { $0 } })
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  await store.failWrite(
    .init(status: 429, body: #"{"error":{"message":"Retry after 1970-01-01T00:02:00Z"}}"#))
  await store.duringWrite {
    await store.failPage(
      .init(status: 429, body: #"{"error":{"message":"Retry after 1970-01-01T00:01:00Z"}}"#))
    await #expect(throws: MailboxFailure.gmailLimit(until: 60_000)) {
      try await worker.backfillStep()
    }
  }
  let limit = MailboxFailure.gmailLimit(until: 120_000)
  await #expect(throws: limit) { try await worker.scheduledRefresh() }
  #expect(await worker.savedInbox().coverage.syncFailure == limit)
  clock.withLock { $0 = 60_000 }
  await #expect(throws: limit) { try await worker.scheduledRefresh() }
  #expect(await store.requests == 1)
  clock.withLock { $0 = 120_000 }
  if refused {
    await store.failWrite(.init(status: 401, body: ""))
    await #expect(throws: MailboxFailure.authorizationRequired) { try await worker.reconnect() }
    #expect(await worker.savedInbox().coverage.syncFailure == .authorizationRequired)
  }
  try await worker.reconnect()
  let recovered = await worker.savedInbox()
  #expect(recovered.coverage.syncFailure == nil && recovered.coverage.pending == 0)
  #expect(await store.effects == 1)
  await worker.close(inbox)
}

@Test(.hangLimit) func pauseDuringWritePreparationDoesNotSpendAnAttempt() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var updates = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await updates.next()?.rows.first)
  _ = try await worker.archive(row, in: inbox)
  await store.failWrites(1)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  let limit = MailboxFailure.gmailLimit(until: nil)
  await store.duringCommit {
    await store.failPage(.init(status: 429, body: ""))
    await #expect(throws: limit) { try await worker.backfillStep() }
  }
  await #expect(throws: limit) { try await worker.reconnect() }
  let owner = MailboxOwner(store.scope, profile: "personal")
  let state = try InboxState.decode(await store.read().document, owner: owner, graph: false)
  #expect(state.pending?.first?.count == 1)
  #expect(await store.requests == 1)
  await worker.close(inbox)
}

@Test func supersededReadKeepsTheNewerInbox() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  let stale = try await store.read()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  await store.returnOnce(stale)
  let saved = await worker.savedInbox()
  #expect(saved.unread == 1 && saved.coverage.failure == nil)
  var updates = inbox.snapshots.makeAsyncIterator()
  #expect(await updates.next()?.rows.map(\.message.id) == ["1"])
  await worker.close(inbox)
}

@Test(.hangLimit) @MainActor func refreshPublishesProgressAndClearsRecoveredBackfill()
  async throws
{
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let list = InboxModel(workers: [worker])
  let browsing = Task { await list.observe(profile: "personal") }
  defer { browsing.cancel() }
  try await waitFor { list.snapshot?.syncStatus == .idle }
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforeLabels { for await _ in gate {} }
  let refresh = Task { try await worker.scheduledRefresh() }
  try await waitFor { list.snapshot?.syncStatus == .updating(count: 1, percent: nil) }
  release.finish()
  try await refresh.value
  try await waitFor { list.snapshot?.syncStatus == .idle }
  await store.useCache(true)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.backfillStep() }
  try await waitFor { list.actionFailed }
  await store.useCache(false)
  try await worker.scheduledRefresh()
  #expect(try await !worker.backfillStep())
  try await waitFor { list.snapshot?.syncStatus == .idle }
}

@Test(.hangLimit) @MainActor func conflictingSavesDelayHistoryWithoutAFailure() async throws {
  let store = Gmail(count: 250)
  let worker = await store.worker()
  try await worker.refresh(allowBackfill: { false })
  // A step tries three times, so three steps fail and the fourth succeeds.
  await store.overtakeHistory(10)
  await #expect(throws: MailboxFailure.conflict) { try await worker.backfillStep() }
  let waiting = await worker.savedInbox().coverage
  #expect(waiting.syncFailure == nil && !waiting.paused)
  let id = store.scope.connection.id
  let runtime = RefreshCoordinator(
    outbox: DeliveryFixture().reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in },
    retryDelay: .milliseconds(100))
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  await runtime.retry(id)
  #expect(runtime.progress[id]?.syncFailure == nil && runtime.progress[id]?.paused == false)
  try await waitUntil { await worker.savedInbox().coverage.complete }
  #expect(await store.pages == Array(repeating: 0, count: 11) + [100, 200])
  // The runtime's two failed steps end with requests 5 and 8. It waits longer after the second.
  let times = await store.pageTimes
  #expect(times[6] - times[5] >= .milliseconds(100))
  #expect(times[9] - times[8] >= .milliseconds(200))
  #expect(await worker.savedInbox().coverage.downloaded == 250)
  #expect(await worker.reportedFailure == nil)
}

@Test(.hangLimit, arguments: [MailboxFailure.locked, .unavailable])
@MainActor func gmailPauseCannotHideStorageFailure(_ failure: MailboxFailure) async throws {
  let store = Gmail(count: 1)
  let gmail = MailboxWorker(mailbox: store, profile: "personal", now: { 0 })
  try await gmail.refresh()
  let broken = Offline("broken", account: "account", failure: failure).worker()
  let vault = DeliveryFixture()
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [gmail, broken],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  let all = InboxModel(workers: runtime.workers), folder = InboxModel(workers: runtime.workers)
  let first = Task { await all.observe(profile: "personal") }
  let second = Task {
    await folder.observe(
      profile: "personal", view: .folder(connection: store.scope.connection.id, name: "removed"))
  }
  defer { first.cancel(); second.cancel() }
  try await waitFor { all.snapshot != nil && folder.snapshot != nil }
  #expect(folder.snapshot?.coverage.first?.dropped == true && folder.snapshot?.rows.count == 1)
  let reply = GmailReply(
    status: failure == .locked ? 429 : 403,
    body:
      #"{"error":{"message":"Retry after 2030-01-01T00:00:00.000Z","errors":[{"reason":"userRateLimitExceeded"}]}}"#
  )
  await store.failLabels(reply)
  #expect(await runtime.handleWake(.foreground) == .failed)
  let limit = MailboxFailure.gmailLimit(until: 1_893_456_000_000)
  #expect(runtime.progress[store.scope.connection.id]?.syncFailure == limit)
  try await waitFor {
    all.snapshot?.coverage.first?.syncFailure == limit
      && folder.snapshot?.coverage.first?.syncFailure == limit
  }
  #expect(all.snapshot?.syncStatus == .attention(count: 2))
  #expect(all.actionFailed && all.snapshot?.coverage.last?.failure == failure)
  #expect(folder.snapshot?.syncStatus == .paused(count: 1, until: 1_893_456_000_000))
  #expect(!folder.actionFailed && folder.snapshot?.rows.count == 1)
  folder.select(folder.snapshot?.rows.first?.id)
  await store.failLabels(nil)
  await store.lock(true)
  #expect(await runtime.handleWake(.background) == .failed)
  try await waitFor { folder.selection == nil }
  #expect(
    folder.snapshot?.rows.isEmpty == true && folder.snapshot?.syncStatus == .attention(count: 1))
  await store.lock(false)
  #expect(await runtime.handleWake(.foreground) == .failed)
  try await waitFor { folder.snapshot?.rows.count == 1 }
  #expect(folder.snapshot?.syncStatus == .paused(count: 1, until: 1_893_456_000_000))
}

@Test func combinedHistoryCountsOnlyIncompletePasses() async throws {
  let a = Gmail(count: 250), b = Gmail(count: 350)
  let workers = [await a.worker(), await b.worker()]
  for worker in workers {
    try await worker.refresh(allowBackfill: { false })
    try await worker.backfillStep()
  }
  let window = try SearchCoordinator(
    account: a.scope.account, profile: "personal", workers: workers)
  let partial = try await window.project(.inboxes, query: "is:unread")
  #expect(partial.syncStatus == .updating(count: 2, percent: 33))
  #expect(partial.coverage.allSatisfy { !$0.complete && $0.downloaded == 100 })
  while try await workers[0].backfillStep() {}
  #expect(try await window.project(.inboxes).syncStatus == .updating(count: 1, percent: 28))
  while try await workers[1].backfillStep() {}
  #expect(try await window.project(.inboxes).syncStatus == .idle)
  await window.close()
}

@Test(.hangLimit) @MainActor func revocationInvalidatesEveryConnection() async throws {
  let first = Offline("a", account: "revoked"),
    revoked = Offline("b", account: "revoked", failure: .deviceRevoked)
  let worker = first.worker()
  let other = InboxModel(workers: [worker])
  async let observing: Void = other.observe(profile: "personal")
  try await waitFor { other.snapshot != nil }
  other.select(try #require(other.snapshot?.rows.first { $0.message.id == "returned" }?.id))
  try await waitFor { other.body != nil }
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal",
    workers: [worker, revoked.worker()])
  let inbox = MailboxSelection.folder(connection: "a", name: "INBOX")
  let row = try #require(try await window.project(inbox).rows.first)
  try await window.select([row.id])
  await #expect(throws: MailboxFailure.deviceRevoked) { try await window.project(.inboxes) }
  #expect(await window.selection.isEmpty)
  await observing
  #expect(other.snapshot == nil && other.selection == nil && other.body == nil)
  await #expect(throws: MailboxFailure.invalidated) { try await window.reader(row.id) }
  await #expect(throws: MailboxFailure.deviceRevoked) { try await window.project(inbox) }
}

@Test(.hangLimit) @MainActor
func closingDuringPeerOpenStillRevokesOtherWindows() async throws {
  let account = UUID().uuidString
  let worker = Offline("a", account: account).worker()
  let other = InboxModel(workers: [worker])
  let watching = Task { await other.observe(profile: "personal") }
  defer { watching.cancel() }
  try await waitFor { other.snapshot?.rows.isEmpty == false }

  let gate = Gate()
  defer { gate.open() }
  var revoked = Offline("b", account: account, failure: .deviceRevoked)
  revoked.readGate = gate
  let opening = InboxModel(workers: [worker], peers: [revoked.worker()])
  let observation = Task { await opening.observe(profile: "personal", observeRecovery: true) }
  await gate.entered()
  await opening.window?.close()
  gate.open()
  await observation.value
  try await waitUntil { other.snapshot == nil }
}

@Test(arguments: [true, false]) func groupedUndoStaysInItsWindow(failSecond: Bool) async throws {
  let first = Gmail(count: 2), second = Gmail(count: 2)
  let workers = [await first.worker(), await second.worker()]
  for worker in workers { try await worker.refresh() }
  let locked = Offline("locked", account: "account", failure: .locked)
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: [locked.worker()] + workers)
  let other = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: workers)
  let all = try await window.project(.inboxes)
  #expect(all.rows.count == 4 && all.threads.count == 4 && all.unread == 4)
  try await window.select(Set(all.rows.map(\.id)))
  #expect(await window.offers(.archive))
  #expect(await other.selection.isEmpty)
  let revision = try await first.read().revision.number
  if failSecond { await second.failCommit() }
  let outcome = try await window.apply(.archive)
  #expect(outcome.changed == (failSecond ? 2 : 4))
  #expect(outcome.failures[second.scope] == (failSecond ? .unavailable : nil))
  #expect(try await first.read().revision.number == revision + 1)
  #expect(try await other.project(.inboxes).rows.count == (failSecond ? 2 : 0))
  await #expect(throws: MailboxFailure.invalidated) { try await other.undo() }
  #expect(try await window.undo().changed == outcome.changed)
  await #expect(throws: MailboxFailure.invalidated) { try await window.undo() }
  #expect(try await window.reconnect() == [locked.scope: .locked])
  #expect(try await other.project(.inboxes).rows.count == 4)
  let inbox = try await workers[0].open(profile: "personal")
  let folder = try await workers[0].folder("Label_2", in: inbox)
  #expect(folder.map(\.message.id) == ["2", "1"])
  await workers[0].close(inbox)
  #expect(await first.effects == 4)
  #expect(await second.effects == (failSecond ? 0 : 4))
  await window.close()
  await other.close()
}

@Test(.hangLimit) func gmailOpensServerMatchesAndCachesOnlyListedBodies() async throws {
  // Body reads share four places per account, and this test holds one while it needs another.
  let store = Gmail(count: 1, account: UUID().uuidString)
  let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 1_797_242_410_000 })
  try await worker.refresh()
  await store.change(["2"], to: ["INBOX"], event: "messagesAdded")
  await store.change(["3"], to: ["TRASH"], event: "messagesAdded")
  await store.change(["4"], to: ["SPAM"], event: "messagesAdded")
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let result = try await window.project(.inboxes, query: "invoice", online: true)
  #expect(result.online.map(\.id.message) == ["2", "1"])
  let other = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let listed = try #require(try await other.project(.inboxes).rows.first?.id)
  let transient = try #require(result.online.first?.id)
  // This device has not saved it.
  try await window.select([transient])
  #expect(await !window.offers(.archive))
  #expect(try await window.reader(transient).plainText == "Invoice 2")
  let (pending, started) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforeReply {
    started.yield()
    for await _ in gate { break }
  }
  let first = Task { try await window.reader(listed) }
  for await _ in pending { break }
  try await worker.refresh(allowBackfill: { false })
  let refreshed = try await other.project(.inboxes)
  try #require(refreshed.rows.contains { $0.id == listed })
  // The second read finds no saved body, then stops until the first one has saved it and ended.
  let missed = Gate()
  defer { missed.open() }
  await store.duringRead { try? await missed.hold() }
  let second = Task { try await other.reader(listed) }
  await missed.entered()
  // A cancelled wait ends early, and the first read would then stop at the gate instead.
  try Task.checkCancellation()
  release.finish()
  await #expect(throws: MailboxFailure.invalidated) { try await first.value }
  missed.open()
  let opened = try await second.value
  #expect(opened.plainText == "Invoice 1")
  let reads = await store.mailboxReads
  #expect(try await other.reader(listed).plainText == "Invoice 1")
  #expect(await store.mailboxReads == reads)
  #expect(await store.bodyRequests == 4)
  #expect(await store.admissions == [["2", "1"]])
  #expect(await Array(store.savedBodies.keys) == ["1"])
  await other.close()
  #expect(try await window.project(.inboxes, query: "invoice").rows.map(\.id.message) == ["1"])
  await store.change((5...51).map(String.init), to: ["INBOX"], event: "messagesAdded")
  let inbox = try await worker.open(profile: "personal")
  await #expect(throws: MailboxFailure.unavailable) {
    try await worker.search("invoice", in: inbox)
  }
  await worker.close(inbox)
  await window.close()
}

@Test(.hangLimit, arguments: [false, true])
@MainActor func liveSearchKeepsMatchesInNewestFirstOrder(acrossMailboxes: Bool) async throws {
  let first = Gmail(count: 6), second = Gmail(count: 2)
  for index in 1...6 { await first.received(String(index), at: (index % 2) * 86400 + index) }
  await first.received("4", at: 2)
  var workers = [await first.worker()]
  if acrossMailboxes { workers.append(await second.worker()) }
  for worker in workers { try await worker.refresh() }
  let model = InboxModel(workers: workers)
  let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
  defer { observing.cancel() }
  try await waitFor { model.snapshot != nil }
  let expected = ["5", "3", "1", "6", "2", "4"] + (acrossMailboxes ? ["2", "1"] : [])
  for offset in 0..<3 {
    let rows = try #require(model.snapshot?.rows)
    #expect(rows.map(\.id.message) == Array(expected.dropFirst(offset)))
    #expect(rows.allSatisfy { $0.message.unread })
    let row = try #require(rows.first)
    model.change(.toggleRead, row.id)
    try await waitFor {
      !model.saving
        && (model.actionFailed || model.unavailable || model.snapshot?.rows.count == rows.count - 1)
    }
    try #require(!model.unavailable && !model.actionFailed, "Mark read at offset \(offset)")
  }
}

@Test @MainActor func widenedSearchWaitsForReadableVisibilityPreferences() throws {
  let workers = [
    Offline("hidden").worker(), Offline("shown").worker(),
    Offline("other", account: "elsewhere").worker(),
  ]
  let document =
    #"{"profiles":[{"profile":"personal","fields":{"sectionShown:hidden":{"value":false,"at":1}}}]}"#
  let visible = try PreferenceStore.visibleInboxes(
    workers, account: "test", profile: "personal", document: document)
  #expect(visible.map { $0.scope.connection.id } == ["shown"])
  #expect(throws: SyncFailure.rejected) {
    try PreferenceStore.visibleInboxes(
      workers, account: "test", profile: "personal", document: "{}")
  }
}

// The list opens with the saved settings. A sync that finishes later can hide one of its mailboxes.
@Test(.hangLimit) @MainActor func aSyncedHideReachesAnOpenList() async throws {
  let stores = [Gmail(count: 1), Gmail(count: 2)]
  var workers = [MailboxWorker]()
  for store in stores {
    workers.append(await store.worker())
    try await workers.last?.refresh(allowBackfill: { false })
  }
  let account = stores[0].scope.account
  let vault = ScenarioPreferences()
  let store = PreferenceStore(vault, account: account)
  let model = InboxModel(workers: workers, preferences: store)
  var observing = Task { await model.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitFor { model.snapshot?.rows.count == 3 }
  #expect(await !model.listsOtherMailboxes())
  let hidden = stores[1].scope.connection.id.rawValue
  let remote =
    #"{"profile":"personal","fields":{"sectionShown:\#(hidden)":{"value":false,"at":1}}}"#
  #expect(
    try await vault.push(
      .inbox, account: account.id, profile: "personal", document: remote, over: nil))
  try await store.synchronize(.inbox, profile: "personal")
  // Reading the list again would close an open message.
  model.select(model.snapshot?.rows.first?.id)
  #expect(await !model.listsOtherMailboxes())
  model.select(nil)
  #expect(await model.listsOtherMailboxes())
  observing.cancel()
  observing = Task { await model.observe(profile: "personal") }
  try await waitFor { model.snapshot?.rows.count == 1 }
  #expect(await !model.listsOtherMailboxes())
}

@Test(.hangLimit) @MainActor func widenedSearchChecksReadAccessPerMailbox()
  async throws
{
  let live = Gmail(count: 1, account: "test")
  let worker = await live.worker()
  try await worker.refresh()
  let offline = Offline("offline")
  let model = InboxModel(workers: [worker, offline.worker()])
  let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
  defer { observing.cancel() }
  try await waitFor { model.snapshot != nil }
  let rows = try #require(model.snapshot).rows
  let cached = try #require(rows.first { $0.id.thread.scope == offline.scope })
  let online = try #require(rows.first { $0.id.thread.scope == worker.scope })
  #expect(!model.canMarkRead(cached) && model.canMarkRead(online))
  model.change(.toggleRead, cached.id)
  #expect(!model.saving)
}

@Test(.hangLimit) @MainActor func widenedRefreshRetainsTheReaderAndUndo() async throws {
  let first = Gmail(count: 2), second = Gmail(count: 1)
  let workers = [await first.worker(), await second.worker()]
  for worker in workers { try await worker.refresh() }
  var reconnected = [MailboxScope]()
  let connections = workers.map { worker in
    InboxConnection(address: "test@example.org", worker: worker) {
      reconnected.append(worker.scope)
    }
  }
  let model = InboxModel(workers: workers)
  let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
  defer { observing.cancel() }
  try await waitFor { model.snapshot?.rows.count == 3 }
  let rows = try #require(model.snapshot).rows
  model.select(rows.last?.id)
  model.change(.archive, rows[0].id)
  try await waitFor { !model.saving && model.canUndo && model.snapshot?.rows.count == 2 }
  let restart = await model.refreshSearch(profile: "personal", connections: connections)
  #expect(!restart && reconnected == workers.map(\.scope))
  #expect(model.canUndo && model.selection == rows.last?.id)
  model.restore()
  try await waitFor { !model.saving && model.snapshot?.rows.count == 3 }
}

@Test(.hangLimit) @MainActor func windowsCanUndoSeparateArchives() async throws {
  let store = Gmail(count: 2)
  let worker = await store.worker()
  try await worker.refresh()
  let first = InboxModel(workers: [worker]), second = InboxModel(workers: [worker])
  let a = Task { await first.observe(profile: "personal") }
  let b = Task { await second.observe(profile: "personal") }
  defer { a.cancel(); b.cancel() }
  try await waitFor { first.snapshot != nil && second.snapshot != nil }
  first.select(first.snapshot?.rows.first?.id)
  first.archive()
  try await waitFor { first.canUndo && second.snapshot?.rows.count == 1 }
  #expect(!second.canUndo)
  second.select(second.snapshot?.rows.first?.id)
  second.archive()
  try await waitFor { second.canUndo && first.snapshot?.rows.isEmpty == true }
  try #require(first.canUndo)
  first.restore()
  try await waitFor {
    !first.saving && first.snapshot?.rows.count == 1 && second.snapshot?.rows.count == 1
  }
  #expect(second.snapshot?.rows.first?.message.id == "2")
  #expect(!first.canUndo && second.canUndo)
  // The next write to fail must be the archive's, not one still being sent.
  try await waitFor { first.snapshot?.pending == 0 && second.snapshot?.pending == 0 }

  // A rejection reported by the other window's Refresh only withdraws the affected receipt.
  // The sends that end the two changes above can each try the archive before its own window does.
  await store.failWrites(3)
  first.select(first.snapshot?.rows.first?.id)
  first.archive()
  try await waitFor { first.canUndo && first.actionFailed }
  await store.change(["2"], to: nil, event: "messagesDeleted")
  await second.synchronize([
    InboxConnection(address: "test@example.org", worker: worker) {
      try? await worker.scheduledRefresh { true }
    }
  ])
  try await waitFor { !first.canUndo }
  #expect(second.canUndo)
}

@Test(.hangLimit) @MainActor func refreshJoinsRecoveredMailbox() async throws {
  let a = Gmail(count: 1), b = Gmail(count: 1)
  let workers = [await a.worker(), await b.worker()]
  for worker in workers { try await worker.refresh() }
  await b.lock(true)
  let model = InboxModel(workers: workers)
  let initial = Task { await model.observe(profile: "personal") }
  defer { initial.cancel() }
  try await waitFor { model.snapshot != nil }
  #expect(model.actionFailed && model.snapshot?.rows.count == 1)
  await b.lock(false)
  await model.synchronize([InboxConnection(address: "test@example.org", worker: workers[1]) {}])
  try await waitFor { model.snapshot?.rows.count == 2 }
  #expect(!model.actionFailed)
  await b.change(["1"], to: ["INBOX"], event: "labelsRemoved")
  try await workers[1].refresh()
  try await waitFor { model.unread == 1 }
  let replacement = Task { await model.observe(profile: "personal") }
  defer { replacement.cancel() }
  await initial.value
  try await waitFor { model.snapshot != nil }
  #expect(!model.unavailable && model.snapshot?.rows.count == 2)
}

@Test(.hangLimit) func actionSupersedesPendingProviderSearch() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let (pending, started) = AsyncStream.makeStream(of: Void.self)
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  await store.beforeSearchReply {
    started.yield()
    for await _ in gate { break }
  }
  let (saved, sink) = AsyncStream.makeStream(of: MailboxProjection.self)
  let online = Task {
    try await window.project(.inboxes, query: "is:unread", online: true) { sink.yield($0) }
  }
  for await _ in pending { break }
  var updates = saved.makeAsyncIterator()
  let id = try #require(await updates.next()?.rows.first?.id)
  try await window.select([id])
  #expect(try await window.apply(.toggleRead).changed == 1)
  release.finish()
  await #expect(throws: MailboxFailure.cancelled) { try await online.value }
  #expect(try await window.project(.inboxes, query: "is:unread").rows.isEmpty)
  await window.close()
}

@Test(arguments: ["TRASH", "SPAM"]) func gmailSearchAfterLeavingAllMail(folder: String) async throws
{
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder(folder, in: inbox)
  await store.change(["1"], to: [folder, "UNREAD"], event: "labelsAdded")
  try await worker.refresh()
  await worker.close(inbox)
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let view = MailboxSelection.folder(connection: store.scope.connection.id, name: folder)
  #expect(try await window.project(view, query: "is:unread").rows.map(\.message.id) == ["1"])
  #expect(try await window.project(.unified(.all), query: "is:unread").rows.isEmpty)
  await window.close()
}

@Test(arguments: [true, false]) func gmailSpamRefusesNewDraftOnReplay(undo: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.spam).changed == 1)
  let other = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  _ = try await other.project(.inboxes)
  if undo { #expect(try await window.undo().changed == 1) }
  await gmail.change(["1"], to: ["DRAFT"], event: "labelsAdded")
  try await worker.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("1") == ["DRAFT"])
  #expect(try await other.reconnect().isEmpty)
  let failures = try await window.reconnect()
  #expect(failures.isEmpty == undo)
  #expect(try await window.reconnect().isEmpty)
  await other.close()
  await window.close()
}

@Test(.hangLimit) @MainActor func spamNoticeSurvivesClosingSearch() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let list = InboxModel(workers: [worker])
  let search = Task { await list.observe(profile: "personal", query: "is:unread") }
  defer { search.cancel() }
  try await waitFor { list.loadedQuery != nil }
  let row = try #require(list.snapshot?.rows.first)
  await gmail.failWrites(1)
  list.change(.spam, row.id)
  try await waitFor { !list.saving && list.actionFailed }
  search.cancel()
  await search.value
  let inbox = Task { await list.observe(profile: "personal") }
  defer { inbox.cancel() }
  try await waitFor { list.loadedQuery == "" }
  #expect(!list.actionFailed)
  #expect(list.snapshot?.pending == 1)
  await gmail.change(["1"], to: ["DRAFT"], event: "labelsAdded")
  try await worker.reconnect()
  try await waitFor { list.snapshot?.pending == 0 }
  #expect(list.actionFailed)
  #expect(await gmail.effects == 0)
  let reopened = Task { await list.observe(profile: "personal", query: "is:unread") }
  defer { reopened.cancel() }
  try await waitFor { list.loadedQuery == "is:unread" }
  #expect(list.actionFailed)
  list.acknowledgeFailure()
  #expect(!list.actionFailed)
}

@Test func spamUndoRejectionOnlyReachesItsOriginatingWindow() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let other = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  _ = try await other.project(.inboxes)
  try await window.select([row.id])
  #expect(try await window.apply(.spam).changed == 1)
  try await worker.reconnect()
  #expect(try await window.undo().changed == 1)
  await gmail.lock(true)
  #expect(await worker.savedInbox().coverage.failure == .locked)
  await gmail.lock(false)
  await gmail.change(["1"], to: ["SPAM", "DRAFT"], event: "labelsAdded")
  try await worker.reconnect()
  #expect(try await other.reconnect().isEmpty)
  #expect(try await window.reconnect()[gmail.scope] == .unavailable)
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1").contains("DRAFT"))
  await other.close()
  await window.close()
}

@Test func gmailSpamUndoKeepsHiddenSentSiblingOutOfInbox() async throws {
  let gmail = Gmail(count: 2)
  await gmail.groupThreads()
  await gmail.change(["2"], to: ["SENT"], event: "labelsAdded")
  func message(_ id: String, _ label: String) -> InboxMessage {
    InboxMessage(
      id: id, thread: "conversation", sender: "Pat", address: "pat@example.org",
      subject: "Letter \(id)", preview: "", receivedAt: "2026-10-10T12:00:00.123Z",
      labels: [label], recipients: nil, attachment: false, list: nil)
  }
  let state = InboxState(
    messages: [message("1", "INBOX")], checkpoint: .init(historyId: "2"),
    views: [.init(label: "SENT", messages: [message("2", "SENT")])])
  _ = try await gmail.commit(
    document: state.encoded(over: nil), expectedRevision: gmail.read().revision)
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [await gmail.worker()])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.select([row.id])
  let result = try await window.apply(.spam)
  #expect(result.changed == 2 && result.hasUndo)
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("2").contains("SPAM"))
  #expect(try await window.undo().changed == 2)
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1").contains("INBOX"))
  #expect(await gmail.state("2") == ["SENT"])
  await window.close()
}

@Test func spamIncludesUnmatchedThreadMembersButNeverDrafts() async throws {
  let gmail = Gmail(count: 1)
  func message(_ id: String, _ labels: [String]) -> InboxMessage {
    InboxMessage(
      id: id, thread: "conversation", sender: "Pat", address: "pat@example.org",
      subject: "Letter \(id)", preview: "", receivedAt: "2026-10-10T12:00:00.123Z",
      labels: labels, recipients: nil, attachment: false, list: nil)
  }
  let state = InboxState(
    messages: [
      message("A", ["INBOX", "UNREAD"]), message("B", ["INBOX"]),
      message("C", ["INBOX", "DRAFT"]),
    ], checkpoint: .init(historyId: "1"))
  _ = try await gmail.commit(
    document: state.encoded(over: nil), expectedRevision: gmail.read().revision)
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [await gmail.worker()])
  let draft = try #require(
    try await window.project(.unified(.all)).rows.first { $0.message.id == "C" })
  try await window.select([draft.id])
  #expect(await !window.offers(.spam))
  await #expect(throws: MailboxFailure.invalidated) { try await window.apply(.spam) }
  let matches = try await window.project(.inboxes, query: "is:unread")
  #expect(matches.rows.map(\.message.id) == ["A"])
  try await window.select(Set(matches.rows.map(\.id)))
  let result = try await window.apply(.spam)
  #expect(result.changed == 2 && result.hasUndo)
  #expect(try await window.project(.inboxes).rows.map(\.message.id) == ["C"])
  #expect(try await window.undo().changed == 2)
  #expect(try await window.project(.inboxes).rows.count == 3)
  await window.close()
}

@Test func spamUsesTheSelectedMailboxAndKeepsUndo() async throws {
  let gmail = Gmail(count: 1)
  let imap = IMAPFixture(account: gmail.scope.account.id)
  let workers = [await gmail.worker(), MailboxWorker(mailbox: imap, profile: "personal")]
  for worker in workers { try await worker.refresh() }
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: workers)
  let inbox = try await window.project(.inboxes)
  let source = try #require(inbox.rows.first { $0.id.thread.scope == gmail.scope })
  let other = try #require(inbox.rows.first { $0.id.thread.scope == imap.scope })
  try await window.select([other.id])
  #expect(await window.offers(.trash))
  #expect(await !window.offers(.spam))
  await #expect(throws: MailboxFailure.invalidated) { try await window.apply(.spam) }
  try await window.select([source.id])
  #expect(await window.offers(.spam))
  let outcome = try await window.apply(.spam)
  #expect(outcome.changed == 1 && outcome.hasUndo)
  let owner = MailboxOwner(gmail.scope, profile: "personal")
  let saved = try InboxState.decode(await gmail.read().document, owner: owner, graph: false)
  #expect(saved.pending?.first?.action.kind == .spam)
  #expect(try await window.project(.inboxes).rows.map(\.id) == [other.id])
  #expect(try await window.undo().changed == 1)
  #expect(try await window.project(.inboxes).rows.contains { $0.id == source.id })
  await window.close()
}

@Test(arguments: [MailboxSelection.Role.spam, .trash]) func gmailRestoresAfterRelaunch(
  role: MailboxSelection.Role
) async throws {
  let gmail = Gmail(count: 2)
  await gmail.groupThreads()
  let first = await gmail.worker()
  try await first.refresh()
  let reading = try await first.open(profile: "personal")
  _ = try await first.folder(role.rawValue, in: reading)
  await gmail.change(["1", "2"], to: [role.rawValue], event: "labelsAdded")
  try await first.refresh()
  await first.close(reading)
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [first])
  let view = MailboxSelection.unified(role)
  let row = try #require(
    try await window.project(view).rows.first { $0.message.id == "1" })
  try await window.select([row.id])
  for action in [SearchCoordinator.Action.archive, .trash, .spam] {
    #expect(await !window.offers(action))
  }
  #expect(await window.offers(.restore))
  // Not Spam returns the Thread that Move to Spam took. Trash holds single messages.
  let count = role == .spam ? 2 : 1
  let outcome = try await window.apply(.restore)
  #expect(outcome.changed == count && outcome.hasUndo == (role == .spam))
  #expect(try await window.project(view).rows.count == 2 - count)
  #expect(try await window.project(.inboxes).rows.count == count)
  await window.close()

  // Only the saved document reaches the next launch, which sends each change once.
  let second = await gmail.worker()
  let reopened = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [second])
  #expect(try await reopened.project(.inboxes).rows.count == count)
  #expect(await gmail.effects == 0)
  #expect(try await reopened.reconnect().isEmpty)
  #expect(try await reopened.reconnect().isEmpty)
  #expect(await gmail.effects == count)
  #expect(await gmail.state("1") == ["INBOX"])
  #expect(await gmail.state("2") == (role == .spam ? ["INBOX"] : ["TRASH"]))
  await reopened.close()
}

@Test(arguments: [true, false]) func gmailNotSpamUndoReturnsTheThreadToSpam(sent: Bool) async throws
{
  let gmail = Gmail(count: 2)
  await gmail.groupThreads()
  let worker = await gmail.worker()
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let source = try #require(try await window.project(.inboxes).rows.first)
  try await window.select([source.id])
  _ = try await window.apply(.spam)
  #expect(try await window.reconnect().isEmpty)
  let effects = await gmail.effects
  try await open(.spam, on: worker)
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.restore).hasUndo)
  if sent {
    #expect(try await window.reconnect().isEmpty)
    for id in ["1", "2"] { #expect(await gmail.state(id).contains("INBOX")) }
  }
  #expect(try await window.undo().changed == 2)
  #expect(await !window.canUndo())
  #expect(try await window.project(.inboxes).rows.isEmpty)
  #expect(try await window.reconnect().isEmpty)
  for id in ["1", "2"] {
    let labels = await gmail.state(id)
    #expect(labels.contains("SPAM") && !labels.contains("INBOX"))
  }
  #expect(await gmail.effects == effects + (sent ? 4 : 0))
  await window.close()
}

@MainActor private func openSpam(_ messages: [String], on gmail: Gmail) async throws -> (
  InboxModel, Task<Void, Never>
) {
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(messages, to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let model = InboxModel(workers: [worker])
  let observing = Task { await model.observe(profile: "personal", view: .unified(.spam)) }
  try await waitFor { model.snapshot?.rows.count == messages.count }
  return (model, observing)
}

private func open(_ role: MailboxSelection.Role, on worker: MailboxWorker) async throws {
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder(role.rawValue, in: inbox)
  await worker.close(inbox)
}

@Test(arguments: [MailboxSelection.Role.spam, .trash]) func refusedRestoreReturnsTheRowAndReportsIt(
  role: MailboxSelection.Role
) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: [role.rawValue], event: "labelsAdded")
  try await open(role, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(role)).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.restore)
  await gmail.failWrite(GmailReply(status: 400, body: ""))
  #expect(try await window.reconnect() == [gmail.scope: .unavailable])
  #expect(try await window.project(.inboxes).rows.isEmpty)
  #expect(try await window.project(.unified(role)).rows.map(\.message.id) == ["1"])
  #expect(await gmail.state("1") == [role.rawValue])

  await gmail.useCache(true)
  let offline = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [await gmail.worker()])
  let saved = try await offline.project(.unified(role))
  try await offline.select([try #require(saved.rows.first).id])
  #expect(saved.rows.first.flatMap(saved.removed) == role)
  #expect(await !offline.offers(.restore))
  await offline.close()
  await window.close()
}

@Test(arguments: [MailboxSelection.Role.spam, .trash]) func restoreRefusesNewDraftsOnReplay(
  role: MailboxSelection.Role
) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: [role.rawValue], event: "labelsAdded")
  try await open(role, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(role)).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.restore)
  await gmail.change(["1"], to: [role.rawValue, "DRAFT"], event: "labelsAdded")
  _ = try await window.reconnect()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("1") == [role.rawValue, "DRAFT"])
  await window.close()

  for copy in [false, true] {
    let store = IMAPFixture(choices: ["junk": "Saved"])
    if copy { await store.useCopy() } else { await store.allowMoves() }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let folder = role == .spam ? "Saved" : "Bin"
    let row = try #require(try await worker.folder(folder, in: inbox).first)
    try await worker.organize(.restore(from: role.rawValue), row, in: inbox)
    await store.setFlags(["\\Draft"])
    try await worker.reconnect()
    #expect(await store.changes.isEmpty)
    #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
    // The returned row no longer offers a move the server refuses.
    let window = try SearchCoordinator(
      account: store.scope.account, profile: "personal", workers: [worker])
    let kept = try #require(try await window.project(.unified(role)).rows.first)
    try await window.select([kept.id])
    #expect(await !window.offers(.restore))
    await window.close()
    await worker.close(inbox)
  }
}

@Test(.hangLimit) func discardingARefusedNotSpamCancelsItsUndo() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.restore)
  await gmail.failWrites(4)
  #expect(try await window.reconnect() == [gmail.scope: .unavailable])
  #expect(try await window.undo().changed == 1)
  for _ in 0..<3 { #expect(try await window.reconnect() == [gmail.scope: .unavailable]) }
  // Gmail refuses the fifth attempt, and the connection drops before the labels are read again.
  await gmail.failWrite(.init(status: 400, body: ""))
  await gmail.duringCommit {
    await gmail.duringCommit { await gmail.failRequests(.unavailable) }
  }
  #expect(try await window.reconnect() == [gmail.scope: .unavailable])
  let id = try #require(
    try await window.project(.inboxes).coverage.flatMap(\.changes).first?.token)
  try await worker.recover(id, .discard)
  await gmail.failRequests(nil)
  await gmail.change(["1"], to: ["Label_1"], event: "labelsRemoved")
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1") == ["Label_1"])
  await window.close()
}

@Test func notSpamUndoLeavesMailAnotherClientMoved() async throws {
  let gmail = Gmail(count: 2)
  await gmail.groupThreads()
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1", "2"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.restore).changed == 2)
  await gmail.change(["2"], to: ["Label_1"], event: "labelsRemoved")
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1") == ["INBOX"])
  #expect(try await window.undo().changed == 1)
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1") == ["SPAM"])
  #expect(await gmail.state("2") == ["Label_1"])
  await window.close()
}

// #4792: the refresh saves the move after Not Spam found the message still in Spam. Undo does not
// reverse a move that another client made.
@Test(arguments: [2, 3], ["Label_1", "TRASH", "INBOX"]) func notSpamLeavesMailMovedWhileItIsSent(
  earlierReads: Int, destination: String
) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.restore).changed == 1)
  await gmail.overtakeRead(after: earlierReads) {
    await gmail.change(["1"], to: [destination], event: "labelsRemoved")
    do { try await worker.refresh() } catch { Issue.record(error) }
  }
  try await worker.reconnect()
  #expect(await gmail.state("1") == [destination])
  _ = try? await window.undo()
  try await worker.reconnect()
  await window.close()
  #expect(await gmail.state("1") == [destination])
}

@Test(arguments: [2, 3]) func undoOfNotSpamLeavesMailMovedWhileItIsSent(earlierReads: Int)
  async throws
{
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.restore).changed == 1)
  try await worker.reconnect()
  #expect(await gmail.state("1") == ["INBOX"])
  #expect(try await window.undo().changed == 1)
  await gmail.overtakeRead(after: earlierReads) {
    await gmail.change(["1"], to: ["Label_1"], event: "labelsRemoved")
    do { try await worker.refresh() } catch { Issue.record(error) }
  }
  try await worker.reconnect()
  await window.close()
  #expect(await gmail.state("1") == ["Label_1"])
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

@Test(arguments: [2, 3]) func spamLeavesMailThatBecomesADraftWhileItIsSent(earlierReads: Int)
  async throws
{
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.spam).changed == 1)
  await gmail.overtakeRead(after: earlierReads) {
    await gmail.change(["1"], to: ["DRAFT"], event: "labelsAdded")
    do { try await worker.refresh() } catch { Issue.record(error) }
  }
  try await worker.reconnect()
  await window.close()
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("1") == ["DRAFT"])
  #expect(try await worker.read().1.pending?.isEmpty != false)
}

@Test(arguments: [3, 30] as [UInt32]) func imapNotSpamUndoLeavesMailAnotherClientMoved(
  gone: UInt32
) async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Saved", in: inbox)
  let base = await store.read()
  var state = try IMAPState.decode(base.document)
  let index = try #require(state.mailboxes.firstIndex { $0.name == "Saved" })
  let first = try #require(state.mailboxes[index].cache.messages.first)
  var second = IMAPState.Message(
    id: "9.30.Saved", folder: "Saved", uidValidity: 9, uid: 30, sender: first.sender,
    address: first.address, subject: first.subject, preview: first.preview,
    receivedAt: first.receivedAt, unread: first.unread)
  second.messageID = "<second@example.org>"
  second.thread = first.thread
  state.mailboxes[index].cache.messages.append(second)
  _ = try await store.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)

  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  #expect(try await window.apply(.restore).changed == 2)
  await store.expunge(gone, in: "Saved")
  // IMAP reports the message it no longer finds. The other one still moves.
  #expect(try await window.reconnect() == [store.scope: .unavailable])
  let kept = gone == 3 ? 30 : 3
  #expect(await store.moved == ["\(kept) Saved -> INBOX"])
  #expect(await window.canUndo())
  #expect(try await window.undo().changed == 1)
  #expect(try await window.reconnect().isEmpty)
  #expect(await store.moved == ["\(kept) Saved -> INBOX", "4 INBOX -> Saved"])
  await window.close()
  await worker.close(inbox)
}

@Test(arguments: [true, false]) func notSpamUndoFollowsAnInterruptedMove(
  replyLost: Bool
) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.restore)
  if replyLost { await gmail.loseReply() } else { await gmail.failWrites(1) }
  #expect(try await window.reconnect() == [gmail.scope: .unavailable])
  if replyLost {
    // The move had reached Gmail, so its Undo outlives the lost reply.
    #expect(try await window.reconnect().isEmpty)
    #expect(await gmail.state("1") == ["INBOX"])
    #expect(try await window.undo().changed == 1)
  } else {
    // The move never happened. Undoing it must not report mail another client has filed since.
    #expect(try await window.undo().changed == 1)
    await gmail.change(["1"], to: ["Label_1"], event: "labelsRemoved")
  }
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1") == [replyLost ? "SPAM" : "Label_1"])
  await window.close()
}

@Test func imapDraftsFolderChosenAsJunkOffersNoRestore() async throws {
  let store = IMAPFixture(choices: ["junk": "Filed"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Filed", in: inbox)
  await store.markFiledAsDrafts()
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  #expect(await !window.offers(.restore))
  let filed = try #require(try await worker.folder("Filed", in: inbox).first)
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.organize(.restore(from: "SPAM"), filed, in: inbox)
  }
  await window.close()
  await worker.close(inbox)
}

@Test(arguments: [false, true]) func imapRestoreRefusesAFolderThatLostItsRole(
  copy: Bool
) async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  if copy { await store.useCopy() } else { await store.allowMoves() }
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Saved", in: inbox).first)
  try await worker.organize(.restore(from: "SPAM"), row, in: inbox)
  // The server's own Spam folder replaces the chosen one before the queue runs.
  await store.markFiled(as: "\\Junk")
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  #expect(await worker.takeRefusal(in: inbox))
  await worker.close(inbox)
}

@Test(arguments: [false, true]) func imapNotSpamUndoRefusesAFolderThatLostItsRole(
  copy: Bool
) async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Saved", in: inbox).first)
  let undo = try #require(try await worker.organize(.restore(from: "SPAM"), row, in: inbox))
  try await worker.reconnect()
  let changes = await store.changes
  #expect(changes == ["move"])
  if copy { await store.useCopy() }
  try await worker.undo(undo, in: inbox)
  await store.markFiled(as: "\\Junk")
  try await worker.reconnect()
  #expect(await store.changes == changes)
  #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty == true)
  #expect(await worker.takeRefusal(in: inbox))
  await worker.close(inbox)
}

@Test func imapRestoreFromAnOrdinaryFolderNeedsNoRole() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Filed", in: inbox).first)
  try await worker.organize(.restore(from: "ARCHIVED"), row, in: inbox)
  try await worker.reconnect()
  #expect(await store.changes == ["move"])
  await worker.close(inbox)
}

@Test func queuedMoveToInboxLeavesMailAnotherClientMoved() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["TRASH"], event: "labelsAdded")
  try await open(.trash, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.trash)).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.restore)
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.effects == 0)
  #expect(await gmail.state("1") == ["SPAM"])
  await window.close()
}

@Test func imapMoveToInboxNeverTurnsIntoNotSpam() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  await store.markFiled(as: "\\Trash")
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Filed", in: inbox)
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let filed = MailboxSelection.folder(connection: "imap", name: "Filed")
  let offered = try #require(try await window.project(filed).rows.first)
  // The folder becomes Spam while the command waits. The message stays where it was.
  await store.markFiled(as: "\\Junk")
  try await worker.refresh(allowBackfill: { false })
  _ = try await window.project(filed)
  await #expect(throws: MailboxFailure.invalidated) {
    try await window.apply(.restore, to: offered, removed: .trash) {}
  }
  #expect(try await window.reconnect().isEmpty)
  #expect(await store.changes.isEmpty)
  await window.close()
  await worker.close(inbox)
}

@Test(.hangLimit) func discardingAnUncertainNotSpamKeepsMailFiledSince()
  async throws
{
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.spam)).rows.first)
  try await window.select([row.id])
  _ = try await window.apply(.restore)
  await gmail.failWrites(5)
  #expect(try await window.reconnect() == [gmail.scope: .unavailable])
  #expect(try await window.undo().changed == 1)
  for _ in 0..<4 { #expect(try await window.reconnect() == [gmail.scope: .unavailable]) }
  await gmail.failRequests(.unavailable)
  let id = try #require(
    try await window.project(.inboxes).coverage.flatMap(\.changes).first?.token)
  try await worker.recover(id, .discard)
  await gmail.failRequests(nil)
  await gmail.change(["1"], to: ["Label_1"], event: "labelsRemoved")
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.state("1") == ["Label_1"])
  await window.close()
}

@Test func imapFolderForBothTrashAndSpamOffersNoRestore() async throws {
  let store = IMAPFixture(choices: ["junk": "Filed"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.folder("Filed", in: inbox).first)
  try await worker.organize(.restore(from: "SPAM"), row, in: inbox)
  // The server marks the chosen Spam folder as Trash before the queue runs.
  await store.markFiled(as: "\\Trash")
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  #expect(await worker.takeRefusal(in: inbox))
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let filed = MailboxSelection.folder(connection: "imap", name: "Filed")
  let kept = try #require(try await window.project(filed).rows.first)
  try await window.select([kept.id])
  #expect(await !window.offers(.restore))
  await window.close()
  await worker.close(inbox)
}

@Test func moveToInboxNeverTurnsIntoNotSpam() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["1"], to: ["TRASH"], event: "labelsAdded")
  try await open(.trash, on: worker)
  try await worker.refresh()
  let window = try SearchCoordinator(
    account: gmail.scope.account, profile: "personal", workers: [worker])
  let offered = try #require(try await window.project(.unified(.trash)).rows.first)
  await gmail.change(["1"], to: ["SPAM"], event: "labelsAdded")
  try await open(.spam, on: worker)
  try await worker.refresh()
  _ = try await window.project(.unified(.spam))
  await #expect(throws: MailboxFailure.invalidated) {
    try await window.apply(.restore, to: offered, removed: .trash) {}
  }
  #expect(try await window.reconnect().isEmpty)
  #expect(await gmail.effects == 0)
  await window.close()
}

@Test func imapInboxForDraftsOffersNoRestore() async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  await store.markInbox(as: "\\Drafts")
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Bin", in: inbox)
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(.trash)).rows.first)
  try await window.select([row.id])
  #expect(await !window.offers(.restore))
  await window.close()
  await worker.close(inbox)
}

@Test func imapHistoryKeepsTheDraftStatusOfARefusedRestore() async throws {
  let store = IMAPFixture(choices: ["junk": "Filed"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await worker.historyPage(0, in: inbox, folder: "Filed").first)
  let cached = try IMAPState.decode(await store.read().document).cache("Filed")
  #expect(cached?.messages.isEmpty != false)
  try await worker.organize(.restore(from: "SPAM"), row, in: inbox)
  await store.setFlags(["\\Draft"])
  try await worker.reconnect()
  #expect(await store.changes.isEmpty)
  let kept = try #require(try await worker.historyPage(0, in: inbox, folder: "Filed").first)
  #expect(kept.message.draft == true)
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.organize(.restore(from: "SPAM"), kept, in: inbox)
  }
  let state = try IMAPState.decode(await store.read().document)
  #expect(state.pending?.isEmpty == true && state.relocations == nil)
  await worker.close(inbox)
}

@Test(arguments: ["\\Junk", "\\Trash"]) func imapInboxWithARemovalRoleOffersNoRestore(
  attribute: String
) async throws {
  let store = IMAPFixture()
  await store.allowMoves()
  await store.markInbox(as: attribute)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.inboxes).rows.first)
  try await window.select([row.id])
  #expect(await !window.offers(.restore))
  await window.close()
}

@Test(arguments: [MailboxSelection.Role.spam, .trash]) func imapRestoresFromTheServersFolder(
  role: MailboxSelection.Role
) async throws {
  let store = IMAPFixture(choices: ["junk": "Saved"])
  await store.allowMoves()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let folder = role == .spam ? "Saved" : "Bin"
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder(folder, in: inbox)
  await worker.close(inbox)
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let row = try #require(try await window.project(.unified(role)).rows.first)
  try await window.select([row.id])
  #expect(await window.offers(.restore))
  let outcome = try await window.apply(.restore)
  #expect(outcome.changed == 1 && outcome.hasUndo == (role == .spam))
  #expect(try await window.project(.unified(role)).rows.isEmpty)
  #expect(try await window.reconnect().isEmpty)
  #expect(await store.moved == ["3 \(folder) -> INBOX"])
  if role == .spam {
    #expect(try await window.undo().changed == 1)
    #expect(try await window.reconnect().isEmpty)
    #expect(await store.moved == ["3 Saved -> INBOX", "4 INBOX -> Saved"])
  }
  await window.close()

  await store.moves(false)
  try await worker.refresh(allowBackfill: { false })
  let reopened = try await worker.open(profile: "personal")
  _ = try await worker.folder(folder, in: reopened)
  await worker.close(reopened)
  let still = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let other = try #require(try await still.project(.unified(role)).rows.first)
  try await still.select([other.id])
  #expect(await !still.offers(.restore))
  await still.close()
}

@Test func imapConversationKeepsIndividualPinsAndTrashRole() async throws {
  let store = IMAPFixture()
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Bin", in: inbox)
  await worker.close(inbox)
  let window = try SearchCoordinator(
    account: store.scope.account, profile: "personal", workers: [worker])
  let trash = try #require(try await window.project(.unified(.trash)).rows.first)
  try await window.select([trash.id])
  #expect(await !window.offers(.trash))
  #expect(await !window.offers(.spam))
  let reply = try #require(try await window.project(.inboxes).rows.first)
  #expect(reply.pin != trash.pin)
  let both = try await window.project(.pins, pins: [reply.pin, trash.pin])
  #expect(both.threads.count == 1 && both.rows.count == 2)
  #expect(try await window.project(.pins, pins: [reply.pin]).rows.map(\.id) == [reply.id])
  await window.close()
}

#if os(macOS)
  @Test(.hangLimit) @MainActor func liveSearchTracksBodyAdmissionInAnotherWindow()
    async throws
  {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let search = Task { await model.observe(profile: "personal", query: "subject:Styled") }
    defer { search.cancel() }
    // The subject matches before the search knows which bodies are saved.
    try await waitFor { model.snapshot?.rows.first?.savedBody != nil }
    let first = try #require(model.snapshot?.rows.first)
    try #require(first.savedBody == false)
    let other = try SearchCoordinator(
      account: store.scope.account, profile: "personal", workers: [worker])
    _ = try await other.project(.inboxes)
    _ = try await other.reader(first.id)
    try await waitFor { model.snapshot?.rows.first?.savedBody == true }
    #expect(model.selection == nil && model.loadedQuery == "subject:Styled")
    await other.close()
  }

  @Test(.hangLimit) @MainActor func microsoftMailOffersNoStar() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitFor { model.snapshot?.rows.isEmpty == false }
    let row = try #require(model.snapshot?.rows.first)
    #expect(model.canMarkRead(row) && !model.canStar(row))
  }

  @Test func graphSpamSkipsLegacySentDraftAndRefusesLiveDraft() async throws {
    let store = try Outlook(junk: true)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let owner = MailboxOwner(store.scope, profile: "personal")
    let base = await store.read()
    var state = try InboxState.decode(base.document, owner: owner, graph: true)
    let first = try #require(state.messages.first)
    let legacy = InboxMessage(
      id: "legacy", thread: first.thread, sender: first.sender, address: first.address,
      subject: "Unsent", preview: "", receivedAt: first.receivedAt, labels: ["SENT"],
      recipients: [], attachment: nil, list: nil)
    state.views = [.init(label: "SENT", messages: [legacy])]
    _ = try await store.commit(
      document: state.encoded(over: base.document), expectedRevision: base.revision)
    let window = try SearchCoordinator(
      account: store.scope.account, profile: "personal", workers: [worker])
    let row = try #require(
      try await window.project(.inboxes).rows.first { $0.message.id == first.id })
    try await window.select([row.id])
    #expect(try await window.apply(.spam).changed == 1)
    try await store.command("draft")
    try await worker.reconnect()
    #expect(await store.writes == 0)
    await window.close()
    await store.close()
  }

  @Test(arguments: [MailboxSelection.Role.spam, .trash]) func graphRefusedRestoreKeepsTheFolder(
    role: MailboxSelection.Role
  ) async throws {
    let store = try Outlook(junk: true)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await updates.next()?.rows.first)
    try await worker.organize(role == .spam ? .spam : .trash, row, in: inbox)
    try await worker.reconnect()
    let removed = try #require(
      try await worker.folder(role.rawValue, in: inbox).first { $0.message.id == row.message.id })
    try await worker.organize(.restore(from: role.rawValue), removed, in: inbox)
    try await store.command("draft")
    // The connection drops after the refusal is saved, before the folder is read again.
    await store.raceCommit {
      await store.raceRead("parentFolderId") { throw MailboxFailure.unavailable }
    }
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    try await worker.reconnect()
    #expect(await store.writes == 1)
    let state = try InboxState.decode(
      await store.read().document, owner: MailboxOwner(store.scope, profile: "personal"),
      graph: true)
    #expect(state.pending?.isEmpty == true)
    let kept = state.views?.first { $0.label == role.rawValue }?.messages.first {
      $0.id == row.message.id
    }
    #expect(kept?.isDraft == true && kept?.inView(role.rawValue) == true)
    await worker.close(inbox)
    await store.close()
  }

  @Test func graphSpamUndoUsesTheOriginalFolder() async throws {
    let store = try Outlook(junk: true)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await updates.next()?.rows.first)
    try await worker.organize(.archive, row, in: inbox)
    try await worker.reconnect()
    let archived = try #require(
      try await worker.folder("ARCHIVE", in: inbox).first { $0.message.id == row.message.id })
    let receipt = try #require(try await worker.organize(.spam, archived, in: inbox))
    try await worker.reconnect()
    #expect(try await worker.folder("SPAM", in: inbox).contains { $0.message.id == row.message.id })
    try await worker.undo(receipt, in: inbox)
    try await worker.reconnect()
    #expect(
      try await worker.folder("ARCHIVE", in: inbox).contains { $0.message.id == row.message.id })
    await worker.close(inbox)
    await store.close()
  }

  @Test(arguments: [MailboxSelection.Role.spam, .trash]) func graphRestoresToTheInbox(
    role: MailboxSelection.Role
  ) async throws {
    let store = try Outlook(junk: true)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let window = try SearchCoordinator(
      account: store.scope.account, profile: "personal", workers: [worker])
    let first = try #require(try await window.project(.inboxes).rows.first)
    try await window.select([first.id])
    let removed = try await window.apply(role == .spam ? .spam : .trash).changed
    #expect(try await window.reconnect().isEmpty)
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder(role.rawValue, in: inbox)
    await worker.close(inbox)
    let rows = try await window.project(.unified(role)).rows
    #expect(rows.count == removed)
    let row = try #require(rows.first { $0.message.id == first.message.id })
    try await window.select([row.id])
    let outcome = try await window.apply(.restore)
    #expect(outcome.changed == removed && outcome.hasUndo == (role == .spam))
    #expect(try await window.reconnect().isEmpty)
    #expect(try await window.project(.inboxes).rows.contains { $0.message.id == row.message.id })
    #expect(try await window.project(.unified(role)).rows.isEmpty)
    if role == .spam {
      #expect(try await window.undo().changed == removed)
      #expect(try await window.reconnect().isEmpty)
      #expect(try await window.project(.unified(role)).rows.count == removed)
    }
    await window.close()
    await store.close()
  }

  @Test func graphMoveSupersedesAnotherWindowsRestore() async throws {
    let store = try Outlook()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let first = try await worker.open(profile: "personal")
    let second = try await worker.open(profile: "personal")
    var updates = first.snapshots.makeAsyncIterator()
    let row = try #require(await updates.next()?.rows.first)
    let receipt = try await worker.archive(row, in: first)
    try await worker.reconnect()
    let archived = try #require(
      try await worker.folder("ARCHIVE", in: second).first { $0.message.id == row.message.id })
    #expect(try await worker.permits(receipt, in: first))
    try await worker.organize(.trash, archived, in: second)
    #expect(try await !worker.permits(receipt, in: first))
    await #expect(throws: MailboxFailure.invalidated) { try await worker.undo(receipt, in: first) }
    try await worker.reconnect()
    #expect(
      try await worker.folder("TRASH", in: second).contains { $0.message.id == row.message.id })
    await worker.close(first)
    await worker.close(second)
    await store.close()
  }

  @Test func graphSearchDisclosesTerminalLimit() async throws {
    let store = try Outlook(messages: 1000, pageSize: 50)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    let capped = try await worker.providerSearch("Synthetic message", in: inbox)
    #expect(capped.rows.count == 1000 && capped.limited)
    // Microsoft ends there, so there is no next page to offer.
    #expect(try await worker.find("Synthetic message", in: inbox).next == nil)
    let below = try await worker.providerSearch("Itinerary", in: inbox)
    #expect(below.rows.count == 1 && !below.limited)
    await worker.close(inbox)
    await store.close()
  }

  @Test func graphHistoryOverridesAnOlderWindow() async throws {
    let store = try Outlook()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let stale = InboxMessage(
      id: "gone", thread: "trip", sender: "Pat", address: "pat@example.org",
      subject: "Trip", preview: "", receivedAt: "2026-10-10T12:00:00Z", labels: ["INBOX"],
      recipients: nil, attachment: nil, list: nil)
    let history = GmailHistory(
      current: .init(complete: true), changes: [.init(id: stale.id, message: nil)],
      folding: .init(through: 1))
    let state = InboxState(
      messages: [stale],
      checkpoint: .init(
        kind: "graph-current",
        link: GraphReader.root + "mailFolders/inbox/messages/delta?$deltatoken=previous"),
      views: [.init(label: "TRASH", messages: [])],
      graphHistory: .init(
        folders: ["INBOX", "SENT", "ARCHIVE"].map { .init(folder: $0, history: history) }))
    _ = try await store.commit(
      document: state.encoded(over: nil), expectedRevision: store.read().revision)
    _ = try await store.commitCategories(
      #"{"version":1,"since":"2026","messages":{},"pages":[],"moved":{}}"#, expectedRevision: 0)
    let window = try SearchCoordinator(
      account: store.scope.account, profile: "personal", workers: [worker])
    let inbox = try await worker.open(profile: "personal")
    let first = try await worker.saved(
      .inboxes, in: inbox, query: SavedQuery("Trip"), pins: [], bodies: .none)
    #expect(first.rows.isEmpty)
    await worker.close(inbox)
    let search = try await window.project(.inboxes, query: "Trip")
    // Mail that left is not categorized, before or after its change is folded.
    await worker.categorize()
    #expect(try await !#require(store.categories().document).contains("gone"))
    #expect(search.rows.isEmpty && search.coverage.first?.complete == true)
    let trash = try await window.project(.unified(.trash))
    #expect(trash.coverage.first?.folders == ["TRASH"] && trash.coverage.first?.complete == false)
    #expect(try await worker.backfillStep())
    let folded = try JSONDecoder().decode(
      InboxState.self, from: Data(try #require(await store.read().document).utf8))
    #expect(folded.graphHistory?.folders.first?.history.changes.isEmpty == true)
    await worker.categorize()
    #expect(try await !#require(store.categories().document).contains("gone"))
    #expect(try await window.project(.inboxes, query: "Trip").rows.isEmpty)
    await window.close()
    await store.close()
  }

  @Test(.hangLimit) func providerMatchesStaySeparateAndScoped() async throws {
    let store = try Outlook()
    let graph = MailboxWorker(mailbox: store, profile: "personal")
    let gmail = Gmail(count: 1, account: "test")
    let imap = MailboxWorker(mailbox: IMAPFixture(account: "test"), profile: "personal")
    let workers = [graph, await gmail.worker(), imap]
    for worker in workers { try await worker.refresh() }
    let window = try SearchCoordinator(
      account: store.scope.account, profile: "personal", workers: workers)
    let all = try await window.project(.inboxes)
    #expect(Set(all.rows.map(\.id.thread.scope)).count == 3)
    let unified = try await window.project(.unified(.sent), query: "status")
    #expect(unified.coverage.last?.folders == ["Filed"])
    let online = try await window.project(.inboxes, query: "invoice", online: true) { local in
      #expect(local.online.isEmpty)
      #expect(local.coverage.allSatisfy { $0.server == .searching })
    }
    #expect(online.coverage[1].server == .limited)
    #expect(online.coverage[2].server == .failed(.unavailable))
    #expect(online.online.contains { $0.id.thread.scope == gmail.scope && $0.message.id == "1" })
    #expect(try await window.project(.inboxes, query: "invoice").online.isEmpty)
    await window.close()
    await store.close()
  }
#endif

// Simulate two installations. The v1 bytes and record versions survive reopening either store.
@Observable @MainActor final class Collections: CollectionOperations {
  let account: MailboxScope.Account
  var files = [MailCollection: StoredPreferences]()
  var records = [MailCollection: [CollectionRecord]]()
  var offline = false
  var rejectNext = false
  var holdNext = false
  var paused: CheckedContinuation<Void, Never>?
  /// The next save waits for the gate, and can then fail.
  var nextSave: (gate: Gate, failure: MailboxFailure?)?
  init(_ scope: MailboxScope) { account = scope.account }

  func open(_ file: MailCollection) -> StoredPreferences { files[file] ?? (0, nil) }
  func save(_ file: MailCollection, document: String, expected: Int) async throws -> Int {
    await Task.yield()
    if let next = nextSave {
      nextSave = nil
      try await next.gate.hold()
      if let failure = next.failure { throw failure }
    }
    guard open(file).revision == expected else { throw SyncFailure.changed }
    files[file] = (expected + 1, document)
    return expected + 1
  }
  func pull(_ file: MailCollection, known: [String]) throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) {
    if offline { throw MailboxFailure.unavailable }
    return (records[file] ?? [], [])
  }
  func push(_ file: MailCollection, id: String, version: Int, content: String, expected: Double?)
    async throws -> Double?
  {
    if holdNext {
      holdNext = false
      await withCheckedContinuation { paused = $0 }
    }
    if rejectNext { rejectNext = false; return nil }
    guard records[file]?.first(where: { $0.id == id })?.updatedAt == expected else { return nil }
    records[file, default: []].removeAll { $0.id == id }
    records[file, default: []].append((id, version, Double(version), content))
    return Double(version)
  }
}

@MainActor private final class RecentSearchFile: RecentSearchOperations {
  var stored: StoredPreferences = (0, nil)
  var refuses = false, unreadable = false

  func recentSearches() throws -> StoredPreferences {
    if unreadable { throw SyncFailure.changed }
    return stored
  }
  func saveRecentSearches(_ document: String, expected: Int) throws -> Int {
    guard !refuses, stored.revision == expected else { throw SyncFailure.changed }
    stored = (expected + 1, document)
    return expected + 1
  }
}

@Test @MainActor func recentSearchesKeepTheNewestOfEachProfile() async throws {
  let file = RecentSearchFile()
  file.stored = (3, #"{"profiles":{"personal":["earlier"]}}"#)
  let searches = RecentSearches(store: file)
  // A search that runs before the saved ones are read joins them.
  #expect(searches["personal"] == nil)
  searches.add("lisbon", in: "personal")
  searches.add("  invoice ", in: "personal")
  searches.add("Lisbon", in: "personal")
  searches.add(" ", in: "personal")
  searches.add("contracts", in: "work")
  await searches.work?.value
  #expect(searches["personal"] == ["Lisbon", "invoice", "earlier"])

  let relaunched = RecentSearches(store: file)
  await relaunched.work?.value
  #expect(relaunched["personal"] == ["Lisbon", "invoice", "earlier"])
  #expect(relaunched["work"] == ["contracts"])
  // A removal shows at once, and returns when it could not be saved.
  file.refuses = true
  relaunched.remove("Lisbon", in: "personal")
  #expect(relaunched["personal"] == ["invoice", "earlier"])
  await relaunched.work?.value
  #expect(relaunched["personal"] == ["Lisbon", "invoice", "earlier"])
  file.unreadable = true
  relaunched.remove("Lisbon", in: "personal")
  await relaunched.work?.value
  #expect(relaunched["personal"] == ["Lisbon", "invoice", "earlier"])
  (file.refuses, file.unreadable) = (false, false)
  // The saved spelling goes too when the one that replaced it was never saved.
  relaunched.remove("lisbon", in: "personal")
  await relaunched.work?.value
  let reread = RecentSearches(store: file)
  await reread.work?.value
  #expect(reread["personal"] == ["invoice", "earlier"])
  for index in 1...RecentSearches.limit { relaunched.add("\(index)", in: "personal") }
  await relaunched.work?.value
  #expect(relaunched["personal"] == (1...RecentSearches.limit).reversed().map(String.init))
}

@Test @MainActor func recentSearchesAreReadAgainWhenSearchOpens() async throws {
  let file = RecentSearchFile()
  (file.stored, file.unreadable) = ((1, #"{"profiles":{"personal":["lisbon"]}}"#), true)
  let searches = RecentSearches(store: file)
  await searches.work?.value
  #expect(searches["personal"] == [])
  file.unreadable = false
  searches.read()
  await searches.work?.value
  #expect(searches["personal"] == ["lisbon"])

  // One Profile that cannot be read does not cost the others their searches.
  let mixed = #"{"profiles":{"personal":["lisbon"],"work":7}}"#
  file.stored = (2, mixed)
  let damaged = RecentSearches(store: file)
  damaged.add("invoice", in: "personal")
  await damaged.work?.value
  #expect(damaged["personal"] == [] && file.stored == (2, mixed))
}

@Test @MainActor func mobilePinsKeepMatchingThreadKeysSeparateAcrossMailboxes() async throws {
  let first = Offline("one"), second = Offline("two")
  let workers = [first.worker(), second.worker()]
  let mailboxes = workers.map {
    InboxConnection(address: $0.scope.connection.id.rawValue, worker: $0) {}
  }
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: workers)
  let rows = try await window.project(.inboxes).rows
  let one = try #require(rows.first { $0.id.thread.scope == first.scope })
  let two = try #require(rows.first { $0.id.thread.scope == second.scope })
  let vault = Collections(first.scope)
  let pins = MobilePins(vault: vault, workers: workers)
  await pins.reconnect()
  try await pins.set(one, pinned: true, in: mailboxes)
  try await pins.set(one, pinned: true, in: mailboxes)  // A second window invoked an old Pin menu.
  await pins.reconnect()
  #expect(pins.state(one) == true && pins.state(two) == false)
  let reopened = MobilePins(vault: vault, workers: workers)
  await reopened.reconnect()
  #expect(reopened.state(one) == true && reopened.state(two) == false)
  await #expect(throws: MailboxFailure.invalidated) {
    try await reopened.set(one, pinned: false, in: [mailboxes[1]])
  }
  // Pins that cannot be read again stay as they were, so an open Pins list does not close.
  let saved = vault.files[.pins]
  vault.files[.pins] = (saved?.0 ?? 0, "{")
  await reopened.reconnect()
  #expect(reopened.pinned(in: "personal") == [one.pin])
  vault.files[.pins] = saved
  try await reopened.set(one, pinned: false, in: mailboxes)
  #expect(reopened.state(one) == false)
  await window.close()
}

@Test @MainActor func rejectedPinDoesNotBlockAnotherMailboxInTheSameProfile() async throws {
  let first = Offline("one"), second = Offline("two")
  let workers = [first.worker(), second.worker()]
  let vault = Collections(first.scope)
  let store = MailCollections(vault, profile: "personal", workers: workers)
  for worker in workers {
    try await store.pin(
      .init(scope: worker.scope, profile: "personal", key: "shared"), pinned: true)
  }
  vault.rejectNext = true
  await #expect(throws: SyncFailure.changed) { try await store.synchronizePins() }
  #expect(vault.records[.pins]?.count == 1)
  try await store.synchronizePins()
  #expect(Set(vault.records[.pins, default: []].map(\.id)) == ["one", "two"])
}

@Test @MainActor func pinsKeepTheirStoredAndSyncedFormat() async throws {
  func json(_ text: String?) throws -> NSObject? {
    try JSONSerialization.jsonObject(with: Data(#require(text).utf8)) as? NSObject
  }
  let mailbox = Offline("one")
  let vault = Collections(mailbox.scope)
  let stored = #"""
    {"pins":[{"connection":"one","thread":"a","pinnedAt":2}],
    "unpinned":[{"connection":"one","thread":"b","unpinnedAt":3}]}
    """#
  vault.files[.pins] = (1, stored)
  try await MailCollections(vault, profile: "personal", workers: [mailbox.worker()])
    .synchronizePins()
  #expect(try json(vault.files[.pins]?.document) == json(stored))
  let pushed = try #require(vault.records[.pins]?.first)
  #expect(pushed.id == "one")
  #expect(
    try json(pushed.content)
      == json(
        #"""
        {"connection":"one","changes":[{"thread":"a","pinned":true,"at":2},
        {"thread":"b","pinned":false,"at":3}]}
        """#))
}

@Test(.hangLimit) @MainActor func mobilePinsRetryOfflineProfilesAndEditsDuringPush()
  async throws
{
  let first = Offline("one"), second = Offline("two", profile: "work")
  let workers = [first.worker(), second.worker()]
  let mailboxes = workers.map {
    InboxConnection(address: $0.scope.connection.id.rawValue, worker: $0) {}
  }
  let personal = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: workers)
  let work = try SearchCoordinator(account: first.scope.account, profile: "work", workers: workers)
  let one = try #require(try await personal.project(.inboxes).rows.first)
  let two = try #require(try await work.project(.inboxes).rows.first)
  let vault = Collections(first.scope)
  vault.offline = true
  let pins = MobilePins(vault: vault, workers: workers)
  await pins.reconnect()
  let edit = Task { try await pins.set(one, pinned: true, in: [mailboxes[0]]) }
  try await pins.set(two, pinned: true, in: [mailboxes[1]])
  try await edit.value
  await pins.reconnect()
  #expect(vault.records.isEmpty && pins.state(one) == true && pins.state(two) == true)

  // The account poll retries both Profiles even with no foreground window for Work.
  vault.offline = false
  vault.rejectNext = true
  await pins.reconnect()
  #expect(Set(vault.records[.pins, default: []].map(\.id)) == ["one", "two"])

  vault.holdNext = true
  try await pins.set(one, pinned: false, in: [mailboxes[0]])
  try await waitFor { vault.paused != nil }
  try await pins.set(one, pinned: true, in: [mailboxes[0]])
  vault.paused?.resume()
  vault.paused = nil
  try await waitFor { vault.records[.pins]?.first(where: { $0.id == "one" })?.version == 3 }
  let remote = Collections(first.scope)
  remote.records = vault.records
  let other = MobilePins(vault: remote, workers: workers)
  await other.reconnect()
  #expect(other.state(one) == true && other.state(two) == true)
  await personal.close()
  await work.close()
}

@Test @MainActor func savedSearchConflictsAndPinsStayScoped() async throws {
  let first = Offline("one"), second = Offline("two")
  let workers = [first.worker(), second.worker()]
  let window = try SearchCoordinator(
    account: first.scope.account, profile: "personal", workers: workers)
  let a = Collections(first.scope), b = Collections(first.scope)
  let local = MailCollections(a, profile: "personal", workers: workers)
  let remote = MailCollections(b, profile: "personal", workers: workers)
  let work = MailCollections(a, profile: "work", workers: workers)
  let view = MailboxSelection.folder(connection: "one", name: "INBOX")
  try await local.save(name: "Travel", query: " Café ", view: view)
  let original = try #require(try await local.searches().first)
  #expect(original.pending && original.query == " Café " && original.view == view)
  #expect(try await work.searches().isEmpty)
  await #expect(throws: SyncFailure.changed) { try await work.remove(original) }
  let inbox = try await window.project(original, online: false)
  let row = try #require(inbox.rows.first)
  try await local.pin(row.pin, pinned: true)
  try await local.synchronize()
  b.records = a.records
  try await remote.synchronize()
  let pins = try await window.project(.pins, pins: remote.pinned())
  #expect(pins.rows.map(\.id) == inbox.rows.map(\.id))
  #expect(pins.rows.count == 4 && pins.rows.allSatisfy { $0.id.thread == row.id.thread })
  try await remote.pin(row.pin, pinned: false)
  try await remote.save(name: "Other", query: "flight", view: .inboxes, replacing: original)
  try await remote.synchronize()
  try await local.save(name: "Here", query: "train", view: view, replacing: original)
  a.records = b.records
  try await local.synchronize()
  let saved = try await local.searches()
  #expect(saved.first { $0.id == original.id }?.name == "Other")
  #expect(saved.first { $0.conflict }?.name == "Here")
  #expect(try await local.pinned().isEmpty)
  await #expect(throws: SyncFailure.changed) { try await local.remove(original) }
  let winner = try #require(saved.first { $0.id == original.id })
  try await local.remove(winner)
  try await local.synchronize()
  b.records = a.records
  try await remote.synchronize()
  #expect(try await remote.searches().map(\.name) == ["Here"])
  a.files[.searches] = (
    1,
    #"{"searches":[{"id":"s","profile":"personal","name":"Travel","query":"q","view":{"unknown":"one"}}]}"#
  )
  await #expect(throws: SyncFailure.rejected) { try await local.searches() }
  await window.close()
}

#if os(macOS)
  @Test(.hangLimit) @MainActor func macRestoresASelectionFromOlderLocalHistory()
    async throws
  {
    let source = Gmail(count: 310)
    let worker = await source.worker()
    try await worker.refresh()
    let connections = [InboxConnection(address: "home@example.org", worker: worker) {}]
    let window = try #require(MacInbox(profile: "personal", connections: connections))
    let observing = Task { await window.observe() }
    defer { observing.cancel() }
    try await waitFor { window.model.snapshot != nil }
    let initial = try #require(window.model.snapshot)
    while let page = window.model.snapshot?.nextPage {
      await window.model.showOlder(page)
      try await waitFor { window.model.snapshot?.nextPage != page }
    }
    let older = try #require(window.model.snapshot?.rows.last)
    #expect(!initial.rows.contains { $0.id == older.id })
    window.model.select(older.id)
    let place = try #require(window.place)
    observing.cancel()
    await observing.value
    let restored = try #require(
      MacInbox(profile: "personal", connections: connections, restoring: place))
    let reopening = Task { await restored.observe() }
    defer { reopening.cancel() }
    try await waitFor { restored.model.snapshot != nil }
    #expect(restored.model.selection == older.id)
  }

  @Test(.hangLimit) @MainActor func macSelectionReturnsWithItsRecoveredMailbox()
    async throws
  {
    let a = Gmail(count: 1), b = Gmail(count: 1)
    var connections = [InboxConnection]()
    for (name, store) in [("a", a), ("b", b)] {
      let worker = await store.worker()
      try await worker.refresh()
      connections.append(InboxConnection(address: name + "@example.org", worker: worker) {})
    }
    let first = try #require(MacInbox(profile: "personal", connections: connections))
    let observing = Task { await first.observe() }
    defer { observing.cancel() }
    try await waitFor { first.model.snapshot?.rows.count == 2 }
    let id = try #require(
      first.model.snapshot?.rows.first { $0.id.thread.scope == b.scope }?.id)
    first.model.select(id)
    let place = try #require(first.place)
    observing.cancel()
    await observing.value

    await b.lock(true)
    let restored = try #require(
      MacInbox(profile: "personal", connections: connections, restoring: place))
    let reopening = Task { await restored.observe() }
    defer { reopening.cancel() }
    try await waitFor { restored.model.snapshot != nil }
    #expect(restored.model.selection == nil)
    #expect(restored.place?.selected == place.selected)
    await b.lock(false)
    await restored.model.synchronize(connections)
    try await waitFor { restored.model.selection == id }
  }

  @Test @MainActor func macMailboxRemovalKeepsLocalDraftsAndRecoveryInTheirProfile() async throws {
    let vault = DeliveryFixture()
    let draft = try vault.draft()
    let original = DraftRepository(vault)
    _ = try await original.create(draft, profile: "personal")
    let editor = try await original.open(id: draft.id, profile: "personal")
    var edited = draft
    edited.subject = "Local edits"
    try editor.edit(edited)
    try await editor.checkpoint()

    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [], hold: { _ in false },
      release: {}, route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    let account = Offline(draft.connection, account: vault.accountID).scope.account
    #expect(runtime.matches(account: account, scopes: []))
    let outgoing = Outgoing(profile: "personal", runtime: runtime, catalog: InterfaceCatalog()) {
      _ in
    }
    #expect(MacInbox(profile: "work", connections: [], outgoing: outgoing) == nil)
    let inbox = try #require(MacInbox(profile: "personal", connections: [], outgoing: outgoing))
    await inbox.observe()
    await outgoing.reload()
    #expect(inbox.noMailboxes && !inbox.allows(.newMessage) && !inbox.allows(.refresh))
    #expect(!inbox.canEditSearch(focused: true))
    #expect(inbox.place?.profile == "personal" && outgoing.drafts == [draft])
    #expect(try await runtime.drafts.recovered(profile: "work").isEmpty)
    #expect(try await runtime.drafts.recovered(profile: "personal") == [edited])
    let restored = try await runtime.drafts.open(id: draft.id, profile: "personal", restoring: true)
    #expect(restored.value == edited)
    vault.isCurrent = false
    #expect(!runtime.matches(account: account, scopes: []))
  }

  @Test @MainActor func macDraftBadgeCountsOnlyOfflineOrActionableDrafts() async throws {
    let vault = DeliveryFixture()
    var due = [Draft.ID: Double]()
    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [], hold: { _ in false },
      release: {}, route: { _ in nil }, reconcile: { _ in },
      reminders: { profile in
        profile == "personal"
          ? due.mapValues { .init(due: Date(timeIntervalSince1970: $0), zone: .gmt) } : [:]
      })
    defer { runtime.retire() }
    let outgoing = Outgoing(profile: "personal", runtime: runtime, catalog: InterfaceCatalog()) {
      _ in
    }
    let draft = try vault.draft()
    _ = try await runtime.drafts.create(draft, profile: "personal")
    due = [draft.id: 4_000_000_000, "deleted": 1]
    await outgoing.reload()
    #expect(outgoing.drafts.count == 1 && outgoing.draftBadge == 0)
    due[draft.id] = 1
    await outgoing.reload()
    #expect(outgoing.draftBadge == 1)
    vault.access = .cached
    await outgoing.reload()
    #expect(outgoing.draftBadge == 1)
    due = [:]
    await outgoing.reload()
    #expect(outgoing.draftBadge == 1)
    vault.access = .verified
    _ = try await runtime.drafts.create(draft.copyForConflict(), profile: "personal")
    await outgoing.reload()
    #expect(outgoing.drafts.count == 2 && outgoing.draftBadge == 1)
    vault.removed = true
    await outgoing.reload()
    #expect(outgoing.draftBadge == 2)
  }

  @Test @MainActor func macDraftBadgeFollowsReconciliationAndFailedFiles() async throws {
    let vault = DeliveryFixture()
    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [], hold: { _ in false },
      release: {}, route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    let outgoing = Outgoing(profile: "personal", runtime: runtime, catalog: InterfaceCatalog()) {
      _ in
    }
    let drafts = runtime.drafts
    _ = try await drafts.create(vault.draft(), profile: "personal")
    try await drafts.synchronize()
    var draft = try vault.draft()
    _ = try await drafts.create(draft, profile: "personal")
    vault.loseReply = true
    await #expect(throws: DraftFailure.unavailable) { try await drafts.synchronize() }
    await outgoing.reload()
    #expect(outgoing.drafts.count == 2 && outgoing.draftBadge == 1)
    try await drafts.synchronize()
    await outgoing.reload()
    #expect(outgoing.draftBadge == 0)

    let editor = try await drafts.open(id: draft.id, profile: "personal")
    var file = DraftAsset(name: "report", type: "text/plain")
    file.state = .failed
    draft.attachments = [file]
    try editor.edit(draft)
    _ = try await editor.save()
    try await drafts.synchronize()
    await outgoing.reload()
    #expect(outgoing.draftBadge == 1)
    draft.attachments = nil
    try editor.edit(draft)
    _ = try await editor.save()
    vault.refuseWrite = true
    await #expect(throws: DraftFailure.unavailable) { try await drafts.synchronize() }
    await outgoing.reload()
    #expect(outgoing.draftBadge == 1)
    vault.refuseWrite = false
    try await drafts.synchronize()
    await outgoing.reload()
    #expect(outgoing.draftBadge == 0)
  }

  @Test(.hangLimit) @MainActor
  func macDraftBadgeIncludesSaveDuringFailedPull() async throws {
    let vault = DeliveryFixture()
    let outbox = vault.reopen()
    let drafts = outbox.repository
    var draft = try vault.draft()
    _ = try await drafts.create(draft, profile: "personal")
    try await drafts.synchronize()
    let editor = try await drafts.open(id: draft.id, profile: "personal")
    let (pending, started) = AsyncStream.makeStream(of: Void.self)
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    defer { release.finish() }
    vault.beforePull = {
      started.finish()
      for await _ in gate {}
      #expect(drafts.requested)
      throw DraftFailure.unavailable
    }
    let first = Task { try await drafts.synchronize() }
    for await _ in pending {}
    draft.subject = "Changed while offline"
    try editor.edit(draft)
    _ = try await editor.save()
    await #expect(throws: DraftFailure.unavailable) {
      release.finish()
      try await drafts.synchronize()
    }
    await #expect(throws: DraftFailure.unavailable) { try await first.value }
    #expect(outbox.draftWarnings([draft]) == [draft.id])
    try await drafts.synchronize()
    #expect(outbox.draftWarnings([draft]).isEmpty)
  }

  @Test @MainActor func macDraftBadgeKeepsWarningWhenRecoveryReadFails() async throws {
    let vault = DeliveryFixture()
    let outbox = vault.reopen()
    let drafts = outbox.repository
    let draft = try vault.draft()
    _ = try await drafts.create(draft, profile: "personal")
    vault.beforePull = {
      vault.beforeRead = { throw DraftFailure.invalid }
      throw DraftFailure.unavailable
    }
    await #expect(throws: DraftFailure.unavailable) { try await drafts.synchronize() }
    #expect(vault.beforeRead == nil)
    #expect(outbox.draftWarnings([draft]) == [draft.id])
    try await drafts.synchronize()
    #expect(outbox.draftWarnings([draft]).isEmpty)
  }

  @Test @MainActor func macReaderDistinguishesDatesWithinLastWeek() throws {
    let source = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = InterfaceCatalog(directory: source, defaults: defaults)
    catalog.override = "en"
    let calendar = catalog.locale.calendar
    let week = try #require(calendar.dateInterval(of: .weekOfYear, for: .now))
    func header(_ days: Int, from start: Date = week.start, short: Bool = false) throws -> String {
      let at = try #require(calendar.date(byAdding: .day, value: days, to: start))
      return InboxMessage(
        id: "m", thread: "t", sender: "", address: "", subject: "", preview: "",
        receivedAt: at.ISO8601Format(), labels: [], recipients: nil, attachment: nil, list: nil
      ).readerTime(catalog, short: short)
    }
    let first = try header(-5)
    let second = try header(-4)
    #expect(first != second)
    #expect(!first.contains("Last Week"))
    let older = try #require(calendar.date(byAdding: .day, value: -400, to: week.start))
    let year = older.formatted(.dateTime.year().locale(catalog.locale))
    #expect(try header(-400).contains(year))
    #expect(!first.contains(Date.now.formatted(.dateTime.year().locale(catalog.locale))))

    // iPhone shows only the time, the weekday or the date.
    let today = calendar.startOfDay(for: .now)
    #expect(try header(0, from: today, short: true) == catalog.clock(today))
    let recent = try (-6...(-1)).map { try header($0, from: today, short: true) }
    #expect(Set(recent).count == 6 && recent.allSatisfy { $0.count == 3 })
    #expect(try header(-7, from: today, short: true).contains(/\d/))
  }

  /// Regions pad the hour differently. The interface never does, in any list or header.
  @Test(arguments: [
    ("en_GB", ":"), ("de_DE", ":"), ("cs_CZ", ":"), ("en_FI", "."), ("en_HU", ":"),
  ])
  @MainActor func messageTimesLeaveTheHourUnpaddedInTheChosenLanguage(
    region: String, separator: String
  ) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(#"[{"code":"\#(region)","name":"Test"}]"#.utf8)
      .write(to: directory.appending(path: "languages.json"))
    try Data("{}".utf8).write(to: directory.appending(path: region + ".json"))
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = InterfaceCatalog(directory: directory, defaults: defaults)
    catalog.override = region
    #expect(catalog.override == region)
    let times = [(9, 41, ["9", "41"]), (0, 5, ["0", "05"]), (14, 5, ["14", "05"])]
    for (hour, minute, digits) in times {
      let date = try #require(
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now))
      let time = digits.joined(separator: separator)
      let message = InboxMessage(
        id: "m", thread: "t", sender: "", address: "", subject: "", preview: "",
        receivedAt: date.ISO8601Format(), labels: [], recipients: nil, attachment: nil, list: nil)
      #expect(catalog.clock(date) == time)
      #expect(catalog.clock(date, zone: .current) == time)
      let padded = date.formatted(
        .dateTime.weekday(.wide).hour().minute().locale(Locale(identifier: region)))
      #expect(
        catalog.clock(date, on: .dateTime.weekday(.wide))
          == padded.replacing(/\b0(?=\d[:.]\d\d)/, with: ""))
      #expect(message.readerTime(catalog, short: true) == time)
      #expect(message.listTime(catalog) == time)
      let row = catalog.rowDate(date, now: date)
      #expect(row.visible == time && row.spoken.contains(time))
      #expect(!row.spoken.contains(/\b0\d[:.]/))
    }
  }

  @Test @MainActor func macEmptyOutboxReturnsToAllInboxes() async throws {
    let vault = DeliveryFixture()
    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [], hold: { _ in false },
      release: {}, route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    let outgoing = Outgoing(profile: "personal", runtime: runtime, catalog: InterfaceCatalog()) {
      _ in
    }
    let home = InboxConnection(address: "home@example.org", worker: Offline("home").worker()) {}
    let other = InboxConnection(address: "other@example.org", worker: Offline("other").worker()) {}
    let senders = MacSenders(
      connections: [home, other],
      identities: [
        MacIdentity(profile: "personal", id: "home", address: home.address),
        MacIdentity(
          profile: "personal", id: "other", address: other.address, chosen: other.address),
      ])
    let inbox = try #require(
      MacInbox(
        profile: "personal", connections: [home, other], senders: senders, outgoing: outgoing))
    inbox.choose(home.id)
    #expect(inbox.sender?.connection == "home")
    outgoing.folder = .outbox
    await outgoing.reload()
    #expect(outgoing.folder == nil && inbox.sender?.connection == "other")
    // Another device can change the default while the window stays open.
    senders.update([
      MacIdentity(profile: "personal", id: "home", address: home.address, chosen: home.address),
      MacIdentity(profile: "personal", id: "other", address: other.address),
    ])
    #expect(inbox.sender?.connection == "home")
  }

  private struct NoTransfer: RemoteImages {
    func image(_ url: URL) async throws(MailboxFailure) -> Data? { nil }
  }

  @Test(.hangLimit) @MainActor func macRefusesIncompleteResponseMetadata() async throws {
    for kind in [Draft.Response.Kind.reply, .forward] {
      var mailbox = Offline("home")
      mailbox.cachedResponse =
        kind == .reply
        ? #"{"version":2,"id":"returned","text":"legacy","attachments":[]}"#
        : #"{"version":2,"id":"returned","text":"partial","headers":{"from":"oliver@example.org"}}"#
      let home = InboxConnection(address: "home@example.org", worker: mailbox.worker()) {}
      let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
      let subscription = Task { await inbox.observe() }
      defer { subscription.cancel() }
      try await waitFor { inbox.model.snapshot != nil }
      let id = try #require(inbox.model.snapshot?.rows.first { $0.id.message == "returned" }?.id)
      inbox.model.select(id)
      try await waitFor { inbox.model.body != nil }
      await #expect(throws: DraftFailure.unavailable) {
        _ = try await inbox.response(kind, selection: id) { NoTransfer() }
      }
      #expect(inbox.selectedID == id)
    }
  }

  @Test(.hangLimit) @MainActor
  func macSelectionKeepsProfileSenderAndRefreshesAllMailboxes() async throws {
    var refreshed = [String]()
    let home = InboxConnection(address: "home@example.org", worker: Offline("home").worker()) {
      refreshed.append("home")
    }
    let other = InboxConnection(address: "other@example.org", worker: Offline("other").worker()) {
      refreshed.append("other")
    }
    let inbox = try #require(
      MacInbox(
        profile: "personal", connections: [home, other],
        senders: MacSenders(
          connections: [home, other],
          identities: [
            MacIdentity(profile: "personal", id: "home", address: home.address),
            MacIdentity(
              profile: "personal", id: "other", address: other.address, chosen: other.address),
            MacIdentity(
              profile: "personal", id: "locked", address: "NEEDS-AUTH@example.org",
              available: false),
          ])))
    let subscription = Task { await inbox.observe() }
    defer { subscription.cancel() }
    try await waitFor { inbox.model.snapshot?.coverage.count == 2 }
    let row = try #require(
      inbox.model.snapshot?.rows.first {
        $0.id.thread.scope.connection.id == "home" && $0.id.message == "returned"
      })
    inbox.model.select(row.id)
    try await waitFor { inbox.allows(.replyAll) }
    #expect(inbox.sender?.connection == "other")
    #expect(!inbox.allows(.toggleRead) && !inbox.allows(.moveTo))
    let (reply, reader) = try await inbox.response(.replyAll, selection: row.id) { NoTransfer() }
    await reader.close()
    #expect(reply.connection == "home" && reply.from == "home@example.org")
    #expect(reply.to.map(\.address) == ["oliver@example.org", "guest@example.org"])
    // Gmail's multipart hint can be true even when the complete inventory has no files.
    #expect(row.message.attachment == true)
    let (forward, source) = try await inbox.response(.forward, selection: row.id) { NoTransfer() }
    await source.close()
    #expect(forward.response?.kind == .forward && forward.attachments == nil)
    inbox.model.messageZoom = MessageZoom(150)
    inbox.model.select(nil)
    #expect(inbox.model.messageZoom == nil)
    await #expect(throws: DraftFailure.stale) {
      _ = try await inbox.response(.reply, selection: row.id) { NoTransfer() }
    }
    await inbox.refresh()
    #expect(refreshed == ["home", "other"])
    inbox.choose(home.id)
    #expect(inbox.sender?.connection == "home")
    let fallback = try #require(
      MacInbox(
        profile: "personal", connections: [home, other],
        senders: MacSenders(
          connections: [home, other],
          identities: [
            MacIdentity(
              profile: "personal", id: "home", address: home.address, available: false),
            MacIdentity(profile: "personal", id: "other", address: other.address),
          ])))
    #expect(fallback.sender?.connection == "other")
    fallback.choose(home.id)
    #expect(fallback.sender == nil)
  }

  /// One Gmail mailbox whose account has the delivery fixture's aliases.
  @MainActor private func aliasAccount(
    _ vault: DeliveryFixture, chosen: String? = nil, previous: [String] = [], to: String = ""
  ) -> (InboxConnection, MacSenders) {
    vault.epoch = "1"
    var mailbox = Offline("gmail", account: vault.accountID)
    mailbox.cachedResponse = """
      {"version":2,"id":"returned","headers":{"from":"oliver@example.org","to":"\(to)"},\
      "attachments":[],"text":"plain","html":"<p>Invoice</p>"}
      """
    let connection = InboxConnection(address: vault.primaryAddress, worker: mailbox.worker()) {}
    let senders = MacSenders(
      connections: [connection],
      identities: [
        MacIdentity(
          profile: "personal", id: "gmail", address: vault.primaryAddress, chosen: chosen,
          previousAliases: previous),
        MacIdentity(profile: "work", id: "work", address: "work@example.org"),
      ],
      outbox: vault.reopen())
    return (connection, senders)
  }

  @Test @MainActor func macNewMessageUsesTheDefaultAliasAndFromListsVerifiedOnes() async throws {
    let vault = DeliveryFixture()
    vault.verifiedAliases = ["alias@example.org", "second@example.org"]
    let (connection, senders) = aliasAccount(
      vault, chosen: "alias@example.org", previous: ["alias@example.org", "withdrawn@example.org"])
    let inbox = try #require(
      MacInbox(profile: "personal", connections: [connection], senders: senders))
    let alias = Draft.Sender(connection: "gmail", address: "alias@example.org")
    #expect(inbox.sender == alias && senders.offered(in: "personal").contains(alias))
    // A failed first read keeps the aliases this Mac remembers.
    let remembered = senders.offered(in: "personal")
    vault.aliasError = .unavailable
    await senders.refresh()
    #expect(remembered.count == 3 && senders.offered(in: "personal") == remembered)
    vault.aliasError = nil
    // A reply waits for the first read only, so a stalled network does not hold each one.
    await senders.loaded(try #require(connection.id))
    #expect(senders.offered(in: "personal") == remembered)
    var changes = 0
    senders.changed = { changes += 1 }
    // Try Again for another mailbox leaves this one's list.
    await senders.refresh(
      MailboxScope(account: vault.accountID, connection: "work", epoch: "1", generation: "1"))
    #expect(senders.offered(in: "personal") == remembered)
    await senders.refresh(connection.id)
    #expect(
      senders.offered(in: "personal").map(\.address)
        == ["from@example.org", "alias@example.org", "second@example.org"])
    #expect(senders.offered(in: "work").map(\.address) == ["work@example.org"])
    // An unchanged answer does not disturb open windows, and a failed one keeps the list.
    vault.aliasError = .unavailable
    await senders.refresh()
    #expect(changes == 1 && senders.offered(in: "personal").count == 3)
    // A withdrawn default still starts the Draft, so no other address stands in for it.
    (vault.aliasError, vault.verifiedAliases) = (nil, [])
    await senders.refresh()
    #expect(inbox.sender == alias && !senders.offered(in: "personal").contains(alias))
    #expect(senders.recognized(in: "personal").contains(alias))
    inbox.choose(connection.id)
    #expect(inbox.sender?.address == "from@example.org")
    inbox.choose(nil)
    senders.update(nil)
    #expect(inbox.sender?.address == "from@example.org")
  }

  @Test @MainActor func macFromDescribesEachAddress() throws {
    let directory = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
    let (_, senders) = aliasAccount(
      DeliveryFixture(), chosen: "from@example.org", previous: ["alias@example.org"])
    #expect(
      senders.offered(in: "personal").map { senders.detail($0, catalog: catalog) }
        == ["Gmail · default for new messages", "Verified alias · sent through Gmail"])
  }

  @Test(.hangLimit, arguments: [Draft.Response.Kind.reply, .replyAll]) @MainActor
  func macReplyUsesTheAliasTheMessageWasSentTo(kind: Draft.Response.Kind) async throws {
    let vault = DeliveryFixture()
    vault.verifiedAliases = ["alias@example.org"]
    let (connection, senders) = aliasAccount(
      vault, to: "guest@example.org, ALIAS@example.org, from@example.org, work@example.org")
    let inbox = try #require(
      MacInbox(profile: "personal", connections: [connection], senders: senders))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot != nil }
    let id = try #require(inbox.model.snapshot?.rows.first { $0.id.message == "returned" }?.id)
    inbox.model.select(id)
    try await waitFor { inbox.allows(.replyAll) }
    // Offline at launch, nothing could read the aliases. The reply still waits for them.
    vault.access = .cached
    await senders.refresh()
    vault.access = .verified
    let (reply, reader) = try await inbox.response(kind, selection: id) { NoTransfer() }
    await reader.close()
    #expect(reply.connection == "gmail" && reply.from == "alias@example.org")
    // Another Profile's address is a recipient like any other.
    #expect(
      reply.to.map(\.address)
        == (kind == .reply
          ? ["oliver@example.org"]
          : ["oliver@example.org", "guest@example.org", "work@example.org"]))
  }

  @Test @MainActor func macFromMenuKeepsItsSecondLinesReadableAndChoosesTheAlias() async throws {
    _ = NSApplication.shared  // Dispatch menu actions even when this test runs alone.
    let vault = DeliveryFixture()
    let repository = vault.reopen().repository
    let draft = try vault.draft()
    _ = try await repository.create(draft, profile: "personal")
    let alias = Draft.Sender(connection: draft.connection, address: "alias@example.org")
    let composer = ComposerModel(
      session: try await repository.open(id: draft.id, profile: "personal"),
      senders: [Draft.Sender(connection: draft.connection, address: draft.from), alias]
    ) { _ in }
    defer { composer.tearDown() }
    composer.senderMenu = ({ "Personal" }, { _ in "Detail" })
    let choices = MacSenderChoices(model: composer, detail: .systemBrown)
    let rows = choices.menu.items
    func detail(_ row: NSMenuItem) -> NSColor? {
      row.attributedTitle.flatMap {
        $0.attribute(.foregroundColor, at: $0.length - 1, effectiveRange: nil) as? NSColor
      }
    }
    #expect(
      rows.map(\.state) == [.off, .on, .off]
        && rows.map(detail) == [.systemBrown, .systemBrown, .systemBrown])
    choices.menu(choices.menu, willHighlight: rows[2])
    #expect(rows.map(detail) == [.systemBrown, .systemBrown, .selectedMenuItemTextColor])
    choices.menu(choices.menu, willHighlight: nil)
    #expect(detail(rows[2]) == .systemBrown)
    choices.menu.performActionForItem(at: 2)
    #expect(composer.draft.from == alias.address)
  }

  @Test(.hangLimit) @MainActor
  func macAliasDraftSendsUntilTheAliasIsWithdrawn() async throws {
    let vault = DeliveryFixture()
    vault.verifiedAliases = ["alias@example.org"]
    let (_, senders) = aliasAccount(vault)
    let outbox = vault.reopen()
    let runtime = RefreshCoordinator(
      outbox: outbox, workers: [], hold: { _ in false },
      release: {}, route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    let outgoing = Outgoing(
      profile: "personal", runtime: runtime, senders: senders, catalog: InterfaceCatalog()
    ) { _ in }
    var draft = try vault.draft()
    draft.from = "alias@example.org"
    let revision = try await outbox.repository.create(draft, profile: "personal")
    try await outbox.repository.synchronize()
    let composer = ComposerModel(
      session: try await outbox.repository.open(id: draft.id, profile: "personal"), senders: []
    ) { _ in }
    defer { composer.tearDown() }
    senders.changed = { composer.senders = senders.offered(in: "personal") }
    await senders.refresh()
    await outgoing.reload()
    #expect(outgoing.draftBadge == 0 && composer.sendProblem == nil)

    vault.verifiedAliases = []
    await senders.refresh()
    await outgoing.reload()
    #expect(outgoing.draftBadge == 1 && composer.sendProblem == .sender)
    await #expect(throws: DraftFailure.stale) {
      _ = try await outbox.admit(revision, profile: "personal")
    }

    vault.verifiedAliases = ["alias@example.org"]
    vault.time = try await outbox.admit(revision, profile: "personal").sendAt + 1
    #expect(try await vault.run() == nil && vault.submissions.count == 1)
    #expect(
      vault.submissions.first?.segments.first?.text?.hasPrefix("From: alias@example.org\r\n")
        == true)
  }

  @Test(.hangLimit) @MainActor func macSpamMovesTheOpenMessageAndUndoReturnsIt()
    async throws
  {
    let gmail = Gmail(count: 2)
    let worker = await gmail.worker()
    try await worker.refresh()
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot?.rows.count == 2 }
    #expect(!inbox.allows(.spam) && !inbox.allows(.exportPDF) && !inbox.allows(.messageZoom))
    inbox.run(.nextMessage)
    let selected = try #require(inbox.selectedID)
    #expect(inbox.allows(.spam))
    inbox.run(.spam)
    try await waitFor { inbox.allows(.undo) && inbox.model.snapshot?.rows.count == 1 }
    #expect(inbox.model.lastChange == .spam && !inbox.allows(.spam))
    #expect(inbox.model.snapshot?.rows.contains { $0.id == selected } == false)
    try await waitUntil { await gmail.state(selected.message).contains("SPAM") }
    inbox.run(.undo)
    try await waitFor { inbox.model.snapshot?.rows.count == 2 && !inbox.allows(.undo) }
    #expect(inbox.model.snapshot?.rows.contains { $0.id == selected } == true)
    // Undo reaches Gmail after the list shows it.
    while await gmail.state(selected.message).contains("SPAM") { await Task.yield() }
    #expect(await gmail.state(selected.message).contains("INBOX"))
  }

  @Test(.hangLimit, arguments: [MailboxSelection.Role.spam, .trash]) @MainActor
  func macRestoresTheOpenMessage(role: MailboxSelection.Role) async throws {
    let gmail = Gmail(count: 1)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.change(["1"], to: [role.rawValue], event: "labelsAdded")
    try await open(role, on: worker)
    try await worker.refresh()
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    inbox.go(.unified(role))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot?.rows.count == 1 }
    #expect(inbox.removed == nil && !inbox.allows(.restore))
    inbox.run(.nextMessage)
    #expect(inbox.removed == role && inbox.allows(.restore))
    #expect(!inbox.allows(.archive) && !inbox.allows(.delete) && !inbox.allows(.spam))
    inbox.run(.restore)
    try await waitUntil { await gmail.state("1") == ["INBOX"] }
    try await waitFor {
      !inbox.model.saving && inbox.model.snapshot?.rows.isEmpty == true
        && inbox.model.confirmsChange && inbox.allows(.undo) == (role == .spam)
    }
    #expect(inbox.model.lastChange == .restore)
    guard role == .spam else { return }
    inbox.run(.undo)
    try await waitUntil { await gmail.state("1") == ["SPAM"] }
    try await waitFor { inbox.model.snapshot?.rows.count == 1 && !inbox.allows(.undo) }
  }

  @Test(.hangLimit) @MainActor func anEarlierRestoreDoesNotConfirmARefusedStar() async throws {
    let gmail = Gmail(count: 2)
    let (model, observing) = try await openSpam(["1", "2"], on: gmail)
    defer { observing.cancel() }
    let rows = try #require(model.snapshot?.rows.map(\.id))
    let check = Gate()
    defer { check.open() }
    // The first read after the save is over checks the Undo.
    await gmail.duringCommit {
      await gmail.beforeRead {
        guard await !model.saving else { return }
        await gmail.beforeRead(nil)
        try? await check.hold()
      }
    }
    model.change(.restore, rows[0], removed: .spam)
    await check.entered()
    #expect(!model.saving && model.confirmsChange)
    await gmail.duringWrite {
      await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
    }
    model.change(.star(true), rows[1])
    try await waitFor { model.notices.refusedStars.map(\.message.id) == [rows[1].message] }
    check.open()
    // The fixed sleep only gives the restore time to say more.
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.lastChange == .star(true) && !model.confirmsChange)
  }

  // Its follow-up closes the reader, which can show another opening by then.
  @Test(.hangLimit) @MainActor func aRestoreFollowsUpOnlyOnTheListThatAsked() async throws {
    let gmail = Gmail(count: 1)
    let (model, observing) = try await openSpam(["1"], on: gmail)
    let id = try #require(model.snapshot?.rows.first?.id)
    let save = Gate()
    defer { save.open() }
    await gmail.duringCommit { try? await save.hold() }
    var followed = false
    model.change(.restore, id, removed: .spam) { followed = true }
    await save.entered()
    observing.cancel()
    let next = Task { await model.observe(profile: "personal", query: "is:unread") }
    defer { next.cancel() }
    try await waitFor { model.loadedQuery == "is:unread" }
    save.open()
    // The change is sent once its follow-up has had its turn.
    try await waitUntil { await gmail.state("1") == ["INBOX"] }
    #expect(model.lastChange == .restore && !followed && !model.confirmsChange)
  }

  @Test(.hangLimit) @MainActor func macRefusedRestoreIsNotConfirmed() async throws {
    let gmail = Gmail(count: 1)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.change(["1"], to: ["TRASH"], event: "labelsAdded")
    try await open(.trash, on: worker)
    try await worker.refresh()
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    inbox.go(.unified(.trash))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot?.rows.count == 1 }
    inbox.run(.nextMessage)
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    inbox.run(.restore)
    try await waitFor { inbox.model.actionFailed && inbox.model.snapshot?.rows.count == 1 }
    #expect(!inbox.model.saving && !inbox.model.confirmsChange)
    await inbox.model.synchronize([home])
    #expect(!inbox.model.actionFailed && !inbox.model.confirmsChange)

    // A refusal that arrives during Refresh stays reported until the next one. The first restore
    // is reported while it is still being sent. Wait for that to end, or it also sends the second.
    try await worker.reconnect()
    await gmail.failWrites(1)
    inbox.run(.nextMessage)
    inbox.run(.restore)
    try await waitUntil { await gmail.requests >= 2 }
    try await waitFor { !inbox.model.saving }
    #expect(await gmail.requests == 2)
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    let online = InboxConnection(address: "home@example.org", worker: worker) {
      try? await worker.scheduledRefresh { true }
    }
    await inbox.model.synchronize([online])
    try await waitFor { inbox.model.actionFailed && inbox.model.snapshot?.rows.count == 1 }
    await inbox.model.synchronize([online])
    #expect(!inbox.model.actionFailed)
  }

  @Test(.hangLimit) @MainActor func macReportsARefusedStarAfterTheInboxIsLeft() async throws {
    let gmail = Gmail(count: 1)
    let worker = await gmail.worker()
    try await worker.refresh()
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot?.rows.count == 1 }
    #expect(!inbox.allows(.star))
    inbox.run(.nextMessage)
    #expect(inbox.allows(.star) && !inbox.starred)
    let write = Gate()
    defer { write.open() }
    await gmail.duringWrite { try? await write.hold() }
    inbox.run(.star)
    await write.entered()
    #expect(inbox.starred)
    try await waitFor { inbox.showsToast && !inbox.allows(.undo) }
    inbox.go(.unified(.trash))
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    write.open()
    try await waitFor { inbox.model.notices.refusedStars.map(\.message.id) == ["1"] }
    #expect(await !gmail.state("1").contains("STARRED"))
    // Its subject goes with its mailbox.
    inbox.model.notices.keep([])
    #expect(inbox.model.notices.refusedStars.isEmpty)
  }

  @Test(.hangLimit) @MainActor func macReportsARefusedStarInItsProfileAfterASwitch() async throws {
    let gmail = Gmail(count: 1)
    let worker = await gmail.worker()
    try await worker.refresh()
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let work = InboxConnection(
      address: "work@example.org", worker: await Gmail(count: 1, profile: "work").worker()
    ) {}
    let notices = MacNotices()
    notices.keep([home, work])
    let write = Gate()
    defer { write.open() }
    do {
      let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
      inbox.share(notices)
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      try await waitFor { inbox.model.snapshot?.rows.count == 1 }
      inbox.run(.nextMessage)
      await gmail.duringWrite { try? await write.hold() }
      inbox.run(.star)
      await write.entered()
      try await waitFor { inbox.showsToast }
    }
    let other = try #require(MacInbox(profile: "work", connections: [work]))
    other.share(notices)
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    write.open()
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    inbox.share(notices)
    try await waitFor { inbox.model.notices.refusedStars.map(\.message.id) == ["1"] }
    #expect(other.model.notices.refusedStars.isEmpty)
    // Its subject goes with its mailbox.
    notices.keep([work])
    #expect(inbox.model.notices.refusedStars.isEmpty)
  }

  @Test @MainActor func macKeepsRefusalsWhileTheRuntimeIsReplacedButNotForAnotherAccount()
    async throws
  {
    let home = InboxConnection(
      address: "home@example.org", worker: await Gmail(count: 1).worker()
    ) {}
    let next = InboxConnection(
      address: "next@example.org", worker: await Gmail(count: 1, account: "next").worker()
    ) {}
    let notices = MacNotices()
    notices.keep([home])
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    inbox.share(notices)
    // A failed Pin names no mailbox.
    inbox.model.notices.reject(nil)
    // Another device removed a mailbox, so the runtime is gone until its replacement opens.
    notices.keep(nil)
    notices.keep([home])
    let replaced = try #require(MacInbox(profile: "personal", connections: [home]))
    replaced.share(notices)
    #expect(replaced.model.actionFailed)
    notices.keep([next])
    let other = try #require(MacInbox(profile: "personal", connections: [next]))
    other.share(notices)
    #expect(!other.model.actionFailed)
  }

  @Test(.hangLimit) @MainActor func macShowsAndCopiesTheExactSource() async throws {
    let gmail = Gmail(count: 2)
    let worker = await gmail.worker()
    try await worker.refresh()
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot?.rows.count == 2 }
    var opened: MacMessageSource?
    inbox.showOriginal = { opened = $0 }
    inbox.run(.showOriginal)
    #expect(!inbox.allows(.showOriginal) && opened == nil)
    inbox.run(.nextMessage)
    let selected = try #require(inbox.selectedID)
    inbox.run(.showOriginal)
    let source = try #require(opened)
    #expect(source.id == selected && source.phase == .loading)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    // Nothing is saved for this message, so the download fails as it does offline.
    await source.load()
    source.copy(to: pasteboard)
    #expect(source.phase == .unavailable && pasteboard.types?.isEmpty != false)
    // Another message is open by the time it is tried again. Not UTF-8, so it shows as Latin-1.
    inbox.run(.nextMessage)
    let bytes = Data("Subject: caf".utf8) + [0xE9] + Data("\r\n\r\n<img src=x>\r\n".utf8)
    await gmail.supplyRaw(selected.message, bytes)
    await source.load()
    #expect(source.phase == .loaded(bytes, text: "Subject: café\r\n\r\n<img src=x>\r\n"))
    source.copy(to: pasteboard)
    #expect(pasteboard.string(forType: .string) == "Subject: café\r\n\r\n<img src=x>\r\n")
    #expect(pasteboard.data(forType: .init("public.email-message")) == bytes)
    #expect(await gmail.savedBodies[selected.message]?.contains("caf") != true)
  }

  @Test(.hangLimit) @MainActor func macZoomStopsAtTheFirstAndLastLevel()
    async throws
  {
    let home = InboxConnection(address: "home@example.org", worker: Offline("home").worker()) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitFor { inbox.model.snapshot != nil }
    inbox.model.select(
      try #require(inbox.model.snapshot?.rows.first { $0.message.id == "returned" }?.id))
    try await waitFor { inbox.allows(.messageZoom) }
    var opened = false
    inbox.showZoom = { opened = true }
    inbox.run(.messageZoom)
    #expect(opened && inbox.allows(.exportPDF))
    inbox.zoom = 250
    inbox.run(.zoomIn)
    #expect(inbox.shownZoom.percent == 300)
    #expect(!inbox.allows(.zoomIn) && inbox.allows(.zoomOut) && inbox.allows(.actualSize))
    inbox.run(.zoomIn)
    #expect(inbox.shownZoom.percent == 300)
    inbox.run(.actualSize)
    #expect(inbox.shownZoom.percent == 100 && !inbox.allows(.actualSize))
    inbox.zoom = 50
    #expect(!inbox.allows(.zoomOut) && inbox.allows(.zoomIn))
  }

  @Test(.hangLimit) @MainActor func macWindowsRestoreOnlyTheirOwnSelection()
    async throws
  {
    let home = InboxConnection(address: "home@example.org", worker: Offline("home").worker()) {}
    let work = InboxConnection(
      address: "work@example.org", worker: Offline("work", profile: "work").worker()
    ) {}
    #expect(MacInbox(profile: "personal", connections: [home, work]) == nil)
    let first = try #require(MacInbox(profile: "personal", connections: [home]))
    let second = try #require(MacInbox(profile: "personal", connections: [home]))
    first.choose(home.id)
    let watch = Task { await first.observe() }
    let peer = Task { await second.observe() }
    defer { watch.cancel(); peer.cancel() }
    try await waitFor { first.model.snapshot != nil && second.model.snapshot != nil }
    #expect(!first.allows(.print) && !second.allows(.previousMessage))
    first.run(.nextMessage)
    let original = try #require(first.model.selection)
    #expect(second.model.selection == nil && first.allows(.nextMessage))
    second.run(.nextMessage)
    second.run(.nextMessage)
    #expect(second.model.selection != original && first.model.selection == original)
    first.model.select(
      try #require(first.model.snapshot?.rows.first { $0.message.id == "returned" }?.id))
    try await waitFor { first.allows(.print) }
    #expect(first.printPage?.0 == first.model.selection)
    #expect(!first.allows(.archive) && !first.allows(.delete))
    let encoded = try JSONEncoder().encode(#require(first.place))
    let saved = try JSONDecoder().decode(MacPlace.self, from: encoded)
    #expect(saved.view.mailbox == "home")
    let restored = try #require(
      MacInbox(profile: "personal", connections: [home], restoring: saved))
    let other = try #require(MacInbox(profile: "work", connections: [work], restoring: saved))
    let stale = MacPlace(
      profile: "personal", view: saved.view,
      selected: .init(mailbox: "home", id: "returned", epoch: "old", receivedAt: nil))
    let replaced = try #require(
      MacInbox(profile: "personal", connections: [home], restoring: stale))
    let subscriptions = [restored, other, replaced].map { inbox in Task { await inbox.observe() } }
    defer { subscriptions.forEach { $0.cancel() } }
    try await waitFor { restored.place != nil && other.place != nil && replaced.place != nil }
    #expect(restored.place == saved)
    #expect(other.sender?.connection == "work" && other.model.selection == nil)
    #expect(replaced.model.selection == nil)
    watch.cancel()
    await watch.value
    #expect(first.model.snapshot == nil && second.model.selection != nil)
    first.search("subject:returned")
    #expect(first.canEditSearch(focused: true))
    #expect(!first.canEditSearch(focused: false) && !first.allows(.refresh))
    let search = Task { await first.observe() }
    defer { search.cancel() }
    try await waitFor { first.model.snapshot != nil }
    #expect(first.model.snapshot?.rows.map(\.message.id) == ["returned"])
    #expect(second.model.snapshot?.rows.count == 2 && second.model.selection != nil)
  }

  // Rows and the selection name a mailbox, so they follow it when the list around it changes.
  @Test(.hangLimit) @MainActor
  func mailboxSelectionFollowsItsMailboxWhenTheListChanges() async throws {
    let home = InboxConnection(address: "home@example.org", worker: Offline("home").worker()) {}
    let work = InboxConnection(address: "work@example.org", worker: Offline("work").worker()) {}
    let other = InboxConnection(address: "other@example.org", worker: Offline("other").worker()) {}
    // Other moves from last to first, and Home goes.
    let lists = [[home, work, other], [other, work]]
    let windows = try lists.map { try #require(MacInbox(profile: "personal", connections: $0)) }
    for window in windows {
      window.choose(other.id)
      let watch = Task { await window.observe() }
      defer { watch.cancel() }
      try await waitFor { window.model.snapshot != nil }
      #expect(window.model.snapshot?.coverage.map(\.scope) == [other.worker.scope])
      #expect(window.sender?.connection == "other")
    }
    let scenes = lists.map {
      MobileScene(
        connections: $0, drafts: DraftRepository(DraftFixture()), outbox: nil,
        catalog: InterfaceCatalog())
    }
    for scene in scenes { scene.navigate(.list(.mailbox(other.worker.scope, folder: nil))) }
    #expect(scenes.allSatisfy { $0.connection.worker === other.worker })
  }
#endif

#if os(macOS)
  // A notification or link can name mail that has left the Inbox. Its connection's saved mail still
  // finds it where it went: Microsoft keeps the ID across folders, and an IMAP move made here
  // records the message's new UID.
  @Test(arguments: [false, true]) func savedMailFindsMessagesThatLeftTheInbox(imap: Bool)
    async throws
  {
    let outlook = imap ? nil : try Outlook()
    let fixture = IMAPFixture()
    await fixture.allowMoves()
    await fixture.omitThreadHeaders()
    let store: any MailboxStore = outlook ?? fixture
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await updates.next()?.rows.first)
    _ = try await worker.archive(row, in: inbox)
    try await worker.reconnect()
    _ = try await worker.folder(imap ? "Saved" : "ARCHIVE", in: inbox)
    let found = try #require(try await worker.located(row.message.id, thread: false, in: inbox))
    #expect(found.folder == (imap ? "Saved" : "ARCHIVE"))
    #expect((found.message.id != row.message.id) == imap)
    // A Thread named only by the IMAP message's UID follows its move too.
    let thread = try #require(row.message.thread?.rawValue)
    #expect((thread == row.message.id) == imap)
    let byThread = try await worker.located(thread, thread: true, in: inbox)
    #expect(byThread?.message.id == found.message.id)
    #expect(try await worker.located("missing", thread: false, in: inbox) == nil)
    await worker.close(inbox)
    await outlook?.close()
  }
#endif
