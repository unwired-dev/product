import Foundation
import MailDomain
import SwiftUI
import Testing

@testable import MailEngine
@testable import MailPresentation

#if os(macOS)
  import AppKit

  // Every edit of a search observes the mailbox again. The window's latest Undo outlasts it.
  @MainActor @Suite(.hangLimit) struct SearchUndoTests {
    private let gmail = Gmail(count: 1)

    /// Message 2 matches "lena" on this device and message 1 doesn't. Gmail finds nothing more.
    /// Every body here says "Invoice", so that word would also match message 1 once it is read.
    private func mailbox() async throws -> InboxConnection {
      await gmail.deliver("2", from: "Lena <lena@example.org>", subject: "Your invoice")
      await gmail.find([])
      let worker = await gmail.worker()
      try await worker.refresh()
      return InboxConnection(address: "home@example.org", worker: worker) {}
    }

    private func open(_ home: InboxConnection) throws -> MacInbox {
      try #require(MacInbox(profile: "personal", connections: [home]))
    }

    private func ids(_ inbox: MacInbox) -> [String]? {
      inbox.model.snapshot?.rows.map(\.message.id)
    }

    /// Archives a message and waits until Gmail has it. Opening it first would save its body at any
    /// time, and the mailbox refuses the next command on a list from before that.
    private func archive(_ id: String, in inbox: MacInbox) async throws {
      try await waitUntil { inbox.model.snapshot != nil }
      let row = try #require(inbox.model.snapshot?.rows.first { $0.message.id == id })
      inbox.model.change(.archive, row.id)
      try await waitUntil { inbox.allows(.undo) }
      #expect(await !gmail.state(id).contains("INBOX"))
    }

    /// Observes as the window does, which restarts whenever the search replaces the list.
    @MainActor private final class Watch {
      private let inbox: MacInbox
      private var task: Task<Void, Never>?

      init(_ inbox: MacInbox) {
        self.inbox = inbox
        restart()
      }

      func search(_ text: String) async throws {
        inbox.search(text)
        restart()
        try await waitUntil { self.inbox.model.loadedQuery == text || self.inbox.model.unavailable }
      }

      func stop() async {
        task?.cancel()
        await task?.value
      }

      private func restart() {
        task?.cancel()
        task = Task { [inbox] in await inbox.observe() }
      }

      deinit { task?.cancel() }
    }

    @Test(
      arguments: [["lena"], ["le", "lena"], ["lena", ""]], ["1", "2"])
    func undoRestoresTheMessageAfterASearch(edits: [String], id: String) async throws {
      let home = try await mailbox()
      let inbox = try open(home), other = try open(home)
      let watch = Watch(inbox), second = Watch(other)
      try await archive(id, in: inbox)
      for text in edits {
        try await watch.search(text)
        #expect(inbox.allows(.undo) && inbox.showsToast && inbox.model.lastChange == .archive)
        try await second.search(text)
        #expect(!other.allows(.undo) && !other.showsToast)
      }
      inbox.run(.undo)
      try await waitUntil { await gmail.state(id).contains("INBOX") && !inbox.model.saving }
      #expect(!inbox.allows(.undo) && !inbox.model.actionFailed)
      // The restored message is listed only where it matches.
      #expect(ids(inbox) == (edits.last == "" ? ["2", "1"] : ["2"]))
      #expect(await gmail.effects == 2)
    }

    @Test func theToastsButtonUndoesAfterASearch() async throws {
      let inbox = try open(try await mailbox())
      let watch = Watch(inbox)
      try await archive("2", in: inbox)
      let content = NSHostingView(rootView: Toast(inbox: inbox).frame(width: 340))
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: content.fittingSize), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView = content
      window.orderFront(nil)
      func picture() throws -> Data? {
        content.layoutSubtreeIfNeeded()
        let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: image)
        return image.tiffRepresentation
      }
      // Only the button takes a click.
      func click(while offered: () -> Bool) throws {
        for x in stride(from: 4, to: content.bounds.width, by: 12) where offered() {
          for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(
              try #require(
                NSEvent.mouseEvent(
                  with: type, location: NSPoint(x: x, y: content.bounds.midY), modifierFlags: [],
                  timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                  pressure: 1)))
          }
        }
      }
      // The toast stays while the edited search opens, and Undo waits for it.
      let offered = try picture()
      inbox.search("lena")
      #expect(inbox.showsToast && !inbox.allows(.undo))
      try await waitUntil { try picture() != offered }
      try click { true }
      try await watch.search("lena ")
      #expect(inbox.allows(.undo))
      try await waitUntil { try picture() == offered }
      #expect(await gmail.effects == 1)
      try click { inbox.allows(.undo) }
      try await waitUntil { await gmail.state("2").contains("INBOX") }
      try await waitUntil { ids(inbox) == ["2"] && !inbox.showsToast }
    }

    // The provider can take longer than the person who already searches.
    @Test func aSearchDuringTheArchiveKeepsItsUndo() async throws {
      let inbox = try open(try await mailbox())
      let watch = Watch(inbox)
      try await waitUntil { inbox.model.snapshot != nil }
      let write = Gate()
      defer { write.open() }
      await gmail.duringWrite { try? await write.hold() }
      inbox.model.select(inbox.model.snapshot?.rows.first?.id)
      inbox.model.change(.trash, try #require(inbox.selectedID))
      await write.entered()
      #expect(!inbox.allows(.undo))
      try await watch.search("lena")
      #expect(inbox.allows(.undo) && inbox.model.lastChange == .trash)
      write.open()
      try await waitUntil { await gmail.state("2").contains("TRASH") }
      inbox.run(.undo)
      try await waitUntil { await gmail.state("2").contains("INBOX") }
      #expect(await !gmail.state("2").contains("TRASH"))
    }

    // SwiftUI follows the inbox to a new search only from inside a view.
    private struct Toast: View {
      let inbox: MacInbox
      var body: some View { inbox.changeToast(colors: MailColors(scheme: .light)) }
    }

    private func holdNextSave() async -> Gate {
      let gate = Gate()
      await gmail.duringCommit { try? await gate.hold() }
      return gate
    }

    // The list that asked for the Undo is gone, and the new one only reads saved mail.
    @Test func aSearchDuringTheUndoStillSendsIt() async throws {
      let inbox = try open(try await mailbox())
      let watch = Watch(inbox)
      try await archive("2", in: inbox)
      try await watch.search("lena")
      let save = await holdNextSave()
      defer { save.open() }
      inbox.run(.undo)
      await save.entered()
      try await watch.search("")
      save.open()
      try await waitUntil { await gmail.state("2").contains("INBOX") }
      try await waitUntil { ids(inbox) == ["2", "1"] && !inbox.showsToast }
    }

    // Gmail refuses the restore once, after its list is gone. Sending it again would hide that.
    @Test func aSearchWhileUndoIsSentStillReportsItsFailure() async throws {
      let inbox = try open(try await mailbox())
      let watch = Watch(inbox)
      try await archive("2", in: inbox)
      let write = Gate()
      defer { write.open() }
      await gmail.duringWrite { try? await write.hold() }
      inbox.run(.undo)
      await write.entered()
      try await watch.search("lena")
      await gmail.failWrites(1)
      write.open()
      try await waitUntil { inbox.model.actionFailed && !inbox.model.saving }
      #expect(await !gmail.state("2").contains("INBOX"))
    }

    // An automatic read holds the Undo back until the list that asked for it is gone.
    @Test(arguments: [false, true])
    func aSearchWhileUndoWaitsStillUndoes(failing: Bool) async throws {
      let worker = try await mailbox().worker
      let inbox = try open(
        InboxConnection(address: "home@example.org", worker: worker, readOnOpen: .immediately) {})
      let watch = Watch(inbox)
      try await archive("1", in: inbox)
      let write = Gate()
      defer { write.open() }
      await gmail.duringWrite { [gmail] in
        try? await write.hold()
        if failing { await gmail.duringWrite { await gmail.failWrites(1) } }
      }
      inbox.model.select(inbox.model.snapshot?.rows.first?.id)
      await write.entered()
      inbox.run(.undo)
      #expect(inbox.model.saving)
      try await watch.search("lena")
      write.open()
      if failing {
        // The notice is true: nothing has sent the restore again.
        try await waitUntil { inbox.model.actionFailed }
        #expect(await !gmail.state("1").contains("INBOX"))
        return
      }
      try await waitUntil { await gmail.state("1").contains("INBOX") && !inbox.model.saving }
      #expect(!inbox.model.actionFailed)
      #expect(!inbox.showsToast)
      #expect(ids(inbox) == ["2"])
    }

    // The save fails, so nothing updates the new list to start the read.
    @Test func aFailedUndoLetsTheNewListMarkItsMessageRead() async throws {
      let worker = try await mailbox().worker
      let inbox = try open(
        InboxConnection(address: "home@example.org", worker: worker, readOnOpen: .immediately) {})
      let watch = Watch(inbox)
      try await archive("1", in: inbox)
      try await watch.search("lena")
      let save = await holdNextSave()
      defer { save.open() }
      inbox.run(.undo)
      await save.entered()
      try await watch.search("")
      inbox.model.select(inbox.model.snapshot?.rows.first?.id)
      try await waitUntil { inbox.model.body != nil }
      // Lets the read become due, so that it waits for the Undo.
      try await Task.sleep(for: .milliseconds(100))
      #expect(await gmail.state("2").contains("UNREAD"))
      await gmail.failCommit()
      save.open()
      try await waitUntil { await !gmail.state("2").contains("UNREAD") }
      #expect(inbox.model.actionFailed)
    }

    @Test func undoWaitsForItsCheckWhenASearchOpens() async throws {
      let inbox = try open(try await mailbox())
      let watch = Watch(inbox)
      try await archive("2", in: inbox)
      let read = Gate()
      defer { read.open() }
      await gmail.beforeRead { try? await read.hold() }
      await gmail.useCache(true)
      let search = Task { try await watch.search("lena") }
      await read.entered()
      #expect(inbox.showsToast && !inbox.allows(.undo))
      try await Task.sleep(for: .milliseconds(100))
      #expect(!inbox.allows(.undo))
      read.open()
      try await search.value
      #expect(!inbox.showsToast && !inbox.allows(.undo))
    }

    // The next letter ends the search that is still opening.
    @Test func theToastStaysWhileTypingEndsASearch() async throws {
      let inbox = try open(try await mailbox())
      let watch = Watch(inbox)
      try await archive("2", in: inbox)
      let read = Gate()
      defer { read.open() }
      await gmail.beforeRead { try? await read.hold() }
      let search = Task { try await watch.search("le") }
      defer { search.cancel() }
      await read.entered()
      let stop = Task { await watch.stop() }
      read.open()
      await stop.value
      #expect(inbox.showsToast)
      await gmail.beforeRead(nil)
      try await watch.search("lena")
      try await waitUntil { inbox.allows(.undo) }
    }

    @Test func aSlowCheckOfTheFirstArchiveKeepsTheSecondsUndo() async throws {
      let home = try await mailbox().worker
      let last = InboxModel.LastChange()
      let window = try SearchCoordinator(
        account: home.scope.account, profile: "personal", workers: [home], peers: [],
        undo: last.undo)
      func archive(_ id: String) async throws {
        let rows = try await window.project(.inboxes).rows
        try await window.select([try #require(rows.first { $0.message.id == id }).id])
        #expect(try await window.apply(.archive).hasUndo)
      }
      try await archive("1")
      let gate = Gate()
      defer { gate.open() }
      await gmail.beforeRead { [gmail] in
        await gmail.beforeRead(nil)
        try? await gate.hold()
      }
      let slow = Task { await last.check() }
      await gate.entered()
      try await archive("2")
      await last.check()
      #expect(last.undoable)
      gate.open()
      await slow.value
      #expect(last.undoable)
    }

    // Saving the first change after a second one would leave Undo with neither.
    @Test func aSearchWaitsForTheChangeBeforeIt() async throws {
      let home = try await mailbox()
      let inbox = try open(home)
      let watch = Watch(inbox)
      try await waitUntil { inbox.model.snapshot != nil }
      let first = try #require(inbox.model.snapshot?.rows.first { $0.message.id == "1" })
      let save = await holdNextSave()
      defer { save.open() }
      inbox.model.change(.archive, first.id)
      await save.entered()
      try await watch.search("lena")
      inbox.model.select(inbox.model.snapshot?.rows.first?.id)
      #expect(inbox.selectedMessage?.id == "2" && !inbox.allows(.archive) && !inbox.showsToast)
      save.open()
      try await waitUntil { inbox.allows(.undo) && inbox.allows(.archive) }
      // The mailbox refuses a command on a list from before Gmail confirmed the first change.
      try await home.worker.reconnect()
      await inbox.model.window?.settleActions(in: nil)
      inbox.run(.archive)
      try await waitUntil { await !gmail.state("2").contains("INBOX") && inbox.allows(.undo) }
      inbox.run(.undo)
      try await waitUntil { await gmail.state("2").contains("INBOX") && !inbox.model.saving }
      #expect(await !gmail.state("1").contains("INBOX"))
    }

    // Between two searches, only the Undo reads the mailbox.
    @Test func undoFindsTheRemovedDeviceForEveryWindow() async throws {
      // Removing the device closes every window of its account, so no other test may share it.
      let account = UUID().uuidString
      let provider = Gmail(count: 1, account: account)
      let home = await provider.worker()
      let away = await Gmail(count: 1, account: account).worker()
      try await home.refresh()
      try await away.refresh()
      let undo = WindowUndo()
      let window = try SearchCoordinator(
        account: home.scope.account, profile: "personal", workers: [home], peers: [], undo: undo)
      let other = try SearchCoordinator(
        account: home.scope.account, profile: "personal", workers: [away])
      _ = try await other.project(.inboxes)
      try await window.select([try #require(try await window.project(.inboxes).rows.first).id])
      #expect(try await window.apply(.archive).hasUndo)
      await window.close()
      #expect(await undo.offered())
      await provider.removeDevice()
      #expect(await !undo.offered())
      await #expect(throws: MailboxFailure.deviceRevoked) { try await other.project(.inboxes) }
    }

    @Test func anotherWindowsMoveEndsTheUndoDuringASearch() async throws {
      let home = try await mailbox()
      let inbox = try open(home), other = try open(home)
      let watch = Watch(inbox), second = Watch(other)
      try await archive("2", in: inbox)
      try await watch.search("lena")
      try await waitUntil { ids(other) == ["1"] }
      other.go(.mailbox(home.worker.scope, folder: "ARCHIVED"))
      try await second.search("lena")
      // Opening Archive also reads it, and the mailbox refuses a change from a list before that.
      await other.model.window?.settleActions(in: nil)
      let row = try #require(other.model.snapshot?.rows.first { $0.message.id == "2" })
      other.model.change(.trash, row.id)
      try await waitUntil { !inbox.allows(.undo) && !other.model.saving }
      try await watch.search("")
      #expect(!inbox.allows(.undo) && !inbox.showsToast)
      #expect(await gmail.state("2").contains("TRASH"))
    }

    @Test func undoWaitsForReadableMailAndEndsWithTheView() async throws {
      let home = try await mailbox()
      let inbox = try open(home)
      let watch = Watch(inbox)
      try await archive("2", in: inbox)
      await gmail.lock(true)
      try await watch.search("lena")
      #expect(inbox.model.unavailable && !inbox.allows(.undo) && !inbox.showsToast)
      await gmail.lock(false)
      try await watch.search("")
      #expect(inbox.allows(.undo))
      inbox.go(.mailbox(home.worker.scope, folder: nil))
      try await watch.search("lena")
      #expect(!inbox.allows(.undo) && !inbox.showsToast)
    }

    // iPhone and iPad keep one model for a mailbox's search, and replace it to search every one.
    @Test(arguments: [false, true]) func mobileUndoOutlastsASearch(everywhere: Bool) async throws {
      let home = try await mailbox()
      let away = InboxConnection(
        address: "away@example.org", worker: await Gmail(count: 1).worker()
      ) {}
      try await away.worker.refresh()
      let scene = MobileScene(
        connections: [home, away], drafts: DraftRepository(DraftFixture()), outbox: nil,
        catalog: InterfaceCatalog())
      var observing: Task<Void, Never>?
      defer { observing?.cancel() }
      func watch() async throws {
        observing?.cancel()
        observing = Task { await scene.observe() }
        try await waitUntil { scene.inbox.loadedQuery == scene.query }
      }
      try await watch()
      let row = try #require(scene.inbox.snapshot?.rows.first { $0.message.id == "2" })
      scene.inbox.change(.archive, row.id)
      try await waitUntil { scene.inbox.canUndo }
      scene.navigate(.search)
      scene.query = "lena"
      try await watch()
      #expect(scene.inbox.canUndo)
      if everywhere {
        scene.searchAll = true
        try await watch()
        #expect(scene.inbox.canUndo && scene.combined)
      }
      scene.searching = false
      try await watch()
      #expect(scene.inbox.canUndo && scene.inbox.lastChange == .archive && !scene.combined)
      scene.inbox.restore()
      try await waitUntil { scene.inbox.snapshot?.rows.count == 2 && !scene.inbox.canUndo }
      try await waitUntil { await gmail.state("2").contains("INBOX") && !scene.inbox.saving }
      #expect(await gmail.effects == 2)
      // Another mailbox starts without it.
      scene.inbox.change(.archive, row.id)
      try await waitUntil { scene.inbox.canUndo }
      scene.navigate(.list(.mailbox(away.worker.scope, folder: nil)))
      try await watch()
      #expect(!scene.inbox.canUndo)
    }

    // The mailbox's own list doesn't send another mailbox's changes.
    @Test(arguments: [false, true])
    func mobileUndoReachesAMailboxOnlyTheSearchListed(searchesMeanwhile: Bool) async throws {
      let home = try await mailbox()
      let provider = Gmail(count: 1)
      let away = InboxConnection(address: "away@example.org", worker: await provider.worker()) {}
      await provider.deliver("3", from: "Lena <lena@example.org>", subject: "Tickets")
      await provider.find([])
      try await away.worker.refresh()
      let scene = MobileScene(
        connections: [home, away], drafts: DraftRepository(DraftFixture()), outbox: nil,
        catalog: InterfaceCatalog())
      scene.navigate(.search)
      scene.query = "lena"
      scene.searchAll = true
      var observing = Task { await scene.observe() }
      defer { observing.cancel() }
      try await waitUntil { scene.inbox.snapshot?.rows.count == 2 }
      let row = try #require(scene.inbox.snapshot?.rows.first { $0.message.id == "3" })
      scene.inbox.change(.archive, row.id)
      try await waitUntil { await !provider.state("3").contains("INBOX") }
      try await waitUntil { scene.inbox.canUndo }
      // Undo needs only the mailbox it changes, not the one on screen.
      await gmail.useCache(true)
      scene.searching = false
      observing.cancel()
      observing = Task { await scene.observe() }
      try await waitUntil { scene.inbox.loadedQuery == "" && scene.inbox.canUndo }
      // The list doesn't show that mailbox, so only the window can say the restore still waits.
      let write = Gate()
      defer { write.open() }
      await provider.duringWrite { try? await write.hold() }
      await provider.failWrites(1)
      scene.inbox.restore()
      await write.entered()
      if searchesMeanwhile {
        scene.navigate(.search)
        scene.query = "lena"
        observing.cancel()
        observing = Task { await scene.observe() }
        try await waitUntil { scene.inbox.loadedQuery == "lena" }
      }
      write.open()
      try await waitUntil { scene.inbox.otherFailure }
      #expect(await !provider.state("3").contains("INBOX"))
      try await away.worker.reconnect()
      #expect(await provider.state("3").contains("INBOX"))
    }
  }
#endif
