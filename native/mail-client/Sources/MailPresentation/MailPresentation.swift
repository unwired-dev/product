import Foundation
import MailDomain
import MailEngine
import Observation

/// Create one per scene. A selection never crosses a subscription boundary.
@Observable final class InboxModel {
  private let workers: [MailboxWorker]
  private let peers: [MailboxWorker]
  private let preferences: PreferenceStore?
  private(set) var window: SearchCoordinator?
  /// The view last read from the provider when it was opened.
  var opened: MailboxSelection?
  @ObservationIgnored private var opensAgain = false
  private(set) var loadedQuery: String?
  /// Stands in for the list from the first keystroke until the saved mail is read.
  private var starting: MailboxProjection?
  /// What the list draws.
  var displayed: MailboxProjection? { snapshot ?? (unavailable ? nil : starting) }
  /// The mailbox's list, with the change this device is still saving already applied.
  private(set) var snapshot: MailboxProjection? {
    didSet {
      guard selecting != nil else { return }
      let listed = listedIDs
      if listed.isEmpty { selecting = nil } else { selecting?.keep(listed) }
    }
  }
  /// Every listed message, with the mail servers' matches below the saved ones.
  private var listedIDs: [MailboxProjection.ID] {
    snapshot.map { ($0.rows + $0.online).map(\.id) } ?? []
  }
  /// The listed messages a person picks on the Mac for one change, or nil outside selecting.
  private(set) var selecting: ListSelection<MailboxProjection.ID>?
  /// Tells a change that waited whether the person has picked anything else meanwhile.
  @ObservationIgnored private(set) var picks = 0
  @ObservationIgnored private var published: MailboxProjection?
  /// The mailboxes that showed only saved mail, or needed a sign-in, in the last list.
  @ObservationIgnored private var unreachable = Set<MailboxScope>()
  @ObservationIgnored private var preview: ((MailboxProjection) -> MailboxProjection)?
  private(set) var selection: MailboxProjection.ID? {
    didSet { if selection != oldValue { messageZoom = nil } }
  }
  var messageZoom: MessageZoom?
  /// The message that Previous or Next opened last, then the other rows, nearest first, when it was
  /// last listed, until the list returns to one of them. Opening another message ends it.
  var stepped: [MailboxProjection.ID] = []
  var transfer: (@Sendable () -> any RemoteImages)?
  /// Whether opening a message also readies its responses. The Mac reads those when one starts.
  @ObservationIgnored var readiesResponses = true
  let remoteContent: RemoteContentSettings
  /// The open message, which every command acts on.
  private(set) var open: ThreadMessage?
  /// The open message's Thread, newest first. It holds the open message alone until that one's
  /// body is read, and when the saved Thread cannot be read.
  private(set) var thread = [ThreadMessage]()
  @ObservationIgnored let images = SharedImageBudget()
  @ObservationIgnored private var following: Task<Void, Never>?
  /// The link last chosen in this window. A newer choice, in any message, takes its place.
  @ObservationIgnored var choosingLink: Task<Void, Never>?
  // The mailbox revision that the Thread was last read at.
  @ObservationIgnored private var followed: Int?
  var readings: Int { open?.readings ?? 0 }
  var presentation: MessageReader? { open?.presentation }
  var body: ReaderBody? { open?.body }
  private(set) var unavailable = false
  /// Whether this device is still saving a change, also one from the last search. Every command
  /// waits for that, but not for the provider's reply.
  var saving: Bool { last.changing }
  /// Whether to say so: only once a person would notice the wait.
  var showsSaving: Bool { last.slow }
  var readerFailed: Bool { open?.failed == true }
  // The mailboxes whose failure this window reports. Nil is a failure of no one mailbox.
  private var failures = Set<MailboxScope?>()
  // A queued refusal belongs to this scene even after its query subscription closes.
  @Observable final class Notices {
    var rejected = Set<MailboxScope?>()
    /// Tells a new refusal from the one its mailbox already reports.
    private(set) var reports = 0
    /// Counts the commands that failed, also while an earlier failure still shows.
    fileprivate(set) var refusals = 0
    /// The star changes that a provider refused. An alert names them, because no list shows them.
    var refusedStars = [RefusedStar]()

    struct RefusedStar: Identifiable {
      let id = UUID()
      let starred: Bool
      let message: InboxMessage
      let scope: MailboxScope
    }

    func reject(_ scope: MailboxScope?) {
      rejected.insert(scope)
      reports += 1
    }

    /// Forgets the mailboxes that a replaced runtime no longer has.
    func keep(_ connections: [InboxConnection]) {
      let scopes = connections.flatMap(\.workers).map(\.scope)
      rejected = rejected.filter { $0.map(scopes.contains) != false }
      refusedStars.removeAll { !scopes.contains($0.scope) }
    }
  }
  var notices = Notices()

  /// One change that a person asked for. Its refusal can arrive before or after its outcome shows.
  @Observable final class Command { var refused = false }

  /// The last change and whether Undo reverses it. An edited search keeps them.
  @Observable final class LastChange {
    fileprivate(set) var action = SearchCoordinator.Action.archive
    /// How many messages a change of a selection changed, and whether any had been unread.
    fileprivate(set) var selection: (count: Int, unread: Bool)?
    fileprivate(set) var undoable = false
    /// Whether the person discarded part of it.
    fileprivate var reduced = false
    fileprivate var command: Command?
    fileprivate var confirmation: Command?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored let undo = WindowUndo()
    // The list on screen, also when an edited search replaced the model that made the change.
    @ObservationIgnored fileprivate weak var window: SearchCoordinator?

