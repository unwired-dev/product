import Foundation
import MailDomain
import MailScenarios
import SwiftUI
import Synchronization
import Testing

@testable import MailEngine
@testable import MailPresentation

#if os(macOS)
  import AppKit
#endif

// Typing pauses when the test says so, however long each edit takes to load.
private final class TypingPause: Sendable {
  private struct State {
    var gates = [Gate]()
    var ended = 0
  }
  private let state = Mutex(State())
  var began: Int { state.withLock { $0.gates.count } }
  /// Counts the pauses that a later edit cancelled too.
  var ended: Int { state.withLock { $0.ended } }

  /// The searches that `start` begins wait for this pause.
  func during<Search>(_ start: () -> Search) -> Search {
    SearchCoordinator.$pause.withValue({ _ in try await self.hold() }, operation: start)
  }

  private func hold() async throws {
    let gate = Gate()
    state.withLock { $0.gates.append(gate) }
    defer { state.withLock { $0.ended += 1 } }
    try await gate.hold()
  }

  /// Ends the pauses that have begun, the oldest first.
  func end() { for gate in state.withLock({ $0.gates }) { gate.open() } }
}

// A window's search follows saved mail and asks the mail servers (#4504).
@MainActor @Suite(.hangLimit) struct LiveSearchTests {
  private let catalog = InterfaceCatalog(
    directory: URL(filePath: #filePath).appending(
      path: "../../../../../packages/localization/catalogs.bundle"
    ).standardized)

  private func connection(_ worker: MailboxWorker, _ address: String) -> InboxConnection {
    InboxConnection(address: address, worker: worker) { try? await worker.refresh() }
  }

  @Test func serverMatchesJoinTheLiveListOnceTheirServerAnswers() async throws {
    let gmail = Gmail(count: 3)
    await gmail.find(["2", "1"])
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    let worker = await gmail.worker()
    try await worker.refresh()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }

    try await waitUntil { model.snapshot != nil }
    let waiting = try SearchStatus(
      #require(model.snapshot), connections: mailbox, catalog: catalog)
    #expect(waiting.searching && !waiting.noResults && waiting.summary == nil)
    await reply.entered()
    #expect(model.snapshot?.online.isEmpty == true)
    reply.open()
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    let found = try #require(model.snapshot)
    #expect(found.rows.isEmpty && found.online.map(\.id.message) == ["2", "1"])
    let status = SearchStatus(found, connections: mailbox, catalog: catalog)
    // Without a saved match above it, the servers' heading says how many there are.
    #expect(!status.noResults && status.summary == "2 messages · a@example.org")
    #expect(!found.canTransfer(found.online[0]))

    model.select(found.online[0].id)
    try await waitUntil { model.body != nil }
    #expect(model.body?.plainText == "Invoice 2")

    // Opening it saved its body, so it is a saved match now and stays open.
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["2"] }
    #expect(model.snapshot?.online.map(\.id.message) == ["1"])
    #expect(model.selection?.message == "2" && model.selected != nil)
    // Only the saved copy can go to another connection.
    #expect(model.selected.map { model.snapshot?.canTransfer($0) == true } == true)

