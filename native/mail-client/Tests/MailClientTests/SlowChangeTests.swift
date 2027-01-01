import Foundation
import MailDomain
import Synchronization
import Testing

@testable import MailEngine
@testable import MailPresentation

// A change has two waits: this device saves it, then the provider replies. Only the first holds
// back the next command.
@MainActor @Suite(.hangLimit) struct SlowChangeTests {
  private let gmail = Gmail(count: 3)

  private func open(query: String = "", _ worker: MailboxWorker? = nil) async throws -> (
    InboxModel, Task<Void, Never>
  ) {
    await gmail.find([])
    let worker = if let worker { worker } else { await gmail.worker() }
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: query) }
    try await waitUntil { ids(model) == ["3", "2", "1"] }
    return (model, observing)
  }

  private func ids(_ model: InboxModel) -> [String]? { model.snapshot?.rows.map(\.message.id) }

  private func row(_ id: String, in model: InboxModel) throws -> MailboxProjection.Row {
    try #require(model.snapshot?.rows.first { $0.message.id == id })
  }

  private func holdSave() async -> Gate {
    let gate = Gate()
    await gmail.duringCommit { try? await gate.hold() }
    return gate
  }

  private func holdWrite() async -> Gate {
    let gate = Gate()
    await gmail.duringWrite { try? await gate.hold() }
    return gate
  }

  // Other commits overtake the next reads. The save itself, and the reads before it, are not.
  private func overtakeReadsAfterTheNextSave(
    _ worker: MailboxWorker, _ other: MailboxWorker.Row, in inbox: MailboxWorker.Inbox
  ) async {
    let commits = Mutex((count: 0, busy: true))
    await gmail.beforeRead {
      let next = commits.withLock { state -> Int? in
        guard !state.busy, state.count < 40 else { return nil }
        state.busy = true
        state.count += 1
        return state.count
      }
      guard let next else { return }
      do {
        try await worker.organize(next.isMultiple(of: 2) ? .unstar : .star, other, in: inbox)
      } catch {
        // The test can end the search whose read this is.
        if !Task.isCancelled { Issue.record(error) }
      }
      commits.withLock { $0.busy = false }
    }
    await gmail.duringCommit { commits.withLock { $0.busy = false } }
  }

  // Three commits in a row, each to another message, overtake the next reads.
  private func overtakeThreeReads(
    _ worker: MailboxWorker, _ other: MailboxWorker.Row, in inbox: MailboxWorker.Inbox
  ) async {
    let star: @Sendable (GmailAction) async -> Void = { action in
      do { try await worker.organize(action, other, in: inbox) } catch { Issue.record(error) }
    }
    await gmail.duringRead { [gmail] in
      await star(.star)
      await gmail.duringRead {
        await star(.unstar)
        await gmail.duringRead { await star(.star) }
      }
    }
  }

  // #4615: another change saved while the mailbox reads what to send is no failure to send. Each
  // case overtakes another of the reads that sending one Archive makes outside a commit.
  @Test(arguments: [0, 1, 3, 5]) func aSaveDuringTheSendIsNoFailure(earlierReads: Int) async throws
  {
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    let rows = try await worker.historyPage(0, in: inbox)
    let archived = try #require(rows.first { $0.message.id == "1" })
    let other = try #require(rows.first { $0.message.id == "2" })
    try await worker.organize(.archive, archived, in: inbox)
    await gmail.overtakeRead(after: earlierReads) {
      do { try await worker.organize(.star, other, in: inbox) } catch { Issue.record(error) }
    }
    try await worker.reconnect()
    #expect(await !gmail.state("1").contains("INBOX"))
    #expect(await gmail.state("2").contains("STARRED"))
    #expect(try await worker.read().1.pending?.isEmpty != false)
  }

  @Test(arguments: [false, true]) func savingShowsTheArchiveAtOnce(failing: Bool) async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let save = await holdSave()
    defer { save.open() }
    let next = try row("2", in: model)
    model.select(try row("1", in: model).id)
    let asked = ContinuousClock.now
    model.archive()
    #expect(ids(model) == ["3", "2"] && model.selection == nil)
    await save.entered()
    // No command runs on a list that is not saved yet, and none is offered.
    #expect(!model.canArchive(next) && !model.canTrash(next) && !model.canMarkRead(next))
    #expect(!model.canUndo && model.snapshot?.pending == 0)
    try await waitUntil { model.showsSaving }
    #expect(ContinuousClock.now - asked >= .milliseconds(300))
    #expect(await gmail.effects == 0)
    if failing { await gmail.failCommit() }
    save.open()
    try await waitUntil { !model.saving }
    #expect(!model.showsSaving && model.canArchive(next))
    if failing {
      #expect(ids(model) == ["3", "2", "1"] && model.actionFailed && !model.canUndo)
      #expect(await gmail.effects == 0)
    } else {
      try await waitUntil { await gmail.effects == 1 && model.canUndo }
      #expect(ids(model) == ["3", "2"] && !model.actionFailed)
    }
  }

  // The list returns beside the message while it saves, and to the message once that failed.
  @Test func aFailedArchiveKeepsTheReturnOfAStep() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let save = await holdSave()
    defer { save.open() }
    let rows = try #require(model.snapshot).rows
    model.step(to: rows[1].id)
    model.archive()
    await save.entered()
    #expect(try model.takeStep(in: #require(model.snapshot).rows) == rows[2].id)
    #expect(model.stepped.isEmpty)
    await gmail.failCommit()
    save.open()
    try await waitUntil { !model.saving && model.actionFailed }
    #expect(model.selection == rows[1].id)
    model.select(nil)
    #expect(model.takeStep(in: rows) == rows[1].id)
  }

  // A notification and a visit to Mailboxes both leave the list where the step was.
  @Test(arguments: [false, true])
  func leavingTheListEndsTheReturnOfAFailedArchive(notified: Bool) async throws {
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    let scene = MobileScene(
      connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
      drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
    let model = scene.inbox
    let observing = Task { await model.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { ids(model) == ["3", "2", "1"] }
    let rows = try #require(model.snapshot).rows
    let save = await holdSave()
    defer { save.open() }
    model.step(to: rows[1].id)
    model.archive()
    await save.entered()
    if notified {
      scene.receive(
        .message(
          account: "account", connection: gmail.scope.connection.id, epoch: "1", message: "missing")
      )
      #expect(scene.revealTask != nil)
    } else {
      scene.showsMailboxes = true
      scene.navigate(.inbox)
      #expect(!scene.showsMailboxes && scene.inbox === model)
    }
    #expect(model.stepped.isEmpty)
    await gmail.failCommit()
    save.open()
    try await waitUntil { !model.saving && model.actionFailed }
    #expect(model.selection == rows[1].id)
    model.select(nil)
    #expect(model.takeStep(in: rows) == nil)
  }

  // The palette's commands would act on a message that returned behind the Outbox.
  @Test(arguments: [false, true])
  func aFailedArchiveStaysClosedBehindTheOutbox(searching: Bool) async throws {
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    let vault = DeliveryFixture()
    _ = try await vault.admit()
    let outbox = vault.reopen()
    let scene = MobileScene(
      connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
      drafts: outbox.repository, outbox: outbox, catalog: InterfaceCatalog())
    let outgoing = try #require(scene.outgoing)
    await outgoing.reload()
    let model = scene.inbox
    let observing = Task { await model.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { ids(model) == ["3", "2", "1"] }
    if searching {
      scene.navigate(.outbox)
      scene.navigate(.search)
    }
    let save = await holdSave()
    defer { save.open() }
    model.select(try row("1", in: model).id)
    model.archive()
    await save.entered()
    if searching { scene.searching = false } else { scene.navigate(.outbox) }
    #expect(scene.shownOutbox === outgoing && scene.inbox === model)
    await gmail.failCommit()
    save.open()
    try await waitUntil { !model.saving && model.actionFailed }
    #expect(ids(model) == ["3", "2", "1"] && model.selection == nil)
  }

  @Test func savingShowsTheReadStateAtOnce() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let save = await holdSave()
    defer { save.open() }
    model.change(.toggleRead, try row("1", in: model).id)
    #expect(try !row("1", in: model).message.unread && model.unread == 2)
    await save.entered()
    save.open()
    try await waitUntil { await !gmail.state("1").contains("UNREAD") && !model.saving }
    #expect(try !row("1", in: model).message.unread && model.unread == 2)
  }

  @Test func theStarShowsAtOnceAndGoesBackIfRefused() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let id = try row("1", in: model).id
    model.select(id)
    #expect(try model.canStar(row("1", in: model)))
    for starred in [true, false] {
      let save = await holdSave()
      defer { save.open() }
      model.change(.star(starred), id)
      #expect(model.selected?.message.starred == starred && ids(model) == ["3", "2", "1"])
      await save.entered()
      save.open()
      try await waitUntil {
        await gmail.state("1").contains("STARRED") == starred && !model.saving
      }
      #expect(model.selected?.message.starred == starred && !model.actionFailed)
      #expect(model.confirmsChange && !model.offersUndo && model.lastChange == .star(starred))
    }
    let write = await holdWrite()
    defer { write.open() }
    model.change(.star(true), id)
    await write.entered()
    #expect(model.selected?.message.starred == true)
    // The refusal names its message and leaves the outcome of a later change alone, also of the same
    // message.
    model.change(.star(false), id)
    try await waitUntil { !model.saving && model.confirmsChange }
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    write.open()
    try await waitUntil { !model.notices.refusedStars.isEmpty && model.snapshot?.pending == 0 }
    #expect(model.confirmsChange && !model.actionFailed)
    #expect(model.selected?.message.starred == false)
    // Another refusal joins the one that nobody has read yet.
    let next = await holdWrite()
    defer { next.open() }
    model.change(.star(true), try row("2", in: model).id)
    await next.entered()
    try await waitUntil { model.confirmsChange }
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    next.open()
    try await waitUntil { model.notices.refusedStars.count == 2 }
    let refused = model.notices.refusedStars
    #expect(refused.map(\.message.id) == ["1", "2"] && refused.allSatisfy(\.starred))
    #expect(refused.allSatisfy { $0.scope == id.thread.scope } && !model.confirmsChange)
    for message in ["1", "2"] { #expect(await !gmail.state(message).contains("STARRED")) }
  }

  // Another change's reply can still be on its way, and its delivery then also sends the star.
  // A search reads the saved mail again before the outcome shows.
  @Test func aStarRefusedBeforeItsOutcomeShowsIsNotConfirmed() async throws {
    let (model, observing) = try await open(query: "is:unread")
    defer { observing.cancel() }
    let write = await holdWrite(), reading = Gate()
    defer { write.open(); reading.open() }
    model.change(.star(true), try row("2", in: model).id)
    await write.entered()
    try await waitUntil { model.confirmsChange }
    await gmail.duringCommit { [gmail] in
      await gmail.duringRead { try? await reading.hold() }
    }
    var announced = false
    model.change(.star(true), try row("1", in: model).id) { announced = true }
    await reading.entered()
    await gmail.duringWrite { [gmail] in
      await gmail.failWrite(GmailReply(status: 400, body: ""))
    }
    write.open()
    try await waitUntil { model.notices.refusedStars.map(\.message.id) == ["1"] }
    #expect(model.saving)
    reading.open()
    try await waitUntil { !model.saving && model.snapshot?.pending == 0 }
    #expect(!announced && !model.confirmsChange && !model.actionFailed)
  }

  @Test(arguments: [false, true], [SearchCoordinator.Action.star(true), .move("Label_1")])
  func aSearchDuringTheSaveStillConfirms(
    replacing: Bool, action: SearchCoordinator.Action
  ) async throws {
    let worker = await gmail.worker()
    var (model, observing) = try await open(worker)
    let save = await holdSave()
    defer { save.open() }
    var announced = false
    model.change(action, try row("1", in: model).id) { announced = true }
    await save.entered()
    observing.cancel()
    if replacing {
      let previous = model
      model = InboxModel(workers: [worker])
      model.keepUndo(of: previous)
    }
    let shown = model
    observing = Task { await shown.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil { shown.loadedQuery == "is:unread" }
    save.open()
    try await waitUntil { announced && model.confirmsChange }
    #expect(model.lastChange == action)
    let label = action == .star(true) ? "STARRED" : "Label_1"
    try await waitUntil { await gmail.state("1").contains(label) }
  }

  // Spam and Not Spam change the whole Thread, so none of it stays behind until the save.
  @Test func savingShowsSpamForTheWholeThread() async throws {
    await gmail.groupThreads()
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let save = await holdSave()
    defer { save.open() }
    model.change(.spam, try row("2", in: model).id)
    #expect(ids(model) == [])
    await save.entered()
    await gmail.failCommit()
    save.open()
    try await waitUntil { ids(model) == ["3", "2", "1"] && !model.saving && model.actionFailed }
  }

  // The new list reads saved mail only, so nothing else sends the change. It offers no command
  // until it shows the saved change. An edited search also replaces the model.
  @Test(arguments: [false, true])
  func aSearchDuringTheSaveStillSendsTheChange(replacing: Bool) async throws {
    let worker = await gmail.worker()
    var (model, observing) = try await open(worker)
    let save = Gate(), reading = Gate()
    defer { save.open(); reading.open() }
    await gmail.duringCommit { [gmail] in
      try? await save.hold()
      await gmail.beforeRead { try? await reading.hold() }
    }
    model.change(.archive, try row("1", in: model).id)
    await save.entered()
    observing.cancel()
    if replacing {
      let previous = model
      model = InboxModel(workers: [worker])
      model.keepUndo(of: previous)
    }
    let shown = model
    observing = Task { await shown.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil { shown.loadedQuery == "is:unread" }
    save.open()
    await reading.entered()
    // The fixed sleep only shows that the command keeps waiting for the list.
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.saving && ids(model) == ["3", "2", "1"])
    await gmail.beforeRead(nil)
    reading.open()
    try await waitUntil { !model.saving }
    #expect(ids(model) == ["3", "2"])
    try await waitUntil { await !gmail.state("1").contains("INBOX") && model.canUndo }
    #expect(await gmail.requests == 1)
  }

  enum Showing: CaseIterable { case sameList, search, otherMailbox }

  // Undo is used up by then, so nothing else says that the message stays where it is.
  @Test(arguments: [SearchCoordinator.Action.archive, .trash], Showing.allCases)
  func aRefusedUndoIsReported(
    of action: SearchCoordinator.Action, in showing: Showing
  ) async throws {
    let worker = await gmail.worker()
    var (model, observing) = try await open(worker)
    model.change(action, try row("1", in: model).id)
    try await waitUntil { model.canUndo && model.snapshot?.pending == 0 }
    let changed = await gmail.state("1")
    let write = await holdWrite()
    defer { write.open() }
    await gmail.failWrite(GmailReply(status: 400, body: ""))
    model.restore()
    await write.entered()
    try await waitUntil { !model.saving }
    #expect(!model.actionFailed)
    if showing != .sameList {
      observing.cancel()
      let other = Gmail(count: 1, account: gmail.scope.account.id)
      let previous = model
      model = InboxModel(workers: [showing == .search ? worker : await other.worker()])
      model.keepUndo(of: previous)
      model.notices = previous.notices
      let shown = model, query = showing == .search ? "is:unread" : ""
      observing = Task { await shown.observe(profile: "personal", query: query) }
      try await waitUntil { shown.snapshot != nil && shown.loadedQuery == query }
    }
    defer { observing.cancel() }
    write.open()
    try await waitUntil { model.actionFailed }
    #expect(await gmail.state("1") == changed && !changed.contains("INBOX"))
    #expect(!model.canUndo)
  }

  @Test func undoDoesNotWaitForTheReply() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let write = await holdWrite()
    defer { write.open() }
    model.change(.archive, try row("1", in: model).id)
    await write.entered()
    try await waitUntil { model.canUndo }
    #expect(ids(model) == ["3", "2"] && model.snapshot?.pending == 1 && !model.showsSaving)
    model.restore()
    try await waitUntil { ids(model) == ["3", "2", "1"] && !model.saving }
    #expect(await gmail.effects == 0)
    write.open()
    try await waitUntil { await gmail.effects == 2 && model.snapshot?.pending == 0 }
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(ids(model) == ["3", "2", "1"] && !model.actionFailed && !model.canUndo)
  }

  // The reply can also arrive while Undo checks whether it still applies.
  @Test func aReplyDuringTheUndoCheckKeepsTheUndo() async throws {
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    let first = try #require(
      try await window.project(.inboxes).rows.first { $0.message.id == "1" })
    let write = await holdWrite()
    defer { write.open() }
    try await window.select([first.id])
    let archived = try await window.apply(.archive)
    let sending = Task { await window.send(archived) }
    await write.entered()
    await gmail.duringRead {
      write.open()
      _ = await sending.value
    }
    let undone = try await window.undo()
    #expect(await gmail.effects == 1)
    #expect(undone.changed == 1 && undone.failures.isEmpty)
    #expect(await window.send(undone).isEmpty)
    #expect(await gmail.state("1").contains("INBOX"))
    await window.close()
  }

  @Test func severalCommitsDuringTheUndoCheckKeepTheUndo() async throws {
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    let other = try #require(
      try await worker.historyPage(0, in: inbox).first { $0.message.id == "3" })
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    let first = try #require(
      try await window.project(.inboxes).rows.first { $0.message.id == "1" })
    try await window.select([first.id])
    let archived = try await window.apply(.archive)
    #expect(await window.send(archived).isEmpty)
    let revision = try await worker.read().0.revision.number
    await overtakeThreeReads(worker, other, in: inbox)
    let undone = try await window.undo()
    // Three commits, and then the Undo.
    #expect(try await worker.read().0.revision.number == revision + 4)
    #expect(undone.changed == 1 && undone.failures.isEmpty)
    #expect(await window.send(undone).isEmpty)
    #expect(await gmail.state("1").contains("INBOX"))
    await window.close()
    await worker.close(inbox)
  }

  // A search lists rows at one saved revision, which the first reply replaces. `replying` lets
  // that reply arrive while the second change is being saved.
  @Test(arguments: ["", "is:unread"], [false, true])
  func aSecondArchiveDuringTheReplyRunsOnce(query: String, replying: Bool) async throws {
    let (model, observing) = try await open(query: query)
    defer { observing.cancel() }
    let write = await holdWrite()
    defer { write.open() }
    let second = try row("2", in: model)
    model.change(.archive, try row("1", in: model).id)
    await write.entered()
    try await waitUntil { model.canArchive(second) }
    let save = Gate()
    defer { save.open() }
    if replying { await gmail.duringCommit { try? await save.hold() } }
    model.change(.archive, second.id)
    #expect(ids(model) == ["3"])
    if replying {
      await save.entered()
      write.open()
      try await waitUntil { await gmail.effects == 1 && model.snapshot?.pending == 0 }
      #expect(model.saving)
      save.open()
    } else {
      try await waitUntil { model.canUndo && model.snapshot?.pending == 2 }
      #expect(await gmail.effects == 0)
      write.open()
    }
    try await waitUntil { await gmail.effects == 2 && model.snapshot?.pending == 0 }
    try await waitUntil { model.canUndo }
    #expect(await !gmail.state("1").contains("INBOX"))
    #expect(await !gmail.state("2").contains("INBOX"))
    #expect(ids(model) == ["3"] && !model.actionFailed)
    #expect(await gmail.requests == 2)
    // Undo belongs to the second.
    model.restore()
    try await waitUntil { await gmail.state("2").contains("INBOX") && ids(model) == ["3", "2"] }
    #expect(await !gmail.state("1").contains("INBOX"))
  }

  // A refusal saves twice. The second time can overtake the check that the first one replaced the
  // list, before the second Archive runs again.
  @Test func aRefusalDuringTheRetryCheckKeepsTheSecondArchive() async throws {
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    var shown: MailboxProjection?
    let observing = Task {
      try await window.observe(
        .inboxes, pins: { [] }, query: "is:unread", openResult: { nil }
      ) { list, _ in shown = list }
    }
    defer { observing.cancel() }
    func row(_ id: String) throws -> MailboxProjection.Row {
      try #require(shown?.rows.first { $0.message.id == id })
    }
    try await waitUntil { shown?.rows.count == 3 }
    let write = Gate(), labels = Gate()
    defer { write.open(); labels.open() }
    await gmail.duringWrite { [gmail] in
      try? await write.hold()
      await gmail.duringMetadata { try? await labels.hold() }
      await gmail.failWrite(GmailReply(status: 404, body: ""))
    }
    let first = try await window.apply(.archive, to: row("1"), removed: nil) {}
    let sending = Task { await window.send(first) }
    await write.entered()
    await window.settleActions(in: nil)
    let save = await holdSave()
    defer { save.open() }
    let second = try row("2")
    async let archive = window.apply(.archive, to: second, removed: nil) {}
    await save.entered()
    write.open()
    await labels.entered()
    await window.settleActions(in: nil)
    let settled = Mutex(false)
    // The refused save reads the mailbox first, and then the check does.
    await gmail.duringRead { [gmail] in
      await gmail.duringRead {
        labels.open()
        _ = await sending.value
        settled.withLock { $0 = true }
      }
    }
    save.open()
    let outcome = try await archive
    #expect(settled.withLock { $0 })
    #expect(outcome.changed == 1 && outcome.failures.isEmpty)
    #expect(await window.send(outcome).isEmpty)
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(await !gmail.state("2").contains("INBOX"))
  }

  // A search then closes the list that asked, and opens its own or, as when the person leaves the
  // mailbox, none.
  @Test(arguments: [false, true])
  func aReplyAfterASearchKeepsTheSecondArchive(opening: Bool) async throws {
    let worker = await gmail.worker()
    let (first, observing) = try await open(query: "is:unread", worker)
    defer { observing.cancel() }
    let write = await holdWrite()
    defer { write.open() }
    let second = try row("2", in: first)
    first.change(.archive, try row("1", in: first).id)
    await write.entered()
    try await waitUntil { first.canArchive(second) }
    let save = await holdSave()
    defer { save.open() }
    first.change(.archive, second.id)
    await save.entered()
    observing.cancel()
    await observing.value
    let next = InboxModel(workers: [worker])
    next.keepUndo(of: first)
    let searching = opening ? Task { await next.observe(profile: "personal", query: "in") } : nil
    defer { searching?.cancel() }
    if opening { try await waitUntil { next.loadedQuery == "in" } }
    write.open()
    try await waitUntil {
      let state = try await worker.read().1
      return await gmail.effects == 1 && state.pending?.isEmpty != false
    }
    #expect(first.saving)
    save.open()
    try await waitUntil { await gmail.effects == 2 && !first.saving }
    #expect(await !gmail.state("2").contains("INBOX"))
    #expect(await gmail.requests == 2)
    #expect(!first.actionFailed && !next.actionFailed)
    if opening { try await waitUntil { next.canUndo && ids(next)?.contains("2") == false } }
  }

  // Spam reads the whole Thread before it saves. The first reply can arrive during that read.
  // Without a model, nothing but the command reads the mailbox meanwhile.
  @Test func aReplyDuringTheThreadReadKeepsTheSpam() async throws {
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    var shown: MailboxProjection?
    let observing = Task {
      try await window.observe(.inboxes, pins: { [] }, openResult: { nil }) { list, _ in
        shown = list
      }
    }
    defer { observing.cancel() }
    func row(_ id: String) throws -> MailboxProjection.Row {
      try #require(shown?.rows.first { $0.message.id == id })
    }
    try await waitUntil { shown?.rows.count == 3 }
    let write = await holdWrite()
    defer { write.open() }
    let first = try await window.apply(.archive, to: row("1"), removed: nil) {}
    let sending = Task { await window.send(first) }
    await write.entered()
    await window.settleActions(in: nil)
    let recheck = Gate(), reads = Mutex(0)
    defer { recheck.open() }
    // The first read starts the scan and the second one checks that it is still current.
    await gmail.beforeRead {
      let read = reads.withLock { count in
        count += 1
        return count
      }
      if read == 2 { try? await recheck.hold() }
    }
    let second = try row("2")
    async let spam = window.apply(.spam, to: second, removed: nil) {}
    await recheck.entered()
    write.open()
    #expect(await sending.value.isEmpty)
    #expect(await gmail.effects == 1)
    recheck.open()
    let outcome = try await spam
    #expect(outcome.changed == 1 && outcome.failures.isEmpty)
    #expect(await window.send(outcome).isEmpty)
    #expect(await gmail.state("2").contains("SPAM"))
    #expect(await gmail.requests == 2)
  }

  // The replies to a long Thread's change can each overtake one read of the next Thread.
  @Test(arguments: [false, true])
  func manyRepliesDuringTheThreadReadKeepTheSpam(closed: Bool) async throws {
    let worker = await gmail.worker()
    let (model, observing) = try await open(worker)
    defer { observing.cancel() }
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let other = try #require(await updates.next()?.rows.first { $0.message.id == "1" })
    let check = Gate()
    defer { check.open() }
    let commits = Mutex((count: 0, busy: false)), holds = Mutex(closed)
    let second = try row("2", in: model).id
    await gmail.beforeRead {
      let first = holds.withLock { hold in
        defer { hold = false }
        return hold
      }
      if first { try? await check.hold() }
      let next = commits.withLock { state -> Int? in
        guard !state.busy, state.count < 60 else { return nil }
        state.busy = true
        state.count += 1
        return state.count
      }
      guard let next else { return }
      do {
        try await worker.organize(next.isMultiple(of: 2) ? .unstar : .star, other, in: inbox)
      } catch { Issue.record(error) }
      commits.withLock { $0.busy = false }
    }
    model.change(.spam, second)
    if closed {
      await check.entered()
      observing.cancel()
      await observing.value
      check.open()
    }
    try await waitUntil { await gmail.state("2").contains("SPAM") && !model.saving }
    #expect(commits.withLock { $0.count } == 60)
    #expect(!model.actionFailed)
    await worker.close(inbox)
  }

  // A new list reads each mailbox in turn. Replies in the first one can arrive while it reads the
  // next one, so the list is out of date before the command runs on it.
  @Test func repliesWhileTheNextMailboxLoadsKeepTheArchive() async throws {
    let other = Gmail(count: 1)
    await gmail.find([])
    await other.find([])
    let worker = await gmail.worker(), next = await other.worker()
    try await worker.refresh()
    try await next.refresh()
    let model = InboxModel(workers: [worker, next])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil {
      model.snapshot?.rows.count == 4
        && model.snapshot?.coverage.allSatisfy { $0.server == .complete } == true
    }
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let first = try #require(await updates.next()?.rows.first { $0.message.id == "1" })
    let id = try #require(
      model.snapshot?.rows.first { $0.id.thread.scope == worker.scope && $0.message.id == "2" }
    ).id
    let commits = Mutex(0), save = await holdSave()
    defer { save.open() }
    model.change(.archive, id)
    await save.entered()
    observing.cancel()
    await observing.value
    try await worker.organize(.star, first, in: inbox)
    await other.beforeRead {
      let count = commits.withLock { count in
        count += 1
        return count
      }
      guard count <= 12 else { return }
      do {
        try await worker.organize(count.isMultiple(of: 2) ? .star : .unstar, first, in: inbox)
      } catch { Issue.record(error) }
    }
    save.open()
    try await waitUntil { await !gmail.state("2").contains("INBOX") && !model.saving }
    #expect(commits.withLock { $0 } > 12)
    #expect(!model.actionFailed)
    await worker.close(inbox)
  }

  // Each reply to a long Thread's change can overtake one attempt to save the Undo.
  @Test func manyRepliesDuringTheUndoKeepIt() async throws {
    let gmail = gmail
    let worker = await gmail.worker()
    let (model, observing) = try await open(worker)
    defer { observing.cancel() }
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let other = try #require(await updates.next()?.rows.first { $0.message.id == "2" })
    model.change(.archive, try row("1", in: model).id)
    try await waitUntil {
      await gmail.effects == 1 && model.canUndo && model.snapshot?.pending == 0
    }
    let commits = Mutex(0)
    @Sendable func overtake() async {
      await gmail.duringCommit {
        let count = commits.withLock { count in
          count += 1
          return count
        }
        do {
          try await worker.organize(count.isMultiple(of: 2) ? .unstar : .star, other, in: inbox)
        } catch { Issue.record(error) }
        if count < 6 { await overtake() }
      }
    }
    await overtake()
    model.restore()
    try await waitUntil { await gmail.state("1").contains("INBOX") && !model.saving }
    #expect(commits.withLock { $0 } == 6 && !model.actionFailed)
    #expect(ids(model) == ["3", "2", "1"])
    await worker.close(inbox)
  }

  // A search reads its saved rows again after each commit. While commits overtake that read, the
  // list is still the one from before the change.
  @Test func aSearchWaitsForAListWithTheSavedChange() async throws {
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    var shown: MailboxProjection?
    let observing = Task {
      try await window.observe(.inboxes, pins: { [] }, query: "is:unread", openResult: { nil }) {
        list, _ in shown = list
      }
    }
    defer { observing.cancel() }
    try await waitUntil {
      shown?.rows.count == 3 && shown?.coverage.first?.searchPending == false
    }
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let other = try #require(await updates.next()?.rows.first { $0.message.id == "2" })
    await overtakeReadsAfterTheNextSave(worker, other, in: inbox)
    let row = try #require(shown?.rows.first { $0.message.id == "1" })
    let outcome = try await window.apply(.archive, to: row, removed: nil) {}
    #expect(outcome.changed == 1)
    await window.settleActions(in: worker.scope)
    #expect(shown?.rows.map(\.message.id) == ["3", "2"])
    // A read that still runs would change a message of the closed inbox.
    observing.cancel()
    _ = await observing.result
    await worker.close(inbox)
  }

  // The message open outside the list is looked up again after each commit. When other commits
  // overtake that lookup, its next command still waits for the saved read state. When the lookup
  // fails, the message stays open and offers no command until a later one succeeds.
  @Test(arguments: [false, true])
  func aCommandOnAHeldMessageWaitsForItsNewState(failing: Bool) async throws {
    await gmail.change(["1"], to: ["UNREAD"], event: "labelsRemoved")
    let worker = await gmail.worker()
    try await worker.refresh()
    let window = try SearchCoordinator(
      account: worker.scope.account, profile: "personal", workers: [worker])
    var shown: MailboxProjection?
    let observing = Task {
      try await window.observe(.inboxes, pins: { [] }, openResult: { nil }) {
        projection, _ in shown = projection
      }
    }
    defer { observing.cancel() }
    try await waitUntil { shown?.rows.count == 2 }
    let id = try #require(await window.hold("1", thread: false, in: worker.scope))
    let row = try #require(shown?.held.first { $0.id == id })
    #expect(row.message.unread && !row.found)
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let other = try #require(await updates.next()?.rows.first { $0.message.id == "2" })
    if failing {
      await gmail.duringCommit { [gmail] in await gmail.failReads(true) }
    } else {
      await overtakeReadsAfterTheNextSave(worker, other, in: inbox)
    }
    #expect(try await window.apply(.toggleRead, to: row, removed: nil) {}.changed == 1)
    await window.settleActions(in: worker.scope)
    if failing {
      #expect(shown?.held.first?.found == true)
      await gmail.failReads(false)
      await window.settleActions(in: worker.scope)
    }
    #expect(shown?.held.first?.message.unread == false && shown?.held.first?.found == false)
    await worker.close(inbox)
  }

  // Archive closes the reader, which held a message that the list does not show. The first reply
  // then replaces the list while the Archive is being saved.
  @Test func aReplyDuringTheSaveKeepsTheArchiveOfAMessageOutsideTheList() async throws {
    await gmail.find([])
    await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil { ids(model) == ["3", "2"] }
    let write = await holdWrite()
    defer { write.open() }
    model.change(.archive, try row("2", in: model).id)
    await write.entered()
    try await waitUntil { model.canUndo }
    #expect(await model.reveal("1", thread: false, in: worker.scope, since: model.selections))
    #expect(model.canArchive && ids(model) == ["3"])
    let save = await holdSave()
    defer { save.open() }
    model.archive()
    #expect(model.selection == nil)
    await save.entered()
    write.open()
    try await waitUntil { await gmail.effects == 1 && model.snapshot?.pending == 0 }
    save.open()
    try await waitUntil { await !gmail.state("1").contains("INBOX") && model.canUndo }
    #expect(!model.actionFailed && ids(model) == ["3"])
  }

  // The same for a mail server's match, which stays listed when the reader lets go of its saved copy.
  @Test func aReplyDuringTheSaveKeepsTheArchiveOfAMatch() async throws {
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let first = try #require(await updates.next()?.rows.first { $0.message.id == "2" })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "timetable") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    let write = await holdWrite()
    defer { write.open() }
    _ = try await worker.archive(first, in: inbox)
    let sending = Task { try await worker.reconnect() }
    await write.entered()
    try await waitUntil { model.snapshot?.pending == 1 }
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.canArchive }
    let save = await holdSave()
    defer { save.open() }
    model.archive()
    model.select(nil)
    await save.entered()
    write.open()
    try await sending.value
    try await waitUntil { model.snapshot?.pending == 0 }
    save.open()
    try await waitUntil { await !gmail.state("1").contains("INBOX") && model.canUndo }
    #expect(!model.actionFailed)
  }

  // Spam closes the reader, which held the saved copy of a mail server's match or a message outside
  // the list. The list then loses that copy, but none of the Thread returns during the save.
  @Test(arguments: [false, true])
  func spamOfASavedCopyHidesItsThreadDuringTheSave(matched: Bool) async throws {
    await gmail.groupThreads()
    await gmail.find(matched ? ["1", "2"] : [])
    if !matched { await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved") }
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let query = matched ? "timetable" : "is:unread"
    let observing = Task { await model.observe(profile: "personal", query: query) }
    defer { observing.cancel() }
    func listed() -> [String]? {
      model.snapshot.map { ($0.rows + $0.online).map(\.message.id).sorted() }
    }
    let before = matched ? ["1", "2"] : ["2", "3"]
    try await waitUntil { listed() == before }
    #expect(await model.reveal("1", thread: false, in: worker.scope, since: model.selections))
    let row = try #require(model.selected)
    #expect(model.canSpam(row))
    let save = await holdSave()
    defer { save.open() }
    model.change(.spam, row.id)
    #expect(listed() == [] && model.selection == nil)
    await save.entered()
    // Reading the list again once the reader has closed brings nothing back.
    await model.window?.settleActions(in: nil)
    #expect(model.saving && listed() == [])
    await gmail.failCommit()
    save.open()
    try await waitUntil { listed() == before && !model.saving && model.actionFailed }
  }

  // Only its open reader keeps a read message in an unread search, or shows one from outside the
  // list. The reader closes at once, but a failed save still returns the message.
  @Test(arguments: [false, true], [false, true])
  func aFailedSaveReturnsWhatOnlyItsReaderShowed(outside: Bool, leaving: Bool) async throws {
    if outside { await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved") }
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
    defer { observing.cancel() }
    try await waitUntil { ids(model) == (outside ? ["3", "2"] : ["3", "2", "1"]) }
    if outside {
      #expect(await model.reveal("1", thread: false, in: worker.scope, since: model.selections))
    } else {
      let row = try row("1", in: model)
      model.select(row.id)
      model.change(.toggleRead, row.id)
      try await waitUntil { await gmail.effects == 1 && model.snapshot?.pending == 0 }
      try await waitUntil { model.canArchive && ids(model) == ["3", "2", "1"] }
    }
    let shown = try #require(model.selection)
    let save = await holdSave()
    defer { save.open() }
    model.archive()
    #expect(model.selection == nil && ids(model) == ["3", "2"])
    await save.entered()
    // The list is read again once the reader has closed.
    await model.window?.settleActions(in: nil)
    let other = try row("2", in: model).id
    if leaving { model.select(other) }
    await gmail.failCommit()
    save.open()
    try await waitUntil { !model.saving && model.actionFailed }
    if leaving {
      #expect(model.selection == other)
      try await waitUntil { ids(model) == ["3", "2"] }
    } else {
      #expect(model.selection == shown && model.canArchive)
      #expect(ids(model) == (outside ? ["3", "2"] : ["3", "2", "1"]))
      try await waitUntil { model.body != nil }
    }
  }

  // Archive's own search can list an Inbox message that only the mail server matched. It is listed
  // where the search found it, so it leaves with the Inbox although Archive now holds it.
  @Test func aMatchLeavesThePlaceWhereItWasFoundAtOnce() async throws {
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task {
      await model.observe(profile: "personal", view: .unified(.archive), query: "timetable")
    }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    model.select(try #require(model.snapshot?.online.first).id)
    try await waitUntil { model.canArchive }
    let save = await holdSave()
    defer { save.open() }
    model.archive()
    #expect(model.snapshot?.online.isEmpty == true && model.selection == nil)
    await save.entered()
    save.open()
    try await waitUntil { await !gmail.state("1").contains("INBOX") && !model.saving }
    #expect(model.snapshot?.online.isEmpty == true && !model.actionFailed)
  }

  // Marking a message read ends its match of is:unread, unless it is open.
  @Test(arguments: [false, true])
  func markAsReadLeavesAnUnreadSearchAtOnce(opened: Bool) async throws {
    let (model, observing) = try await open(query: "is:unread")
    defer { observing.cancel() }
    let row = try row("1", in: model)
    if opened { model.select(row.id) }
    let save = await holdSave()
    defer { save.open() }
    let expected = opened ? ["3", "2", "1"] : ["3", "2"]
    model.change(.toggleRead, row.id)
    #expect(ids(model) == expected && model.unread == 2)
    await save.entered()
    save.open()
    try await waitUntil { await !gmail.state("1").contains("UNREAD") && !model.saving }
    #expect(ids(model) == expected && model.unread == 2 && !model.actionFailed)
  }

  // The same for a match that only Gmail found, once its reader closes.
  @Test func markAsReadEndsAnUnreadMatchWithItsReader() async throws {
    await gmail.find(["1"])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task {
      await model.observe(profile: "personal", view: .unified(.archive), query: "is:unread")
    }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.online.count == 1 }
    let match = try #require(model.snapshot?.online.first)
    model.select(match.id)
    try await waitUntil { model.selected.map(model.canMarkRead) == true }
    let save = await holdSave()
    defer { save.open() }
    model.change(.toggleRead, match.id)
    await save.entered()
    #expect(model.snapshot?.online.map(\.id) == [match.id])
    model.select(nil)
    try await waitUntil { model.snapshot?.online.isEmpty == true }
    #expect(model.saving)
    save.open()
    try await waitUntil { await !gmail.state("1").contains("UNREAD") && !model.saving }
    #expect(model.snapshot?.online.isEmpty == true && !model.actionFailed)
  }

  // A commit can also overtake the search for the saved copy itself.
  @Test func aCommitWhileTheSavedCopyIsFoundKeepsTheArchive() async throws {
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    var updates = inbox.snapshots.makeAsyncIterator()
    let other = try #require(await updates.next()?.rows.first { $0.message.id == "2" })
    let row = try #require(try await worker.located("1", thread: false, in: inbox))
    let window = try SearchCoordinator(
      account: gmail.scope.account, profile: "personal", workers: [worker])
    var shown: MailboxProjection?
    let observing = Task {
      try await window.observe(.pins, pins: { [] }, openResult: { nil }) { list, _ in
        shown = list
      }
    }
    defer { observing.cancel() }
    try await waitUntil { shown != nil }
    await window.settleActions(in: nil)
    let reads = Mutex(0)
    // The first read starts the scan and the second one checks that it is still current.
    await gmail.beforeRead { [gmail] in
      let read = reads.withLock { count in
        count += 1
        return count
      }
      guard read == 2 else { return }
      await gmail.beforeRead(nil)
      do { try await worker.organize(.star, other, in: inbox) } catch { Issue.record(error) }
    }
    let outcome = try await window.apply(.archive, to: row, removed: nil) {}
    #expect(reads.withLock { $0 } == 2)
    #expect(outcome.changed == 1 && outcome.failures.isEmpty)
    #expect(await window.send(outcome).isEmpty)
    #expect(await !gmail.state("1").contains("INBOX"))
    await worker.close(inbox)
  }

  enum Preparation: CaseIterable { case succeeds, fails, refusesThenFails }

  // Undo takes the change out of the queue before its first attempt. What waits behind it goes.
  // The labels are read a second time after a refusal, as when the message has become a Draft.
  @Test(arguments: Preparation.allCases)
  func undoWhileTheChangeIsPreparedIsNoFailure(preparation: Preparation) async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let check = Gate()
    defer { check.open() }
    let labels = await gmail.state("1")
    let hold: @Sendable () async throws(MailboxFailure) -> Void = {
      [gmail] () async throws(MailboxFailure) in
      try? await check.hold()
      await gmail.change(["1"], to: labels, event: "labelsRemoved")
      if preparation != .succeeds { throw .unavailable }
    }
    if preparation == .refusesThenFails {
      await gmail.duringMetadata { [gmail] () async throws(MailboxFailure) in
        await gmail.change(["1"], to: labels + ["DRAFT"], event: "labelsAdded")
        await gmail.duringMetadata(hold)
      }
    } else {
      await gmail.duringMetadata(hold)
    }
    model.change(.spam, try row("1", in: model).id)
    await check.entered()
    try await waitUntil { model.canUndo }
    model.restore()
    try await waitUntil { ids(model) == ["3", "2", "1"] && !model.saving }
    model.change(.archive, try row("2", in: model).id)
    try await waitUntil { model.canUndo }
    check.open()
    try await waitUntil { await gmail.effects == 1 && model.snapshot?.pending == 0 }
    #expect(await gmail.requests == 1)
    #expect(await gmail.state("1").contains("INBOX"))
    // The fixed sleep only shows that no failure follows.
    try await Task.sleep(for: .milliseconds(100))
    #expect(ids(model) == ["3", "1"] && !model.actionFailed)
  }

  // The failed preparation looks for its change in the queue, while other changes are saved.
  @Test func severalCommitsAfterAnUndoneChangeAreNoFailure() async throws {
    let worker = await gmail.worker()
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    let rows = try await worker.historyPage(0, in: inbox)
    let first = try #require(rows.first { $0.message.id == "1" })
    let other = try #require(rows.first { $0.message.id == "3" })
    let check = Gate()
    defer { check.open() }
    await gmail.duringMetadata { () async throws(MailboxFailure) in
      try? await check.hold()
      throw .unavailable
    }
    let spam = try #require(try await worker.organize(.spam, first, in: inbox))
    let sending = Task { try await worker.reconnect() }
    await check.entered()
    #expect(try await worker.undo(spam, in: inbox) == 1)
    let revision = try await worker.read().0.revision.number
    await overtakeThreeReads(worker, other, in: inbox)
    check.open()
    try await sending.value
    #expect(try await worker.read().0.revision.number >= revision + 3)
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(await gmail.state("3").contains("STARRED"))
    await worker.close(inbox)
  }

  @Test func aRefusalReturnsOnlyItsOwnMessage() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let write = Gate()
    defer { write.open() }
    await gmail.duringWrite { [gmail] in
      try? await write.hold()
      await gmail.failWrite(GmailReply(status: 404, body: ""))
    }
    model.change(.archive, try row("1", in: model).id)
    await write.entered()
    try await waitUntil { model.canUndo }
    model.change(.archive, try row("2", in: model).id)
    try await waitUntil { model.canUndo && model.snapshot?.pending == 2 }
    write.open()
    try await waitUntil { await gmail.effects == 1 && model.snapshot?.pending == 0 }
    try await waitUntil { ids(model) == ["3", "1"] }
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(await !gmail.state("2").contains("INBOX"))
    try await waitUntil { model.canUndo }
  }
}
