#if os(macOS)
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import Testing

  @Suite(.timeLimit(.minutes(1))) @MainActor struct MailboxNavigationTests {
    private func scene(_ workers: [MailboxWorker]) -> MobileScene {
      MobileScene(
        connections: workers.map { InboxConnection(address: "a@example.org", worker: $0) {} },
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
    }

    @Test func sidebarFollowsMailboxesTheWindowDoesNotList() async throws {
      let other = Gmail(count: 1)
      let workers = [await Gmail(count: 1).worker(), await other.worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      // The other mailbox's label has a saved view, which its section counts.
      let browsing = try await workers[1].open(profile: "personal")
      _ = try await workers[1].folder("Label_2", in: browsing)
      await workers[1].close(browsing)
      let shown = MailboxDestination.mailbox(workers[0].scope, folder: "Label_2")
      let id = other.scope.connection.id
      let window = try #require(
        MacInbox(
          profile: "personal",
          connections: workers.map { InboxConnection(address: "a", worker: $0) {} }))
      window.go(shown)
      let mobile = scene(workers)
      mobile.navigate(.list(shown))
      let watches = [Task { await window.observe() }, Task { await mobile.observe() }]
      defer { for watch in watches { watch.cancel() } }
      func counts(_ inbox: Int, _ label: Int) -> Bool {
        [window.mailboxes, mobile.mailboxes].allSatisfy {
          $0.unread[id]?["INBOX"] == inbox && $0.unread[id]?["Label_2"] == label
        }
      }
      try await waitUntil { counts(1, 1) }

      await other.change(["2"], to: ["INBOX", "UNREAD", "Label_2"], event: "messagesAdded")
      try await workers[1].refresh(allowBackfill: { false })
      try await waitUntil { counts(2, 2) }
      await other.failListing("Label_2")
      await other.expire()
      try await workers[1].refresh(allowBackfill: { false })
      try await waitUntil {
        [window.mailboxes, mobile.mailboxes].allSatisfy { $0.failed[id] == ["Label_2"] }
      }
      #expect(
        window.destination == shown && window.model.snapshot?.coverage.count == 1
          && mobile.destination == shown && mobile.inbox.snapshot?.coverage.count == 1)
      // Only the Mac offers recovery for the mailboxes it does not list.
      #expect(mobile.inbox.snapshot?.otherConnections.isEmpty == true)
    }

    @Test func relaunchReopensTheLabelAndItsMessage() async throws {
      let store = Gmail(count: 2)
      let workers = [await Gmail(count: 1).worker(), await store.worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let label = MailboxDestination.mailbox(store.scope, folder: "Label_2")
      let first = scene(workers)
      first.navigate(.list(label))
      let watch = Task { await first.observe() }
      try await waitUntil { first.inbox.snapshot?.rows.count == 2 }
      first.inbox.select(first.inbox.snapshot?.rows.first { $0.message.id == "2" }?.id)
      let place = try #require(first.place)
      // Scene storage is outside the vault.
      #expect(
        ![place.mailbox, place.view, place.reader].contains { $0?.contains("Label") == true })
      watch.cancel()
      await watch.value

      let second = scene(workers)
      second.restore(place)
      // The window keeps the place until the mailbox names its folder again.
      #expect(second.place == place)
      let reopened = Task { await second.observe() }
      try await waitUntil { second.inbox.snapshot != nil }
      second.loaded()
      #expect(second.destination == label && second.inbox.selection?.message == "2")
      #expect(second.place == place)

      // A label that Gmail removed leaves the sidebar, and its window returns to the Inbox.
      await store.failLabels(GmailReply(status: 200, body: #"{"labels":[]}"#))
      try await workers[1].refresh(allowBackfill: { false })
      try await waitUntil { second.destination == .mailbox(store.scope, folder: nil) }
      #expect(second.mailboxes.folders[store.scope.connection.id]?.isEmpty == true)
      reopened.cancel()
      await reopened.value

      let third = scene(workers)
      third.restore(place)
      let inbox = Task { await third.observe() }
      defer { inbox.cancel() }
      try await waitUntil { third.inbox.snapshot != nil }
      third.loaded()
      #expect(third.destination == .mailbox(store.scope, folder: nil))
      #expect(third.inbox.selection == nil && third.place?.view == nil)
    }

    @Test func relaunchPagesBackToAnOlderMessage() async throws {
      let worker = await Gmail(count: 310).worker()
      try await worker.refresh()
      let first = scene([worker])
      first.navigate(.allInboxes)
      let watch = Task { await first.observe() }
      try await waitUntil { first.inbox.snapshot != nil }
      let newest = Set(try #require(first.inbox.snapshot).rows.map(\.id))
      while let page = first.inbox.snapshot?.nextPage {
        await first.inbox.showOlder(page)
        try await waitUntil { first.inbox.snapshot?.nextPage != page }
      }
      let older = try #require(first.inbox.snapshot?.rows.last { !newest.contains($0.id) })
      first.inbox.select(older.id)
      let place = try #require(first.place)
      #expect(place.pages > 0)
      watch.cancel()
      await watch.value

      let second = scene([worker])
      second.restore(place)
      let reopened = Task { await second.observe() }
      defer { reopened.cancel() }
      try await waitUntil { second.inbox.snapshot != nil }
      second.loaded()
      #expect(second.allInboxes && second.inbox.selection == older.id)
    }

    @Test(arguments: [
      MailboxDestination.pins, .unified(.sent), .unified(.archive), .unified(.all),
      .unified(.spam), .unified(.trash),
    ])
    func relaunchReopensTheCombinedView(_ view: MailboxDestination) async throws {
      let workers = [await Gmail(count: 1).worker(), await Gmail(count: 1).worker()]
      let first = scene(workers)
      first.navigate(.list(view))
      let place = try #require(first.place)
      // Its other mailbox still shows the view when the one it was opened from is gone.
      for remaining in [workers, [workers[1]]] {
        let second = scene(remaining)
        second.restore(place)
        #expect(second.destination == view && second.place?.view == place.view)
      }
    }

    @Test func combinedTrashListsEveryMailboxAndRestoresARow() async throws {
      let stores = [Gmail(count: 1), Gmail(count: 1)]
      var workers = [MailboxWorker]()
      for store in stores {
        workers.append(await store.worker())
        try await workers.last?.refresh(allowBackfill: { false })
        await store.change(["1"], to: ["TRASH"], event: "labelsAdded")
        try await workers.last?.refresh(allowBackfill: { false })
      }
      let mobile = scene(workers)
      mobile.navigate(.list(.unified(.trash)))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      let row = try #require(
        mobile.inbox.snapshot?.rows.first { $0.id.thread.scope == stores[1].scope })
      #expect(mobile.inbox.snapshot?.removed(row) == .trash && mobile.inbox.canRestore(row))
      mobile.moveToInbox(row.id, from: .trash)
      try await waitUntil { await stores[1].state("1").contains("INBOX") }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
      #expect(await stores[0].state("1") == ["TRASH"])
    }

    @Test func microsoftTrashIsReadInAWindowOpenedBeforeAnyRefresh() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await MailboxWorker(mailbox: store, profile: "personal").refresh(
        allowBackfill: { false })
      // A relaunched worker has not discovered which folder is Trash.
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let mobile = scene([worker])
      mobile.navigate(.list(.unified(.trash)))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { await worker.published?.views?.first?.label == "TRASH" }
      try await waitUntil { await worker.published?.views?.first?.checkpoint != nil }
      try await waitUntil { mobile.inbox.snapshot?.coverage.first?.folders == ["TRASH"] }
    }

    @Test func choosingAProfileListsItsMailboxesFromTheSamePage() async throws {
      let workers = [
        await Gmail(count: 1).worker(),
        MailboxWorker(mailbox: Gmail(count: 1, profile: "work"), profile: "work"),
      ]
      let mobile = scene(workers)
      mobile.showsMailboxes = true
      mobile.navigate(.profile("work"))
      #expect(mobile.showsMailboxes && mobile.allInboxes && mobile.activeProfile == "work")
      #expect(mobile.profileMailboxes.map(\.worker.scope) == [workers[1].scope])
      mobile.navigate(.list(.unified(.sent)))
      #expect(!mobile.showsMailboxes && mobile.destination == .unified(.sent))
      mobile.showsMailboxes = true
      mobile.navigate(.search)
      #expect(!mobile.showsMailboxes && mobile.searching)
    }
  }
#endif