    // The other match follows what this device learns of it: it is read, and then deleted.
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.online.first?.message.unread == false }
    await gmail.change(["1"], to: nil, event: "messagesDeleted")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.online.isEmpty == true }
    #expect(await gmail.searches == ["invoice"])
  }

  @Test func serverMatchFollowsASnooze() async throws {
    // Bodies that other tests save in the same account would have this search read its own again.
    let gmail = Gmail(count: 2, account: #function)
    await gmail.find(["2"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let store = MailCollections(
      Collections(gmail.scope), profile: "personal", workers: [worker])
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil {
      model.snapshot?.online.count == 1
        && model.snapshot?.coverage.first?.searchPending == false
    }
    let row = try #require(model.snapshot?.online.first)
    // It does not wait for Unwired's server.
    let server = Gate()
    defer { server.open() }
    await gmail.beforeDeviceCheck { try? await server.hold() }
    try await store.snooze(row, .reply)
    try await waitUntil { model.snapshot?.online.first?.snooze == .reply }
    try await store.snooze(row, nil)
    try await waitUntil { model.snapshot?.online.first.map { $0.snooze == nil } == true }
  }

  @Test func oneFailedServerLeavesTheOtherMatchesAndTriesAgain() async throws {
    let first = Gmail(count: 1), second = Gmail(count: 1)
    for gmail in [first, second] { await gmail.find(["1"]) }
    await second.failSearch(.unavailable)
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    let mailboxes = [
      connection(workers[0], "a@example.org"), connection(workers[1], "b@example.org"),
    ]
    let model = InboxModel(workers: workers)
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }

    try await waitUntil {
      model.snapshot?.coverage.map(\.server) == [.complete, .failed(.unavailable)]
    }
    let partial = try #require(model.snapshot)
    #expect(partial.online.map(\.id.thread.scope) == [first.scope])
    let status = SearchStatus(partial, connections: mailboxes, catalog: catalog)
    #expect(status.notes.map(\.id) == [second.scope] && status.canRetry && !status.noResults)
    #expect(status.notes.first?.text.hasPrefix("b@example.org: ") == true)

    await second.failSearch(nil)
    await model.searchAgain(mailboxes)
    try await waitUntil { model.snapshot?.online.count == 2 }
    // Both messages have the ID 1. Each opens from its own mailbox.
    let row = try #require(model.snapshot?.online.first { $0.id.thread.scope == second.scope })
    model.select(row.id)
    try await waitUntil { model.body != nil }
    #expect(await first.bodyRequests == 0)
    #expect(await second.bodyRequests > 0)
    #expect(await first.searches.count == 1)
    #expect(await second.searches.count == 2)
  }

  @Test func noResultsNeedsEveryServersAnswer() async throws {
    let first = Gmail(count: 1), second = Gmail(count: 1)
    for gmail in [first, second] { await gmail.find([]) }
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    // The second mailbox shows saved mail alone until it reconnects.
    await second.useCache(true)
    let mailboxes = [
      connection(workers[0], "a@example.org"), connection(workers[1], "b@example.org"),
    ]
    let model = InboxModel(workers: workers)
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailboxes, catalog: catalog)
    }

    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(try !status().noResults && status().canRetry)
    #expect(
      try status().notes.map(\.text) == [
        "b@example.org: " + catalog.text("search.unavailable.offline")
      ])
    #expect(await second.searches.isEmpty)
    await second.useCache(false)
    await model.searchAgain(mailboxes)
    try await waitUntil { model.snapshot?.coverage.last?.server == .complete }
    #expect(try status().noResults)
  }

  @Test func onlyTheLastEditIsSentOnceTypingPauses() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let pause = TypingPause()
    // Each edit replaces the observation, as the views do. A space is an edit too.
    var observing: Task<Void, Never>?
    func type(_ query: String) {
      observing?.cancel()
      observing = pause.during {
        Task { await model.observe(profile: "personal", query: query) }
      }
    }
    defer { observing?.cancel() }
    for (edit, query) in ["is:unread", "invoice", "invoice "].enumerated() {
      type(query)
      try await waitUntil { model.loadedQuery == query && pause.began == edit + 1 }
    }
    try await waitUntil { pause.ended == 2 }
    #expect(await gmail.searches.isEmpty)
    pause.end()
    try await waitUntil { model.snapshot?.online.count == 1 }
    #expect(await gmail.searches == ["invoice "])

    // Clearing the field before the pause asks nothing. The search after it would come later.
    type("invoice")
    try await waitUntil { model.loadedQuery == "invoice" && pause.began == 4 }
    type("")
    try await waitUntil { model.loadedQuery == "" && pause.ended == 4 }
    type("receipt")
    try await waitUntil { model.loadedQuery == "receipt" && pause.began == 5 }
    pause.end()
    try await waitUntil { model.snapshot?.online.count == 1 }
    #expect(await gmail.searches == ["invoice ", "receipt"])
    #expect(pause.began == 5)
  }

  @Test func closingDuringThePauseAsksNothingWhileAMailboxIsStillRead() async throws {
    let gmails = [Gmail(count: 1), Gmail(count: 1)]
    let workers = [await gmails[0].worker(), await gmails[1].worker()]
    for worker in workers { try await worker.refresh() }
    let window = try SearchCoordinator(
      account: workers[0].scope.account, profile: "personal", workers: workers)
    _ = try await window.project(.inboxes)
    // The first mailbox has started its pause once the second is read.
    let second = Gate()
    defer { second.open() }
    let reads = Mutex(0)
    for gmail in gmails {
      await gmail.beforeRead {
        guard
          reads.withLock({
            $0 += 1; return $0
          }) == 2
        else { return }
        await Task { try? await second.hold() }.value
      }
    }
    let pause = TypingPause()
    func search(_ query: String) -> Task<Void, any Error> {
      pause.during {
        Task {
          try await window.observe(.inboxes, pins: { [] }, query: query, openResult: { nil }) {
            _, _ in
          }
        }
      }
    }
    let closed = search("invoice")
    await second.entered()
    try await waitUntil { pause.began == 1 }
    closed.cancel()
    // The pause ends although the window still reads the second mailbox.
    try await waitUntil { pause.ended == 1 }
    second.open()
    _ = await closed.result
    // Anything that the closed search sent would come before the next one.
    let next = search("receipt")
    defer { next.cancel() }
    try await waitUntil { pause.began == 3 }
    pause.end()
    for gmail in gmails {
      try await waitUntil { await !gmail.searches.isEmpty }
      #expect(await gmail.searches == ["receipt"])
    }
    next.cancel()
    _ = await next.result
    await window.close()
  }

  @Test(arguments: [nil, MailboxFailure.unavailable])
  func aSlowReplyNeverReplacesALaterSearch(failure: MailboxFailure?) async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["1"])
    await gmail.failSearch(failure)
    let slow = Gate()
    defer { slow.open() }
    await gmail.beforeSearchReply { try? await slow.hold() }
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let pause = TypingPause()
    func search(_ query: String) -> Task<Void, Never> {
      pause.during { Task { await model.observe(profile: "personal", query: query) } }
    }
    let first = search("invoice")
    try await waitUntil { pause.began == 1 }
    pause.end()
    await slow.entered()
    let replaced = try #require(model.window)
    // The same query again, after another one that is not sent.
    first.cancel()
    let other = search("is:unread")
    try await waitUntil { model.loadedQuery == "is:unread" && pause.began == 2 }
    other.cancel()
    await gmail.beforeSearchReply {}
    await gmail.failSearch(nil)
    await gmail.find(["2"])
    let again = search("invoice")
    defer { again.cancel() }
    try await waitUntil { pause.began == 3 }
    pause.end()
    try await waitUntil { model.snapshot?.online.map(\.id.message) == ["2"] }
    slow.open()
    try await waitUntil { await replaced.replies[worker.scope] == 1 }
    // The window shows a change made after the slow reply.
    await gmail.change(["2"], to: ["INBOX"], event: "labelsRemoved")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.online.first?.message.unread == false }
    #expect(model.snapshot?.online.map(\.id.message) == ["2"])
    #expect(model.snapshot?.coverage.first?.server == .complete)
    #expect(await gmail.searches == ["invoice", "invoice"])
  }

  @Test func aLockedMailboxWithdrawsItsMatches() async throws {
    let first = Gmail(count: 1), second = Gmail(count: 1)
    for gmail in [first, second] { await gmail.find(["1"]) }
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    let model = InboxModel(workers: workers)
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 2 }
    await second.lock(true)
    try? await workers[1].refresh()
    try await waitUntil { model.snapshot?.online.map(\.id.thread.scope) == [first.scope] }
  }

  @Test func aMailboxThatLocksBeforeItsReplyWithdrawsItsSearch() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    await reply.entered()
    // Nothing else reads the mailbox, so the reply is what finds it locked.
    await gmail.lock(true)
    reply.open()
    try await waitUntil { model.snapshot?.coverage.first?.failure == .locked }
    #expect(model.snapshot?.online.isEmpty == true)
    #expect(model.snapshot?.coverage.first?.server != .searching)
  }

  // The first pages of history can still be waiting to download.
  @Test(arguments: [true, false])
  func aMatchThatLeftWhileHistoryWasExpiredLeavesTheSearch(backfill: Bool) async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["1", "2"])
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { backfill })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 2 }
    await gmail.change(["1"], to: nil, event: "messagesDeleted")
    await gmail.expire()
    await gmail.find(["2"])
    try await worker.refresh(allowBackfill: { backfill })
    try await waitUntil { model.snapshot?.online.map(\.id.message) == ["2"] }
    #expect(await gmail.searches == ["invoice", "invoice"])
  }

  // No history keeps a change until the first page of it downloads.
  @Test func aMatchDeletedBeforeHistoryDownloadsLeavesTheSearch() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["1", "2"])
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 2 }
    await gmail.find(["2"])
    await gmail.change(["1"], to: nil, event: "messagesDeleted")
    try await worker.refresh(allowBackfill: { false })
    try await waitUntil { model.snapshot?.online.map(\.id.message) == ["2"] }
  }

  // Gmail still finds it in All Mail, but it has left the place where the search found it.
  @Test(arguments: [false, true])
  func aMatchArchivedBeforeHistoryDownloadsLeavesTheSearch(saving: Bool) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find(["1", "2"])
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 2 }
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    // Another window archives it from the Inbox.
    let inbox = try await worker.open(profile: "personal")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first { $0.message.id == "1" })
    _ = try await worker.archive(row, in: inbox)
    try await waitUntil { model.snapshot?.pending == 1 }
    // The window then lists the matches again in the same update.
    if saving { await gmail.saveWhileListing() }
    try await worker.reconnect()
    await reply.entered()
    try await waitUntil {
      model.snapshot?.pending == 0 && model.snapshot?.coverage.first?.server == .searching
    }
    #expect(model.snapshot?.online.map(\.id.message) == ["2"])
    reply.open()
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.map(\.id.message) == ["2"])
  }

  @Test func askingAgainIsNotNoResultsUntilTheServerAnswers() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    try await waitUntil { try model.snapshot != nil && status().noResults }
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    await gmail.find(["1"])
    await gmail.expire()
    try await worker.refresh()
    await reply.entered()
    try await waitUntil { try status().searching }
    // A later commit shows the earlier answer again, and still waits for this one.
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    try await worker.refresh()
    let revision = try await gmail.read().revision.number
    try await waitUntil { model.snapshot?.coverage.first?.revision == revision }
    #expect(try status().searching && !status().noResults)
    reply.open()
    try await waitUntil { model.snapshot?.online.count == 1 }
  }

  // Gmail reads these as finding read mail too.
  @Test(arguments: [
    "is:unread OR from:anna", "from:anna|is:unread", "{from:anna is:unread }",
    "\"mark is:unread now\"", "(is:unread invoice) OR from:anna", "-(is:unread invoice)",
    "is:unread OR is:unread OR from:anna", "is:unread OR",
  ])
  func readMatchesStayWhereUnreadIsNotRequired(query: String) async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.map(\.message.unread) == [false])
  }

  @Test(arguments: [
    "is:unread {invoice payment}", "is:unread \"a bill\" from:a OR from:b", "(is:unread invoice)",
    "(is:unread invoice) OR (is:unread payment)", "{(is:unread invoice) (is:unread payment)}",
  ])
  func readMatchesLeaveWhereUnreadIsRequired(query: String) async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.online.isEmpty == true }
    #expect(await gmail.searches == [query])
  }

  @Test func theOpenMatchStaysOnceReadUntilTheReaderCloses() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let query = "is:unread {invoice payment}"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.body != nil }
    try await read(worker)
    try await waitUntil { model.snapshot?.online.map(\.message.unread) == [false] }
    #expect(await gmail.searches == [query])
    model.select(nil)
    try await waitUntil { model.snapshot?.online.isEmpty == true }
  }

  // Reading it before history downloads asks Gmail again, and Gmail no longer finds it.
  @Test func theOpenMatchLeavesOnceGmailOmitsItAndStaysInTheReader() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let query = "is:unread {invoice payment}"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    let id = try #require(model.snapshot?.online.first?.id)
    model.select(id)
    try await waitUntil { model.body != nil }
    await gmail.find([])
    try await answer(of: gmail, to: model) { try await read(worker) }
    #expect(model.snapshot?.online.isEmpty == true)
    #expect(model.selection == id && model.selected != nil && model.body != nil)
  }

  /// Runs `change` and returns once Gmail has answered the search it causes.
  private func answer(
    of gmail: Gmail, to model: InboxModel, after change: () async throws -> Void
  ) async throws {
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    try await change()
    await reply.entered()
    try await waitUntil { model.snapshot?.coverage.first?.server == .searching }
    await gmail.beforeSearchReply {}
    reply.open()
    try await waitUntil { model.snapshot?.coverage.first?.server != .searching }
  }

  private func read(_ worker: MailboxWorker) async throws {
    let inbox = try await worker.open(profile: "personal")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.last)
    _ = try await worker.organize(.read, row, in: inbox)
    try await worker.reconnect()
  }

  // Gmail omits it once it is read, then finds it again in All Mail.
  @Test func anOmittedMatchKeepsThePlaceWhereItWasFound() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let query = "is:unread {invoice payment}"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.body != nil }
    await gmail.find([])
    try await answer(of: gmail, to: model) { try await read(worker) }
    #expect(model.snapshot?.online.isEmpty == true)

    await gmail.find(["1"])
    await gmail.change(["1"], to: ["UNREAD"], event: "labelsRemoved")
    try await answer(of: gmail, to: model) {
      try await worker.refresh(allowBackfill: { false })
    }
    #expect(model.snapshot?.coverage.first?.server == .complete)
    #expect(model.snapshot?.online.isEmpty == true)
  }

  // IMAP looks for the text itself. Only Gmail reads what it asks for.
  @Test(arguments: ["is:unread status", "(is:unread status)"])
  func readMatchesOfOtherServersStay(query: String) async throws {
    let store = IMAPFixture()
    await store.setFlags(["\\Seen"])
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.isEmpty == false)
    #expect(model.snapshot?.online.allSatisfy { !$0.message.unread } == true)
  }

  // A fold can follow a change before the search looks at the mailbox again.
  @Test func aChangeFoldedIntoHistoryReachesTheSearch() async throws {
    let gmail = Gmail(count: 201)
    await gmail.find(["2", "1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    let found = try await worker.find("invoice", in: inbox)
    await gmail.change((2...201).map(String.init), to: ["INBOX"], event: "labelsRemoved")
    await gmail.change(["1"], to: nil, event: "messagesDeleted")
    try await worker.refresh()
    #expect(try await gmail.read().document?.contains(#""changes":[]"#) == true)
    let late = try await worker.list(found, in: inbox)
    #expect(late.missed)
    #expect(try await !worker.list(late.found, in: inbox).missed)
  }

  @Test func aMatchExpungedElsewhereLeavesTheSearch() async throws {
    let store = IMAPFixture()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let query = "from:pat after:2026/01/01 status before:2026-02-30"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    func finds(_ folders: Set<String>) -> Bool {
      model.snapshot?.coverage.first?.server == .complete
        && Set(model.snapshot?.online.map(\.message.imapFolder) ?? []) == folders
    }
    try await waitUntil { finds(["INBOX", "Filed", "Saved"]) }
    await store.expungeSource()
    try await worker.refresh()
    try await waitUntil { finds(["Filed", "Saved"]) }
    await store.removeArchive()
    try await worker.refresh()
    try await waitUntil { finds(["Filed"]) }
    // A deleted folder that has children stays in the list, but nothing can open it.
    await store.markFiled(as: "\\Noselect")
    try await worker.refresh()
    try await waitUntil { finds([]) }
  }

  // The folder goes after it was listed, so the download of older mail is the first to miss it.
  @Test(arguments: [0, 3], [true, false])
  func aMatchLeavesWithAFolderMissedByTheHistoryDownload(conflicts: Int, opensInbox: Bool)
    async throws
  {
    let store = IMAPFixture()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let query = "from:pat after:2026/01/01 status before:2026-02-30"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    func finds(_ folders: Set<String>) -> Bool {
      Set(model.snapshot?.online.map(\.message.imapFolder) ?? []) == folders
    }
    try await waitUntil { finds(["INBOX", "Filed", "Saved"]) }
    await store.removeArchive(conflicts: conflicts)
    if !opensInbox { await store.refuseInbox() }
    while try await worker.backfillStep() {}
    try await waitUntil { finds(["INBOX", "Filed"]) }
    #expect(try IMAPState.decode(await store.read().document).pass("Filed") != nil)
    #expect(await store.conflictsPending == 0)
  }

  @Test func aFolderRenamedInEachListingDoesNotStopTheOthersHistory() async throws {
    let store = IMAPFixture()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    await store.renameArchiveInEachListing()
    try await worker.refresh(allowBackfill: { false })
    var steps = 0
    while steps < 50, try await worker.backfillStep() { steps += 1 }
    #expect(steps < 50)
    #expect(try IMAPState.decode(await store.read().document).pass("Filed") != nil)
  }

  @Test func aRefusedInboxDoesNotStopTheOtherFoldersHistory() async throws {
    let store = IMAPFixture()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    await store.refuseInbox()
    while try await worker.backfillStep() {}
    let state = try IMAPState.decode(await store.read().document)
    #expect(state.pass("INBOX") == nil && state.pass("Filed") != nil && state.pass("Saved") != nil)
  }

  @Test func aMatchWhoseSavedBodyIsEvictedStaysInTheSearch() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2", "1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    // A match that is opened while the saved bodies are still read keeps its place.
    func lists(_ online: Int) -> Bool {
      model.snapshot?.online.count == online
        && model.snapshot?.coverage.first?.searchPending == false
    }
    try await waitUntil { lists(2) }
    let rows = try #require(model.snapshot?.online)
    model.select(rows[0].id)
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["2"] }
    await gmail.evictBody("2")
    model.select(rows[1].id)
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["1"] }
    #expect(model.snapshot?.online.map(\.id.message) == ["2"])

    // A new search finds the first message saved before its server answers.
    observing.cancel()
    let again = Task { await model.observe(profile: "personal", query: "invoice ") }
    defer { again.cancel() }
    try await waitUntil { model.loadedQuery == "invoice " && lists(1) }
    #expect(model.snapshot?.rows.map(\.id.message) == ["1"])
    await gmail.evictBody("1")
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["2"] }
    #expect(model.snapshot?.online.map(\.id.message) == ["1"])
  }

  @Test func moreAsksOnceEveryMatchItSentWasRead() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"], more: true)
    let worker = await gmail.worker()
    try await worker.refresh()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    #expect(model.snapshot?.rows.count == 1 && model.snapshot?.online.isEmpty == true)
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.rows.isEmpty == true }
    #expect(model.snapshot?.online.isEmpty == true)
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    #expect(try status().hasMore && !status().canRetry && !status().noResults)
    await model.searchMore()
    try await waitUntil { try status().noResults }
  }

  @Test func aMailboxThatLocksWithdrawsTheOpenMatch() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    // No saved text matches, so opening the match holds its saved copy outside the list.
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.body != nil && model.snapshot?.held.count == 1 }
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    await gmail.expire()
    try await worker.refresh()
    await reply.entered()
    // Nothing else reads the mailbox, so the reply is what finds it locked.
    await gmail.lock(true)
    reply.open()
    try await waitUntil { model.snapshot?.coverage.first?.failure == .locked }
    #expect(model.snapshot?.held.isEmpty == true)
    #expect(model.selected == nil && model.body == nil)
  }

  // The mailbox locks while a replacement answer is on its way.
  @Test func aLockIsNeverShownWithTheMailItWithdraws() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh(allowBackfill: { false })
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection](), open: MailboxProjection.ID?
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "is:unread {invoice payment}", openResult: { open },
        show: { projection, _ in shown.append(projection) })
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.online.count == 1 }
    let id = try #require(shown.last?.online.first?.id)
    open = id
    _ = await window.hold(id.message, thread: false, in: worker.scope)
    try await waitUntil { shown.last?.held.count == 1 }
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    await gmail.find([])
    try await read(worker)
    await reply.entered()
    try await waitUntil { shown.last?.coverage.first?.server == .searching }
    let before = shown.count
    await gmail.lock(true)
    reply.open()
    // A list read before the lock can still arrive, but it is still searching.
    func answered() -> MailboxProjection? {
      shown.dropFirst(before).first { $0.coverage.first?.server != .searching }
    }
    try await waitUntil { answered() != nil }
    let first = try #require(answered())
    #expect(first.coverage.first?.failure == .locked)
    #expect(first.rows.isEmpty && first.online.isEmpty && first.held.isEmpty)
    observing.cancel()
    await window.close()
  }

  // A saved body changes, and the mailbox locks at one of the reads that follow. The last ones
  // follow the open message and check that Undo still applies.
  @Test(arguments: 1...6)
  func aLockFoundByAnyReadWithdrawsTheMail(read: Int) async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2", "1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection](), afterLock: MailboxProjection?
    let reads = Mutex(0)
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil },
        show: { projection, _ in
          shown.append(projection)
          if afterLock == nil, reads.withLock({ $0 >= read }) { afterLock = projection }
        })
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.online.count == 2 }
    let archived = try #require(await window.hold("2", thread: false, in: worker.scope))
    try await window.select([archived])
    #expect(try await window.apply(.archive).hasUndo)
    try await worker.reconnect()
    #expect(await window.hold("1", thread: false, in: worker.scope) != nil)
    try await waitUntil {
      shown.last?.online.map(\.id.message) == ["1"] && shown.last?.held.count == 1
        && shown.last?.pending == 0
    }
    #expect(await window.canUndo())
    await gmail.beforeRead { [weak gmail] in
      let count = reads.withLock {
        $0 += 1
        return $0
      }
      if count == read { await gmail?.lock(true) }
    }
    await window.recheckBodies(in: worker.scope)
    try await waitUntil { afterLock != nil }
    let first = try #require(afterLock)
    #expect(first.coverage.first?.failure == .locked)
    #expect(first.rows.isEmpty && first.online.isEmpty && first.held.isEmpty)
    observing.cancel()
    await window.close()
  }

  // The reader can ask for a listed match while the window puts its next list together.
  @Test func aMatchOpensWhileTheListIsUpdated() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection](), open: MailboxProjection.ID?
    var opened: Result<ReaderBody, any Error>?
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable",
        openResult: {
          guard let id = open else { return nil }
          open = nil
          // The window waits for this answer, so the reader's request comes first.
          opened = await Task { try await window.reader(id) }.result
          return id
        },
        show: { projection, _ in shown.append(projection) })
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.online.count == 1 }
    open = try #require(shown.last?.online.first?.id)
    await window.recheckBodies(in: worker.scope)
    try await waitUntil { opened != nil }
    #expect(try opened?.get().plainText == "Invoice 1")
    observing.cancel()
    await window.close()
  }

  // One mailbox's matches say nothing about what another one still has to send.
  @Test func eachMailboxOffersItsOwnOlderMatches() async throws {
    let first = Gmail(count: 1), second = Gmail(count: 1)
    await first.find(["1"])
    await second.find([], more: true)
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    let mailboxes = [
      connection(workers[0], "a@example.org"), connection(workers[1], "b@example.org"),
    ]
    let model = InboxModel(workers: workers)
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.map(\.server) == [.complete, .limited] }
    let status = try SearchStatus(
      #require(model.snapshot), connections: mailboxes, catalog: catalog)
    #expect(status.notes.isEmpty && status.hasMore && !status.canRetry)
    await second.findNext(["1"])
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 2 }
    #expect(await first.searches.count == 1)
  }

  @Test func aServerMatchSaysWhetherItsBodyIsSaved() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2", "1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await worker.search("timetable", in: inbox).last)
    _ = try await worker.reader(row, in: inbox)
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.map(\.savedBody) == [false, true] }
    // Opening the other one saves its body without a mailbox commit.
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.snapshot?.online.map(\.savedBody) == [true, true] }
    #expect(await gmail.searches == ["timetable", "timetable"])
  }

  // Reading the saved bodies of a large mailbox takes long (#4927). An account reads few bodies at
  // once, so a test that holds one has its own account.
  @Test func savedMailListsItsSubjectsBeforeAnyMailboxReadsBodies() async throws {
    let reading = Gate()
    defer { reading.open() }
    var workers = [MailboxWorker]()
    let account = UUID().uuidString
    for (name, id) in [("a", "11"), ("b", "12")] {
      let gmail = Gmail(count: 2, account: account)
      await gmail.find([])
      let worker = await gmail.worker()
      try await worker.refresh()
      await gmail.deliver(id, from: "\(name)@example.org", subject: "Timetable")
      try await worker.refresh()
      await gmail.saveBody("1", text: "The timetable is attached")
      await gmail.beforeBody { try await reading.hold() }
      workers.append(worker)
    }
    let mailboxes = workers.map { connection($0, "a@example.org") }
    let model = InboxModel(workers: workers)
    func search(_ query: String) -> Task<Void, Never> {
      Task { await model.observe(profile: "personal", query: query) }
    }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailboxes, catalog: catalog)
    }
    let observing = search("timetable")
    defer { observing.cancel() }
    try await waitUntil { model.snapshot != nil }
    #expect(Set(model.snapshot?.rows.map(\.id.message) ?? []) == ["11", "12"])
    #expect(try status().searching)
    reading.open()
    try await waitUntil { model.snapshot?.rows.count == 4 }
    try await waitUntil { try !status().searching }
    #expect(model.snapshot?.rows.count { $0.savedBody == true } == 2)
  }

  // One mailbox can change before another has listed anything (#4927).
  @Test func noMailboxReadsBodiesBeforeAllHaveListedTheirSubjects() async throws {
    let account = UUID().uuidString
    let first = Gmail(count: 2, account: account), second = Gmail(count: 2, account: account)
    var workers = [MailboxWorker]()
    let reading = Gate()
    defer { reading.open() }
    for gmail in [first, second] {
      let worker = await gmail.worker()
      try await worker.refresh()
      await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
      try await worker.refresh()
      await gmail.saveBody("1", text: "The timetable is attached")
      await gmail.beforeBody { try await reading.hold() }
      workers.append(worker)
    }
    let window = try SearchCoordinator(
      account: first.scope.account, profile: "personal", workers: workers)
    let pins = Set(try await window.savedMail(.inboxes).rows.map(\.pin))
    // The window has opened both mailboxes. Without its first snapshot, it does not list the second.
    var snapshots = await window.sources[second.scope]?.inbox.snapshots.makeAsyncIterator()
    _ = try #require(await snapshots?.next())
    let reads = Mutex(0)
    await first.beforeRead { reads.withLock { $0 += 1 } }
    // Asking which bodies are saved would show as a failure.
    await first.failBodyLists(2)
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .pins, pins: { pins }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil { reads.withLock { $0 } > 0 }
    for _ in 0...1 { await window.settleActions(in: first.scope) }
    #expect(shown.isEmpty)
    await first.failBodyLists(0)
    await window.recheckBodies(in: second.scope)
    try await waitUntil { !shown.isEmpty }
    #expect(shown.first?.rows.map(\.id.message) == ["11", "11"])
    #expect(shown.first?.coverage.map(\.bodyFailure) == [false, false])
    reading.open()
    try await waitUntil { shown.last?.rows.count == 4 }
    await window.close()
  }

  // Unwired's server can answer slowly whether this device was removed.
  @Test func theSavedSubjectsWaitForNoDeviceCheck() async throws {
    let account = UUID().uuidString
    let mailboxes = (0..<3).map { _ in Gmail(count: 1, account: account) }
    var workers = [MailboxWorker]()
    for gmail in mailboxes {
      let worker = await gmail.worker()
      try await worker.refresh()
      await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
      await gmail.deliver("12", from: "a@example.org", subject: "Newest")
      try await worker.refresh()
      await gmail.saveBody("1", text: "The timetable is attached")
      workers.append(worker)
    }
    // The sidebar follows the third mailbox, and the window still offers Undo.
    let undo = WindowUndo()
    func window() throws -> SearchCoordinator {
      try SearchCoordinator(
        account: workers[0].scope.account, profile: "personal", workers: Array(workers[..<2]),
        peers: [workers[2]], undo: undo)
    }
    let before = try window()
    let inbox = try await before.project(.inboxes)
    try await before.select([#require(inbox.rows.first { $0.id.message == "12" }).id])
    #expect(try await before.apply(.archive).hasUndo)
    await before.close()
    let answer = Gate()
    defer { answer.open() }
    for gmail in mailboxes {
      await gmail.beforeDeviceCheck { try? await answer.hold() }
    }
    let search = try window()
    var shown = [(list: MailboxProjection, undo: Bool)]()
    let observing = Task {
      #expect(await undo.offered())
      try await search.observe(
        .inboxes, pins: { [] }, query: "timetable", observeOthers: true, openResult: { nil }
      ) { shown.append(($0, $1)) }
    }
    defer { observing.cancel() }
    try await waitUntil { !shown.isEmpty }
    #expect(shown.first?.list.rows.map(\.id.message) == ["11", "11"])
    #expect(shown.first?.undo == true)
    // The search then asks, before it reads a body.
    await answer.entered()
    for gmail in mailboxes { #expect(await gmail.bodyBatches.isEmpty) }
    answer.open()
    try await waitUntil { shown.last?.list.rows.count == 4 }
    await search.close()
  }

  // Listing a server's answer reads the bodies of its matches, so it waits for the saved subjects.
  @Test func anEarlyAnswerDoesNotDelayTheSavedSubjects() async throws {
    let account = UUID().uuidString
    let mailboxes = [Gmail(count: 1, account: account), Gmail(count: 1, account: account)]
    let reading = Gate()
    defer { reading.open() }
    var workers = [MailboxWorker]()
    for gmail in mailboxes {
      await gmail.find(["1"])
      let worker = await gmail.worker()
      try await worker.refresh()
      await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
      try await worker.refresh()
      await gmail.saveBody("1", text: "Nothing here")
      await gmail.beforeBody { try await reading.hold() }
      workers.append(worker)
    }
    let model = InboxModel(workers: workers)
    let reads = Mutex([0, 0])
    for (index, gmail) in mailboxes.enumerated() {
      let other = mailboxes[1 - index].scope
      await gmail.beforeRead { [weak model] in
        // The mailbox that is asked last holds the window until the other one has its answer.
        let last = reads.withLock {
          $0[index] += 1
          return $0[index] == 2 && $0[1 - index] >= 2
        }
        if last { try? await waitUntil { await model?.window?.replies[other] == 1 } }
      }
    }
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot != nil }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11", "11"])
    // Nor do the bodies of the answer's matches hold what else the search has to show.
    await reading.entered()
    await mailboxes[1].deliver("12", from: "a@example.org", subject: "Timetable")
    try await workers[1].refresh(allowBackfill: { false })
    try await waitUntil { model.snapshot?.rows.count == 3 }
    reading.open()
    try await waitUntil { model.snapshot?.online.map(\.id.message) == ["1", "1"] }
  }

  @Test func whatTheBodiesAddMovesNoListedMatch() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    for (id, subject) in [("11", "Timetable"), ("12", "Newer"), ("13", "Newest")] {
      await gmail.deliver(id, from: "a@example.org", subject: subject)
    }
    try await worker.refresh()
    await gmail.find(["12"])
    for id in ["12", "13"] { await gmail.saveBody(id, text: "The timetable is attached") }
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    // The gate holds the search's read, not the check of the server's match.
    await gmail.beforeSearchReply { await reading.entered() }
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.map(\.id.message) == ["12"] }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11"])
    #expect(model.snapshot?.online.first?.found == true)
    reading.open()
    try await waitUntil { model.snapshot?.coverage.first?.searchPending == false }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11"])
    #expect(await gmail.bodyBatches.joined().sorted() == ["12", "13"])
    // The saved copy takes the place of the server's match, and the other one goes below it.
    #expect(model.snapshot?.online.map(\.id.message) == ["12", "13"])
    #expect(model.snapshot?.online.contains(where: \.found) == false)
    // Only the one that the server found goes under From mail servers (ADR 0006).
    #expect(model.snapshot?.online.map(\.belowServers) == [false, true])
    // Both still count as saved mail in the list.
    #expect(model.snapshot?.listedSaved.map(\.id.message) == ["11", "12", "13"])
    #expect(model.unread == 3)
    // So does one that arrives once all bodies are read.
    await gmail.saveBody("14", text: "The timetable is attached")
    await gmail.deliver("14", from: "a@example.org", subject: "Latest")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.savedRows.contains { $0.id.message == "14" } == true }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11"])
    #expect(model.snapshot?.online.map(\.id.message) == ["12", "13", "14"])
    // Once the servers' matches are gone, the next one still goes below those.
    await gmail.change(["12"], to: nil, event: "messagesDeleted")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.online.isEmpty == true }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11", "13", "14"])
    await gmail.saveBody("15", text: "The timetable is attached")
    await gmail.deliver("15", from: "a@example.org", subject: "Last")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.rows.count == 4 }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11", "13", "14", "15"])
    // One whose body was evicted and then saved again goes below those too.
    await gmail.evictBody("13")
    await gmail.deliver("16", from: "a@example.org", subject: "Other")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["11", "14", "15"] }
    await gmail.saveBody("13", text: "The timetable is attached")
    await gmail.deliver("17", from: "a@example.org", subject: "Other")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.rows.count == 4 }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11", "14", "15", "13"])
  }

  // One mailbox can have read its bodies long before another.
  @Test func aServerMatchThatIsOpenedStaysInPlaceUntilAllMailboxesAreRead() async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 2, account: account), other = Gmail(count: 1, account: account)
    await gmail.find(["1", "2"])
    await other.find([])
    let worker = await gmail.worker(), slow = await other.worker()
    for worker in [worker, slow] { try await worker.refresh() }
    await other.saveBody("1", text: "The timetable is attached")
    let reading = Gate()
    defer { reading.open() }
    await other.beforeBody { try await reading.hold() }
    let model = InboxModel(workers: [worker, slow])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 2 }
    await reading.entered()
    let listed = model.snapshot?.online.map(\.id)
    let opened = try #require(listed?.last)
    await gmail.saveBody(opened.message, text: "The timetable is attached")
    await worker.bodiesChanged(replacing: opened.message)
    try await waitUntil {
      model.snapshot?.savedRows.contains { $0.id == opened && !$0.found } == true
    }
    #expect(model.snapshot?.rows.isEmpty == true)
    #expect(model.snapshot?.online.map(\.id) == listed)
    reading.open()
    try await waitUntil { model.snapshot?.coverage.contains(where: \.searchPending) == false }
    #expect(model.snapshot?.online.prefix(2).map(\.id) == listed)
  }

  @Test func aServerMatchThatTheBodiesReplaceTakesCommands() async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 1, account: account), other = Gmail(count: 1, account: account)
    await gmail.find(["1"])
    let worker = await gmail.worker(), peer = await other.worker()
    for worker in [worker, peer] { try await worker.refresh() }
    await gmail.saveBody("1", text: "The timetable is attached")
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    // The gate holds the search's read, not the check of the server's match.
    await gmail.beforeSearchReply { await reading.entered() }
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker], peers: [peer])
    var shown: MailboxProjection?
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown = snapshot }
    }
    defer { observing.cancel() }
    try await waitUntil { shown?.online.first?.found == true }
    reading.open()
    try await waitUntil { shown?.online.first?.found == false }
    try await window.select([#require(shown?.online.first).id])
    #expect(await window.offers(.archive))
    #expect(await !window.moveTargets().isEmpty)
    await window.close()
  }

  // Years of history and bodies can take long to read (#4927).
  @Test(arguments: ["timetable", "nowhere"])
  func noMailboxWaitsForDownloadedHistoryOrBodies(query: String) async throws {
    var workers = [MailboxWorker](), histories = [Gate](), bodies = [Gate]()
    defer { for gate in histories + bodies { gate.open() } }
    let account = UUID().uuidString
    for _ in 1...2 {
      let gmail = Gmail(count: 250, account: account)
      await gmail.find([])
      let worker = await gmail.worker()
      try await worker.refresh()
      while try await worker.backfillStep() {}
      await gmail.deliver("300", from: "a@example.org", subject: "Timetable")
      try await worker.refresh()
      for id in 1...250 { await gmail.saveBody(String(id), text: "The timetable is attached") }
      let reading = Gate()
      await gmail.beforeBody { try await reading.hold() }
      bodies.append(reading)
      histories.append(await gmail.holdNextSegment())
      workers.append(worker)
    }
    let mailboxes = workers.map { connection($0, "a@example.org") }
    let model = InboxModel(workers: workers)
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailboxes, catalog: catalog)
    }
    let matches = query == "timetable"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot != nil }
    #expect(model.snapshot?.rows.map(\.id.message) == (matches ? ["300", "300"] : []))
    #expect(try status().searching && !status().noResults)
    for gate in histories { gate.open() }
    for gate in bodies { await gate.entered() }
    // The servers have found nothing, so only the bodies can still match.
    try await waitUntil { model.snapshot?.coverage.allSatisfy { $0.server == .complete } == true }
    #expect(model.snapshot?.rows.count == (matches ? 2 : 0))
    #expect(try status().searching && !status().noResults)
    for gate in bodies { gate.open() }
    try await waitUntil { try !status().searching }
    #expect(model.snapshot?.rows.count == (matches ? 502 : 0))
    #expect(try status().noResults == !matches)
  }

  // Each list while the bodies are read would otherwise read years of history again (#4927).
  @Test func aSearchReadsTheHistoryAndTheListOfSavedBodiesOnce() async throws {
    let gmail = Gmail(count: 250, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    while try await worker.backfillStep() {}
    let inbox = try await worker.open(profile: "personal")
    var before = await (segments: gmail.segmentReads, lists: gmail.bodyLists)
    _ = try await worker.saved(
      .inboxes, in: inbox, query: SavedQuery("invoice"), pins: [], bodies: .known)
    let once = await gmail.segmentReads - before.segments
    #expect(once > 0)
    for id in 1...120 { await gmail.saveBody(String(id), text: "The invoice is attached") }
    before = await (gmail.segmentReads, gmail.bodyLists)
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    let second = Gate()
    defer { second.open() }
    await gmail.beforeBody(skipping: 10) { try await second.hold() }
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "invoice", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    // The first bodies that match are listed while the next ones are read.
    await second.entered()
    try await waitUntil { shown.last?.rows.count == 50 }
    second.open()
    try await waitUntil { shown.last?.coverage.first?.searchPending == false }
    #expect(shown.last?.rows.count == 120)
    #expect(await gmail.segmentReads == before.segments + once)
    #expect(await gmail.bodyLists == before.lists + 1)
    // Another saved body asks which are saved, but reads no history again.
    await gmail.saveBody("121", text: "The invoice is attached")
    await worker.bodiesChanged(replacing: "121")
    try await waitUntil { shown.last?.rows.count == 121 }
    #expect(await gmail.segmentReads == before.segments + once)
    #expect(await gmail.bodyLists == before.lists + 2)
    await window.close()
  }

  // A search that already knows the bodies of one mailbox can list them while another one still reads
  // its history.
  @Test func noHistoryPushesAMatchFromTheBodiesDown() async throws {
    let account = UUID().uuidString
    let first = Gmail(count: 1, account: account), second = Gmail(count: 250, account: account)
    var workers = [MailboxWorker]()
    for (gmail, count) in [(first, 1), (second, 250)] {
      await gmail.find([])
      for id in 1...count {
        await gmail.deliver(String(id), from: "a@example.org", subject: "Invoice")
      }
      let worker = await gmail.worker()
      try await worker.refresh()
      while try await worker.backfillStep() {}
      workers.append(worker)
    }
    await first.deliver("11", from: "a@example.org", subject: "Timetable")
    try await workers[0].refresh()
    await first.saveBody("11", text: "The invoice is attached")
    try await workers[0].readTexts(["11"])
    // After the first list, the second mailbox cannot be read until the first has been.
    let progress = Mutex((listed: false, reads: 0))
    await first.beforeRead { progress.withLock { if $0.listed { $0.reads += 1 } } }
    await second.beforeRead { () throws(MailboxFailure) in
      if progress.withLock({ $0.listed && $0.reads < 2 }) { throw .conflict }
    }
    let window = try SearchCoordinator(
      account: first.scope.account, profile: "personal", workers: workers)
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "invoice", openResult: { nil }
      ) { snapshot, _ in
        shown.append(snapshot)
        progress.withLock { $0.listed = true }
      }
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.rows.last?.id.message == "11" }
    #expect(shown.first?.rows.count == 201)
    #expect(shown.allSatisfy { $0.rows.count == 252 || !$0.rows.contains(where: \.matchedBody) })
    await window.close()
  }

  // A search replaced by the next letter can stop while it asks which bodies are saved.
  @Test(arguments: [MailboxFailure.cancelled, .conflict])
  func aSearchThatStopsForgetsNoBody(failure: MailboxFailure) async throws {
    let gmail = Gmail(count: 2)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    func find(_ query: String) async throws -> [String] {
      try await worker.saved(.inboxes, in: inbox, query: SavedQuery(query), pins: [])
        .rows.map(\.id.message)
    }
    #expect(try await find("timetable") == ["1"])
    await gmail.failBodyLists(1, with: failure)
    await #expect(throws: failure) { try await find("attached") }
    // Swift's own cancellation reaches the worker too, when the search stops between two rows.
    _ = await worker.unreadable(CancellationError())
    #expect(try await find("attached") == ["1"])
    #expect(await gmail.bodyBatches == [["1"]])
  }

  // iOS says that the device locks before any read can fail, and can suspend the app right after.
  @Test func aLockedDeviceKeepsNoBodyText() async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 2, account: account)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    func search() async throws {
      _ = try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [])
      #expect(!worker.texts.isEmpty)
    }
    let vault = DeliveryFixture()
    vault.accountID = account
    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [worker], hold: { _ in false }, release: {},
      route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    try await search()
    runtime.lock()
    #expect(worker.texts.isEmpty)
    // A read that was running keeps nothing either.
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    await gmail.saveBody("2", text: "The timetable is attached")
    let running = Task { try await worker.readTexts(["1"]) }
    await reading.entered()
    // Nor does one that waits for its turn.
    let waiting = Task { try await worker.readTexts(["2"]) }
    try await waitUntil { worker.textReads.waiting == 1 }
    runtime.lock()
    reading.open()
    _ = try await running.value
    _ = try await waiting.value
    #expect(worker.texts.isEmpty)
    // Nor one that has read a body and waits for the next. The batch fails, so it reads them one
    // by one.
    let second = Gate()
    defer { second.open() }
    await gmail.beforeBody {
      await gmail.beforeBody { await gmail.beforeBody { try await second.hold() } }
      throw MailboxFailure.unavailable
    }
    let partly = Task { try await worker.readTexts(["1", "2"]) }
    await second.entered()
    #expect(Array(worker.texts.keys) == ["1"])
    runtime.lock()
    #expect(worker.texts.isEmpty)
    second.open()
    _ = try await partly.value
    #expect(worker.texts.isEmpty)
    // Nor one whose bodies were read together, which wait for their turn in the worker.
    let body = CachedBody(version: 2, id: "1", text: "Lisbon", html: nil, excluded: nil)
    await worker.hold(["1": body], unlessForgottenSince: worker.textsForgotten)
    runtime.lock()
    #expect(await worker.takeBody("1") == nil)
    // Another read finds the lock.
    try await search()
    await gmail.lock(true)
    await #expect(throws: MailboxFailure.locked) { try await worker.historyPage(0, in: inbox) }
    #expect(worker.texts.isEmpty)
    await gmail.lock(false)
    // Signing out or removing the mailbox retires its runtime.
    try await search()
    runtime.retire()
    #expect(worker.texts.isEmpty)
  }

  @Test func aRemovedDeviceKeepsNoBodyText() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    _ = try await window.project(.inboxes, query: "timetable")
    #expect(!worker.texts.isEmpty)
    await window.withdraw(worker.scope, after: .deviceRevoked)
    #expect(worker.texts.isEmpty)
  }

  // The read says that this device was removed, but its search has ended.
  @Test func aDroppedBodyReadStillClosesARemovedDevicesWindows() async throws {
    let gmail = Gmail(count: 1, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody {
      try? await reading.hold()
      throw MailboxFailure.deviceRevoked
    }
    let other = InboxModel(workers: [worker])
    let watching = Task { await other.observe(profile: "personal") }
    defer { watching.cancel() }
    try await waitUntil { other.snapshot?.rows.isEmpty == false }
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    await reading.entered()
    observing.cancel()
    reading.open()
    await observing.value
    try await waitUntil { other.snapshot == nil }
  }

  // A commit lists the matches again while a body is still being read.
  @Test func aFailedBodyListDoesNotEndARunningRead() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    await reading.entered()
    try await waitUntil { shown.last?.coverage.first?.server == .complete }
    await gmail.failBodyLists(2)
    await window.recheckBodies(in: worker.scope)
    try await waitUntil { shown.last?.coverage.first?.bodyFailure == true }
    #expect(shown.allSatisfy { $0.coverage.first?.searchPending == true })
    reading.open()
    try await waitUntil { shown.last?.rows.map(\.id.message) == ["1"] }
    try await waitUntil { shown.last?.coverage.first?.searchPending == false }
    await window.close()
  }

  // Decrypting and parsing them again would delay every search (#4927).
  @Test func theNextSearchReadsNoBodyAgainUntilTheMailboxLocks() async throws {
    let gmail = Gmail(count: 60, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in 1...60 { await gmail.saveBody(String(id), text: "The timetable \(id)") }
    let model = InboxModel(workers: [worker])
    func search(_ query: String, finds count: Int) async throws {
      let observing = Task { await model.observe(profile: "personal", query: query) }
      defer { observing.cancel() }
      try await waitUntil {
        model.loadedQuery == query && model.snapshot?.coverage.first?.searchPending == false
          && model.snapshot?.coverage.first?.server == .complete
      }
      // What the bodies add comes after a server's matches that are already listed.
      let snapshot = try #require(model.snapshot)
      #expect(snapshot.rows.count + snapshot.online.count == count)
    }
    try await search("timetable", finds: 60)
    // Nor does listing a server's matches.
    await gmail.find(["1", "2"])
    try await search("timetable 60", finds: 3)
    #expect(model.snapshot?.online.allSatisfy { $0.savedBody == true } == true)
    let fives = Array(repeating: 5, count: 12)
    #expect(await gmail.bodyBatches.map(\.count) == fives)
    await gmail.find([])
    // A new body is read alone.
    await gmail.deliver("61", from: "a@example.org", subject: "New")
    try await worker.refresh()
    await gmail.saveBody("61", text: "The timetable 61")
    try await search("timetable", finds: 61)
    #expect(await gmail.bodyBatches.map(\.count) == fives + [1])
    await gmail.lock(true)
    _ = await worker.savedInbox()
    #expect(worker.texts.isEmpty)
    await gmail.lock(false)
    try await search("the timetable", finds: 61)
    #expect(await gmail.bodyBatches.map(\.count) == fives + [1] + fives + [1])
  }

  // Such a message can be only a file, which the reader opens without the server.
  @Test func aSavedMessageWithoutTextIsReadOnceAndOpensOffline() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2"])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
    try await worker.refresh()
    for id in ["2", "11"] { await gmail.saveBody(id, text: "") }
    let model = InboxModel(workers: [worker])
    for query in ["timetabl", "timetable"] {
      let observing = Task { await model.observe(profile: "personal", query: query) }
      defer { observing.cancel() }
      try await waitUntil {
        model.loadedQuery == query && model.snapshot?.coverage.first?.searchPending == false
          && model.snapshot?.online.isEmpty == false
      }
      #expect(model.snapshot?.rows.map(\.savedBody) == [true])
      #expect(model.snapshot?.online.map(\.savedBody) == [true])
    }
    #expect(await gmail.bodyBatches.joined().sorted() == ["11", "2"])
  }

  // Every change of the mailbox would read it again.
  @Test func onlyTheNextSearchReadsAFailedBodyAgain() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "See the timetable")
    await gmail.beforeBody {
      await gmail.beforeBody { throw MailboxFailure.unavailable }
      throw MailboxFailure.unavailable
    }
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil {
      model.snapshot?.coverage.first?.bodyFailure == true
        && model.snapshot?.coverage.first?.searchPending == false
    }
    await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["11"] }
    // Nor does reading another message.
    await gmail.saveBody("2", text: "A timetable too")
    await worker.bodiesChanged(replacing: "2")
    try await waitUntil { model.snapshot?.rows.count == 2 }
    #expect(model.snapshot?.rows.map(\.id.message) == ["11", "2"])
    #expect(model.snapshot?.coverage.first?.bodyFailure == true)
    #expect(await gmail.bodyBatches == [["1"], ["1"], ["2"]])
    observing.cancel()
    let next = Task { await model.observe(profile: "personal", query: "the timetable") }
    defer { next.cancel() }
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["1"] }
    #expect(model.snapshot?.coverage.first?.bodyFailure == false)
  }

  // Two windows can search one mailbox at once.
  @Test func overlappingReadsDecryptNoBodyTwice() async throws {
    let gmail = Gmail(count: 60)
    let worker = await gmail.worker()
    let ids = (1...60).map(String.init)
    for id in ids { await gmail.saveBody(id, text: "The timetable \(id)") }
    let first = Gate()
    defer { first.open() }
    await gmail.beforeBody { try await first.hold() }
    let reading = Task { try await worker.readTexts(ids) }
    await first.entered()
    let listing = Task { try await worker.readTexts(["1", "60"]) }
    try await waitUntil { worker.textReads.waiting == 1 }
    first.open()
    _ = try await reading.value
    _ = try await listing.value
    #expect(await gmail.bodyBatches.joined().sorted() == ids.sorted())
    #expect(worker.texts.count == 60)
  }

  // The mailbox can be read again before the search learns of it.
  @Test func aMailboxThatLocksWhileItsBodiesAreReadIsSearchedAgain() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    await gmail.beforeBody { throw MailboxFailure.locked }
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.rows.map(\.id.message) == ["1"] }
    #expect(shown.contains { $0.coverage.first?.failure == .locked })
    #expect(
      shown.allSatisfy {
        !$0.rows.isEmpty || $0.coverage.first?.failure == .locked
          || $0.coverage.first?.searchPending == true
      })
    await window.close()
  }

  // Without the list of the saved bodies, a search finds them by reading every one.
  @Test(arguments: [1, 2]) func aFailedBodyListHidesNoMatch(failures: Int) async throws {
    let gmail = Gmail(count: 2)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    await gmail.failBodyLists(failures)
    let found = try await worker.saved(
      .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [])
    let coverage = try #require(found.coverage.first)
    #expect(found.rows.map(\.id.message) == ["1"])
    #expect(await gmail.bodyBatches.map(\.count) == [failures])
    #expect(coverage.checkedBodies == (failures == 1 ? 2 : 0))
    #expect(coverage.bodyFailure == (failures == 2))
  }

  @Test func aFailedBodyListHidesNoSavedServerMatch() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find(["1", "2"])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("2", text: "Attached")
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    await reply.entered()
    try await waitUntil { model.snapshot?.coverage.first?.searchPending == false }
    await gmail.failBodyLists(2)
    reply.open()
    try await waitUntil {
      model.snapshot?.coverage.first?.server == .complete
        && model.snapshot?.coverage.first?.searchPending == false
    }
    let saved = model.snapshot?.online.map { [$0.message.id: $0.savedBody] }
    #expect(Set(saved ?? []) == [["1": false], ["2": true]])
    // Another window can show what is known, so it is neither forgotten nor read again.
    #expect(await gmail.bodyBatches == [["2"], ["1"]])
  }

  enum OtherWindow: CaseIterable { case failedList, removedFolder, failedServer, closed }
  // Two windows can search one mailbox. What fails in one ends no read of the other, for saved mail
  // and for a server's match. Without the list of the saved bodies, one trusts no text that the
  // other reads, which then reads it again.
  @Test(arguments: [false, true], OtherWindow.allCases)
  func aFailureInAnotherWindowHidesNoMatch(server: Bool, failure: OtherWindow) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    let found = try await worker.find("timetable", in: inbox)
    let batch = Gate()
    defer { batch.open() }
    await gmail.afterBodies { try? await batch.hold() }
    let reading = Task {
      if server { return try await worker.list(found, in: inbox).bodies }
      let rows = try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery("timetable"), pins: []
      ).rows
      return Dictionary(uniqueKeysWithValues: rows.map { ($0.id.message, $0.savedBody == true) })
    }
    await batch.entered()
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    switch failure {
    case .failedList:
      await gmail.failBodyLists(2)
      let found = try await window.project(.inboxes, query: "from:nobody timetable")
      #expect(found.coverage.first?.bodyFailure == true)
    case .removedFolder:
      let found = try await window.project(
        .folder(connection: gmail.scope.connection.id, name: "removed"), query: "timetable")
      #expect(found.coverage.first?.failure == .invalidated)
    case .failedServer:
      await gmail.failSearch(.invalidated)
      let found = try await window.project(
        .inboxes, query: "from:nobody timetable", online: true)
      #expect(found.coverage.first?.failure == .invalidated)
    case .closed:
      let closed = try await worker.open(profile: "personal")
      await worker.close(closed)
      await #expect(throws: MailboxFailure.invalidated) {
        try await worker.historyPage(0, in: closed)
      }
    }
    await window.close()
    batch.open()
    #expect(try await reading.value == ["1": true])
  }

  @Test func aSearchForgetsABodyThatTheCacheNoLongerHolds() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    func found() async throws -> [String] {
      try await worker.saved(.inboxes, in: inbox, query: SavedQuery("timetable"), pins: [])
        .rows.map(\.id.message)
    }
    #expect(try await found() == ["1"])
    await gmail.evictBody("1")
    // A search that leaves out the message forgets its text too.
    _ = try await worker.saved(
      .inboxes, in: inbox, query: SavedQuery("from:nobody timetable"), pins: [])
    #expect(worker.texts.isEmpty)
    #expect(try await found() == [])
    // Without the list of saved bodies, a search trusts no text that an earlier one read.
    await gmail.saveBody("1", text: "The timetable is attached")
    #expect(try await found() == ["1"])
    await gmail.evictBody("1")
    await gmail.failBodyLists(2)
    #expect(try await found() == [])
  }

  enum Recheck: CaseIterable { case reader, commit, clearing, otherMailbox }
  // The list of what is left can fail.
  @Test(arguments: [0, 2], Recheck.allCases)
  func aRecheckForgetsABodyThatIsGone(failures: Int, after change: Recheck) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.rows.map(\.id.message) == ["1"] }
    await gmail.evictBody("1")
    await gmail.failBodyLists(failures)
    switch change {
    case .reader: await window.recheckBodies(in: worker.scope)
    case .commit:
      await gmail.deliver("3", from: "a@example.org", subject: "Lisbon")
      try await worker.refresh(allowBackfill: { false })
    case .clearing: await worker.downloadsCleared()
    case .otherMailbox:
      // All mailboxes share one limit.
      let other = await Gmail(count: 1, account: worker.scope.account.id).worker()
      await other.bodiesChanged(replacing: "1")
    }
    try await waitUntil { shown.last?.rows.isEmpty == true }
    #expect(!worker.texts.values.contains { if case .read = $0 { true } else { false } })
    await window.close()
  }

  // A list without it would close its reader.
  @Test(arguments: [false, true], [0, 2])
  func aMatchStaysListedWhileItsBodyIsReadAgain(resaved: Bool, failures: Int) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.rows.count == 1 && shown.last?.coverage.first?.searchPending == false
        && shown.last?.coverage.first?.server == .complete
    }
    let before = shown.count
    await gmail.failBodyLists(failures)
    if resaved {
      await worker.bodiesChanged(replacing: "1")
    } else {
      await window.recheckBodies(in: worker.scope)
    }
    try await waitUntil {
      shown.count > before && shown.last?.coverage.first?.searchPending == false
    }
    #expect(shown[before...].allSatisfy { $0.rows.map(\.id.message) == ["1"] })
    #expect(
      shown[before...].contains { $0.coverage.first?.bodyFailure == true } == (failures > 0))
    await window.close()
  }

  // So does one whose body is saved again before the search has read all bodies.
  @Test func aSearchThatStillReadsBodiesKeepsAListedMatch() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in ["1", "2"] { await gmail.saveBody(id, text: "The timetable is attached") }
    let inbox = try await worker.open(profile: "personal")
    try await worker.readTexts(["1"])
    func list(after previous: MailboxProjection?) async throws -> MailboxProjection {
      try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [], previous: previous,
        bodies: .known)
    }
    let first = try await list(after: nil)
    #expect(first.rows.map(\.id.message) == ["1"] && first.unreadBodies == ["2"])
    await worker.bodiesChanged(replacing: "1")
    // Another search that cannot list the saved bodies trusts no text, also not this one's.
    let batch = Gate()
    defer { batch.open() }
    await gmail.afterBodies { try? await batch.hold() }
    let listing = Task { try await list(after: first) }
    await batch.entered()
    await gmail.failBodyLists(2)
    #expect(try await list(after: nil).coverage.first?.bodyFailure == true)
    batch.open()
    let next = try await listing.value
    #expect(next.rows.map(\.id.message) == ["1"] && next.unreadBodies == ["2"])
  }

  // Another window can fail to read it, and a list that follows reads it again.
  @Test func aFailedReadInAnotherWindowKeepsAListedMatch() async throws {
    let gmail = Gmail(count: 1, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    func list(after previous: MailboxProjection?) async throws -> [MailboxProjection.Row] {
      try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [], previous: previous
      ).rows
    }
    let first = try await worker.saved(
      .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [])
    #expect(first.rows.map(\.id.message) == ["1"])
    await gmail.failBodyLists(2)
    await gmail.beforeBody {
      await gmail.beforeBody { throw MailboxFailure.unavailable }
      throw MailboxFailure.unavailable
    }
    #expect(try await list(after: nil).isEmpty)
    #expect(try await list(after: first).map(\.id.message) == ["1"])
  }

  // Or while the list waits for its turn to read it.
  @Test func aFailedReadInAnOverlappingWindowKeepsAListedMatch() async throws {
    let (gmail, worker, list) = try await listedMatch()
    let first = try await list(nil)
    #expect(first.rows.map(\.id.message) == ["1"])
    await worker.bodiesChanged(replacing: "1")
    let batch = Gate()
    defer { batch.open() }
    await gmail.beforeBody {
      try? await batch.hold()
      await gmail.beforeBody { throw MailboxFailure.unavailable }
      throw MailboxFailure.unavailable
    }
    let other = Task { try await list(nil) }
    await batch.entered()
    let listing = Task { try await list(first) }
    try await waitUntil { worker.textReads.waiting == 1 }
    batch.open()
    #expect(try await other.value.rows.isEmpty)
    #expect(try await listing.value.rows.map(\.id.message) == ["1"])
  }

  // A new search has listed nothing yet, and another one fails to read the match first.
  @Test func aFailedReadInAnotherWindowHidesNoMatchOfANewSearch() async throws {
    let (gmail, worker, _) = try await listedMatch()
    let inbox = try await worker.open(profile: "personal")
    func list(_ bodies: MailboxWorker.BodySearch, after previous: MailboxProjection?) async throws
      -> MailboxProjection
    {
      try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [], previous: previous,
        bodies: bodies)
    }
    func failRead() async {
      await gmail.beforeBody {
        await gmail.beforeBody { throw MailboxFailure.unavailable }
        throw MailboxFailure.unavailable
      }
    }
    let first = try await list(.none, after: nil)
    await failRead()
    #expect(try await worker.readTexts(["1"]) == ["1"])
    let next = try await list(.known, after: first)
    #expect(next.unreadBodies == ["1"] && next.coverage.first?.searchPending == true)
    #expect(next.coverage.first?.bodyFailure == false)
    // It tries once itself.
    await failRead()
    let failed = try await list(.all, after: next)
    #expect(failed.rows.isEmpty && failed.coverage.first?.bodyFailure == true)
    let reads = await gmail.bodyBatches.count
    #expect(try await list(.all, after: failed).unreadBodies == [])
    #expect(await gmail.bodyBatches.count == reads)
  }

  // The other read fails while the new search waits for its turn.
  @Test func aFailedReadAheadOfANewSearchHidesNoMatch() async throws {
    let (gmail, worker, _) = try await listedMatch()
    await gmail.find([])
    let batch = Gate()
    defer { batch.open() }
    await gmail.beforeBody {
      try? await batch.hold()
      await gmail.beforeBody { throw MailboxFailure.unavailable }
      throw MailboxFailure.unavailable
    }
    let other = Task { try await worker.readTexts(["1"]) }
    await batch.entered()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { worker.textReads.waiting == 1 }
    batch.open()
    #expect(try await other.value == ["1"])
    try await waitUntil { model.snapshot?.rows.map(\.id.message) == ["1"] }
    #expect(model.snapshot?.coverage.first?.bodyFailure == false)
  }

  // The mailbox can be read again before the list learns of it.
  @Test func aReaderThatFindsTheMailboxLockedKeepsAMatchListedElsewhere() async throws {
    let (gmail, worker, list) = try await listedMatch()
    let first = try await list(nil)
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    let row = try #require(try await window.project(.inboxes, query: "timetable").rows.first)
    await worker.bodiesChanged(replacing: "1")
    let batch = Gate()
    defer { batch.open() }
    await gmail.afterBodies { try? await batch.hold() }
    let listing = Task { try await list(first) }
    await batch.entered()
    await gmail.lock(true)
    await #expect(throws: MailboxFailure.locked) { try await window.reader(row.id) }
    await gmail.lock(false)
    batch.open()
    #expect(try await listing.value.rows.map(\.id.message) == ["1"])
    await window.close()
  }

  private func listedMatch() async throws -> (
    Gmail, MailboxWorker, @Sendable (MailboxProjection?) async throws -> MailboxProjection
  ) {
    let gmail = Gmail(count: 1, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let inbox = try await worker.open(profile: "personal")
    return (
      gmail, worker,
      { previous in
        try await worker.saved(
          .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [], previous: previous)
      }
    )
  }

  // Any operation of the mailbox can find it, also one that this worker did not ask for.
  @Test func aMailboxThatLosesAccessForgetsTheTexts() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    let text = MailboxWorker.BodyText.read("timetable", final: true, opens: true)
    let body = CachedBody(version: 2, id: "2", text: "Lisbon", html: nil, excluded: nil)
    let before = worker.textsForgotten
    #expect(await worker.keep(["1": text], unlessForgottenSince: before))
    await worker.hold(["2": body], unlessForgottenSince: before)
    gmail.loseAccess()
    #expect(worker.texts.isEmpty)
    #expect(await worker.takeBody("2") == nil)
    // Nor does a read that began before keep its text.
    #expect(await !worker.keep(["1": text], unlessForgottenSince: before))
  }

  // Bodies read ahead are announced together at the end, and a failed save is not announced, but
  // both can have evicted a body of any mailbox.
  @Test(arguments: [false, true], [0, 2])
  func theNextListForgetsABodyThatAQuietSaveEvicted(fails: Bool, failures: Int) async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 2, account: account), other = Gmail(count: 1, account: account)
    for mailbox in [gmail, other] { await mailbox.find([]) }
    let worker = await gmail.worker(), saving = await other.worker()
    for worker in [worker, saving] { try await worker.refresh() }
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker, saving])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.rows.map(\.id.message) == ["1"]
        && shown.last?.coverage.allSatisfy { !$0.searchPending && $0.server == .complete } == true
    }
    await other.fillCache(fails)
    let told = Mutex([String]())
    let admission = BodyAdmission(
      revision: try await other.read().revision, inbox: [], selected: 0, now: 0,
      changed: { id in told.withLock { $0.append(id) } })
    let body = CachedBody(version: 2, id: "1", text: "Lisbon", html: nil, excluded: nil)
    await gmail.evictBody("1")
    await gmail.failBodyLists(failures)
    let saved = try? await admission.save(body, ahead: true, in: other)
    #expect((saved == nil) == fails)
    #expect(told.withLock(\.self) == ["1"])
    // Only the mailbox that saved it publishes anything.
    await saving.publishPreviews()
    try await waitUntil { shown.last?.rows.isEmpty == true }
    #expect(!worker.texts.values.contains { if case .read = $0 { true } else { false } })
    await window.close()
  }

  // The app can stop right after the save, long before the next pass reads ahead.
  @Test func aStoppedPassStillForgetsABodyThatItEvicted() async throws {
    let account = UUID().uuidString
    let gmail = Gmail(count: 2, account: account)
    await gmail.find([])
    // Only recent mail is read ahead.
    let worker = MailboxWorker(
      mailbox: gmail, profile: "personal", now: { 1_797_328_800_000 })
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.rows.count == 1 && shown.last?.coverage.first?.searchPending == false
        && shown.last?.coverage.first?.server == .complete
    }
    let vault = DeliveryFixture()
    vault.accountID = account
    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [worker], hold: { _ in false }, release: {},
      route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    await gmail.afterCache {
      await gmail.evictBody("1")
      await runtime.suspend()
    }
    let reading = await gmail.holdBody("2")
    defer { reading.open() }
    runtime.observe()
    await reading.entered()
    // The fixed sleep only lets the window list what the pass published before the save.
    try await Task.sleep(for: .milliseconds(100))
    reading.open()
    try await waitUntil { shown.last?.rows.isEmpty == true }
    #expect(await gmail.prefetched == ["2"])
    if case .read = worker.texts["1"] { Issue.record("The text of the evicted body stayed") }
    await window.close()
  }

  // Without the list of the saved bodies, a search reads all of them, and finds those that are not
  // there. That starts no other list, which would fail too.
  @Test func aSearchThatCannotListTheSavedBodiesEnds() async throws {
    let gmail = Gmail(count: 60, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    await gmail.failBodyLists(.max)
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.rows.map(\.id.message) == ["1"]
        && shown.last?.coverage.first?.searchPending == false
    }
    // The fixed sleep gives another list the time to start.
    try await Task.sleep(for: .milliseconds(200))
    let read = await gmail.bodyBatches.flatMap(\.self)
    #expect(read.count == Set(read).count)
    #expect(shown.last?.coverage.first?.searchPending == false)
    await window.close()
  }

  enum Finder: CaseIterable { case reader, readerAfterFailedList, otherWindow, cancelledWindow }
  // The read for a reader removes a saved body that is damaged. Another window that could not list
  // the saved bodies has then forgotten the text, or finds itself that the body is gone.
  @Test(arguments: Finder.allCases)
  func aReadThatFindsNoSavedBodyEndsItsMatch(finder: Finder) async throws {
    let gmail = Gmail(count: 7, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    // Before the search starts, which would list again for a window that opens.
    let other = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.historyPage(0, in: other).first { $0.message.id == "1" })
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.rows.count == 1 && shown.last?.coverage.first?.searchPending == false
        && shown.last?.coverage.first?.server == .complete
    }
    if finder == .otherWindow { await gmail.evictBody("1") }
    if finder == .readerAfterFailedList || finder == .otherWindow {
      await gmail.failBodyLists(2)
      let query = finder == .otherWindow ? "timetable" : "from:nobody timetable"
      let found = try await worker.saved(
        .inboxes, in: other, query: SavedQuery(query), pins: [])
      #expect(found.coverage.first?.bodyFailure == true && found.rows.isEmpty)
    }
    if finder == .cancelledWindow {
      await worker.forgetText(of: "1")
      await gmail.evictBody("1")
      // The search ends while it reads the next five.
      let next = Gate()
      await gmail.beforeBody(skipping: 1) { try await next.hold() }
      let reading = Task { try await worker.readTexts((1...7).map(String.init)) }
      await next.entered()
      reading.cancel()
      next.open()
      await #expect(throws: (any Error).self) { try await reading.value }
    } else if finder != .otherWindow {
      await gmail.evictBody("1")
      await gmail.failBody("1", .init(status: 503, body: ""))
      await #expect(throws: MailboxFailure.self) { try await worker.reader(row, in: other) }
    }
    try await waitUntil { shown.last?.rows.isEmpty == true }
    if case .read = worker.texts["1"] { Issue.record("The text of the body stayed") }
    await window.close()
  }

  @Test(arguments: [false, true])
  func noMailboxListsABodyThatIsGoneBesideAnother(clearing: Bool) async throws {
    let account = UUID().uuidString
    let first = Gmail(count: 1, account: account), second = Gmail(count: 1, account: account)
    for mailbox in [first, second] { await mailbox.find([]) }
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    for mailbox in [first, second] {
      await mailbox.saveBody("1", text: "The timetable is attached")
    }
    let window = try SearchCoordinator(
      account: workers[0].scope.account, profile: "personal", workers: workers)
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.rows.count == 2
        && shown.last?.coverage.allSatisfy { !$0.searchPending && $0.server == .complete } == true
    }
    if clearing {
      for mailbox in [first, second] { await mailbox.evictBody("1") }
      let before = shown.count
      for worker in workers { await worker.downloadsCleared() }
      try await waitUntil { shown.last?.rows.isEmpty == true }
      #expect(shown[before...].allSatisfy { $0.rows.count != 1 })
    } else {
      let admission = BodyAdmission(
        revision: try await second.read().revision, inbox: [], selected: 0, now: 0,
        changed: { _ in })
      let body = CachedBody(version: 2, id: "2", text: "Lisbon", html: nil, excluded: nil)
      // The save comes while the window reads the mailbox that has an update.
      let reading = Gate()
      defer { reading.open() }
      await second.beforeRead { try? await reading.hold() }
      await workers[1].publishPreviews()
      await reading.entered()
      let before = shown.count
      await first.evictBody("1")
      #expect(try await admission.save(body, ahead: true, in: second))
      reading.open()
      try await waitUntil { shown.count > before }
      #expect(shown[before].rows.map(\.id.thread.scope) == [second.scope])
    }
    await window.close()
  }

  // A search that uses its history again must still notice a change saved while it reads a body.
  @Test func aBodyReadAfterTheSearchListsNoArchivedMessage() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil { shown.last?.coverage.first?.searchPending == false }
    #expect(shown.last?.rows.map(\.id.message) == ["11", "1"])
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    await gmail.saveBody("2", text: "The timetable is attached")
    await worker.bodiesChanged(replacing: "2")
    await reading.entered()
    await gmail.change(["11"], to: nil, event: "messagesDeleted")
    // Downloading older mail would wait for the body.
    try await worker.refresh(allowBackfill: { false })
    reading.open()
    try await waitUntil { shown.last?.rows.map(\.id.message) == ["1", "2"] }
    #expect(
      shown.allSatisfy { list in !Set(list.rows.map(\.id.message)).isSuperset(of: ["2", "11"]) })
    await window.close()
  }

  // Found by a search, also one that leaves out the message, or by a reader.
  @Test(arguments: ["timetable", "from:nobody timetable", nil])
  func aRunningReadDoesNotBringBackAnEvictedBody(query: String?) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in ["1", "2"] { await gmail.saveBody(id, text: "The timetable is attached") }
    let inbox = try await worker.open(profile: "personal")
    let batch = Gate()
    defer { batch.open() }
    await gmail.afterBodies { try? await batch.hold() }
    let reading = Task { try await worker.readTexts(["1", "2"]) }
    await batch.entered()
    await gmail.evictBody("1")
    if let query {
      _ = try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery(query), pins: [], bodies: .known)
    } else {
      await gmail.failBody("1", .init(status: 503, body: ""))
      let row = try #require(
        try await worker.historyPage(0, in: inbox).first { $0.message.id == "1" })
      await #expect(throws: MailboxFailure.self) { try await worker.reader(row, in: inbox) }
    }
    batch.open()
    _ = try await reading.value
    let read = worker.texts.filter { if case .read = $0.value { true } else { false } }
    #expect(Array(read.keys) == ["2"])
  }

  // Gmail can send an alternative only when the reader asks again. A search that read the first
  // copy, or is reading it, then finds the new text too.
  @Test(arguments: [false, true])
  func aSearchFindsTextThatTheReaderAdds(whileReading: Bool) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in ["1", "2"] { await gmail.saveBody(id, text: "Hi") }
    let inbox = try await worker.open(profile: "personal")
    func found() async throws -> [String] {
      try await worker.saved(.inboxes, in: inbox, query: SavedQuery("garden"), pins: [])
        .rows.map(\.id.message)
    }
    let second = Gate()
    defer { second.open() }
    if whileReading {
      // The batch fails, so the bodies are read one by one.
      await gmail.beforeBody {
        await gmail.beforeBody { await gmail.beforeBody { try await second.hold() } }
        throw MailboxFailure.unavailable
      }
    }
    let reading = Task { try await worker.readTexts(["1", "2"]) }
    if whileReading { await second.entered() } else { _ = try await reading.value }
    let html = Data("<p>The garden</p>".utf8).base64EncodedString()
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/alternative","parts":[
        {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
        {"mimeType":"text/html","body":{"size":17,"data":"\(html)"}}
      ]}}
      """)
    let list = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [])
    let row = try #require(list.rows.first { $0.id.message == "1" })
    _ = try await worker.presentation(row.source, in: inbox) { SampleImages() }
    second.open()
    _ = try await reading.value
    #expect(try await found() == ["1"])
  }

  @Test func anEntryWithoutABodyIsNotSavedMail() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
    try await worker.refresh()
    await gmail.find(["2"])
    for id in ["1", "2", "11"] { await gmail.excludeBody(id) }
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    var shown = [MailboxProjection]()
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in shown.append(snapshot) }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown.last?.coverage.first?.searchPending == false && shown.last?.online.isEmpty == false
    }
    #expect(shown.last?.rows.map(\.savedBody) == [false])
    #expect(shown.last?.online.map(\.savedBody) == [false])
    #expect(shown.last?.coverage.first?.bodyFailure == false)
    // Until the entries are read, no list promises a body.
    #expect(
      shown.contains { $0.coverage.first?.checkedBodies == 3 && $0.rows.first?.savedBody == nil })
    #expect(shown.allSatisfy { $0.savedRows.allSatisfy { $0.savedBody != true } })
    #expect(shown.allSatisfy { $0.coverage.first?.savedBodies == 0 })
    await window.close()
  }

  @Test func aSavedBodyThatCannotBeReadIsNotPromisedAndIsTriedAgain() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.deliver("11", from: "a@example.org", subject: "Timetable")
    try await worker.refresh()
    await gmail.saveBody("11", text: "Attached")
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    // The batch fails, and then the one body in it.
    func failReads() async {
      await gmail.beforeBody {
        await gmail.beforeBody { throw MailboxFailure.unavailable }
        throw MailboxFailure.unavailable
      }
    }
    await failReads()
    let failed = try await window.project(.inboxes, query: "timetable")
    #expect(failed.rows.map(\.savedBody) == [nil])
    #expect(failed.coverage.first?.bodyFailure == true && failed.coverage.first?.savedBodies == 0)
    let again = try await window.project(.inboxes, query: "timetable")
    #expect(again.rows.map(\.savedBody) == [true])
    #expect(again.coverage.first?.bodyFailure == false)
    // The same holds for a server's match.
    await gmail.saveBody("2", text: "Attached")
    await gmail.find(["2"])
    let inbox = try await worker.open(profile: "personal")
    let found = try await worker.find("timetable", in: inbox)
    await failReads()
    #expect(try await worker.list(found, in: inbox).bodies == [:])
    _ = try await window.project(.inboxes, query: "timetable")
    #expect(try await worker.list(found, in: inbox).bodies == ["2": true])
    await window.close()
  }

  @Test func aSearchThatFindsTheMailboxLockedKeepsNoBodyText() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "The timetable is attached")
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    #expect(try await window.project(.inboxes, query: "timetable").rows.count == 1)
    #expect(!worker.texts.isEmpty)
    await gmail.lock(true)
    let locked = try await window.project(.inboxes, query: "timetable")
    #expect(locked.rows.isEmpty && locked.coverage.first?.failure == .locked)
    #expect(worker.texts.isEmpty)
    // Opening a message can also be what finds the lock.
    await gmail.lock(false)
    let row = try #require(try await window.project(.inboxes, query: "timetable").rows.first)
    #expect(!worker.texts.isEmpty)
    await gmail.lock(true)
    await #expect(throws: MailboxFailure.locked) { try await window.reader(row.id) }
    #expect(worker.texts.isEmpty)
    await window.close()
  }

  // More pages add up to many matches. They are checked as the bodies are read for a search.
  @Test func theBodiesOfServerMatchesAreReadInBatchesThatStop() async throws {
    let gmail = Gmail(count: 90, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in 1...90 { await gmail.saveBody(String(id), text: "Attached") }
    await gmail.find((1...50).map(String.init), more: true)
    await gmail.findNext((51...90).map(String.init))
    let inbox = try await worker.open(profile: "personal")
    var found = try await worker.find("timetable", in: inbox)
    found.append(try await worker.find("timetable", after: found, in: inbox))
    let all = found
    #expect(try await worker.list(all, in: inbox).bodies.count == 90)
    #expect(await gmail.bodyBatches.map(\.count) == Array(repeating: 5, count: 18))
    // A commit lists them again, without another read.
    #expect(try await worker.list(all, in: inbox).bodies.count == 90)
    #expect(await gmail.bodyBatches.count == 18)
    worker.forgetTexts()
    let first = Gate()
    defer { first.open() }
    await gmail.beforeBody { try? await first.hold() }
    let listing = Task { try await worker.list(all, in: inbox) }
    await first.entered()
    listing.cancel()
    first.open()
    await #expect(throws: (any Error).self) { try await listing.value }
    #expect(await gmail.bodyBatches.count == 19)
  }

  // Typing another letter stops a search between two bodies.
  @Test func aStoppedSearchKeepsTheBodiesItHasRead() async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in ["1", "2"] { await gmail.saveBody(id, text: "The timetable is attached") }
    let second = Gate()
    defer { second.open() }
    // The batch fails, so the bodies are read one by one.
    await gmail.beforeBody {
      await gmail.beforeBody { await gmail.beforeBody { try await second.hold() } }
      throw MailboxFailure.unavailable
    }
    let reading = Task { try await worker.readTexts(["1", "2"]) }
    await second.entered()
    reading.cancel()
    second.open()
    await #expect(throws: CancellationError.self) { try await reading.value }
    #expect(Array(worker.texts.keys) == ["1"])
  }

  // Pins ask no server, so only the saved bodies can still match.
  @Test(arguments: [MailboxSelection.inboxes, .pins])
  func noResultsWaitsForTheSavedBodies(view: MailboxSelection) async throws {
    let gmail = Gmail(count: 2, account: UUID().uuidString)
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "Nothing here")
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    let inbox = try await worker.open(profile: "personal")
    let all = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [])
    let pins = Set(all.rows.map(\.pin))
    var shown = [SearchStatus]()
    let observing = Task {
      try await window.observe(
        view, pins: { pins }, query: "timetable", openResult: { nil }
      ) { snapshot, _ in
        shown.append(
          SearchStatus(
            snapshot, connections: [connection(worker, "a@example.org")], catalog: catalog))
      }
    }
    defer { observing.cancel() }
    await reading.entered()
    #expect(!shown.isEmpty && shown.allSatisfy { $0.searching && !$0.noResults })
    reading.open()
    try await waitUntil { shown.last?.noResults == true }
    await window.close()
  }

  // Each question about this device goes to Unwired's server (#4927).
  @Test func aSearchAsksAboutThisDeviceOnceForAllBodies() async throws {
    let gmail = Gmail(count: 120)
    let worker = await gmail.worker()
    try await worker.refresh()
    for id in 1...120 { await gmail.saveBody(String(id), text: "The timetable") }
    let inbox = try await worker.open(profile: "personal")
    let checks = await gmail.deviceChecks
    _ = try await worker.saved(.inboxes, in: inbox, query: nil, pins: [])
    let listing = await gmail.deviceChecks - checks
    let found = try await worker.saved(
      .inboxes, in: inbox, query: SavedQuery("timetable"), pins: [])
    #expect(found.rows.count == 120)
    #expect(await gmail.bodyBatches.map(\.count) == Array(repeating: 5, count: 24))
    #expect(await gmail.deviceChecks - checks - listing <= listing + 2)
  }

  // The server can answer before a new mailbox has listed any mail.
  @Test func noResultsNeedsTheFirstListing() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find([])
    await gmail.failLabels(.init(status: 500, body: ""))
    let worker = await gmail.worker()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(
        try #require(model.snapshot), asking: model.asking, connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(try status().searching && !status().noResults)
    // The first synchronization fails.
    try? await worker.refresh()
    try await waitUntil { try !status().searching }
    #expect(try status().notes.count == 1 && status().canRetry && !status().noResults)
    await gmail.failLabels(nil)
    await model.searchAgain(mailbox)
    try await waitUntil { try status().noResults }
  }

  // A Unified Mailbox has no folder to search until the server names them.
  @Test func noResultsNeedsTheFoldersOfAUnifiedMailbox() async throws {
    let store = IMAPFixture()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task {
      await model.observe(profile: "personal", view: .unified(.sent), query: "is:unread status")
    }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot != nil }
    #expect(try status().searching && !status().noResults)
    try await worker.refresh()
    try await waitUntil { try !status().searching }
    #expect(model.snapshot?.coverage.first?.folders == ["Filed"])
    #expect(model.snapshot?.online.isEmpty == false)
  }

  // The server renumbers the Inbox while its history downloads, so only that history lists it.
  @Test func aRenumberedInboxEndsItsSearch() async throws {
    let store = IMAPFixture()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    await store.reset()
    while try await worker.backfillStep() {}
    let state = try IMAPState.decode(await store.read().document)
    try #require(state.cache("INBOX") == nil && state.pass("INBOX") != nil)
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread status") }
    defer { observing.cancel() }
    try await waitUntil {
      let server = model.snapshot?.coverage.first?.server
      return server == .complete || server == .limited
    }
    try await waitUntil {
      try !SearchStatus(#require(model.snapshot), connections: mailbox, catalog: catalog).searching
    }
  }

  // The reply says that this device was removed, but nobody waits for its matches any more.
  @Test(arguments: [true, false])
  func aDroppedReplyStillClosesARemovedDevicesWindows(closes: Bool) async throws {
    let gmail = Gmail(count: 1, account: UUID().uuidString)
    await gmail.failSearch(.deviceRevoked)
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    let worker = await gmail.worker()
    try await worker.refresh()
    let other = InboxModel(workers: [worker])
    let watching = Task { await other.observe(profile: "personal") }
    defer { watching.cancel() }
    try await waitUntil { other.snapshot?.rows.isEmpty == false }
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    await reply.entered()
    if closes { await model.window?.close() }
    observing.cancel()
    await observing.value
    reply.open()
    try await waitUntil { other.snapshot == nil }
  }

  // Gmail first answers after the match has left the Inbox, and finds it in All Mail.
  @Test func aSavedMatchThatWasArchivedDoesNotReturn() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    await gmail.failSearch(.unavailable)
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.unavailable) }
    #expect(model.snapshot?.rows.count == 1)
    await gmail.change(["1"], to: ["UNREAD"], event: "labelsRemoved")
    try await worker.refresh()
    try await waitUntil { model.snapshot?.rows.isEmpty == true }
    await gmail.failSearch(nil)
    await model.searchAgain([connection(worker, "a@example.org")])
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.isEmpty == true)
  }

  // The move gives the message another ID. Its copy in the Sent folder is a match of its own.
  @Test func aSavedMatchThatWasArchivedOverIMAPDoesNotReturn() async throws {
    let store = IMAPFixture()
    await store.allowMoves()
    await store.failSearch(true)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread status") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.unavailable) }
    let inbox = try await worker.open(profile: "personal")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first)
    #expect(model.snapshot?.rows.map(\.id.message) == [row.message.id])
    _ = try await worker.organize(.archive, row, in: inbox)
    try await worker.reconnect()
    try await waitUntil { model.snapshot?.rows.isEmpty == true && model.snapshot?.pending == 0 }
    await store.failSearch(false)
    await model.searchAgain([connection(worker, "a@example.org")])
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.map(\.message.imapFolder) == ["Filed"])
  }

  // Gmail searches the whole mailbox, and its answer can still name the message.
  @Test func aMatchMovedOutOfItsLabelDoesNotReturn() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("Label_2", in: inbox)
    let model = InboxModel(workers: [worker])
    let label = MailboxSelection.folder(connection: gmail.scope.connection.id, name: "Label_2")
    let observing = Task {
      await model.observe(profile: "personal", view: label, query: "is:unread")
    }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.rows.count == 1 && model.snapshot?.online.isEmpty == true)
    let row = try #require(try await worker.folder("Label_2", in: inbox).first)
    _ = try await worker.organize(.move(to: "Label_1", from: "Label_2"), row, in: inbox)
    try await worker.reconnect()
    try await waitUntil { model.snapshot?.rows.isEmpty == true && model.snapshot?.pending == 0 }
    #expect(model.snapshot?.online.isEmpty == true)
    #expect(await Set(gmail.state("1")) == ["INBOX", "UNREAD", "Label_1"])
  }

  // The server's empty answer comes before the folder has listed any mail here.
  @Test func noResultsNeedsTheFirstListingOfAnIMAPFolder() async throws {
    let store = IMAPFixture()
    await store.findNothing()
    // Opening the folder would list it.
    let worker = MailboxWorker(mailbox: store, profile: "personal", readsOpenedViews: false)
    try await worker.refresh(allowBackfill: { false })
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task {
      await model.observe(profile: "personal", view: .unified(.sent), query: "is:unread status")
    }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(try status().searching && !status().noResults)
    while try await worker.backfillStep() {}
    try await waitUntil { try !status().searching }
  }

  // The window is held in the second mailbox's first read until the first mailbox has answered.
  @Test func anEarlyAnswerKeepsThePlaceOfItsView() async throws {
    let mailboxes = [Gmail(count: 1), Gmail(count: 1)]
    var workers = [MailboxWorker]()
    for gmail in mailboxes {
      await gmail.find(["1"])
      workers.append(await gmail.worker())
      try await workers.last?.refresh()
    }
    let model = InboxModel(workers: workers)
    struct Order {
      var reads = [0, 0]
      var early: Int?
      var handled = false
    }
    let order = Mutex(Order())
    for (index, gmail) in mailboxes.enumerated() {
      let scope = gmail.scope, other = mailboxes[1 - index]
      await gmail.beforeRead { [weak model, weak other] in
        let (count, early, handled) = order.withLock {
          $0.reads[index] += 1
          return ($0.reads[index], $0.early, $0.handled)
        }
        if early == index, !handled {
          // Reading saved mail before the answer is handled would hold the window here.
          try? await waitUntil { await model?.window?.answers[scope]?.current == true }
          order.withLock { $0.handled = true }
        } else if early == nil, count == 2, order.withLock({ $0.reads[1 - index] }) >= 2 {
          guard let other else { return }
          try? await waitUntil { await model?.window?.replies[other.scope] == 1 }
          order.withLock {
            // Opening, the view's coverage and the search itself. None lists saved mail.
            #expect($0.reads[1 - index] == 3)
            $0.early = 1 - index
          }
        }
      }
    }
    let observing = Task {
      await model.observe(profile: "personal", view: .unified(.all), query: "invoice")
    }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 2 }
    try #require(order.withLock { $0.handled })
    for (gmail, worker) in zip(mailboxes, workers) {
      await gmail.change(["1"], to: ["UNREAD"], event: "labelsRemoved")
      try await worker.refresh()
    }
    try await waitUntil {
      model.snapshot?.online.map { $0.message.labels.contains("INBOX") } == [false, false]
    }
  }

  // A saved search can name a label that this device first hears of while the search starts.
  @Test func aMatchKeepsThePlaceOfALabelFoundMeanwhile() async throws {
    let gmail = Gmail(count: 60)
    await gmail.find(["1"])
    let earlier = await gmail.worker()
    await gmail.failLabels(GmailReply(status: 200, body: #"{"labels":[]}"#))
    try await earlier.refresh(allowBackfill: { false })
    let unlabeled = try await gmail.read()
    await gmail.failLabels(nil)
    try await earlier.refresh(allowBackfill: { false })
    let label = MailboxSelection.folder(connection: gmail.scope.connection.id, name: "Label_2")
    try await earlier.openView(label, in: try await earlier.open(profile: "personal"))
    let reads = Mutex(0)
    await gmail.beforeRead { [weak gmail] in
      let count = reads.withLock {
        $0 += 1
        return $0
      }
      // The first read opens the mailbox. The second is the view that the search is sent from.
      if count <= 2 { await gmail?.returnOnce(unlabeled) }
    }
    let worker = await gmail.worker()
    let model = InboxModel(workers: [worker])
    let observing = Task {
      await model.observe(profile: "personal", view: label, query: "invoice", automatic: true)
    }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.map(\.message.id) == ["1"] }
    await gmail.change(["1"], to: ["INBOX", "UNREAD"], event: "labelsRemoved")
    try await worker.refresh(allowBackfill: { false })
    try await waitUntil { model.snapshot?.online.isEmpty == true }
  }

  #if os(macOS)
    @Test func tryAgainDoesNotWaitForTheOtherMailServers() async throws {
      let first = Gmail(count: 1), second = Gmail(count: 1)
      let workers = [await first.worker(), await second.worker()]
      var snapshot = MailboxProjection(searching: workers, in: .inboxes)
      snapshot.coverage[0].server = .failed(.unavailable)
      let status = SearchStatus(
        snapshot,
        connections: [
          connection(workers[0], "a@example.org"), connection(workers[1], "b@example.org"),
        ], catalog: catalog)
      try #require(status.searching && status.canRetry)
      var retried = false
      let content = NSHostingView(
        rootView: ServerResults(
          status: status, query: "invoice", catalog: catalog, colors: MailColors(scheme: .light),
          compact: false, scale: 1, more: {}, retry: { retried = true }, rows: { EmptyView() }
        ).frame(width: 400))
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: content.fittingSize), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView = content
      window.orderFront(nil)
      content.layoutSubtreeIfNeeded()
      // Only the button takes a click.
      for y in stride(from: 4, to: content.bounds.height, by: 8) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          window.sendEvent(
            try #require(
              NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 40, y: y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
      }
      try await waitUntil { retried }
    }

    // A window that shows the folder, or its history, finds it gone. Neither names its mail.
    @Test(arguments: [true, false])
    func aMatchLeavesWithItsRemovedFolder(opened: Bool) async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await store.command("move")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh()
      let window = try await worker.open(profile: "personal")
      if opened { try await worker.openView(.unified(.archive), in: window) }
      while try await worker.backfillStep() {}
      let model = InboxModel(workers: [worker])
      let observing = Task { await model.observe(profile: "personal", query: "Itinerary") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.online.map(\.message.labels.first) == ["ARCHIVE"] }
      try await store.command("purgeArchive")
      // The search has followed this refresh, and any new answer that it needed.
      func refresh() async throws {
        let revision = await store.read().revision.number
        try await worker.refresh(allowBackfill: { false })
        // Without a history pass, the window's folder stays in the saved history.
        if !opened { while try await worker.backfillStep() {} }
        let latest = await store.read().revision.number
        try #require(latest > revision)
        try await waitUntil {
          await model.window?.answers[store.scope].map {
            $0.revision >= latest && $0.current && !$0.stale
          } == true
        }
      }
      try await refresh()
      try await waitUntil { model.snapshot?.online.isEmpty == true }
      // The mailbox stays without the folder, which is no reason to ask again.
      let asked = await store.searches
      for _ in 0..<2 { try await refresh() }
      #expect(await store.searches == asked)
      await worker.close(window)
    }

    // The folder goes before its history was ever read, so only the folder list tells.
    @Test func aMatchLeavesWithAFolderThatWasNeverRead() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await store.command("trip")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let model = InboxModel(workers: [worker])
      let observing = Task { await model.observe(profile: "personal", query: "Trip") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.online.count == 1 }
      try await store.command("purgeTravel")
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { model.snapshot?.online.isEmpty == true }
    }
  #endif

  // The first synchronization fails, but the server answers the search without one folder.
  @Test func aLimitedAnswerDoesNotHideAFailedFirstListing() async throws {
    let store = IMAPFixture()
    await store.loseFolder("Filed")
    await store.interruptRefresh()
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try? await worker.refresh()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread status") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(
        try #require(model.snapshot), asking: model.asking, connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    #expect(try status().canRetry)
    #expect(try status().notes.map(\.text) == [catalog.text("search.unavailable.failed")])
    await model.searchAgain(mailbox)
    try await waitUntil { try !status().searching && !status().canRetry }
    #expect(try status().notes.map(\.text) == [catalog.text("search.foldersSkipped")])
  }

  @Test func readingSavedMailDoesNotDelayTheServers() async throws {
    let gmail = Gmail(count: 1, account: UUID().uuidString)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    await gmail.saveBody("1", text: "Nothing here")
    let reading = Gate()
    defer { reading.open() }
    await gmail.beforeBody { try await reading.hold() }
    // The gate holds the search's read, not the check of the server's match.
    await gmail.beforeSearchReply { await reading.entered() }
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    // The list still reads as Searching.
    let waiting = try SearchStatus(
      #require(model.displayed), connections: [connection(worker, "a@example.org")],
      catalog: catalog)
    #expect(model.isSearch && waiting.searching && waiting.scope == "a@example.org")
    reading.open()
    try await waitUntil { model.snapshot?.coverage.first?.searchPending == false }
    #expect(model.snapshot?.online.count == 1)
    #expect(await gmail.searches == ["timetable"])
  }

  @Test func anAnswerWithOnlyMoreToAskForIsNotNoResults() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find([], more: true)
    let worker = await gmail.worker()
    try await worker.refresh()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "invoice") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    let status = try SearchStatus(
      #require(model.snapshot), connections: mailbox, catalog: catalog)
    #expect(!status.noResults && status.hasMore)
    await gmail.findNext(["1"])
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 1 }
  }

  // More from Mail Servers (#4574). The second page repeats a match of the first one.
  @Test func theNextPageJoinsTheListAroundTheOpenMessage() async throws {
    let first = Gmail(count: 4), second = Gmail(count: 1)
    await first.find(["4", "3"], more: true)
    await first.findNext(["3", "2", "1"])
    await second.find([])
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    let mailboxes = [
      connection(workers[0], "a@example.org"), connection(workers[1], "b@example.org"),
    ]
    let model = InboxModel(workers: workers)
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailboxes, catalog: catalog)
    }
    try await waitUntil { try model.snapshot?.online.count == 2 && !status().searching }
    #expect(try status().hasMore && !status().canRetry)
    let open = try #require(model.snapshot?.online.last)
    model.select(open.id)
    try await waitUntil { model.body != nil }
    let readings = model.readings

    let reply = Gate()
    defer { reply.open() }
    await first.beforeSearchReply { try? await reply.hold() }
    await model.searchMore()
    await reply.entered()
    // One request at a time, and the matches stay meanwhile.
    await model.searchMore()
    try await waitUntil { try status().searching }
    #expect(try !status().hasMore && model.snapshot?.online.count == 2)
    reply.open()
    try await waitUntil { model.snapshot?.online.map(\.id.message) == ["4", "3", "2", "1"] }
    #expect(try !status().hasMore && !status().searching)
    #expect(model.selection == open.id && model.selected != nil && model.readings == readings)
    #expect(await first.searchTokens == [nil, "more"])
    #expect(await second.searches.count == 1)

    // A server asked again sends both pages.
    await first.expire()
    try await workers[0].refresh()
    try await waitUntil { try await first.searches.count == 4 && !status().searching }
    #expect(model.snapshot?.online.map(\.id.message) == ["4", "3", "2", "1"])
  }

  // The other mailbox's first page failed, so it has no next page to ask for.
  @Test func aFailedNextPageKeepsItsPlaceBesideAnotherFailure() async throws {
    let first = Gmail(count: 2), second = Gmail(count: 1)
    await first.find(["2"], more: true)
    await first.findNext(["1"])
    await second.find(["1"])
    await second.failSearch(.unavailable)
    let workers = [await first.worker(), await second.worker()]
    for worker in workers { try await worker.refresh() }
    let mailboxes = [
      connection(workers[0], "a@example.org"), connection(workers[1], "b@example.org"),
    ]
    let model = InboxModel(workers: workers)
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailboxes, catalog: catalog)
    }
    let failed = MailboxProjection.Server.failed(.unavailable)
    try await waitUntil { model.snapshot?.coverage.map(\.server) == [.limited, failed] }
    #expect(try status().hasMore && status().canRetry)

    await first.failSearch(.unavailable)
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.map(\.server) == [failed, failed] }
    #expect(model.snapshot?.online.map(\.id.message) == ["2"])
    #expect(try status().notes.map(\.id) == [first.scope, second.scope])
    #expect(try status().hasMore && status().canRetry)

    await first.failSearch(nil)
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.map(\.server) == [.complete, failed] }
    #expect(model.snapshot?.online.map(\.id.message) == ["2", "1"])
    #expect(await first.searchTokens == [nil, "more", "more"])
    // The mailbox that failed was not asked, so it still says so.
    #expect(try status().notes.map(\.id) == [second.scope])
    #expect(try !status().hasMore && status().canRetry)
    #expect(await second.searches.count == 1)
  }

  // Gmail can refuse an old page for good, so Try Again starts from the first one.
  @Test func tryAgainAfterAFailedNextPageStartsOver() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2"], more: true)
    let worker = await gmail.worker()
    try await worker.refresh()
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    await gmail.failSearch(.unavailable)
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.unavailable) }
    await gmail.failSearch(nil)
    await gmail.find(["2", "1"])
    await model.searchAgain(mailbox)
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.map(\.id.message) == ["2", "1"])
    #expect(await gmail.searchTokens == [nil, "more", nil])
  }

  // Expired history asks the server again for both pages. The second one fails.
  @Test func aPageThatFailsWhenAskedAgainKeepsTheFirst() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2"], more: true)
    await gmail.findNext(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 2 }
    await gmail.failSearch(.unavailable, firstPage: false)
    await gmail.expire()
    try await worker.refresh()
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.unavailable) }
    #expect(model.snapshot?.online.map(\.id.message) == ["2"])
    #expect(model.snapshot?.coverage.first?.hasNextMatches == true)
    await gmail.failSearch(nil)
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.map(\.id.message) == ["2", "1"])
    #expect(await gmail.searchTokens == [nil, "more", nil, "more", "more"])
  }

  // The third page would lead back to the second one.
  @Test func aPageThatLeadsBackToAnEarlierOneFails() async throws {
    let gmail = Gmail(count: 3)
    await gmail.find(["3"], more: true)
    await gmail.findNext(["2"], then: "again")
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 2 }
    await gmail.findNext(["1"], then: "more")
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.unavailable) }
    #expect(model.snapshot?.online.map(\.id.message) == ["3", "2"])
    #expect(await gmail.searchTokens == [nil, "more", "again"])
  }

  @Test func aMailboxThatLocksDiscardsItsPages() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2"], more: true)
    await gmail.findNext(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    await model.searchMore()
    await reply.entered()
    await gmail.lock(true)
    reply.open()
    try await waitUntil { model.snapshot?.coverage.first?.failure == .locked }
    #expect(model.snapshot?.online.isEmpty == true)
    #expect(model.snapshot?.coverage.first?.hasNextMatches == false)
  }

  // The mailbox can be read again before the reply that found it locked arrives.
  @Test(arguments: [false, true])
  func aPageThatFindsTheMailboxLockedDiscardsTheOthers(askedAgain: Bool) async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2"], more: true)
    await gmail.findNext(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    if askedAgain {
      await model.searchMore()
      try await waitUntil { model.snapshot?.online.count == 2 }
    }
    await gmail.failSearch(.locked, firstPage: false)
    if askedAgain {
      await gmail.expire()
      try await worker.refresh()
    } else {
      await model.searchMore()
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.locked) }
    #expect(model.snapshot?.online.isEmpty == true)
    #expect(model.snapshot?.coverage.first?.hasNextMatches == false)
  }

  // Disconnecting discards both pages while they are asked for again, so only the first is asked for
  // after reconnecting.
  @Test func aReplacedSearchAsksForNoMorePages() async throws {
    let gmail = Gmail(count: 2)
    await gmail.find(["2"], more: true)
    await gmail.findNext(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 2 }
    let reply = Gate()
    defer { reply.open() }
    await gmail.beforeSearchReply { try? await reply.hold() }
    await gmail.expire()
    try await worker.refresh()
    await reply.entered()
    await gmail.useCache(true)
    try? await worker.refresh()
    try await waitUntil { model.snapshot?.coverage.first?.cacheOnly == true }
    await gmail.useCache(false)
    try await worker.refresh()
    try await waitUntil { await gmail.searchTokens.count == 4 }
    reply.open()
    try await waitUntil { await model.window?.replies[worker.scope] == 4 }
    #expect(await gmail.searchTokens == [nil, "more", nil, nil])
  }

  // An IMAP server pages through each folder's matches, and through the folders.
  @Test func theNextPageOfAnIMAPMailboxIsOlderMailAndMoreFolders() async throws {
    let store = IMAPFixture()
    await store.find(60)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    #expect(model.snapshot?.online.count == 50)
    #expect(try status().hasMore && status().notes.isEmpty)
    let first = await store.searched.map(\.folder)
    #expect(first.count == 50)
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.first?.server == .complete }
    #expect(model.snapshot?.online.count == 60)
    let second = await store.searched.dropFirst(50)
    #expect(Set(second.map(\.folder)).intersection(first) == ["INBOX"])
    #expect(second.last?.folder == "INBOX" && second.last?.below == 11)
    #expect(Set(first + second.map(\.folder)).count == 53)
  }

  // The first page has no bound, so it can hold the highest UID. A later page ends below its own.
  @Test func onlyALaterPageOfAnIMAPFolderHasAHighestUID() async throws {
    let store = IMAPFixture()
    await store.find(60, newest: .max)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    #expect(model.snapshot?.online.count == 50)
    #expect(model.snapshot?.online.contains { $0.message.id.contains(".\(UInt32.max).") } == true)
    await store.ignoreBound(true)
    await model.searchMore()
    try await waitUntil { model.snapshot?.coverage.first?.server == .failed(.unavailable) }
    #expect(model.snapshot?.online.count == 50)
    await store.ignoreBound(false)
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 60 }
  }

  @Test func theNextPageLeavesOutAFolderThatBecameTrash() async throws {
    let store = IMAPFixture()
    await store.find(60)
    await store.loseFolder("Saved")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    // The folder that could not be searched is named beside the button.
    let skipped = [catalog.text("search.foldersSkipped")]
    #expect(try status().hasMore && status().notes.map(\.text) == skipped)
    #expect(await !store.searched.contains { $0.folder == "Extra 50" })
    await store.mark("Extra 50", as: "\\Trash")
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 60 }
    let folders = await store.searched.map(\.folder)
    #expect(folders.contains("Extra 49") && !folders.contains("Extra 50"))
    #expect(try !status().hasMore && status().notes.map(\.text) == skipped)
  }

  @Test func theNextPageNamesAFolderThatCanNoLongerBeSelected() async throws {
    let store = IMAPFixture()
    await store.find(60)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let mailbox = [connection(worker, "a@example.org")]
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    func status() throws -> SearchStatus {
      SearchStatus(try #require(model.snapshot), connections: mailbox, catalog: catalog)
    }
    try await waitUntil { model.snapshot?.coverage.first?.server == .limited }
    #expect(try status().hasMore && status().notes.isEmpty)
    await store.mark("Extra 50", as: "\\Noselect")
    await model.searchMore()
    try await waitUntil { model.snapshot?.online.count == 60 }
    #expect(await !store.searched.contains { $0.folder == "Extra 50" })
    #expect(try status().notes.map(\.text) == [catalog.text("search.foldersSkipped")])
  }

  @Test func reconnectingDuringThePauseAsksOnce() async throws {
    let gmail = Gmail(count: 1)
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let pause = TypingPause()
    let observing = pause.during {
      Task { await model.observe(profile: "personal", query: "invoice") }
    }
    defer { observing.cancel() }
    try await waitUntil {
      model.snapshot?.coverage.first?.server == .searching && pause.began == 1
    }
    await gmail.useCache(true)
    try? await worker.refresh()
    try await waitUntil { model.snapshot?.coverage.first?.cacheOnly == true }
    await gmail.useCache(false)
    try await worker.refresh()
    // The mailbox pauses again. The search from before it disconnected is not sent.
    try await waitUntil { pause.began == 2 }
    pause.end()
    try await waitUntil { model.snapshot?.online.count == 1 }
    #expect(await gmail.searches == ["invoice"])
  }

  @Test func pinsSearchSavedMailAlone() async throws {
    let gmail = Gmail(count: 1)
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let pause = TypingPause()
    let observing = pause.during {
      Task { await model.observe(profile: "personal", view: .pins, query: "invoice") }
    }
    defer { observing.cancel() }
    try await waitUntil {
      guard let snapshot = model.snapshot else { return false }
      return SearchStatus(
        snapshot, connections: [connection(worker, "a@example.org")], catalog: catalog
      ).noResults
    }
    // Ending the search waits for every pause that it began.
    observing.cancel()
    await observing.value
    #expect(pause.began == 0)
    #expect(await gmail.searches.isEmpty)
  }
}
