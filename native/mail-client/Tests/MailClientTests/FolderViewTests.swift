#if os(macOS)
  import AppKit
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import SwiftUI
  import Testing

  // Opening a label in a window saves its view and reads it, as React Native's `openView` does,
  // so the Mac sidebar counts it.
  @Suite(.hangLimit) @MainActor struct FolderViewTests {
    private func window(_ worker: MailboxWorker, folder: String) throws -> MacInbox {
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}]))
      inbox.go(.mailbox(worker.scope, folder: folder))
      return inbox
    }

    @Test func refreshAsksOnlyTheConnectionsASavedSearchShows() async throws {
      let workers = [await Gmail(count: 1).worker(), await Gmail(count: 1).worker()]
      for worker in workers { try await worker.refresh(allowBackfill: { false }) }
      var asked = [MailboxScope]()
      let connections = workers.map { worker in
        InboxConnection(address: "a", worker: worker) { asked.append(worker.scope) }
      }
      let inbox = try #require(MacInbox(profile: "personal", connections: connections))
      let shown = workers[0].scope
      let view = MailboxSelection.folder(connection: shown.connection.id, name: "INBOX")
      inbox.go(
        .search(
          SavedSearch(
            account: shown.account, id: "s", profile: "personal", name: "Travel", query: "",
            view: view, pending: false, conflict: false)))
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      try await waitUntil { inbox.model.snapshot != nil }
      await inbox.refresh()
      #expect(asked == [shown])

      inbox.go(.allInboxes)
      let reopened = Task { await inbox.observe() }
      defer { reopened.cancel() }
      try await waitUntil { inbox.model.snapshot?.coverage.count == 2 }
      asked = []
      await inbox.refresh()
      #expect(Set(asked) == Set(workers.map(\.scope)))
    }

    // Another mailbox's Try Again can replace the runtime, and each window then opens its view again.
    enum Problem: CaseIterable { case limit, inbox, label, history, page }

    @Test(arguments: Problem.allCases) func reopenedLabelLeavesAFailedMailboxAlone(
      _ problem: Problem
    ) async throws {
      let store = Gmail(count: 150)
      let worker = MailboxWorker(mailbox: store, profile: "personal", now: { 0 })
      try await worker.refresh(allowBackfill: { false })
      let id = worker.scope.connection.id
      switch problem {
      case .limit, .inbox:
        await store.failLabels(.init(status: problem == .limit ? 429 : 503, body: ""))
        await #expect(throws: MailboxFailure.self) { try await worker.refresh() }
        await store.failLabels(nil)
      case .label:
        await store.failListing("Label_2")
        let window = try window(worker, folder: "Label_2")
        let watch = Task { await window.observe() }
        defer { watch.cancel() }
        try await waitUntil { window.failedFolders[id] == ["Label_2"] }
        watch.cancel()
        await watch.value
        await store.failListing(nil)
      case .history:
        await store.failPage(.init(status: 503, body: ""))
        await #expect(throws: MailboxFailure.unavailable) { try await worker.backfillStep() }
      case .page:
        // An expired page pauses history without a failure.
        #expect(try await worker.backfillStep())
        await store.failPage(.init(status: 400, body: ""))
        #expect(try await !worker.backfillStep())
      }
      let reads = await store.labelReads
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}],
          restoring: MacPlace(
            profile: "personal", view: .init(mailbox: id, folder: "Label_2"), selected: nil)))
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      try await waitUntil { try await worker.read().1.views?.first?.label == "Label_2" }
      try await Task.sleep(for: .milliseconds(200))
      #expect(await store.labelReads == reads)

      // A person who opens it asks Gmail at once.
      watch.cancel()
      inbox.go(.allInboxes)
      inbox.go(.mailbox(worker.scope, folder: "Label_2"))
      let opened = Task { await inbox.observe() }
      defer { opened.cancel() }
      try await waitUntil { await store.labelReads > reads }
    }

    @Test func gmailLabelSavesItsViewAndCountsIt() async throws {
      let store = Gmail(count: 2)
      // Outside the Inbox and before the first listing, so only the label's own listing finds it.
      await store.change(["3"], to: ["Label_2", "UNREAD"], event: "messagesAdded")
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      await store.failListing("Label_2")
      let id = worker.scope.connection.id
      let inbox = try window(worker, folder: "Label_2")
      let watch = Task { await inbox.observe() }
      // A failed read marks the label, keeps the Inbox current and leaves saved rows readable.
      try await waitUntil { inbox.failedFolders[id] == ["Label_2"] }
      #expect(Set(inbox.model.snapshot?.rows.map(\.message.id) ?? []) == ["1", "2"])
      #expect(inbox.model.snapshot?.coverage.first?.syncFailure == nil)

      // The saved view waits for the next synchronization. A refresh can join the one that failed.
      await store.failListing(nil)
      try await waitUntil {
        try await worker.refresh(allowBackfill: { false })
        return inbox.unread[id]?["Label_2"] == 3 && inbox.failedFolders[id]?.isEmpty == true
      }
      #expect(Set(inbox.model.snapshot?.rows.map(\.message.id) ?? []) == ["1", "2", "3"])

      // Later synchronizations keep it current.
      await store.change(["4"], to: ["Label_2", "UNREAD"], event: "messagesAdded")
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil { inbox.unread[id]?["Label_2"] == 4 }
      watch.cancel()
      await watch.value

      // Offline, the saved view still lists and counts without asking Gmail.
      await store.useCache(true)
      let reads = await store.labelReads
      let offline = try window(worker, folder: "Label_2")
      let reopened = Task { await offline.observe() }
      try await waitUntil { offline.unread[id]?["Label_2"] == 4 }
      #expect(offline.model.snapshot?.rows.count == 4)
      #expect(await store.labelReads == reads)
      reopened.cancel()
      await reopened.value
    }

    // The open read joins a refresh under way instead of synchronizing beside it.
    @Test func gmailLabelOpenedDuringARefreshJoinsIt() async throws {
      let store = Gmail(count: 2)
      await store.change(["3"], to: ["Label_2", "UNREAD"], event: "messagesAdded")
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      let (entered, enter) = AsyncStream.makeStream(of: Void.self)
      let (gate, release) = AsyncStream.makeStream(of: Void.self)
      await store.beforeLabels {
        enter.yield()
        for await _ in gate { break }
      }
      let refresh = Task { try await worker.refresh(allowBackfill: { false }) }
      for await _ in entered { break }
      let id = worker.scope.connection.id
      let inbox = try window(worker, folder: "Label_2")
      let watch = Task { await inbox.observe() }
      try await waitUntil {
        try await store.read().document?.contains(#""label":"Label_2""#) == true
      }
      release.finish()
      try await refresh.value
      try await waitUntil { inbox.unread[id]?["Label_2"] == 3 }
      // The held refresh reads the labels again after the view's save overtakes it. Nothing else
      // reads them: the open read joined that refresh.
      #expect(await store.labelReads == 3)
      #expect(inbox.model.snapshot?.coverage.first?.syncFailure == nil)
      watch.cancel()
      await watch.value
    }

    private func gmailWithLabels() async throws -> MailboxWorker {
      let store = Gmail(count: 1)
      // Only the label's view can supply this row.
      await store.change(["1"], to: ["Label_2", "UNREAD"], event: "messagesAdded")
      let labels = (1...9).map { #"{"id":"Label_\#($0)","name":"L\#($0)","type":"user"}"# }
      await store.failLabels(
        GmailReply(status: 200, body: #"{"labels":[\#(labels.joined(separator: ","))]}"#))
      let worker = await store.worker()
      try await worker.refresh(allowBackfill: { false })
      return worker
    }

    @Test func gmailViewsStayWithinTheLimit() async throws {
      let worker = try await gmailWithLabels()
      let inbox = try await worker.open(profile: "personal")
      for index in 1...8 { _ = try await worker.folder("Label_\(index)", in: inbox) }
      // Reopening a saved view makes it the most recent, so the limit evicts another one.
      _ = try await worker.folder("Label_1", in: inbox)
      _ = try await worker.folder("Label_9", in: inbox)
      let views = try #require(await worker.published?.views?.map(\.label))
      #expect(views == ["Label_9", "Label_1"] + (3...8).reversed().map { "Label_\($0)" })
      await worker.close(inbox)
    }

    @Test func gmailKeepsTheLabelInTheOtherWindow() async throws {
      let worker = try await gmailWithLabels()
      let others = (1...9).filter { $0 != 2 }.map { "Label_\($0)" }
      try await checkWindows(worker, showing: "Label_2", opening: others)
    }

    @Test func unifiedArchiveKeepsItsGmailView() async throws {
      let worker = try await gmailWithLabels()
      let first = try await worker.open(profile: "personal")
      _ = try await worker.folder("Label_1", in: first)
      let browsing = try await worker.open(profile: "personal")
      _ = try await worker.folder("ARCHIVED", in: browsing)
      let archive = try window(worker, folder: "ARCHIVED")
      archive.go(.unified(.archive))
      let watch = Task { await archive.observe() }
      defer { watch.cancel() }
      try await waitUntil { archive.model.snapshot?.rows.count == 1 }
      // The row is outside the Inbox and its own label has never been opened.
      for index in 3...9 { _ = try await worker.folder("Label_\(index)", in: browsing) }
      try await waitUntil { archive.unread[worker.scope.connection.id]?["Label_9"] == 0 }
      #expect(archive.model.snapshot?.rows.map(\.message.id) == ["1"])
      watch.cancel()
      await watch.value
      _ = try await worker.folder("Label_3", in: browsing)
      #expect(await worker.published?.views?.contains { $0.label == "ARCHIVED" } == false)
      await worker.close(first)
      await worker.close(browsing)
    }

    @Test func microsoftKeepsTheFolderInTheOtherWindow() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await store.command("folders")
      try await store.command("trip")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let labels = try #require(await worker.published?.labels)
      let travel = try #require(labels.first { $0.path?.last == "Travel" }?.id)
      let others = labels.filter { $0.name.hasPrefix("Project ") }.map(\.id)
      try #require(others.count == 8)
      try await checkWindows(worker, showing: travel, opening: others)

      // All Mail shows all eight saved project folders and the newly opened Travel folder.
      let all = try window(worker, folder: travel)
      all.go(.unified(.all))
      let watch = Task { await all.observe() }
      defer { watch.cancel() }
      try await waitUntil { all.model.snapshot != nil }
      let browsing = try await worker.open(profile: "personal")
      _ = try await worker.folder(travel, in: browsing)
      try await waitUntil {
        all.model.snapshot?.rows.contains { $0.message.subject == "Trip" } == true
      }
      #expect(await worker.published?.views?.count == 9)
      watch.cancel()
      await watch.value
      try await worker.refresh(allowBackfill: { false })
      #expect(await worker.published?.views?.count == 8)
      await worker.close(browsing)
    }

    @Test func graphRefreshReachesTheLastFolderInAllMail() async throws {
      let store = try Outlook(messages: 0)
      defer { Task { await store.close() } }
      try await store.command("manyFolders")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      var state = try #require(await worker.published)
      let labels = try #require(state.labels)
      let folders = labels.filter { $0.name.hasPrefix("Project ") }.map(\.id)
      try #require(folders.count == 200)
      // Seed quiet folders so that each takes just one page after the Inbox.
      state.views = folders.map { folder in
        let link = GraphReader.root + "mailFolders/\(folder)/messages/delta?$deltatoken=1"
        return .init(
          label: folder, messages: [], checkpoint: .init(kind: "graph-current", link: link))
      }
      _ = try await store.commit(
        document: state.encoded(over: nil), expectedRevision: store.read().revision)
      let inbox = try await worker.open(profile: "personal")
      await worker.retainUnified(.all, in: inbox)
      try await worker.refresh(allowBackfill: { false })
      let views = try #require(await worker.published?.views)
      #expect(views.map(\.label) == folders)
      #expect(views.last?.checkpoint?.link != state.views?.last?.checkpoint?.link)
      await worker.close(inbox)
    }

    private func checkWindows(
      _ worker: MailboxWorker, showing label: String, opening others: [String]
    ) async throws {
      let first = try window(worker, folder: label)
      let watch = Task { await first.observe() }
      defer { watch.cancel() }
      let id = worker.scope.connection.id
      try await waitUntil { first.unread[id]?[label] == 1 }
      try await worker.refresh(allowBackfill: { false })
      let second = try await worker.open(profile: "personal")
      for folder in others { _ = try await worker.folder(folder, in: second) }
      let expected = Array(others.reversed().prefix(7)) + [label]
      #expect(await worker.published?.views?.map(\.label) == expected)
      try await worker.refresh(allowBackfill: { false })
      #expect(await worker.published?.views?.map(\.label) == expected)
      try await waitUntil { first.unread[id]?[others[7]] == 0 }
      #expect(first.model.snapshot?.rows.count == 1)

      watch.cancel()
      await watch.value
      _ = try await worker.folder(others[0], in: second)
      #expect(
        await worker.published?.views?.map(\.label) == [others[0]] + others.dropFirst().reversed())
      await worker.close(second)
    }

    @Test func extraViewsLastUntilTheirFinalWindowCloses() async throws {
      let worker = try await gmailWithLabels()
      var windows = [MailboxWorker.Inbox]()
      for index in 1...9 {
        let inbox = try await worker.open(profile: "personal")
        windows.append(inbox)
        _ = try await worker.folder("Label_\(index)", in: inbox)
      }
      let shared = try await worker.open(profile: "personal")
      _ = try await worker.folder("Label_1", in: shared)
      await worker.close(windows[0])
      try await worker.refresh(allowBackfill: { false })
      #expect(await worker.published?.views?.count == 9)
      await worker.close(shared)
      try await worker.refresh(allowBackfill: { false })
      #expect(
        await worker.published?.views?.map(\.label) == (2...9).reversed().map { "Label_\($0)" })
      for inbox in windows.dropFirst() { await worker.close(inbox) }
    }

    // #4906: the list has no rows until it asks for this mail, and only its view asks.
    @Test func anIMAPFolderListsMailThatOnlyHistoryHolds() async throws {
      let worker = MailboxWorker(mailbox: IMAPFixture(), profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      while try await worker.backfillStep() {}
      let inbox = try window(worker, folder: "Saved")
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
        styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView = NSHostingView(rootView: inbox.view { _, _ in EmptyView() })
      window.orderFront(nil)
      try await waitUntil { inbox.model.snapshot?.rows.map(\.message.subject) == ["status"] }
    }

    @Test func microsoftFolderSavesItsViewAndCountsIt() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      let subscription = try await worker.open(profile: "personal")
      try await worker.refresh()
      let labels = await worker.published?.labels
      let travel = try #require(labels?.first { $0.path?.last == "Travel" }?.id)
      await worker.close(subscription)
      try await store.command("trip")
      let id = worker.scope.connection.id
      let inbox = try window(worker, folder: travel)
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      try await waitUntil { inbox.unread[id]?[travel] == 1 }
      #expect(inbox.model.snapshot?.rows.map(\.message.subject) == ["Trip"])
      // Joins the open read, which goes on to Travel's delta round after its first listing.
      try await worker.refresh()

      // A later synchronization that cannot read it marks it and keeps its saved rows.
      try await store.command("failTravel")
      try await worker.refresh()
      try await waitUntil { inbox.failedFolders[id] == [travel] }
      #expect(inbox.model.snapshot?.rows.map(\.message.subject) == ["Trip"])
      #expect(inbox.unread[id]?[travel] == 1)
    }
  }
#endif