    // From the command until the mailbox has saved it. A search meanwhile must not make a second
    // change, which the first would then replace.
    fileprivate var changing = false {
      didSet {
        delay?.cancel()
        slow = false
        guard changing else { return finished?() ?? () }
        delay = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(300))
          if !Task.isCancelled { self?.slow = true }
        }
      }
    }
    fileprivate private(set) var slow = false
    @ObservationIgnored private var delay: Task<Void, Never>?
    // Set by the list on screen, which may not be the one that made the change.
    @ObservationIgnored fileprivate var finished: (() -> Void)?

    @ObservationIgnored private var checks = 0

    fileprivate func confirm(_ command: Command) {
      confirmation = command
      expiry?.cancel()
      expiry = Task { [weak self] in
        try? await Task.sleep(for: .seconds(6))
        if !Task.isCancelled { self?.confirmation = nil }
      }
    }

    /// A check that a later one overtakes can have read the mailbox before the latest change. One
    /// that the next letter of a search cancels says nothing about Undo.
    func check() async {
      checks += 1
      let check = checks
      let ready = await undo.offered(), less = await undo.reduced
      if !changing && check == checks && !Task.isCancelled { (undoable, reduced) = (ready, less) }
    }
  }
  private var last = LastChange()
  var lastChange: SearchCoordinator.Action { last.action }
  var lastSelection: (count: Int, unread: Bool)? { last.selection }
  /// Only for a model that searches the same mailbox in the same window.
  func keepUndo(of previous: InboxModel) { last = previous.last }
  /// Lets the notices outlive this model with the failures it reports.
  func keepFailures() { notices.rejected.formUnion(failures) }
  private var failed: Bool { !failures.isEmpty || !notices.rejected.isEmpty }
  var actionFailed: Bool { failed || snapshot?.needsAttention == true }
  /// A failure that neither Sync Status nor a blocked change's own notice shows.
  var otherFailure: Bool { failed || snapshot?.recoveryUnavailable == true }

  /// The mailboxes a person asked to synchronize again. They count as updating until that ends.
  private(set) var asking = Set<MailboxScope>()
  var syncStatus: MailboxProjection.SyncStatus { snapshot?.syncStatus(asking: asking) ?? .idle }

  /// Asks each mailbox at once, except those that Gmail told to wait until a time.
  /// Other mailboxes in the window stay as they are.
  func synchronize(_ connections: [InboxConnection]) async {
    let active = window
    let shown = snapshot?.coverage ?? []
    let asked = connections.filter { connection in
      connection.id.map { !asking.contains($0) } != false
        && !shown.contains { $0.scope == connection.id && $0.waitsForGmail }
    }
    // Before the attempt, which can report a new failure. One mailbox's attempt leaves the others'
    // failures reported, and a mailbox that has to wait keeps its own.
    let requested = Set(connections.map(\.id)), scopes = Set(asked.map(\.id))
    let all = shown.allSatisfy { requested.contains($0.scope) }
    acknowledgeFailure { !scopes.contains($0) && ($0 != nil || !all) }
    asking.formUnion(asked.compactMap { $0.id })
    let requests = asked.map { connection in
      Task {
        await connection.reconnect()
        if let id = connection.id { asking.remove(id) }
      }
    }
    for request in requests { await request.value }
    if let active, window === active {
      await refresh(active, Set(asked.compactMap { $0.id }), sending: false)
    }
  }

  #if os(macOS)
    private(set) var recoveryReturns = 0

    var recoverySources: [MailboxProjection.Coverage] {
      guard let snapshot else { return [] }
      return snapshot.coverage + snapshot.otherConnections
    }

    var blockedChanges: [BlockedChange] { recoverySources.flatMap(\.changes) }

    func canRecover(_ change: BlockedChange) -> Bool {
      !comparison && change.recovery == nil
        && recoverySources.contains {
          $0.scope == change.scope && !$0.cacheOnly && $0.changes.contains(change)
        }
    }

    func recover(_ change: BlockedChange, _ action: MailboxWorker.Recovery) {
      guard canRecover(change), let window else { return }
      acknowledgeFailure()
      Task {
        do {
          try await window.recover(change, action)
        } catch is MailboxWorker.RecoveryRefused {
          notices.reject(change.scope)
        } catch {
          // A failed retry publishes its own notice. A stale command may already
          // have settled in another window.
          if self.window === window && action == .discard { failures.insert(change.scope) }
        }
        if self.window === window { await window.settleActions(in: change.scope) }
      }
    }
  #endif
  /// Whether to say that mail moved or left Trash or Spam, or that its star changed. Without an
  /// Undo, the toast leaves on its own.
  var confirmsChange: Bool {
    last.confirmation?.refused == false && !last.reduced && !failed
  }
  /// Whether a provider refused part of the last change or the person discarded it. The change then
  /// did less than its toast says.
  var changeReduced: Bool { last.command?.refused == true || last.reduced }
  func actionRefused() {
    failures.insert(nil)
    notices.refusals += 1
  }

  /// What VoiceOver hears of: a first failure, or another failed command while one still shows.
  struct Failure: Equatable {
    let notices: ObjectIdentifier
    let shown: Bool
    let refusals: Int
    func isNew(since last: Self) -> Bool {
      shown && (!last.shown || (notices == last.notices && refusals != last.refusals))
    }
  }
  var failure: Failure {
    .init(notices: ObjectIdentifier(notices), shown: otherFailure, refusals: notices.refusals)
  }

  private let comparison: Bool
  var readOnly: Bool { comparison || snapshot?.cacheOnly != false }

  private let assistanceSettings: AssistanceSettings?
  // Opening an unread message reads it as its Mail Profile's Mark as Read choice says.
  private let readOnOpen: ReadOnOpen?
  var settled: MailboxProjection.ID?
  private var opening: Opening? {
    willSet { if newValue?.id != opening?.id { opening?.task?.cancel() } }
  }
  /// Whether Drafts or the Outbox stand in for the reader. An opening waits out of sight without
  /// marking, and starts its whole wait again once the reader is back.
  var readerCovered = false {
    didSet {
      guard readerCovered != oldValue else { return }
      if readerCovered {
        opening?.task?.cancel()
        opening?.due = false
        forgetLinks()
      } else {
        awaitChoice()
      }
    }
  }
  // Ends when it marks, when the message is read or when the choice is Manually. Selecting the
  // open message again keeps it, so Mark as Unread stands while the message stays open.
  private struct Opening {
    let id: MailboxProjection.ID
    var task: Task<Void, Never>?
    var due = false
    var marking = false
    var ended = false
  }
  // The message whose reader closed with a change that this device still saves. The list keeps it,
  // because a failed save opens it again unless the person opened another message meanwhile.
  private struct Leaving {
    let id: MailboxProjection.ID
    /// Whether Previous or Next had opened it, so that its return keeps the list's place too.
    var stepped: Bool
    var returns = true
  }
  private var leaving: Leaving?
  // The message whose reader closed because the list no longer has it, until another one opens.
  private var dropped: Leaving?
  // A person's change waits for the automatic read, whose commits would otherwise make it stale.
  private var reading: Task<Void, Never>?
  // Scoped to the selected message's own mailbox, so All Inboxes uses that mailbox's Profile.
  private(set) var assistance: AssistanceSession?
  private var assistanceScope: MailboxScope?

  init(
    workers: [MailboxWorker], readOnly: Bool = false,
    assistance settings: AssistanceSettings? = nil,
    preferences: PreferenceStore? = nil, remoteContent: RemoteContentSettings = .shared,
    readOnOpen: ReadOnOpen? = nil, peers: [MailboxWorker] = []
  ) {
    self.workers = workers
    self.peers = peers
    self.readOnOpen = readOnly ? nil : readOnOpen
    self.remoteContent = remoteContent
    self.preferences = preferences
    comparison = readOnly
    assistanceSettings = settings
    if workers.count == 1 { assist(in: workers.first?.scope) }
  }

  private func assist(in scope: MailboxScope?) {
    guard scope != assistanceScope else { return }
    assistance?.cancel()
    assistance = nil
    assistanceScope = scope
    guard let settings = assistanceSettings, let scope, let profile = scope.profile else { return }
    assistance = settings.session(profile: profile, mailbox: scope) { [weak self] in
      self?.body != nil && self?.selected?.id.thread.scope == scope
    }
  }

  var remoteImages: RemoteImageAccess? { open.flatMap(remoteImages) }

  func remoteImages(for message: ThreadMessage) -> RemoteImageAccess? {
    guard let reader = message.imageReader,
      message.body?.rich?.remoteImages.isEmpty == false
    else { return nil }
    let connection = message.id.thread.scope.connection.id
    let policy = remoteContent.policy(for: connection)
    let withdrawals = remoteContent.withdrawals
    return RemoteImageAccess(
      reader: reader, policy: policy, consent: message.imageConsent == withdrawals,
      withdrawals: withdrawals, readings: message.readings
    ) { [remoteContent] in
      remoteContent.policy(for: connection) == policy && remoteContent.withdrawals == withdrawals
    }
  }

  /// Whether to offer Load Images: the device asks first, and nobody agreed for this message yet.
  func asksForImages(_ message: ThreadMessage) -> Bool {
    guard let images = remoteImages(for: message), !message.fallback else { return false }
    return images.policy == .ask && !images.consent
  }

  /// Consent is for the message that asked, even if another one opened meanwhile.
  func loadImages(for reader: MessageReader) {
    thread.first { $0.imageReader === reader }?.imageConsent = remoteContent.withdrawals
  }

  func assist(message id: String, translateTo target: String? = nil) {
    guard let row = selected, row.message.id == id, let body else { return }
    assistance?.message(subject: row.message.subject, body: body, translateTo: target)
  }

  /// Dismiss and Cancel forget the request and its preview.
  func dismissAssistance() { assistance?.cancel() }

  /// A summary of a draft says nothing about the message that it became.
  private func dismissAssistance(for message: ThreadMessage, after body: ReaderBody) {
    if message === open, message.full?.yields(to: body) == true { dismissAssistance() }
  }
  /// Shows Try Again when the window cannot read what its view needs.
  func markUnavailable(_ value: Bool = true) { unavailable = value }

  var selected: MailboxProjection.Row? { selection.flatMap { snapshot?.row($0) } }
  var unread: Int { snapshot?.unread ?? 0 }
  var canArchive: Bool { selected.map(canArchive) == true }
  var canUndo: Bool { offersUndo && window != nil }
  /// Whether to show Undo. It stays, disabled, while an edited search opens, so it does not blink.
  var offersUndo: Bool {
    last.undoable && !saving && !comparison && !unavailable
  }
  private var canChange: Bool { !saving && !readOnly }

  func showOlder(_ page: MailboxProjection.Page) async { await window?.showOlder(page) }
  func pinsChanged() async { await window?.pinsChanged() }
  /// The person chose the listed view again. The next list does it if one is about to replace this.
  func openAgain(relisting: Bool = false) {
    if relisting || window == nil {
      opensAgain = true
    } else {
      Task { [window] in await window?.openAgain() }
    }
  }

  func canMarkRead(_ row: MailboxProjection.Row) -> Bool {
    canChange && snapshot?.takesFlags(row) == true
  }

  func canStar(_ row: MailboxProjection.Row) -> Bool {
    canMarkRead(row) && snapshot?.takesStar(row) == true
  }

  /// Snoozing changes no provider mail, so it waits for no change that this device still saves.
  func canSnooze(_ row: MailboxProjection.Row) -> Bool {
    !comparison && snapshot?.canSnooze(row) == true
  }

  func canArchive(_ row: MailboxProjection.Row) -> Bool {
    canChange && snapshot?.canArchive(row) == true
  }

  func canTrash(_ row: MailboxProjection.Row) -> Bool {
    canChange && snapshot?.canTrash(row) == true
  }

  func canSpam(_ row: MailboxProjection.Row) -> Bool {
    canChange && snapshot?.canSpam(row) == true
  }

  /// Whether the selected message is in Spam or Trash, where Move to Inbox replaces the removals.
  var removed: MailboxSelection.Role? { selected.flatMap { snapshot?.removed($0) } }

  func canRestore(_ row: MailboxProjection.Row) -> Bool {
    canChange && snapshot?.canRestore(row) == true
  }

  func observe(
    profile: String, view: MailboxSelection = .inboxes,
    pins: @escaping @MainActor @Sendable () -> Set<MailboxProjection.PinID> = { [] },
    query: String = "", initialPages: Int = 0, observeRecovery: Bool = false,
    observeOthers: Bool = false, automatic: Bool = false,
    restoring: @escaping @MainActor (MailboxProjection) -> MailboxProjection.ID? = { _ in nil }
  ) async {
    guard !Task.isCancelled else { return }
    let previous = window
    reset()
    listed = nil
    unavailable = false
    let searches =
      !view.isProductOwned && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if searches { starting = MailboxProjection(searching: workers, in: view) }
    await previous?.close()
    let coordinator: SearchCoordinator
    do {
      guard let account = workers.first?.scope.account else { throw MailboxFailure.unavailable }
      let eligible = try await preferences?.visibleInboxes(workers, profile: profile) ?? workers
      if !Task.isCancelled { listed = (profile, Set(eligible.map(\.scope))) }
      // The mailbox can have locked or lost its access since the last list showed.
      if !saving { await last.check() }
      try Task.checkCancellation()
      if eligible.isEmpty {
        published = MailboxProjection()
        showPublished()
        loadedQuery = query
        if !observeOthers && !observeRecovery { return }
      }
      if searches { starting = MailboxProjection(searching: eligible, in: view) }
      coordinator = try SearchCoordinator(
        account: account, profile: profile, workers: eligible, peers: peers,
        undo: last.undo)
    } catch {
      if !Task.isCancelled { unavailable = true }
      return
    }
    window = coordinator
    last.window = coordinator
    last.finished = { [weak self] in self?.readOpened() }
    // Another query or set of Pins reads the view again only from saved mail.
    let automatic = automatic || view == opened
    opened = view
    let openAgain = opensAgain
    opensAgain = false
    do {
      try await coordinator.observe(
        view, pins: pins, query: query, initialPages: initialPages,
        observeOthers: observeOthers || observeRecovery, automatic: automatic,
        openAgain: openAgain,
        openResult: { [weak self] in self?.selection ?? self?.leaving?.id }
      ) { [weak self] value, _ in
        guard let self, window === coordinator else { return }
        let previous = selected
        #if os(macOS)
          // Animate a row returning after a user command, never ordinary sync or a new query.
          if let before = published, value.listedSaved.count > before.listedSaved.count,
            before.coverage.flatMap(\.changes).contains(where: { change in
              change.recovery != nil
                && !value.coverage.contains { source in
                  source.changes.contains { $0.id == change.id }
                }
            })
          {
            recoveryReturns += 1
          }
        #endif
        published = observeRecovery ? value : value.listed
        showPublished()
        loadMissingAttachments()
        if let refused = value.refused { failures.insert(refused) }
        loadedQuery = query
        if let id = restoring(value) {
          select(id)
          // The list was read again, not the message opened again.
          if id == settled { endOpening() }
          settled = nil
        }
        // Another window's move can end the Undo. What the list itself says can be older than a
        // change from the last search.
        if !saving { Task { [last] in await last.check() } }
        if previous?.message.subject != selected?.message.subject { assistance?.cancel() }
        if let id = selection, selected == nil {
          dropped = Leaving(id: id, stepped: !stepped.isEmpty)
          select(nil)
        }
        // A mailbox commit can advance the open row even when another message changed.
        if let row = selected, previous?.id == row.id,
          previous?.readerRevision != row.readerRevision
        {
          reopenReader(row.id)
        }
        followThread()
        readOpened()
      }
    } catch {
      if window === coordinator { unavailable = !Task.isCancelled }
    }
    if window === coordinator { reset() }
    await coordinator.close()
  }

  /// What the last read listed.
  @ObservationIgnored private var listed: (profile: String, scopes: Set<MailboxScope>)?

  /// Whether the saved settings now show other mailboxes, as when a sync brings another device's
  /// choice after the list opened. An open message keeps its list, as reading it again closes both.
  func listsOtherMailboxes() async -> Bool {
    guard let listed,
      let eligible = try? await preferences?.visibleInboxes(workers, profile: listed.profile),
      let current = self.listed, current == listed, selection == nil
    else { return false }
    return Set(eligible.map(\.scope)) != current.scopes
  }

  private func reset() {
    settled = settledReader
    leaving = nil
    dropped = nil
    window = nil
    stepped = []
    select(nil)
    published = nil
    preview = nil
    snapshot = nil
    starting = nil
    loadedQuery = nil
    failures = []
  }

  private func showPublished() {
    snapshot = published.map { preview?($0) ?? $0 }
    if let id = stepped.first, let ids = nearest(to: id) { stepped = ids }
  }

  private func endPreview(saved: Bool) {
    preview = nil
    showPublished()
    guard let window, let leaving else { return }
    self.leaving = nil
    if !saved && leaving.returns {
      reopen(leaving)
    } else {
      Task {
        await window.release(leaving.id)
        await window.recheckBodies(in: leaving.id.thread.scope)
      }
    }
  }

  private func reopen(_ leaving: Leaving) {
    if leaving.stepped { stepped = nearest(to: leaving.id) ?? [] }
    select(leaving.id)
    // The message returned. It was not opened again, and another window can have marked it
    // unread meanwhile.
    endOpening()
  }

  /// Saves a Snooze, which can take the open message out of the list before it is saved. A failed
  /// save opens it again unless the person opened another message or left the list meanwhile.
  func snooze(_ id: MailboxProjection.ID, save: () async throws -> Void) async throws {
    let window = window, open = selection == id
    do { try await save() } catch {
      if open {
        await window?.settleActions(in: id.thread.scope)
        if let dropped, dropped.id == id, snapshot?.row(id) != nil { reopen(dropped) }
      }
      throw error
    }
  }

  /// Opens a message the list does not show from its connection's saved mail, unless the
  /// selection changed since `selections` read `since`, as when the person opened or left a
  /// message meanwhile. With `online`, one that was never saved comes from its mail server.
  /// Returns whether it was found.
  func reveal(
    _ id: String, thread: Bool, in scope: MailboxScope, since: Int, online: Bool = false
  ) async -> Bool {
    guard !Task.isCancelled, let window,
      let found = await window.hold(id, thread: thread, in: scope, online: online)
    else {
      return false
    }
    if !Task.isCancelled && self.window === window && selections == since {
      select(found)
    } else if selection != found {
      await window.release(found)
    }
    return true
  }

  /// Counts selections, including clearing one, so a pending reveal yields to newer navigation.
  @ObservationIgnored private(set) var selections = 0
  /// Counts only the messages opened.
  @ObservationIgnored var openings = 0

  func step(to id: MailboxProjection.ID) {
    guard let ids = nearest(to: id) else { return }
    stepped = ids
    select(id)
  }

  /// Ends the return of the last step, also for a message that opens again after a failed save.
  func forgetStep() {
    stepped = []
    leaving?.stepped = false
    dropped?.stepped = false
  }

  /// Ends every link choice in the Thread at once, when something hides or covers the reader. The
  /// views may go only later, and a sheet leaves them in place.
  func forgetLinks() { thread.forEach { $0.links.clear() } }

  /// Closes the reader for a page that covers the list. A failed save no longer opens its message
  /// again, because commands would then act on mail that nobody sees.
  func closeReader() {
    leaving?.returns = false
    dropped = nil
    select(nil)
  }

  /// A listed message, then the other rows, nearest first and the one below before the one above.
  private func nearest(to id: MailboxProjection.ID) -> [MailboxProjection.ID]? {
    let ids = listedIDs
    guard let index = ids.firstIndex(of: id) else { return nil }
    func distance(_ other: Int) -> Int { 2 * abs(other - index) + (other < index ? 1 : 0) }
    return ids.indices.sorted { distance($0) < distance($1) }.map { ids[$0] }
  }

  /// The row that the list returns to after Previous or Next, once the reader closed. While it is
  /// open, a wide list beside it shows the row too.
  func takeStep(in rows: [MailboxProjection.Row]) -> MailboxProjection.ID? {
    let listed = Set(rows.map(\.id))
    defer { if selection == nil { stepped = [] } }
    return stepped.first(where: listed.contains)
  }

  func select(_ id: MailboxProjection.ID?) {
    selections += 1
    if id != nil { selecting = nil }
    if let id, id != stepped.first { stepped = [] }
    if id != nil {
      leaving?.returns = false
      dropped = nil
    }
    // A held message may since have joined the list. Releasing a message not held does nothing.
    if let window, let previous = selection, previous != id, previous != leaving?.id {
      Task { await window.release(previous) }
    }
    if let window, let query = loadedQuery, !query.isEmpty {
      // Switching mailboxes also ends the unread exception in the previous list.
      let scopes = Set([selection, id].compactMap { $0?.thread.scope })
      Task { for scope in scopes { await window.recheckBodies(in: scope) } }
    }
    assistance?.cancel()
    selection = id
    if let id { assist(in: id.thread.scope) }
    // Opening the open message again keeps its Thread, whose views stay too.
    let again = open?.id == id && selected != nil
    if !again {
      following?.cancel()
      following = nil
      followed = nil
      thread.forEach { $0.close() }
      thread = []
      open = nil
    }
    guard window != nil, let id, let row = selected else {
      selection = nil
      opening = nil
      return
    }
    openings += 1
    // Trying the reader again keeps its opening, which may have marked the message already.
    if opening?.id != id { open(id) }
    let message = again ? open! : ThreadMessage(row, in: self)
    if !again {
      open = message
      thread = [message]
    }
    load(message)
    if let window, row.found { hold(id, in: window) }
  }

  // A mail server's match can be saved outside this search, and then offers that copy's actions.
  private func hold(_ id: MailboxProjection.ID, in window: SearchCoordinator) {
    Task {
      let held = await window.hold(id.message, thread: false, in: id.thread.scope)
      if let held, self.window !== window || selection != held { await window.release(held) }
    }
  }

  /// Whether the list shows the matches of a query.
  var isSearch: Bool {
    guard snapshot != nil else { return displayed != nil }
    return loadedQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
  }

  /// More from Mail Servers under a search.
  func searchMore() async { await window?.searchMore() }

  /// Try Again under a search: asks the mail servers that failed, and reconnects the mailboxes
  /// that could not ask theirs or have not listed their mail yet.
  func searchAgain(_ connections: [InboxConnection]) async {
    await window?.searchAgain()
    let missing =
      snapshot?.coverage.filter { $0.failure != nil || $0.cacheOnly || !$0.listed }.map(\.scope)
      ?? []
    let asked = connections.filter { $0.id.map(missing.contains) == true }
    if !asked.isEmpty { await synchronize(asked) }
  }

  /// Why the list of a message's files is missing. A mailbox that needs a sign-in says so first,
  /// because trying again cannot help before that.
  func attachmentFailure(of message: ThreadMessage) -> MailboxFailure? {
    message.attachmentFailure.map { mailboxRefused(message) ? .authorizationRequired : $0 }
  }

  private func mailboxRefused(_ message: ThreadMessage) -> Bool {
    snapshot?.coverage.first { $0.scope == message.id.thread.scope }?.sync == .refused
  }

  /// Missing files come by themselves once their mailbox can be read again.
  private func loadMissingAttachments() {
    for status in snapshot?.coverage ?? [] {
      if status.cacheOnly || status.failure != nil || status.syncFailure != nil {
        unreachable.insert(status.scope)
      } else if !status.refreshing, unreachable.remove(status.scope) != nil {
        for message in thread where message.id.thread.scope == status.scope {
          // A request from before may still fail, so another one follows it.
          if message.turn == .reading {
            message.reloadsAttachments = true
          } else {
            queueAttachments(of: message)
          }
        }
        readNext()
      }
    }
  }

  /// The open message loads its files at once. Another one takes its turn, and away from the screen
  /// it waits until it comes near again.
  private func queueAttachments(of message: ThreadMessage) {
    guard message.attachmentFailure != nil else { return }
    if message === open {
      guard !message.loadingAttachments else { return }
      message.loadingAttachments = true
      load(message)
    } else {
      message.loadingAttachments = true
      // A read on its way may only follow the mailbox, which brings no files.
      message.reading?.cancel()
      message.turn = message.near ? .waiting : nil
    }
  }

  /// Asks for the list of a message's files again, while its text stays.
  func loadAttachments(of message: ThreadMessage) {
    guard !message.loadingAttachments else { return }
    queueAttachments(of: message)
    readNext()
  }

  /// Asks again for the files that a mailbox without access refused.
  func loadRefusedAttachments() {
    for message in thread
    where attachmentFailure(of: message) == .authorizationRequired && !message.loadingAttachments {
      queueAttachments(of: message)
    }
    readNext()
  }

  /// Reads a message's body, also when Try Again asks for it. A read can overtake the first body
  /// request. Restart it from the current row. When the message is already visible, only its
  /// revision-bound actions need a new context.
  func load(_ message: ThreadMessage) {
    guard let window else { return }
    let opened = message === open
    let previous = message.presentation
    // Its files come only with a new read. A reader that follows the mailbox keeps what it has.
    let rereads = message.loadingAttachments
    message.failed = false
    message.outdated = false
    message.reading?.cancel()
    message.turn = .reading
    message.reading = Task { [weak self] in
      defer {
        if !Task.isCancelled {
          message.turn = nil
          if message.reloadsAttachments {
            message.reloadsAttachments = false
            self?.queueAttachments(of: message)
          }
        }
        self?.readNext()
      }
      do {
        var kept = rereads ? message.full : nil
        kept?.showsPlain = message.fallback
        if let transfer = self?.transfer {
          let followed = rereads ? nil : previous
          let actions = self?.readiesResponses == true
          let result =
            opened
            ? try await window.presentation(
              message.id, refreshing: followed, actions: actions, calendar: previous?.calendar,
              keeping: kept, transfer: transfer)
            : try await window.presentation(
              message.row, refreshing: followed, actions: actions, calendar: previous?.calendar,
              keeping: kept, transfer: transfer)
          guard !Task.isCancelled else {
            if result !== previous { await result.close() }
            return
          }
          // Without the files, another invitation, a first text or what a draft became, the reader on
          // the screen stays.
          if rereads, let previous, !result.answersRetry(showing: previous.calendar),
            kept?.outlasts(result.body) ?? result.body.isEmpty,
            let failure = result.attachmentListFailure
          {
            await result.close()
            guard !Task.isCancelled else { return }
            await self?.keepReader(of: message, after: failure)
            return
          }
          if result !== previous, let images = self?.images {
            await result.share(images, message.remote) { [weak self] in
              Task { @MainActor in self?.offerImages() }
            } lost: { [scope = message.id.thread.scope] failure in
              Task { await window.withdraw(scope, after: failure) }
            }
            guard !Task.isCancelled else { return await result.close() }
            // The document failed meanwhile, so what stays is its plain text. Read again with that.
            if let kept, message.fallback, !kept.showsPlain {
              await result.close()
              guard !Task.isCancelled else { return }
              self?.load(message)
              return
            }
            self?.dismissAssistance(for: message, after: result.body)
            message.show(result.body, within: images)
          }
          message.present(result)
          message.readings += 1
          if result !== previous {
            message.attachmentFailure = result.attachmentListFailure
            message.loadingAttachments = false
          }
        } else {
          let result =
            opened
            ? try await window.text(message.id, keeping: kept)
            : try await window.text(message.row, keeping: kept)
          guard !Task.isCancelled, let images = self?.images else { return }
          if rereads, kept?.outlasts(result.body) ?? result.body.isEmpty,
            let failure = result.listFailure
          {
            await self?.keepReader(of: message, after: failure)
            return
          }
          if let kept, message.fallback, !kept.showsPlain {
            self?.load(message)
            return
          }
          self?.dismissAssistance(for: message, after: result.body)
          message.show(result.body, within: images)
          message.attachmentFailure = result.listFailure
          message.loadingAttachments = false
        }
        // The body with the files can hold fewer images than the one it replaces.
        if rereads { self?.offerImages() }
        if !opened, !message.near { self?.rest(message) }
      } catch {
        // Another message's text stays when only its actions could not follow the mailbox.
        guard !Task.isCancelled else { return }
        guard opened || rereads || message.body == nil else {
          // A change that overtook this read lists the message again, and then it reads again.
          let failure = error as? MailboxFailure
          let overtaken = failure == .invalidated || failure == .conflict
          let follows = overtaken ? await window.follows(message.row) : false
          if !Task.isCancelled, !follows { message.lapses += 1 }
          return
        }
        if let failure = error as? MailboxFailure, failure == .invalidated || failure == .conflict,
          let row = opened ? self?.selected : message.row, await window.refreshIfSuperseded(row)
        {
          return
        }
        guard !Task.isCancelled else { return }
        // The text also stays when missing files are about to load again.
        if rereads || message.reloadsAttachments && message.attachmentFailure != nil {
          await self?.keepReader(of: message, after: error as? MailboxFailure)
          return
        }
        // Keep the selection, but retire actions we could not validate and offer Try Again. The
        // notice of missing files already offers it beside the text.
        message.present(nil)
        if error as? MailboxFailure == .unavailable, message.attachmentFailure != nil { return }
        message.attachmentFailure = nil
        message.hide()
        message.failed = true
      }
      guard opened, let self, open === message else { return }
      readOpened()
      followThread()
    }
  }

  /// The files are still missing. The reader that shows the text catches up if the mailbox changed
  /// meanwhile.
  private func keepReader(of message: ThreadMessage, after failure: MailboxFailure?) async {
    message.loadingAttachments = false
    message.attachmentFailure =
      failure == .authorizationRequired ? .authorizationRequired : .unavailable
    if message.reloadsAttachments { return }
    let row = message === open ? selected : message.row
    if let reader = message.presentation, reader.revision != row?.readerRevision {
      load(message)
      return
    }
    // A saved change that is not listed yet still brings the message along.
    let follows = if let row { await window?.follows(row) == true } else { false }
    if !Task.isCancelled, !follows { message.lapses += 1 }
  }

  /// Whether the message is about to be read again, because its mailbox changed.
  func expectsReading(_ message: ThreadMessage) async -> Bool {
    if message.turn != nil { return true }
    guard let window, let row = message === open ? selected : message.row else { return false }
    return await window.follows(row)
  }

  /// Try Again also takes its turn, ahead of the bodies away from the screen.
  func retry(_ message: ThreadMessage) {
    if message === open {
      load(message)
    } else {
      message.failed = false
      message.turn = .waiting
    }
    readNext()
  }

  /// Reads a message's body once it comes near the screen, again if it rested meanwhile.
  func approach(_ message: ThreadMessage, to distance: ThreadMessage.Distance) {
    let near = distance != .away
    if message.near != near { message.near = near }
    if message.visible, distance != .visible { message.links.clear() }
    message.visible = distance == .visible
    if message !== open {
      if !near {
        if message.turn == .waiting { message.turn = nil }
        rest(message)
      } else if message.turn == nil, message.needsReading {
        message.turn = .waiting
      }
    }
    readNext()
  }

  /// The bodies and missing files on the screen are read first, all at once. Those near it follow
  /// one at a time, nearest first, and give way again when another one on the screen has to load.
  private func readNext() {
    if thread.contains(where: {
      $0.visible && $0.turn != nil && ($0.body == nil || $0.loadingAttachments)
    }) {
      for message in thread where message.turn == .reading && !message.visible && message !== open {
        message.reading?.cancel()
        message.turn = message.near ? .waiting : nil
        message.outdated = message.body != nil
      }
    }
    for message in thread where message.turn == .waiting && message.visible { load(message) }
    guard !thread.contains(where: { $0.turn == .reading }) else { return }
    var shown = thread.indices.filter { thread[$0].visible }
    if shown.isEmpty { shown = thread.indices.filter { thread[$0] === open } }
    let next = thread.indices.filter { thread[$0].turn == .waiting }.min { a, b in
      func distance(_ index: Int) -> Int { shown.map { abs($0 - index) }.min() ?? 0 }
      return distance(a) < distance(b)
    }
    if let next { load(thread[next]) }
  }

  /// Away from the screen, a message stops reading its body. One with images gives it up, so that
  /// the images of a long Thread do not add up. Its remote images stay near at hand, as far as those
  /// of the messages around it leave room, because one opening can only transfer so much.
  private func rest(_ message: ThreadMessage) {
    guard message.reading != nil,
      message.body == nil || message.holdsImages
        || remoteImages(for: message)?.authorized == true
    else { return }
    let returns = message.holdsImages
    message.close()
    if returns { offerImages() }
    guard message.remote.bytes > 0, let place = thread.firstIndex(where: { $0 === message })
    else { return }
    var kept = 0
    for (_, other) in thread.enumerated().sorted(by: { abs($0.0 - place) < abs($1.0 - place) })
    where !other.near && other !== open && other.remote.bytes > 0 {
      kept += other.remote.bytes
      guard kept > RemoteImageAllowance.keptLimit else { continue }
      // Showing these again would tell their sender again, which needs a new permission.
      other.remote.forget()
      other.imageConsent = nil
    }
  }

  /// Images withdrawn from a message return their room, even if its document is not there to say so.
  func follow(_ images: RemoteImageAccess?) {
    guard let images, !images.authorized else { return }
    Task { if images.current() { await images.reader.configure(device: nil) } }
  }

  /// Plain text shows no images. Its document shows them again, as far as they still fit.
  func followFallback(of message: ThreadMessage) {
    if message.fallback {
      message.release()
      let reader = message.imageReader
      Task { await reader?.release() }
      offerImages()
    } else {
      message.admit(within: images)
    }
  }

  /// Once nothing above the screen's top belongs to the message, its images can no longer move the
  /// text being read.
  func scrolled(_ message: ThreadMessage) {
    if message.waits, !message.crossesTop { offerImages() }
  }

  /// Images that did not fit take the room that other messages returned.
  private func offerImages() {
    let shown = thread.filter { $0.near || $0 === open }
    for message in shown where message.heldBack && !message.fallback {
      message.waits = message.crossesTop
      if !message.waits { message.admit(within: images) }
    }
    Task {
      for message in shown where await message.imageReader?.takeHeldBack() == true {
        message.readings += 1
      }
    }
  }

  /// Reads the open message's Thread again after each change to its mailbox. A read under way
  /// finishes first, so that a long download cannot hold the Thread back.
  private func followThread() {
    guard let window, let open, let row = selected, open.body != nil || open.failed else { return }
    let revision = snapshot?.coverage.first { $0.scope == row.id.thread.scope }?.revision ?? -1
    guard revision != followed else { return }
    followed = revision
    guard following == nil else { return }
    following = Task { [weak self] in
      var read: Int?
      while !Task.isCancelled, let self, followed != read, let row = selected {
        read = followed
        do {
          let rows = try await window.companions(of: row)
          guard !Task.isCancelled else { return }
          show(rows, around: open)
        } catch {
          guard !Task.isCancelled else { return }
          let failure = error as? MailboxFailure
          if failure == .conflict {
            // The mailbox changed meanwhile. One that only went offline or online lists nothing new,
            // so this reads the Thread again itself.
            try? await Task.sleep(for: .milliseconds(100))
            read = nil
            continue
          }
          if failure != .cancelled, await !window.refreshIfSuperseded(row),
            !Task.isCancelled
          {
            // Mail that cannot be read leaves the open message alone, rather than a Thread that may
            // be out of date.
            show([], around: open)
          }
          guard !Task.isCancelled else { return }
          // The next list, also one of the same revision, tries again.
          if followed == read {
            followed = nil
            break
          }
        }
      }
      if !Task.isCancelled { self?.following = nil }
    }
  }

  private func show(_ rows: [MailboxProjection.Row], around open: ThreadMessage) {
    let known = Dictionary(uniqueKeysWithValues: thread.map { ($0.id, $0) })
    var next = rows.map { row in
      guard let message = known[row.id] else { return ThreadMessage(row, in: self) }
      message.row = row
      // A body read already never changes, but its actions belong to one mailbox revision. Away
      // from the screen they wait until the message comes near again.
      if message.presentation != nil || message.loadingAttachments { message.outdated = true }
      if message.near, message.needsReading {
        if message.turn == .reading { load(message) } else { message.turn = .waiting }
      }
      return message
    }
    let place = selected.flatMap { row in
      rows.firstIndex { MailboxProjection.Row.newer(row, $0) }
    }
    next.insert(open, at: place ?? next.endIndex)
    let ids = Set(next.map(\.id))
    let gone = thread.filter { !ids.contains($0.id) }
    gone.forEach { $0.close() }
    thread = next
    if !gone.isEmpty { offerImages() }
    readNext()
  }

  /// The open message, once its opening marks nothing more. A list that replaces this one passes
  /// it on through `settled`, so that Mark as Unread stands when the message comes back.
  var settledReader: MailboxProjection.ID? {
    guard let opening else { return settled }
    return opening.ended ? opening.id : nil
  }

  // Until the stored choice is read, opening marks nothing. When it cannot be read, it marks
  // immediately. After 2 seconds waits only for an opening that began unread.
  private func open(_ id: MailboxProjection.ID) {
    opening = Opening(id: id, ended: readOnOpen == nil || selected?.message.unread != true)
    awaitChoice()
  }

  private func awaitChoice() {
    guard let readOnOpen, let opening, !opening.ended, !readerCovered else { return }
    self.opening?.task = Task { [weak self] in
      let choice = (try? await readOnOpen.choice(opening.id.thread.profile)) ?? .immediately
      if choice == .afterTwoSeconds { await Self.stayInFront(readOnOpen) }
      guard !Task.isCancelled, let self else { return }
      if choice == .manually {
        endOpening()
      } else {
        self.opening?.due = true
        readOpened()
      }
    }
  }

  func endOpening() {
    opening?.task?.cancel()
    opening?.ended = true
  }

  // Returns once the app has stayed in front for the delay. Leaving sooner restarts it on return.
  private static func stayInFront(_ readOnOpen: ReadOnOpen) async {
    let presence = readOnOpen.presence ?? .shared
    while !Task.isCancelled {
      for await active in Observations({ presence.active }) where active { break }
      let departures = presence.departures
      let timer = Task { try await Task.sleep(for: readOnOpen.delay) }
      let leaving = Task {
        for await count in Observations({ presence.departures }) where count != departures {
          break
        }
        timer.cancel()
      }
      let stayed = await withTaskCancellationHandler {
        (try? await timer.value) != nil
      } onCancel: {
        timer.cancel()
      }
      leaving.cancel()
      if stayed, presence.departures == departures { return }
    }
  }

  // Each opening marks its message once, as Mark as Read does, once the reader has loaded it and
  // can change it. A message read meanwhile, here or in another window, ends the opening, so a
  // later Mark as Unread stands. A read the mailbox could not save waits for the next projection.
  private func readOpened() {
    guard let opening, !opening.ended, body != nil, let window else { return }
    guard let row = selected, row.id == opening.id, row.message.unread else {
      endOpening()
      return
    }
    guard opening.due, !opening.marking, !saving, !row.found, snapshot?.mayBeDraft(row) == false,
      snapshot?.coverage.contains(where: {
        $0.scope == row.id.thread.scope && !$0.cacheOnly && $0.failure == nil
      }) == true
    else { return }
    self.opening?.marking = true
    reading = Task {
      let marked = try? await window.readOpened(row.id)
      // Sending the read now only spares it the wait for the next refresh.
      if let marked { Task { _ = await window.send(marked) } }
      if self.window === window { await window.settleActions(in: row.id.thread.scope) }
      guard self.opening?.id == row.id, self.opening?.ended == false else { return }
      if marked != nil { endOpening() } else { self.opening?.marking = false }
    }
  }

  private func reopenReader(_ id: MailboxProjection.ID) {
    guard selection == id, let open, !open.failed,
      open.body == nil || open.presentation != nil || open.loadingAttachments
    else { return }
    load(open)
  }

  func acknowledgeFailure(except kept: (MailboxScope?) -> Bool = { _ in false }) {
    // A refused change stays unconfirmed once its failure is gone.
    if !confirmsChange { last.confirmation = nil }
    notices.rejected = notices.rejected.filter(kept)
    failures = failures.filter(kept)
  }

  // A pull must preserve this window's reader and Undo when the same mailboxes are still visible.
  func refreshSearch(profile: String, connections: [InboxConnection]) async -> Bool {
    let active = window
    let eligible: [MailboxWorker]
    do {
      eligible = try await preferences?.visibleInboxes(workers, profile: profile) ?? workers
    } catch {
      guard !Task.isCancelled, window === active else { return false }
      reset()
      unavailable = true
      await active?.close()
      return false
    }
    guard !Task.isCancelled, window === active else { return false }
    let scopes = Set(eligible.map(\.scope))
    let changed = scopes != Set(snapshot?.coverage.map(\.scope) ?? [])
    if changed {
      reset()
      await active?.close()
    }
    let visible = connections.filter { scopes.contains($0.worker.scope) }
    await synchronize(visible)
    return changed && !Task.isCancelled && window == nil
  }

  private func refresh(
    _ window: SearchCoordinator, _ scopes: Set<MailboxScope>? = nil, sending: Bool = true
  ) async {
    do {
      let failures = try await window.reconnect(scopes, sending: sending)
      if self.window === window { self.failures.formUnion(reached(failures)) }
    } catch {
      if self.window === window { failures.insert(nil) }
    }
    await last.check()
  }

  /// Sync Status already shows a mailbox that could not be reached.
  private func reached(_ failures: [MailboxScope: MailboxFailure]) -> [MailboxScope?] {
    failures.keys.filter { scope in
      snapshot?.coverage.contains { $0.scope == scope && $0.failing } != true
    }
  }

  func archive() {
    guard canArchive, let selection else { return }
    change(.archive, selection)
  }

  /// `removed` and `unread` are the states the command was offered for, which can change under an
  /// open menu.
  func change(
    _ action: SearchCoordinator.Action, _ id: MailboxProjection.ID,
    removed offered: MailboxSelection.Role? = nil, unread: Bool? = nil, then: (() -> Void)? = nil
  ) {
    if canChange, let offered, let row = snapshot?.row(id), snapshot?.removed(row) != offered {
      return actionRefused()
    }
    guard canChange, let row = snapshot?.row(id) else { return }
    let offers =
      switch action {
      case .toggleRead: canMarkRead(row)
      case .star: canStar(row)
      case .spam: canSpam(row)
      case .restore: canRestore(row)
      case .archive, .trash, .move: true
      }
    guard offers else { return }
    let command = Command(), reject = reject(command)
    let report: @Sendable () -> Void = { [weak notices] in
      guard case .star(let starred) = action else { return reject(id.thread.scope) }
      Task { @MainActor in
        command.refused = true
        notices?.refusedStars.append(
          .init(starred: starred, message: row.message, scope: id.thread.scope))
      }
    }
    let removed = offered ?? snapshot?.removed(row)
    let view = opened ?? .inboxes
    let shown = row.message.unread
    apply(
      action, to: id,
      preview: { [weak self] in
        // The list can already show the read state asked for.
        action == .toggleRead && ($0.row(id)?.message.unread != shown || unread ?? shown != shown)
          ? $0
          : $0.previewing(
            action, of: row, in: view, query: self?.loadedQuery ?? "", open: self?.selection)
      }, command: command, then: then
    ) { window in
      try await window.apply(
        action, to: row, removed: removed, unread: unread, reportSpamFailure: report)
    }
  }

  #if os(macOS)
    /// The picked messages, in list order.
    var chosen: [MailboxProjection.Row] {
      guard let selecting, let snapshot else { return [] }
      return (snapshot.rows + snapshot.online).filter { selecting.chosen.contains($0.id) }
    }

    /// Whether every picked message takes the change. Mark as Read passes over those already read,
    /// but a mail server's match takes none.
    func offersSelection(_ action: SearchCoordinator.Action) -> Bool {
      let rows = changing(action)
      return !rows.isEmpty && !chosen.contains(where: \.found)
        && rows.allSatisfy {
          switch action {
          case .archive: canArchive($0)
          case .trash: canTrash($0)
          case .toggleRead: canMarkRead($0)
          default: false
          }
        }
    }

    private func changing(_ action: SearchCoordinator.Action) -> [MailboxProjection.Row] {
      let rows = chosen
      guard action == .toggleRead, rows.contains(where: \.message.unread) else { return rows }
      return rows.filter(\.message.unread)
    }

    /// Makes one change with one Undo to every picked message, and ends selecting.
    /// `then` hears how many messages changed, also when none still needed it.
    func changeSelection(
      _ action: SearchCoordinator.Action, then: ((_ count: Int, _ unread: Bool) -> Void)? = nil
    ) {
      guard offersSelection(action) else { return }
      let rows = changing(action), unread = rows.contains(where: \.message.unread)
      // A message can show as read while its automatic read can still be refused.
      let picked = chosen, reads = snapshot?.reads ?? [:]
      let view = opened ?? .inboxes, command = Command()
      let report = reject(command)
      selecting = nil
      apply(
        action, unread: unread,
        preview: { [weak self] list in
          rows.reduce(list) { list, row in
            // The list can already show the read state asked for.
            action == .toggleRead && list.row(row.id)?.message.unread != unread
              ? list
              : list.previewing(
                action, of: row, in: view, query: self?.loadedQuery ?? "", open: self?.selection)
          }
        }, command: command, then: { [last] in then?(last.selection?.count ?? 0, unread) },
        unchanged: { then?(0, unread) }
      ) { try await $0.apply(action, to: picked, reads: reads, report: report) }
    }
  #endif

  /// The selected message's own folders or labels that it can move to.
  var destinations: [GmailLabel] {
    guard canChange, let selected else { return [] }
    return snapshot?.destinations(for: selected) ?? []
  }

  /// The Profile's other connections' folders that the message can move to.
  func moveTargets(for id: MailboxProjection.ID) async -> [SearchCoordinator.MoveTarget] {
    guard canChange, let window, snapshot?.row(id) != nil, (try? await window.select([id])) != nil
    else { return [] }
    return await window.moveTargets()
  }

  func move(_ id: MailboxProjection.ID, to target: SearchCoordinator.MoveTarget) {
    guard canChange, snapshot?.row(id) != nil else { return }
    let report = reject(Command())
    apply(.move(target.folder), to: id, preview: { $0.removing(id) }) { window in
      try await window.move(id, to: target, report: { report(id.thread.scope) })
    }
  }

  func restore() {
    guard canUndo else { return }
    let report = reject(Command())
    apply { try await $0.undo(report: report) }
  }

  /// Tells this window that a mailbox refused a change, whichever list it shows by then.
  private func reject(_ command: Command) -> @Sendable (MailboxScope) -> Void {
    { [weak notices] scope in
      Task { @MainActor in
        // A provider can refuse several messages of one command.
        if !command.refused { notices?.refusals += 1 }
        command.refused = true
        notices?.reject(scope)
      }
    }
  }

  private func apply(
    _ action: SearchCoordinator.Action? = nil, to id: MailboxProjection.ID? = nil,
    unread: Bool? = nil,
    preview: ((MailboxProjection) -> MailboxProjection)? = nil, command: Command = Command(),
    then: (() -> Void)? = nil, unchanged: (() -> Void)? = nil,
    change: @escaping (SearchCoordinator) async throws -> SearchCoordinator.Outcome
  ) {
    guard let window, !last.changing else { return }
    let scope = id?.thread.scope
    last.changing = true
    last.undoable = false
    // A search meanwhile moves this list's failures to the scene's notices.
    let reported = failures.union(notices.rejected), reports = notices.reports
    func acknowledge() {
      last.confirmation = nil
      failures.subtract(reported)
      if notices.reports == reports { notices.rejected.subtract(reported) }
    }
    // A message can already be as the person asked once its automatic read has settled. The
    // command then changes nothing and leaves every notice.
    if action != .toggleRead { acknowledge() }
    self.preview = preview
    showPublished()
    // The reader of a message that leaves the list closes with it.
    if let selection, selected == nil {
      leaving = Leaving(id: selection, stepped: !stepped.isEmpty)
      select(nil)
    }
    let automatic = reading
    Task {
      await automatic?.value
      let outcome: SearchCoordinator.Outcome
      do {
        outcome = try await run(change, on: window, in: scope)
        // A search meanwhile offers its commands on the saved list too.
        var shown: SearchCoordinator?
        repeat {
          shown = last.window
          await shown?.settleActions(in: scope)
        } while last.window !== shown
      } catch {
        if action == .toggleRead { acknowledge() }
        if self.window === window { endPreview(saved: false) }
        report([scope], from: window)
        last.changing = false
        return await last.check()
      }
      if self.window === window { endPreview(saved: outcome.changed > 0) }
      if outcome.changed == 0 && outcome.failures.isEmpty { unchanged?() }
      if action == .toggleRead {
        if outcome.changed == 0 && outcome.failures.isEmpty {
          last.changing = false
          // The read also sent what waited before it, so an earlier change can have lost its Undo.
          return await last.check()
        }
        acknowledge()
      }
      report(outcome.failures.keys.map(Optional.some), from: window)
      // Undo still belongs to the last change that went through.
      if outcome.changed > 0, let action {
        // The person can have discarded part of it while another mailbox still saved its own.
        _ = await last.undo.offered()
        let reduced = await last.undo.reduced
        last.action = action
        last.command = command
        last.reduced = reduced
        last.selection = unread.map { (outcome.changed, $0) }
        // Before the next command can start. No list shows the star, where mail went or how many
        // messages changed, so a search does not end them.
        let unseen =
          switch action {
          case .star, .move: true
          default: unread != nil
          }
        if !command.refused, !reduced, unseen || self.window === window {
          if unseen || action == .restore { last.confirm(command) }
          then?()
        }
      }
      last.changing = false
      await last.check()
      // Only this waits for the provider. Another command can run meanwhile.
      report(reached(await window.send(outcome)), from: window)
      if self.window === window { await refresh(window, sending: false) }
    }
  }

  /// The coordinator runs a refused command again only while its list is open. A search can close
  /// that list first, so the command then runs on a new list of the same view.
  private func run(
    _ change: (SearchCoordinator) async throws -> SearchCoordinator.Outcome,
    on window: SearchCoordinator, in scope: MailboxScope?
  ) async throws -> SearchCoordinator.Outcome {
    var list = window, attempts = 0
    var started = if let scope { await window.savedRevision(in: scope) } else { 0 }
    while true {
      let result: Result<SearchCoordinator.Outcome, any Error>
      do { result = .success(try await change(list)) } catch { result = .failure(error) }
      if list !== window { await list.close() }
      let failure: MailboxFailure? =
        switch result {
        case .success(let outcome): scope.flatMap { outcome.failures[$0] }
        case .failure(let error): error as? MailboxFailure
        }
      attempts += 1
      guard let scope, failure == .invalidated || failure == .conflict else {
        return try result.get()
      }
      // Counted from before the list was read, because a save during that read also refuses it.
      let saved = await window.savedRevision(in: scope), overtaken = saved > started
      started = saved
      guard attempts < 4 || overtaken, let next = try await window.reopened()
      else { return try result.get() }
      list = next
    }
  }

  /// Once the list that asked is gone, the scene reports what failed.
  private func report(_ failed: [MailboxScope?], from window: SearchCoordinator) {
    if !failed.isEmpty { notices.refusals += 1 }
    if self.window === window {
      failures.formUnion(failed)
    } else {
      failed.forEach(notices.reject)
    }
  }
}

