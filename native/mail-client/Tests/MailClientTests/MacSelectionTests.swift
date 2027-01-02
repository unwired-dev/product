#if os(macOS)
  import Foundation
  import MailDomain
  import SwiftUI
  import Synchronization
  import Testing

  @testable import MailEngine
  @testable import MailPresentation

  // #4436: one command changes every message picked in a Mac list, and one Undo reverses it.
  @MainActor @Suite(.hangLimit) struct MacSelectionTests {
    /// Keeps the account's Pins, and counts how often they are written.
    @MainActor private final class Pins: CollectionOperations {
      let account: MailboxScope.Account
      var document: String?
      var saves = 0
      var duringSave: (() async -> Void)?
      init(_ account: MailboxScope.Account) { self.account = account }
      func open(_ file: MailCollection) -> StoredPreferences { (saves, document) }
      func save(_ file: MailCollection, document: String, expected: Int) async -> Int {
        await duringSave?()
        self.document = document
        saves += 1
        return saves
      }
      func pull(_ file: MailCollection, known: [String]) -> (
        records: [CollectionRecord], unreadable: [String]
      ) { ([], []) }
      func push(
        _ file: MailCollection, id: String, version: Int, content: String, expected: Double?
      ) -> Double? { nil }
    }

    /// A window's All Inboxes over two Gmail mailboxes, or its Drafts and Outbox.
    @MainActor private final class Window {
      let gmails: [Gmail]
      private(set) var workers = [MailboxWorker]()
      let vault = DeliveryFixture()
      let inbox: MacInbox
      let outgoing: Outgoing
      var reminders = [Draft.ID: DraftReminder]()
      var questions = [Outgoing.Question](), opened = [Draft](), refused = [Draft]()
      var announced = [String]()
      var confirms = true
      /// How often another window would have been told to list Drafts and the Outbox again.
      var changes = 0
      let runtime: RefreshCoordinator
      private let suite = UUID().uuidString
      private(set) var observing: Task<Void, Never>?

      init(mailboxes: Int = 0) async throws {
        gmails = (0..<mailboxes).map { _ in Gmail(count: 2) }
        // One message is already read.
        await gmails.first?.deliver(
          "3", from: "Lena <lena@example.org>", subject: "Read", labels: ["INBOX"])
        var connections = [InboxConnection]()
        for gmail in gmails {
          let worker = await gmail.worker()
          try await worker.refresh()
          workers.append(worker)
          connections.append(InboxConnection(address: "pat@example.org", worker: worker) {})
        }
        var due: () -> [Draft.ID: DraftReminder] = { [:] }
        runtime = RefreshCoordinator(
          outbox: vault.reopen(), workers: [], hold: { _ in false }, release: {},
          route: { _ in nil }, reconcile: { _ in }, reminders: { _ in due() },
          notificationsAllowed: { true })
        let source = URL(filePath: #filePath).deletingLastPathComponent()
          .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
        let catalog = InterfaceCatalog(
          directory: source, defaults: try #require(UserDefaults(suiteName: suite)))
        catalog.override = "en"
        var open: (Draft) -> Void = { _ in }
        outgoing = Outgoing(profile: "personal", runtime: runtime, catalog: catalog) { open($0) }
        inbox = try #require(
          MacInbox(profile: "personal", connections: connections, outgoing: outgoing))
        due = { [weak self] in self?.reminders ?? [:] }
        open = { [weak self] in self?.opened.append($0) }
        outgoing.openRefused = { [weak self] draft, _ in self?.refused.append(draft) }
        outgoing.openNextRefused = { [weak self] next in
          if let (draft, _) = await next() { self?.refused.append(draft) }
        }
        runtime.outgoingChanged = { [weak self] in self?.changes += 1 }
        outgoing.announceSelected = { [weak self] in self?.announced.append($0) }
        inbox.announce = outgoing.announceSelected
        outgoing.confirm = { [weak self] in
          self?.questions.append($0)
          return self?.confirms == true
        }
        guard mailboxes > 0 else { return }
        observing = Task { [inbox] in await inbox.observe() }
        try await waitUntil { self.inbox.model.snapshot?.rows.count == mailboxes * 2 + 1 }
      }

      /// Every message's labels at Gmail.
      func labels() async -> [[Set<String>]] {
        var all = [[Set<String>]]()
        for gmail in gmails {
          var mailbox = [Set<String>]()
          for id in ["1", "2", "3"] { mailbox.append(Set(await gmail.state(id))) }
          all.append(mailbox)
        }
        return all
      }

      func settled() -> Bool { !inbox.model.saving && inbox.model.snapshot?.pending == 0 }

      func show(_ folder: Outgoing.Folder) async {
        outgoing.folder = folder
        await outgoing.reload()
      }

      /// Sends messages that all get `answer`.
      func send(
        _ subjects: [String], _ answer: Submission,
        from connection: MailboxScope.Connection.ID? = nil
      ) async throws {
        vault.answer = answer
        for subject in subjects {
          var draft = try vault.draft()
          draft.id = .unique()
          draft.subject = subject
          if let connection { draft.connection = connection }
          vault.time = max(vault.time, try await vault.admit(draft).sendAt + 1)
        }
        try await waitUntil {
          _ = try await self.vault.run()
          return try await self.vault.reopen().list(profile: "personal")
            .allSatisfy { ![.waiting, .queued].contains($0.state) }
        }
      }

      /// The list cannot be read once the next action ends, until `readable()`.
      func failReadsAfterAction(started: Bool = false) {
        vault.beforeRead = { [weak self] in
          guard let self else { return }
          let works = !outgoing.working.isEmpty
          failReadsAfterAction(started: started || works)
          if started && !works { throw DraftFailure.unavailable }
        }
      }

      func readable() async {
        vault.beforeRead = nil
        await outgoing.reload()
      }

      func pickAll(_ command: MacInbox.Command) {
        inbox.run(.selectAll)
        inbox.run(command)
      }

      func close() {
        observing?.cancel()
        runtime.retire()
        UserDefaults.standard.removePersistentDomain(forName: suite)
      }
    }

    @Test(arguments: [MacInbox.Command.archive, .delete])
    func oneUndoReversesAChangeAcrossMailboxes(command: MacInbox.Command) async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, model = inbox.model
      let before = await window.labels()
      inbox.run(.selectMessages)
      #expect(inbox.selectionCount == 0 && !inbox.allows(command))
      inbox.run(command)
      #expect(inbox.selectionCount == 0)
      inbox.run(.selectAll)
      #expect(inbox.selectionCount == 5 && inbox.allows(command) && !inbox.allows(.selectAll))
      #expect(inbox.selectionOffers == ["Archive", "Delete", "Mark as Read"])
      inbox.run(command)
      #expect(inbox.selectionCount == nil)
      try await waitUntil {
        await window.labels().joined().allSatisfy { !$0.contains("INBOX") } && inbox.allows(.undo)
          && window.settled()
      }
      #expect(model.lastSelection?.count == 5 && inbox.showsToast && !model.actionFailed)
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(!inbox.allows(.undo) && !model.actionFailed)
      #expect(model.snapshot?.rows.count == 5)
    }

    // Like one message's, this change has no Undo: choosing Mark as Unread reverses it.
    @Test func markAsReadPassesOverReadMessagesAndSaysHowManyItChanged() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, model = inbox.model
      for unread in [true, false] {
        inbox.run(.selectAll)
        #expect(inbox.hasUnread == unread)
        inbox.run(.toggleRead)
        // The toast leaves on its own, maybe before a busy machine has sent every change.
        try await waitUntil { inbox.showsToast && model.lastSelection?.count == (unread ? 4 : 5) }
        try await waitUntil {
          model.snapshot?.rows.allSatisfy { $0.message.unread != unread } == true
            && window.settled() && inbox.selectionCount == nil
        }
        #expect(model.lastSelection?.count == (unread ? 4 : 5))
        #expect(!inbox.allows(.undo) && !model.actionFailed)
      }
    }

    // Refresh can change the saved mailbox between the list and the command.
    @Test func aChangeOnAnOldListIsAskedAgain() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let before = await window.labels()
      await window.gmails[1].saveElsewhere()
      window.pickAll(.archive)
      try await waitUntil {
        await window.labels().joined().allSatisfy { !$0.contains("INBOX") }
          && window.inbox.allows(.undo) && window.settled()
      }
      #expect(window.inbox.model.lastSelection?.count == 5 && !window.inbox.model.actionFailed)
      window.inbox.run(.undo)
      try await waitUntil { await window.labels() == before }
    }

    // The change waits for the automatic read of the message that was open.
    @Test func aSearchThatClosesTheListKeepsTheChange() async throws {
      let gmail = Gmail(count: 3), worker = await gmail.worker()
      try await worker.refresh()
      let model = InboxModel(workers: [worker], readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 3 }
      let save = Gate()
      defer { save.open() }
      await gmail.duringCommit { try? await save.hold() }
      model.select(model.selectable[0])
      await save.entered()
      model.runSelecting(.selectAll)
      model.changeSelection(.archive)
      observing.cancel()
      await observing.value
      save.open()
      try await waitUntil {
        for id in ["1", "2", "3"] where await gmail.state(id).contains("INBOX") { return false }
        return !model.saving
      }
      #expect(model.lastSelection?.count == 3 && !model.actionFailed)
    }

    // The automatic read takes its message out of the search before the command runs.
    @Test(arguments: [SearchCoordinator.Action.archive, .trash])
    func aSearchForUnreadStillChangesTheMessageThatWasOpen(action: SearchCoordinator.Action)
      async throws
    {
      let gmail = Gmail(count: 3), worker = await gmail.worker()
      try await worker.refresh()
      let model = InboxModel(workers: [worker], readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 3 && model.loadedQuery == "is:unread" }
      let save = Gate()
      defer { save.open() }
      await gmail.duringCommit { try? await save.hold() }
      model.select(model.selectable[0])
      await save.entered()
      model.runSelecting(.selectAll)
      model.changeSelection(action)
      save.open()
      try await waitUntil {
        for id in ["1", "2", "3"] where await gmail.state(id).contains("INBOX") { return false }
        return !model.saving && model.canUndo
      }
      #expect(model.lastSelection?.count == 3 && !model.actionFailed)
      model.restore()
      try await waitUntil {
        for id in ["1", "2", "3"] where await !gmail.state(id).contains("INBOX") { return false }
        return !model.saving
      }
    }

    // New mail pushes the last picked message off the first page while the command waits.
    @Test func aMessagePushedOffTheFirstPageChangesWithTheOthers() async throws {
      let gmail = Gmail(count: 240), worker = await gmail.worker()
      try await worker.refresh()
      let model = InboxModel(workers: [worker], readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.isEmpty == false }
      let ids = [try #require(model.selectable.first), try #require(model.selectable.last)]
      try #require(model.selectable.count < 240)
      let save = Gate()
      defer { save.open() }
      await gmail.duringCommit { try? await save.hold() }
      model.select(ids[0])
      await save.entered()
      model.runSelecting(.selectMessages)
      for id in ids { model.toggle(id, extending: false) }
      model.changeSelection(.archive)
      await gmail.deliver("241", from: "Lena <lena@example.org>", subject: "New")
      try await worker.refresh()
      save.open()
      try await waitUntil {
        for id in ids where await gmail.state(id.message).contains("INBOX") { return false }
        return !model.saving && model.canUndo
      }
      #expect(!model.selectable.contains(ids[1]))
      #expect(model.lastSelection?.count == 2 && !model.actionFailed)
      model.restore()
      try await waitUntil {
        for id in ids where await !gmail.state(id.message).contains("INBOX") { return false }
        return !model.saving
      }
    }

    // The command reads saved mail for a message that the search lost, while the other mailbox has
    // just become readable.
    @Test func aMailboxUnlockedBeforeTheChangeIsStillFollowed() async throws {
      let gmails = [Gmail(count: 2), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      await gmails[1].lock(true)
      let model = InboxModel(workers: workers, readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 2 && model.loadedQuery == "is:unread" }
      let save = Gate()
      defer { save.open() }
      await gmails[0].duringCommit { try? await save.hold() }
      model.select(model.selectable[0])
      await save.entered()
      model.runSelecting(.selectAll)
      model.changeSelection(.archive)
      await gmails[1].lock(false)
      save.open()
      try await waitUntil { !model.saving && model.lastSelection?.count == 2 }
      try await waitUntil { model.snapshot?.rows.count == 2 }
      await gmails[1].deliver("3", from: "Lena <lena@example.org>", subject: "New")
      try await workers[1].refresh()
      try await waitUntil { model.snapshot?.rows.count == 3 }
    }

    /// Set in the task of a command, so that a fixture can tell its reads from the list's own.
    @TaskLocal nonisolated private static var commanding = false

    // The list changes while the command reads saved mail for what the search lost. In the second
    // case, the search has lost a message of each mailbox before the command starts.
    @Test(arguments: [false, true])
    func aListThatChangesDuringTheSavedReadLosesNoMessage(both: Bool) async throws {
      let gmails = (0..<3).map { _ in Gmail(count: 2) }
      var opened = [MailboxWorker]()
      for gmail in gmails {
        opened.append(await gmail.worker())
        try await opened.last?.refresh()
      }
      let workers = opened
      let model = InboxModel(workers: workers, readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal", query: "is:unread") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 6 && model.loadedQuery == "is:unread" }
      let ids = try gmails.map { gmail in
        try #require(model.selectable.first { $0.thread.scope == gmail.scope })
      }
      // The automatic read of the third mailbox holds the command back.
      let save = Gate()
      defer { save.open() }
      await gmails[2].duringCommit { try? await save.hold() }
      model.select(ids[2])
      await save.entered()
      model.runSelecting(.selectMessages)
      for id in ids[..<2] { model.toggle(id, extending: false) }
      Self.$commanding.withValue(true) { model.changeSelection(.archive) }
      // The list hides the picked messages already. New mail shows that it has read the mailbox.
      @Sendable func deliver(_ index: Int) async throws {
        await gmails[index].deliver("3", from: "Lena <lena@example.org>", subject: "New")
        try await workers[index].refresh()
        let scope = gmails[index].scope
        try await waitUntil {
          await model.snapshot?.rows.contains {
            $0.id.thread.scope == scope && $0.message.id == "3"
          } == true
        }
      }
      @Sendable func lose(_ index: Int) async throws {
        await gmails[index].change([ids[index].message], to: ["INBOX"], event: "labelsRemoved")
        try await deliver(index)
      }
      @Sendable func duringCommandRead(
        _ index: Int, _ action: @escaping @Sendable () async -> Void
      ) async {
        await gmails[index].duringRead {
          if Self.commanding { await action() } else { await duringCommandRead(index, action) }
        }
      }
      try await lose(0)
      if both {
        try await lose(1)
        let reads = Mutex(0)
        for index in 0..<2 {
          await duringCommandRead(index) {
            let second = reads.withLock { count in
              count += 1
              return count == 2
            }
            if second { await #expect(throws: Never.self) { try await deliver(2) } }
          }
        }
      } else {
        await duringCommandRead(0) { await #expect(throws: Never.self) { try await lose(1) } }
      }
      save.open()
      try await waitUntil { !model.saving && model.canUndo }
      #expect(model.lastSelection?.count == 2 && !model.actionFailed)
      for index in 0..<2 {
        try await waitUntil { await !gmails[index].state(ids[index].message).contains("INBOX") }
      }
    }

    // The edited search shows a new list, which says what the earlier one changed.
    @Test func anEditedSearchStillSaysHowManyWereMarkedAsRead() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox, save = Gate()
      defer { save.open() }
      await window.gmails[0].duringCommit { try? await save.hold() }
      window.pickAll(.toggleRead)
      await save.entered()
      let previous = inbox.model
      inbox.search("subject")
      window.observing?.cancel()
      await window.observing?.value
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { inbox.model.snapshot != nil }
      #expect(inbox.model !== previous)
      save.open()
      try await waitUntil { !inbox.model.saving && inbox.showsToast }
      #expect(inbox.model.lastSelection?.count == 2 && inbox.model.lastSelection?.unread == true)
      #expect(window.announced == ["Marked 2 Messages as Read"])
      #expect(!inbox.allows(.undo) && !inbox.model.actionFailed)
    }

    enum Unreadable: CaseIterable { case nothing, mailbox, olderPages, cached }

    // The new list has no scrolled pages of its own. A mailbox or page that it cannot read is not
    // one whose messages left.
    @Test(arguments: Unreadable.allCases)
    func aClosedListStillChangesEveryPickedMessage(unreadable: Unreadable) async throws {
      let gmails = [Gmail(count: 240), Gmail(count: 1)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: gmails[0].scope.account, profile: "personal", workers: workers)
      let shown = Set(try await list.project(.inboxes).rows.map(\.id))
      let saved = try await list.savedMail(.inboxes).rows
      let older = saved.filter { !shown.contains($0.id) }.suffix(3)
      try #require(older.count == 3)
      let rows = Array(older) + saved.filter { $0.id.thread.scope == workers[1].scope }
      await list.close()
      if unreadable == .mailbox { await gmails[1].lock(true) }
      if unreadable == .olderPages { await gmails[0].loseFiles(true) }
      if unreadable == .cached { await gmails[1].useCache(true) }
      let outcome = try await list.apply(.archive, to: rows) { _ in }
      #expect(outcome.hasUndo)
      switch unreadable {
      case .nothing: #expect(outcome.changed == 4 && outcome.failures.isEmpty)
      case .mailbox:
        #expect(outcome.changed == 3 && outcome.failures == [workers[1].scope: .locked])
      case .olderPages:
        #expect(outcome.changed == 1 && outcome.failures == [workers[0].scope: .unavailable])
      case .cached:
        #expect(outcome.changed == 3 && outcome.failures == [workers[1].scope: .unavailable])
      }
    }

    // Another window archives one of two picked messages, which both stay in Pins.
    @Test func aMailboxThatCannotMakeItsPartLeavesTheOthersTheirs() async throws {
      let gmails = [Gmail(count: 1), Gmail(count: 1)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: gmails[0].scope.account, profile: "personal", workers: workers)
      let pins = Set(try await list.project(.inboxes).rows.map(\.pin))
      let rows = try await list.project(.pins, pins: pins).rows
      await gmails[1].change(["1"], to: [], event: "labelsRemoved")
      try await workers[1].refresh()
      try #require(try await list.project(.pins, pins: pins).rows.count == 2)
      let outcome = try await list.apply(.archive, to: rows) { _ in }
      #expect(outcome.changed == 1 && outcome.failures == [workers[1].scope: .invalidated])
      #expect(outcome.hasUndo)
      await list.close()
    }

    // The automatic read of one picked message is still being sent, or was refused after this list
    // was read.
    @Test(arguments: [false, true])
    func markAsReadOutlastsARefusedAutomaticRead(settled: Bool) async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      let opened = try await list.readOpened(rows[0].id)
      _ = try await list.project(.inboxes)
      await gmail.failWrite(GmailReply(status: 400, body: ""))
      if settled { _ = await list.send(opened) }
      let outcome = try await list.apply(.toggleRead, to: rows) { _ in }
      #expect(outcome.changed == (settled ? 2 : 1) && outcome.failures.isEmpty)
      _ = await list.send(outcome)
      for id in ["1", "2"] { #expect(await !gmail.state(id).contains("UNREAD")) }
      await list.close()
    }

    private enum ReadRefusal: CaseIterable {
      case beforeClaim, duringClaim
      /// Another window has opened the message again meanwhile, and that read was refused too.
      case twice
      /// A search has closed the list, before or while it is read again.
      case closing, closingLater
    }

    // The list showed the message as read. Its automatic read is then refused before the command
    // asks for it, or while the command claims it.
    @Test(arguments: ReadRefusal.allCases)
    private func markAsReadIncludesAReadRefusedAfterItWasShown(_ refusal: ReadRefusal) async throws
    {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let id = try #require(try await list.project(.inboxes).rows.first).id
      let opened = try await list.readOpened(id)
      let shown = try await list.project(.inboxes), rows = shown.rows
      #expect(rows.map(\.message.unread) == [false, true])
      await gmail.failWrite(GmailReply(status: 400, body: ""))
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      if refusal == .beforeClaim {
        _ = await list.send(opened)
      } else {
        await gmail.duringRead {
          _ = await list.send(opened)
          if refusal == .twice {
            await #expect(throws: Never.self) {
              _ = try await other.project(.inboxes)
              let again = try await other.readOpened(id)
              await gmail.failWrite(GmailReply(status: 400, body: ""))
              _ = await other.send(again)
            }
          }
          if refusal == .closing { await list.close() }
          if refusal == .closingLater { await gmail.overtakeRead(after: 1) { await list.close() } }
        }
      }
      let outcome = try await list.apply(.toggleRead, to: rows, reads: shown.reads) { _ in }
      #expect(outcome.changed == 2 && outcome.failures.isEmpty)
      _ = await list.send(outcome)
      for id in ["1", "2"] { #expect(await !gmail.state(id).contains("UNREAD")) }
      await list.close()
      await other.close()
    }

    // The list shows that another device has read the message, which that device marks unread before
    // the command runs. An automatic read was refused before the list, or after it.
    @Test(arguments: [false, true])
    func markAsReadForgetsARefusalThatItsListNeverShowed(later: Bool) async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let id = try #require(try await list.project(.inboxes).rows.first).id
      func refuseRead() async throws {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        _ = await list.send(try await list.readOpened(id))
      }
      if !later { try await refuseRead() }
      await gmail.change([id.message], to: ["INBOX"], event: "labelsRemoved")
      try await worker.refresh()
      let shown = try await list.project(.inboxes)
      #expect(shown.rows.map(\.message.unread) == [false, true])
      await gmail.change([id.message], to: ["INBOX", "UNREAD"], event: "labelsAdded")
      try await worker.refresh()
      if later {
        _ = try await list.project(.inboxes)
        try await refuseRead()
      }
      let outcome = try await list.apply(
        .toggleRead, to: shown.rows, reads: shown.reads
      ) { _ in }
      #expect(outcome.changed == 1 && outcome.failures.isEmpty)
      _ = await list.send(outcome)
      for row in shown.rows {
        #expect(await gmail.state(row.id.message).contains("UNREAD") == (row.id == id))
      }
      await list.close()
    }

    // The first message's automatic read was refused. Another window opens it again while the
    // command claims the second one's, and Gmail refuses that read too.
    @Test func markAsReadClaimsASecondAutomaticReadOfTheSameMessage() async throws {
      let gmail = Gmail(count: 3), worker = await gmail.worker()
      try await worker.refresh()
      func open() throws -> SearchCoordinator {
        try SearchCoordinator(
          account: gmail.scope.account, profile: "personal", workers: [worker])
      }
      let list = try open(), other = try open()
      let ids = try await list.project(.inboxes).rows.map(\.id)
      let opened = try await list.readOpened(ids[0])
      _ = try await list.project(.inboxes)
      _ = try await list.readOpened(ids[1])
      let shown = try await list.project(.inboxes)
      #expect(shown.rows.map(\.message.unread) == [false, false, true])
      let write = Gate()
      defer { write.open() }
      await gmail.duringWrite {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        await gmail.duringWrite {
          try? await write.hold()
          await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
        }
      }
      let sending = Task { await list.send(opened) }
      await write.entered()
      await gmail.duringRead {
        await #expect(throws: Never.self) {
          _ = try await other.project(.inboxes)
          _ = try await other.readOpened(ids[0])
        }
      }
      let outcome = try await list.apply(.toggleRead, to: shown.rows, reads: shown.reads) { _ in }
      #expect(outcome.changed == 1 && outcome.failures.isEmpty)
      write.open()
      _ = await sending.value
      _ = await list.send(outcome)
      for id in ids { #expect(await !gmail.state(id.message).contains("UNREAD")) }
      await list.close()
      await other.close()
    }

    // Another window opens the first message while the command claims the second one's automatic
    // read. Gmail then refuses both automatic reads.
    @Test func markAsReadClaimsAReadThatStartsDuringAnotherClaim() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let model = InboxModel(workers: [worker], readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 2 }
      let first = model.selectable[0], second = model.selectable[1]
      let write = Gate()
      defer { write.open() }
      await gmail.duringWrite {
        try? await write.hold()
        await gmail.failWrite(GmailReply(status: 400, body: ""))
      }
      model.select(second)
      await write.entered()
      try await waitUntil { model.snapshot?.row(second)?.message.unread == false }
      _ = try await other.project(.inboxes)
      model.runSelecting(.selectAll)
      @Sendable func duringClaim(_ action: @escaping @Sendable () async -> Void) async {
        await gmail.duringRead {
          if Self.commanding { await action() } else { await duringClaim(action) }
        }
      }
      await duringClaim {
        await #expect(throws: Never.self) {
          _ = try await other.readOpened(first)
          try await waitUntil { await model.snapshot?.pending == 2 }
        }
      }
      Self.$commanding.withValue(true) { model.changeSelection(.toggleRead) }
      try await waitUntil {
        let pending = await worker.published?.pending ?? []
        return pending.count == 2 && pending.allSatisfy { $0.claimed == true }
      }
      // The repeated read of the second message goes first, and then the first one's.
      let refusals = Mutex(0)
      @Sendable func refuseNext() async {
        await gmail.duringWrite {
          let count = refusals.withLock { count in
            count += 1
            return count
          }
          if count == 2 { await gmail.failWrite(GmailReply(status: 400, body: "")) }
          if count < 2 { await refuseNext() }
        }
      }
      await refuseNext()
      write.open()
      try await waitUntil {
        refusals.withLock { $0 } == 2 && !model.saving && model.snapshot?.pending == 0
      }
      for id in ["1", "2"] { #expect(await !gmail.state(id).contains("UNREAD")) }
      #expect(!model.actionFailed)
      await other.close()
    }

    // Another window marks a picked message unread after this list showed it as read.
    @Test(arguments: [false, true])
    func markAsReadLeavesAMessageMarkedUnreadMeanwhile(listed: Bool) async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      await gmail.change(["2"], to: ["INBOX"], event: "labelsRemoved")
      try await worker.refresh()
      func open() throws -> SearchCoordinator {
        try SearchCoordinator(
          account: gmail.scope.account, profile: "personal", workers: [worker])
      }
      let list = try open(), other = try open()
      let rows = try await list.project(.inboxes).rows
      #expect(rows.map(\.message.unread) == [false, true])
      _ = try await other.project(.inboxes)
      let marked = try await other.apply(.toggleRead, to: [rows[0]]) { _ in }
      #expect(marked.changed == 1)
      _ = await other.send(marked)
      if listed { _ = try await list.project(.inboxes) }
      let outcome = try await list.apply(.toggleRead, to: rows) { _ in }
      #expect(outcome.changed == 1 && outcome.failures.isEmpty)
      _ = await list.send(outcome)
      #expect(await gmail.state("1").contains("UNREAD") == false)
      #expect(await gmail.state("2").contains("UNREAD"))
      await list.close()
      await other.close()
    }

    // The list already shows the open message as read.
    @Test func markAsReadIncludesAReadThatIsStillBeingSent() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let model = InboxModel(workers: [worker], readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 2 }
      let write = Gate()
      defer { write.open() }
      await gmail.duringWrite { try? await write.hold() }
      await gmail.failWrite(GmailReply(status: 400, body: ""))
      let open = try #require(model.selectable.first)
      model.select(open)
      await write.entered()
      try await waitUntil { model.snapshot?.row(open)?.message.unread == false }
      model.runSelecting(.selectAll)
      model.changeSelection(.toggleRead)
      try await waitUntil { model.snapshot?.pending == 2 }
      write.open()
      try await waitUntil {
        for id in ["1", "2"] where await gmail.state(id).contains("UNREAD") { return false }
        return !model.saving && model.snapshot?.pending == 0
      }
      #expect(!model.actionFailed)
    }

    // The rest of its mailbox is asked again on a newer list.
    @Test func aMessageThatWasNotClaimedStaysReported() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      _ = try await list.readOpened(rows[0].id)
      _ = try await list.project(.inboxes)
      await gmail.saveElsewhere()
      await gmail.failCommit()
      let outcome = try await list.apply(.toggleRead, to: rows) { _ in }
      #expect(outcome.changed == 1 && outcome.failures == [worker.scope: .unavailable])
      await list.close()
    }

    // Storage saves one mailbox's part, but its reply is lost. The mailbox can reconnect before the
    // worker has read what was saved.
    @Test(arguments: [false, true])
    func undoCoversAPartWhoseReplyWasLost(reconnects: Bool) async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, before = await window.labels()
      let gmail = window.gmails[1], worker = window.workers[1]
      await gmail.loseCommitReply()
      if reconnects {
        await gmail.duringCommit { await gmail.duringRead { try? await worker.reconnect() } }
      }
      window.pickAll(.archive)
      try await waitUntil {
        await window.labels().joined().allSatisfy { !$0.contains("INBOX") } && inbox.allows(.undo)
          && window.settled()
      }
      #expect(inbox.model.lastSelection?.count == 5 && !inbox.model.actionFailed)
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(inbox.model.snapshot?.rows.count == 5)
    }

    // Another window moves one of the messages while the reply is missing. Undo would return it.
    // Spam has its own Undo, which stays.
    @Test(arguments: [SearchCoordinator.Action.trash, .spam])
    func aNewerMoveEndsTheUndoOfAChangeWhoseReplyWasLost(newer: SearchCoordinator.Action)
      async throws
    {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      await gmail.loseCommitReply()
      await gmail.duringCommit {
        await gmail.duringRead {
          _ = try? await other.project(.pins, pins: [rows[0].pin])
          try? await other.select([rows[0].id])
          _ = try? await other.apply(newer)
        }
      }
      let outcome = try await list.apply(.archive, to: rows) { _ in }
      #expect(await worker.savedCoverage().pending == 3)
      #expect(outcome.changed == 2 && outcome.failures.isEmpty && !outcome.hasUndo)
      let kept = try? await other.undo()
      #expect(kept?.changed == (newer == .spam ? 1 : nil))
      #expect(await worker.savedCoverage().pending == (newer == .spam ? 2 : 3))
      await list.close()
      await other.close()
    }

    // The other window's move is saved, but that window does not know it yet.
    @Test func undoYieldsToANewerMoveWhoseReplyWasLost() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      #expect(try await list.apply(.archive, to: rows) { _ in }.hasUndo)
      _ = try await other.project(.pins, pins: [rows[0].pin])
      try await other.select([rows[0].id])
      await gmail.loseCommitReply()
      await gmail.duringCommit {
        await gmail.duringRead { _ = try? await list.undo() }
      }
      #expect(try await other.apply(.trash).changed == 1)
      #expect(await worker.savedCoverage().pending == 3)
      await list.close()
      await other.close()
    }

    // Gmail refuses one of the messages only after the change was saved and confirmed.
    @Test(arguments: [MacInbox.Command.archive, .delete, .toggleRead])
    func aRefusalByTheProviderEndsTheConfirmation(command: MacInbox.Command) async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      await window.gmails[1].failWrite(GmailReply(status: 400, body: ""))
      window.pickAll(command)
      try await waitUntil { window.inbox.model.actionFailed && window.settled() }
      #expect(!window.inbox.showsToast)
    }

    // Gmail refuses one mailbox's part while the other one is still being saved.
    @Test func aRefusalBeforeTheChangeIsSavedLeavesItUnannounced() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let saves = [Gate(), Gate()], (started, entries) = AsyncStream.makeStream(of: Int.self)
      defer { saves.forEach { $0.open() } }
      for (index, gmail) in window.gmails.enumerated() {
        await gmail.duringCommit {
          entries.yield(index)
          try? await saves[index].hold()
        }
      }
      var order = started.makeAsyncIterator()
      window.pickAll(.archive)
      let first = try #require(await order.next())
      await window.gmails[first].failWrite(GmailReply(status: 400, body: ""))
      saves[first].open()
      let second = try #require(await order.next())
      try await waitUntil {
        try? await window.workers[first].reconnect()
        return window.inbox.model.actionFailed
      }
      #expect(first != second && window.inbox.model.saving)
      saves[second].open()
      try await waitUntil { window.settled() }
      #expect(window.announced.isEmpty && !window.inbox.showsToast)
    }

    // Another client deleted one of them for good, which the list does not show yet.
    // So is every message picked in the second mailbox.
    @Test(arguments: [1, 2])
    func undoReturnsTheOthersWhenOneIsGone(mailboxes: Int) async throws {
      let window = try await Window(mailboxes: mailboxes)
      defer { window.close() }
      let inbox = window.inbox, gmail = window.gmails[0]
      await gmail.change(["1"], to: nil, event: "messagesDeleted")
      await window.gmails.dropFirst().first?.change(
        ["1", "2"], to: nil, event: "messagesDeleted")
      window.pickAll(.delete)
      try await waitUntil {
        for id in ["2", "3"] where await !gmail.state(id).contains("TRASH") { return false }
        return window.settled()
      }
      #expect(inbox.allows(.undo) && !inbox.model.actionFailed)
      inbox.run(.undo)
      try await waitUntil {
        for id in ["2", "3"] where await !gmail.state(id).contains("INBOX") { return false }
        return window.settled() && inbox.model.snapshot?.rows.count == 2
      }
      #expect(await gmail.state("1").isEmpty && !inbox.model.actionFailed)
    }

    // The second mailbox finds that only while Undo reads it, before or after it was asked.
    @Test(arguments: [0, 1])
    func undoReturnsTheOthersWhenOneIsFoundGoneMeanwhile(reads: Int) async throws {
      let gmails = [Gmail(count: 2), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: gmails[0].scope.account, profile: "personal", workers: workers)
      let rows = try await list.project(.inboxes).rows
      await gmails[1].change(["1", "2"], to: nil, event: "messagesDeleted")
      #expect(try await list.apply(.trash, to: rows) { _ in }.hasUndo)
      await gmails[1].overtakeRead(after: reads) { [worker = workers[1]] in
        try? await worker.reconnect()
      }
      let outcome = try await list.undo()
      #expect(outcome.changed == 2 && outcome.failures.isEmpty && !outcome.hasUndo)
      _ = await list.send(outcome)
      for id in ["1", "2"] {
        #expect(await gmails[0].state(id).contains("INBOX"))
        #expect(await gmails[1].state(id).isEmpty)
      }
      await list.close()
    }

    // A check whether Undo is offered finds the first mailbox empty after Undo asked it.
    @Test func undoReturnsTheOthersWhenAnotherCheckFindsOneGone() async throws {
      let gmails = [Gmail(count: 2), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: gmails[0].scope.account, profile: "personal", workers: workers)
      let rows = try await list.project(.inboxes).rows
      #expect(try await list.apply(.trash, to: rows) { _ in }.hasUndo)
      // Each mailbox holds its next read. The check takes the first one's and Undo the other's.
      let reads = [Gate(), Gate()], (asked, entries) = AsyncStream.makeStream(of: Int.self)
      defer { reads.forEach { $0.open() } }
      for (index, gmail) in gmails.enumerated() {
        await gmail.duringRead {
          entries.yield(index)
          try? await reads[index].hold()
        }
      }
      var order = asked.makeAsyncIterator()
      let check = Task { await list.canUndo() }
      let first = try #require(await order.next())
      let undo = Task { try await list.undo() }
      let second = try #require(await order.next())
      await gmails[first].change(["1", "2"], to: nil, event: "messagesDeleted")
      try await workers[first].reconnect()
      reads[first].open()
      _ = await check.value
      reads[second].open()
      let outcome = try await undo.value
      #expect(first != second && outcome.changed == 2 && outcome.failures.isEmpty)
      _ = await list.send(outcome)
      for id in ["1", "2"] {
        #expect(await gmails[second].state(id).contains("INBOX"))
        #expect(await gmails[first].state(id).isEmpty)
      }
      await list.close()
    }

    // The automatic read and the other window's change are both sent while the command claims the
    // read.
    @Test func markAsReadLeavesAMessageMarkedUnreadWhileItsReadIsClaimed() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      func open() throws -> SearchCoordinator {
        try SearchCoordinator(
          account: gmail.scope.account, profile: "personal", workers: [worker])
      }
      let list = try open(), other = try open()
      let id = try #require(try await list.project(.inboxes).rows.first).id
      let opened = try await list.readOpened(id)
      let shown = try await list.project(.inboxes), rows = shown.rows
      #expect(rows.map(\.message.unread) == [false, true])
      let listed = try #require(try await other.project(.inboxes).row(id))
      #expect(try await other.apply(.toggleRead, to: [listed]) { _ in }.changed == 1)
      await gmail.duringRead { _ = await list.send(opened) }
      let outcome = try await list.apply(.toggleRead, to: rows, reads: shown.reads) { _ in }
      #expect(outcome.changed == 1 && outcome.failures.isEmpty)
      _ = await list.send(outcome)
      for row in rows {
        #expect(await gmail.state(row.id.message).contains("UNREAD") == (row.id == id))
      }
      await list.close()
      await other.close()
    }

    // One mailbox saves its part before the list closes. The other one follows on a new list.
    @Test func oneUndoCoversAChangeThatNeedsANewList() async throws {
      let gmails = [Gmail(count: 2), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: gmails[0].scope.account, profile: "personal", workers: workers)
      let rows = try await list.project(.inboxes).rows
      await gmails[1].saveElsewhere()
      let outcome = try await list.apply(.archive, to: rows) { _ in }
      #expect(outcome.changed == 4 && outcome.failures.isEmpty && outcome.hasUndo)
      #expect(await list.send(outcome).isEmpty)
      _ = await list.send(try await list.undo())
      for gmail in gmails {
        for id in ["1", "2"] { #expect(await gmail.state(id).contains("INBOX")) }
      }
      await list.close()
    }

    // One mailbox's storage refuses its part. Undo reverses the part that went through.
    @Test func aMailboxThatRefusesLeavesTheOthersTheirUndo() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, before = await window.labels()
      await window.gmails[1].failCommit()
      window.pickAll(.archive)
      try await waitUntil {
        await window.labels()[0].allSatisfy { !$0.contains("INBOX") } && inbox.allows(.undo)
          && window.settled()
      }
      #expect(inbox.model.lastSelection?.count == 3 && inbox.model.actionFailed)
      #expect(await window.labels()[1] == before[1])
      #expect(inbox.model.snapshot?.rows.count == 2)
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(inbox.model.snapshot?.rows.count == 5)
    }

    // Storage refuses all of the next change. Undo still reverses the one before it.
    @Test func aChangeThatFailsCompletelyKeepsTheUndoBeforeIt() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox, before = await window.labels()
      let first = try #require(inbox.model.snapshot?.rows.first)
      inbox.model.change(.archive, first.id)
      try await waitUntil { inbox.allows(.undo) && window.settled() }
      #expect(inbox.model.snapshot?.rows.count == 2)
      await window.gmails[0].failCommit()
      window.pickAll(.archive)
      try await waitUntil {
        inbox.model.actionFailed && window.settled() && inbox.allows(.undo)
      }
      #expect(inbox.model.snapshot?.rows.count == 2)
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(inbox.model.snapshot?.rows.count == 3)
    }

    // Storage saves the next change, but says so only later. Undo must not reverse the one before it.
    @Test func aChangeThatIsConfirmedLateEndsTheUndoBeforeIt() async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      let first = try await list.apply(.archive, to: [rows[0]]) { _ in }
      #expect(first.hasUndo)
      _ = await list.send(first)
      let left = try await list.project(.inboxes).rows
      await gmail.duringCommit {
        await gmail.loseCommitReply()
        await gmail.failReads(true)
      }
      let outcome = try await list.apply(.archive, to: left) { _ in }
      #expect(outcome.changed == 0 && outcome.failures == [worker.scope: .unavailable])
      await gmail.failReads(false)
      try await worker.reconnect()
      for row in rows { #expect(await !gmail.state(row.message.id).contains("INBOX")) }
      await #expect(throws: MailboxFailure.self) { try await list.undo() }
      await list.close()
    }

    // One mailbox saves its part, but says so only later. Undo must not return only the other's.
    @Test func aPartThatIsConfirmedLateLeavesNoUndo() async throws {
      let gmails = [Gmail(count: 1), Gmail(count: 1)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: gmails[0].scope.account, profile: "personal", workers: workers)
      let rows = try await list.project(.inboxes).rows, late = gmails[1]
      await late.duringCommit {
        await late.loseCommitReply()
        await late.failReads(true)
      }
      let outcome = try await list.apply(.archive, to: rows) { _ in }
      #expect(outcome.changed == 1 && !outcome.hasUndo)
      #expect(outcome.failures == [workers[1].scope: .unavailable])
      _ = await list.send(outcome)
      await late.failReads(false)
      try await workers[1].reconnect()
      for gmail in gmails { #expect(await !gmail.state("1").contains("INBOX")) }
      await #expect(throws: MailboxFailure.self) { try await list.undo() }
      await list.close()
    }

    enum Follower { case change, sendsOne, sendsAll }

    // One mailbox loses the reply to its save, and another device saves over it. Once that device
    // has sent all of the change, nothing shows that it was saved.
    @Test(arguments: [Follower.change, .sendsOne, .sendsAll])
    func aPartThatAnotherSaveFollowsIsNotTakenForRefused(_ follower: Follower) async throws {
      let gmails = [Gmail(count: 2), Gmail(count: 3)], late = gmails[1]
      let sent = follower == .sendsAll
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      let list = try SearchCoordinator(
        account: late.scope.account, profile: "personal", workers: workers)
      let device = await late.worker()
      let other = try SearchCoordinator(
        account: late.scope.account, profile: "personal", workers: [device])
      let rows = try await list.project(.inboxes).rows.filter { $0.message.id != "3" }
      try #require(rows.count == 4)
      await late.duringCommit {
        await late.loseCommitReply()
        await late.beforeRead { () async throws(MailboxFailure) in
          await late.beforeRead(nil)
          guard follower == .change else {
            if !sent { await late.beforeReply { await late.failWrites(1) } }
            try? await device.reconnect()
            throw .unavailable
          }
          await #expect(throws: Never.self) {
            _ = await device.savedInbox()
            let left = try await other.project(.inboxes).rows
            _ = try await other.apply(.toggleRead, to: left) { _ in }
          }
          await late.duringRead { await late.failReads(true) }
        }
      }
      let outcome = try await list.apply(.archive, to: rows) { _ in }
      await late.failReads(false)
      #expect(outcome.hasUndo == !sent && outcome.changed == (sent ? 2 : 4))
      #expect(outcome.failures == (sent ? [workers[1].scope: .unavailable] : [:]))
      _ = await list.send(outcome)
      for gmail in gmails {
        for id in ["1", "2"] { #expect(await !gmail.state(id).contains("INBOX")) }
      }
      if sent {
        await #expect(throws: MailboxFailure.self) { try await list.undo() }
      } else {
        _ = await list.send(try await list.undo())
        for gmail in gmails {
          for id in ["1", "2"] { #expect(await gmail.state(id).contains("INBOX")) }
        }
      }
      await list.close()
      await other.close()
    }

    // Another device sends the change and finds the first message already gone. With `unconfirmed`,
    // the reply to the save is lost too, and that device stops before the second message.
    @Test(arguments: [false, true])
    func aMessageThatAnotherDeviceFindsGoneLeavesTheOthersTheirUndo(unconfirmed: Bool) async throws
    {
      let store = IMAPFixture(account: "account")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let device = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      await store.allowMoves()
      await store.present("<second@example.org>", uid: 4)
      try await worker.refresh(allowBackfill: { false })
      let list = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      try #require(rows.map(\.message.id) == ["7.4.INBOX", "7.3.INBOX"])
      await store.expunge(4, in: "INBOX")
      if unconfirmed {
        await store.loseCommitReply(unreadable: true) {
          await store.beforeRequest { request in
            if case .flags([3]) = request { throw MailboxFailure.unavailable }
          }
          try? await device.reconnect()
          await store.beforeRequest { _ in }
        }
      }
      let outcome = try await list.apply(.trash, to: rows) { _ in }
      #expect(outcome.changed == 2 && outcome.failures.isEmpty)
      if !unconfirmed { try await device.reconnect() }
      _ = await list.send(outcome)
      #expect(await store.moved == ["3 INBOX -> Bin"])
      _ = await list.send(try await list.undo())
      #expect(await store.moved == ["3 INBOX -> Bin", "5 Bin -> INBOX"])
      await list.close()
    }

    // Another device finds the first message gone after Undo was offered. Its save comes before Undo
    // reads the document, or with `conflicts` between that read and the save of the Undo.
    @Test(arguments: [false, true])
    func aMessageFoundGoneDuringUndoLeavesTheOthersTheirUndo(conflicts: Bool) async throws {
      let store = IMAPFixture(account: "account")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let device = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      await store.allowMoves()
      await store.present("<second@example.org>", uid: 4)
      try await worker.refresh(allowBackfill: { false })
      let list = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      try #require(rows.map(\.message.id) == ["7.4.INBOX", "7.3.INBOX"])
      #expect(try await list.apply(.trash, to: rows) { _ in }.changed == 2)
      await store.expunge(4, in: "INBOX")
      await store.beforeRequest { request in
        if case .flags([3]) = request { throw MailboxFailure.unavailable }
      }
      let pending = Mutex<[Int]>([])
      @Sendable func settle() async {
        try? await device.reconnect()
        let count = try? IMAPState.decode(await store.read().document).pending?.count
        pending.withLock { $0.append(count ?? 0) }
      }
      await store.duringRead {
        if conflicts { await store.duringRead(settle) } else { await settle() }
      }
      let undone = try await list.undo()
      #expect(pending.withLock { $0 } == [1])
      #expect(undone.changed == 1 && undone.failures.isEmpty && !undone.hasUndo)
      await store.beforeRequest { _ in }
      _ = await list.send(undone)
      #expect(await store.moved.isEmpty)
      #expect(try await list.project(.inboxes).rows.map(\.message.id) == ["7.3.INBOX"])
      await list.close()
    }

    // The connection drops once the first message has left its folder. Its copy is then marked for
    // deletion, or its folder is renumbered, so nothing shows whether Trash still has it.
    @Test(arguments: [false, true])
    func aMessageWhoseCopyIsUncertainIsReported(renumbered: Bool) async throws {
      let store = IMAPFixture(account: "account")
      await store.useCopy()
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      await store.allowMoves()
      await store.present("<second@example.org>", uid: 4)
      try await worker.refresh(allowBackfill: { false })
      let list = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [worker])
      let rows = try await list.project(.inboxes).rows
      try #require(rows.map(\.message.id) == ["7.4.INBOX", "7.3.INBOX"])
      let reports = Mutex<[MailboxScope]>([])
      let outcome = try await list.apply(.trash, to: rows) { scope in
        reports.withLock { $0.append(scope) }
      }
      _ = await list.send(outcome)
      #expect(await store.changes == ["copy", "delete 4"])
      await store.expunge(4, in: "INBOX")
      if renumbered {
        await store.resetTrash()
      } else {
        await store.setFlags(["\\Deleted"], in: "Bin", uid: 20)
      }
      try await worker.reconnect()
      #expect(reports.withLock { $0 } == [worker.scope])
      let moved = try IMAPState.decode(await store.read().document).relocations
      #expect(moved?.map(\.from) == ["7.3.INBOX"])
      let undone = try await list.undo()
      #expect(undone.changed == 1 && undone.failures.isEmpty)
      _ = await list.send(undone)
      #expect(try IMAPState.decode(await store.read().document).pending?.isEmpty != false)
      #expect(
        await store.changes == [
          "copy", "delete 4", "copy", "delete 3", "expunge 3", "copy", "delete 21", "expunge 21",
        ])
      #expect(reports.withLock { $0.count } == 1)
      await list.close()
    }

    // The mailbox can only be read by the time the change would be saved, so it was not.
    @Test func aChangeThatNeverReachedStorageKeepsTheUndoBeforeIt() async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      _ = await list.send(try await list.apply(.archive, to: [rows[0]]) { _ in })
      let left = try await list.project(.inboxes).rows
      await gmail.useCache(true)
      let outcome = try await list.apply(.archive, to: left) { _ in }
      #expect(outcome.changed == 0 && outcome.failures == [worker.scope: .unavailable])
      await gmail.useCache(false)
      _ = await list.send(try await list.undo())
      for row in rows { #expect(await gmail.state(row.message.id).contains("INBOX")) }
      await list.close()
    }

    // One mailbox's storage refuses the Undo. The toast would still count what the other returned.
    @Test func anUndoOfOnlyOneMailboxEndsTheToast() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, before = await window.labels()
      window.pickAll(.archive)
      try await waitUntil { inbox.allows(.undo) && inbox.showsToast && window.settled() }
      await window.gmails[1].failCommit()
      inbox.run(.undo)
      try await waitUntil {
        await window.labels()[0] == before[0] && inbox.allows(.undo) && window.settled()
      }
      #expect(!inbox.showsToast && inbox.model.actionFailed)
      #expect(inbox.model.snapshot?.rows.count == 3)
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(inbox.model.snapshot?.rows.count == 5 && !inbox.allows(.undo))
    }

    // Gmail refuses one message after both mailboxes saved their part. Undo still returns the rest.
    // Another read can find each save before its reply arrives.
    @Test(arguments: [false, true])
    func aMessageTheProviderRefusesLeavesTheOthersTheirUndo(readsFirst: Bool) async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, before = await window.labels()
      let gmail = window.gmails[1], worker = window.workers[1]
      @Sendable func read() async {
        _ = await worker.savedInbox()
        await gmail.beforeCommitReply(read)
      }
      if readsFirst { await gmail.beforeCommitReply(read) }
      await window.gmails[1].failWrite(GmailReply(status: 400, body: ""))
      window.pickAll(.archive)
      try await waitUntil { inbox.model.actionFailed && window.settled() }
      let kept = await window.labels().joined().filter { $0.contains("INBOX") }
      #expect(kept.count == 1 && inbox.allows(.undo) && !inbox.showsToast)
      let effects = await window.gmails[1].effects
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(await window.gmails[1].effects == effects + 1)
      #expect(inbox.model.snapshot?.rows.count == 5 && !inbox.allows(.undo))
    }

    // The IMAP server's reply to its move was lost, and the person discards that change.
    @Test func aDiscardedMoveLeavesTheOthersTheirUndo() async throws {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal")
      let workers = [await gmail.worker(), imap]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let model = InboxModel(workers: workers)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { Set(model.selectable.map(\.thread.scope)).count == 2 }
      model.runSelecting(.selectAll)
      model.changeSelection(.archive)
      try await waitUntil { !model.saving && model.blockedChanges.count == 1 }
      #expect(!model.changeReduced)
      model.recover(try #require(model.blockedChanges.first), .discard)
      try await waitUntil { model.canUndo && model.changeReduced }
      model.restore()
      try await waitUntil {
        await gmail.state("1").contains("INBOX") && !model.saving && model.snapshot?.pending == 0
      }
      #expect(await store.changes == ["move"])
    }

    // The discard or the refusal is saved, but the reply that says so is lost. Storage can also
    // fail the read that would show it.
    @Test(arguments: [false, true], [false, true])
    func aMoveThatEndsWithoutAReplyLeavesTheOthersTheirUndo(refused: Bool, unreadable: Bool)
      async throws
    {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal")
      let workers = [await gmail.worker(), imap]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let model = InboxModel(workers: workers)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { Set(model.selectable.map(\.thread.scope)).count == 2 }
      if refused {
        await store.refuseMoves()
        await store.beforeRequest { [store] in
          if case .move = $0 { await store.loseCommitReply(unreadable: unreadable) }
        }
      }
      model.runSelecting(.selectAll)
      model.changeSelection(.archive)
      if !refused {
        // The stop shows before the window hears that it failed.
        try await waitUntil {
          !model.saving && model.blockedChanges.count == 1 && model.otherFailure
        }
        await store.loseCommitReply(unreadable: unreadable)
        model.recover(try #require(model.blockedChanges.first), .discard)
      }
      try await waitUntil {
        if unreadable { _ = await imap.savedInbox() }
        return model.canUndo && model.changeReduced
      }
      if !refused, !unreadable { #expect(!model.otherFailure) }
      model.restore()
      try await waitUntil {
        await gmail.state("1").contains("INBOX") && !model.saving && model.snapshot?.pending == 0
      }
      #expect(await store.changes == (refused ? [] : ["move"]))
    }

    @Test func anUndoWhoseReplyWasLostIsUsedUp() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, before = await window.labels()
      window.pickAll(.archive)
      try await waitUntil { inbox.allows(.undo) && window.settled() }
      await window.gmails[1].loseCommitReply()
      inbox.run(.undo)
      try await waitUntil { await window.labels() == before && window.settled() }
      #expect(!inbox.allows(.undo) && !inbox.model.actionFailed)
    }

    /// The saved list of one Gmail mailbox with two messages.
    private func list(_ gmail: Gmail) async throws -> (
      SearchCoordinator, MailboxWorker, [MailboxProjection.Row]
    ) {
      let worker = await gmail.worker()
      try await worker.refresh()
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      return (list, worker, try await list.project(.inboxes).rows)
    }

    @Test func aDeviceRemovedDuringTheUndoIsReported() async throws {
      // Every window of the account closes, so this one is its own.
      let gmail = Gmail(count: 2, account: UUID().uuidString)
      let (list, _, rows) = try await list(gmail)
      #expect(try await list.apply(.trash, to: rows) { _ in }.hasUndo)
      await gmail.failCommit(adding: "undoes") { await gmail.removeDevice() }
      await #expect(throws: MailboxFailure.deviceRevoked) { try await list.undo() }
      await list.close()
    }

    // Gmail no longer has one of them. Undo comes before the reply to the save that says so.
    @Test func undoLeavesAMessageWhoseRefusalIsSavedWithoutItsReply() async throws {
      let gmail = Gmail(count: 2), reply = Gate(), (list, worker, rows) = try await list(gmail)
      defer { reply.open() }
      let (gone, kept) = (rows[0].message.id, rows[1].message.id)
      await gmail.change([gone], to: nil, event: "messagesDeleted")
      #expect(try await list.apply(.trash, to: rows) { _ in }.hasUndo)
      // The first save only marks the change as refused.
      await gmail.beforeCommitReply {
        await gmail.beforeCommitReply { try? await reply.hold() }
      }
      let sending = Task { try await worker.reconnect() }
      await reply.entered()
      let outcome = try await list.undo()
      #expect(outcome.changed == 1 && outcome.failures.isEmpty)
      reply.open()
      try await sending.value
      _ = await list.send(outcome)
      #expect(await gmail.state(kept).contains("INBOX"))
      #expect(await gmail.state(gone).isEmpty)
      await list.close()
    }

    // Another window sends the Undo while the reply to its save is on its way.
    @Test func aRefusedUndoThatWasSentBeforeItsReplyIsReported() async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex(0)
      _ = await list.send(try await list.apply(.archive, to: Array(rows.prefix(1))) { _ in })
      await gmail.beforeCommitReply {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        try? await worker.reconnect()
      }
      let outcome = try await list.undo { _ in reports.withLock { $0 += 1 } }
      _ = await list.send(outcome)
      #expect(reports.withLock { $0 } == 1)
      await list.close()
    }

    // Storage first fails to save the refusal, and then saves it without a reply.
    @Test func aRefusalThatIsSavedAgainIsReportedOnce() async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex(0)
      let outcome = try await list.apply(.archive, to: Array(rows.prefix(1))) { _ in
        reports.withLock { $0 += 1 }
      }
      await gmail.duringWrite {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        await gmail.duringCommit {
          await gmail.duringCommit {
            await gmail.failCommit()
            await gmail.failReads(true)
          }
        }
      }
      #expect(await list.send(outcome) == [gmail.scope: .unavailable])
      await gmail.failReads(false)
      await gmail.duringCommit {
        await gmail.loseCommitReply()
        await gmail.failReads(true)
      }
      await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
      #expect(reports.withLock { $0 } == 0)
      await gmail.failReads(false)
      for _ in 0..<2 { _ = await worker.savedInbox() }
      #expect(reports.withLock { $0 } == 1)
      await list.close()
    }

    // Storage fails to save the refusal. Undo then withdraws the change, and something else saves
    // before the reply to that.
    @Test func aWithdrawnChangeIsNotReportedAsRefused() async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex(0)
      await gmail.change([rows[0].message.id], to: nil, event: "messagesDeleted")
      let outcome = try await list.apply(.spam, to: Array(rows.prefix(1))) { _ in
        reports.withLock { $0 += 1 }
      }
      await gmail.duringCommit {
        await gmail.duringCommit {
          await gmail.failCommit()
          await gmail.failReads(true)
        }
      }
      #expect(await list.send(outcome) == [gmail.scope: .unavailable])
      await gmail.failReads(false)
      await gmail.beforeCommitReply {
        await gmail.saveElsewhere()
        _ = await worker.savedInbox()
      }
      #expect(try await list.undo().changed == 1)
      #expect(await worker.savedCoverage().pending == 0 && reports.withLock { $0 } == 0)
      await list.close()
    }

    // Storage fails to save the refusal, and can also fail the read that checks it. Another process
    // then sends the change, which goes through. The list can have closed meanwhile.
    @Test(arguments: [false, true], [false, true])
    func aChangeThatAnotherProcessSendsIsNotReportedAsRefused(unreadable: Bool, closed: Bool)
      async throws
    {
      let store = IMAPFixture(account: UUID().uuidString), reports = Mutex(0)
      let workers = (0..<2).map { _ in MailboxWorker(mailbox: store, profile: "personal") }
      try await workers[0].refresh(allowBackfill: { false })
      let list = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [workers[0]])
      let rows = try await list.project(.inboxes).rows
      let outcome = try await list.apply(.toggleRead, to: rows) { _ in
        reports.withLock { $0 += 1 }
      }
      if closed { await list.close() }
      await store.beforeRequest { [store] in
        guard case .mark = $0 else { return }
        await store.failCommit(unreadable: unreadable)
        throw IMAPFailure.rejected
      }
      #expect(await list.send(outcome) == [store.scope: .unavailable])
      await store.beforeRequest { _ in }
      let inbox = try await workers[1].open(profile: "personal")
      try await workers[1].reconnect()
      var snapshots = inbox.snapshots.makeAsyncIterator()
      let row = try #require(await snapshots.next()?.rows.first)
      try await workers[1].organize(.unread, row, in: inbox)
      _ = await workers[0].savedInbox()
      #expect(reports.withLock { $0 } == 0)
      await workers[1].close(inbox)
      await list.close()
    }

    // The refusal is saved while another save of the same mailbox waits, and a third one follows.
    // None of them has its reply when the mailbox is read, which finds the refusal.
    @Test func aRefusalFoundWhileOtherSavesWaitIsReportedOnce() async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex(0), other = Gate(), reply = Gate()
      defer { other.open(); reply.open() }
      let outcome = try await list.apply(.archive, to: Array(rows.prefix(1))) { _ in
        reports.withLock { $0 += 1 }
      }
      await gmail.duringWrite {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        await gmail.duringCommit { await gmail.duringCommit { await gmail.failCommit() } }
      }
      #expect(await list.send(outcome) == [gmail.scope: .unavailable])
      let inbox = try await worker.open(profile: "personal")
      var snapshots = inbox.snapshots.makeAsyncIterator()
      let row = try #require(
        await snapshots.next()?.rows.first { $0.message.id == rows[1].message.id })
      await gmail.duringCommit { try? await other.hold() }
      let starring = Task { try await worker.organize(.star, row, in: inbox) }
      await other.entered()
      await gmail.beforeCommitReply { try? await reply.hold() }
      let sending = Task { try await worker.reconnect() }
      await reply.entered()
      await gmail.saveElsewhere()
      _ = await worker.savedInbox()
      #expect(reports.withLock { $0 } == 1)
      reply.open()
      try await sending.value
      #expect(reports.withLock { $0 } == 1)
      other.open()
      _ = try await starring.value
      await worker.close(inbox)
      await list.close()
    }

    // A read that began before the save of the refusal ends while storage still holds that save.
    @Test func anOlderReadLeavesARefusalThatIsBeingSaved() async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex(0), older = Gate()
      defer { older.open() }
      let outcome = try await list.apply(.archive, to: Array(rows.prefix(2))) { _ in
        reports.withLock { $0 += 1 }
      }
      await gmail.duringWrite {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        await gmail.duringCommit {
          await gmail.beforeCommitReply {
            await gmail.duringRead { try? await older.hold() }
            let reading = Task { _ = await worker.savedInbox() }
            await older.entered()
            await gmail.duringCommit {
              older.open()
              await reading.value
            }
          }
        }
      }
      _ = await list.send(outcome)
      #expect(reports.withLock { $0 } == 1)
      await list.close()
    }

    // Gmail refuses the automatic read while the mailbox checks whether the second window's claim
    // was saved. It was not, so only the first window hears that Gmail refuses the repeat too.
    @Test func aClaimThatFailedHearsNothingOfTheRepeatedRead() async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      let reports = Mutex([0, 0])
      _ = try await list.readOpened(rows[0].id)
      let shown = try await list.project(.inboxes)
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      _ = try await other.project(.inboxes)
      let outcome = try await list.apply(
        .toggleRead, to: Array(shown.rows.prefix(2)), reads: shown.reads
      ) { _ in reports.withLock { $0[0] += 1 } }
      await gmail.duringCommit {
        await gmail.failCommit()
        await gmail.duringRead {
          await gmail.duringWrite {
            await gmail.failWrite(GmailReply(status: 400, body: ""))
            await gmail.duringWrite { await gmail.failWrites(1) }
          }
          try? await worker.reconnect()
        }
      }
      let second = try await other.apply(
        .toggleRead, to: [shown.rows[0], shown.rows[2]], reads: shown.reads
      ) { _ in reports.withLock { $0[1] += 1 } }
      #expect(!second.failures.isEmpty)
      #expect(reports.withLock { $0 } == [0, 0])
      await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
      _ = await list.send(outcome)
      #expect(reports.withLock { $0 } == [1, 0])
      await list.close()
      await other.close()
    }

    // Two windows take over the same automatic read, which Gmail then refuses for good. The second
    // one's save can fail.
    @Test(arguments: [false, true])
    func everyWindowThatClaimedARefusedReadHearsOfIt(saved: Bool) async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      let reports = Mutex([0, 0])
      _ = try await list.readOpened(rows[0].id)
      let shown = try await list.project(.inboxes)
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      _ = try await other.project(.inboxes)
      let outcome = try await list.apply(
        .toggleRead, to: Array(shown.rows.prefix(2)), reads: shown.reads
      ) { _ in reports.withLock { $0[0] += 1 } }
      if !saved { await gmail.failCommit() }
      let second = try await other.apply(
        .toggleRead, to: [shown.rows[0], shown.rows[2]], reads: shown.reads
      ) { _ in reports.withLock { $0[1] += 1 } }
      #expect(second.failures.isEmpty == saved)
      await gmail.duringWrite {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
      }
      _ = await list.send(outcome)
      #expect(reports.withLock { $0 } == [1, saved ? 1 : 0])
      #expect(await gmail.state(rows[0].message.id).contains("UNREAD"))
      await list.close()
      await other.close()
    }

    // Gmail refuses the automatic read that two windows took over. The save that sends it once more
    // can get no reply, and then the mailbox cannot be read until later. Meanwhile the windows get
    // the earlier mailbox once more. Then Gmail refuses the read again.
    @Test(arguments: [false, true])
    func everyWindowHearsOfARepeatedReadWhoseSaveTakesLong(lost: Bool) async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      let reports = Mutex([0, 0])
      _ = try await list.readOpened(rows[0].id)
      let shown = try await list.project(.inboxes)
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      _ = try await other.project(.inboxes)
      let outcome = try await list.apply(
        .toggleRead, to: Array(shown.rows.prefix(2)), reads: shown.reads
      ) { _ in reports.withLock { $0[0] += 1 } }
      _ = try await other.apply(
        .toggleRead, to: [shown.rows[0], shown.rows[2]], reads: shown.reads
      ) { _ in reports.withLock { $0[1] += 1 } }
      await gmail.duringWrite {
        await gmail.failWrite(GmailReply(status: 400, body: ""))
        // The first save only records the refusal.
        await gmail.duringCommit {
          await gmail.duringCommit {
            await worker.republish()
            guard lost else { return }
            await gmail.loseCommitReply()
            await gmail.failReads(true)
          }
        }
        await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
      }
      _ = await list.send(outcome)
      if lost {
        #expect(reports.withLock { $0 } == [0, 0])
        await worker.republish()
        await gmail.failReads(false)
        try await worker.reconnect()
      }
      #expect(reports.withLock { $0 } == [1, 1])
      #expect(await gmail.state(rows[0].message.id).contains("UNREAD"))
      await list.close()
      await other.close()
    }

    // The reply to the first window's claim is lost, and the second one claims the read before the
    // mailbox looks for the first claim. By then Gmail can also have accepted the read.
    @Test(arguments: [false, true])
    func aClaimFoundUnderAnotherOneIsKept(accepted: Bool) async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex([0, 0])
      _ = try await list.readOpened(rows[0].id)
      let shown = try await list.project(.inboxes)
      let inbox = try await worker.open(profile: "personal")
      await gmail.duringCommit {
        await gmail.loseCommitReply()
        await gmail.duringRead {
          let claim = try? await worker.claimRead(rows[0].message.id, in: inbox) {
            reports.withLock { $0[1] += 1 }
          }
          #expect(claim == .claimed)
          if accepted { try? await worker.reconnect() }
        }
      }
      let outcome = try await list.apply(.toggleRead, to: shown.rows, reads: shown.reads) { _ in
        reports.withLock { $0[0] += 1 }
      }
      #expect(outcome.failures.isEmpty)
      if !accepted {
        await gmail.duringWrite {
          await gmail.failWrite(GmailReply(status: 400, body: ""))
          await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
        }
      }
      _ = await list.send(outcome)
      #expect(reports.withLock { $0 } == (accepted ? [0, 0] : [1, 1]))
      #expect(await gmail.state(rows[0].message.id).contains("UNREAD") == !accepted)
      await worker.close(inbox)
      await list.close()
    }

    // Another window has archived one picked message, which has left the list, and has read or opened
    // a second one, which the list does not show yet. Only the third one still changes.
    @Test(arguments: [false, true])
    func markAsReadCountsOnlyWhatIsStillUnread(opened: Bool) async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      _ = try await other.project(.inboxes)
      try await other.select([rows[0].id])
      _ = try await other.apply(.archive)
      #expect(try await list.project(.inboxes).rows.count == 2)
      _ = try await other.project(.inboxes)
      if opened {
        _ = try await other.readOpened(rows[1].id)
      } else {
        try await other.select([rows[1].id])
        _ = try await other.apply(.toggleRead)
      }
      let outcome = try await list.apply(.toggleRead, to: rows) { _ in }
      #expect(outcome.changed == 1 && outcome.failures.isEmpty)
      let reads = await worker.published?.pending?.filter { $0.action.kind == .read } ?? []
      #expect(reads.count == 2 && reads.filter { $0.claimed == true }.count == (opened ? 1 : 0))
      await list.close()
      await other.close()
    }

    // The Inbox's first page lists its rows without a revision. Another window marks one as read
    // while the change is being saved.
    @Test func markAsReadCountsOnlyWhatIsStillUnreadOnTheFirstPage() async throws {
      let gmail = Gmail(count: 2), (other, worker, rows) = try await list(gmail)
      let model = InboxModel(workers: [worker])
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 2 && model.unread == 2 }
      model.runSelecting(.selectAll)
      await gmail.duringRead {
        await #expect(throws: Never.self) {
          _ = try await other.project(.inboxes)
          try await other.select([rows[0].id])
          _ = try await other.apply(.toggleRead)
        }
      }
      model.changeSelection(.toggleRead)
      try await waitUntil { !model.saving && model.unread == 0 && model.lastSelection != nil }
      #expect(model.lastSelection?.count == 1 && !model.actionFailed)
      await other.close()
    }

    // Another window makes the change first, while this one is being saved.
    @Test(arguments: [
      (MacInbox.Command.toggleRead, "Marked 0 Messages as Read"), (.archive, "Archived 0 Messages"),
    ])
    func aChangeThatNoMessageStillNeedsIsAnnounced(
      _ command: MacInbox.Command, _ said: String
    ) async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let gmail = window.gmails[0]
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: window.workers)
      let rows = try await other.project(.inboxes).rows
      await gmail.duringCommit {
        await #expect(throws: Never.self) {
          _ = try await other.apply(command == .archive ? .archive : .toggleRead, to: rows) { _ in }
        }
      }
      window.pickAll(command)
      try await waitUntil { !window.announced.isEmpty && !window.inbox.model.saving }
      #expect(window.announced == [said] && !window.inbox.model.actionFailed)
      await other.close()
    }

    // Another window reads every picked message first, so this command changes nothing.
    @Test func markAsReadThatFindsNothingUnreadKeepsTheUndoBeforeIt() async throws {
      let gmail = Gmail(count: 3), (list, worker, rows) = try await list(gmail)
      #expect(try await list.apply(.archive, to: [rows[0]]) { _ in }.hasUndo)
      let left = try await list.project(.inboxes).rows
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      _ = try await other.project(.inboxes)
      #expect(try await other.apply(.toggleRead, to: left) { _ in }.changed == 2)
      let outcome = try await list.apply(.toggleRead, to: left) { _ in }
      #expect(outcome.changed == 0 && outcome.failures.isEmpty)
      try #require(await list.canUndo())
      #expect(try await list.undo().changed == 1)
      #expect(try await list.project(.inboxes).rows.count == 3)
      await list.close()
      await other.close()
    }

    // A search has lost one picked message, so the change follows the saved copies. By then another
    // window has moved the other one to Spam, which the list does not show yet.
    @Test func deleteLeavesAMessageThatMovedToSpamMeanwhile() async throws {
      let gmail = Gmail(count: 2), (list, worker, _) = try await list(gmail)
      let pins = Set(try await list.project(.inboxes).rows.map(\.pin))
      let rows = try await list.project(.pins, query: "is:unread", pins: pins).rows
      _ = try await list.readOpened(rows[0].id)
      #expect(try await list.project(.pins, query: "is:unread", pins: pins).rows.count == 1)
      let other = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      _ = try await other.project(.inboxes)
      try await other.select([rows[1].id])
      _ = try await other.apply(.spam)
      let outcome = try await list.apply(.trash, to: rows) { _ in }
      #expect(outcome.changed == 0 && outcome.failures == [worker.scope: .invalidated])
      _ = await other.send(outcome)
      try await worker.reconnect()
      let labels = await gmail.state(rows[1].message.id)
      #expect(labels.contains("SPAM") && !labels.contains("TRASH"))
      await list.close()
      await other.close()
    }

    // Gmail refuses the automatic read, and then the person's own, before the reply to the save that
    // made it theirs.
    @Test func aReadRefusedBeforeTheReplyToItsClaimIsReported() async throws {
      let gmail = Gmail(count: 2), (list, worker, rows) = try await list(gmail)
      let reports = Mutex(0)
      _ = try await list.readOpened(rows[0].id)
      let shown = try await list.project(.inboxes)
      await gmail.beforeCommitReply {
        await gmail.duringWrite {
          await gmail.failWrite(GmailReply(status: 400, body: ""))
          await gmail.duringWrite { await gmail.failWrite(GmailReply(status: 400, body: "")) }
        }
        try? await worker.reconnect()
      }
      let outcome = try await list.apply(.toggleRead, to: shown.rows, reads: shown.reads) { _ in
        reports.withLock { $0 += 1 }
      }
      _ = await list.send(outcome)
      #expect(reports.withLock { $0 } == 1)
      #expect(await gmail.state(rows[0].message.id).contains("UNREAD"))
      #expect(await !gmail.state(rows[1].message.id).contains("UNREAD"))
      await list.close()
    }

    // The device goes offline while the reply to a save is on its way.
    @Test func aSaveFoundOfflineLeavesTheMailboxOffline() async throws {
      let gmail = Gmail(count: 1), worker = await gmail.worker()
      try await worker.refresh()
      let inbox = try await worker.open(profile: "personal")
      var snapshots = inbox.snapshots.makeAsyncIterator()
      let row = try #require(await snapshots.next()?.rows.first)
      await gmail.duringCommit {
        await gmail.loseCommitReply()
        await gmail.useCache(true)
      }
      try await worker.organize(.star, row, in: inbox)
      let snapshot = try #require(await snapshots.next())
      #expect(snapshot.cacheOnly && snapshot.pending == 1)
      await worker.close(inbox)
    }

    // The other stopped move forbids Undo, whichever of the two is asked first.
    @Test(arguments: [0, 1])
    func aDiscardedMoveEndsTheConfirmationWhileAnotherIsStopped(discarded: Int) async throws {
      let gmail = Gmail(count: 1), write = Gate()
      defer { write.open() }
      let stopped = ["imap", "other"].map {
        MailboxWorker(
          mailbox: IMAPFixture(account: gmail.scope.account.id, connection: $0),
          profile: "personal")
      }
      let workers = [await gmail.worker()] + stopped
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let model = InboxModel(workers: workers)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { Set(model.selectable.map(\.thread.scope)).count == 3 }
      await gmail.duringWrite { try? await write.hold() }
      model.runSelecting(.selectAll)
      model.changeSelection(.archive)
      await write.entered()
      for worker in stopped { try? await worker.reconnect() }
      // The confirmation itself may end before a slow machine shows both.
      try await waitUntil { !model.saving && model.blockedChanges.count == 2 }
      model.recover(model.blockedChanges[discarded], .discard)
      try await waitUntil { model.changeReduced }
      #expect(!model.confirmsChange)
    }

    // Gmail has not answered yet when the person discards the move that the IMAP server stopped.
    @Test func aDiscardedMoveEndsTheConfirmationWhileTheOthersAreSent() async throws {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal")
      let workers = [await gmail.worker(), imap], write = Gate()
      defer { write.open() }
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let model = InboxModel(workers: workers)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { Set(model.selectable.map(\.thread.scope)).count == 2 }
      await gmail.duringWrite { try? await write.hold() }
      model.runSelecting(.selectAll)
      model.changeSelection(.archive)
      await write.entered()
      // Gmail can come first, and the window then sends the IMAP move only after it.
      await #expect(throws: MailboxFailure.unavailable) { try await imap.reconnect() }
      try await waitUntil { !model.saving && model.blockedChanges.count == 1 }
      model.recover(try #require(model.blockedChanges.first), .discard)
      try await waitUntil { model.changeReduced }
      #expect(!model.confirmsChange)
      write.open()
      try await waitUntil { model.snapshot?.pending == 0 && model.canUndo }
      model.restore()
      try await waitUntil { model.snapshot?.rows.count == 2 && !model.saving }
      // The next change is whole again.
      model.runSelecting(.selectAll)
      model.changeSelection(.toggleRead)
      try await waitUntil { model.confirmsChange }
      #expect(!model.changeReduced)
    }

    // Gmail has not even saved its part when another window discards the one of the IMAP server.
    @Test func anArchiveDiscardedInPartBeforeItIsSavedIsNotAnnouncedWhole() async throws {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal"), save = Gate()
      defer { save.open() }
      let workers = [await gmail.worker(), imap]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let model = InboxModel(workers: workers)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { Set(model.selectable.map(\.thread.scope)).count == 2 }
      await gmail.duringCommit { try? await save.hold() }
      var announced = false
      model.runSelecting(.selectAll)
      model.changeSelection(.archive) { _, _ in announced = true }
      await save.entered()
      try await waitUntil {
        try? await imap.reconnect()
        return await imap.savedCoverage().changes.count == 1
      }
      let stopped = try #require(await imap.savedCoverage().changes.first)
      try await imap.recover(stopped.token, .discard)
      save.open()
      try await waitUntil { !model.saving && model.changeReduced }
      #expect(!announced && !model.confirmsChange)
    }

    // The IMAP server stops its move first, and Gmail answers last. What the person discards
    // meanwhile has nothing left to report, unless it was another change of that mailbox.
    @Test(arguments: [false, true])
    func aSendReportsNoMoveThatWasDiscardedMeanwhile(another: Bool) async throws {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal"), write = Gate()
      defer { write.open() }
      let workers = [imap, await gmail.worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: workers)
      if another {
        // The list hides the message of a transfer, so it is not the archived one.
        let message = InboxMessage(
          id: "1.99.INBOX", thread: "1.99.INBOX", sender: "Lena", address: "lena@example.org",
          subject: "Other", preview: "", receivedAt: "2026-10-10T12:00:00Z", labels: ["INBOX"],
          recipients: nil, attachment: nil, list: nil)
        let transfer = Transfer(
          id: UUID(), owner: MailboxOwner(store.scope, profile: "personal"), message: message,
          destination: .init(
            account: store.scope.account.id, profile: "personal", folder: "INBOX",
            connection: "other", epoch: nil),
          attempts: 5)
        try await imap.update { @Sendable state in state.transfers = [transfer] }
      }
      await gmail.duringWrite { try? await write.hold() }
      var archived = try await list.apply(.archive, to: try await list.project(.inboxes).rows) {
        _ in
      }
      archived.saved.sort { first, _ in first === imap }
      let sent = Task { [archived] in await list.send(archived) }
      await write.entered()
      let stopped = try #require(
        await imap.savedCoverage().changes.first {
          if case .transfer = $0.operation { another } else { !another }
        })
      try await imap.recover(stopped.token, .discard)
      write.open()
      #expect(await sent.value == (another ? [store.scope: .unavailable] : [:]))
      await list.close()
    }

    // Delete has no Undo outside the Inbox, and its toast still counts every message.
    @Test func aDiscardedMoveReducesAChangeWithoutUndo() async throws {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal")
      let workers = [await gmail.worker(), imap], undo = WindowUndo()
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: workers, peers: [], undo: undo)
      await store.allowMoves()
      let archived = try await list.apply(.archive, to: try await list.project(.inboxes).rows) {
        _ in
      }
      #expect(await list.send(archived).isEmpty)
      await store.allowMoves(false)
      for worker in workers {
        let inbox = try await worker.open(profile: "personal")
        try await worker.openView(.unified(.archive), in: inbox)
        await worker.close(inbox)
      }
      let rows = try await list.project(.unified(.archive)).rows
      #expect(rows.count == 2)
      let deleted = try await list.apply(.trash, to: rows) { _ in }
      #expect(deleted.changed == 2 && !deleted.hasUndo)
      #expect(await list.send(deleted) == [store.scope: .unavailable])
      #expect(await !undo.offered())
      #expect(await !undo.reduced)
      try await imap.recover(try #require(await imap.savedCoverage().changes.first).token, .discard)
      #expect(await !undo.offered())
      #expect(await undo.reduced)
      await list.close()
    }

    @Test func aMoveDiscardedDuringTheUndoCheckStillReducesTheChange() async throws {
      let gmail = Gmail(count: 1), store = IMAPFixture(account: gmail.scope.account.id)
      let imap = MailboxWorker(mailbox: store, profile: "personal")
      let workers = [await gmail.worker(), imap], undo = WindowUndo()
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let list = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: workers, peers: [], undo: undo)
      let outcome = try await list.apply(.archive, to: try await list.project(.inboxes).rows) { _ in
      }
      #expect(await list.send(outcome) == [store.scope: .unavailable])
      let change = try #require(await imap.savedCoverage().changes.first)
      await store.duringRead {
        await #expect(throws: Never.self) { try await imap.recover(change.token, .discard) }
      }
      #expect(await undo.offered())
      #expect(await undo.reduced)
      await list.close()
    }

    // The reply to the discard is lost, and another change ends before the mailbox looks for it.
    @Test func aDiscardFoundUnderALaterSaveIsNotReportedAsFailed() async throws {
      let store = IMAPFixture(account: "account")
      let imap = MailboxWorker(mailbox: store, profile: "personal")
      try await imap.refresh(allowBackfill: { false })
      let list = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [imap])
      let rows = try await list.project(.inboxes).rows
      _ = await list.send(try await list.apply(.archive, to: rows) { _ in })
      let change = try #require(await imap.savedCoverage().changes.first)
      await store.loseCommitReply {
        try? await imap.update { $0.imap?.endings?.append(UUID()) }
      }
      try await imap.recover(change.token, .discard)
      #expect(await imap.savedCoverage().changes.isEmpty)
      await list.close()
    }

    @Test func pinPinsEveryThreadInOneSaveAndThenUnpinsThem() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox
      let vault = Pins(try #require(inbox.model.snapshot?.rows.first).pin.scope.account)
      inbox.collections = MailCollections(
        vault, profile: "personal", workers: inbox.connections.flatMap(\.workers))
      inbox.pinsChanged = { Task { await inbox.refreshCollections() } }
      await inbox.refreshCollections()
      let first = try #require(inbox.model.snapshot?.rows.first).pin
      try await inbox.collections?.pin(first, pinned: true)
      await inbox.refreshCollections()
      // Another window pins one that this window still shows as not pinned.
      let second = try #require(inbox.model.snapshot?.rows.last).pin
      try await inbox.collections?.pin(second, pinned: true)
      for pinned in [true, false] {
        inbox.run(.selectAll)
        #expect(inbox.pinned != pinned)
        inbox.run(.pin)
        try await waitUntil {
          inbox.selectionCount == nil && inbox.allows(.selectAll)
            && inbox.model.snapshot?.rows.allSatisfy { inbox.isPinned($0) == pinned } == true
        }
        #expect(vault.saves == (pinned ? 3 : 4))
      }
      #expect(window.announced == ["Pinned 3 Messages", "Unpinned 5 Messages"])
    }

    @Test func everyPinThatFailsIsANewFailure() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox
      let vault = Pins(try #require(inbox.model.snapshot?.rows.first).pin.scope.account)
      inbox.collections = MailCollections(vault, profile: "personal", workers: [])
      await inbox.refreshCollections()
      for _ in 1...2 {
        let last = inbox.model.failure
        window.pickAll(.pin)
        try await waitUntil { inbox.model.failure.isNew(since: last) && inbox.allows(.pin) }
        #expect(!inbox.model.failure.isNew(since: inbox.model.failure))
      }
      #expect(vault.saves == 0 && window.announced.isEmpty)
    }

    // The provider refuses each change after it was saved, while the last refusal still shows.
    @Test func everyRefusedChangeOfOneMessageIsANewFailure() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let model = window.inbox.model
      for _ in 1...2 {
        let last = model.failure
        await window.gmails[0].failWrite(GmailReply(status: 404, body: ""))
        model.change(.spam, try #require(model.snapshot?.rows.first).id)
        try await waitUntil { model.failure.isNew(since: last) && window.settled() }
      }
    }

    @Test func aPinThatWaitedLeavesALaterSelectionOfTheSameMessages() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox, save = Gate()
      defer { save.open() }
      let vault = Pins(try #require(inbox.model.snapshot?.rows.first).pin.scope.account)
      vault.duringSave = { try? await save.hold() }
      inbox.collections = MailCollections(
        vault, profile: "personal", workers: inbox.connections.flatMap(\.workers))
      await inbox.refreshCollections()
      window.pickAll(.pin)
      await save.entered()
      inbox.run(.clearSelection)
      inbox.run(.selectAll)
      save.open()
      try await waitUntil { vault.saves == 1 && inbox.allows(.pin) }
      #expect(inbox.selectionCount == 3)
    }

    // The Pins list drops the unpinned Threads, which must not end what was picked meanwhile.
    @Test func anUnpinThatWaitedLeavesALaterSelectionInPins() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox, save = Gate()
      defer { save.open() }
      let vault = Pins(try #require(inbox.model.snapshot?.rows.first).pin.scope.account)
      inbox.collections = MailCollections(
        vault, profile: "personal", workers: inbox.connections.flatMap(\.workers))
      inbox.pinsChanged = { Task { await inbox.refreshCollections() } }
      await inbox.refreshCollections()
      window.pickAll(.pin)
      try await waitUntil { inbox.model.snapshot?.rows.allSatisfy(inbox.isPinned) == true }
      inbox.go(.pins)
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { inbox.model.snapshot?.rows.count == 3 && inbox.allows(.pin) == false }
      let ids = inbox.model.selectable
      inbox.run(.selectMessages)
      for id in ids.prefix(2) { inbox.model.toggle(id, extending: false) }
      vault.duringSave = { try? await save.hold() }
      inbox.run(.pin)
      await save.entered()
      inbox.run(.clearSelection)
      inbox.run(.selectMessages)
      inbox.model.toggle(ids[2], extending: false)
      save.open()
      try await waitUntil { inbox.model.snapshot?.rows.map(\.id) == [ids[2]] }
      #expect(inbox.selectedIDs == [ids[2]])
    }

    @Test func aChangeOfPinsShowsAMailboxThatCanBeReadAgain() async throws {
      let window = try await Window(mailboxes: 2)
      defer { window.close() }
      let inbox = window.inbox, second = window.workers[1].scope
      let pins = try #require(inbox.model.snapshot?.rows.map(\.pin))
      let collections = MailCollections(
        Pins(second.account), profile: "personal", workers: window.workers)
      inbox.collections = collections
      try await collections.pin(Set(pins.filter { $0.scope != second }), pinned: true)
      await inbox.refreshCollections()
      await window.gmails[1].lock(true)
      inbox.go(.pins)
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { inbox.model.snapshot?.rows.count == 3 }
      inbox.run(.selectAll)
      let picked = inbox.selectedIDs
      #expect(picked?.count == 3)
      await window.gmails[1].lock(false)
      // Another window pins them.
      try await collections.pin(Set(pins.filter { $0.scope == second }), pinned: true)
      await inbox.refreshCollections()
      try await waitUntil { inbox.model.snapshot?.rows.count == 5 }
      #expect(inbox.selectedIDs == picked)
    }

    @Test func aChangeOfPinsReadsAPinsListThatFailed() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh()
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}]))
      let collections = MailCollections(
        Pins(worker.scope.account), profile: "personal", workers: [worker])
      inbox.collections = collections
      let listing = Task { await inbox.observe() }
      try await waitUntil { inbox.model.snapshot?.rows.count == 2 }
      let pins = try #require(inbox.model.snapshot?.rows.map(\.pin))
      listing.cancel()
      await inbox.refreshCollections()
      inbox.go(.pins)
      await gmail.lock(true)
      let failed = inbox.model
      await inbox.observe()
      #expect(failed.snapshot == nil)
      await gmail.lock(false)
      // Another window pins them.
      try await collections.pin(Set(pins), pinned: true)
      await inbox.refreshCollections()
      // The window observes each new model.
      #expect(inbox.model !== failed)
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { inbox.model.snapshot?.rows.count == 2 }
    }

    // Gmail's Trash cannot give these back to the Archive, so the toast has no Undo.
    @Test func deletingFromTheArchiveSaysSo() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox
      window.pickAll(.archive)
      try await waitUntil { inbox.allows(.undo) && window.settled() }
      inbox.go(.mailbox(window.workers[0].scope, folder: "ARCHIVED"))
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { inbox.model.snapshot?.rows.count == 3 && inbox.allows(.selectAll) }
      window.pickAll(.delete)
      try await waitUntil {
        await window.labels().joined().allSatisfy { $0.contains("TRASH") } && window.settled()
      }
      #expect(inbox.model.lastSelection?.count == 3 && inbox.showsToast && !inbox.allows(.undo))
    }

    @Test func theKeyboardPicksFromTheOpenMessageAndEscapeEndsIt() async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox, model = inbox.model
      let ids = model.selectable
      #expect(!inbox.allows(.clearSelection))
      model.select(ids[0])
      inbox.run(.extendDown)
      #expect(model.selecting?.chosen == Set(ids[0...1]) && model.selection == nil)
      inbox.run(.extendDown)
      #expect(model.selecting?.chosen == Set(ids) && !inbox.allows(.extendDown))
      // These act on one open message.
      for command in [
        MacInbox.Command.reply, .replyAll, .forward, .star, .spam, .print, .moveTo, .nextMessage,
        .previousMessage,
      ] { #expect(!inbox.allows(command), "\(command)") }
      // A plain click drops a row, and Shift-click picks up to the one clicked.
      model.toggle(ids[2], extending: false)
      model.toggle(ids[1], extending: false)
      #expect(model.selecting?.chosen == [ids[0]])
      model.toggle(ids[2], extending: true)
      #expect(model.selecting?.chosen == Set(ids))
      // A message that leaves the list is no longer picked.
      await window.gmails[0].change(["1"], to: nil, event: "messagesDeleted")
      try await inbox.connections[0].workers[0].refresh()
      try await waitUntil { model.selectable.count == 2 }
      #expect(inbox.selectionCount == 2)
      inbox.run(.clearSelection)
      #expect(inbox.selectionCount == nil && !inbox.allows(.clearSelection))
    }

    // Only the saved copy of a message can change, but a mail server's match has a Thread to pin.
    @Test(arguments: [false, true])
    func selectAllPicksTheMailServersMatchesToo(mixed: Bool) async throws {
      let gmail = Gmail(count: 3, account: UUID().uuidString), worker = await gmail.worker()
      await gmail.find(["2", "1"])
      try await worker.refresh()
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}]))
      inbox.search("invoice")
      let model = inbox.model
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.online.count == 2 }
      if mixed {
        // Opening a match saves it. It joins the saved mail once the search has read all bodies.
        try await waitUntil { model.snapshot?.coverage.first?.searchPending == false }
        model.select(model.snapshot?.online.first?.id)
        try await waitUntil { model.snapshot?.rows.count == 1 && model.snapshot?.online.count == 1 }
      }
      let ids = model.selectable
      inbox.run(.selectAll)
      #expect(ids.map(\.message) == ["2", "1"] && model.selecting?.chosen == Set(ids))
      #expect(inbox.selectionCount == 2 && inbox.picked?.total == 2 && !inbox.allows(.selectAll))
      for command in [MacInbox.Command.archive, .delete, .toggleRead] {
        #expect(!inbox.allows(command), "\(command)")
      }
      // A list read again keeps them.
      await gmail.deliver("4", from: "Lena <lena@example.org>", subject: "New", labels: ["INBOX"])
      try await worker.refresh()
      #expect(inbox.selectionCount == 2)
      inbox.run(.clearSelection)
      inbox.run(.selectMessages)
      model.toggle(ids[0], extending: false)
      #expect(inbox.allows(.archive) == mixed && inbox.allows(.delete) == mixed)
      model.toggle(ids[1], extending: true)
      #expect(model.selecting?.chosen == Set(ids))
      let vault = Pins(worker.scope.account)
      inbox.collections = MailCollections(vault, profile: "personal", workers: [worker])
      inbox.pinsChanged = { Task { await inbox.refreshCollections() } }
      await inbox.refreshCollections()
      inbox.run(.pin)
      try await waitUntil {
        inbox.selectionCount == nil
          && model.snapshot.map { ($0.rows + $0.online).allSatisfy(inbox.isPinned) } == true
      }
      #expect(vault.saves == 1)
    }

    // A search lists a saved message among the mail servers' matches once it has read its body.
    @Test(arguments: [MacInbox.Command.archive, .toggleRead])
    func aSavedMatchAmongTheServersTakesTheChange(command: MacInbox.Command) async throws {
      // The held read takes a share of its account's reads, which other tests would wait for.
      let gmail = Gmail(count: 2, account: UUID().uuidString), worker = await gmail.worker()
      try await worker.refresh()
      for (id, subject) in [("11", "Timetable"), ("12", "Newer")] {
        await gmail.deliver(id, from: "a@example.org", subject: subject)
      }
      try await worker.refresh()
      await gmail.find(["12"])
      await gmail.saveBody("12", text: "The timetable is attached")
      let reading = Gate()
      defer { reading.open() }
      await gmail.beforeBody { try await reading.hold() }
      await gmail.beforeSearchReply { await reading.entered() }
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}]))
      inbox.search("timetable")
      let model = inbox.model
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.online.map(\.id.message) == ["12"] }
      reading.open()
      try await waitUntil { model.snapshot?.online.contains(where: \.found) == false }
      #expect(model.snapshot?.rows.map(\.id.message) == ["11"])
      #expect(model.snapshot?.online.map(\.id.message) == ["12"])
      inbox.run(.selectAll)
      #expect(inbox.selectionCount == 2 && inbox.allows(command))
      inbox.run(command)
      try await waitUntil { inbox.selectionCount == nil && !model.saving }
      #expect(!model.actionFailed)
      try await waitUntil {
        guard let snapshot = model.snapshot else { return false }
        return command == .archive
          ? snapshot.savedRows.isEmpty
          : snapshot.listedSaved.count == 2 && snapshot.unread == 0
      }
      guard command == .archive else { return }
      try await waitUntil { inbox.allows(.undo) }
      inbox.run(.undo)
      try await waitUntil { model.snapshot?.listedSaved.count == 2 }
    }

    // The window reopens with a message whose mailbox cannot be read yet.
    @Test(arguments: [[], [.selectAll], [.selectAll, .clearSelection]] as [[MacInbox.Command]])
    func aRestoredMessageYieldsToSelecting(commands: [MacInbox.Command]) async throws {
      let gmails = [Gmail(count: 2), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for gmail in gmails {
        workers.append(await gmail.worker())
        try await workers.last?.refresh()
      }
      await gmails[1].lock(true)
      let inbox = try #require(
        MacInbox(
          profile: "personal",
          connections: workers.map { InboxConnection(address: "a", worker: $0) {} },
          restoring: MacPlace(
            profile: "personal", view: .init(mailbox: nil),
            selected: .init(
              mailbox: workers[1].scope.connection.id, id: "1", epoch: nil, receivedAt: nil))))
      let model = inbox.model
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.count == 2 }
      #expect(inbox.place?.selected?.id == "1" && model.selection == nil)
      commands.forEach(inbox.run)
      await gmails[1].lock(false)
      await inbox.refresh()
      try await waitUntil { model.snapshot?.rows.count == 4 }
      #expect(model.selection?.message == (commands.isEmpty ? "1" : nil))
      #expect(inbox.selectionCount == (commands == [.selectAll] ? 2 : nil))
    }

    @Test(.hangLimit, arguments: [false, true])
    func aRefusedSnoozeOpensTheMessageAgain(opensAnother: Bool) async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      let inbox = window.inbox, model = inbox.model, vault = Collections(window.gmails[0].scope)
      inbox.collections = MailCollections(vault, profile: "personal", workers: window.workers)
      let ids = try #require(model.snapshot?.rows.map(\.id)), gate = Gate()
      let refusals = model.notices.refusals
      vault.nextSave = (gate, .locked)
      model.select(ids[1])
      inbox.snooze(.reply)
      await gate.entered()
      try await waitUntil { model.snapshot?.rows.count == 2 }
      #expect(model.selection == nil)
      if opensAnother { model.select(ids[2]) }
      gate.open()
      try await waitUntil { model.notices.refusals > refusals }
      #expect(model.snapshot?.rows.map(\.id) == ids)
      #expect(model.selection == ids[opensAnother ? 2 : 1])
    }

    @Test func unreadableSnoozesCanStillBringBackTheMessage() async throws {
      let gmail = Gmail(count: 2), vault = Collections(gmail.scope)
      let earlier = await gmail.worker()
      try await earlier.refresh(allowBackfill: { false })
      let window = try await earlier.open(profile: "personal")
      let rows = try await earlier.saved(.inboxes, in: window, query: nil, pins: []).rows
      try await MailCollections(vault, profile: "personal", workers: [earlier])
        .snooze(#require(rows.first { $0.message.id == "2" }), .reply)
      await gmail.keep(snoozes: vault.open(.snoozes))
      await gmail.failSnoozes(.locked)
      let worker = await gmail.worker()
      let connection = worker.scope.connection.id
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}],
          restoring: MacPlace(
            profile: "personal", view: .init(mailbox: nil, snoozed: true),
            selected: .init(mailbox: connection, id: "2", epoch: nil, receivedAt: nil))))
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      try await waitUntil { inbox.model.snapshot?.coverage.first?.snoozeFailure == .locked }
      #expect(inbox.model.selection == nil && inbox.place?.selected?.id == "2")
      await gmail.failSnoozes(nil)
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { inbox.model.selection?.message == "2" }
    }

    @Test(arguments: [false, true])
    func anotherViewEndsSelecting(calendar: Bool) async throws {
      let window = try await Window(mailboxes: 1)
      defer { window.close() }
      window.inbox.run(.selectAll)
      if calendar { window.inbox.showCalendar() } else { window.inbox.run(.drafts) }
      #expect(window.inbox.model.selecting == nil && !window.inbox.allows(.archive))
      window.inbox.run(.allInboxes)
      #expect(window.inbox.selectionCount == nil)
    }

    @Test(arguments: [false, true])
    func draftsAreDeletedTogetherOnceConfirmed(unread: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      let store = DraftRepository(window.vault)
      var drafts = [Draft]()
      for subject in ["Keys for the flat", "Photos", "Lunch"] {
        var draft = try window.vault.draft()
        draft.id = .unique()
        draft.subject = subject
        drafts.append(try await store.create(draft, profile: "personal").draft)
      }
      window.reminders = [drafts[0].id: DraftReminder(due: .distantFuture, zone: .current)]
      await window.show(.drafts)
      let inbox = window.inbox, outgoing = window.outgoing
      #expect(!inbox.allows(.deleteSelected) && !inbox.allows(.archive))
      #expect(!inbox.allows(inbox.deleteKey))
      window.confirms = false
      window.pickAll(.deleteSelected)
      try await waitUntil { window.questions.count == 1 && inbox.allows(.deleteSelected) }
      let question = window.questions[0]
      #expect(question.title == "Delete 3 drafts?" && question.action == "Delete Drafts")
      #expect(
        question.detail
          == "This also removes the reminder for “Keys for the flat”. You can’t undo this action.")
      #expect(question.destructive && outgoing.drafts.count == 3)
      #expect(outgoing.selecting?.chosen.count == 3)

      // Another window's edit of one Draft keeps it, also once the list shows the edit.
      window.confirms = true
      var edited = drafts[2]
      edited.subject = "Dinner"
      _ = try await store.save(
        edited, base: drafts[2], profile: "personal", consuming: { _ in [] },
        policy: .allowAdoption)
      await outgoing.reload()
      #expect(outgoing.selecting?.chosen.count == 3)
      if unread { window.failReadsAfterAction() }
      inbox.run(.deleteSelected)
      if unread {
        try await waitUntil { outgoing.failed && outgoing.partial != nil }
        #expect(outgoing.selecting == nil)
        await window.readable()
      }
      try await waitUntil { outgoing.drafts.count == 1 && outgoing.partialText != nil }
      #expect(outgoing.partialText == "Deleted 2 of 3 drafts")
      #expect(outgoing.selecting?.chosen == [drafts[2].id])
      #expect(outgoing.selectedDetail == "Couldn’t delete this draft. It’s still in Drafts.")
      // The Delete key presses the pane's Delete, which the reader's toolbar does not offer.
      #expect(!inbox.allows(.delete) && inbox.allows(inbox.deleteKey))
      inbox.run(inbox.deleteKey)
      try await waitUntil { outgoing.drafts.isEmpty && outgoing.selecting == nil }
      #expect(window.questions.count == 3)
    }

    // It was never a Draft, so none of the actions apply to it.
    @Test func selectAllSkipsAnInvitationResponse() async throws {
      let window = try await Window()
      defer { window.close() }
      var response = try await DeliveryFixture().admit()
      response.invitation = InvitationRecord(
        uid: "meeting", sequence: 0, recurrence: nil, choice: .accepted, start: nil, end: nil,
        message: nil)
      window.outgoing.folder = .outbox
      window.outgoing.admitted(response)
      #expect(!window.inbox.allows(.selectMessages) && !window.inbox.allows(.selectAll))
      try await window.send(["One", "Two"], .tooLarge)
      await window.outgoing.reload()
      let sent = window.outgoing.entries.map(\.id)
      window.outgoing.admitted(response)
      window.inbox.run(.selectAll)
      #expect(sent.count == 2 && window.outgoing.selecting?.chosen == Set(sent))
      #expect(window.inbox.allows(.deleteSelected))
    }

    // The question can stay open while the person picks something else.
    @Test func anActionLeavesALaterSelectionAsItIs() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two", "Three"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, ids = outgoing.selectable
      var writes = 0
      window.vault.interrupt = { _ in
        writes += 1
        return writes == 1
      }
      var offered = [String]()
      outgoing.confirm = { _ in
        window.inbox.run(.clearSelection)
        window.inbox.run(.selectMessages)
        outgoing.toggle(ids[1], extending: false)
        outgoing.toggle(ids[2], extending: false)
        offered = outgoing.selectionOffers
        return true
      }
      window.inbox.run(.selectMessages)
      outgoing.toggle(ids[0], extending: false)
      outgoing.toggle(ids[1], extending: false)
      window.inbox.run(.deleteSelected)
      try await waitUntil { outgoing.partial != nil }
      // VoiceOver names only what can run.
      #expect(offered.isEmpty && !outgoing.selectionOffers.isEmpty)
      #expect(outgoing.partialText == "Deleted 1 of 2 messages")
      #expect(outgoing.selectable == [ids[0], ids[2]] && outgoing.selecting?.chosen == [ids[2]])
      #expect(outgoing.selectedDetail == "Not sent. It is too large for Gmail.")
    }

    // Storage does not say whether it saved the first one. It counts as sent again only if the
    // Outbox has it, and opens only if it is still a Draft.
    @Test(arguments: [false, true])
    func tryAgainOfSeveralCountsAnUnconfirmedOneOnlyIfItWasSaved(saved: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault
      vault.lostWrite = saved
      vault.interrupt = { text in
        guard text.contains("\"waiting\"") else { return false }
        vault.interrupt = nil
        vault.beforeRead = { throw DraftFailure.unavailable }
        return true
      }
      window.pickAll(.sendAgain)
      try await waitUntil { !window.announced.isEmpty && window.refused.count == (saved ? 0 : 1) }
      #expect(window.announced == ["Sending \(saved ? 2 : 1) of 2 messages again"])
      #expect(outgoing.entries.count == (saved ? 2 : 1))
      #expect(outgoing.drafts == window.refused && window.refused.count == (saved ? 0 : 1))
    }

    // Another window edits or sends the Draft before storage can say what became of the Send.
    @Test(arguments: [false, true])
    func tryAgainOfSeveralDoesNotCountADraftThatChangedMeanwhile(sent: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault
      let first = try #require(outgoing.entries.first).draft.subject
      vault.interrupt = { text in
        guard text.contains("\"waiting\"") else { return false }
        vault.interrupt = nil
        vault.beforeRead = {
          if sent {
            let outbox = window.runtime.outbox
            let drafts = try await outbox.repository.list(profile: "personal")
            vault.time += 1
            _ = try await outbox.admit(
              try #require(drafts.first { $0.draft.subject == first }), profile: "personal")
          } else {
            vault.document = vault.document?.replacing("\"\(first)\"", with: "\"Edited\"")
            vault.revision += 1
          }
          throw DraftFailure.unavailable
        }
        return true
      }
      window.pickAll(.sendAgain)
      try await waitUntil { window.announced.count == 2 }
      #expect(
        window.announced == [
          "Sending 1 of 2 messages again", outgoing.catalog.text("drafts.sendRefused.conflict"),
        ])
      #expect(outgoing.entries.count == (sent ? 2 : 1))
      #expect(outgoing.drafts.map(\.subject) == (sent ? [] : ["Edited"]))
      #expect(window.refused.isEmpty)
    }

    // The first Send is not confirmed before another window edits its Draft. Send refuses the second.
    @Test func anUncertainSendDoesNotHideWhyTheNextWasRefused() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault
      let subjects = outgoing.entries.map(\.draft.subject)
      vault.interrupt = { text in
        guard text.contains("\"waiting\"") else { return false }
        vault.interrupt = nil
        vault.beforeRead = {
          vault.document = vault.document?.replacing("\"\(subjects[0])\"", with: "\"Edited\"")
          vault.revision += 1
          vault.access = .authorizationRequired
          throw DraftFailure.unavailable
        }
        return true
      }
      window.pickAll(.sendAgain)
      try await waitUntil { !window.refused.isEmpty }
      #expect(
        window.announced == [
          "Sending 0 of 2 messages again", outgoing.catalog.text("drafts.sendRefused.conflict"),
        ])
      #expect(window.refused.map(\.subject) == [subjects[1]] && window.opened.isEmpty)
      #expect(Set(outgoing.drafts.map(\.subject)) == ["Edited", subjects[1]])
    }

    // Storage first does not say whether it saved them, and then still has both Drafts. It can take
    // until the list is read again to say so.
    @Test(arguments: [false, true])
    func everyMessageWhoseSendWasNotSavedSaysWhy(late: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault
      var sends = 0
      vault.interrupt = { text in
        guard text.contains("\"waiting\"") else { return false }
        sends += 1
        vault.beforeRead = { [sends] in
          if late, sends == 2 { vault.beforeRead = { throw DraftFailure.unavailable } }
          throw DraftFailure.unavailable
        }
        return true
      }
      window.pickAll(.sendAgain)
      try await waitUntil { window.refused.count == 1 && outgoing.drafts.count == 2 }
      #expect(sends == 2 && vault.beforeRead == nil)
      let other = try #require(outgoing.drafts.first { $0 != window.refused[0] })
      outgoing.open(other)
      #expect(window.refused.last == other && window.opened.isEmpty)
    }

    // The Outbox proves to have it, so its Draft was not refused. Storage can confirm its Undo only
    // once the list is read.
    @Test(arguments: [false, true])
    func anUnconfirmedSendThatWasSavedLeavesAnOrdinaryDraft(late: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault, outbox = window.runtime.outbox
      vault.lostWrite = true
      func lose(_ isLost: @escaping (String) -> Bool) {
        vault.interrupt = { text in
          guard isLost(text) else { return false }
          vault.interrupt = nil
          vault.beforeRead = { throw DraftFailure.unavailable }
          return true
        }
      }
      lose { $0.contains("\"waiting\"") }
      let failed = try #require(outgoing.entries.first)
      let retried = try await outbox.retry(failed, profile: "personal")
      #expect(throws: UnconfirmedSend.self) { try retried.entry.get() }
      let sent = try #require(try await outbox.list(profile: "personal").first)
      if late {
        await outgoing.reload()
        lose { _ in true }
        await outgoing.perform(.edit, on: sent)
        #expect(vault.interrupt == nil && vault.beforeRead == nil)
      } else {
        outgoing.open(try await outbox.undo(sent, profile: "personal"))
      }
      #expect(window.refused.isEmpty && window.opened == [retried.draft])
    }

    // Only one of them can open in the composer.
    @Test func everyMessageThatSendRefusesSaysWhy() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two", "Three"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, second = outgoing.entries[1].draft.subject
      let another = Outgoing(
        profile: "personal", runtime: window.runtime, catalog: outgoing.catalog
      ) { window.opened.append($0) }
      another.openRefused = { draft, _ in window.refused.append(draft) }
      window.vault.access = .authorizationRequired
      let check = Gate()
      defer { check.open() }
      var writes = 0
      window.vault.interrupt = { _ in
        writes += 1
        if writes == 3 { window.vault.beforeRead = { try await check.hold() } }
        return false
      }
      window.pickAll(.sendAgain)
      await check.entered()
      // Another window can open one of them while the last is still being checked.
      await another.reload()
      let other = try #require(another.drafts.first { $0.subject == second })
      another.open(other)
      #expect(window.refused == [other] && window.opened.isEmpty)
      check.open()
      try await waitUntil { window.refused.count == 2 }
      #expect(window.refused[1] != other)
      #expect(outgoing.entries.isEmpty && outgoing.drafts.count == 3)
      #expect(outgoing.partialText == "Sending 0 of 3 messages again")
      // The composer can fail to open, so the reason stays until any window has shown it.
      outgoing.open(other)
      #expect(window.refused.count == 3 && window.opened.isEmpty)
      another.explained(other.id)
      outgoing.open(other)
      #expect(window.refused.count == 3 && window.opened == [other])
    }

    private enum Taken: CaseIterable { case edited, explained, open, explainedLater }

    // Another window edits the first one, says why, or already had it open when Send refused it,
    // while the last is still being checked. Or it says why while this window asks about its own Draft.
    @Test(arguments: Taken.allCases)
    private func theComposerSkipsARefusedDraftThatAnotherWindowTook(_ taken: Taken) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two", "Three"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault
      let subjects = outgoing.entries.map(\.draft.subject)
      vault.access = .authorizationRequired
      let check = Gate()
      defer { check.open() }
      var writes = 0
      vault.interrupt = { _ in
        writes += 1
        if writes == 3 { vault.beforeRead = { try await check.hold() } }
        return false
      }
      window.pickAll(.sendAgain)
      await check.entered()
      await outgoing.reload()
      let first = try #require(outgoing.drafts.first { $0.subject == subjects[0] })
      var editor: DraftSession?
      switch taken {
      case .edited:
        vault.document = vault.document?.replacing("\"\(first.subject)\"", with: "\"Edited\"")
        vault.revision += 1
      case .explained: outgoing.explained(first.id)
      case .explainedLater:
        let open = try #require(outgoing.openNextRefused)
        outgoing.openNextRefused = { next in
          outgoing.explained(first.id)
          await open(next)
        }
      case .open:
        editor = try await window.runtime.outbox.repository.open(id: first.id, profile: "personal")
      }
      check.open()
      try await waitUntil { !window.refused.isEmpty }
      #expect((editor != nil) == (taken == .open))
      #expect(window.refused.map(\.subject) == [subjects[1]])
      #expect(window.opened.isEmpty && outgoing.drafts.count == 3)
    }

    // A message that failed before its claim keeps its ID in the next attempt.
    @Test(arguments: [false, true])
    func sendingOneMessageAgainEndsSelecting(refused: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      window.vault.time = try await window.vault.admit().sendAt
      window.vault.access = .authorizationRequired
      _ = try await window.vault.run()
      window.vault.access = .verified
      await window.show(.outbox)
      let outgoing = window.outgoing, failed = try #require(outgoing.entries.first)
      if refused {
        var writes = 0
        window.vault.interrupt = { _ in
          writes += 1
          return writes == 1
        }
      }
      window.pickAll(.sendAgain)
      try await waitUntil { !window.announced.isEmpty }
      if refused {
        #expect(outgoing.refused?.entry == failed && outgoing.selecting?.chosen == [failed.id])
        await outgoing.again(.retry, on: failed)
      }
      #expect(window.announced.last == "Sending 1 of 1 message again")
      #expect(outgoing.entries.map(\.id) == [failed.id] && outgoing.entries[0].state == .waiting)
      #expect(outgoing.selecting == nil)
    }

    // Another window can say why while this one asks about its own Draft.
    @Test(arguments: [false, true])
    func oneRefusedMessageOpensInOnlyOneWindow(elsewhere: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, open = try #require(window.outgoing.openNextRefused)
      window.vault.access = .authorizationRequired
      var asked = false
      outgoing.openNextRefused = { next in
        if elsewhere {
          #expect(throws: Never.self) {
            outgoing.explained(try #require(outgoing.outbox.sendRefusals.keys.first))
          }
        }
        await open(next)
        asked = true
      }
      window.pickAll(.sendAgain)
      try await waitUntil { asked && outgoing.working.isEmpty && outgoing.drafts.count == 1 }
      #expect(window.refused == (elsewhere ? [] : outgoing.drafts) && window.opened.isEmpty)
    }

    // Another window edits the Draft before storage can say what became of the Send. Only the main
    // window may say so.
    @Test func oneUncertainSendIsSaidAsTheOthersAre() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault
      var said = [String]()
      outgoing.announce = { said.append($0) }
      vault.interrupt = { text in
        guard text.contains("\"waiting\"") else { return false }
        vault.interrupt = nil
        vault.beforeRead = {
          vault.document = vault.document?.replacing("\"One\"", with: "\"Edited\"")
          vault.revision += 1
          throw DraftFailure.unavailable
        }
        return true
      }
      window.pickAll(.sendAgain)
      try await waitUntil { !said.isEmpty || !window.announced.isEmpty }
      #expect(window.announced == [outgoing.catalog.text("drafts.sendRefused.conflict")])
      #expect(said.isEmpty && window.refused.isEmpty && window.opened.isEmpty)
    }

    // Another window moves the message to Drafts while this one asks.
    @Test(arguments: [MacInbox.Command.sendAgain, .deleteSelected])
    func oneMessageThatAnotherWindowTookIsNotCounted(command: MacInbox.Command) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .unknown)
      await window.show(.outbox)
      let outgoing = window.outgoing, entry = try #require(outgoing.entries.first)
      outgoing.confirm = { _ in
        let outbox = window.runtime.outbox
        return (try? await outbox.undo(entry, profile: "personal", acknowledgingUnknown: true))
          != nil
      }
      var picked = ListSelection<Draft.ID>()
      picked.selectAll([entry.id])
      outgoing.pick(picked)
      window.inbox.run(command)
      try await waitUntil { !window.announced.isEmpty }
      #expect(
        window.announced == [
          command == .sendAgain
            ? "Sending 0 of 1 message again" : "Deleted 0 of 1 message"
        ])
      #expect(outgoing.entries.count == 1 && outgoing.drafts.count == 1)
      #expect(outgoing.selecting == nil && window.refused.isEmpty)
    }

    private enum AfterUndo: CaseIterable { case nothing, sent, refused, lost, lostAndDelivered }

    // Its ten seconds run while the next message is still being checked. Its Draft can then be sent
    // from the composer, or storage does not say that it saved the Undo until the list is read. Both
    // can happen, and that message can reach Sent first.
    @Test(arguments: AfterUndo.allCases)
    private func aMessageSentAgainCanBeUndoneBeforeTheOthersAreSent(_ next: AfterUndo) async throws
    {
      let window = try await Window()
      defer { window.close() }
      let vault = window.vault, outgoing = window.outgoing
      for _ in 0..<2 {
        var draft = try vault.draft()
        draft.id = .unique()
        vault.time = max(vault.time, try await vault.admit(draft).sendAt)
      }
      vault.access = .authorizationRequired
      _ = try await vault.run()
      vault.access = .verified
      await window.show(.outbox)
      let ids = Set(outgoing.selectable)
      #expect(outgoing.entries.map(\.state) == [.failed, .failed])
      let check = Gate(), lost = next == .lost || next == .lostAndDelivered
      defer { check.open() }
      var writes = 0
      vault.interrupt = { _ in
        writes += 1
        // The first message is back in the Outbox, and the second has just left it.
        if writes == 3 { vault.beforeRead = { try await check.hold() } }
        if writes == 4, lost { failReads() }
        return writes == 4 && lost || writes == 5 && next == .refused
      }
      func failReads() {
        vault.beforeRead = {
          failReads()
          throw DraftFailure.unavailable
        }
      }
      vault.lostWrite = lost
      window.pickAll(.sendAgain)
      await check.entered()
      await outgoing.reload()
      let first = try #require(outgoing.entries.first)
      #expect(outgoing.entries.count == 1 && first.state == .waiting && ids.contains(first.id))
      await outgoing.perform(.edit, on: first)
      #expect(window.opened.map(\.id) == (lost ? [] : [first.id]))
      #expect(!outgoing.working.isEmpty)
      vault.beforeRead = nil
      if next != .nothing, next != .lost {
        let outbox = window.runtime.outbox
        let drafts = try await outbox.repository.list(profile: "personal")
        let undone = try #require(drafts.first { $0.draft.id == first.id })
        let sent = try? await outbox.admit(undone, profile: "personal")
        #expect((sent != nil) == (next != .refused))
        if next == .lostAndDelivered {
          vault.time = try #require(sent).sendAt
          vault.answer = .response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
          #expect(try await vault.run() == nil)
        }
      }
      check.open()
      try await waitUntil { !window.announced.isEmpty }
      #expect(window.announced == ["Sending 1 of 2 messages again"])
      #expect(
        outgoing.drafts.map(\.id) == (next == .sent || next == .lostAndDelivered ? [] : [first.id]))
      #expect(outgoing.entries.count == (next == .sent ? 2 : 1))
      #expect(outgoing.entries.allSatisfy { $0.state == .waiting })
    }

    // The deletion is saved, but its reply is lost.
    @Test(arguments: [Outgoing.Folder.drafts, .outbox])
    func aLostReplyStillCountsWhatWasDeleted(folder: Outgoing.Folder) async throws {
      let window = try await Window()
      defer { window.close() }
      if folder == .outbox {
        try await window.send(["One", "Two"], .tooLarge)
      } else {
        for _ in 0..<2 {
          var draft = try window.vault.draft()
          draft.id = .unique()
          _ = try await DraftRepository(window.vault).create(draft, profile: "personal")
        }
      }
      await window.show(folder)
      let outgoing = window.outgoing
      var writes = 0
      window.vault.lostWrite = true
      window.vault.interrupt = { _ in
        writes += 1
        return writes == 1
      }
      window.changes = 0
      window.pickAll(.deleteSelected)
      try await waitUntil { !window.announced.isEmpty }
      #expect(
        window.announced == [
          folder == .outbox ? "Deleted 2 of 2 messages" : "Deleted 2 of 2 drafts"
        ])
      #expect(outgoing.selectable.isEmpty && outgoing.partial == nil && outgoing.selecting == nil)
      #expect(window.changes == (folder == .outbox ? 2 : 1))
    }

    // The first deletion is not saved. Another window edits that message before storage answers.
    @Test func aMessageThatAnotherWindowMovedToDraftsIsNotDeleted() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault, first = outgoing.entries[0]
      var writes = 0
      vault.interrupt = { _ in
        writes += 1
        guard writes == 1 else { return false }
        vault.beforeRead = {
          _ = try await vault.reopen().undo(first, profile: "personal")
          throw DraftFailure.unavailable
        }
        return true
      }
      window.pickAll(.deleteSelected)
      try await waitUntil { !window.announced.isEmpty }
      #expect(window.announced == ["Deleted 1 of 2 messages"])
      let left = try #require(outgoing.drafts.first)
      #expect(outgoing.drafts.count == 1 && outgoing.entries.isEmpty)
      #expect(left.subject == first.draft.subject && left.id != first.id)
    }

    // Try Again first returns the message to Drafts. Storage does not say whether it saved that.
    @Test(arguments: [1, 2], [false, true])
    func aMessageThatTryAgainOnlyReturnedToDraftsSaysSo(count: Int, saved: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(Array(["One", "Two"].prefix(count)), .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, vault = window.vault, first = outgoing.entries[0]
      var writes = 0
      vault.lostWrite = saved
      vault.interrupt = { _ in
        writes += 1
        if writes == 1 {
          vault.beforeRead = {
            vault.beforeRead = { throw DraftFailure.unavailable }
            throw DraftFailure.unavailable
          }
        }
        return writes == 1
      }
      window.pickAll(.sendAgain)
      try await waitUntil {
        writes >= count * 2 - 1 && outgoing.working.isEmpty
          && (saved ? !window.refused.isEmpty : outgoing.selecting?.chosen == [first.id])
          && window.announced.count == (saved && count == 1 ? 0 : 1)
      }
      #expect(
        window.announced
          == (count == 2
            ? ["Sending 1 of 2 messages again"]
            : saved ? [] : ["Couldn’t return “One” to Drafts."]))
      #expect(outgoing.entries.filter { $0.state == .waiting }.count == count - 1)
      #expect(outgoing.entries.contains(first) != saved)
      guard saved else { return #expect(window.refused.isEmpty && outgoing.drafts.isEmpty) }
      #expect(outgoing.drafts == window.refused && window.opened.isEmpty)
      // The Draft still says why until its composer has.
      outgoing.open(try #require(outgoing.drafts.first))
      #expect(window.refused.count == 2 && window.opened.isEmpty)
    }

    // Storage saves the last one without saying so, and cannot be read until the list is. With
    // `again`, it cannot be read after that either.
    @Test(
      arguments: [
        (MacInbox.Command.sendAgain, 4, 2, "Sending %d of %d messages again"),
        (.moveToDrafts, 2, 1, "Moved %d of %d messages to Drafts"),
        (.deleteSelected, 2, 1, "Deleted %d of %d messages"),
      ], [(1, false), (1, true), (2, false), (2, true)])
    func aSaveThatOnlyTheListConfirmsCounts(
      _ kind: (command: MacInbox.Command, write: Int, reads: Int, said: String),
      _ run: (count: Int, again: Bool)
    ) async throws {
      let window = try await Window()
      defer { window.close() }
      let count = run.count
      try await window.send(Array(["One", "Two"].prefix(count)), .tooLarge)
      await window.show(.outbox)
      let said = String(format: kind.said, count, count)
      try await expectLate(
        window, kind.command, write: kind.write * count / 2, reads: kind.reads, again: run.again,
        said: kind.command == .moveToDrafts && count == 1
          ? [] : [count == 1 ? said.replacing("messages", with: "message") : said])
      // One message that returned to Drafts opens there.
      let opens = kind.command == .moveToDrafts && count == 1
      #expect(window.opened == (opens ? window.outgoing.drafts : []))
      #expect(window.opened.count == (opens ? 1 : 0))
    }

    @Test(arguments: [false, true])
    func aDeletionOfDraftsThatOnlyTheListConfirmsCounts(again: Bool) async throws {
      let window = try await Window()
      defer { window.close() }
      for _ in 0..<2 {
        var draft = try window.vault.draft()
        draft.id = .unique()
        _ = try await DraftRepository(window.vault).create(draft, profile: "personal")
      }
      await window.show(.drafts)
      try await expectLate(
        window, .deleteSelected, write: 1, reads: 1, again: again,
        said: ["Deleted 2 of 2 drafts"])
    }

    private func expectLate(
      _ window: Window, _ command: MacInbox.Command, write: Int, reads: Int, again: Bool,
      said: [String]
    ) async throws {
      let outgoing = window.outgoing, vault = window.vault
      let subjects = (outgoing.entries.map(\.draft) + outgoing.drafts).map(\.subject).sorted()
      var spoken = [String](), writes = 0
      outgoing.announce = { spoken.append($0) }
      vault.lostWrite = true
      // The list reads storage twice.
      var answers = Array(repeating: false, count: reads) + (again ? [true, true, false] : [])
      func answer() {
        vault.beforeRead = {
          let answered = answers.removeFirst()
          if !answers.isEmpty { answer() }
          if !answered { throw DraftFailure.unavailable }
        }
      }
      vault.interrupt = { _ in
        writes += 1
        if writes == write { answer() }
        return writes == write
      }
      window.pickAll(command)
      try await waitUntil {
        writes >= write && answers.count <= (again ? 1 : 0) && outgoing.working.isEmpty
          && outgoing.selecting == nil && window.announced.count + window.opened.count >= 1
      }
      #expect(window.announced == said && spoken.isEmpty && window.refused.isEmpty)
      #expect(outgoing.partial == nil && outgoing.refused == nil)
      #expect(outgoing.entries.allSatisfy { $0.state == .waiting })
      #expect(
        outgoing.entries.map(\.draft.subject).sorted() == (command == .sendAgain ? subjects : []))
      #expect(outgoing.drafts.map(\.subject).sorted() == (command == .moveToDrafts ? subjects : []))
    }

    @Test func severalProvidersAskToCheckEachMailbox() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One"], .unknown)
      try await window.send(["Two"], .unknown, from: "outlook")
      window.vault.providers["outlook"] = .microsoft
      await window.show(.outbox)
      window.confirms = false
      for removed in [false, true] {
        // The providers of removed mailboxes are not known.
        window.vault.receiveOnly = removed
        window.inbox.run(.clearSelection)
        window.pickAll(.moveToDrafts)
        try await waitUntil {
          window.questions.count == (removed ? 2 : 1) && window.inbox.allows(.moveToDrafts)
        }
        #expect(
          window.questions.last?.detail
            == "The mail providers may already have sent these messages. "
            + "Check Sent in each sending mailbox before sending either one again.")
      }
    }

    @Test(arguments: [MacInbox.Command.moveToDrafts, .sendAgain, .deleteSelected])
    func theOutboxChangesItsFailedMessagesTogether(command: MacInbox.Command) async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, sent = window.vault.submissions.count
      window.inbox.run(.selectAll)
      #expect(outgoing.selectedDetail == "Neither message was sent.")
      #expect(outgoing.selectionOffers == ["Move to Drafts", "Try Again…", "Delete…"])
      #expect(window.inbox.allows(command))
      window.inbox.run(command)
      try await waitUntil { outgoing.selecting == nil && outgoing.partial == nil }
      switch command {
      case .moveToDrafts:
        #expect(outgoing.entries.isEmpty && outgoing.drafts.count == 2 && window.opened.isEmpty)
      case .sendAgain:
        #expect(outgoing.entries.map(\.state) == [.waiting, .waiting])
      default: #expect(outgoing.entries.isEmpty && outgoing.drafts.isEmpty)
      }
      let title: String? =
        switch command {
        case .moveToDrafts: nil
        case .sendAgain: "Try sending 2 messages again?"
        default: "Delete 2 messages?"
        }
      #expect(window.questions.map(\.title) == [title].compactMap(\.self))
      #expect(window.vault.submissions.count == sent)
    }

    // One failed message is sent again without a question, but two were picked when it was asked.
    @Test func aCommandActsOnWhatWasPickedWhenItWasChosen() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing
      window.confirms = false
      window.pickAll(.sendAgain)
      outgoing.toggle(outgoing.entries[0].id, extending: false)
      try await waitUntil { !window.questions.isEmpty && outgoing.working.isEmpty }
      #expect(window.questions.map(\.title) == ["Try sending 2 messages again?"])
      #expect(outgoing.entries.map(\.state) == [.failed, .failed])
    }

    @Test func thePaneStillSaysWhyOneIsLeftOnceAnotherHasGone() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing, entries = outgoing.entries
      window.vault.interrupt = { _ in true }
      window.failReadsAfterAction()
      window.pickAll(.deleteSelected)
      try await waitUntil { outgoing.failed && outgoing.partial != nil }
      // Another window deletes one before the list can be read.
      window.vault.interrupt = nil
      window.vault.beforeRead = nil
      try await window.vault.reopen().delete(entries[0], profile: "personal")
      await outgoing.reload()
      #expect(outgoing.selecting?.chosen == [entries[1].id])
      #expect(
        outgoing.selectedDetail == "Couldn’t delete this message. It’s still in the Outbox.")
    }

    @Test func theOutboxOffersOnlyWhatEveryPickedMessageTakes() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["Failed"], .tooLarge)
      try await window.send(["Unknown"], .unknown)
      _ = try await window.vault.admit()
      await window.show(.outbox)
      let inbox = window.inbox, outgoing = window.outgoing
      inbox.run(.selectAll)
      #expect(outgoing.selectedDetail == "1 failed · 1 waiting · 1 delivery unknown")
      #expect(!inbox.allows(.sendAgain) && !inbox.allows(.deleteSelected))
      window.confirms = false
      inbox.run(.moveToDrafts)
      try await waitUntil { window.questions.count == 1 && inbox.allows(.moveToDrafts) }
      #expect(window.questions[0].title == "Move 3 messages to Drafts?")
      #expect(window.questions[0].detail.contains("Gmail may already have sent “Unknown”."))
      #expect(outgoing.entries.count == 3 && outgoing.selecting?.chosen.count == 3)
      for (state, detail) in [
        (OutboxEntry.State.failed, "1 waiting · 1 delivery unknown"),
        (.waiting, "1 failed · 1 delivery unknown"), (.unknown, "1 failed · 1 waiting"),
      ] {
        let left = try #require(outgoing.entries.first { $0.state == state }).id
        outgoing.toggle(left, extending: false)
        #expect(outgoing.selectedDetail == detail)
        outgoing.toggle(left, extending: false)
      }
      // Without the waiting one, the others can be deleted, but not sent again together.
      let waiting = try #require(outgoing.entries.first { $0.state == .waiting })
      outgoing.toggle(waiting.id, extending: false)
      #expect(inbox.allows(.deleteSelected) && !inbox.allows(.sendAgain))
    }

    @Test func aRefusedMessageStaysPickedInTheOutbox() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing
      var writes = 0
      window.vault.interrupt = { _ in
        writes += 1
        return writes > 1
      }
      window.pickAll(.deleteSelected)
      try await waitUntil { outgoing.partial != nil }
      #expect(outgoing.partialText == "Deleted 1 of 2 messages")
      #expect(outgoing.entries.count == 1)
      #expect(outgoing.selecting?.chosen == Set(outgoing.entries.map(\.id)))
      #expect(
        outgoing.selectedDetail == "Couldn’t delete this message. It’s still in the Outbox.")
    }

    // The list fails to load while the question is open, and also after the action when `last`.
    @Test(arguments: [(1, 0), (2, 0), (2, 1)], [false, true])
    func aFailedReadMeanwhileKeepsWhatIsLeftPicked(
      _ messages: (count: Int, deleted: Int), last: Bool
    ) async throws {
      let (count, deleted) = messages
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"].suffix(count), .tooLarge)
      await window.show(.outbox)
      let outgoing = window.outgoing
      var writes = 0
      window.vault.interrupt = { _ in
        writes += 1
        return writes > deleted
      }
      outgoing.confirm = { _ in
        window.vault.beforeRead = { throw DraftFailure.unavailable }
        await outgoing.reload()
        #expect(outgoing.failed && outgoing.selecting == nil)
        if last {
          // The list loads again first, so that only the read after the action fails it.
          await outgoing.reload()
          window.failReadsAfterAction()
        }
        return true
      }
      window.pickAll(.deleteSelected)
      try await waitUntil {
        outgoing.working.isEmpty && writes == count && outgoing.failed == last
          && (outgoing.partial != nil || !window.announced.isEmpty)
      }
      // With a list, the pane says that none was deleted.
      let said = count == 1 ? "Couldn’t delete “Two”." : "Deleted \(deleted) of 2 messages"
      #expect(window.announced == (count == 2 && deleted == 0 && !last ? [] : [said]))
      if last {
        #expect(outgoing.selecting == nil)
        await window.readable()
      }
      #expect(outgoing.entries.count == count - deleted)
      #expect(outgoing.selecting?.chosen == Set(outgoing.entries.map(\.id)))
      if count == 1 {
        // The toast ends once the Outbox cannot be read.
        #expect((outgoing.refusedText == nil) == last)
      } else {
        #expect(outgoing.partialText == (deleted == 0 ? nil : "Deleted 1 of 2 messages"))
        #expect(outgoing.selectedDetail?.hasPrefix("Couldn’t delete") == true)
      }
    }

    /// A pane wider than a small window's reader column made AppKit lay out until it crashed.
    @Test func thePaneFitsASmallReaderColumn() async throws {
      let window = try await Window()
      defer { window.close() }
      try await window.send(["One", "Two"], .tooLarge)
      await window.show(.outbox)
      window.inbox.run(.selectAll)
      let pane = NSHostingController(
        rootView: MacSelectedOutgoing(
          inbox: window.inbox, model: window.outgoing, colors: MailColors(scheme: .light)))
      let column = CGSize(width: 240, height: 200)
      #expect(pane.sizeThatFits(in: column) == column)
    }
  }
#endif
