#if os(macOS)
  import Foundation
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import Testing

  // #4680: opening a message also shows the rest of its saved Thread.
  struct ThreadReaderTests {
    private func message(
      _ id: String, at second: Int, _ labels: [String], thread: ProviderThread.ID = "trip",
      recipients: [String]? = nil
    ) -> InboxMessage {
      InboxMessage(
        id: id, thread: thread, sender: "Ana", address: "ana@example.org", subject: "Lisbon",
        preview: "", receivedAt: "2026-12-01T10:00:0\(second).000Z", labels: labels,
        recipients: recipients, attachment: false, list: nil)
    }

    private func companions(
      of id: String, from view: MailboxSelection = .inboxes, in window: SearchCoordinator
    ) async throws -> [String] {
      let row = try #require(try await window.project(view).rows.first { $0.message.id == id })
      return try await window.companions(of: row).map(\.message.id)
    }

    @Test func aGmailThreadKeepsToItsSideAndItsConnection() async throws {
      let work = Gmail(count: 0), home = Gmail(count: 0)
      let state = InboxState(
        messages: [
          message("1", at: 1, ["INBOX"]), message("5", at: 5, ["INBOX"]),
          message("6", at: 6, ["INBOX", "DRAFT"]), message("7", at: 7, ["INBOX"], thread: "other"),
        ], checkpoint: .init(historyId: "1"),
        views: [
          .init(label: "SENT", messages: [message("2", at: 2, ["SENT"])]),
          .init(
            label: "TRASH",
            messages: [message("3", at: 3, ["TRASH"]), message("4", at: 4, ["TRASH"])]),
        ])
      // The same Thread identity and subject in another connection is another Thread.
      let other = InboxState(
        messages: [message("9", at: 9, ["INBOX"])], checkpoint: .init(historyId: "1"))
      for (gmail, state) in [(work, state), (home, other)] {
        _ = try await gmail.commit(
          document: state.encoded(over: nil), expectedRevision: gmail.read().revision)
      }
      let window = try SearchCoordinator(
        account: work.scope.account, profile: "personal",
        workers: [await work.worker(), await home.worker()])
      #expect(try await companions(of: "1", in: window) == ["5", "2"])
      #expect(try await companions(of: "7", in: window).isEmpty)
      #expect(try await companions(of: "9", in: window).isEmpty)
      #expect(try await companions(of: "3", from: .unified(.trash), in: window) == ["4"])
      await window.close()
    }

    @Test func aMicrosoftThreadLeavesOutDraftsSavedAsSent() async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"])], checkpoint: .init(kind: "graph-listing"),
        views: [
          .init(
            label: "SENT",
            messages: [
              message("2", at: 2, ["SENT"], recipients: ["Mara"]),
              // An older app saved a draft in Sent this way.
              message("3", at: 3, ["SENT"], recipients: []),
            ])
        ])
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision)
      let window = try SearchCoordinator(
        account: outlook.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: outlook, profile: "personal")])
      #expect(try await companions(of: "1", in: window) == ["2"])
      await window.close()
    }

    @Test func anIMAPThreadCountsCopiesInSeveralFoldersOnce() async throws {
      let imap = IMAPFixture()
      func saved(_ uid: UInt32, _ folder: String, at second: Int, _ messageID: String)
        -> IMAPState.Message
      {
        IMAPState.Message(
          id: "1.\(uid).\(folder)", folder: folder, uidValidity: 1, uid: uid, sender: "Ana",
          address: "ana@example.org", subject: "Lisbon", preview: "",
          receivedAt: "2026-12-01T10:00:0\(second).000Z", unread: false,
          messageID: "<\(messageID)@example.org>", thread: "<1@example.org>")
      }
      let boxes: [(name: String, role: String?, messages: [IMAPState.Message])] = [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1")]),
        ("Archive", "archive", [saved(1, "Archive", at: 1, "1"), saved(2, "Archive", at: 2, "2")]),
        ("Sent", "sent", [saved(1, "Sent", at: 2, "2"), saved(2, "Sent", at: 3, "3")]),
        ("Trash", "trash", [saved(1, "Trash", at: 4, "4")]),
      ]
      let state = IMAPState(
        folders: boxes.map {
          .init(name: $0.name, roles: $0.role.map { [$0] } ?? [], selectable: true, delimiter: nil)
        },
        mailboxes: boxes.map {
          .init(
            name: $0.name,
            cache: .init(
              uidValidity: 1, uidNext: 9, messages: $0.messages, whole: true, synchronizedAt: nil))
        })
      _ = try await imap.commit(
        document: String(decoding: JSONEncoder().encode(state), as: UTF8.self),
        expectedRevision: imap.read().revision)
      let window = try SearchCoordinator(
        account: imap.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: imap, profile: "personal")])
      let found = try await companions(of: "1.1.INBOX", in: window)
      #expect(found.count == 2 && found.first == "1.2.Sent")
      #expect(["1.2.Archive", "1.1.Sent"].contains(found.last))
      await window.close()
    }

    @Test(.hangLimit) @MainActor func theThreadLoadsAroundTheOpenMessageAndFollowsTheMailbox()
      async throws
    {
      let gmail = Gmail(count: 3)
      await gmail.groupThreads()
      let worker = await gmail.worker()
      try await worker.refresh()
      let model = InboxModel(workers: [worker], readOnOpen: .immediately)
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot != nil }
      func ids() -> [String] { model.thread.map(\.id.message) }
      model.select(try #require(model.snapshot?.rows.first { $0.message.id == "2" }).id)
      let open = try #require(model.open)
      #expect(ids() == ["2"] && open.body == nil)
      try await waitUntil { ids() == ["3", "2", "1"] }
      #expect(model.open === open && model.thread[1] === open && open.body != nil)
      #expect(model.thread[0].body == nil && model.thread[2].body == nil)

      // A body loads as its message comes near the screen. One that fails can be tried again.
      let newer = model.thread[0], older = model.thread[2]
      await gmail.failRequests(.unavailable)
      model.approach(newer, near: true)
      try await waitUntil { newer.failed }
      #expect(open.body != nil && !model.readerFailed && older.body == nil)
      await gmail.failRequests(nil)
      model.load(newer)
      try await waitUntil { newer.body != nil && !newer.failed }

      // Only the opened message was read, and each later change reaches the Thread in place.
      try await waitUntil { await gmail.state("2") == ["INBOX", "Label_2"] }
      #expect(await gmail.requests == 1)
      await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
      try await worker.refresh()
      try await waitUntil { ids() == ["4", "3", "2", "1"] }
      #expect(model.thread[1] === newer && model.thread[2] === open && model.thread[3] === older)
      #expect(newer.body != nil)
      await gmail.change(["1"], to: nil, event: "messagesDeleted")
      try await worker.refresh()
      try await waitUntil { ids() == ["4", "3", "2"] }

      model.select(nil)
      #expect(model.thread.isEmpty && model.open == nil)
    }
  }
#endif
