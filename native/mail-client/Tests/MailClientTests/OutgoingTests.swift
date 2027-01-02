#if os(macOS)
  import Foundation
  import MailDomain
  import Testing

  @testable import MailEngine
  @testable import MailPresentation

  /// A Mac window's Drafts and Outbox over one synthetic account.
  @MainActor private final class Window {
    let vault = DeliveryFixture()
    private let suite = UUID().uuidString
    private var runtime: RefreshCoordinator?
    var reminders = [Draft.ID: DraftReminder]()
    var opened = [Draft](), refused = [Draft](), reasons = [any Error](),
      questions = [Outgoing.Question]()
    var confirms = true

    func outgoing() throws -> Outgoing {
      let runtime = RefreshCoordinator(
        outbox: vault.reopen(), workers: [], hold: { _ in false },
        release: {}, route: { _ in nil }, reconcile: { _ in },
        reminders: { _ in self.reminders }, notificationsAllowed: { false })
      self.runtime = runtime
      let source = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
      let catalog = InterfaceCatalog(
        directory: source, defaults: try #require(UserDefaults(suiteName: suite)))
      catalog.override = "en"
      let outgoing = Outgoing(profile: "personal", runtime: runtime, catalog: catalog) {
        self.opened.append($0)
      }
      outgoing.openRefused = {
        self.refused.append($0)
        self.reasons.append($1)
      }
      outgoing.openNextRefused = { next in
        guard let (draft, reason) = await next() else { return }
        self.refused.append(draft)
        self.reasons.append(reason)
      }
      outgoing.confirm = {
        self.questions.append($0)
        return self.confirms
      }
      return outgoing
    }

    /// A second window over the same account.
    func another(_ outgoing: Outgoing) -> Outgoing {
      Outgoing(
        profile: "personal", runtime: runtime!, catalog: outgoing.catalog, open: { _ in })
    }

    /// Sends one message into `answer` and shows the Outbox.
    func outbox(_ answer: Submission, before delivery: () -> Void = {}) async throws -> (
      Outgoing, OutboxEntry
    ) {
      vault.answer = answer
      vault.time = try await vault.admit().sendAt + 1
      delivery()
      let entry = try #require(try await vault.run())
      let outgoing = try outgoing()
      outgoing.folder = .outbox
      await outgoing.reload()
      outgoing.selection = entry.id
      return (outgoing, entry)
    }

    func close() {
      runtime?.retire()
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  @Test @MainActor func unreadableOwnerShowsAFailureUntilDraftsCanBeListed() async throws {
    let window = Window()
    defer { window.close() }
    let draft = try window.vault.draft()
    _ = try await DraftRepository(window.vault).create(draft, profile: "personal")
    let outgoing = try window.outgoing()
    outgoing.folder = .drafts
    window.vault.profileFailure = .unavailable
    await outgoing.reload()
    #expect(outgoing.failed && outgoing.drafts.isEmpty)
    window.vault.profileFailure = nil
    await outgoing.reload()
    #expect(!outgoing.failed && outgoing.drafts == [draft])
  }

  // The mail server never got the message, so the row must not say that it refused it.
  @Test @MainActor func aMessageThatSMTPCannotCarrySaysWhatToCorrect() async throws {
    let window = Window()
    defer { window.close() }
    window.vault.provider = .imap
    let refusal = Submission.response(GmailReply(status: 400, body: ""))
    let (outgoing, entry) = try await window.outbox(refusal)
    #expect(outgoing.status(entry) == "Not sent. The mail server refused this message.")
    window.vault.uncarried = ["to@example.org"]
    #expect(outgoing.status(entry).hasPrefix("An address in this message uses characters"))
    window.vault.removed = true
    #expect(outgoing.status(entry).hasPrefix("An address in this message uses characters"))
    window.vault.removed = false
    #expect(outgoing.actions(entry) == [.edit, .retry, .delete])
    await outgoing.perform(.retry, on: entry)
    #expect(window.reasons.first as? UncarriedAddress == .recipients(["to@example.org"]))
    #expect(window.refused == outgoing.drafts && outgoing.entries.isEmpty)
    window.vault.uncarried = ["from@example.org"]
    #expect(outgoing.status(entry).hasPrefix("This mailbox cannot send now."))
  }

  @Test @MainActor func aRemovedMailboxStillSaysThatItsOwnAddressWasTheProblem() async throws {
    let window = Window()
    defer { window.close() }
    window.vault.provider = .imap
    window.vault.primaryAddress = "primary@example.org"
    window.vault.verifiedAliases = ["from@example.org"]
    let (outgoing, entry) = try await window.outbox(
      .response(GmailReply(status: 400, body: "")))
    window.vault.uncarried = ["primary@example.org"]
    window.vault.removed = true
    #expect(outgoing.status(entry).hasPrefix("This mailbox cannot send now."))
    // The same account can be added again with another address.
    window.vault.primaryAddress = "new@example.org"
    window.vault.removed = false
    #expect(outgoing.status(entry).hasPrefix("This mailbox cannot send now."))
  }

  @Test @MainActor func aRemovedGmailMailboxStillSaysThatItsProviderRefusedTheMessage()
    async throws
  {
    let window = Window()
    defer { window.close() }
    let (outgoing, entry) = try await window.outbox(
      .response(GmailReply(status: 400, body: "")))
    window.vault.uncarried = ["to@example.org"]
    window.vault.removed = true
    #expect(outgoing.status(entry).contains("refused this message"))
  }

  @Test(arguments: [true, false]) @MainActor
  func tryAgainWithoutAnAnswerFromStorageOpensOnlyADraftThatItStillHas(saved: Bool) async throws {
    let window = Window()
    defer { window.close() }
    let vault = window.vault
    let (outgoing, entry) = try await window.outbox(.tooLarge)
    vault.lostWrite = saved
    vault.interrupt = { text in
      guard text.contains("\"waiting\"") else { return false }
      vault.interrupt = nil
      vault.beforeRead = { throw DraftFailure.unavailable }
      return true
    }
    await outgoing.perform(.retry, on: entry)
    #expect(window.reasons.map { $0 as? DraftFailure } == (saved ? [] : [.unavailable]))
    #expect(outgoing.entries.map(\.state) == (saved ? [.waiting] : []))
    #expect(outgoing.drafts.count == (saved ? 0 : 1))
  }

  // The mailbox can need a new sign-in or go before the first delivery, or go after the refusal.
  @Test(
    arguments: [DeliveryFailure.authorization, .mailbox, .refused], [Outgoing.Action.edit, .retry]
  ) @MainActor
  func anUnavailableMailboxDoesNotHideTheAddressToCorrect(
    problem: DeliveryFailure, action: Outgoing.Action
  ) async throws {
    let window = Window()
    defer { window.close() }
    window.vault.provider = .imap
    let (outgoing, entry) = try await window.outbox(
      .response(GmailReply(status: 400, body: ""))
    ) {
      if problem == .authorization { window.vault.access = .authorizationRequired }
      window.vault.removed = problem == .mailbox
    }
    #expect(entry.problem == problem)
    window.vault.uncarried = ["to@example.org"]
    if problem == .refused { window.vault.removed = true }
    await outgoing.perform(action, on: entry)
    #expect(window.reasons.first as? UncarriedAddress == .recipients(["to@example.org"]))
    #expect(window.refused == outgoing.drafts && outgoing.entries.isEmpty)
  }

  @Test @MainActor func editingAMessageThatSMTPCannotCarryMarksItsAddress() async throws {
    let window = Window()
    defer { window.close() }
    window.vault.provider = .imap
    let (outgoing, entry) = try await window.outbox(
      .response(GmailReply(status: 400, body: "")))
    window.vault.uncarried = ["to@example.org"]
    await outgoing.perform(.edit, on: entry)
    #expect(window.reasons.first as? UncarriedAddress == .recipients(["to@example.org"]))
    #expect(window.refused == outgoing.drafts && window.opened.isEmpty)
  }

  @Test @MainActor func quarantinedMailboxHidesOnlyItsOwnDraftsAndOutboxEntries() async throws {
    let window = Window()
    defer { window.close() }
    let vault = window.vault
    let hidden = try await vault.admit()
    var draft = try vault.draft()
    draft.connection = "other"
    let entry = try await vault.admit(draft)
    draft.id = .unique()
    _ = try await DraftRepository(vault).create(draft, profile: "personal")
    let stored = vault.document
    let outgoing = try window.outgoing()
    outgoing.folder = .outbox

    vault.quarantined = [hidden.draft.connection]
    await outgoing.reload()
    #expect(!outgoing.failed && outgoing.entries == [entry] && outgoing.drafts == [draft])

    // An unreadable owner or a replaced registration could hide any Profile's messages.
    vault.profileFailure = .unavailable
    await #expect(throws: SessionFailure.unavailable) {
      try await vault.reopen().list(profile: "personal")
    }
    vault.profileFailure = nil
    vault.isCurrent = false
    await #expect(throws: DraftFailure.stale) {
      try await vault.reopen().list(profile: "personal")
    }

    vault.isCurrent = true
    vault.quarantined = []
    await outgoing.reload()
    #expect(!outgoing.failed && outgoing.entries == [hidden, entry])
    #expect(vault.document == stored)
  }

  @Test @MainActor func recoverySpeaksTheStateAndNamesASubjectlessMessage() async throws {
    let window = Window()
    defer { window.close() }
    let worker = await Gmail(count: 1).worker()
    let mailbox = InboxConnection(address: "pat@example.org", worker: worker) {}
    let outgoing = try window.outgoing()
    let inbox = try #require(
      MacInbox(profile: "personal", connections: [mailbox], outgoing: outgoing))
    let change = BlockedChange(
      scope: worker.scope, token: UUID(), subject: "", operation: .archive,
      recovery: nil, failed: true)
    let text = inbox.recoveryText(change)
    #expect(text.retryLabel == "Retry the change to “No subject” in Gmail · pat@example.org")
    #expect(text.discardLabel == "Discard the change to “No subject” in Gmail · pat@example.org")
    #expect(text.announcement.hasPrefix("Still couldn’t archive a message\n"))
    #expect(text.announcement.contains("“No subject”"))
    #expect(
      text.announcement
        == outgoing.catalog.text(
          "inbox.recovery.announcement", values: ["title": text.title, "detail": text.detail]))
  }

  // #4492: Drafts and the Outbox stand in for the reader, so its message waits unread.
  @Test(.hangLimit, arguments: [nil, Outgoing.Folder.drafts, .outbox])
  @MainActor func coveredReaderRestartsItsWait(_ folder: Outgoing.Folder?) async throws {
    let window = Window()
    defer { window.close() }
    let gmail = Gmail(count: 2)
    let worker = await gmail.worker()
    try await worker.refresh()
    let delay = Duration.seconds(1)
    // The app comes to the front as the folder opens, so a slow body cannot outlast the delay.
    let presence = AppPresence(active: folder == nil)
    let mailbox = InboxConnection(
      address: "pat@example.org", worker: worker,
      readOnOpen: ReadOnOpen(presence: presence, delay: delay) { _ in
        .afterTwoSeconds
      }
    ) {}
    let outgoing = try window.outgoing()
    let inbox = try #require(
      MacInbox(profile: "personal", connections: [mailbox], outgoing: outgoing))
    let observing = Task { await inbox.observe() }
    defer { observing.cancel() }
    try await waitUntil { inbox.model.snapshot != nil }
    let model = inbox.model
    let id = try #require(model.snapshot?.rows.first { $0.message.id == "2" }).id
    func unread(_ message: String) -> Bool? {
      model.snapshot?.rows.first { $0.message.id == message }?.message.unread
    }
    func cover() {
      if folder == .drafts { inbox.run(.drafts) } else { outgoing.folder = folder }
    }
    var shown = ContinuousClock.now
    model.select(id)
    try await waitUntil { model.body != nil }
    if folder != nil {
      presence.update(true)
      cover()
      // The fixed sleep only shows that nothing changes.
      try await Task.sleep(for: delay * 1.5)
      #expect(unread("2") == true && model.snapshot?.pending == 0)
      #expect(await gmail.requests == 0)
      // The list behind the folder still follows its mailbox.
      model.change(.toggleRead, try #require(model.snapshot?.rows.first { $0.id != id }).id)
      try await waitUntil { !model.saving && unread("1") == false }
      try await waitUntil { await gmail.requests >= 1 }
      #expect(unread("2") == true)
      shown = .now
      inbox.run(.allInboxes)
      #expect(inbox.model === model && model.selection == id)
    }
    try await waitUntil { unread("2") == false && model.snapshot?.pending == 0 }
    #expect(ContinuousClock.now - shown >= delay)
    try await waitUntil { await !gmail.state("2").contains("UNREAD") }
    let requests = await gmail.requests
    #expect(requests == (folder == nil ? 1 : 2))
    // The same opening marks once, so Mark as Unread stands after another visit.
    model.change(.toggleRead, id)
    try await waitUntil { !model.saving && unread("2") == true }
    try await waitUntil { await gmail.requests >= requests + 1 }
    cover()
    inbox.run(.allInboxes)
    try await Task.sleep(for: delay * 1.5)
    #expect(unread("2") == true)
    #expect(await gmail.state("2").contains("UNREAD"))
    #expect(await gmail.requests == requests + 1)
  }

  // A message still loading when the folder covers it stays unread, also when the window then goes
  // to another view instead of returning to it.
  @Test(.hangLimit, arguments: [true, false])
  @MainActor func readerLoadedUnderAFolderMarksOnlyOnReturn(returns: Bool) async throws {
    let window = Window()
    defer { window.close() }
    let gmail = Gmail(count: 1)
    let worker = await gmail.worker()
    try await worker.refresh()
    let mailbox = InboxConnection(
      address: "pat@example.org", worker: worker, readOnOpen: .immediately
    ) {}
    let inbox = try #require(
      MacInbox(profile: "personal", connections: [mailbox], outgoing: try window.outgoing()))
    let observing = Task { await inbox.observe() }
    defer { observing.cancel() }
    try await waitUntil { inbox.model.snapshot != nil }
    let model = inbox.model
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    defer { release.finish() }
    await gmail.beforeReply { for await _ in gate { break } }
    model.select(try #require(model.snapshot?.rows.first).id)
    try await waitUntil { await gmail.bodyRequests > 0 }
    inbox.run(.drafts)
    release.finish()
    try await waitUntil { model.body != nil }
    // The fixed sleeps only show that nothing changes.
    try await Task.sleep(for: .milliseconds(300))
    #expect(await gmail.requests == 0)
    if returns {
      inbox.run(.allInboxes)
      try await waitUntil { await !gmail.state("1").contains("UNREAD") }
    } else {
      inbox.choose(mailbox.id)
      #expect(inbox.model !== model && !inbox.model.readerCovered)
      try await Task.sleep(for: .milliseconds(300))
      #expect(await gmail.requests == 0)
    }
  }

  @Test @MainActor func macDraftsShowOverdueRemindersBeforeUpcomingOnes() async throws {
    let window = Window()
    defer { window.close() }
    let outgoing = try window.outgoing()
    let store = DraftRepository(window.vault)
    let ids: [Draft.ID] = ["overdue-1", "tomorrow1", "plain-123"]
    for (index, id) in ids.enumerated() {
      var draft = try window.vault.draft()
      draft.id = id
      // The overdue Draft has the oldest edit.
      draft.updatedAt = Double(index + 1)
      _ = try await store.create(draft, profile: "personal")
    }
    let midnight = Calendar.current.startOfDay(for: .now)
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    var there = Calendar.current
    there.timeZone = zone
    let tomorrow = try #require(there.date(byAdding: .day, value: 1, to: .now))
    let nine = try #require(there.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow))
    window.reminders = [
      ids[0]: DraftReminder(due: midnight, zone: zone),
      ids[1]: DraftReminder(due: nine, zone: zone),
    ]
    outgoing.folder = .drafts
    await outgoing.reload()
    #expect(outgoing.groups.attention.map(\.id) == [ids[0]])
    #expect(outgoing.groups.others.map(\.id) == [ids[2], ids[1]])
    #expect(outgoing.summary == "3 Drafts · 1 needs attention")
    #expect(outgoing.notificationsOff && outgoing.nextReminder == nine)
    let clock = outgoing.catalog.clock(midnight)
    // Another time zone sets when a reminder was due, not how late it is here.
    #expect(
      try outgoing.line(#require(outgoing.reminders[ids[0]])) == "Reminder overdue · \(clock)")
    let morning = outgoing.catalog.clock(nine, zone: zone)
    #expect(
      try outgoing.line(#require(outgoing.reminders[ids[1]]))
        == "Reminder · Tomorrow, \(morning) (New York)")
  }

  @Test(arguments: [false, true]) @MainActor func macEditReturnsAnUnsentMessageToDrafts(
    uncertain: Bool
  ) async throws {
    let window = Window()
    defer { window.close() }
    let (outgoing, entry) = try await window.outbox(uncertain ? .unknown : .tooLarge)
    window.confirms = false
    if uncertain {
      await outgoing.perform(.edit, on: entry)
      #expect(outgoing.entries == [entry] && window.opened.isEmpty)
    }
    window.confirms = true
    await outgoing.perform(.edit, on: entry)
    #expect(
      window.questions.map(\.detail)
        == Array(
          repeating:
            "Gmail may already have sent this message. Edit it only if it is not in Sent in Gmail.",
          count: uncertain ? 2 : 0))
    #expect(outgoing.entries.isEmpty && outgoing.drafts.count == 1)
    #expect(window.opened == outgoing.drafts)
    #expect(window.vault.submissions.count == 1)
  }

  @Test(arguments: [false, true]) @MainActor func macTryAgainAdmitsANewAttempt(uncertain: Bool)
    async throws
  {
    let window = Window()
    defer { window.close() }
    let (outgoing, entry) = try await window.outbox(uncertain ? .unknown : .tooLarge)
    #expect(
      outgoing.status(entry)
        == (uncertain
          ? "Delivery unknown. Check Sent in Gmail before sending it again."
          : "Not sent. It is too large for Gmail."))
    window.confirms = false
    if uncertain {
      await outgoing.perform(.retry, on: entry)
      #expect(outgoing.entries == [entry])
    }
    window.confirms = true
    await outgoing.perform(.retry, on: entry)
    let question = window.questions.last
    #expect(question?.action == (uncertain ? "Send Again" : nil))
    #expect(
      question?.detail
        == (uncertain
          ? "Gmail may already have sent this message. Send it again only if it is not in Sent in Gmail."
          : nil))
    let next = try #require(outgoing.entries.first)
    #expect(outgoing.entries.count == 1 && next.state == .waiting && next != entry)
    #expect(outgoing.folder == .outbox && outgoing.selectedEntry == next)
    #expect(outgoing.drafts.isEmpty && window.opened.isEmpty && window.refused.isEmpty)
    #expect(next.sendAt == window.vault.time.rounded(.down) + 10_000)
    // The new attempt waits for its own Undo time.
    #expect(window.vault.submissions.count == 1)
  }

  @Test(arguments: [false, true]) @MainActor func macTryAgainKeepsTheDraftThatSendRefuses(
    uncertain: Bool
  ) async throws {
    let window = Window()
    defer { window.close() }
    let (outgoing, entry) = try await window.outbox(uncertain ? .unknown : .tooLarge)
    window.vault.access = .authorizationRequired
    await outgoing.perform(.retry, on: entry)
    #expect(outgoing.entries.isEmpty && outgoing.drafts.count == 1)
    #expect(window.refused == outgoing.drafts && window.opened.isEmpty)
    #expect(window.reasons.map { $0 as? DeliveryFailure } == [.authorization])
    #expect(window.vault.submissions.count == 1)
  }

  @Test @MainActor func macTryAgainNeverFollowsAnotherDevicesClaim() async throws {
    let window = Window()
    defer { window.close() }
    window.vault.claimedElsewhere = true
    let (outgoing, entry) = try await window.outbox(.tooLarge)
    #expect(entry.problem == .claimed && outgoing.actions(entry) == [.edit, .delete])
    await outgoing.perform(.retry, on: entry)
    await #expect(throws: DraftFailure.unavailable) {
      try await window.vault.reopen().retry(entry, profile: "personal")
    }
    #expect(outgoing.entries == [entry] && window.vault.submissions.isEmpty)
    window.confirms = false
    await outgoing.perform(.delete, on: entry)
    #expect(
      window.questions.map(\.detail) == [
        "Gmail may already have sent this message. Deleting it here doesn’t take it back."
      ])
  }

  @Test @MainActor func macTryAgainLeavesOtherSelectionsAndWindowsInPlace() async throws {
    let window = Window()
    defer { window.close() }
    let (outgoing, entry) = try await window.outbox(.tooLarge)
    let other = window.another(outgoing)
    other.folder = .outbox
    await other.reload()
    window.vault.primaryAddress = "primary@example.org"
    window.vault.verifiedAliases = ["from@example.org"]
    window.vault.onAliases = {
      await other.reload()
      #expect(other.entries.isEmpty && other.folder == .outbox)
      outgoing.folder = .drafts
      outgoing.selection = "another-draft"
    }
    await outgoing.perform(.retry, on: entry)
    #expect(outgoing.entries.map(\.state) == [.waiting])
    #expect(outgoing.folder == .drafts && outgoing.selection == "another-draft")
  }

  @Test(arguments: [false, true]) @MainActor func macDeleteRemovesAnUnsentMessageOnceConfirmed(
    uncertain: Bool
  ) async throws {
    let window = Window()
    defer { window.close() }
    let (outgoing, entry) = try await window.outbox(uncertain ? .unknown : .tooLarge)
    window.confirms = false
    await outgoing.perform(.delete, on: entry)
    #expect(outgoing.entries == [entry])
    window.confirms = true
    window.vault.interrupt = { _ in true }
    await outgoing.perform(.delete, on: entry)
    #expect(outgoing.entries == [entry] && outgoing.refused?.action == .delete)
    window.vault.interrupt = nil
    await outgoing.perform(.delete, on: entry)
    #expect(window.questions.count == 3 && window.questions.allSatisfy(\.destructive))
    #expect(
      window.questions.first?.title
        == (uncertain ? "Sending status unknown" : "Delete this message?"))
    #expect(outgoing.entries.isEmpty && outgoing.drafts.isEmpty && outgoing.folder == nil)
    #expect(outgoing.refused == nil && window.vault.submissions.count == 1)
  }

  @Test(arguments: [false, true]) @MainActor func macRefusedDeleteEndsWhenTheOutboxCannotBeRead(
    removed: Bool
  ) async throws {
    let window = Window()
    defer { window.close() }
    let vault = window.vault
    let (outgoing, entry) = try await window.outbox(.tooLarge)
    let revision = vault.revision
    vault.interrupt = { _ in true }
    await outgoing.perform(.delete, on: entry)
    #expect(outgoing.refused?.action == .delete && window.questions.count == 1)
    vault.interrupt = nil

    vault.profileFailure = .unavailable
    await outgoing.reload()
    #expect(outgoing.failed && outgoing.offersOutbox && outgoing.folder == .outbox)
    #expect(outgoing.refused == nil && outgoing.summary.isEmpty)
    vault.profileFailure = nil
    if removed {
      let other = window.another(outgoing)
      other.confirm = { _ in true }
      await other.reload()
      await other.perform(.delete, on: entry)
      #expect(vault.revision == revision + 1)
    }

    // The list's own Try Again reads the Outbox and never repeats the Delete.
    await outgoing.reload()
    #expect(!outgoing.failed && outgoing.refused == nil && window.questions.count == 1)
    #expect(outgoing.entries == (removed ? [] : [entry]))
    #expect(vault.revision == revision + (removed ? 1 : 0))
    await outgoing.perform(.delete, on: entry)
    #expect(window.questions.count == (removed ? 1 : 2))
    #expect(vault.revision == revision + 1 && outgoing.entries.isEmpty)
    #expect(vault.submissions.count == 1)
  }

  @Test @MainActor func macRefusalWaitsUntilTheOutboxCanBeReadAgain() async throws {
    let window = Window()
    defer { window.close() }
    let vault = window.vault
    let (outgoing, entry) = try await window.outbox(.tooLarge)
    let revision = vault.revision
    // The Outbox becomes unreadable while Delete asks.
    outgoing.confirm = {
      window.questions.append($0)
      vault.profileFailure = .unavailable
      await outgoing.reload()
      vault.profileFailure = nil
      return true
    }
    var shown = [Bool]()
    vault.interrupt = { _ in
      // The refused Delete reads the Outbox again before it can be offered.
      vault.beforeRead = {
        #expect(outgoing.failed)
        shown.append(outgoing.refused != nil)
      }
      return true
    }
    await outgoing.perform(.delete, on: entry)
    #expect(shown == [false])
    #expect(!outgoing.failed && outgoing.entries == [entry])
    #expect(outgoing.refused?.entry == entry && window.questions.count == 1)
    #expect(vault.revision == revision && vault.submissions.count == 1)
  }
#endif
