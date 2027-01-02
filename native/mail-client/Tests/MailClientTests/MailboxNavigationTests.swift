#if os(macOS)
  import AppKit
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import MailScenarios
  import SwiftUI
  import Synchronization
  import Testing

  /// Reads the inbox again on each change, as the app's window does.
  private struct InboxWindow: View {
    let inbox: MacInbox
    var body: some View { inbox.view { _, _ in EmptyView() } }
  }

  @Suite(.hangLimit) @MainActor struct MailboxNavigationTests {
    private func listed(_ label: String, by worker: MailboxWorker) async throws {
      try await waitUntil {
        await worker.published?.views?.contains { $0.label == label && $0.listing == nil } == true
      }
    }

    /// Refreshes until `condition` holds. One refresh can join the one that opening a label began,
    /// which may have read the server before the test changed it.
    private func refresh(
      _ worker: MailboxWorker, line: Int = #line, until condition: () async throws -> Bool
    ) async throws {
      try await waitUntil(line: line) {
        try await worker.refresh(allowBackfill: { false })
        return try await condition()
      }
    }

    private func scene(
      _ workers: [MailboxWorker], preferences: PreferenceStore? = nil,
      readOnOpen: ReadOnOpen? = nil, window: String = "", places: PlaceFile? = nil,
      replacing previous: MobileScene? = nil
    ) -> MobileScene {
      MobileScene(
        connections: workers.map {
          InboxConnection(address: "a@example.org", worker: $0, readOnOpen: readOnOpen) {}
        },
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        preferences: preferences, window: window, places: places, replacing: previous)
    }

    private final class PlaceFile: PlaceOperations {
      var saved = [String: Data]()
      var fails = false
      /// Holds the next read after it found its place, or the next save before it writes.
      var reading, writing: Gate?
      func place(window: String) async -> Data? {
        let place = saved[window]
        if let gate = reading.take() { try? await gate.hold() }
        return place
      }
      func save(_ place: Data, window: String) async throws {
        if let gate = writing.take() { try? await gate.hold() }
        if fails { throw MailboxFailure.unavailable }
        saved[window] = place
      }
    }

    /// #4930: iOS saves scene storage only when the app leaves the screen.
    @Test func aWindowKilledOnScreenReopensItsLastPlace() async throws {
      let store = Gmail(count: 2)
      let workers = [await Gmail(count: 1).worker(), await store.worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let label = MailboxDestination.mailbox(store.scope, folder: "Label_2")
      let file = PlaceFile()
      let first = scene(workers, window: "one", places: file)
      first.reopen()
      first.navigate(.list(label))
      let watch = Task { await first.observe() }
      try await waitUntil { first.inbox.snapshot?.rows.count == 2 }
      first.keepPlace()
      // The newest of two changes is the one that stays saved.
      first.inbox.select(first.inbox.snapshot?.rows.first { $0.message.id == "2" }?.id)
      first.keepPlace()
      await first.saving?.value
      watch.cancel()
      await watch.value
      let bytes = try #require(file.saved["one"])
      #expect(!String(decoding: bytes, as: UTF8.self).contains("Label"))

      func opens(_ scene: MobileScene, at destination: MailboxDestination, _ message: String?)
        async throws
      {
        scene.reopen()
        let watch = Task { await scene.observe() }
        try await waitUntil { scene.inbox.snapshot != nil }
        scene.loaded()
        #expect(scene.destination == destination && scene.inbox.selection?.message == message)
        watch.cancel()
        await watch.value
      }
      let second = scene(workers, window: "one", places: file)
      try await opens(second, at: label, "2")
      let inbox = MailboxDestination.mailbox(workers[0].scope, folder: nil)
      try await opens(scene(workers, window: "two", places: file), at: inbox, nil)

      // The account's next runtime continues from the window, also before its place is saved and
      // after the window hid its mail, which closed the message.
      file.saved = [:]
      second.retire()
      let third = scene(workers, window: "one", places: file, replacing: second)
      try await opens(third, at: label, "2")
      #expect(file.saved["one"] != nil)

      // Without its mailbox, a place keeps a view of the whole Profile, but only of its own.
      file.saved["one"] = Data(#"{"profile":"personal","view":{"unified":"PINS"}}"#.utf8)
      let pins = scene(workers, window: "one", places: file)
      pins.reopen()
      await pins.reopening?.value
      #expect(pins.destination == .pins)
      // What the person chose before the place was read stays open, also in the next launch and
      // where the choice leaves the window at its Inbox.
      let saved = file.saved
      let gone = try workers.map { worker in
        MailDestination.message(
          account: worker.scope.account.id, connection: worker.scope.connection.id,
          epoch: try #require(worker.scope.connection.epoch), message: "gone")
      }
      let choices: [(MobileScene) -> Void] = [
        { $0.navigate(.list(inbox)) }, { $0.navigate(.profile("personal")) },
        { $0.navigate(.search) }, { $0.filtering = true }, { $0.showsMailboxes = true },
        { $0.receive(gone[0]) },
        // A notification and a link can arrive together.
        {
          $0.receive(gone[1]); $0.receive(gone[0])
        },
      ]
      for choose in choices {
        file.saved = saved
        let chosen = scene(workers, window: "one", places: file)
        chosen.reopen()
        choose(chosen)
        chosen.searching = false
        await chosen.reopening?.value
        #expect(chosen.destination == inbox)
        await chosen.saving?.value
        #expect(file.saved != saved)
        try await opens(scene(workers, window: "one", places: file), at: inbox, nil)
      }
      // So does one that comes while the earlier place is on its way.
      file.saved = saved
      let read = Gate()
      file.reading = read
      let late = scene(workers, window: "one", places: file)
      late.reopen()
      await read.entered()
      late.navigate(.list(inbox))
      await late.saving?.value
      read.open()
      await late.reopening?.value
      #expect(late.destination == inbox)

      // The last runtime can still be saving when the next one saves a newer place.
      let write = Gate()
      file.writing = write
      late.navigate(.list(.allInboxes))
      late.keepPlace()
      await write.entered()
      late.navigate(.list(.pins))
      late.retire()
      let newer = scene(workers, window: "one", places: file, replacing: late)
      newer.navigate(.list(inbox))
      // Long enough for a save that does not wait.
      try await Task.sleep(for: .milliseconds(50))
      write.open()
      await late.saving?.value
      await newer.saving?.value
      try await opens(scene(workers, window: "one", places: file), at: inbox, nil)
      file.saved["one"] = Data(#"{"profile":"work","view":{"unified":"PINS"}}"#.utf8)
      let other = scene(workers, window: "one", places: file)
      other.reopen()
      await other.reopening?.value
      #expect(other.destination == inbox)
      // The Profile's place waits for it, also in the account's next runtime.
      other.retire()
      let work = MailboxWorker(mailbox: Gmail(count: 1, profile: "work"), profile: "work")
      let back = scene(workers + [work], window: "one", places: file, replacing: other)
      back.reopen()
      await back.reopening?.value
      #expect(back.destination == .pins && back.activeProfile == "work")

      // A place that only waits for its mailbox, and could not be saved, does not give way to an
      // earlier one, also where another mailbox was removed from that.
      let removed = MailboxWorker(mailbox: Gmail(count: 1, profile: "work"), profile: "work")
      let last = scene(workers + [work, removed], window: "one", places: file)
      file.fails = true
      last.navigate(.list(.mailbox(removed.scope, folder: nil)))
      await last.saving?.value
      for earlier in [
        #"{"profile":"personal","view":{"mailbox":"gone","unified":"PINS"}}"#,
        #"{"profile":"work","view":{}}"#,
      ] {
        file.saved["one"] = Data(earlier.utf8)
        let waiting = scene(workers + [work], window: "one", places: file, replacing: last)
        waiting.reopen()
        await waiting.reopening?.value
        #expect(waiting.destination == inbox)
        let again = scene(
          workers + [work, removed], window: "one", places: file, replacing: waiting)
        again.reopen()
        #expect(again.destination == .mailbox(removed.scope, folder: nil))
        await again.saving?.value
      }
      // A window whose mailbox was removed reads the saved place, which keeps its Profile.
      file.fails = false
      last.keepPlace()
      await last.saving?.value
      file.saved["one"] = Data(#"{"profile":"work","view":{}}"#.utf8)
      let rest = scene(workers + [work], window: "one", places: file, replacing: last)
      rest.reopen()
      await rest.reopening?.value
      #expect(rest.allInboxes && rest.activeProfile == "work")
    }

    @Test func inboxHeadingNamesItsOldestUpdate() async throws {
      let store = Gmail(count: 1)
      let time = Mutex<Int64>(1_797_242_410_000)
      let workers = [
        MailboxWorker(mailbox: store, profile: "personal", now: { time.withLock { $0 } }),
        MailboxWorker(
          mailbox: Gmail(count: 1), profile: "personal", now: { 1_797_242_420_000 }),
      ]
      let mobile = scene(workers)
      mobile.navigate(.list(.allInboxes))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await workers[0].refresh(allowBackfill: { false })
      try await waitUntil {
        mobile.inbox.snapshot?.coverage.contains { $0.synchronizedAt != nil } == true
      }
      #expect(mobile.updatedAt == nil)
      try await workers[1].refresh(allowBackfill: { false })
      try await waitUntil { mobile.updatedAt != nil }
      #expect(mobile.updatedAt == Date(timeIntervalSince1970: 1_797_242_410))
      // A failed refresh keeps the saved time but not the claim of being up to date.
      await store.failRequests(.unavailable)
      try? await workers[0].refresh(allowBackfill: { false })
      try await waitUntil { mobile.inbox.syncStatus == .attention(count: 1) }
      #expect(mobile.updatedAt == nil)
      #expect(mobile.inbox.snapshot?.coverage.allSatisfy { $0.synchronizedAt != nil } == true)
      await store.failRequests(nil)
      time.withLock { $0 = 1_797_242_430_000 }
      // Its next refresh leaves the other mailbox as the oldest.
      try await workers[0].refresh(allowBackfill: { false })
      try await waitUntil { mobile.updatedAt == Date(timeIntervalSince1970: 1_797_242_420) }
      mobile.navigate(.list(.mailbox(workers[0].scope, folder: "Label_2")))
      let label = Task { await mobile.observe() }
      defer { label.cancel() }
      try await waitUntil {
        mobile.inbox.syncStatus == .idle
          && mobile.inbox.syncRows(mobile.connections).updated != nil
      }
      #expect(mobile.updatedAt == nil)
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

    @Test func shortSidebarScrollsAboveItsFooterAndKeepsItsPlace() async throws {
      let workers = await [Gmail(count: 1).worker(), Gmail(count: 1).worker()]
      let runtime = RefreshCoordinator(
        outbox: DeliveryFixture().reopen(), workers: [], hold: { _ in false },
        release: {}, route: { _ in nil }, reconcile: { _ in })
      defer { runtime.retire() }
      let outgoing = Outgoing(
        profile: "personal", runtime: runtime, catalog: InterfaceCatalog()
      ) { _ in }
      let inbox = try #require(
        MacInbox(
          profile: "personal",
          connections: workers.map { InboxConnection(address: "a", worker: $0) {} },
          outgoing: outgoing))
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1280, height: 300), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      let content = NSHostingView(rootView: InboxWindow(inbox: inbox))
      content.sizingOptions = []
      window.contentView = content
      window.orderFront(nil)
      func sidebar(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.frame.width < 300 { return scroll }
        return view.subviews.lazy.compactMap { sidebar(in: $0) }.first
      }
      var found: NSScrollView?
      try await waitUntil {
        content.layoutSubtreeIfNeeded()
        found = sidebar(in: content)
        return found != nil
      }
      let list = try #require(found)
      // Drafts and Settings stay below the rows, so none can show through them.
      let footer = NSHostingView(
        rootView: inbox.sidebarActions(colors: MailColors(scheme: .light))
          .frame(width: list.frame.width))
      #expect(list.convert(list.bounds, to: nil).minY >= footer.fittingSize.height)
      let top = list.contentView.bounds.minY
      let model = inbox.model
      inbox.go(.mailbox(workers[1].scope, folder: nil))
      try await waitUntil { inbox.model !== model && inbox.model.snapshot != nil }
      try await waitUntil {
        sidebar(in: content) !== list || list.contentView.bounds.minY > top
      }
      #expect(sidebar(in: content) === list)
    }

    // The end of a long message stayed behind the Search bar (#4860).
    @Test func aLongMessageScrollsAboveTheSearchBar() async throws {
      let gmail = Gmail(count: 1)
      let worker = await gmail.worker()
      try await worker.refresh(allowBackfill: { false })
      let text = Array(repeating: "Lisbon", count: 200).joined(separator: "\n")
      let body = CachedBody(
        version: 2, id: "1", text: text, html: nil, excluded: nil, images: nil, attachments: [])
      try await gmail.cache(
        String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
        revision: gmail.read().revision)
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}]))
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1280, height: 600), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      let bar: CGFloat = 72
      let content = NSHostingView(
        rootView: InboxWindow(inbox: inbox)
          .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bar) })
      content.sizingOptions = []
      window.contentView = content
      window.orderFront(nil)
      try await waitUntil { inbox.model.snapshot?.rows.isEmpty == false }
      inbox.model.select(inbox.model.snapshot?.rows.first?.id)
      func reader(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView?.frame.height ?? 0 > 2000 {
          return scroll
        }
        return view.subviews.lazy.compactMap { reader(in: $0) }.first
      }
      var found: NSView?
      try await waitUntil {
        content.layoutSubtreeIfNeeded()
        found = reader(in: content)?.documentView
        return found != nil
      }
      let message = try #require(found)
      try await waitUntil {
        message.scroll(CGPoint(x: 0, y: message.bounds.maxY))
        return message.convert(message.bounds, to: nil).minY >= bar
      }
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
      #expect(
        ![place.mailbox, place.view, place.reader].contains { $0?.contains("Label") == true })
      watch.cancel()
      await watch.value

      let second = scene(workers)
      second.restore(place)
      // The window keeps the place until the mailbox names its folder again.
      #expect(second.place == place)
      // Saved mail that cannot be read yet offers Try Again and keeps the place.
      await store.lock(true)
      await second.observe()
      #expect(second.inbox.unavailable && second.place == place)
      await store.lock(false)
      let reopened = Task { await second.observe() }
      try await waitUntil { second.inbox.snapshot != nil }
      #expect(second.destination == label && second.inbox.selection?.message == "2")
      #expect(second.place == place)

      // A label that Gmail removed leaves the sidebar, and its window returns to the Inbox.
      await store.failLabels(GmailReply(status: 200, body: #"{"labels":[]}"#))
      try await refresh(workers[1]) { second.destination == .mailbox(store.scope, folder: nil) }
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

    @Test func goingToTheInboxEndsTheSearchForASavedFolder() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let first = scene([worker])
      first.navigate(.list(.mailbox(store.scope, folder: "Label_2")))
      let mobile = scene([worker])
      mobile.restore(try #require(first.place))
      let searched = mobile.inbox
      // As a notification for the same mailbox does. A new list supersedes the search.
      mobile.navigate(.list(.mailbox(store.scope, folder: nil)))
      #expect(mobile.inbox !== searched && mobile.place?.view == nil)
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot != nil }
      #expect(mobile.destination == .mailbox(store.scope, folder: nil))
    }

    @Test func aFailedMailboxCanStillBringBackTheMessage() async throws {
      let stores = [Gmail(count: 1), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for store in stores {
        workers.append(await store.worker())
        try await workers.last?.refresh(allowBackfill: { false })
      }
      let mobile = scene(workers)
      let owner = mobile.connections[1]
      let place = MobileScene.Place(
        mailbox: owner.bookmark(), unifiedProfile: owner.profileBookmark,
        reader: owner.bookmark("2"))
      mobile.restore(place)
      await stores[1].lock(true)
      let failing = Task { await mobile.observe() }
      try await waitUntil {
        mobile.inbox.snapshot?.coverage.contains { $0.failure == .locked } == true
      }
      #expect(mobile.inbox.selection == nil && mobile.place?.reader == place.reader)
      failing.cancel()
      await failing.value
      await stores[1].lock(false)
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.selection?.message == "2" }
    }

    @Test(.hangLimit, arguments: [false, true])
    func aRefusedSnoozeOpensTheMessageAgain(opensAnother: Bool) async throws {
      let gmail = Gmail(count: 3), worker = await gmail.worker(), vault = Collections(gmail.scope)
      try await worker.refresh(allowBackfill: { false })
      let mobile = MobileScene(
        connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        pins: MobilePins(vault: vault, workers: [worker]))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 3 }
      let inbox = mobile.inbox, rows = try #require(inbox.snapshot?.rows), gate = Gate()
      vault.nextSave = (gate, .locked)
      inbox.select(rows[1].id)
      mobile.snooze(rows[1], .reply)
      await gate.entered()
      try await waitUntil { inbox.snapshot?.rows.count == 2 }
      #expect(inbox.selection == nil)
      if opensAnother { inbox.select(rows[2].id) }
      gate.open()
      try await waitUntil { mobile.pinError != nil }
      #expect(inbox.snapshot?.rows.map(\.id) == rows.map(\.id))
      #expect(inbox.selection == rows[opensAnother ? 2 : 1].id)
    }

    // Another mail app turns the message into a draft while the picker is open.
    @Test(.hangLimit) func anOpenPickerSnoozesNoDraft() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = MobileScene(
        connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        pins: MobilePins(vault: Collections(gmail.scope), workers: [worker]))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      let inbox = mobile.inbox
      try await waitUntil { inbox.snapshot?.rows.count == 2 }
      let rows = try #require(inbox.snapshot?.rows)
      await gmail.change([rows[0].message.id], to: ["INBOX", "DRAFT"], event: "labelsAdded")
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil {
        inbox.snapshot?.row(rows[0].id)?.message.labels.contains("DRAFT") == true
      }
      mobile.snooze(rows[0], .reply)
      mobile.snooze(rows[1], .reply)
      try await waitUntil { inbox.snapshot?.row(rows[1].id) == nil }
      #expect(inbox.snapshot?.rows.map(\.id) == [rows[0].id])
    }

    // A snoozed message that becomes a draft takes no new time, but can still return.
    @Test(.hangLimit) func aSnoozedDraftOnlyReturns() async throws {
      let gmail = Gmail(count: 2), worker = await gmail.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = MobileScene(
        connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        pins: MobilePins(vault: Collections(gmail.scope), workers: [worker]))
      var watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      let row = try #require(mobile.inbox.snapshot?.rows.first)
      let later = Snooze.until(
        Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded() + 86_400))
      mobile.snooze(row, later)
      try await waitUntil { mobile.inbox.snapshot?.row(row.id) == nil }
      watch.cancel()
      mobile.navigate(.list(.unified(.all)))
      watch = Task { await mobile.observe() }
      let inbox = mobile.inbox
      try await waitUntil { inbox.snapshot?.row(row.id)?.snooze == later }
      await gmail.change([row.message.id], to: ["INBOX", "DRAFT"], event: "labelsAdded")
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { inbox.snapshot?.row(row.id)?.message.isDraft == true }
      let draft = try #require(inbox.snapshot?.row(row.id))
      #expect(draft.snooze == later && !mobile.canSnooze(draft))
      mobile.snooze(row, .reply)
      mobile.snooze(row, nil)
      try await waitUntil { inbox.snapshot?.row(row.id)?.snooze != later }
      #expect(inbox.snapshot?.row(row.id)?.snooze == nil)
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
      let mobile = scene([worker]), owner = mobile.connections[0]
      mobile.restore(
        .init(
          mailbox: owner.bookmark(), unifiedProfile: owner.profileBookmark, view: "SNOOZED",
          reader: owner.bookmark("2")))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.coverage.first?.snoozeFailure == .locked }
      mobile.loaded()
      #expect(mobile.inbox.selection == nil && mobile.place?.reader != nil)
      await gmail.failSnoozes(nil)
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { mobile.inbox.selection?.message == "2" }
      #expect(mobile.destination == .snoozed)
    }

    @Test func anotherMailboxsFailureDoesNotKeepTheRestoredMessage() async throws {
      let stores = [Gmail(count: 1), Gmail(count: 2)]
      let workers = [await stores[0].worker(), await stores[1].worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let mobile = scene(workers)
      let owner = mobile.connections[1]
      mobile.restore(
        .init(
          mailbox: owner.bookmark(), unifiedProfile: owner.profileBookmark,
          reader: owner.bookmark("gone")))
      await stores[0].lock(true)
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      #expect(mobile.inbox.snapshot?.coverage.contains { $0.failure == .locked } == true)
      #expect(mobile.place?.reader == nil)
    }

    @Test func pagesOverMailHaveNoMailboxOfTheirOwn() async throws {
      let workers = [await Gmail(count: 1).worker(), await Gmail(count: 1).worker()]
      let mobile = MobileScene(
        connections: zip(workers, [false, true]).map { worker, sends in
          InboxConnection(address: "a@example.org", worker: worker, canSend: sends) {}
        },
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        calendars: Calendars(SyntheticCalendars()), calendarSignIn: { try await $0() })
      let sender = mobile.connections[1].sender
      for compact in [false, true] {
        mobile.compact = compact
        mobile.navigate(.list(.mailbox(workers[0].scope, folder: nil)))
        #expect(mobile.newMessageSender == nil)
        mobile.navigate(.calendar)
        #expect(mobile.newMessageSender == sender)
      }
      mobile.navigate(.list(.mailbox(workers[0].scope, folder: nil)))
      mobile.showsMailboxes = true
      #expect(mobile.newMessageSender == sender)
      // Choosing the current Profile again keeps an open composer.
      mobile.open()
      try await waitUntil { mobile.composer != nil && !mobile.opening }
      mobile.navigate(.profile(mobile.activeProfile))
      try await Task.sleep(for: .milliseconds(100))
      // No editor is attached, so an attempt to close would report a problem.
      let composer = try #require(mobile.composer)
      #expect(!composer.closed && composer.problem == nil)
      mobile.retire()
    }

    @Test func aSearchNamesTheMailItCovers() async throws {
      let worker = await Gmail(count: 1).worker()
      let mobile = scene([worker])
      let every = mobile.catalog.text("search.allMailboxes")
      mobile.navigate(.allInboxes)
      #expect(mobile.searchScope == every)
      mobile.navigate(.list(.pins))
      #expect(mobile.searchScope == mobile.catalog.text("mailboxes.pins"))
      mobile.navigate(.list(.mailbox(worker.scope, folder: "Label_2")))
      #expect(mobile.searchScope == mobile.title && mobile.searchScope != every)
      mobile.searchAll = true
      #expect(mobile.searchScope == every)
      mobile.navigate(.list(.mailbox(worker.scope, folder: nil)))
      #expect(mobile.searchScope == "a@example.org")
    }

    @Test func allInboxesCountsTheMailboxesItLists() async throws {
      let stores = [Gmail(count: 1), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for store in stores {
        workers.append(await store.worker())
        try await workers.last?.refresh(allowBackfill: { false })
      }
      let ids = stores.map(\.scope.connection.id)
      // As the React Native client's Mailboxes hides a section.
      for hidden in [[ids[1]], ids] {
        let vault = ScenarioPreferences()
        let fields = hidden.map { #""sectionShown:\#($0.rawValue)":{"value":false,"at":1}"# }
        _ = try await vault.save(
          .inbox, account: "account", revision: 0,
          document:
            #"{"profiles":[{"profile":"personal","fields":{\#(fields.joined(separator: ","))}}]}"#)
        let mobile = scene(
          workers, preferences: PreferenceStore(vault, account: stores[0].scope.account))
        mobile.navigate(.allInboxes)
        let watch = Task { await mobile.observe() }
        defer { watch.cancel() }
        // Their own sections still count.
        try await waitUntil { ids.map { mobile.mailboxes.unread[$0]?["INBOX"] } == [1, 2] }
        let row = mobile.mailboxes.favorites(mobile.profileMailboxes, catalog: mobile.catalog)[0]
        #expect(row.count == (hidden.count == 2 ? 0 : 1))
        #expect(mobile.inbox.snapshot?.rows.count == row.count)
      }
    }

    @Test func movingFromALabelKeepsTheMessagesOtherLabels() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      // The label's view is saved, so no read moves the row's revision.
      let browsing = try await worker.open(profile: "personal")
      _ = try await worker.folder("Label_2", in: browsing)
      await worker.close(browsing)
      let label = MailboxSelection.folder(connection: store.scope.connection.id, name: "Label_2")
      let window = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [worker])
      var rows = [MailboxProjection.Row]()
      let watch = Task {
        try await window.observe(label, pins: { [] }, automatic: true, openResult: { nil }) {
          value, _ in
          rows = value.rows
        }
      }
      defer { watch.cancel() }
      try await waitUntil { rows.count == 1 }
      try await window.select([rows[0].id])
      #expect(try await window.apply(.move("Label_1")).changed == 1)
      try await worker.reconnect()
      #expect(await Set(store.state("1")) == ["INBOX", "UNREAD", "Label_1"])
    }

    // Another window can take the message out of the label first. The Move would then take it out of
    // the Inbox instead.
    @Test func aLateMoveFromALabelLeavesTheInboxAlone() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let browsing = try await worker.open(profile: "personal")
      _ = try await worker.folder("Label_2", in: browsing)
      let label = MailboxSelection.folder(connection: store.scope.connection.id, name: "Label_2")
      let window = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [worker])
      var rows = [MailboxProjection.Row]()
      let watch = Task {
        try await window.observe(label, pins: { [] }, automatic: true, openResult: { nil }) {
          value, _ in
          rows = value.rows
        }
      }
      defer { watch.cancel() }
      try await waitUntil { rows.count == 1 }
      let offered = rows[0]
      var snapshots = browsing.snapshots.makeAsyncIterator()
      let row = try #require(await snapshots.next()?.rows.first)
      try await worker.organize(.unlabel("Label_2"), row, in: browsing)
      await #expect(throws: MailboxFailure.invalidated) {
        try await window.apply(.move("Label_1"), to: offered, removed: nil) {}
      }
      try await worker.reconnect()
      #expect(await Set(store.state("1")) == ["INBOX", "UNREAD"])
      await worker.close(browsing)
    }

    @Test func movingFromAProjectedLabelKeepsTheMessagesOtherLabels() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let browsing = try await worker.open(profile: "personal")
      _ = try await worker.folder("Label_2", in: browsing)
      await worker.close(browsing)
      let window = try SearchCoordinator(
        account: store.scope.account, profile: "personal", workers: [worker])
      let rows = try await window.project(
        .folder(connection: store.scope.connection.id, name: "Label_2")
      ).rows
      try await window.select([#require(rows.first).id])
      #expect(try await window.apply(.move("Label_1")).changed == 1)
      try await worker.reconnect()
      #expect(await Set(store.state("1")) == ["INBOX", "UNREAD", "Label_1"])
      await window.close()
    }

    // #4926: only mail in the Inbox could move, and an IMAP move named the Inbox as its source.
    @Test(arguments: [false, true])
    func archivedIMAPMailMovesToAnyOtherFolderAndBack(unified: Bool) async throws {
      let store = IMAPFixture(account: UUID().uuidString)
      await store.allowMoves()
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let browsing = try await worker.open(profile: "personal")
      for name in ["Saved", "Bin"] { _ = try await worker.folder(name, in: browsing) }
      let mac = try #require(
        MacInbox(
          profile: "personal",
          connections: [InboxConnection(address: "a@example.org", worker: worker) {}]))
      let mobile = scene([worker])
      var watch: Task<Void, Never>?
      defer { watch?.cancel() }
      func open(_ next: MailboxDestination) async throws {
        watch?.cancel()
        mobile.navigate(.list(next))
        watch = Task { await mobile.observe() }
        try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
        mobile.inbox.select(mobile.inbox.snapshot?.rows.first?.id)
      }

      // Move to Inbox takes mail out of Trash.
      try await open(.unified(.trash))
      #expect(!mobile.offersMove && mobile.inbox.destinations.isEmpty)

      mac.go(unified ? .unified(.archive) : .mailbox(worker.scope, folder: "Saved"))
      let macWatch = Task { await mac.observe() }
      defer { macWatch.cancel() }
      try await waitUntil { mac.model.snapshot?.rows.first?.folder == "Saved" }
      mac.model.select(mac.model.snapshot?.rows.first?.id)
      #expect(mac.allows(.moveTo))
      #expect(mac.destinations.map(\.id) == ["INBOX", "Filed", "Bin"])

      try await open(unified ? .unified(.archive) : .mailbox(worker.scope, folder: "Saved"))
      #expect(mobile.offersMove)
      #expect(mobile.inbox.destinations.map(\.id) == ["INBOX", "Filed", "Bin"])
      mobile.inbox.change(.move("INBOX"), try #require(mobile.inbox.selection))
      #expect(mobile.inbox.snapshot?.rows.isEmpty == true)
      try await waitUntil { await store.moved == ["3 Saved -> INBOX"] }
      // The server moves the message before the worker saves its new UID, which Undo needs.
      try await worker.reconnect()
      try await waitUntil { mobile.inbox.canUndo }
      mobile.inbox.restore()
      try await waitUntil { await store.moved == ["3 Saved -> INBOX", "4 INBOX -> Saved"] }
      #expect(!mobile.inbox.actionFailed)
      await worker.close(browsing)
    }

    @Test(arguments: [MailboxSelection.Role.archive, .all])
    func archivedGmailMovesToALabel(view: MailboxSelection.Role) async throws {
      let store = Gmail(count: 1)
      await store.change(["1"], to: ["UNREAD", "Label_2"], event: "labelsRemoved")
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.navigate(.list(.unified(view)))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
      let id = try #require(mobile.inbox.snapshot?.rows.first?.id)
      mobile.inbox.select(id)
      #expect(mobile.offersMove && mobile.inbox.destinations.map(\.id) == ["Label_1"])
      await store.failWrite(GmailReply(status: 400, body: ""))
      mobile.inbox.change(.move("Label_1"), id)
      try await waitUntil { mobile.inbox.actionFailed && !mobile.inbox.saving }
      #expect(!mobile.inbox.confirmsChange && mobile.inbox.selected?.id == id)

      mobile.inbox.change(.move("Label_1"), id)
      try await waitUntil {
        await Set(store.state("1")) == ["UNREAD", "Label_1", "Label_2"]
      }
      // The Mac's toast says so, without an Undo.
      #expect(mobile.inbox.confirmsChange && !mobile.inbox.canUndo)
      #expect(!mobile.inbox.actionFailed)
    }

    @Test func aResultFromAnotherMailboxReopensInItsInbox() async throws {
      let stores = [Gmail(count: 1), Gmail(count: 2)]
      var workers = [MailboxWorker]()
      for store in stores {
        workers.append(await store.worker())
        try await workers.last?.refresh(allowBackfill: { false })
      }
      let first = scene(workers)
      first.navigate(.list(.mailbox(stores[0].scope, folder: "Label_2")))
      first.searching = true
      first.searchAll = true
      let watch = Task { await first.observe() }
      try await waitUntil { first.inbox.snapshot?.rows.count == 3 }
      first.inbox.select(first.inbox.snapshot?.rows.first { $0.message.id == "2" }?.id)
      let place = try #require(first.place)
      watch.cancel()
      await watch.value

      let second = scene(workers)
      second.restore(place)
      let reopened = Task { await second.observe() }
      defer { reopened.cancel() }
      try await waitUntil { second.inbox.selection?.message == "2" }
      #expect(second.destination == .mailbox(stores[1].scope, folder: nil))
    }

    // A typed search reads the list again, and closing Search before that keeps it.
    @Test(arguments: [false, true])
    func searchBesideTheListClosesTheMessageUntilItCloses(typed: Bool) async throws {
      let store = Gmail(count: 2)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.compact = false
      var watch = Task { await mobile.observe() }
      func list(_ query: String) async throws {
        mobile.query = query
        watch.cancel()
        await watch.value
        watch = Task { await mobile.observe() }
        try await waitUntil { mobile.inbox.loadedQuery == query && mobile.inbox.snapshot != nil }
      }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      let open = try #require(mobile.inbox.snapshot?.rows.last?.id)
      mobile.inbox.select(open)

      mobile.searching = true
      #expect(mobile.inbox.selection == nil && mobile.startsSearch)
      // A relaunch still reopens the message, and the list waits below in its place.
      #expect(mobile.place?.reader != nil)
      #expect(mobile.listedRows(mobile.inbox.snapshot?.rows ?? [], now: .now).count == 2)
      if typed {
        mobile.runSearch("is:unread")
        #expect(!mobile.startsSearch && mobile.recentSearches == ["is:unread"])
        try await list("is:unread")
        #expect(mobile.inbox.selection == nil)
      }
      mobile.searching = false
      if typed { try await list("") }
      mobile.loaded()
      #expect(mobile.inbox.selection == open)
    }

    @Test func searchKeepsARestoredMessageUntilItCloses() async throws {
      let store = Gmail(count: 2)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.compact = false
      let owner = mobile.connections[0]
      mobile.restore(.init(mailbox: owner.bookmark(), reader: owner.bookmark("2")))
      mobile.searching = true
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      #expect(mobile.inbox.selection == nil && mobile.place?.reader == owner.bookmark("2"))
      mobile.searching = false
      #expect(mobile.inbox.selection?.message == "2")
    }

    @Test func editingASearchDoesNotReadTheMailboxAgain() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.navigate(.list(.unified(.trash)))
      let reads = await store.labelReads
      for query in ["", "a", "ab", ""] {
        mobile.query = query
        let watch = Task { await mobile.observe() }
        try await waitUntil { mobile.inbox.loadedQuery == query }
        // Opening the view reads it once, and typing never does.
        try await waitUntil { await store.labelReads > reads }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await store.labelReads == reads + 1)
        watch.cancel()
        await watch.value
      }
    }

    @Test func editingAMacSearchDoesNotReadTheMailboxAgain() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let window = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}]))
      window.go(.unified(.trash))
      let reads = await store.labelReads
      for query in ["", "a", "ab", ""] {
        window.search(query)
        let watch = Task { await window.observe() }
        try await waitUntil { window.model.loadedQuery == query }
        try await waitUntil { await store.labelReads > reads }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await store.labelReads == reads + 1)
        watch.cancel()
        await watch.value
      }
    }

    @Test func anInboxResultFoundFromAFolderReopensInItsInbox() async throws {
      let store = Gmail(count: 1)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let first = scene([worker])
      first.navigate(.list(.mailbox(store.scope, folder: "ARCHIVED")))
      first.searching = true
      first.searchAll = true
      let watch = Task { await first.observe() }
      try await waitUntil { first.inbox.snapshot?.rows.isEmpty == false }
      let id = try #require(first.inbox.snapshot?.rows.first?.id)
      first.inbox.select(id)
      let place = try #require(first.place)
      watch.cancel()
      await watch.value

      let second = scene([worker])
      second.restore(place)
      let reopened = Task { await second.observe() }
      defer { reopened.cancel() }
      try await waitUntil { second.inbox.selection == id }
      #expect(second.destination == .mailbox(store.scope, folder: nil))
    }

    // Search covers a message whose mailbox then cannot be read. It opens once it can be read
    // again, unless the person opened another message meanwhile.
    @Test(arguments: [false, true])
    func openingOtherMailEndsTheWaitForTheCoveredMessage(opens: Bool) async throws {
      let stores = [Gmail(count: 1), Gmail(count: 1)]
      let workers = [await stores[0].worker(), await stores[1].worker()]
      for worker in workers { try await worker.refresh() }
      let mobile = scene(workers)
      mobile.navigate(.allInboxes)
      let inbox = mobile.inbox
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { inbox.snapshot?.rows.count == 2 }
      let rows = try #require(inbox.snapshot).rows
      let hidden = try #require(rows.first { $0.id.thread.scope == stores[0].scope }).id
      let other = try #require(rows.first { $0.id.thread.scope == stores[1].scope }).id
      func unreadable() -> Bool { inbox.snapshot?.coverage.contains(where: \.unreadable) == true }

      inbox.select(hidden)
      mobile.searching = true
      await stores[0].lock(true)
      _ = await workers[0].unreadInbox()
      try await waitUntil { unreadable() }
      mobile.searching = false
      #expect(inbox.selection == nil && mobile.place?.reader != nil)
      if opens {
        inbox.select(other)
        #expect(inbox.selected?.id == other)
        inbox.select(nil)
        #expect(mobile.place?.reader == nil)
      }
      await stores[0].lock(false)
      _ = await workers[0].unreadInbox()
      try await waitUntil { !unreadable() && (opens || inbox.selection == hidden) }
      mobile.loaded()
      #expect(inbox.selection == (opens ? nil : hidden))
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
      // A search beside the list covers the message, and closing it lists as far back again.
      first.compact = false
      first.searching = true
      watch.cancel()
      await watch.value
      first.query = "subject"
      let search = Task { await first.observe() }
      try await waitUntil { first.inbox.loadedQuery == "subject" }
      #expect(first.inbox.selection == nil && first.place == place)
      search.cancel()
      await search.value
      first.searching = false
      let list = Task { await first.observe() }
      try await waitUntil { first.inbox.loadedQuery == "" && first.inbox.snapshot != nil }
      first.loaded()
      #expect(first.inbox.selection == older.id && first.place == place)
      list.cancel()
      await list.value

      let second = scene([worker])
      second.restore(place)
      let reopened = Task { await second.observe() }
      defer { reopened.cancel() }
      try await waitUntil { second.inbox.snapshot != nil }
      second.loaded()
      #expect(second.allInboxes && second.inbox.selection == older.id)
    }

    @Test func anUnreadableHistoryPageCanStillBringBackTheMessage() async throws {
      let store = Gmail(count: 310)
      let worker = await store.worker()
      try await worker.refresh()
      let first = scene([worker])
      first.navigate(.allInboxes)
      let watch = Task { await first.observe() }
      try await waitUntil { first.inbox.snapshot != nil }
      while let page = first.inbox.snapshot?.nextPage {
        await first.inbox.showOlder(page)
        try await waitUntil { first.inbox.snapshot?.nextPage != page }
      }
      first.inbox.select(first.inbox.snapshot?.rows.last?.id)
      let place = try #require(first.place)
      watch.cancel()
      await watch.value

      let second = scene([worker])
      second.restore(place)
      await store.loseFiles(true)
      let failing = Task { await second.observe() }
      try await waitUntil {
        second.inbox.snapshot?.coverage.first?.failedFolders == ["ALL_MAIL"]
      }
      #expect(second.inbox.selection == nil && second.place == place)
      failing.cancel()
      await failing.value
      await store.loseFiles(false)
      let reopened = Task { await second.observe() }
      defer { reopened.cancel() }
      try await waitUntil { second.inbox.selection != nil }
      #expect(second.place == place)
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

    @Test func findingMicrosoftTrashReadsTheMailboxOnce() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await MailboxWorker(mailbox: store, profile: "personal").refresh(
        allowBackfill: { false })
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      await worker.retainUnified(.trash, in: inbox)
      let before = await store.urls.count
      try await worker.openView(.unified(.trash), in: inbox)
      let reads = await store.urls.dropFirst(before).filter {
        $0.contains("('inbox')/messages/delta")
      }
      #expect(reads.count == 1)
      #expect(await worker.published?.views?.first?.checkpoint != nil)
    }

    @Test func aRefusedFirstReadOfMicrosoftTrashIsNotRepeated() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await MailboxWorker(mailbox: store, profile: "personal").refresh(
        allowBackfill: { false })
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      await worker.retainUnified(.trash, in: inbox)
      let before = await store.urls.count
      await store.raceRead("deleteditems/messages") { throw MailboxFailure.unavailable }
      try await worker.openView(.unified(.trash), in: inbox)
      let reads = await store.urls.dropFirst(before).filter {
        $0.contains("('inbox')/messages/delta")
      }
      #expect(reads.count == 1)
      #expect(await worker.published?.views?.first?.checkpoint == nil)
    }

    @Test func aRemovedLabelThatReturnsLeavesTheInboxListed() async throws {
      let store = Gmail(count: 2)
      await store.change(["1"], to: ["INBOX", "Label_1"], event: "labelsAdded")
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.navigate(.list(.mailbox(store.scope, folder: "Label_1")))
      let watch = Task { await mobile.observe() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
      mobile.inbox.select(mobile.inbox.snapshot?.rows.first?.id)
      let listing = mobile.listing
      try await listed("Label_1", by: worker)
      await store.recreate()
      try await refresh(worker) { mobile.destination == .mailbox(store.scope, folder: nil) }
      // The window reads again when what it lists changes.
      #expect(mobile.listing != listing)
      watch.cancel()
      await watch.value
      let inbox = Task { await mobile.observe() }
      defer { inbox.cancel() }
      try await waitUntil { mobile.inbox.selection?.message == "1" }
      await store.recreate(as: "Label_1")
      try await refresh(worker) {
        await worker.published?.labels?.contains { $0.id == "Label_1" } == true
      }
      try await Task.sleep(for: .milliseconds(100))
      #expect(mobile.inbox.snapshot?.rows.count == 2)
    }

    @Test func aMessageOpenInALabelFollowsLaterMail() async throws {
      let store = Gmail(count: 2)
      await store.change(["1"], to: ["INBOX", "Label_1"], event: "labelsAdded")
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.navigate(.list(.mailbox(store.scope, folder: "Label_1")))
      mobile.inbox.transfer = { ReadOnOpenTests.NoImages() }
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
      try await listed("Label_1", by: worker)
      mobile.inbox.select(mobile.inbox.snapshot?.rows.first?.id)
      try await waitUntil { (try? await mobile.inbox.presentation?.requireCurrent()) != nil }
      let revision = mobile.inbox.snapshot?.coverage.first?.revision
      await store.change(["2"], to: ["INBOX"], event: "labelsRemoved")
      try await refresh(worker) { mobile.inbox.snapshot?.coverage.first?.revision != revision }
      // The reader's actions check the message against the mailbox as it is now.
      try await waitUntil { (try? await mobile.inbox.presentation?.requireCurrent()) != nil }
      #expect(mobile.inbox.body != nil && !mobile.inbox.readerFailed)
    }

    @Test func readerStepsFollowTheFilteredList() async throws {
      let store = Gmail(count: 4)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      mobile.navigate(.list(.allInboxes))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 4 }
      #expect(mobile.readerNeighbors.next == nil && mobile.readerNeighbors.previous == nil)
      let ids = try #require(mobile.inbox.snapshot).rows.map(\.id)
      mobile.inbox.select(ids[0])
      #expect(mobile.readerNeighbors.previous == nil && mobile.readerNeighbors.next == ids[1])

      // Reading the open message and the one below takes both out of the Unread list.
      mobile.applyFilter(InboxFilter())
      mobile.inbox.select(ids[1])
      for id in ids[1...2] {
        await store.change([id.message], to: ["INBOX"], event: "labelsRemoved")
      }
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil {
        mobile.inbox.snapshot?.rows.filter { !$0.message.unread }.count == 2
      }
      #expect(mobile.readerNeighbors.previous == ids[0] && mobile.readerNeighbors.next == ids[3])
      mobile.step(to: \.next)
      #expect(mobile.inbox.selection == ids[3])
      #expect(mobile.readerNeighbors.next == nil && mobile.readerNeighbors.previous == ids[0])

      // A wide list shows the stepped row beside the reader. Back returns to it, or to the nearest
      // one still listed, once.
      let rows = try #require(mobile.inbox.snapshot).rows
      #expect(mobile.inbox.takeStep(in: rows) == ids[3])
      mobile.inbox.select(nil)
      #expect(mobile.inbox.takeStep(in: Array(rows[...1])) == ids[1])
      #expect(mobile.inbox.takeStep(in: rows) == nil)
      // The row above is nearer once the one below left too, as with a Thread moved to Spam.
      mobile.inbox.step(to: ids[1])
      mobile.inbox.select(nil)
      #expect(mobile.inbox.takeStep(in: [rows[0], rows[3]]) == ids[0])
      // Mail that joined the list after the step counts too, while the stepped message is listed.
      mobile.inbox.select(ids[0])
      mobile.step(to: \.next)
      await store.change(["5"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 5 }
      let joined = try #require(mobile.inbox.snapshot).rows.filter { !ids.contains($0.id) }
      mobile.inbox.select(nil)
      #expect(joined.count == 1 && mobile.inbox.takeStep(in: joined) == joined.first?.id)
      // Opening another message, as a notification does, ends that.
      mobile.inbox.select(ids[0])
      mobile.step(to: \.next)
      mobile.inbox.select(ids[2])
      mobile.inbox.select(nil)
      #expect(mobile.inbox.takeStep(in: rows) == nil)
      // So does another list, as at the end of a Search.
      mobile.inbox.select(ids[0])
      mobile.step(to: \.next)
      #expect(mobile.inbox.selection == ids[3])
      watch.cancel()
      await watch.value
      #expect(mobile.inbox.takeStep(in: rows) == nil)
    }

    @Test func theLastMessageLoadsOlderMailBehindTheReader() async throws {
      let store = Gmail(count: 310)
      let worker = await store.worker()
      try await worker.refresh()
      let mobile = scene([worker])
      mobile.navigate(.list(.allInboxes))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.nextPage != nil }
      let rows = try #require(mobile.inbox.snapshot).rows
      mobile.inbox.select(rows.first?.id)
      #expect(mobile.readerNeighbors.older == nil)
      // A message held outside the list has no neighbors and loads nothing.
      let listed = Set(rows.map(\.id.message))
      let held = try #require((1...310).map(String.init).first { !listed.contains($0) })
      #expect(
        await mobile.inbox.reveal(
          held, thread: false, in: store.scope, since: mobile.inbox.selections))
      #expect(mobile.inbox.selected?.id.message == held && mobile.inbox.snapshot?.nextPage != nil)
      #expect(mobile.readerNeighbors.older == nil && mobile.readerNeighbors.previous == nil)
      mobile.inbox.select(rows.last?.id)
      #expect(mobile.readerNeighbors.older != nil)
      // The first pages can hold only listed mail, so the reader asks for each in turn.
      while let page = mobile.readerNeighbors.older {
        await mobile.inbox.showOlder(page)
        try await waitUntil { mobile.readerNeighbors.older != page }
      }
      let next = try #require(mobile.readerNeighbors.next)
      #expect(!rows.contains { $0.id == next })
    }

    @Test func aRemovedLabelLeavesTheOpenMessageUnread() async throws {
      let store = Gmail(count: 1)
      await store.change(["1"], to: ["INBOX", "UNREAD", "Label_1"], event: "labelsAdded")
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker], readOnOpen: ReadOnOpen { _ in .immediately })
      mobile.navigate(.list(.mailbox(store.scope, folder: "Label_1")))
      let watch = Task { await mobile.observe() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
      let row = try #require(mobile.inbox.snapshot?.rows.first).id
      mobile.inbox.select(row)
      try await waitUntil { mobile.inbox.selected?.message.unread == false && !mobile.inbox.saving }
      mobile.inbox.change(.toggleRead, row)
      try await waitUntil { !mobile.inbox.saving && mobile.inbox.snapshot?.pending == 0 }
      #expect(await store.state("1").contains("UNREAD"))
      try await listed("Label_1", by: worker)
      await store.recreate()
      try await refresh(worker) { mobile.destination == .mailbox(store.scope, folder: nil) }
      watch.cancel()
      await watch.value
      let inbox = Task { await mobile.observe() }
      defer { inbox.cancel() }
      try await waitUntil { mobile.inbox.selection?.message == "1" && mobile.inbox.body != nil }
      try await Task.sleep(for: .milliseconds(300))
      #expect(mobile.inbox.selected?.message.unread == true)
      #expect(await store.state("1").contains("UNREAD"))
    }

    @Test func aServerFolderNamedLikeGmailsArchiveIsAFolder() async throws {
      let store = IMAPFixture()
      await store.listFolder("ARCHIVED")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker])
      let folder = MailboxDestination.mailbox(store.scope, folder: "ARCHIVED")
      mobile.navigate(.list(folder))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil {
        mobile.mailboxes.title(folder, catalog: mobile.catalog) == "ARCHIVED"
      }
      #expect(mobile.destination == folder)
      await store.listFolder(nil)
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { mobile.destination == .mailbox(store.scope, folder: nil) }
    }

    @Test func theMacReopensAServerFolderNamedLikeGmailsArchiveUntilItIsRemoved() async throws {
      let store = IMAPFixture()
      await store.listFolder("ARCHIVED")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let connections = [InboxConnection(address: "home@example.org", worker: worker) {}]
      let folder = MacInbox.Destination.mailbox(store.scope, folder: "ARCHIVED")
      let first = try #require(MacInbox(profile: "personal", connections: connections))
      first.go(folder)
      let opening = Task { await first.observe() }
      defer { opening.cancel() }
      try await waitUntil { first.place?.view.folder == "ARCHIVED" }

      let restored = try #require(
        MacInbox(profile: "personal", connections: connections, restoring: first.place))
      #expect(restored.destination == folder)
      let watch = Task { await restored.observe() }
      defer { watch.cancel() }
      try await waitUntil { restored.title == "ARCHIVED" }
      await store.listFolder(nil)
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { restored.destination == .mailbox(store.scope, folder: nil) }
    }

    @Test func openingMicrosoftAllMailReadsNothing() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await MailboxWorker(mailbox: store, profile: "personal").refresh(
        allowBackfill: { false })
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      let before = await store.urls.count
      try await worker.openView(.unified(.all), in: inbox)
      #expect(await store.urls.count == before)
    }

    @Test func aRefusedSearchForMicrosoftTrashIsReported() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await MailboxWorker(mailbox: store, profile: "personal").refresh(
        allowBackfill: { false })
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      await store.raceRead("mailFolders/") { throw MailboxFailure.unavailable }
      let mobile = scene([worker])
      mobile.navigate(.list(.unified(.trash)))
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      try await waitUntil {
        mobile.inbox.snapshot?.coverage.first?.syncFailure == .unavailable
      }
      // A later refresh finds the folder and reads it, without leaving Trash.
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil {
        await worker.published?.views?.first { $0.label == "TRASH" }?.checkpoint != nil
      }
      try await waitUntil { mobile.inbox.snapshot?.coverage.first?.folders == ["TRASH"] }
    }

    @Test(arguments: ["", "is:unread"])
    func anotherPinKeepsTheOpenPinnedMessage(query: String) async throws {
      let store = Gmail(count: 2)
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let mobile = scene([worker], readOnOpen: ReadOnOpen { _ in .immediately })
      let watch = Task { await mobile.observe() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      let rows = try #require(mobile.inbox.snapshot).rows
      try await mobile.pins.set(rows[0], pinned: true, in: mobile.connections)
      watch.cancel()
      await watch.value
      mobile.navigate(.list(.pins))
      mobile.query = query
      let listing = mobile.listing
      let pinned = Task { await mobile.observe() }
      defer { pinned.cancel() }
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 1 }
      mobile.inbox.select(rows[0].id)
      // Opening the message reads it. The unread search keeps it listed while it is open.
      try await waitUntil { mobile.inbox.selected?.message.unread == false }
      // Another window changes the Pins.
      try await mobile.pins.set(rows[1], pinned: true, in: mobile.connections)
      try await waitUntil { mobile.inbox.snapshot?.rows.count == 2 }
      #expect(mobile.inbox.selection == rows[0].id)
      // The view starts no new read, which would close the message.
      #expect(mobile.listing == listing)
      try await mobile.pins.set(rows[0], pinned: false, in: mobile.connections)
      try await waitUntil { mobile.inbox.selection == nil }
      #expect(mobile.inbox.snapshot?.rows.map(\.id) == [rows[1].id])
    }

    @Test func anUnreadableMailboxKeepsTheOthersFolders() async throws {
      let locked = Gmail(count: 1), other = Gmail(count: 1)
      let workers = [await locked.worker(), await other.worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      let mobile = scene(workers)
      mobile.navigate(.list(.mailbox(locked.scope, folder: nil)))
      await locked.lock(true)
      await mobile.observe()
      try #require(mobile.inbox.unavailable)
      await mobile.readSavedMailboxes()
      let id = other.scope.connection.id
      #expect(mobile.mailboxes.unread[id]?["INBOX"] == 1)
      #expect(mobile.mailboxes.folders[id]?.contains { $0.id == "Label_2" } == true)
    }

    @Test func choosingAProfileListsItsMailboxesFromTheSamePage() async throws {
      let workers = [
        await Gmail(count: 1).worker(),
        MailboxWorker(mailbox: Gmail(count: 1, profile: "work"), profile: "work"),
      ]
      let mobile = scene(workers)
      mobile.showsMailboxes = true
      // The Profile menu counts the mail of the Profiles that the window does not list.
      try await workers[1].refresh(allowBackfill: { false })
      await mobile.readSavedMailboxes()
      #expect(mobile.mailboxes.inboxUnread(mobile.connections(in: "work")) == 1)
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