#if os(macOS)
  extension InboxModel: SelectableList {
    var selectable: [MailboxProjection.ID] { listedIDs }
    var openRow: MailboxProjection.ID? { selection }

    func pick(_ next: ListSelection<MailboxProjection.ID>?) {
      // The picked messages take the reader's place.
      if selecting == nil, next != nil { closeReader() }
      picks += 1
      selecting = next
    }
  }
#endif

/// One message of the open Thread, as far as the reader has read it.
@Observable final class ThreadMessage: Identifiable {
  let id: MailboxProjection.ID
  fileprivate(set) var row: MailboxProjection.Row
  private(set) var presentation: MessageReader?
  /// Loads the remote images. It stays when another reader brings the missing files, because the
  /// document on the screen stays too.
  private(set) var imageReader: MessageReader?
  /// Whom the message names in To and Cc, once it was read. They stay while its body is away.
  fileprivate(set) var recipients: (to: [String], cc: [String])?
  fileprivate(set) var body: ReaderBody?
  fileprivate(set) var failed = false
  /// Why the list of its files is missing, while its text is shown.
  fileprivate(set) var attachmentFailure: MailboxFailure?
  fileprivate(set) var loadingAttachments = false
  /// The mailbox came back while the message was read, so files still missing after that read, or
  /// after one that replaces it, load once more.
  @ObservationIgnored fileprivate var reloadsAttachments = false
  /// Counts reads of the message, so its views retry what an outdated reader refused.
  fileprivate(set) var readings = 0
  /// Counts reads that failed and left the text of an earlier one.
  fileprivate(set) var lapses = 0
  // Permission belongs to this opening of the message and ends when the device chooses Never.
  fileprivate(set) var imageConsent: Int?
  nonisolated enum Distance { case visible, near, away }
  /// Whether the message is on the screen or within one screen of it.
  fileprivate(set) var near = false
  @ObservationIgnored fileprivate(set) var visible = false
  /// Whether the reader shows the plain text, because the document could not be shown.
  var fallback = false
  let viewport = DocumentViewport()
  @ObservationIgnored fileprivate(set) var reading: Task<Void, Never>?
  let links = LinkChoice()
  /// Whether the body is being read, or waits for the bodies on the screen.
  @ObservationIgnored fileprivate var turn: Turn?
  fileprivate enum Turn { case waiting, reading }
  // The body with every inline image, and what the images shown reserved.
  @ObservationIgnored fileprivate var full: ReaderBody?
  @ObservationIgnored private var reserved = [Int: ReaderImage]()
  // The addresses that the permission is for. They stay while the body is away.
  @ObservationIgnored private var remoteImages = [String]()
  @ObservationIgnored private var budget: SharedImageBudget?
  /// The remote images of this opening of the message.
  @ObservationIgnored fileprivate let remote = RemoteImageAllowance()
  /// Whether images that may now fit wait until the message no longer crosses the screen's top.
  @ObservationIgnored fileprivate var waits = false
  /// Whether the mailbox changed since the message was read.
  @ObservationIgnored fileprivate var outdated = false
  fileprivate var crossesTop: Bool {
    if fallback || body?.rich == nil { return textCrossesTop }
    let top = viewport.visible.lowerBound
    return top > 0 && top < viewport.height ?? 0
  }
  /// The same for plain text, which has no viewport.
  @ObservationIgnored var textCrossesTop = false
  /// Tells documents that show different images apart.
  private(set) var admissions = 0

