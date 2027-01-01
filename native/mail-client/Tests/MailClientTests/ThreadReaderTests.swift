#if os(macOS)
  import AppKit
  import MailContent
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import SwiftUI
  import Synchronization
  import Testing
  import WebKit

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
      try await rows(of: id, from: view, in: window).map(\.message.id)
    }

    private func rows(
      of id: String, from view: MailboxSelection = .inboxes, in window: SearchCoordinator
    ) async throws -> [MailboxProjection.Row] {
      let row = try #require(try await window.project(view).rows.first { $0.message.id == id })
      return try await window.companions(of: row)
    }

    @Test func aGmailThreadKeepsToItsSideAndItsConnection() async throws {
      let work = Gmail(count: 1), home = Gmail(count: 1)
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

    // Offline, only the Inbox window can hold a message that the person archived or deleted.
    @Test func aPendingChangeKeepsAMessageOnItsSideOfTheThread() async throws {
      let gmail = Gmail(count: 1)
      let state = InboxState(
        messages: (1...3).map { message("\($0)", at: $0, ["INBOX"]) },
        checkpoint: .init(historyId: "1"))
      _ = try await gmail.commit(
        document: state.encoded(over: nil), expectedRevision: gmail.read().revision)
      let worker = await gmail.worker()
      let inbox = try await worker.open(profile: "personal")
      var updates = inbox.snapshots.makeAsyncIterator()
      let rows = try #require(await updates.next()).rows
      for (id, action) in [("2", GmailAction.archive), ("3", .trash)] {
        let row = try #require(rows.first { $0.message.id == id })
        try await worker.organize(action, row, in: inbox)
      }
      let window = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [worker])
      #expect(try await companions(of: "1", in: window) == ["2"])
      await window.close()
    }

    @Test func aMicrosoftThreadLeavesOutDraftsSavedAsSent() async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      // The Archive window is from before the app asked for drafts. Its history knows this one.
      let unmarked = message("4", at: 4, ["ARCHIVE"])
      var draft = unmarked
      draft.draft = true
      // The history also knows that this one has left the folder.
      let stale = message("6", at: 6, ["ARCHIVE"])
      var gone = stale
      gone.draft = true
      gone.left = true
      // The Sent window knows this one, and its history does not.
      let addressed = message("5", at: 5, ["SENT"], recipients: ["Mara"])
      var sent = addressed
      sent.draft = true
      func segment(_ rows: InboxMessage...) throws -> String {
        String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
      }
      func history(_ name: String, count: Int) -> GmailHistory {
        GmailHistory(current: .init(segments: [.init(name: name, count: count)], complete: true))
      }
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"])], checkpoint: .init(kind: "graph-listing"),
        views: [
          .init(label: "ARCHIVE", messages: [unmarked, stale]),
          .init(
            label: "SENT",
            messages: [
              message("2", at: 2, ["SENT"], recipients: ["Mara"]),
              // An older app saved a draft in Sent this way.
              message("3", at: 3, ["SENT"], recipients: []), sent,
            ]),
        ],
        graphHistory: .init(folders: [
          .init(folder: "ARCHIVE", history: history("archive", count: 2)),
          .init(folder: "SENT", history: history("sent", count: 1)),
        ]))
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision,
        segments: ["archive": segment(draft, gone), "sent": segment(addressed)],
        keep: ["archive", "sent"])
      let window = try SearchCoordinator(
        account: outlook.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: outlook, profile: "personal")])
      #expect(try await companions(of: "1", in: window) == ["2"])
      await window.close()
      // The first list of a search leaves out of Pins the draft that only the history marks.
      let worker = MailboxWorker(mailbox: outlook, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      let first = try await worker.saved(
        .pins, in: inbox, query: SavedQuery("Lisbon"), pins: ["trip"], byConversation: true,
        bodies: .none)
      #expect(Set(first.rows.map(\.id.message)) == ["1", "2"])
      // Elsewhere it does not wait for the history, and takes each message for a possible draft.
      for bodies in [MailboxWorker.BodySearch.none, .known] {
        let archive = try await worker.saved(
          .unified(.archive), in: inbox, query: SavedQuery("Lisbon"), pins: [], bodies: bodies)
        let hidden = try #require(archive.rows.first { $0.id.message == "4" })
        #expect(hidden.message.isDraft == (bodies == .known) && archive.mayBeDraft(hidden))
      }
      let early = try await worker.saved(
        .unified(.sent), in: inbox, query: SavedQuery("Lisbon"), pins: [], bodies: .none)
      let known = try await worker.saved(
        .unified(.sent), in: inbox, query: SavedQuery("Lisbon"), pins: [], bodies: .known)
      let mail = try #require(early.rows.first { $0.id.message == "2" })
      #expect(early.mayBeDraft(mail) && !known.mayBeDraft(mail))
      // A draft can have moved here from the folder whose history is lost.
      await outlook.loseSegment("archive")
      let partial = try await worker.saved(
        .unified(.all), in: inbox, query: SavedQuery("Lisbon"), pins: [], bodies: .known)
      let moved = try #require(partial.rows.first { $0.id.message == "2" })
      #expect(!moved.message.isDraft && partial.mayBeDraft(moved))
    }

    // Years of Microsoft history can take long to read (#4927), and its file can be lost.
    @MainActor @Test(arguments: [false, true])
    func noMailboxWaitsForMicrosoftsHistory(lost: Bool) async throws {
      let account = UUID().uuidString
      let gmail = Gmail(count: 1, account: account)
      let outlook = try Outlook(account: account)
      defer { Task { await outlook.close() } }
      // The Inbox window is from before the app asked for drafts. Its history knows this one.
      let unmarked = message("1", at: 1, ["INBOX", "UNREAD"])
      var draft = unmarked
      draft.draft = true
      let old = message("2", at: 2, ["INBOX"])
      let state = InboxState(
        messages: [unmarked, message("3", at: 3, ["INBOX", "UNREAD"])],
        checkpoint: .init(kind: "graph-listing"),
        graphHistory: .init(folders: [
          .init(
            folder: "INBOX",
            history: GmailHistory(
              current: .init(segments: [.init(name: "inbox", count: 2)], complete: true)))
        ]))
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision,
        segments: ["inbox": String(decoding: JSONEncoder().encode([draft, old]), as: UTF8.self)],
        keep: ["inbox"])
      let worker = await gmail.worker()
      try await worker.refresh()
      await gmail.deliver("11", from: "a@example.org", subject: "Lisbon")
      try await worker.refresh()
      let history = await outlook.holdNextSegment()
      defer { history.open() }
      let window = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal",
        workers: [worker, MailboxWorker(mailbox: outlook, profile: "personal")])
      var shown = [MailboxProjection]()
      let observing = Task {
        try await window.observe(
          .inboxes, pins: { [] }, query: "lisbon", openResult: { nil }
        ) { snapshot, _ in shown.append(snapshot) }
      }
      defer { observing.cancel() }
      await history.entered()
      try await waitUntil { !shown.isEmpty }
      #expect(Set(shown[0].rows.map(\.id.message)) == ["1", "3", "11"])
      // Until the history is read, each of its messages could be a draft.
      for id in ["1", "3"] {
        let row = try #require(shown[0].rows.first { $0.id.message == id })
        try await window.select([row.id])
        for action in [SearchCoordinator.Action.archive, .toggleRead, .trash] {
          #expect(await !window.offers(action))
        }
        #expect(await window.moveTargets().isEmpty)
        await #expect(throws: MailboxFailure.invalidated) { try await window.readOpened(row.id) }
      }
      if lost { await outlook.loseSegments() }
      history.open()
      try await waitUntil { shown.last?.coverage.allSatisfy { !$0.searchPending } == true }
      #expect(shown.last?.rows.count == (lost ? 3 : 4))
      for id in ["1", "3"] {
        let row = try #require(shown.last?.rows.first { $0.id.message == id })
        try await window.select([row.id])
        #expect(await window.offers(.toggleRead) == (id == "3" && !lost))
      }
      await window.close()
    }

    @Test(.hangLimit) @MainActor func macAnswersNoPossibleDraft() async throws {
      let outlook = try Outlook(account: UUID().uuidString)
      defer { Task { await outlook.close() } }
      let old = message("2", at: 2, ["INBOX"])
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"])], checkpoint: .init(kind: "graph-listing"),
        graphHistory: .init(folders: [
          .init(
            folder: "INBOX",
            history: GmailHistory(
              current: .init(segments: [.init(name: "inbox", count: 1)], complete: true)))
        ]))
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision,
        segments: ["inbox": String(decoding: JSONEncoder().encode([old]), as: UTF8.self)],
        keep: ["inbox"])
      _ = try await outlook.cache(
        #"""
        {"version":2,"id":"1","text":"See you there","attachments":[],"draft":false,
        "headers":{"from":"ana@example.org","to":"pat@example.org","correspondenceRead":true}}
        """#, id: "1", protectedIDs: [], revision: outlook.read().revision)
      let mailbox = InboxConnection(
        address: "pat@example.org", worker: MailboxWorker(mailbox: outlook, profile: "personal")
      ) {}
      let inbox = try #require(MacInbox(profile: "personal", connections: [mailbox]))
      let history = await outlook.holdNextSegment()
      defer { history.open() }
      inbox.search("lisbon")
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { inbox.model.snapshot?.rows.isEmpty == false }
      let id = try #require(inbox.model.snapshot?.rows.first?.id)
      inbox.model.select(id)
      try await waitUntil { inbox.model.body != nil }
      for command in [MacInbox.Command.reply, .replyAll, .forward] {
        #expect(!inbox.allows(command))
      }
      await #expect(throws: DraftFailure.unavailable) {
        _ = try await inbox.response(.reply, selection: id) { ImageServer(image: Data()) }
      }
      history.open()
      try await waitUntil { inbox.allows(.reply) }
      let (reply, source) = try await inbox.response(.reply, selection: id) {
        ImageServer(image: Data())
      }
      await source.close()
      #expect(reply.response?.kind == .reply)
    }

    @Test func readingASavedMatchAmongTheServersEndsItsUnreadSearch() async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX", "UNREAD"])],
        checkpoint: .init(kind: "graph-listing"))
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision)
      let worker = MailboxWorker(mailbox: outlook, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      let query = "is:unread lisbon"
      var list = try await worker.saved(
        .inboxes, in: inbox, query: SavedQuery(query), pins: [])
      let row = try #require(list.rows.first)
      // A match that only its body adds goes there once servers' matches show.
      (list.rows, list.online) = ([], list.rows)
      let read = list.previewing(.toggleRead, of: row, in: .inboxes, query: query, open: nil)
      #expect(read.online.isEmpty)
    }

    @Test func archivingASavedMatchAmongTheServersKeepsItInAllMail() async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"])], checkpoint: .init(kind: "graph-listing"),
        views: [.init(label: "ARCHIVE", messages: [])])
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision)
      let worker = MailboxWorker(mailbox: outlook, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      func archived(in view: MailboxSelection) async throws -> [String] {
        var list = try await worker.saved(view, in: inbox, query: SavedQuery("lisbon"), pins: [])
        let row = try #require(list.rows.first)
        // A match that only its body adds goes there once servers' matches show.
        (list.rows, list.online) = ([], list.rows)
        return list.previewing(.archive, of: row, in: view, query: "lisbon", open: row.id)
          .online.map(\.id.message)
      }
      #expect(try await archived(in: .unified(.all)) == ["1"])
      #expect(try await archived(in: .inboxes) == [])
    }

    // A draft keeps its ID when it moves or is sent, and one folder can be from before that.
    @Test(arguments: [
      ["ARCHIVE", "SENT", "TRASH"], ["ARCHIVE", "TRASH", "SENT"], ["SENT", "ARCHIVE", "TRASH"],
      ["SENT", "TRASH", "ARCHIVE"], ["TRASH", "ARCHIVE", "SENT"], ["TRASH", "SENT", "ARCHIVE"],
    ])
    func aMicrosoftDraftCountsOnceItIsInSent(order: [String]) async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      let views = [
        "ARCHIVE": [2, 3, 5, 6].map { second in
          var draft = message("\(second)", at: second, ["ARCHIVE"])
          draft.draft = true
          return draft
        },
        "SENT": [
          message("3", at: 3, ["SENT"], recipients: ["Mara"]),
          // An older app saved a draft in Sent this way.
          message("4", at: 4, ["SENT"], recipients: []),
          message("5", at: 5, ["SENT"], recipients: ["Mara"]),
          message("6", at: 6, ["SENT"], recipients: ["Mara"]),
        ],
        "TRASH": [message("5", at: 5, ["TRASH"]), message("7", at: 7, ["TRASH"])],
      ]
      let state = InboxState(
        // The Inbox window is from before the app asked for drafts.
        messages: [1, 2, 4].map { message("\($0)", at: $0, ["INBOX"]) },
        pending: [
          .init(
            id: UUID(), owner: MailboxOwner(outlook.scope, profile: "personal"),
            message: views["SENT"]![3], action: .init(.trash))
        ], checkpoint: .init(kind: "graph-listing"),
        views: order.map { .init(label: $0, messages: views[$0]!) })
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision)
      try await outlook.cache(
        Self.body("6"), id: "6", protectedIDs: [], revision: outlook.read().revision)
      let window = try SearchCoordinator(
        account: outlook.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: outlook, profile: "personal")])
      #expect(try await companions(of: "1", in: window) == ["3"])
      let trashed = try await rows(of: "7", from: .unified(.trash), in: window)
      #expect(trashed.map(\.message.id) == ["6", "5"])
      // Its folder no longer lists the message on its way to Trash, but its body can be read.
      let body = try await window.text(#require(trashed.first)).body
      #expect(body.plainText.contains("Body 6."))
      await window.close()
    }

    // Trash was read after the move, but the folder the reply left could not be.
    @Test(arguments: [["ARCHIVE", "TRASH"], ["TRASH", "ARCHIVE"]])
    func aMicrosoftReplyInTrashStaysThere(order: [String]) async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"])], checkpoint: .init(kind: "graph-listing"),
        views: order.map { folder in
          // Only the Archive window knows that this one is a draft.
          var draft = message("4", at: 4, [folder])
          draft.draft = folder == "ARCHIVE" ? true : nil
          return .init(
            label: folder,
            messages: [message("2", at: 2, [folder]), draft]
              + (folder == "TRASH" ? [message("3", at: 3, [folder])] : []))
        })
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision)
      let window = try SearchCoordinator(
        account: outlook.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: outlook, profile: "personal")])
      #expect(try await companions(of: "1", in: window) == [])
      #expect(try await companions(of: "3", from: .unified(.trash), in: window) == ["2"])
      await window.close()
    }

    // Gmail lists a view that was just opened before it applies what changed in the others.
    @Test func aGmailReplyInTrashStaysThere() async throws {
      let gmail = Gmail(count: 1)
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"]), message("2", at: 2, ["INBOX"])],
        checkpoint: .init(historyId: "1"),
        views: [
          .init(
            label: "TRASH",
            messages: [message("2", at: 2, ["TRASH"]), message("3", at: 3, ["TRASH"])])
        ])
      _ = try await gmail.commit(
        document: state.encoded(over: nil), expectedRevision: gmail.read().revision)
      let window = try SearchCoordinator(
        account: gmail.scope.account, profile: "personal", workers: [await gmail.worker()])
      #expect(try await companions(of: "1", in: window) == [])
      #expect(try await companions(of: "3", from: .unified(.trash), in: window) == ["2"])
      await window.close()
    }

    @Test(arguments: [["SPAM", "TRASH"], ["TRASH", "SPAM"]])
    func aMicrosoftMessageIsInTheOneOfSpamAndTrashThatCouldBeRead(order: [String]) async throws {
      let outlook = try Outlook()
      defer { Task { await outlook.close() } }
      let state = InboxState(
        messages: [message("1", at: 1, ["INBOX"])], checkpoint: .init(kind: "graph-listing"),
        views: order.map { .init(label: $0, messages: [message("2", at: 2, [$0])]) })
      _ = try await outlook.commit(
        document: state.encoded(over: nil), expectedRevision: outlook.read().revision)
      let worker = MailboxWorker(mailbox: outlook, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      for (failed, folder) in [
        ([], "TRASH"), (["SPAM"], "TRASH"), (["TRASH"], "SPAM"), (["SPAM", "TRASH"], "TRASH"),
      ] as [(Set<String>, String)] {
        var (_, saved, coverage) = try await worker.savedState(.pins, in: inbox)
        coverage.failedFolders = failed
        let rows = try await worker.savedRows(
          saved, window: inbox.id, allFolders: true, scan: true, previous: nil, coverage: &coverage)
        #expect(rows["2"]?.message.labels == [folder])
      }
      await worker.close(inbox)
    }

    private typealias Box = (name: String, role: String?, messages: [IMAPState.Message])

    private func saved(
      _ uid: UInt32, _ folder: String, at second: Int, _ messageID: String, validity: UInt32 = 1
    ) -> IMAPState.Message {
      IMAPState.Message(
        id: "\(validity).\(uid).\(folder)", folder: folder, uidValidity: validity, uid: uid,
        sender: "Ana",
        address: "ana@example.org", subject: "Lisbon", preview: "",
        receivedAt: "2026-12-01T10:00:0\(second).000Z", unread: false,
        messageID: "<\(messageID)@example.org>", thread: "<1@example.org>")
    }

    private func state(of boxes: [Box], whole: Bool = true) -> IMAPState {
      IMAPState(
        folders: boxes.map {
          .init(name: $0.name, roles: $0.role.map { [$0] } ?? [], selectable: true, delimiter: nil)
        }, listsAll: true,
        mailboxes: boxes.map {
          var cache = IMAPState.Cache(
            uidValidity: 1, uidNext: 9, messages: $0.messages, whole: whole, synchronizedAt: nil)
          cache.flagsRead = true
          return .init(name: $0.name, cache: cache)
        })
    }

    private func companions(in state: IMAPState, segments: [String: String] = [:]) async throws
      -> [String]
    {
      let imap = IMAPFixture()
      _ = try await imap.commit(
        document: state.encoded(over: nil), expectedRevision: imap.read().revision,
        segments: segments, keep: Set(segments.keys))
      let window = try SearchCoordinator(
        account: imap.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: imap, profile: "personal")])
      defer { Task { await window.close() } }
      return try await companions(of: "1.1.INBOX", in: window)
    }

    // A server's \All and \Flagged can also list what is in Spam and Trash.
    @Test(arguments: ["all", "flagged"])
    func aVirtualIMAPFolderDoesNotBringBackSpamOrTrash(role: String) async throws {
      // A folder can name another Thread for its copy, or no Message-ID, and flag a draft alone.
      var draft = saved(1, "Drafts", at: 3, "3"), junk = saved(1, "Junk", at: 4, "4")
      draft.draft = true
      junk.thread = "<4@example.org>"
      var virtual = (1...7).map { saved(UInt32($0), "Virtual", at: $0, "\($0)") }
      for index in [1, 4, 6] { virtual[index].messageID = nil }
      let boxes: [Box] = [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1"), saved(2, "INBOX", at: 8, "8")]),
        ("Sent", "sent", [saved(1, "Sent", at: 2, "2")]), ("Drafts", "drafts", [draft]),
        ("Junk", "junk", [junk]), ("Trash", "trash", [saved(1, "Trash", at: 5, "5")]),
        // The last two were archived, and are nowhere else.
        ("Virtual", role, virtual + [saved(8, "Virtual", at: 8, "8")]),
      ]
      let archived = ["1.7.Virtual", "1.6.Virtual"]
      let whole = ["1.2.INBOX"] + archived + ["1.1.Sent"]
      #expect(try await companions(in: state(of: boxes)) == whole)
      // The Inbox stays the Inbox, whatever role the server gives it.
      var odd = boxes
      odd[0].role = "drafts"
      #expect(try await companions(in: state(of: odd)) == whole)
      // Until all of Spam and Trash is saved, what only the virtual folder lists could be there.
      #expect(
        try await companions(in: state(of: boxes, whole: false)) == ["1.2.INBOX", "1.1.Sent"])

      // A message on its way to Trash is not there yet.
      var leaving = state(of: boxes)
      leaving.pending = [
        .init(
          id: UUID().uuidString, action: .init(kind: .trash, destination: "Trash"),
          message: boxes[0].messages[1], attempts: 0,
          owner: MailboxOwner(IMAPFixture().scope, profile: "personal"))
      ]
      #expect(try await companions(in: leaving) == archived + ["1.1.Sent"])

      // Its copy says nothing about a folder that LIST leaves out.
      var unlisted = state(of: boxes)
      unlisted.listsAll = false
      unlisted.folders.removeAll { $0.name == "Trash" }
      await #expect(throws: MailboxFailure.unavailable) { try await companions(in: unlisted) }
      // Such a folder can be Trash without anything of it saved here.
      unlisted.mailboxes.removeAll { $0.name == "Trash" }
      #expect(try await companions(in: unlisted) == ["1.2.INBOX", "1.1.Sent"])
    }

    @Test func aMessageMovedToTrashStaysOutOfItsThreadUntilUndone() async throws {
      // Two messages of one second, and a Trash that was empty when it was last read.
      var first = saved(2, "INBOX", at: 8, "8")
      first.recipients = ["mara@example.org"]
      first.sentAt = first.receivedAt
      let second = saved(3, "INBOX", at: 8, "9")
      var state = state(of: [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1"), first, second]), ("Trash", "trash", []),
        ("All", "all", [saved(8, "All", at: 8, "8"), saved(9, "All", at: 8, "9")]),
      ])
      state.capabilities = .init(moves: true, idle: false)
      let owner = MailboxOwner(IMAPFixture().scope, profile: "personal")
      func trash(_ message: IMAPState.Message, as uid: UInt32) -> UUID {
        let id = UUID()
        let item = IMAPState.Intent(
          id: id.uuidString, action: .init(kind: .trash, destination: "Trash"), message: message,
          attempts: 0, owner: owner)
        state.pending = [item]
        state.finish(.init(item: item, absent: false, moved: .init(uidValidity: 1, uid: uid)))
        return id
      }
      _ = trash(first, as: 8)
      let move = trash(second, as: 9)
      #expect(try await companions(in: state) == [])
      // Only Sent keeps recipients.
      #expect(
        state.arrivals?.count == 2
          && state.arrivals?.allSatisfy { $0.message.recipients == nil && $0.message.sentAt == nil }
            == true
      )
      // LIST then leaves out Trash, which still holds both.
      var unlisted = state
      unlisted.listsAll = false
      unlisted.folders.removeAll { $0.name == "Trash" }
      #expect(try await companions(in: unlisted) == [])

      let undo = try state.undo(
        move, original: second.row, owner: owner, spam: false, notSpam: false)
      let item = try #require(state.pending?.first { $0.id == undo?.uuidString })
      state.finish(.init(item: item, absent: false, moved: nil))
      #expect(try await companions(in: state) == ["1.9.All"])
    }

    /// Another client removes the message before this device's move can.
    @Test(arguments: [nil, "Spam", "Trash"])
    func aMessageGoneBeforeItsMoveCountsAsMovedOnlyIfCopied(to copied: String?) async throws {
      let message = saved(2, "INBOX", at: 8, "8")
      var state = state(of: [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1"), message]), ("Trash", "trash", []),
        ("Spam", "junk", []), ("All", "all", [saved(8, "All", at: 8, "8")]),
      ])
      func move(_ kind: Pending.Change.Kind, to folder: String) -> IMAPState.Intent {
        .init(
          id: UUID().uuidString, action: .init(kind: kind, destination: folder), message: message,
          attempts: 0, owner: .init(IMAPFixture().scope, profile: "personal"))
      }
      if let copied {
        // The server then refuses to delete the source, which ends the move.
        state.pending = [move(copied == "Spam" ? .spam : .trash, to: copied)]
        state.copied(.init(uidValidity: 1, uid: 8))
        state.pending = []
      }
      let item = move(.trash, to: "Trash")
      state.pending = [item]
      #expect(try await companions(in: state) == [])
      state.finish(.init(item: item, absent: true, moved: nil))
      #expect(try await companions(in: state) == (copied == nil ? ["1.8.All"] : []))
    }

    @Test func anOlderAppsTrashWindowDoesNotProveACopyIsNotThere() async throws {
      var state = state(of: [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1")]), ("Trash", "trash", []),
        ("All", "all", [saved(8, "All", at: 8, "8")]),
      ])
      #expect(try await companions(in: state) == ["1.8.All"])
      // That app could have moved the message there since, and kept no record of it.
      state.mailboxes[1].cache.flagsRead = nil
      #expect(try await companions(in: state) == [])
    }

    @Test func aVirtualCopyWaitsForAllOfTrash() async throws {
      var state = state(of: [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1")]), ("Trash", "trash", []),
        ("All", "all", [saved(8, "All", at: 8, "8")]),
      ])
      func trash(newest uid: UInt32, below: UInt32 = 5) {
        state.mailboxes[1].cache = .init(
          uidValidity: 1, uidNext: 9, messages: [saved(uid, "Trash", at: 2, "2")], whole: nil,
          synchronizedAt: nil)
        state.history = [
          .init(
            folder: "Trash", uidValidity: 1, top: 5, above: 5, below: below, total: 0,
            next: 5, complete: true)
        ]
      }
      trash(newest: 5)
      #expect(try await companions(in: state) == ["1.8.All"])
      // Between history and the window, Trash can hold messages that nothing saved has.
      trash(newest: 7)
      #expect(try await companions(in: state) == [])
      // Nor is history done while it downloads what arrived since.
      trash(newest: 9)
      state.history?[0].top = 9
      state.history?[0].next = 9
      state.history?[0].below = 7
      #expect(try await companions(in: state) == [])
      // It can know of mail that came after a window with all of Trash.
      state.mailboxes[1].cache = .init(
        uidValidity: 1, uidNext: 5, messages: [], whole: true, synchronizedAt: nil)
      #expect(try await companions(in: state) == [])

      // History alone can hold all of Trash, unless a check of it has seen newer mail.
      state.mailboxes.remove(at: 1)
      state.history?[0].below = 5
      #expect(try await companions(in: state) == ["1.8.All"])
      state.history?[0].next = 10
      #expect(try await companions(in: state) == [])
      state.history?[0].next = nil
      #expect(try await companions(in: state) == [])
    }

    @Test func aDraftInTheInboxKeepsItsVirtualCopyOut() async throws {
      var draft = saved(2, "INBOX", at: 8, "8")
      draft.draft = true
      let boxes: [Box] = [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1"), draft]),
        ("All", "all", [saved(8, "All", at: 8, "8")]),
      ]
      #expect(try await companions(in: state(of: boxes)) == [])

      // It went with its Inbox when a search finds mail in one that the server made anew.
      let imap = IMAPFixture()
      _ = try await imap.commit(
        document: state(of: boxes).encoded(over: nil), expectedRevision: imap.read().revision)
      let worker = MailboxWorker(mailbox: imap, profile: "personal")
      let inbox = try await worker.open(profile: "personal")
      let found = saved(1, "INBOX", at: 1, "1", validity: 2)
      let opened = MailboxProjection.Row(
        .init(
          window: inbox.id, message: found.row, imap: found, folder: "INBOX", searchRevision: 1),
        scope: worker.scope, profile: "personal")
      #expect(try await worker.companions(of: opened, in: inbox).map(\.message.id) == ["1.8.All"])
      await worker.close(inbox)

      // An older app could save the flag in history alone.
      var state = state(of: boxes)
      state.mailboxes[0].cache.messages[1].draft = nil
      state.mailboxes[0].cache.flagsRead = nil
      state.history = [
        .init(
          folder: "INBOX", uidValidity: 1, top: 9, above: 1, below: 1, total: 1,
          segments: [.init(name: "inbox", count: 1, newest: nil)], complete: true)
      ]
      let history = String(decoding: try JSONEncoder().encode([draft]), as: UTF8.self)
      #expect(try await companions(in: state, segments: ["inbox": history]) == [])
      // A window read since then knows better.
      state.mailboxes[0].cache.flagsRead = true
      #expect(try await !companions(in: state, segments: ["inbox": history]).isEmpty)
    }

    // The React Native app could save a UID in two segments, and then flag one copy as a draft.
    @Test(arguments: [[true, nil], [nil, true]])
    func aDraftFlagOnOneSavedCopyCounts(flags: [Bool?]) async throws {
      var state = state(of: [("INBOX", nil, [saved(1, "INBOX", at: 1, "1")]), ("Archive", nil, [])])
      state.mailboxes.removeLast()
      var files = [String: String]()
      state.history = [
        .init(
          folder: "Archive", uidValidity: 1, top: 9, above: 1, below: 1, total: 1,
          segments: try flags.map { draft in
            var copy = saved(8, "Archive", at: 8, "8")
            copy.draft = draft
            return try IMAPState.History.segment([copy], files: &files)
          })
      ]
      #expect(try await companions(in: state, segments: files) == [])
      let store = IMAPFixture()
      _ = try await store.commit(
        document: "", expectedRevision: store.read().revision, segments: files, keep: state.names)
      // The flags of a later read count for both.
      let revised = try await state.reviseHistory(
        "Archive", validity: 1, changes: [8: .flags(unread: false, flagged: nil, draft: nil)],
        store: store)
      files.merge(revised) { $1 }
      #expect(try await companions(in: state, segments: files) == ["1.8.Archive"])
    }

    @Test func aMessageWithoutAnIDRepeatsOneOther() async throws {
      var open = saved(1, "INBOX", at: 2, "1")
      open.messageID = nil
      // One of these two can be the open message.
      for (folder, role) in [("Sent", "sent"), ("All", "all")] {
        var state = state(of: [
          ("INBOX", nil, [open]),
          (folder, role, [saved(1, folder, at: 2, "2"), saved(2, folder, at: 2, "3")]),
        ])
        #expect(try await companions(in: state).count == 1)
        guard folder == "Sent" else { continue }
        // The other is known only from a folder that LIST leaves out.
        state.folders.removeLast()
        await #expect(throws: MailboxFailure.unavailable) { try await companions(in: state) }
        state.mailboxes[1].cache.messages.removeLast()
        #expect(try await companions(in: state) == [])
      }
      // Nor can one message be two of the same folder.
      var filed = [saved(1, "Archive", at: 3, "4"), saved(2, "Archive", at: 3, "5")]
      for index in filed.indices { filed[index].messageID = nil }
      let boxes: [Box] = [
        ("INBOX", nil, [open]), ("Sent", "sent", [saved(1, "Sent", at: 3, "4")]),
        ("Archive", nil, filed), ("All", "all", [saved(1, "All", at: 3, "4")]),
      ]
      let found = try await companions(in: state(of: boxes))
      // The folder that holds a message stands for its copy in \All.
      #expect(found.count == 2 && found.contains("1.1.Sent"))
      // The folder already names its copy of the message that another folder has too.
      filed[0].messageID = "<4@example.org>"
      let named: [Box] = [boxes[0], boxes[1], ("Archive", nil, filed)]
      let kept = try await companions(in: state(of: named))
      #expect(kept.count == 2 && kept.contains("1.2.Archive"))
    }

    @Test(arguments: ["all", "flagged"])
    func aVirtualCopyWithoutAnIDIsMatchedLast(role: String) async throws {
      // The time can differ between two folders that both name the open message.
      let open = saved(1, "INBOX", at: 1, "1")
      var unnamed = saved(1, "Virtual", at: 1, "1")
      unnamed.messageID = nil
      #expect(
        try await companions(
          in: state(of: [
            ("INBOX", nil, [open]), ("Archive", nil, [saved(1, "Archive", at: 2, "1")]),
            ("Virtual", role, [unnamed]),
          ])) == [])

      // The folder names its copy of a message in Trash, so its other row is another message.
      var other = saved(2, "Virtual", at: 5, "6")
      other.messageID = nil
      func found(beside row: IMAPState.Message) async throws -> [String] {
        try await companions(
          in: state(of: [
            ("INBOX", nil, [open]), ("Trash", "trash", [saved(1, "Trash", at: 5, "5")]),
            ("Virtual", role, [row, other]),
          ]))
      }
      #expect(try await found(beside: saved(3, "Virtual", at: 5, "5")) == ["1.2.Virtual"])
      // Another message can have the same Message-ID, which says nothing of the row beside it.
      let forged = IMAPState.Message(
        id: "1.3.Virtual", folder: "Virtual", uidValidity: 1, uid: 3, sender: "Eve",
        address: "eve@example.org", subject: "Lisbon", preview: "", receivedAt: open.receivedAt,
        unread: false, messageID: "<5@example.org>", thread: open.thread)
      #expect(try await found(beside: forged) == ["1.3.Virtual"])
      // A second such folder can lack the Message-ID, and have the time of the first.
      var second = saved(1, "Starred", at: 5, "5")
      second.messageID = nil
      #expect(
        try await companions(
          in: state(of: [
            ("INBOX", nil, [open]), ("Trash", "trash", [saved(1, "Trash", at: 6, "5")]),
            ("Virtual", role, [saved(3, "Virtual", at: 5, "5")]), ("Starred", "flagged", [second]),
          ])) == [])
      // Nor does a copy that names the message return at another time than the one in Trash.
      var trashed = saved(1, "Trash", at: 5, "5")
      trashed.messageID = nil
      // This one has the time of that copy alone.
      var late = saved(1, "Marked", at: 6, "5")
      late.messageID = nil
      #expect(
        try await companions(
          in: state(of: [
            ("INBOX", nil, [open]), ("Trash", "trash", [trashed]),
            ("Virtual", role, [saved(3, "Virtual", at: 5, "5")]),
            ("Starred", "flagged", [saved(1, "Starred", at: 6, "5")]),
            ("Marked", "flagged", [late]),
          ])) == [])
      // Without that name, either row can be the one in Trash.
      var nameless = saved(3, "Virtual", at: 5, "5")
      nameless.messageID = nil
      #expect(try await found(beside: nameless) == [])
    }

    // Only one of two rows can be the older copy of the open message, whichever comes first.
    @Test(arguments: [[1, 2], [2, 1]]) func rowsWithoutAnIDFindOneMessageEach(times: [Int])
      async throws
    {
      let filed = times.enumerated().map { index, second in
        var row = saved(UInt32(index + 1), "Filed", at: second, "")
        row.messageID = nil
        return row
      }
      var state = state(of: [
        ("INBOX", nil, [saved(1, "INBOX", at: 2, "1")]),
        ("Archive", nil, [saved(1, "Archive", at: 1, "1")]),
        ("Sent", "sent", [saved(1, "Sent", at: 2, "2")]), ("Filed", nil, filed),
      ])
      #expect(try await companions(in: state) == ["1.1.Sent"])
      // The same holds for a folder that LIST leaves out.
      state.listsAll = false
      state.folders.removeLast()
      #expect(try await companions(in: state) == ["1.1.Sent"])
      // It can name its copy of the reply, so its other row of that time is another message.
      var naming = state
      naming.mailboxes[3].cache.messages = [
        saved(3, "Filed", at: 2, "2"), filed[times.firstIndex(of: 2)!],
      ]
      naming.mailboxes[0].cache.messages[0] = saved(1, "INBOX", at: 3, "1")
      await #expect(throws: MailboxFailure.unavailable) { try await companions(in: naming) }
      // Another such row there would be a message that no listed folder has.
      var third = saved(3, "Filed", at: 1, "")
      third.messageID = nil
      state.mailboxes[3].cache.messages.append(third)
      await #expect(throws: MailboxFailure.unavailable) { try await companions(in: state) }
    }

    @Test func messagesOfTwoSendersWithOneIDBothCount() async throws {
      let forged = IMAPState.Message(
        id: "1.1.Archive", folder: "Archive", uidValidity: 1, uid: 1, sender: "Eve",
        address: "eve@example.org", subject: "Lisbon", preview: "",
        receivedAt: "2026-12-01T10:00:03.000Z", unread: false, messageID: "<2@example.org>",
        thread: "<1@example.org>")
      #expect(
        try await companions(
          in: state(of: [
            ("INBOX", nil, [saved(1, "INBOX", at: 1, "1")]), ("Archive", nil, [forged]),
            ("Sent", "sent", [saved(1, "Sent", at: 2, "2")]),
          ])) == ["1.1.Archive", "1.1.Sent"])
    }

    @Test func messagesOfOneSecondWithTheirOwnIDsAllCount() async throws {
      // One folder never holds a copy, so a missing Message-ID there means another message.
      var sent = [saved(1, "Sent", at: 1, "2"), saved(2, "Sent", at: 1, "3")]
      sent[1].messageID = nil
      var unnamed = saved(1, "INBOX", at: 2, "1")
      let whole = try JSONEncoder().encode([unnamed])
      unnamed.messageID = nil
      #expect(
        try await Set(
          companions(
            in: state(of: [("INBOX", nil, [saved(1, "INBOX", at: 2, "1")]), ("Sent", "sent", sent)])
          )
        ) == ["1.1.Sent", "1.2.Sent"])
      // History alone can know the open message's Message-ID.
      var state = state(of: [
        ("INBOX", nil, [unnamed]), ("Sent", "sent", [saved(3, "Sent", at: 2, "4")]),
      ])
      state.history = [
        .init(
          folder: "INBOX", uidValidity: 1, top: 9, above: 1, below: 1, total: 1,
          segments: [.init(name: "inbox", count: 1, newest: nil)], complete: true)
      ]
      #expect(
        try await companions(in: state, segments: ["inbox": String(decoding: whole, as: UTF8.self)])
          == ["1.3.Sent"])
    }

    @Test func aMoveToAnotherConnectionHidesOnlyItsOwnVirtualCopy() async throws {
      let leaving = saved(2, "INBOX", at: 8, "8")
      var state = state(of: [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1"), leaving]), ("Trash", "trash", []),
        ("All", "all", [saved(8, "All", at: 8, "8"), saved(9, "All", at: 8, "9")]),
      ])
      state.transfers = [
        Transfer(
          id: UUID(), owner: MailboxOwner(IMAPFixture().scope, profile: "personal"),
          message: leaving.row,
          destination: .init(
            account: "a", profile: "personal", folder: "INBOX", connection: "other", epoch: nil))
      ]
      #expect(try await companions(in: state) == ["1.9.All"])

      // Its Trash change names it without the Message-ID that only history knows, and history then
      // drops it.
      var unnamed = leaving
      unnamed.messageID = nil
      state.transfers = nil
      state.mailboxes[0].cache.messages.removeAll { $0.id == leaving.id }
      state.history = [
        .init(
          folder: "INBOX", uidValidity: 1, top: 9, above: 1, below: 1, total: 1,
          segments: [.init(name: "inbox", count: 1, newest: nil)], complete: true)
      ]
      let store = IMAPFixture()
      _ = try await store.commit(
        document: "", expectedRevision: store.read().revision,
        segments: ["inbox": String(decoding: JSONEncoder().encode([leaving]), as: UTF8.self)],
        keep: ["inbox"])
      let item = IMAPState.Intent(
        id: UUID().uuidString, action: .init(kind: .trash, destination: "Trash"), message: unnamed,
        attempts: 0, owner: nil)
      let settlement = IMAPState.Settlement(
        item: item, absent: false, moved: .init(uidValidity: 1, uid: 9))
      state.pending = [item]
      state.finish(settlement)
      // History cannot be read at first, and tells who left once it can.
      await store.interruptSegment()
      _ = try await state.settleHistory(settlement, store: store)
      let history = String(decoding: try JSONEncoder().encode([leaving]), as: UTF8.self)
      #expect(try await companions(in: state, segments: ["inbox": history]) == ["1.9.All"])
      _ = try await state.reviseHistory("INBOX", validity: 1, changes: [:], store: store)
      state.history?[0].segments = []
      #expect(try await companions(in: state) == ["1.9.All"])
      // The window can also know the Message-ID that history lacks.
      state.history?[0].segments = [.init(name: "inbox", count: 1, newest: nil)]
      unnamed.left = true
      let tombstone = String(decoding: try JSONEncoder().encode([unnamed]), as: UTF8.self)
      #expect(try await companions(in: state, segments: ["inbox": tombstone]) == ["1.9.All"])
    }

    @Test func anIMAPThreadCountsCopiesInSeveralFoldersOnce() async throws {
      let imap = IMAPFixture()
      let boxes: [Box] = [
        ("INBOX", nil, [saved(1, "INBOX", at: 1, "1")]),
        ("Archive", "archive", [saved(1, "Archive", at: 1, "1"), saved(2, "Archive", at: 2, "2")]),
        ("Sent", "sent", [saved(1, "Sent", at: 2, "2"), saved(2, "Sent", at: 3, "3")]),
        // A server can leave a draft without its flag, and have two folders for one role.
        ("Drafts", "drafts", [saved(1, "Drafts", at: 5, "5")]),
        ("Trash", "trash", [saved(1, "Trash", at: 4, "4"), saved(2, "Trash", at: 6, "6")]),
        ("Deleted", "trash", [saved(1, "Deleted", at: 7, "7")]),
      ]
      var state = state(of: boxes)
      // An older Spam choice can name a folder that the server has marked as Trash since.
      state.folders[5].roles.append("junk")
      _ = try await imap.commit(
        document: String(decoding: JSONEncoder().encode(state), as: UTF8.self),
        expectedRevision: imap.read().revision)
      let window = try SearchCoordinator(
        account: imap.scope.account, profile: "personal",
        workers: [MailboxWorker(mailbox: imap, profile: "personal")])
      let found = try await companions(of: "1.1.INBOX", in: window)
      #expect(found.count == 2 && found.first == "1.2.Sent")
      #expect(["1.2.Archive", "1.1.Sent"].contains(found.last))
      let trash = MailboxSelection.folder(connection: imap.scope.connection.id, name: "Trash")
      #expect(try await companions(of: "1.1.Trash", from: trash, in: window) == ["1.2.Trash"])
      let both = MailboxSelection.folder(connection: imap.scope.connection.id, name: "Deleted")
      #expect(try await companions(of: "1.1.Deleted", from: both, in: window).isEmpty)
      let drafts = MailboxSelection.folder(connection: imap.scope.connection.id, name: "Drafts")
      #expect(try await companions(of: "1.1.Drafts", from: drafts, in: window).isEmpty)
      await window.close()

      // A folder that LIST leaves out keeps its mail, but it could now be Drafts or Trash. The
      // Thread is known only while listed folders hold the same messages.
      let folders = state.folders
      for (name, known) in [("Archive", true), ("Sent", false)] {
        state.folders = folders.filter { $0.name != name }
        let base = await imap.read()
        _ = try await imap.commit(
          document: state.encoded(over: base.document), expectedRevision: base.revision)
        let window = try SearchCoordinator(
          account: imap.scope.account, profile: "personal",
          workers: [MailboxWorker(mailbox: imap, profile: "personal")])
        if known {
          #expect(try await companions(of: "1.1.INBOX", in: window) == ["1.2.Sent", "1.1.Sent"])
        } else {
          await #expect(throws: MailboxFailure.unavailable) {
            try await companions(of: "1.1.INBOX", in: window)
          }
        }
        await window.close()
      }

      // The window of an older app has no Message-ID, which only history has learned since.
      state.folders = folders
      let inbox = try #require(state.mailboxes.firstIndex { $0.name == "INBOX" })
      var files = [String: String]()
      let segment = try IMAPState.History.segment(
        state.mailboxes[inbox].cache.messages, files: &files)
      state.mailboxes[inbox].cache.messages[0].messageID = nil
      state.history = [
        .init(
          folder: "INBOX", uidValidity: 1, top: 1, above: 1, below: 1, total: 1,
          segments: [segment], checking: nil),
        .init(
          folder: "Archive", uidValidity: 1, top: 9, above: 1, below: 1, total: 1,
          // The React Native app could save a UID twice, and mark only one copy as gone.
          segments: try [true, false].map { left in
            var reply = saved(8, "Archive", at: 8, "8")
            reply.left = left
            return try IMAPState.History.segment([reply], files: &files)
          }, checking: 0),
      ]
      func expectNoReturn() async throws {
        let base = await imap.read()
        _ = try await imap.commit(
          document: state.encoded(over: base.document), expectedRevision: base.revision,
          segments: files, keep: state.names)
        let upgraded = try SearchCoordinator(
          account: imap.scope.account, profile: "personal",
          workers: [MailboxWorker(mailbox: imap, profile: "personal")])
        #expect(try await companions(of: "1.1.INBOX", in: upgraded).count == 2)
        await upgraded.close()
      }
      try await expectNoReturn()
      await imap.reset(to: 1)
      // An expunge check drops one segment at a time, here the marked copy first.
      files = try await IMAPReader(transport: imap).backfill(
        &state, folder: "Archive", store: imap
      ).files
      #expect(state.pass("Archive")?.segments.count == 1)
      try await expectNoReturn()
      // The next refresh marks the copy that is left.
      files = try await state.reviseHistory("Archive", validity: 1, changes: [:], store: imap)
      #expect(files.count == 1 && state.pass("Archive")?.departed == nil)
      try await expectNoReturn()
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
      try await waitUntil { await gmail.state("2") == ["INBOX", "Label_2"] }

      // A body loads as its message comes near the screen. One that fails can be tried again.
      let newer = model.thread[0], older = model.thread[2]
      await gmail.failRequests(.unavailable)
      model.approach(newer, to: .near)
      try await waitUntil { newer.failed }
      #expect(open.body != nil && !model.readerFailed && older.body == nil)
      await gmail.failRequests(nil)
      model.retry(newer)
      try await waitUntil { newer.body != nil && !newer.failed }

      // Only the opened message was read, and each later change reaches the Thread in place.
      #expect(await gmail.requests == 1)
      await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
      try await worker.refresh()
      try await waitUntil { ids() == ["4", "3", "2", "1"] }
      #expect(model.thread[1] === newer && model.thread[2] === open && model.thread[3] === older)
      #expect(newer.body != nil)
      let reads = await gmail.checkedBodyReads

      // Opening the open message again keeps the Thread that its views show.
      model.approach(open, to: .near)
      model.select(open.id)
      #expect(model.open === open && open.near && model.thread[1] === newer)
      try await waitUntil { await gmail.checkedBodyReads == reads + 1 }
      #expect(newer.body != nil)
      await gmail.change(["1"], to: nil, event: "messagesDeleted")
      try await worker.refresh()
      try await waitUntil { ids() == ["4", "3", "2"] }
      // A commit does not read a body again.
      #expect(await gmail.checkedBodyReads == reads + 1)

      // A Thread whose saved mail cannot be read shows the open message alone, until it can.
      await gmail.loseFiles(true)
      await gmail.change(["5"], to: ["INBOX"], event: "messagesAdded")
      try await worker.refresh()
      try await waitUntil { ids() == ["2"] }
      #expect(model.thread[0] === open && open.body != nil)
      await gmail.loseFiles(false)
      await gmail.change(["6"], to: ["INBOX"], event: "messagesAdded")
      try await worker.refresh()
      try await waitUntil { ids() == ["6", "5", "4", "3", "2"] }

      model.select(nil)
      #expect(model.thread.isEmpty && model.open == nil)
    }

    // An offline mail server's reader has nothing to follow the mailbox with.
    @Test(.hangLimit, arguments: [true, false])
    @MainActor func aFailedRetryKeepsOfflineMail(transfers: Bool) async throws {
      let imap = IMAPFixture()
      let worker = MailboxWorker(mailbox: imap, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      await imap.useCache(true)
      let model = InboxModel(workers: [worker])
      if transfers { model.transfer = { ImageServer(image: Data()) } }
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.isEmpty == false }
      model.select(try #require(model.snapshot?.rows.first).id)
      let open = try #require(model.open)
      try await waitUntil { open.body != nil && open.attachmentFailure != nil }
      let reader = open.presentation
      model.loadAttachments(of: open)
      try await waitUntil { !open.loadingAttachments }
      await open.reading?.value
      #expect(open.body?.plainText == "meeting" && !open.failed && open.presentation === reader)
      #expect(model.attachmentFailure(of: open) == .unavailable)
    }

    @Test(.hangLimit, arguments: [true, false], [true, false])
    @MainActor func missingFilesLoadOnceTheMailboxReconnects(transfers: Bool, locally: Bool)
      async throws
    {
      let gmail = Gmail(count: 1)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "1", transfer: transfers ? ImageServer(image: Data()) : nil
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil, attachments: nil,
          headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        // The device is offline, or only the last synchronization failed.
        if locally {
          await gmail.useCache(true)
        } else {
          await gmail.failRequests(.unavailable)
        }
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.body != nil }
      #expect(model.attachmentFailure(of: open) == .unavailable)
      if !locally {
        await #expect(throws: MailboxFailure.unavailable) { try await worker.refresh() }
        try await waitUntil { model.snapshot?.coverage.first?.syncFailure == .unavailable }
      }
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
          {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}}
        ]}}
        """)
      let requests = await gmail.bodyRequests
      await gmail.useCache(false)
      await gmail.failRequests(nil)
      try await worker.refresh()
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      #expect(open.body?.plainText == "Hi" && !open.failed && !open.loadingAttachments)
      if transfers { #expect(open.presentation?.attachments.map(\.name) == ["plan.pdf"]) }
      #expect(await gmail.bodyRequests == requests + 1)
    }

    // A message away from the screen keeps its text, but asks for its files only once it is near,
    // after a reconnect and after Settings closes.
    @Test(.hangLimit, arguments: [true, false]) @MainActor
    func missingFilesAwayFromTheScreenWaitAfterAReconnect(reconnects: Bool) async throws {
      let gmail = Gmail(count: 2)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        for id in ["1", "2"] {
          let body = CachedBody(
            version: 2, id: id, text: "Hi", html: nil, excluded: nil, images: nil,
            attachments: id == "1" ? nil : [], headers: ActionHeaders([:]))
          try await gmail.cache(
            String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: id, protectedIDs: [],
            revision: gmail.read().revision)
        }
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let other = model.thread[1]
      model.approach(other, to: .near)
      try await waitUntil { other.body != nil }
      await other.reading?.value
      #expect(model.attachmentFailure(of: other) == .unavailable)
      model.approach(other, to: .away)
      #expect(other.body != nil)
      await #expect(throws: MailboxFailure.unavailable) { try await worker.refresh() }
      try await waitUntil { model.snapshot?.coverage.first?.syncFailure == .unavailable }

      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
          {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}}
        ]}}
        """)
      let requests = await gmail.bodyRequests, read = other.reading
      await gmail.failRequests(nil)
      if reconnects {
        try await worker.refresh(allowBackfill: { false })
      } else {
        model.loadAttachments(of: other)
      }
      try await waitUntil { other.loadingAttachments }
      #expect(other.reading == read)
      #expect(model.attachmentFailure(of: other) == .unavailable)
      model.approach(other, to: .near)
      try await waitUntil { model.attachmentFailure(of: other) == nil }
      #expect(other.presentation?.attachments.map(\.name) == ["plan.pdf"])
      #expect(await gmail.bodyRequests == requests + 1)
    }

    // A retry that scrolled away and gave way to a body on the screen waits until it is near again.
    @Test(.hangLimit) @MainActor func aRetryThatGaveWayStaysAwayFromTheScreen() async throws {
      let gmail = Gmail(count: 3), retry = Gate()
      defer { retry.open() }
      let (model, _, observing) = try await reader(of: gmail, opening: "1") {
        try await save("1", images: 0, of: Data(), in: gmail)
        try await save("2", images: 0, of: Data(), in: gmail)
        try await save("3", images: 0, listed: false, of: Data(), in: gmail)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let away = model.thread[0], shown = model.thread[1]
      model.approach(away, to: .near)
      try await waitUntil { away.body != nil }
      await away.reading?.value
      #expect(model.attachmentFailure(of: away) == .unavailable)
      await gmail.failRequests(nil)
      await gmail.beforeBody { try await retry.hold() }
      model.loadAttachments(of: away)
      await retry.entered()
      model.approach(away, to: .away)
      let read = away.reading
      model.approach(shown, to: .visible)
      try await waitUntil { shown.body != nil }
      await shown.reading?.value
      #expect(away.reading == read && away.loadingAttachments)
      model.approach(away, to: .near)
      try await waitUntil { model.attachmentFailure(of: away) == nil }
      #expect(!away.loadingAttachments)
    }

    // Following the mailbox after a failed Try Again can fail too. Its actions go, but the text and
    // Try Again stay, and the next answer brings the actions back even without the files.
    // A retry without the files brings no other text either: not another document, not the first
    // one, and not another plain text while the reader shows that because a layout failed.
    @Test(
      .hangLimit,
      arguments: [
        (nil, nil), (nil, #""html":"<p>Another text</p>""#),
        (#""text":"Hi""#, #""text":"Hi","html":"<p>Another text</p>""#),
        (#""html":"<p>Hi</p>""#, #""text":"Another text","html":"<p>Hi</p>""#),
      ] as [(String?, String?)])
    @MainActor func theTextStaysWhenItsReaderCannotFollow(saved: String?, retried: String?)
      async throws
    {
      let gmail = Gmail(count: 1)
      func cache(_ content: String) async throws {
        try await gmail.cache(
          #"{"version":2,"id":"1",\#(content),"headers":{}}"#, id: "1", protectedIDs: [],
          revision: gmail.read().revision)
      }
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        if let saved {
          try await cache(saved)
        } else {
          try await save("1", images: 0, listed: false, of: Data(), in: gmail)
        }
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      await gmail.beforeRead { () async throws(MailboxFailure) in throw .unavailable }
      model.load(open)
      await open.reading?.value
      #expect(open.presentation == nil)
      #expect(open.body != nil && !open.failed)
      #expect(model.attachmentFailure(of: open) == .unavailable)
      await gmail.beforeRead(nil)
      let text = open.body?.plainText, document = open.body?.rich?.document
      if let retried { try await cache(retried) }
      model.loadAttachments(of: open)
      try await waitUntil { !open.loadingAttachments }
      #expect(open.presentation != nil && open.presentation?.body.plainText == text)
      #expect(open.body?.plainText == text && open.body?.rich?.document == document)
      #expect(model.attachmentFailure(of: open) == .unavailable)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { !open.loadingAttachments }
      #expect(open.presentation != nil && model.attachmentFailure(of: open) == nil)
    }

    // Settings can close while a message away from the screen still follows the mailbox. That read
    // brings no files, so another one does once the message is back.
    @Test(.hangLimit) @MainActor func missingFilesLoadAfterAReadThatWasOnItsWay() async throws {
      let gmail = Gmail(count: 2), follow = Gate()
      defer { follow.open() }
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        try await save("1", images: 0, listed: false, of: Data(), in: gmail)
        try await save("2", images: 0, of: Data(), in: gmail)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let other = model.thread[1]
      model.approach(other, to: .near)
      try await waitUntil { other.presentation != nil }
      await other.reading?.value
      #expect(model.attachmentFailure(of: other) == .unavailable)
      await gmail.failRequests(nil)
      let held = Mutex(false)
      await gmail.beforeRead { () async throws(MailboxFailure) in
        let first = held.withLock { held in
          defer { held = true }
          return !held
        }
        if first { try? await follow.hold() }
      }
      model.load(other)
      await follow.entered()
      model.approach(other, to: .away)
      model.loadAttachments(of: other)
      model.approach(other, to: .visible)
      follow.open()
      try await waitUntil { model.attachmentFailure(of: other) == nil }
      #expect(!other.loadingAttachments && !other.failed)
    }

    // The document names no destination, so the same text can lead elsewhere once the files load.
    @Test(.hangLimit) @MainActor func aLinkChangedWithTheMissingFilesOpensItsNewDestination()
      async throws
    {
      func html(_ path: String) -> String { "<a href='https://shop.example/\(path)'>Shop</a>" }
      let gmail = Gmail(count: 1)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: nil, html: html("old"), excluded: nil, images: nil,
          attachments: nil, headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      model.approach(open, to: .visible)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      let old = try #require(open.body?.rich), document = open.admissions
      open.links.point(at: 0, in: old)
      try await waitUntil { open.links.pointed == "https://shop.example/old" }

      try await replace("1", html: html("new"), in: gmail)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      let new = try #require(open.body?.rich)
      // The web view stays, with its images and the place being read.
      #expect(new.document == old.document && open.admissions == document)
      // So the pointer can still be over the link.
      try await waitUntil { open.links.pointed == "https://shop.example/new" }
      // It can also reach the link before the web view has the new destinations.
      open.links.point(at: nil, in: old)
      #expect(open.links.pointed == nil)
      open.links.point(at: 0, in: old)
      try await waitUntil { open.links.pointed == "https://shop.example/new" }
      #expect(await open.links.inspect(0, in: old) == nil)
      #expect(await open.links.inspect(0, in: new)?.destination == "https://shop.example/new")
    }

    // The document stays on the screen while the files load, so its images go on as they were. A
    // changed document needs a new permission.
    enum ImageState: CaseIterable { case shown, loading, changed }
    @Test(.hangLimit, arguments: ImageState.allCases) @MainActor
    func imagesContinueWhenMissingFilesLoad(state: ImageState) async throws {
      func html(_ path: Int) -> String { "<p>Lisbon</p><img src='https://images.example/\(path)'>" }
      let png = try largeImage(), transfer = Gate(), gmail = Gmail(count: 1)
      let server = ImageServer(image: png, gate: transfer)
      let (model, _, observing) = try await reader(of: gmail, opening: "1", transfer: server) {
        let body = CachedBody(
          version: 2, id: "1", text: nil, html: html(0), excluded: nil, images: nil,
          attachments: nil, headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      let first = try #require(open.presentation), document = open.admissions
      model.loadImages(for: first)
      await first.configure(device: .always)
      await first.visibleImages([0])
      let request = Task { try? await first.remoteImage(at: 0) }
      try await waitUntil { await server.requests >= 1 }
      #expect(await server.requests == 1)
      if state != .loading {
        transfer.open()
        #expect(await request.value != nil)
      }

      let live = html(state == .changed ? 1 : 0)
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/html","body":{"size":\(live.utf8.count),
            "data":"\(Data(live.utf8).base64EncodedString())"}},
          {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}}
        ]}}
        """)
      if state == .changed {
        try await replace(
          "1", html: live,
          files: [
            .init(locator: "0.1", name: "plan.pdf", mimeType: "application/pdf", size: 3)
          ], in: gmail)
      }
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      #expect(open.presentation?.attachments.map(\.name) == ["plan.pdf"])
      let images = try #require(model.remoteImages(for: open))
      #expect(images.consent == (state != .changed))
      #expect((open.admissions == document) == (state != .changed))
      transfer.open()
      // Two images of this size fill the display budget. The one on the screen counts once.
      var decoder = ImageBudget()
      let decoded = decoder.admit(png, remote: true)
      let image = try #require(decoded)
      if state == .changed {
        #expect(images.reader === open.presentation)
      } else {
        #expect(await request.value != nil)
        #expect(try await images.reader.remoteImage(at: 0) != nil)
        #expect(model.images.reserve(image) && !model.images.reserve(image))
        model.images.release([image])
      }
      #expect(await server.requests == 1)
      model.select(nil)
      try await waitUntil {
        guard model.images.reserve(image) else { return false }
        defer { model.images.release([image]) }
        guard model.images.reserve(image) else { return false }
        model.images.release([image])
        return true
      }
    }

    // A message that left the screen reads its body again, which can name other images by then.
    @Test(.hangLimit) @MainActor func otherImagesNeedANewPermissionBackOnTheScreen() async throws {
      let gmail = Gmail(count: 2)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        try await save("1", images: 0, remote: 1, listed: false, of: Data(), in: gmail)
        try await save("2", images: 0, of: Data(), in: gmail)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let other = model.thread[1]
      model.approach(other, to: .near)
      try await waitUntil { other.presentation != nil }
      model.loadImages(for: try #require(other.presentation))
      #expect(model.remoteImages(for: other)?.consent == true)
      model.approach(other, to: .away)
      #expect(other.body == nil)

      try await replace(
        "1", html: "<p>Lisbon</p><img src='https://images.example/other' alt='remote'>", in: gmail)
      await gmail.failRequests(nil)
      model.approach(other, to: .near)
      try await waitUntil { other.presentation != nil }
      #expect(other.body?.rich?.remoteImages == ["https://images.example/other"])
      #expect(model.remoteImages(for: other)?.consent == false)
    }

    // The body that comes with the files no longer has its image, so one that waited gets the room.
    @Test(.hangLimit) @MainActor func filesThatLoadReturnTheRoomOfAnImage() async throws {
      let gmail = Gmail(count: 2), png = try largeImage()
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        try await save("1", images: 2, of: png, in: gmail)
        try await save("2", images: 1, listed: false, of: png, in: gmail)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open), other = model.thread[1]
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      model.approach(other, to: .near)
      try await waitUntil { other.body?.rich?.inlineImages.count == 1 }
      await gmail.supplyMessage(
        """
        {"id":"2","threadId":"conversation","payload":{"mimeType":"text/plain",
          "body":{"size":2,"data":"SGk"}}}
        """)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      try await waitUntil { other.body?.rich?.inlineImages.count == 2 }
    }

    // An image that comes with the files waits while it would move the text being read.
    @Test(.hangLimit) @MainActor func anImageThatLoadsWithTheFilesWaitsForTheText() async throws {
      let gmail = Gmail(count: 1), png = try largeImage(side: 8)
      let html = "<p>Lisbon</p><img src='cid:image0' alt='image0'>"
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: nil, html: html, excluded: nil, images: nil,
          attachments: nil, headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      open.viewport.resize(to: 700, moving: 0)
      open.viewport.visible = 100...600
      let document = open.admissions
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/related","parts":[
          {"mimeType":"text/html","body":{"size":\(html.utf8.count),
            "data":"\(Data(html.utf8).base64EncodedString())"}},
          {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<image0>"}],
            "body":{"size":\(png.count),"data":"\(png.base64EncodedString())"}}
        ]}}
        """)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      #expect(open.body?.rich?.inlineImages.isEmpty == true && open.admissions == document)
      open.viewport.visible = 0...500
      model.scrolled(open)
      #expect(open.body?.rich?.inlineImages.count == 1 && open.admissions == document + 1)
    }

    // A picture used twice can show in only one of its places. Files that load keep it to that one.
    @Test(.hangLimit) @MainActor func aRepeatedImageWaitsForTheText() async throws {
      let gmail = Gmail(count: 2), png = try largeImage()
      let html = "<p>Lisbon</p><img src='cid:image0' alt='1'><img src='cid:image0' alt='2'>"
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        try await save("2", images: 1, of: png, in: gmail)
        let image = CachedBody.Image(
          contentId: "image0", mimeType: "image/png", data: png.base64EncodedString(), width: 4096,
          height: 4096)
        let body = CachedBody(
          version: 2, id: "1", text: nil, html: html, excluded: nil,
          images: .init(admitted: [image]), attachments: nil, headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open), other = model.thread[1]
      try await waitUntil { open.presentation != nil }
      model.approach(other, to: .near)
      try await waitUntil { other.presentation != nil }
      #expect(other.body?.rich?.inlineImages.keys.sorted() == [0])
      other.viewport.resize(to: 700, moving: 0)
      other.viewport.visible = 100...600
      open.fallback = true
      model.followFallback(of: open)
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/related","parts":[
          {"mimeType":"text/html","body":{"size":\(html.utf8.count),
            "data":"\(Data(html.utf8).base64EncodedString())"}},
          {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<image0>"}],
            "body":{"size":\(png.count),"data":"\(png.base64EncodedString())"}}
        ]}}
        """)
      await gmail.failRequests(nil)
      model.loadAttachments(of: other)
      try await waitUntil { model.attachmentFailure(of: other) == nil }
      #expect(other.body?.rich?.inlineImages.keys.sorted() == [0])
      other.viewport.visible = 0...500
      model.scrolled(other)
      #expect(other.body?.rich?.inlineImages.count == 2)
    }

    // The notice shows when the text arrives. Once it goes away, text below the screen's top stays.
    // At the top, the count that comes back in the compact reader shows too.
    @Test(.hangLimit, arguments: [true, false], [true, false]) @MainActor
    func theNoticeLeavesTheTextInPlace(reading: Bool, compact: Bool) async throws {
      let gmail = Gmail(count: 1), read = Gate()
      defer { read.open() }
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        try await save("1", images: 0, listed: false, of: Data(), in: gmail)
        await gmail.failRequests(.unavailable)
        await gmail.beforeBody { try await read.hold() }
      }
      defer { observing.cancel() }
      let open = try #require(model.open), probes = Probes()
      let window = try show(model, in: probes, compact: compact)
      defer { window.close() }
      try await waitUntil { scrollView(in: window.contentView) != nil }
      let scroll = try #require(scrollView(in: window.contentView))
      await read.entered()
      try await waitUntil { scroll.documentView?.frame.height ?? 0 > 0 }
      // The empty reader took its place, and nothing moves before the text comes.
      try await Task.sleep(for: .milliseconds(100))
      read.open()
      try await waitUntil { probes.views.last?.frame.height == 700 }
      // The text does not move once it shows.
      try await Task.sleep(for: .milliseconds(100))
      #expect(open.attachmentFailure != nil && scroll.contentView.bounds.minY == 0)

      let probe = try #require(probes.views.last)
      func top() -> CGFloat { probe.convert(probe.bounds, to: nil).maxY }
      for y in reading ? [250.0] : [250, 0] {
        try await scrollTo(y, in: scroll, of: open)
      }
      let before = top(), height = try #require(scroll.documentView).frame.height
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"text/html",
          "body":{"size":13,"data":"\(Data("<p>Lisbon</p>".utf8).base64EncodedString())"}}}
        """)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      try await waitUntil { scroll.documentView?.frame.height != height }
      // The text does not move after the notice went away.
      try await Task.sleep(for: .milliseconds(100))
      #expect(probe.window != nil)
      if reading {
        #expect(abs(top() - before) < 1)
      } else {
        #expect(scroll.contentView.bounds.minY == 0 && top() > before)
      }
    }

    // Without its picture the message shows its plain text, which stays while it is being read.
    @Test(.hangLimit) @MainActor func plainTextBeingReadWaitsForItsPicture() async throws {
      let gmail = Gmail(count: 1), png = try largeImage(side: 8)
      let html = "<img src='cid:image0'>"
      let text = String(repeating: "Lisbon\n", count: 200)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: text, html: html, excluded: nil, images: nil,
          attachments: nil, headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      #expect(open.body != nil && open.body?.rich == nil)
      let window = try show(model, in: Probes())
      defer { window.close() }
      try await waitUntil {
        scrollView(in: window.contentView)?.documentView?.frame.height ?? 0 > 2000
      }
      let scroll = try #require(scrollView(in: window.contentView))
      try await scrollTo(1000, in: scroll, of: open)
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/related","parts":[
          {"mimeType":"text/plain","body":{"size":\(text.utf8.count),
            "data":"\(Data(text.utf8).base64EncodedString())"}},
          {"mimeType":"text/html","body":{"size":\(html.utf8.count),
            "data":"\(Data(html.utf8).base64EncodedString())"}},
          {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<image0>"}],
            "body":{"size":\(png.count),"data":"\(png.base64EncodedString())"}}
        ]}}
        """)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      // The plain text stays while it is being read.
      try await Task.sleep(for: .milliseconds(100))
      #expect(open.body?.rich == nil)
      try await scrollTo(0, in: scroll, of: open)
      try await waitUntil { open.body?.rich?.inlineImages.count == 1 }
    }

    // Other images need a new permission, whose prompt comes back above the text being read.
    @Test(.hangLimit) @MainActor func thePromptThatComesBackLeavesTheTextInPlace() async throws {
      let gmail = Gmail(count: 1)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        try await save("1", images: 0, remote: 1, listed: false, of: Data(), in: gmail)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open), probes = Probes()
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      model.loadImages(for: try #require(open.imageReader))
      let window = try show(model, in: probes)
      defer { window.close() }
      try await waitUntil { probes.views.last?.frame.height == 700 }
      let scroll = try #require(scrollView(in: window.contentView))
      try await scrollTo(250, in: scroll, of: open)
      func top() -> CGFloat? {
        probes.views.last.flatMap { $0.window == nil ? nil : $0.convert($0.bounds, to: nil).maxY }
      }
      let before = try #require(top())
      try await replace(
        "1", html: "<p>Lisbon</p><img src='https://images.example/1'>", in: gmail)
      await gmail.failRequests(nil)
      model.loadAttachments(of: open)
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      try await waitUntil { probes.views.count == 2 && top() != nil }
      // The text does not move after the prompt came back.
      try await Task.sleep(for: .milliseconds(100))
      #expect(model.asksForImages(open))
      #expect(abs(try #require(top()) - before) < 1)
    }

    // The mailbox comes back while the first read, or Try Again, waits for a request that then fails.
    @Test(.hangLimit, arguments: [true, false]) @MainActor
    func aReconnectDuringAFailingReadLoadsMissingFiles(first: Bool) async throws {
      let gmail = Gmail(count: 1)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil, attachments: nil,
          headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      var open = try #require(model.open)
      try await waitUntil { open.body != nil }
      await #expect(throws: MailboxFailure.unavailable) { try await worker.refresh() }
      try await waitUntil { model.snapshot?.coverage.first?.syncFailure == .unavailable }
      let listed = """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
          {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}}
        ]}}
        """
      let request = Gate()
      defer { request.open() }
      await gmail.beforeReply {
        try? await request.hold()
        await gmail.supplyMessage("{}")
        await gmail.beforeReply { await gmail.supplyMessage(listed) }
      }
      await gmail.failRequests(nil)
      if first {
        model.select(nil)
        model.select(open.id)
        open = try #require(model.open)
      } else {
        model.loadAttachments(of: open)
      }
      await request.entered()
      // Older mail would wait for the held read.
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil {
        model.snapshot?.coverage.first.map { $0.syncFailure == nil && !$0.refreshing } == true
      }
      #expect(open.loadingAttachments != first)
      request.open()
      try await waitUntil { open.body != nil && !open.loadingAttachments }
      #expect(model.attachmentFailure(of: open) == nil)
      #expect(open.presentation?.attachments.map(\.name) == ["plan.pdf"])
    }

    // The mailbox comes back while a read follows the open reader. That read does not ask for the
    // files. Another one replaces it, or it fails. A list that is known never counts as missing.
    @Test(.hangLimit, arguments: [true, false], [true, false]) @MainActor
    func aReconnectWhileAReaderFollowsLoadsMissingFiles(replaced: Bool, known: Bool) async throws {
      let gmail = Gmail(count: 1)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "1", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil,
          attachments: known ? [] : nil,
          headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.body != nil }
      await open.reading?.value
      await #expect(throws: MailboxFailure.unavailable) { try await worker.refresh() }
      try await waitUntil { model.snapshot?.coverage.first?.syncFailure == .unavailable }
      await open.reading?.value
      await gmail.supplyMessage(
        """
        {"id":"1","threadId":"conversation","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
          {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}}
        ]}}
        """)
      let read = Gate()
      defer { read.open() }
      let follow = Mutex<Int?>(nil)
      await gmail.beforeRead { () async throws(MailboxFailure) in
        let task = withUnsafeCurrentTask { $0?.hashValue }
        let first = follow.withLock { held in
          defer { held = held ?? task }
          return held == nil
        }
        if first { try? await read.hold() }
        // It tries twice. Other reads, as those of the list, go on.
        if !replaced, follow.withLock({ $0 }) == task { throw .unavailable }
      }
      model.load(open)
      await read.entered()
      await gmail.failRequests(nil)
      try await worker.refresh(allowBackfill: { false })
      try await waitUntil {
        model.snapshot?.coverage.first.map { $0.syncFailure == nil && !$0.refreshing } == true
      }
      #expect(!open.loadingAttachments && (model.attachmentFailure(of: open) == nil) == known)
      if replaced { model.load(open) }
      read.open()
      if known {
        await open.reading?.value
        #expect(model.attachmentFailure(of: open) == nil && open.failed == !replaced)
        return
      }
      try await waitUntil { model.attachmentFailure(of: open) == nil }
      #expect(open.presentation?.attachments.map(\.name) == ["plan.pdf"])
      #expect(open.body?.plainText == "Hi" && !open.failed)
    }

    // #4465: received mail keeps no recipients in the list, so its line must not depend on a commit.
    // Mac reads the body alone, without a transfer.
    @Test(.hangLimit, arguments: [true, false])
    @MainActor func recipientsStayWhenTheReadStateChanges(transfers: Bool) async throws {
      let gmail = Gmail(count: 1)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "1", transfer: transfers ? ImageServer(image: Data()) : nil
      ) {
        let body = CachedBody(
          version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil, attachments: [],
          headers: ActionHeaders([
            "to": ["Mara Novak <mara@example.org>, \"Weber, Jonas\" <jonas@example.org>"],
            "cc": ["=?UTF-8?Q?Ana_Kova=C4=8D?= <ana@example.org>"],
          ]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
          revision: gmail.read().revision)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { open.body != nil }
      let directory = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
      func line(compact: Bool) -> String? {
        ThreadMessageView(
          render: { _, _ in EmptyView() }, model: model, connection: nil, message: open,
          compact: compact,
          leads: true, catalog: InterfaceCatalog(directory: directory, preferred: { ["en"] }),
          moved: { _ in }
        ).addressLine
      }
      let compact = "to Mara Novak, Weber, Jonas · cc ana@example.org"
      #expect(line(compact: true) == compact)
      #expect(line(compact: false) == "To: Mara Novak, Weber, Jonas · Cc: ana@example.org")
      let row = try #require(model.selected), unread = row.message.unread
      model.change(.toggleRead, row.id, unread: unread)
      #expect(model.selected?.message.unread == !unread && line(compact: true) == compact)
      try await waitUntil { !model.saving }
      #expect(model.selected?.message.unread == !unread && line(compact: true) == compact)
    }

    // The read of another message can be the first to find that the mailbox is locked.
    // So can the check whether a commit overtook that read, a read that ends as its message
    // scrolls away, or a remote image, also one of the open message.
    enum LockedRead: CaseIterable { case body, overtaken, scrolledAway, image, openImage }
    @Test(.hangLimit, arguments: LockedRead.allCases) @MainActor
    func aLockFoundByAnotherMessageWithdrawsTheThread(read: LockedRead) async throws {
      let gmail = Gmail(count: 2)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data()))
      defer { observing.cancel() }
      let other = model.thread[1]
      switch read {
      case .body:
        await gmail.lock(true)
        model.approach(other, to: .near)
      case .overtaken:
        await gmail.lock(true)
        let window = try #require(model.window)
        #expect(await !window.refreshIfSuperseded(other.row))
      case .scrolledAway:
        await gmail.beforeRead {
          await model.approach(other, to: .away)
          await gmail.lock(true)
        }
        model.approach(other, to: .near)
      case .image:
        model.approach(other, to: .near)
        try await waitUntil { other.presentation != nil }
        let reader = try #require(other.presentation)
        await gmail.lock(true)
        await #expect(throws: MailboxFailure.locked) { try await reader.remoteImage(at: 0) }
      case .openImage:
        // The lock can end before anything else reads the mailbox.
        let reader = try #require(model.open?.presentation)
        await gmail.lock(true)
        await #expect(throws: MailboxFailure.locked) { try await reader.remoteImage(at: 0) }
      }
      try await waitUntil { model.snapshot?.coverage.first?.failure == .locked }
      #expect(model.thread.isEmpty && model.open == nil && model.selection == nil)
    }

    // Two images of this size fill the display budget of one Thread.
    @Test(.hangLimit) @MainActor func theThreadSharesOneImageBudget() async throws {
      let gmail = Gmail(count: 3), png = try largeImage()
      let (model, _, observing) = try await reader(of: gmail, opening: "2") {
        try await save("1", images: 1, of: png, in: gmail)
        try await save("2", images: 1, of: png, in: gmail)
        try await save("3", images: 2, of: png, in: gmail)
      }
      defer { observing.cancel() }
      let newer = model.thread[0], open = model.thread[1], older = model.thread[2]
      func shown(_ message: ThreadMessage) -> [Int]? {
        message.body?.rich?.inlineImages.keys.sorted()
      }
      #expect(shown(open) == [0])
      model.approach(newer, to: .near)
      try await waitUntil { newer.body != nil }
      #expect(shown(newer) == [0])
      let document = try #require(newer.body?.rich?.document)
      #expect(document.contains("alt=\"image0\"") && document.contains("> image1 </body>"))
      model.approach(older, to: .near)
      try await waitUntil { older.body != nil }
      #expect(shown(older) == [])

      // Away from the screen a message returns its images, and those that waited take their room.
      // They wait longer while they could move the text at the top of the screen.
      older.viewport.resize(to: 700, moving: 0)
      older.viewport.visible = 100...600
      model.approach(newer, to: .away)
      #expect(newer.body == nil && shown(older) == [])
      model.scrolled(older)
      #expect(shown(older) == [])
      older.viewport.visible = 0...500
      model.scrolled(older)
      #expect(shown(older) == [0])
      model.approach(newer, to: .near)
      try await waitUntil { newer.body != nil }
      #expect(shown(newer) == [])
      older.fallback = true
      model.followFallback(of: older)
      try await waitUntil { shown(newer) == [0] }
    }

    // The probes stand in for documents that are gone, so only the reader can follow the choice.
    @Test(.hangLimit) @MainActor func remoteImagesReturnTheirRoomWithTheirPermission()
      async throws
    {
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      let settings = RemoteContentSettings(defaults: defaults)
      let gmail = Gmail(count: 2), png = try largeImage()
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: png), settings: settings
      ) {
        try await save("1", images: 2, of: png, in: gmail)
        try await save("2", images: 0, remote: 1, of: png, in: gmail)
      }
      defer { observing.cancel() }
      let older = model.thread[1], reader = try #require(model.open?.presentation)
      await reader.configure(device: .always)
      await reader.visibleImages([0])
      #expect(try await reader.remoteImage(at: 0) != nil)
      let window = try show(model, in: Probes())
      defer { window.close() }
      try await waitUntil { older.body?.rich?.inlineImages.count == 1 }
      settings.choose(.never)
      try await waitUntil { older.body?.rich?.inlineImages.count == 2 }
    }

    // Beyond what is kept away from the screen, showing images again asks again.
    @Test(.hangLimit) @MainActor func imagesGivenUpNeedANewPermission() async throws {
      let gmail = Gmail(count: 3)
      let server = ImageServer(image: try largeImage(side: 2100, noise: true))
      let (model, _, observing) = try await reader(of: gmail, opening: "2", transfer: server) {
        for id in ["1", "2", "3"] {
          try await save(id, images: 0, remote: id == "2" ? 0 : 3, of: Data(), in: gmail)
        }
      }
      defer { observing.cancel() }
      func read(_ message: ThreadMessage) async throws {
        model.approach(message, to: .near)
        try await waitUntil { message.presentation != nil }
        let reader = try #require(message.presentation)
        model.loadImages(for: reader)
        await reader.configure(device: .always)
        await reader.visibleImages([0, 1, 2])
        for index in 0..<3 { #expect(try await reader.remoteImage(at: index) != nil) }
        model.approach(message, to: .away)
      }
      let newer = model.thread[0], older = model.thread[2]
      try await read(older)
      #expect(older.imageConsent != nil)
      try await read(newer)
      #expect(older.imageConsent == nil && newer.imageConsent != nil)
    }

    // One permission asks the sender once, also when the image must wait for room.
    @Test(.hangLimit) func anImageWithoutRoomIsNotAskedForAgain() async throws {
      let png = try largeImage(), server = ImageServer(image: png)
      var decoder = ImageBudget()
      let decoded = decoder.admit(png, remote: true)
      let image = try #require(decoded)
      let budget = SharedImageBudget()
      #expect(budget.reserve(image) && budget.reserve(image))
      let reader = MessageReader(
        body: try await readerBody(
          html: "<p>Lisbon</p><img src='https://images.example/0'>", text: nil),
        sender: nil, transfer: { server }, validate: {})
      await reader.share(budget, RemoteImageAllowance(), returned: {}, lost: { _ in })
      await reader.configure(device: .ask)
      await reader.loadImages()
      await reader.visibleImages([0])
      #expect(try await reader.remoteImage(at: 0) == nil)
      budget.release([image])
      #expect(try await reader.remoteImage(at: 0) != nil)
      #expect(await server.requests == 1)
    }

    // Permission and the mailbox can go while a transfer waits for its turn.
    // Every reader shares the twelve, so the cases take turns.
    @Test(.hangLimit, .serialized, arguments: [true, false])
    func messagesShareTwelveTransfers(locking: Bool) async throws {
      let server = SlowServer(), withdrawn = Mutex(false)
      let gone: @Sendable () -> Bool = { withdrawn.withLock(\.self) }
      let html = (0..<6).map { "<img src='https://images.example/\($0)'>" }.joined()
      try await withThrowingTaskGroup { group in
        for _ in 0..<3 {
          let reader = MessageReader(
            body: try await readerBody(html: "<p>Lisbon</p>" + html, text: nil), sender: nil,
            transfer: { server },
            validate: { if locking, gone() { throw MailboxFailure.locked } })
          await reader.configure(device: .always)
          await reader.visibleImages(Set(0..<6))
          for index in 0..<6 {
            group.addTask {
              _ = try? await reader.remoteImage(at: index, while: { locking || !gone() })
            }
          }
        }
        try await waitUntil { await server.active == 12 }
        // No event says that the others stay behind.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await server.active == 12)
        withdrawn.withLock { $0 = true }
        await server.answer()
        try await group.waitForAll()
      }
      #expect(await server.requests == 12)
    }

    // Bodies near the screen are read one at a time and give way to one that comes on it.
    @Test(.hangLimit) @MainActor func bodiesOnTheScreenAreReadFirst() async throws {
      let gmail = Gmail(count: 5)
      let (model, _, observing) = try await reader(of: gmail, opening: "3") {
        for id in ["1", "2", "3", "4", "5"] {
          try await gmail.cache(
            Self.body(id), id: id, protectedIDs: [], revision: gmail.read().revision)
        }
      }
      defer { observing.cancel() }
      let skipped = model.thread[0], visible = model.thread[1]
      let next = model.thread[3], last = model.thread[4]
      let reads = await gmail.checkedBodyReads, prefetch = Gate()
      await gmail.beforeBody { try await prefetch.hold() }
      model.approach(try #require(model.open), to: .away)
      model.approach(last, to: .near)
      await prefetch.entered()
      model.approach(next, to: .near)
      model.approach(skipped, to: .near)
      model.approach(skipped, to: .away)
      // Nothing marks a read that does not start.
      try await Task.sleep(for: .milliseconds(100))
      #expect(await gmail.checkedBodyReads == reads + 1)

      // The first read stays held, so its body can only come from a new one.
      model.approach(visible, to: .visible)
      try await waitUntil { visible.body != nil && next.body != nil && last.body != nil }
      #expect(await gmail.checkedBodyReads == reads + 4)
      #expect(skipped.body == nil && !skipped.failed)
    }

    // Try Again on the screen does not wait for the bodies away from it, and the nearest to the
    // screen comes next, wherever the open message is.
    @Test(.hangLimit) @MainActor func tryAgainComesBeforeTheBodiesAwayFromTheScreen() async throws {
      let gmail = Gmail(count: 5)
      let (model, _, observing) = try await reader(of: gmail, opening: "5") {
        for id in ["2", "3", "4", "5"] {
          try await gmail.cache(
            Self.body(id), id: id, protectedIDs: [], revision: gmail.read().revision)
        }
      }
      defer { observing.cancel() }
      let far = model.thread[1], near = model.thread[3], failed = model.thread[4]
      model.approach(model.thread[0], to: .away)
      await gmail.failRequests(.unavailable)
      model.approach(failed, to: .visible)
      try await waitUntil { failed.failed }
      await gmail.failRequests(nil)

      let first = Gate(), second = Gate()
      await gmail.beforeBody { try await first.hold() }
      model.approach(far, to: .near)
      await first.entered()
      model.approach(near, to: .near)
      await gmail.beforeBody { try await second.hold() }
      model.retry(failed)
      await second.entered()
      #expect(near.body == nil && far.body == nil)
      // Its reply holds the next read, which is that of the nearest message.
      let third = Gate()
      await gmail.beforeBody { try await third.hold() }
      second.open()
      try await waitUntil { failed.body != nil }
      await third.entered()
      model.approach(near, to: .away)
      try await waitUntil { far.body != nil }
      #expect(near.body == nil)
    }

    // Another window and a body that scrolled off the screen can hold both of the connection's reads.
    // Try Again asks for the message, or only for its missing files.
    @Test(.hangLimit, arguments: [true, false]) @MainActor
    func tryAgainOnTheOpenMessageTakesAReadFromThoseAway(files: Bool) async throws {
      let gmail = Gmail(count: 3)
      let (model, _, observing) = try await reader(of: gmail, opening: "1") {
        for id in ["2", "3"] {
          try await gmail.cache(
            Self.body(id), id: id, protectedIDs: [], revision: gmail.read().revision)
        }
        if files { try await save("1", images: 0, listed: false, of: Data(), in: gmail) }
        await gmail.failRequests(.unavailable)
      }
      defer { observing.cancel() }
      let open = try #require(model.open)
      try await waitUntil { files ? open.body != nil : open.failed }
      await open.reading?.value
      await gmail.failRequests(nil)
      let window = Gate(), prefetch = Gate()
      defer { window.open() }
      let elsewhere = Task {
        try await BodyReads.shared.load(gmail.scope) { try await window.hold() }
      }
      defer { elsewhere.cancel() }
      await window.entered()
      await gmail.beforeBody { try await prefetch.hold() }
      model.approach(model.thread[0], to: .near)
      await prefetch.entered()
      model.approach(open, to: .visible)
      if files { model.loadAttachments(of: open) } else { model.retry(open) }
      try await waitUntil { open.body != nil && model.attachmentFailure(of: open) == nil }
    }

    // Files that a mailbox without access refused come back nearest to the screen first.
    @Test(.hangLimit) @MainActor func refusedFilesLoadNearestFirst() async throws {
      let gmail = Gmail(count: 3)
      let (model, _, observing) = try await reader(of: gmail, opening: "1") {
        for id in ["1", "2", "3"] {
          try await save(id, images: 0, listed: id == "1", of: Data(), in: gmail)
        }
        await gmail.failRequests(.authorizationRequired)
      }
      defer { observing.cancel() }
      let far = model.thread[0], near = model.thread[1]
      model.approach(model.thread[2], to: .visible)
      for message in [far, near] {
        model.approach(message, to: .near)
        try await waitUntil { model.attachmentFailure(of: message) == .authorizationRequired }
        await message.reading?.value
      }
      await gmail.failRequests(nil)
      let earlier = await gmail.bodiesRead.count
      model.loadRefusedAttachments()
      try await waitUntil {
        model.attachmentFailure(of: near) == nil && model.attachmentFailure(of: far) == nil
      }
      #expect(await gmail.bodiesRead.dropFirst(earlier) == ["2", "3"])
    }

    // Bodies that load later above the screen must not move what it shows.
    @Test(.hangLimit) @MainActor func aMessageWithoutItsBodyKeepsItsPlace() async throws {
      let gmail = Gmail(count: 3)
      let (model, _, observing) = try await reader(of: gmail, opening: "2")
      defer { observing.cancel() }
      let thread = model.thread, place = ReadingPlace()
      place.anchor = thread[1].id
      place.follow(thread[...])
      for (index, message) in thread.enumerated() {
        place.moved(message.id, to: body(at: index))
      }
      place.scrolling = true
      #expect(thread[1].body != nil && thread[2].body == nil)
      place.scrolled(to: CGRect(x: 0, y: 1000, width: 0, height: 500))
      #expect(place.anchor == thread[1].id)
      place.scrolled(to: CGRect(x: 0, y: 1400, width: 0, height: 500))
      #expect(place.anchor == thread[2].id)
    }

    // A long address took a hyphen and a second line in a narrow reader (#4708).
    @Test(
      .hangLimit,
      arguments: [
        (
          "Jonas Weber <jonas.weber.lisbon.travel.plans@correspondence.example>",
          DynamicTypeSize.large
        ),
        ("jonas.weber.lisbon.travel.plans@correspondence.example", .large),
        ("jonas.weber.lisbon.travel.plans@correspondence.example", .accessibility3),
      ])
    @MainActor func aLongAddressKeepsTheHeaderOnOneLine(from: String, size: DynamicTypeSize)
      async throws
    {
      let gmail = Gmail(count: 3)
      await gmail.deliver(
        "4", from: from,
        subject: "Lisbon", thread: "conversation")
      let (model, _, observing) = try await reader(of: gmail, opening: "4")
      defer { observing.cancel() }
      let message = try #require(model.open)
      #expect(message.row.message.address.hasPrefix("jonas.weber.lisbon"))
      func bodyTop(width: CGFloat) async throws -> CGFloat {
        var top: CGFloat?
        let window = NSWindow(
          contentRect: CGRect(x: 0, y: 0, width: width, height: 300), styleMask: .borderless,
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
          rootView: ThreadMessageView(
            render: { _, _ in Color.clear }, model: model, connection: nil, message: message,
            compact: false,
            leads: true, catalog: .init()
          ) { top = $0.minY }
          .frame(width: width).coordinateSpace(.named(ReadingPlace.content))
          .dynamicTypeSize(size))
        window.orderFrontRegardless()
        try await waitUntil { top != nil }
        return try #require(top)
      }
      let wide = try await bodyTop(width: 900)
      for width: CGFloat in [600, 450, 350, 280] {
        #expect(try await bodyTop(width: width) == wide, "at \(width)pt")
      }
    }

    // A message above the screen has no place to keep, also when the next one shows only its header.
    @Test(.hangLimit) @MainActor func aHeaderAtTheTopKeepsItsOwnMessage() async throws {
      let gmail = Gmail(count: 3)
      let (model, _, observing) = try await reader(of: gmail, opening: "2")
      defer { observing.cancel() }
      let thread = model.thread, place = ReadingPlace()
      place.follow(thread[...])
      for (index, message) in thread.enumerated() { place.moved(message.id, to: body(at: index)) }
      #expect(thread[0].body == nil && thread[1].body != nil && thread[2].body == nil)
      place.scrolling = true
      place.scrolled(to: CGRect(x: 0, y: 610, width: 0, height: 500))
      #expect(place.anchor == thread[1].id)
      // Too low a screen for the body below the header.
      place.scrolled(to: CGRect(x: 0, y: 1310, width: 0, height: 50))
      #expect(place.anchor == thread[2].id)
      // The message above then loads, and the reader follows the text it moved.
      place.scrolling = false
      place.moved(thread[2].id, to: body(at: 2).offsetBy(dx: 0, dy: 300))
      #expect(place.floor == 1660)
    }

    /// Bodies of 600pt, each below a header of 100pt.
    private func body(at index: Int) -> CGRect {
      CGRect(x: 0, y: CGFloat(index) * 700, width: 0, height: 600)
    }

    // The messages hold images, so nothing may keep them once the reader closes.
    @Test(.hangLimit) @MainActor func aClosedReaderLetsItsMessagesGo() async throws {
      let gmail = Gmail(count: 3)
      let (model, _, observing) = try await reader(of: gmail, opening: "2")
      defer { observing.cancel() }
      weak let open = model.open
      weak let other = model.thread[0]
      var place: ReadingPlace? = ReadingPlace()
      place?.follow(model.thread[...])
      #expect(open?.viewport.hold != nil)
      model.select(nil)
      place = nil
      try await waitUntil { open == nil && other == nil }
    }

    // The actions of a message away from the screen follow the mailbox once it comes near again.
    @Test(.hangLimit) @MainActor func aCommitReadsOnlyTheMessagesNearTheScreen() async throws {
      let gmail = Gmail(count: 3)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data()))
      defer { observing.cancel() }
      let near = model.thread[0], away = model.thread[2]
      for message in [near, away] {
        model.approach(message, to: .near)
        try await waitUntil { message.readings == 1 }
      }
      model.approach(away, to: .away)
      await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
      try await worker.refresh()
      try await waitUntil { model.thread.count == 4 && near.readings == 2 }
      #expect(away.body != nil && away.readings == 1)
      model.approach(away, to: .near)
      try await waitUntil { away.readings == 2 }
    }

    // The commit is saved, and then published or not, only after the link started to wait for it.
    // One listed first reaches the message while its worker still waits for the reply. A late one is
    // published once the link gave up. An unread one never brings the message along.
    enum Commit: CaseIterable {
      case saved, listedFirst, late, failed, overtaken, afterLapse, goingOffline, unread,
        duringChecks, retryFails
      // The check itself does not end in time.
      case stalled, slow, overtakenTooLong
    }
    @Test(.hangLimit, arguments: Commit.allCases)
    @MainActor func aLinkChosenDuringACommitWaitsForItsMessageToFollow(commit: Commit) async throws
    {
      let gmail = Gmail(count: 3)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "3", text: nil, html: "<a href='https://shop.example/'>Shop</a>",
          excluded: nil, images: nil, attachments: commit == .retryFails ? nil : [],
          headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "3", protectedIDs: [],
          revision: gmail.read().revision)
        if commit == .retryFails { await gmail.failRequests(.unavailable) }
      }
      defer { observing.cancel() }
      let message = model.thread[0]
      model.approach(message, to: .visible)
      try await waitUntil { message.readings == 1 }
      let rich = try #require(message.body?.rich)
      if commit == .afterLapse {
        // The message could not follow an earlier change.
        let row = message.row.readerRevision
        model.approach(message, to: .away)
        await gmail.change(["5"], to: ["INBOX"], event: "messagesAdded")
        try await worker.refresh()
        try await waitUntil { message.row.readerRevision != row }
        await gmail.failReads(true)
        model.approach(message, to: .visible)
        try await waitUntil { message.lapses == 1 }
        await gmail.failReads(false)
      }
      await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
      let outlasted = [.late, .unread, .stalled, .slow, .overtakenTooLong].contains(commit)
      let opens = !outlasted && commit != .failed
      message.links.patience = outlasted ? .seconds(1) : .waitLimit
      let opened = Mutex([String]())
      let proceed = { @MainActor @Sendable in
        message.links.proceed(
          to: 0, in: rich,
          with: OpenURLAction { url in
            opened.withLock { $0.append(url.absoluteString) }
            return .handled
          })
      }
      let overtaken = Mutex(0)
      let held = Mutex(false)
      let choose = { @Sendable in
        await proceed()
        try? await waitUntil { await !worker.awaitingCommit.isEmpty }
      }
      switch commit {
      case .saved, .afterLapse:
        await gmail.beforeCommitReply(choose)
        try await worker.refresh()
      case .listedFirst:
        await gmail.beforeCommitReply {
          await choose()
          _ = await worker.unreadInbox()
          try? await waitUntilEnd(of: message.links.choosing)
        }
        try await worker.refresh()
      case .late:
        await gmail.beforeCommitReply {
          await proceed()
          try? await waitUntilEnd(of: message.links.choosing)
          // A cancelled check also stops waiting for the save, as this one's did.
          try? await waitUntil { await worker.awaitingCommit.isEmpty }
          let waiting = Task { _ = await worker.published(after: .max) }
          try? await waitUntil { await !worker.awaitingCommit.isEmpty }
          waiting.cancel()
          try? await waitUntilEnd(of: waiting)
        }
        try await worker.refresh()
        try await waitUntil { message.readings == 2 }
      case .stalled:
        // The checked link reaches a main thread that stays busy until the limit has passed.
        await gmail.duringLocalReads {
          await withCheckedContinuation { busy in
            Task { @MainActor in
              busy.resume()
              usleep(1_000_000)
            }
          }
        }
        proceed()
      case .slow:
        // As a read that waits for a synchronization, this one does not end when it is cancelled.
        held.withLock { $0 = true }
        await gmail.duringLocalReads {
          await Task { try? await waitUntil { !held.withLock(\.self) } }.value
        }
        #expect(await message.links.inspect(0, in: rich) == nil)
        proceed()
      case .goingOffline:
        // The new list reads the Thread. Every second read checks that nothing changed meanwhile. The
        // first five of them find that the mailbox went offline or online.
        await gmail.beforeCommitReply(choose)
        let listed = model.snapshot?.coverage.first?.revision
        let reads = Mutex(0)
        await gmail.beforeRead {
          guard await MainActor.run(body: { model.snapshot?.coverage.first?.revision != listed })
          else { return }
          let read = reads.withLock { count in
            count += 1
            return count
          }
          if read <= 10, read.isMultiple(of: 2) { await gmail.useCache(read % 4 == 2) }
        }
        try await worker.update { @Sendable _ in }
      case .unread:
        // The new list's read of the Thread is under way before the link is chosen, and outlasts it.
        let listed = model.snapshot?.coverage.first?.revision
        await gmail.beforeRead {
          guard await MainActor.run(body: { model.snapshot?.coverage.first?.revision != listed })
          else { return }
          let reading = held.withLock { reading in
            defer { reading = true }
            return reading
          }
          if !reading { try? await waitUntil { !held.withLock(\.self) } }
        }
        try await worker.update { @Sendable _ in }
        try await waitUntil { held.withLock(\.self) }
        // The menu of a long press checks the link without a choice.
        #expect(await message.links.inspect(0, in: rich) == nil)
        proceed()
      case .overtakenTooLong:
        await gmail.duringLocalReads {
          if (try? await worker.update { _ in }) != nil { overtaken.withLock { $0 += 1 } }
        }
        // On a busy machine the limit can pass before the first check.
        while overtaken.withLock({ $0 == 0 }) {
          try Task.checkCancellation()
          proceed()
          try await waitUntilEnd(of: message.links.choosing)
        }
      case .duringChecks:
        // Each of the first five checks is overtaken by another commit.
        let checks = Mutex(0)
        await gmail.duringLocalReads {
          let check = checks.withLock { count in
            count += 1
            return count
          }
          if check <= 5, (try? await worker.update { _ in }) != nil {
            overtaken.withLock { $0 += 1 }
          }
        }
        proceed()
      case .failed:
        await gmail.duringCommit {
          await gmail.saveElsewhere()
          await choose()
          await gmail.failCommit()
        }
        await #expect(throws: MailboxFailure.unavailable) { try await worker.refresh() }
        // The message then follows the change that was saved elsewhere. The link stays forgotten.
        try await waitUntil { message.readings == 2 }
      case .overtaken:
        // Another commit fails first. The link still waits for this one.
        await gmail.beforeCommitReply {
          await choose()
          await gmail.failCommit()
          await #expect(throws: MailboxFailure.unavailable) { try await worker.update { _ in } }
          try? await waitUntil { await !worker.awaitingCommit.isEmpty }
        }
        try await worker.refresh()
      case .retryFails:
        // Its files fail to load again between the save and its publication.
        await gmail.beforeCommitReply {
          await choose()
          await gmail.failReads(true)
          await model.loadAttachments(of: message)
          try? await waitUntil { await !message.loadingAttachments }
          await gmail.failReads(false)
        }
        try await worker.update { @Sendable _ in }
      }
      let choosing = try #require(message.links.choosing)
      try await waitUntilEnd(of: choosing)
      if commit != .overtakenTooLong {
        #expect(overtaken.withLock { $0 } == (commit == .duringChecks ? 5 : 0))
      }
      #expect(opened.withLock(\.self) == (opens ? ["https://shop.example/"] : []))
      if ![.duringChecks, .overtakenTooLong].contains(commit) {
        #expect(message.readings == (opens || [.late, .failed].contains(commit) ? 2 : 1))
      }
      await gmail.beforeRead(nil)
      held.withLock { $0 = false }
      await gmail.duringLocalReads(nil)
    }

    // The newer choice can be in the same message or in another one on the screen.
    @Test(.hangLimit, arguments: [0, 2])
    @MainActor func aNewerChoiceReplacesALinkThatStillWaits(newer: Int) async throws {
      let gmail = Gmail(count: 3)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        for id in ["1", "3"] {
          let body = CachedBody(
            version: 2, id: id, text: nil, html: "<a href='https://shop.example/'>Shop</a>",
            excluded: nil, images: nil, attachments: [], headers: ActionHeaders([:]))
          try await gmail.cache(
            String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: id, protectedIDs: [],
            revision: gmail.read().revision)
        }
      }
      defer { observing.cancel() }
      let (message, other) = (model.thread[0], model.thread[newer])
      for shown in [message, other] {
        model.approach(shown, to: .visible)
        try await waitUntil { shown.readings == 1 }
      }
      let rich = try #require(message.body?.rich)
      let otherRich = try #require(other.body?.rich)
      let view = WKWebView()
      let images = RemoteImageHost()
      images.attach(to: view)
      defer { images.stop() }
      let opened = Mutex([String]())
      let open = { @Sendable (choice: String) in
        OpenURLAction { _ in
          opened.withLock { $0.append(choice) }
          return .handled
        }
      }
      // A commit overtakes the first check, and then a link is chosen again.
      let checks = Mutex(0)
      let overtaken = Mutex(false)
      await gmail.duringLocalReads {
        let check = checks.withLock { count in
          count += 1
          return count
        }
        guard check == 1 else { return }
        let updated = (try? await worker.update { _ in }) != nil
        overtaken.withLock { $0 = updated }
        await MainActor.run {
          other.links.choose(0, in: otherRich, displaying: images, with: open("second"))
        }
      }
      message.links.proceed(to: 0, in: rich, with: open("first"))
      let first = try #require(message.links.choosing)
      await first.value
      await other.links.choosing?.value
      #expect(overtaken.withLock { $0 })
      #expect(opened.withLock(\.self) == ["second"])
      await gmail.duringLocalReads(nil)
    }

    // The Mac shows another list, or a folder over the reader, before the views of the old one go.
    enum MacDeparture: CaseIterable { case search, mailbox, folder, closing, hiding }
    @Test(.hangLimit, arguments: MacDeparture.allCases)
    @MainActor func aLinkIsForgottenOnceItsMacInboxIsLeft(by departure: MacDeparture) async throws {
      let gmail = Gmail(count: 1)
      let worker = try await linkWorker(of: gmail)
      let mailbox = InboxConnection(address: "pat@example.org", worker: worker) {}
      let inbox = try #require(MacInbox(profile: "personal", connections: [mailbox]))
      inbox.transfer = { ImageServer(image: Data()) }
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      let model = inbox.model
      try await expectForgottenLink(in: model, of: gmail) {
        switch departure {
        case .search: inbox.search("another")
        case .mailbox: inbox.go(.mailbox(worker.scope, folder: nil))
        case .folder: model.readerCovered = true
        case .closing: inbox.closeReader()
        case .hiding: inbox.forgetLinks()
        }
      }
    }

    // iPhone and iPad keep the message open under these, and under a lock.
    enum MobileCover: CaseIterable { case settings, sendingIdentities, drafts, composer, lock }
    @Test(.hangLimit, arguments: MobileCover.allCases)
    @MainActor func aLinkIsForgottenOnceItsMobileReaderIsCovered(by cover: MobileCover) async throws
    {
      let gmail = Gmail(count: 1)
      let worker = try await linkWorker(of: gmail)
      let vault = DeliveryFixture()
      vault.generation = gmail.scope.generation
      vault.epoch = try #require(gmail.scope.connection.epoch)
      let scene = MobileScene(
        connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
        drafts: DraftRepository(vault), outbox: vault.reopen(), catalog: InterfaceCatalog(),
        transfer: { ImageServer(image: Data()) })
      let scenes = MobileScenes()
      scenes.insert(scene)
      let model = scene.inbox
      let observing = Task { await model.observe(profile: "personal") }
      defer { observing.cancel() }
      try await expectForgottenLink(in: model, of: gmail) {
        switch cover {
        case .settings: scene.navigate(.account)
        case .sendingIdentities: scene.navigate(.sendingIdentities())
        case .drafts: scene.navigate(.drafts)
        case .composer:
          scene.open()
          try? await waitUntil { scene.composer != nil }
        case .lock: scenes.hide()
        }
      }
      #expect(model.open != nil)
      #expect((scene.composer != nil) == (cover == .composer))
    }

    @MainActor private func linkWorker(of gmail: Gmail) async throws -> MailboxWorker {
      let worker = await gmail.worker()
      try await worker.refresh()
      let body = CachedBody(
        version: 2, id: "1", text: nil, html: "<a href='https://shop.example/'>Shop</a>",
        excluded: nil, images: nil, attachments: [], headers: ActionHeaders([:]))
      try await gmail.cache(
        String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
        revision: gmail.read().revision)
      return worker
    }

    /// Leaves while a link is checked. No view takes part, so only the model can end the check.
    @MainActor private func expectForgottenLink(
      in model: InboxModel, of gmail: Gmail,
      by leaving: @escaping @MainActor @Sendable () async -> Void
    ) async throws {
      try await waitUntil { model.snapshot != nil }
      model.select(try #require(model.snapshot?.rows.first).id)
      try await waitUntil { model.body?.rich != nil }
      let message = try #require(model.open)
      message.links.patience = .waitLimit
      model.approach(message, to: .visible)
      let rich = try #require(message.body?.rich)
      let opened = Mutex(0)
      let left = Mutex(false)
      let open = OpenURLAction { _ in
        opened.withLock { $0 += 1 }
        return .handled
      }
      message.links.proceed(to: 0, in: rich, with: open)
      await message.links.choosing?.value
      #expect(opened.withLock { $0 } == 1)

      await gmail.duringLocalReads {
        let first = left.withLock { left in
          defer { left = true }
          return !left
        }
        if first { await leaving() }
      }
      message.links.proceed(to: 0, in: rich, with: open)
      await message.links.choosing?.value
      #expect(left.withLock { $0 })
      #expect(opened.withLock { $0 } == 1)
      await gmail.duringLocalReads(nil)
    }

    // The answer to an invitation is saved without the worker's own commit.
    @Test(.hangLimit) @MainActor func anAnsweredInvitationLeavesTheThreadsLinksWorking()
      async throws
    {
      let gmail = Gmail(count: 3)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "3", text: nil, html: "<a href='https://shop.example/'>Shop</a>",
          excluded: nil, images: nil, attachments: [], headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "3", protectedIDs: [],
          revision: gmail.read().revision)
      }
      defer { observing.cancel() }
      let message = model.thread[0]
      model.approach(message, to: .visible)
      try await waitUntil { message.presentation != nil && model.open?.presentation != nil }
      let rich = try #require(message.body?.rich)
      let answer = try JSONDecoder().decode(
        InvitationRecord.self,
        from: Data(
          #"{"uid":"u","sequence":0,"choice":"accepted","kind":"unknown","boundary":"b"}"#.utf8))
      try await model.open?.presentation?.saveResponse(answer, replacing: nil, revision: answer)
      let link = await message.links.inspect(0, in: rich)
      #expect(link?.destination == "https://shop.example/")
    }

    // Sending an answer saves it twice. The second time overtakes the message that follows the first.
    @Test(.hangLimit) @MainActor func aLinkWaitsWhileItsMessageIsOvertakenAgain() async throws {
      let gmail = Gmail(count: 3)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "3", text: nil, html: "<a href='https://shop.example/'>Shop</a>",
          excluded: nil, images: nil, attachments: [], headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "3", protectedIDs: [],
          revision: gmail.read().revision)
      }
      defer { observing.cancel() }
      let message = model.thread[0]
      model.approach(message, to: .visible)
      try await waitUntil { message.presentation != nil && model.open?.presentation != nil }
      let rich = try #require(message.body?.rich)
      let opened = try #require(model.open?.presentation)
      let revision = message.row.readerRevision
      let answer = try JSONDecoder().decode(
        InvitationRecord.self,
        from: Data(
          #"{"uid":"u","sequence":0,"choice":"accepted","kind":"unknown","boundary":"b"}"#.utf8))
      let choice = Mutex<Task<LinkInspection?, Never>?>(nil)
      await gmail.beforeCommitReply {
        choice.withLock {
          $0 = Task { @MainActor in await message.links.inspect(0, in: rich) }
        }
        try? await waitUntil { await !worker.awaitingCommit.isEmpty }
      }
      let confirmed = Mutex(false)
      await gmail.beforeRead {
        guard await MainActor.run(body: { message.row.readerRevision != revision }),
          confirmed.withLock({ done in
            defer { done = true }
            return !done
          })
        else { return }
        try? await opened.saveResponse(answer.confirmed(1), replacing: answer, revision: answer)
      }
      try await opened.saveResponse(answer, replacing: nil, revision: answer)
      let link = await choice.withLock { $0 }?.value
      await gmail.beforeRead(nil)
      #expect(confirmed.withLock { $0 })
      #expect(link?.destination == "https://shop.example/")
    }

    @Test(.hangLimit) @MainActor func aLinkIsForgottenWhenItsMessageCannotFollow() async throws {
      let gmail = Gmail(count: 3)
      let (model, worker, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "3", text: nil, html: "<a href='https://shop.example/'>Shop</a>",
          excluded: nil, images: nil, attachments: [], headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "3", protectedIDs: [],
          revision: gmail.read().revision)
      }
      defer { observing.cancel() }
      let message = model.thread[0]
      model.approach(message, to: .visible)
      try await waitUntil { message.readings == 1 }
      let rich = try #require(message.body?.rich)

      // The message can leave the screen and come back while the link is checked.
      let view = WKWebView()
      let images = RemoteImageHost()
      images.attach(to: view)
      defer { images.stop() }
      let opened = Mutex(0)
      let open = OpenURLAction { _ in
        opened.withLock { $0 += 1 }
        return .handled
      }
      message.links.choose(0, in: rich, displaying: images, with: open)
      await message.links.choosing?.value
      #expect(opened.withLock { $0 } == 1)
      for distance in [ThreadMessage.Distance.near, .away] {
        await gmail.beforeRead {
          await MainActor.run {
            model.approach(message, to: distance)
            model.approach(message, to: .visible)
          }
        }
        message.links.choose(0, in: rich, displaying: images, with: open)
        await message.links.choosing?.value
        #expect(opened.withLock { $0 } == 1)
        // Copy Link and Proceed check the link again too.
        #expect(await message.links.inspect(0, in: rich) == nil)
      }

      // It can also leave before the check has started.
      await gmail.beforeRead(nil)
      let checking = Task { await message.links.inspect(0, in: rich) }
      Task { message.links.clear() }
      #expect(await checking.value == nil)

      // Drafts can take the reader's place, and give it back.
      let covered = NSHostingView(rootView: AnyView(linked(message)))
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = covered
      window.orderFrontRegardless()
      defer { window.close() }
      covered.layoutSubtreeIfNeeded()
      await gmail.beforeRead {
        await MainActor.run {
          covered.rootView = AnyView(Text(verbatim: "Drafts"))
          covered.layoutSubtreeIfNeeded()
          covered.rootView = AnyView(linked(message))
          covered.layoutSubtreeIfNeeded()
        }
      }
      #expect(await message.links.inspect(0, in: rich) == nil)

      // It can also stay away.
      await gmail.beforeRead { await MainActor.run { model.approach(message, to: .away) } }
      #expect(await message.links.inspect(0, in: rich) == nil)
      #expect(!message.near && message.presentation != nil)
      await gmail.beforeRead(nil)

      // Away from the screen the message keeps its old reader, and follows no change.
      let row = message.row.readerRevision
      await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
      try await worker.refresh()
      try await waitUntil { message.row.readerRevision != row }
      #expect(await message.links.inspect(0, in: rich) == nil)
      #expect(message.readings == 1 && message.presentation != nil)
      model.approach(message, to: .visible)
      try await waitUntil { message.readings > 1 }

      // Its next reads of the mailbox fail, once the list has followed the change. They keep failing,
      // so that no later try lets the message follow after all.
      let following = Mutex(false)
      withObservationTracking {
        _ = message.row
      } onChange: {
        following.withLock { $0 = true }
      }
      // A link chosen while the message still tries is given up as well.
      let choice = Mutex<Task<LinkInspection?, Never>?>(nil)
      await gmail.beforeRead { [weak gmail] in
        guard let gmail, following.withLock({ $0 }) else { return }
        let reads = await gmail.mailboxReads
        await gmail.failReads(true)
        let first = choice.withLock {
          guard $0 == nil else { return false }
          $0 = Task { @MainActor in await message.links.inspect(0, in: rich) }
          return true
        }
        if first { try? await waitUntil { await gmail.mailboxReads > reads } }
      }
      await gmail.change(["5"], to: ["INBOX"], event: "messagesAdded")
      // Its own last read can fail too.
      try? await worker.refresh()
      try await waitUntil { choice.withLock { $0 != nil } }
      // The message goes stale, or leaves with its list when the list's read fails first.
      #expect(await choice.withLock { $0 }?.value == nil)
      #expect(message.lapses > 0 || message.presentation == nil)
      #expect(await message.links.inspect(0, in: rich) == nil)
    }

    @Test(.hangLimit) @MainActor func theBackendLearnsOfNoLink() async throws {
      // Removing the device closes every window of its account, so no other test may share it.
      let gmail = Gmail(count: 3, account: UUID().uuidString)
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "3", text: nil, html: "<a href='https://shop.example/'>Shop</a>",
          excluded: nil, images: nil, attachments: [], headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "3", protectedIDs: [],
          revision: gmail.read().revision)
      }
      defer { observing.cancel() }
      let message = model.thread[0]
      model.approach(message, to: .visible)
      try await waitUntil { message.readings == 1 }
      try await waitUntil { await !model.expectsReading(message) }
      let rich = try #require(message.body?.rich)
      let view = WKWebView()
      let images = RemoteImageHost()
      images.attach(to: view)
      defer { images.stop() }
      let opened = Mutex(0)

      let (checks, reads) = await (gmail.deviceChecks, gmail.mailboxReads)
      message.links.point(at: 0, in: rich)
      try await waitUntil { message.links.pointed == "https://shop.example/" }
      message.links.choose(
        0, in: rich, displaying: images,
        with: OpenURLAction { _ in
          opened.withLock { $0 += 1 }
          return .handled
        })
      await message.links.choosing?.value
      #expect(opened.withLock { $0 } == 1)
      #expect(await !model.expectsReading(message))
      #expect(await gmail.mailboxReads > reads)
      #expect(await gmail.deviceChecks == checks)

      // A lock refuses the link. Only what this device already knows also closes the window, since
      // withdrawing locked mail would read the mailbox again.
      let lost = Mutex([MailboxFailure]())
      await message.presentation?.share(
        SharedImageBudget(), RemoteImageAllowance(), returned: {},
        lost: { failure in lost.withLock { $0.append(failure) } })
      await gmail.lock(true)
      #expect(await message.links.inspect(0, in: rich) == nil)
      #expect(lost.withLock(\.self).isEmpty)
      await gmail.lock(false)
      await gmail.removeDevice()
      #expect(await message.links.inspect(0, in: rich) == nil)
      #expect(lost.withLock(\.self) == [.deviceRevoked])
      #expect(await gmail.deviceChecks == checks)
    }

    // The text without the description can need a warning, or no longer need one. A capital after
    // the dot is wording beside other words, but an address on its own.
    @Test(
      .hangLimit, arguments: [("Visit ", "Bank.Example", true), ("&#x202E;Visit ", "Shop", false)])
    @MainActor func anImageThatLoadsWhileItsLinkIsCheckedChangesTheText(
      description: String, label: String, warns: Bool
    ) async throws {
      let gmail = Gmail(count: 3)
      let html = """
        <a href='https://other.example'>\
        <img src='https://images.example/photo' alt='\(description)'>\(label)</a>
        """
      let (model, _, observing) = try await reader(
        of: gmail, opening: "2", transfer: ImageServer(image: Data())
      ) {
        let body = CachedBody(
          version: 2, id: "3", text: nil, html: html, excluded: nil, images: nil, attachments: [],
          headers: ActionHeaders([:]))
        try await gmail.cache(
          String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "3", protectedIDs: [],
          revision: gmail.read().revision)
      }
      defer { observing.cancel() }
      let message = model.thread[0]
      model.approach(message, to: .visible)
      try await waitUntil { message.readings == 1 }
      let rich = try #require(message.body?.rich)
      let view = WKWebView()
      let images = RemoteImageHost()
      images.attach(to: view)
      defer { images.stop() }
      let opened = Mutex(0)
      let open = OpenURLAction { _ in
        opened.withLock { $0 += 1 }
        return .handled
      }
      message.links.choose(0, in: rich, displaying: images, with: open)
      await message.links.choosing?.value
      #expect(message.links.link?.inspection.warnings == (warns ? nil : [.direction]))
      #expect(opened.withLock { $0 } == (warns ? 1 : 0))
      message.links.asks = false

      // The page records an image like this once it takes its description's place.
      await gmail.beforeRead {
        await Task { @MainActor in
          _ = try? await view.callAsyncJavaScript(
            "globalThis.remoteImages = new Map([[{ dataset: { remote: 0 } }, null]])",
            contentWorld: .defaultClient)
        }.value
      }
      message.links.choose(0, in: rich, displaying: images, with: open)
      await message.links.choosing?.value
      #expect(message.links.link?.inspection.warnings == (warns ? [.text] : nil))
      #expect(opened.withLock { $0 } == 1)
    }

    // The mailbox goes offline and comes back without a change, so nothing reads the message again.
    @Test(.hangLimit) @MainActor func aLinkIsForgottenWhileItsMailboxIsOffline() async throws {
      let server = IMAPFixture(account: UUID().uuidString)
      let html = "<a href='https://shop.example/'>Shop</a>"
      let source = ICloudSource(
        server, bytes: Data("Content-Type: text/html\r\n\r\n\(html)".utf8))
      let worker = MailboxWorker(mailbox: source, profile: "personal")
      try await worker.refresh()
      let model = InboxModel(workers: [worker])
      model.transfer = { ImageServer(image: Data()) }
      let observing = Task { await model.observe(profile: "personal", query: "status") }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.isEmpty == false }
      model.select(try #require(model.snapshot?.rows.first).id)
      let message = model.thread[0]
      model.approach(message, to: .visible)
      message.links.patience = .waitLimit
      try await waitUntil { message.presentation != nil }
      let rich = try #require(message.body?.rich)
      #expect(await message.links.inspect(0, in: rich) != nil)

      await server.useCache(true)
      #expect(await message.links.inspect(0, in: rich) == nil)
      await server.useCache(false)
      #expect(await message.links.inspect(0, in: rich)?.destination == "https://shop.example/")
    }

    // A published snapshot makes an open search ask the backend, so a link that finds its mailbox
    // offline must not publish one.
    @Test(.hangLimit) func aLinkOfAnOfflineMailboxPublishesNothing() async throws {
      let server = IMAPFixture(account: UUID().uuidString)
      let source = ICloudSource(
        server,
        bytes: Data("Content-Type: text/html\r\n\r\n<a href='https://shop.example/'>Shop</a>".utf8))
      let worker = MailboxWorker(mailbox: source, profile: "personal")
      try await worker.refresh()
      let window = try SearchCoordinator(
        account: server.scope.account, profile: "personal", workers: [worker])
      let row = try #require(try await window.project(.inboxes, query: "status").rows.first)
      let reader = try await window.presentation(
        row.id, refreshing: nil, actions: false, transfer: { ImageServer(image: Data()) })
      let inbox = try await worker.open(profile: "personal")
      var snapshots = inbox.snapshots.makeAsyncIterator()
      _ = await snapshots.next()
      let checks = await source.backendChecks

      await server.useCache(true)
      await #expect(throws: MailboxFailure.invalidated) { try await reader.inspectLink(at: 0) }
      #expect(await !window.follows(row))
      await server.useCache(false)
      #expect(try await reader.inspectLink(at: 0).destination == "https://shop.example/")
      #expect(await source.backendChecks == checks)
      await worker.close(inbox)
      #expect(await snapshots.next() == nil)
      await window.close()
    }

    @MainActor private func linked(_ message: ThreadMessage) -> some View {
      Color.clear.modifier(LinkDetails(choice: message.links, catalog: .init()))
    }

    // A message gives up its reader away from the screen, but not what its opening transferred.
    @Test(.hangLimit) @MainActor func scrollingBackTransfersNoImageAgain() async throws {
      let gmail = Gmail(count: 2)
      let server = ImageServer(image: try largeImage(side: 8))
      let (model, _, observing) = try await reader(of: gmail, opening: "2", transfer: server) {
        try await save("1", images: 0, remote: 21, of: Data(), in: gmail)
        try await save("2", images: 0, of: Data(), in: gmail)
      }
      defer { observing.cancel() }
      let message = model.thread[1]
      func open() async throws -> MessageReader {
        model.approach(message, to: .near)
        try await waitUntil { message.presentation != nil }
        let reader = try #require(message.presentation)
        await reader.configure(device: .always)
        await reader.visibleImages(Set(0...20))
        return reader
      }
      let first = try await open()
      for index in 0..<20 { #expect(try await first.remoteImage(at: index) != nil) }
      model.loadImages(for: first)
      model.approach(message, to: .away)
      #expect(message.presentation == nil)
      let second = try await open()
      #expect(second !== first)
      #expect(try await second.remoteImage(at: 0) != nil)
      #expect(try await second.remoteImage(at: 20) == nil)
      #expect(await server.requests == 20)
    }

    // The header of the first message changes its height once a newer message comes first.
    @Test(.hangLimit) @MainActor func aNewReplyLeavesTheOpenBodyInPlace() async throws {
      let gmail = Gmail(count: 3)
      let (model, worker, observing) = try await reader(of: gmail, opening: "3")
      defer { observing.cancel() }
      let probes = Probes()
      let window = try show(model, in: probes)
      defer { window.close() }
      func probe(_ id: String) -> ProbeDocument.View? {
        probes.views.last { $0.name.contains("Body \(id).") && $0.window != nil }
      }
      func top(_ id: String) -> CGFloat? { probe(id).map { $0.convert($0.bounds, to: nil).maxY } }
      try await waitUntil { probe("3")?.frame.height == 700 && probe("2") != nil }
      let before = try #require(top("3"))

      // Message Zoom changes the open message alone.
      model.messageZoom = MessageZoom(150)
      try await waitUntil { probe("3")?.scale == 1.5 }
      #expect(probe("2")?.scale != 1.5)

      await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
      try await gmail.cache(
        Self.body("4"), id: "4", protectedIDs: [], revision: gmail.read().revision)
      try await worker.refresh()
      try await waitUntil { model.thread.count == 4 && probe("4")?.frame.height == 700 }
      try await waitUntil { top("3").map { abs($0 - before) < 1 } == true }

      // The message in place can leave. The one below it then stays where it is.
      let thread = model.thread, ids = thread.map(\.id)
      try await waitUntil { thread.prefix(3).allSatisfy { $0.body != nil } }
      let place = ReadingPlace()
      for (index, id) in ids.enumerated() { place.moved(id, to: body(at: index)) }
      place.scrolling = true
      place.follow(thread[...])
      place.scrolled(to: CGRect(x: 0, y: 1000, width: 0, height: 500))
      #expect(place.anchor == ids[1])
      place.follow([thread[0], thread[2], thread[3]])
      #expect(place.anchor == ids[2])
      place.follow([thread[0], thread[2]])
      place.follow([thread[0]])
      #expect(place.anchor == ids[0])
    }

    @MainActor private func scrollView(in view: NSView?) -> NSScrollView? {
      view as? NSScrollView ?? view?.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    @MainActor private func scrollTo(
      _ y: CGFloat, in scroll: NSScrollView, of message: ThreadMessage
    ) async throws {
      // The reader hears of it with its next layout, which can first put back the place it held.
      // Plain text has no viewport.
      try await waitUntil {
        scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        await Task.yield()
        let scrolled =
          message.body?.rich == nil
          ? message.textCrossesTop : message.viewport.visible.lowerBound > 0
        return scrolled == (y > 0)
      }
    }

    @MainActor private func show(
      _ model: InboxModel, in probes: Probes, compact: Bool = false
    ) throws -> NSWindow {
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: Reader(
          render: { rich, _ in ProbeDocument(name: rich.document, probes: probes) }, model: model,
          connections: [], message: try #require(model.selected?.message),
          open: try #require(model.open),
          compact: compact, narrow: false, catalog: .init()))
      window.orderFrontRegardless()
      return window
    }

    private func largeImage(side: Int = 4096, noise: Bool = false) throws -> Data {
      let context = try #require(
        CGContext(
          data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
      if noise, let pixels = context.data {
        arc4random_buf(pixels, context.bytesPerRow * side)
      }
      let image = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
      return try #require(image.representation(using: .png, properties: [:]))
    }

    /// Another app on this device can save a newer copy. Saved text is not downloaded again.
    private func replace(
      _ id: String, html: String, files: [ReceivedAttachment] = [], in gmail: Gmail
    ) async throws {
      let body = CachedBody(
        version: 2, id: id, text: nil, html: html, excluded: nil, images: nil, attachments: files,
        headers: ActionHeaders([:]))
      try await gmail.cache(
        String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: id, protectedIDs: [],
        revision: gmail.read().revision)
    }

    private func save(
      _ id: String, images: Int, remote: Int = 0, listed: Bool = true, of png: Data,
      in gmail: Gmail
    ) async throws {
      let names = (0..<images).map { "image\($0)" }
      let sources =
        names.map { "<img src='cid:\($0)' alt='\($0)'>" }
        + (0..<remote).map { "<img src='https://images.example/\($0)' alt='remote'>" }
      let body = CachedBody(
        version: 2, id: id, text: nil, html: "<p>Lisbon</p>" + sources.joined(), excluded: nil,
        images: .init(
          admitted: names.map {
            .init(
              contentId: $0, mimeType: "image/png", data: png.base64EncodedString(), width: 4096,
              height: 4096)
          }), attachments: listed ? [] : nil, headers: ActionHeaders([:]))
      try await gmail.cache(
        String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: id, protectedIDs: [],
        revision: gmail.read().revision)
    }

    private static func body(_ id: String) throws -> String {
      let body = CachedBody(
        version: 2, id: id, text: nil, html: "<p>Body \(id).</p>", excluded: nil, images: nil,
        attachments: [])
      return String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
    }

    /// Opens a message of a Thread that holds every message of the mailbox.
    @MainActor private func reader(
      of gmail: Gmail, opening id: String, transfer: ImageServer? = nil,
      settings: RemoteContentSettings? = nil,
      prepare: (() async throws -> Void)? = nil
    ) async throws -> (InboxModel, MailboxWorker, Task<Void, Never>) {
      await gmail.groupThreads()
      let worker = await gmail.worker()
      try await worker.refresh()
      if let prepare {
        try await prepare()
      } else {
        for id in ["1", "2", "3"] {
          try await gmail.cache(
            Self.body(id), id: id, protectedIDs: [], revision: gmail.read().revision)
        }
      }
      let count = try await worker.read().1.messages.count
      let model = InboxModel(
        workers: [worker],
        remoteContent: try settings
          ?? RemoteContentSettings(
            defaults: #require(UserDefaults(suiteName: UUID().uuidString))))
      if let transfer { model.transfer = { transfer } }
      let observing = Task { await model.observe(profile: "personal") }
      try await waitUntil { model.snapshot != nil }
      model.select(try #require(model.snapshot?.rows.first { $0.message.id == id }).id)
      try await waitUntil { model.thread.count == count }
      for message in model.thread { message.links.patience = .waitLimit }
      return (model, worker, observing)
    }
  }

  private actor ImageServer: RemoteImages {
    let image: Data
    private(set) var requests = 0
    private let gate: Gate?
    init(image: Data, gate: Gate? = nil) {
      self.image = image
      self.gate = gate
    }
    func image(_ url: URL) async -> Data? {
      requests += 1
      try? await gate?.hold()
      return image
    }
  }

  /// Answers nothing until told to, or until the request is cancelled.
  private actor SlowServer: RemoteImages {
    private(set) var requests = 0, active = 0
    private var answers = false
    func image(_ url: URL) async -> Data? {
      requests += 1
      active += 1
      while !answers, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
      active -= 1
      return nil
    }
    func answer() { answers = true }
  }

  @MainActor private final class Probes { var views = [ProbeDocument.View]() }

  /// Stands in for a message's web view, 700pt tall.
  private struct ProbeDocument: NSViewRepresentable {
    final class View: NSView {
      var name = ""
      var scale: CGFloat = 1
    }
    let name: String
    let probes: Probes
    @Environment(\.documentViewport) private var viewport
    @Environment(\.receivedMessageScale) private var scale

    func makeNSView(context: Context) -> View {
      let view = View()
      view.name = name
      probes.views.append(view)
      Task { [viewport] in viewport?.resize(to: 700, moving: 0) }
      return view
    }
    func updateNSView(_ view: View, context: Context) { view.scale = scale }
  }
#endif