  fileprivate init(_ row: MailboxProjection.Row, in model: InboxModel) {
    id = row.id
    self.row = row
    links.message = self
    links.model = model
  }

  fileprivate var needsReading: Bool { outdated || loadingAttachments || body == nil && !failed }
  fileprivate var holdsImages: Bool { full?.rich?.inlineImages.isEmpty == false }
  fileprivate var heldBack: Bool {
    full?.rich?.inlineImages.count != body?.rich?.inlineImages.count
  }

  /// Replaces the reader. The one it had finishes what it does for the message, and still loads the
  /// images if its document stays. Without another reader, both close.
  fileprivate func present(_ reader: MessageReader?) {
    guard reader !== presentation else { return }
    let replaced = [presentation, imageReader]
    presentation = reader
    let images = reader?.body.rich?.remoteImages ?? []
    if images.isEmpty || images != imageReader?.body.rich?.remoteImages { imageReader = reader }
    for case let old? in replaced where old !== reader {
      if let reader {
        if old.current !== reader { old.current.handOver(to: reader) }
        if old !== imageReader { Task { await old.stopImages() } }
      } else {
        Task { await old.close() }
      }
    }
    if reader != nil { links.pointAgain() }
  }

  fileprivate func show(_ body: ReaderBody, within budget: SharedImageBudget) {
    // Images that this body adds would move the text being read, so they wait.
    let shown = self.body != nil && crossesTop ? reserved.mapValues(\.source) : nil
    release()
    // The permission was for the images it had, also when it comes back to the screen with others.
    let images = body.rich?.remoteImages ?? []
    if remoteImages != images { imageConsent = nil }
    remoteImages = images
    recipients = body.recipients
    // The document that failed was a draft's. What the message shows now can be another one.
    if let full, full.yields(to: body), full.source == nil || full.source != body.source {
      fallback = false
    }
    full = body
    if fallback { self.body = body } else { admit(within: budget, only: shown) }
    waits = shown != nil && heldBack
  }

  fileprivate func admit(within budget: SharedImageBudget, only shown: [Int: String]? = nil) {
    guard let full else { return }
    let previous = body?.rich
    let next = budget.admit(full, holding: Set(reserved.keys), only: shown)
    reserved = next.rich?.inlineImages ?? [:]
    self.budget = budget
    body = next
    if let previous { links.replace(previous, with: next.rich) }
    // A document names its remote images by their place, so the same text can mean others.
    if let previous,
      previous.inlineImages.keys != next.rich?.inlineImages.keys
        || previous.document != next.rich?.document
        || previous.remoteImages != next.rich?.remoteImages
    {
      admissions += 1
    }
  }

  /// Returns the room of the inline images.
  fileprivate func release() {
    budget?.release(reserved.values)
    reserved = [:]
  }

  fileprivate func hide() {
    release()
    links.clear()
    full = nil
    body = nil
  }

  /// Keeps the message's place in the Thread, but nothing of its body.
  fileprivate func close() {
    reading?.cancel()
    reading = nil
    turn = nil
    waits = false
    outdated = false
    hide()
    present(nil)
    attachmentFailure = nil
    loadingAttachments = false
  }
}
