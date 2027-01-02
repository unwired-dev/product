import Foundation
import MailDomain
import Synchronization

/// One worker per admitted connection. Windows hold subscriptions, never a queue.
public actor MailboxWorker {
  public struct Row: Sendable {
    let window: UUID
    public internal(set) var message: InboxMessage
    var imap: IMAPState.Message?
    var folder: String?
    var searchRevision: Int?
    var source: (segment: String?, original: InboxMessage)?
    // Whether a server's answer, and not the saved mail, lists the message.
    var found = false
    // The Categories this row shows, which a correction is made against.
    var assignment = CategoryAssignments.Assignment()
    var snooze: ThreadSnooze?
    var categories: Set<SystemCategory> { assignment.categories }
    /// Whether Snoozed lists IMAP mail in the folder that it still has to move to.
    var moving: Bool { imap.map { folder != nil && folder != $0.folder } == true }
    // The message itself keeps the provider's preview, also in the changes queued for it.
    var readerPreview: String?
    public var preview: String { readerPreview ?? message.preview }

    /// Whether the message of a row without a revision is unread once the queued changes are made.
    func unread(in state: InboxState) -> Bool? {
      guard let imap, let folders = state.imap else { return current(in: state)?.unread }
      return ((folders.cache(imap.folder)?.messages ?? []) + (folders.snoozedMail ?? []))
        .first { $0.id == message.id }.flatMap { folders.visible([$0]).first?.unread }
    }

    func current(in state: InboxState) -> InboxMessage? {
      // A message moving to another connection has left every view of this one.
      if state.moving(message.id) { return nil }
      if let imap {
        guard let state = state.imap else { return nil }
        if moving {
          let waits = state.pending?.contains {
            $0.message.id == message.id && $0.action.destination == folder
          }
          // The server need not say which UID it gave the message.
          let arrived = state.arrivals?.contains {
            $0.id == nil && $0.message.id == message.id && $0.folder == folder
          }
          return waits == true || arrived == true ? message : nil
        }
        guard !state.outdates(imap), !state.visible([imap]).isEmpty else { return nil }
        if searchRevision != nil { return message }
        let window = state.cache(imap.folder)?.messages ?? []
        return (window + (state.snoozedMail ?? [])).first { $0.id == message.id }?.row
      }
      if let cached = state.projected.first(where: message.identifies)
        ?? state.unlistedInbox.first(where: message.identifies)
      {
        return cached
      }
      if let folder, let view = state.views?.first(where: { $0.label == folder }),
        let row = view.messages.first(where: message.identifies)
      {
        let projected = state.project(row)
        return projected.inView(folder) ? projected : nil
      }
      if searchRevision != nil { return state.project(message) }
      let pass = state.graphHistory?.folders.first { $0.folder == (folder ?? "INBOX") }?.history
      guard let source, let history = pass ?? state.history else { return nil }
      let row: InboxMessage
      if let change = history.changes.last(where: { $0.id == message.id }) {
        guard let updated = change.message, message.identifies(updated) else { return nil }
        row = updated
      } else {
        guard history.displayed.segments.contains(where: { $0.name == source.segment }) else {
          return nil
        }
        row = source.original
      }
      let projected = state.project(row)
      return projected.inView(folder ?? "ALL_MAIL") ? projected : nil
    }
  }

  public struct Snapshot: Sendable {
    public let revision: MailboxRevision
    let publication: Int
    public let rows: [Row]
    let snoozed: [String: ThreadSnooze]
    public let pending: Int
    public let blocked: UUID?
    public let rejected: UUID?
    public let labels: [GmailLabel]
    public let labelsLimited: Bool
    public let graphRoles: Set<String>
    public let imapRoles: [String: String]
    fileprivate let imap: IMAPState?
    public func permits(_ undo: Undo) -> Bool {
      guard let imap else { return true }
      return undo.items.allSatisfy { imap.permits($0.id, original: $0.message) }
    }
    public let canMove, canArchive, canTrash: Bool
    public let coverage: MailboxProjection.Coverage
    public var failedFolders: Set<String> { coverage.failedFolders }
    public var downloaded: Int { coverage.downloaded }
    public var total: Int? { coverage.total }
    public var complete: Bool { coverage.complete }
    public var paused: Bool { coverage.paused }
    public var cacheOnly: Bool { coverage.cacheOnly }
  }

  public struct Inbox: Sendable {
    let id: UUID
    // Whose Undo its changes offer. A window's outlasts each subscription.
    fileprivate let undo: UUID
    public let snapshots: AsyncStream<Snapshot>
  }

  public struct Undo: Sendable {
    fileprivate struct Item: Sendable {
      let id: UUID
      let message: InboxMessage
      let change: Pending.Change
    }
    let id = UUID()
    fileprivate var items: [Item]
    // Move to Spam or Not Spam, which leave Drafts where they are.
    fileprivate let spam: Bool
    var count: Int { items.count }
    /// Whether the person discarded one of these changes.
    fileprivate(set) var discarded = false
  }

  public nonisolated let scope: MailboxScope
  /// Whether no Mail Profile shows this mailbox. It still syncs, and its changes still belong to
  /// the Profile that it is assigned to.
  nonisolated let quarantined: Bool
  package nonisolated let hasGmailArchive: Bool
  /// The mail-core `mailProviders` catalog key.
  public nonisolated let provider: String
  let mailbox: any MailboxStore
  let graph: GraphReader?
  let imap: IMAPReader?
  private var settled = Set<String>()
  // Saved IMAP mail whose missing Message-IDs could not all be read. The next launch asks again.
  private var unidentified = Set<String>()
  // Reading them takes turns with history, also across Inbox synchronizations, which check every
  // folder again. This many history steps come first, twice as many after each failure in a row.
  private var identificationWait = 1
  private var identificationFailures = 0
  private var blockedMove: (id: String, token: UUID)?
  private struct RecoveryAttempt {
    let action: Recovery
    let intent: UUID
    var refused = false
  }
  private var recovering = [UUID: RecoveryAttempt]()
  private var failedRetries = Set<UUID>()
  // The stopped changes that a person retried or discarded.
  private var recovered = Set<UUID>()
  // The IMAP head whose provider change is being sent. Its saved attempt is not a stopped change.
  private var sending: String?
  // The queue has its turn. No destination is read before it stops.
  private var draining = false
  // Folders that this app moved mail into since they were last read.
  private var movedInto = Set<String>()
  // Those whose read has not begun.
  private var awaitingRead = Set<String>()
  // Folders whose history has to be read for mail that moved there, and those being read now.
  private var historyDue = Set<String>()
  private(set) var readingHistory = Set<String>()
  private let watches = WaitLine()
  public private(set) var searchLimited = false
  // A search that last looked before this revision can have missed a change: saved mail was listed
  // afresh because its history had expired, its changes were folded into history, or no history
  // was there to keep them yet.
  private var followable = 0
  var roles: GraphReader.Roles = [:]
  private var failedFolders = Set<String>()
  // A pilot's scripted provider answers no listing or history, so its seeded views stand in.
  private let readsOpenedViews: Bool
  private let categoryEdits = WaitLine()
  // Message Categories, saved apart from the mailbox document. Nil until they are read.
  var assignments: (revision: Int, value: CategoryAssignments)?
  let assignmentChanges = WaitLine()
  // This connection's Snoozes, in the Product Account's own document. No revision until it is read.
  var snoozes: (revision: Int, value: [ThreadSnooze]) = (-1, [])
  /// Why they could not be read last. The ones before stay in force.
  var snoozeFailure: MailboxFailure?
  /// Changes that are being saved, oldest first, with the mail each was chosen for.
  var snoozeChanges = [(snooze: ThreadSnooze, state: InboxState?)]() {
    didSet {
      guard snoozeChanges.isEmpty else { return }
      for commit in awaitingSnoozes { commit.resume() }
      awaitingSnoozes = []
    }
  }
  private var awaitingSnoozes = [CheckedContinuation<Void, Never>]()
  var snoozeDue: Task<Void, Never>?
  /// Saved mail that is older than these Snoozes can have ended them.
  var snoozesUnexamined = false
  /// The snoozed Threads that a step of a synchronization knew. The next one asks about the others.
  var checkedSnoozes = Set<String>()
  // The saved mailbox whose mail was last compared with the Snoozes, and the document of those.
  var snoozesCompared = (mail: -1, snoozes: -1)
  var snoozeExamination: Task<Void, Never>?
  /// The Snoozes that they ended, until the Snooze document says so.
  var snoozesEnded = [ThreadSnooze]()
  // The account's badge, which counts this Inbox.
  nonisolated let snoozeObserver = Mutex<(@Sendable () -> Void)?>(nil)
  var categoryFailure: MailboxFailure?
  // New mail whose Category needs a body this device has not saved, and the history pages that
  // hold it, until another body is saved.
  var awaitingBody = Set<String>()
  private(set) var bodySaves = 0
  // Searches read the saved bodies in turn, so that no two decrypt the same one.
  nonisolated let textReads = WaitLine()
  // The bodies that are read now, without those that changed or left meanwhile.
  var readingTexts = Set<String>()
  nonisolated let savedTexts = SavedTexts()
  /// What searches have read of this saved body, until the mailbox locks or this session ends. Never
  /// copy the whole dictionary, or its keys, out of the lock: that would outlive a locked device.
  nonisolated func savedText(_ id: String) -> BodyText? {
    savedTexts.state.withLock { $0.texts[id] }
  }
  nonisolated var textIDs: Set<String> { savedTexts.state.withLock { Set($0.texts.keys) } }
  nonisolated var textsForgotten: Int { savedTexts.state.withLock { $0.forgotten } }
  nonisolated var textReadsEnded: Int { savedTexts.state.withLock { $0.ended } }
  // When the last synchronization ended, whose recent bodies are read until none is left or a read
  // failed.
  var bodiesDue: Int64?
  // The same instant, for the bodies opened until the next synchronization.
  private var selected: Int64?
  // The messages being opened, which nothing reads ahead.
  var opening = [String: Int]()
  var prefetching: (id: String, task: Task<BodyAhead, any Error>)?
  // The bodies read since the last commit that `endPrefetch` made.
  var prefetched = 0
  // Whether a body was saved ahead, or failed to be, since open searches last heard of any.
  var savesAhead = false
  var failedBodies = [String: Int]()
  // The previews taken from read messages, until a commit had the chance to save them.
  private var previews = [String: String]()
  // Previews that the published document lacks. It has none for rows outside the cached views,
  // such as search results and older mail. A preview in the document is as new or newer.
  private var unsavedPreviews = [String: String]()
  var searchedForMoves = Set<String>()
  var categorizing: Task<Void, Never>?
  var categorizeAgain = false
  // When each message this process has shown was received, and the last comparison with Private
  // Sync that read each message.
  var shown = [String: String]()
  var compared = [String: Int]()
  var comparisons = 0
  private var historyRun = GraphReader.HistoryRun()
  // A Microsoft folder is gone, but no commit has said so yet.
  private var lostFolder = false
  let owner: MailboxOwner
  let now: @Sendable () -> Int64
  private var windows: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
  private var shownViews = [UUID: MailboxSelection]()
  private let viewOpenings = WaitLine()
  private var bodyObservers = [UUID: @Sendable (Set<String>?) -> Void]()
  private var searches = [UUID: UUID]()
  // By window, or by subscription for one that no window opened.
  private var undoable = [UUID: Undo]()
  // Cross-provider moves this process completed, until their Undo is used or replaced.
  var moved = [UUID: Transfer.Moved]()
  private var undoInFlight = Set<UUID>()
  // Who hears of a second refusal, by the ID of the automatic read.
  // Several windows can claim the same read. Each hears of a refusal if its claim was saved.
  private var claimedReads = [String: [UUID: RefusalOrigin]]()
  // The claims under way that no document has shown as saved yet.
  private var claiming = Set<UUID>()
  // Each message's automatic reads that were refused, until a person here sets its read state.
  private var refusedReads = [String: Set<String>]()
  private(set) var published: InboxState?
  private(set) var latest = (revision: -1, cacheOnly: false, publication: 0)
  /// The last revision this worker published to its windows.
  var savedRevision: Int { latest.revision }
  private var commits = 0
  private(set) var awaitingCommit = [CheckedContinuation<Void, Never>]()
  /// Whether this worker published a change after `revision`. Without one, a commit under way decides
  /// first, because it is saved before it is published, or fails. A cancelled caller does not wait for it.
  func published(after revision: Int) async -> Bool {
    while latest.revision <= revision, commits > 0, !Task.isCancelled {
      await withTaskCancellationHandler {
        await withCheckedContinuation { awaitingCommit.append($0) }
      } onCancel: {
        Task { await resumeAwaiting() }
      }
    }
    return latest.revision > revision
  }
  /// Each one looks again whether it still has to wait.
  private func resumeAwaiting() {
    for waiting in awaitingCommit { waiting.resume() }
    awaitingCommit = []
  }
  let reads = ReadScheduler()
  var gmail: GmailReader {
    get throws {
      guard graph == nil, imap == nil, let transport = mailbox as? any GmailTransport else {
        throw MailboxFailure.invalidated
      }
      try checkGmailLimit()
      let admitted = AdmittedGmail(base: transport, waits: waits, now: now)
      return GmailReader(transport: admitted, reads: reads)
    }
  }
  let waits: GmailWaits
  private var gmailPause: (until: Int64?, retryAt: Int64, id: UUID)? { waits[scope].pause }

  func checkGmailLimit(automatic: Bool = false) throws {
    if let pause = gmailPause, automatic || pause.until != nil, now() < pause.retryAt {
      throw MailboxFailure.gmailLimit(until: pause.until)
    }
  }

  private func pauseGmail(until: Int64?) { waits.pause(scope, until: until, at: now()) }

  private func endGmailPause(_ previous: UUID?) { waits.end(scope, previous) }

  private func removeUnsentAttempt(of head: Pending) async throws {
    try await update { state in
      try requireHead(head, state)
      state.pending?[0].attempts.removeLast()
    }
  }

  private func queueRequest<Value: Sendable>(
    prepared: Pending? = nil, _ operation: @Sendable (GmailReader) async throws -> Value
  ) async throws -> Value {
    let reader: GmailReader
    let previous = gmailPause?.id
    do {
      try checkGmailLimit(automatic: true)
      reader = try gmail
    } catch {
      // Another request can pause Gmail while we persist an attempt. Only
      // undo that exact attempt before submission, never an uncertain write.
      if let prepared { try await removeUnsentAttempt(of: prepared) }
      throw error
    }
    let retryingAuthorization = syncFailure == .authorizationRequired
    do {
      let value = try await operation(reader)
      if previous != nil || retryingAuthorization {
        endGmailPause(previous)
        if retryingAuthorization && syncFailure == .authorizationRequired { syncFailure = nil }
        if !windows.isEmpty { _ = await savedInbox() }
      }
      return value
    } catch MailboxFailure.authorizationRequired {
      endGmailPause(previous)
      await needsAuthorization()
      throw MailboxFailure.authorizationRequired
    } catch MailboxFailure.gmailLimit(let until) {
      waits.limited(scope, .queue)
      pauseGmail(until: until)
      if !windows.isEmpty { _ = await savedInbox() }
      throw MailboxFailure.gmailLimit(until: until)
    }
  }

  var reportedFailure: MailboxFailure? {
    if let gmailPause { return .gmailLimit(until: gmailPause.until) }
    return syncFailure ?? backfillFailure
  }

  // Only the initiating window consumes a permanent refusal. The queue
  // may settle during a background reconnect, after the action returned.
  struct RefusalOrigin: Sendable {
    let subscription: UUID?
    let report: (@Sendable () -> Void)?
    // Trashing a copy that is already gone leaves nothing to report.
    var ignoresGone = false
    // The window's change that this one is part of.
    var change: UUID?
    var others = [RefusalOrigin]()
  }
  var changeOrigins = [UUID: RefusalOrigin]()
  /// The windows' changes that a person discarded part of, also when they have no Undo.
  private(set) var reducedChanges = Set<UUID>()
  // Changes that may be saved while their Undo and origin are not known yet. The queue stops at
  // them, and whoever made them sends it again.
  private var unconfirmed = Set<UUID>()
  // Those whose save got no reply, and which storage could not show right after it. Each has the
  // revision that it was saved over.
  private var unanswerable = [UUID: Int]()
  private var refusals = Set<UUID>()
  // Who queued each cross-provider move, by the move's ID.
  var transferOrigins = [UUID: RefusalOrigin]()

  func takeRefusal(in inbox: Inbox) -> Bool { refusals.remove(inbox.id) != nil }

  private func forgetGone(_ id: UUID) {
    if changeOrigins[id]?.ignoresGone == true { changeOrigins[id] = nil }
  }

  // The provider refused this change, the person discarded it, or another client had already moved
  // or deleted the message. Undo leaves it where it is and still returns the others.
  private func excludeFromUndo(_ id: UUID, discarded: Bool = false) {
    for (window, undo) in undoable where undo.items.contains(where: { $0.id == id }) {
      undoable[window]?.items.removeAll { $0.id == id }
      if discarded { undoable[window]?.discarded = true }
    }
  }

  /// How a commit ends a queued change: with a refusal to report, or only without its Undo.
  private struct Ending {
    var rejection: UUID?
    var absent = false
    var excluded: (id: UUID, discarded: Bool)?
    var change: UUID? { rejection ?? excluded?.id }
  }
  // The commits that end a change and have no reply yet, each with the revision that it replaces.
  private var unanswered = [UUID: (base: Int, ending: Ending)]()

  // The changes with someone to hear of a refusal that a commit queues, each with the revision that
  // the commit replaces. Only a later document shows whether it was saved.
  private var queuedOver = [UUID: Int]()

  private func end(_ ending: Ending) {
    if let rejection = ending.rejection {
      // The rest of its Thread keeps its Undo.
      if ending.absent { excludeFromUndo(rejection) }
      rejected = rejection
    }
    // Windows check their Undo as soon as they hear of this commit.
    if let (id, discarded) = ending.excluded {
      if discarded, let change = changeOrigins[id]?.change { reducedChanges.insert(change) }
      excludeFromUndo(id, discarded: discarded)
    }
  }

  private func ended(in state: InboxState) -> [UUID] { state.imap?.endings ?? state.endings ?? [] }

  /// A later document names the commits that were saved, also when others have followed them. Each
  /// ending counts once, whether a read or the reply comes first. The queue names the saved claims.
  private func settleUnanswered(_ document: MailboxDocument, _ state: InboxState) {
    if !claiming.isEmpty {
      claiming.subtract((state.pending ?? []).flatMap { $0.claims ?? [] })
      claiming.subtract((state.imap?.pending ?? []).flatMap { $0.claims ?? [] })
    }
    for (save, commit) in unanswered where commit.base < document.revision.number {
      unanswered[save] = nil
      if ended(in: state).contains(save) { end(commit.ending) }
    }
  }

  /// Whether nothing of the change is left for its Undo, which other mailboxes can still have, and
  /// whether the person discarded any of it.
  func exclusions(of undo: Undo, in inbox: Inbox) -> (all: Bool, discarded: Bool) {
    guard let current = undoable[inbox.undo], current.id == undo.id else { return (false, false) }
    return (current.items.isEmpty, current.discarded)
  }

  var rejected: UUID? {
    didSet {
      if let rejected {
        if let token = recovering.first(where: { $0.value.intent == rejected })?.key {
          recovering[token]?.refused = true
        }
        if let first = changeOrigins.removeValue(forKey: rejected) {
          for origin in [first] + first.others {
            if let report = origin.report {
              report()
            } else if let window = origin.subscription, windows[window] != nil {
              refusals.insert(window)
            }
          }
        }
        // Without `report`, a list that has since closed hands the refusal to the ones open now.
        if let origin = transferOrigins.removeValue(forKey: rejected) {
          if let report = origin.report {
            report()
          } else if let window = origin.subscription, windows[window] != nil {
            refusals.insert(window)
          } else {
            refusals.formUnion(windows.keys)
          }
        }
        excludeFromUndo(rejected)
      }
    }
  }
  private(set) var paused = false {
    didSet { if !paused { backfillFailure = nil } }
  }
  private let stopped = Mutex(false)
  /// Whether history stopped at a failure or an expired page. It then waits for a person or a poll,
  /// also in the next account runtime.
  nonisolated var historyStopped: Bool {
    get { stopped.withLock { $0 } }
    set { stopped.withLock { $0 = newValue } }
  }
  private(set) var refreshing = false
  /// Whether a runtime has asked this mailbox for changes.
  private(set) var asked = false
  private var syncFailure: MailboxFailure?
  private var backfillFailure: MailboxFailure?
  private let arrived: @Sendable ([InboxMessage]) async -> Void
  /// Nil leaves the Mail Rules, and the mail that waits for them, to another worker.
  private let rules: (@Sendable () async throws -> [MailRule])?

  public init(
    mailbox: some MailboxStore, profile: String, quarantined: Bool = false,
    arrived: @escaping @Sendable ([InboxMessage]) async -> Void = { _ in },
    rules: (@Sendable () async throws -> [MailRule])? = nil,
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
    waits: GmailWaits = GmailWaits(), transferPeer: Bool = true, readsOpenedViews: Bool = true
  ) {
    self.waits = waits
    self.mailbox = mailbox
    self.quarantined = quarantined
    self.readsOpenedViews = readsOpenedViews
    if let transport = mailbox as? any GraphTransport, transport.isMicrosoft {
      graph = GraphReader(transport: transport, reads: reads)
    } else {
      graph = nil
    }
    if let transport = mailbox as? any IMAPTransport, transport.isIMAP {
      imap = IMAPReader(transport: transport)
    } else {
      imap = nil
    }
    hasGmailArchive =
      graph == nil && imap == nil
      && (mailbox is any GmailTransport || mailbox is any GmailHistoryStore)
    provider = graph != nil ? "microsoft-graph" : imap != nil ? "imap" : "gmail"
    scope = mailbox.scope
    owner = MailboxOwner(scope, profile: profile)
    self.now = now
    self.arrived = arrived
    self.rules = rules
    // Any operation on the connection can be the first to find that this device has no access.
    (mailbox as? any AccessLossSource)?.onAccessLost { [savedTexts] in savedTexts.forget() }
    if takesCopies && transferPeer { TransferPeers.shared.add(self) }
  }

  public func open(profile: String) async throws -> Inbox {
    try await open(profile: profile, undo: nil)
  }

  /// A search opens it `locally`: its first list waits for no server, and its next read asks.
  func open(profile: String, undo: WindowUndo?, locally: Bool = false) async throws -> Inbox {
    guard profile == owner.profile else { throw MailboxFailure.invalidated }
    await loadCategories()
    await loadSnoozes()
    let (document, state) = try await read(displayOnly: true, locally: locally)
    try Task.checkCancellation()
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
    windows[id] = continuation
    continuation.onTermination = { [weak self] _ in Task { await self?.close(id) } }
    publish(state, revision: document.revision, cacheOnly: document.cacheOnly)
    return Inbox(id: id, undo: undo?.id ?? id, snapshots: stream)
  }

  func coverage(_ state: InboxState, cacheOnly: Bool, view: MailboxSelection = .inboxes)
    -> MailboxProjection.Coverage
  {
    let choices = imap?.transport.imapChoices ?? [:]
    var result = MailboxProjection.Coverage(scope: scope)
    result.folders = state.route(view, roles: Set(roles.values), choices: choices)
    if case .folder(_, let requested) = view {
      result.dropped = result.folders.first?.utf8.elementsEqual(requested.utf8) != true
    }
    result.cacheOnly = cacheOnly
    if let imapState = state.imap {
      if imapState.capabilities?.moves == true {
        result.destinations = imapState.folders.resolving(choices).filter(\.selectable).map {
          GmailLabel(id: $0.name, name: $0.name)
        }
      }
    } else {
      result.destinations = state.labels ?? []
      result.takesLabels = !state.isGraph
    }
    if state.movesAtOnce {
      result.ruleFolders = result.destinations.filter { state.takes($0.id, choices: choices) }
    }
    result.sectionFolders = sectionFolders(state, choices: choices)
    result.unread["INBOX"] = inbox(state).count { $0.unread }
    if state.imap == nil {
      // Gmail's local Archive has no count, as Favorites' Archive has none.
      for view in state.views ?? []
      where !["ALL_MAIL", "SPAM", "TRASH", "ARCHIVED"].contains(view.label) {
        result.unread[view.label] = view.messages.map(state.project).count {
          $0.unread && $0.inView(view.label) && !state.moving($0.id)
        }
      }
    }
    result.graph = state.isGraph
    result.pending =
      (state.imap?.pending?.count ?? state.pending?.count ?? 0) + (state.transfers?.count ?? 0)
    for change in state.pending ?? [] {
      if let read = change.ruleRead { result.reads[change.message.id] = read }
    }
    for change in state.imap?.pending ?? [] {
      if let read = change.ruleRead { result.reads[change.message.id] = read }
    }
    for read in state.pending ?? [] where read.silent && read.action.kind == .read {
      result.reads[read.message.id] = read.id.uuidString
    }
    for read in state.imap?.pending ?? [] where read.silent && read.action.kind == .read {
      result.reads[read.message.id] = read.id
    }
    result.changes = blockedChanges(state)
    result.failedFolders = failedFolders
    result.paused = paused || gmailPause != nil
    result.refreshing = refreshing
    result.syncFailure = reportedFailure
    result.limits = waits[scope].limits.count
    let synchronizedAt =
      state.imap.map { $0.cache("INBOX")?.synchronizedAt } ?? state.synchronizedAt
    result.synchronizedAt = synchronizedAt.flatMap {
      try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
    }
    result.categoryFailure = categoryFailure
    result.snoozeFailure = snoozeFailure
    result.missesSnoozes = view == .snoozed && snoozeFailure != nil
    (result.canArchive, result.canTrash, result.canSpam, result.canRestore) = moves(state.imap)
    result.rulesArchive =
      result.canArchive && state.movesAtOnce
      && state.imap?.folders.unique("archive").map { state.takes($0, choices: choices) } != false
    if let folders = state.imap?.folders.resolving(choices) {
      // Some servers give the Inbox itself one of these roles.
      for folder in folders where folder.name != "INBOX" && !folder.roles.contains("drafts") {
        if folder.removal == "trash" { result.removedFolders[folder.name] = .trash }
        if folder.removal == "junk" { result.removedFolders[folder.name] = .spam }
      }
      result.draftFolders = Set(
        folders.filter { $0.name != "INBOX" && $0.roles.contains("drafts") }.map(\.name))
      result.protectedFolders = Set(
        folders.filter {
          $0.roles.contains("trash") || $0.roles.contains("junk") || $0.roles.contains("drafts")
        }.map(\.name))
      result.virtualFolders = Set(
        folders.filter { $0.roles.contains("all") || $0.roles.contains("flagged") }.map(\.name))
    }
    result.measure(state)
    return result
  }

  private func sectionFolders(_ state: InboxState, choices: [String: String]) -> [GmailLabel] {
    guard let folders = state.imap?.folders.resolving(choices) else { return state.labels ?? [] }
    // Favorites lists these. All Mail lists many folders, and none when one is the server's \All.
    let unified = [MailboxSelection.Role.sent, .archive, .spam, .trash].flatMap {
      state.route(.unified($0), roles: [], choices: choices)
    }
    return folders.filter { folder in
      folder.selectable && folder.name != "INBOX"
        && !unified.contains { $0.utf8.elementsEqual(folder.name.utf8) }
    }
    .map { GmailLabel(id: $0.name, name: $0.name) }
  }

  /// The coverage of saved mail that cannot be read. Gmail's wait still holds behind the failure.
  func unreadable(_ error: any Error) -> MailboxProjection.Coverage {
    var status = MailboxProjection.Coverage(scope: scope)
    status.failure = error as? MailboxFailure ?? .unavailable
    status.syncFailure = reportedFailure
    status.limits = waits[scope].limits.count
    return status
  }

  /// Unread mail in the saved Inbox, or nil when it cannot be read.
  public func unreadInbox() async -> Int? { await savedInbox().unread }

  /// The same count without asking whether this device was removed. It changes no window.
  func unreadLocally() async -> Int? {
    if snoozes.revision < 0 { await loadSnoozes() }
    // Without the Snoozes, no count says what the Inbox has.
    if snoozes.revision < 0, snoozeFailure != nil { return nil }
    for _ in 0...1 {
      do {
        return inbox(try await read(displayOnly: true, locally: true).1).count { $0.unread }
      } catch MailboxFailure.conflict { continue } catch { return nil }
    }
    return nil
  }

  /// What a sidebar shows for the mailbox, from saved mail.
  package func savedCoverage() async -> MailboxProjection.Coverage { await savedInbox().coverage }

  func savedInbox() async -> (coverage: MailboxProjection.Coverage, unread: Int?) {
    // A push can count this mailbox before anything opened it.
    if snoozes.revision < 0 { await loadSnoozes() }
    do {
      let (base, state): (MailboxDocument, InboxState)
      do { (base, state) = try await read(displayOnly: true) } catch MailboxFailure.conflict {
        (base, state) = try await read(displayOnly: true)
      }
      let status = coverage(state, cacheOnly: base.cacheOnly)
      if !windows.isEmpty {
        publish(state, revision: base.revision, cacheOnly: base.cacheOnly, status: status)
      }
      // Without the Snoozes, no count says what the Inbox has.
      if snoozes.revision < 0, snoozeFailure != nil { return (status, nil) }
      return (status, inbox(state).count { $0.unread })
    } catch {
      // A scheduled read can lose protected storage after a window opened.
      // Withdraw its rows, even when no new revision could be committed.
      let status = unreadable(error)
      if status.failure != .cancelled && status.failure != .conflict && !windows.isEmpty {
        let revision = MailboxRevision(scope: scope, number: latest.revision)
        publish(.init(checkpoint: .init()), revision: revision, cacheOnly: true, status: status)
      }
      return (status, nil)
    }
  }

  func notification(_ action: RefreshCoordinator.Action, message: String) async throws {
    if let graph, roles.isEmpty, action == .archive {
      // The only provider request here. Every later failure is the saved mailbox's.
      do { roles = try await graph.discover() } catch MailboxFailure.unavailable {
        throw SessionFailure.offline
      }
    }
    let inbox = try await open(profile: owner.profile)
    defer { close(inbox) }
    var iterator = inbox.snapshots.makeAsyncIterator()
    guard let snapshot = await iterator.next(), !snapshot.cacheOnly,
      let row = snapshot.rows.first(where: { $0.message.id == message })
    else { throw MailboxFailure.invalidated }
    try Task.checkCancellation()
    try await organize(action == .archive ? .archive : .read, row, in: inbox)
  }

  public func close(_ inbox: Inbox) { close(inbox.id) }

  private func close(_ id: UUID) {
    refusals.remove(id)
    shownViews[id] = nil
    bodyObservers[id] = nil
    searches[id] = nil
    undoable[id] = nil
    // Ending the stream closes the window once more.
    guard let window = windows.removeValue(forKey: id) else { return }
    window.finish()
    if windows.isEmpty, published?.saves(previews) == false { Task { await savePreviews() } }
  }

  func forgetUndo(of window: UUID) { undoable[window] = nil }

  /// `changed` gets the messages whose saved bodies are gone, or nil when any body can have changed.
  func observeBodies(in inbox: Inbox, changed: @escaping @Sendable (Set<String>?) -> Void) {
    if windows[inbox.id] != nil { bodyObservers[inbox.id] = changed }
  }

  /// A reader can also complete a saved body whose text was final until then.
  func bodiesChanged(replacing id: String? = nil) {
    savesAhead = false
    awaitingBody = []
    bodySaves += 1
    savedTexts.state.withLock { saved in
      saved.texts = saved.texts.filter { $0.value.isFinal }
    }
    if let id { forgetText(of: id) }
    // Admission may evict other bodies, also of other mailboxes, without changing a revision.
    bodiesEvicted()
    for other in TransferPeers.shared.others(than: self) { Task { await other.bodiesEvicted() } }
  }

  /// Open searches list the saved bodies again, and forget the text of those that are gone.
  private func bodiesEvicted() {
    for changed in bodyObservers.values { changed(nil) }
  }

  /// A read found no saved body for these messages. What is known of the others stays, so that a
  /// search that cannot list the saved bodies does not read them all again.
  func bodiesGone(_ ids: Set<String>) {
    guard !ids.isEmpty else { return }
    for changed in bodyObservers.values { changed(ids) }
  }

  /// The body was saved again. A read that is still running does not keep its earlier text.
  func forgetText(of id: String) {
    savedTexts.state.withLock { $0.texts[id] = nil }
    readingTexts.remove(id)
  }

  /// The person cleared the downloaded copies, which changes no mailbox revision.
  public func downloadsCleared() {
    forgetTexts()
    // The first list after this then leaves out the bodies of all mailboxes.
    BodyWrites.add(in: scope.account)
    bodiesChanged()
  }

  /// Ends the reads of bodies that are still running, which keep none of them.
  nonisolated func forgetTexts() {
    savedTexts.state.withLock { $0 = ([:], [:], $0.forgotten + 1, $0.ended + 1) }
  }

  /// Of these messages, the cache holds only the bodies in `saved`. A read that is still running
  /// does not bring back another.
  func keepTexts(of saved: Set<String>, among ids: [String]) {
    let gone = Set(ids).subtracting(saved)
    savedTexts.state.withLock { saved in
      saved.texts = saved.texts.filter { !gone.contains($0.key) }
    }
    readingTexts.subtract(gone)
  }

  func keepTexts(where keeps: (BodyText) -> Bool) {
    savedTexts.state.withLock { saved in saved.texts = saved.texts.filter { keeps($1) } }
  }

  /// Holds the bodies of a batch where a lock can drop them, until each is taken.
  func hold(_ bodies: [String: CachedBody], unlessForgottenSince forgotten: Int) {
    savedTexts.state.withLock { if $0.forgotten == forgotten { $0.unread = bodies } }
  }

  func takeBody(_ id: String) -> CachedBody? {
    savedTexts.state.withLock { $0.unread.removeValue(forKey: id) }
  }

  /// Returns false when they were forgotten after `forgotten` was read, and then keeps none.
  func keep(_ read: [String: BodyText], unlessForgottenSince forgotten: Int) -> Bool {
    savedTexts.state.withLock { saved in
      guard saved.forgotten == forgotten else { return false }
      saved.texts.merge(read) { $1 }
      return true
    }
  }

  func validateScan(_ base: MailboxDocument, locally: Bool = false) async throws {
    // Display-only reads suppress a previous Profile's pending operations.
    let fresh = try await read(displayOnly: true, locally: locally).0
    guard fresh.revision == base.revision, fresh.cacheOnly == base.cacheOnly else {
      throw MailboxFailure.conflict
    }
  }

  func savedState(
    _ view: MailboxSelection, in inbox: Inbox, locally: Bool = false
  ) async throws -> (MailboxDocument, InboxState, MailboxProjection.Coverage) {
    let (base, state) = try await read(displayOnly: true, locally: locally)
    guard windows[inbox.id] != nil else { throw MailboxFailure.invalidated }
    // Another process can have saved newer mail, which no window lists before the server's check.
    if !locally, latest.revision != base.revision.number || latest.cacheOnly != base.cacheOnly {
      publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
    }
    let coverage = coverage(state, cacheOnly: base.cacheOnly, view: view)
    if coverage.dropped && base.document == nil { throw MailboxFailure.unavailable }
    return (base, state, coverage)
  }

  func moves(_ state: IMAPState?) -> (archive: Bool, trash: Bool, spam: Bool, inbox: Bool) {
    guard let state else {
      guard graph != nil else { return (true, true, true, true) }
      return (
        roles.values.contains("ARCHIVE"), roles.values.contains("TRASH"),
        roles.values.contains("SPAM"), roles.values.contains("INBOX")
      )
    }
    guard state.capabilities?.moves == true else {
      return (false, false, false, false)
    }
    let folders = state.folders.resolving(imap?.transport.imapChoices ?? [:])
    return (
      folders.unique("archive") != nil, folders.unique("trash") != nil,
      folders.unique("junk") != nil,
      folders.contains { $0.selectable && $0.name == "INBOX" && !$0.roles.contains("drafts") }
    )
  }

  func publish(
    _ state: InboxState, revision: MailboxRevision, cacheOnly: Bool,
    status: MailboxProjection.Coverage? = nil
  ) {
    guard revision.number >= latest.revision else { return }
    let state = claimingSnoozed(state)
    let isNewer = revision.number > latest.revision
    latest = (revision.number, cacheOnly, latest.publication + 1)
    if isNewer { resumeAwaiting() }
    let visible = inbox(state), snoozed = snoozed(in: state)
    let progress = status ?? coverage(state, cacheOnly: cacheOnly)
    let folderState = state.imap
    // Another process can have taken the message out of the cached views.
    unsavedPreviews.merge(published?.previews ?? [:]) { newer, _ in newer }
    if progress.failure == nil {
      published = state
      // The same document again can still lack what the commit under way takes from it.
      if isNewer { unsavedPreviews = unsavedPreviews.filter { state.previews?[$0.key] == nil } }
      if !changeOrigins.isEmpty {
        let active = Set(queued(state))
        // An ending that is still undecided can turn out to be a refusal.
        changeOrigins = changeOrigins.filter { change, _ in
          active.contains(change) || unanswered.values.contains { $0.ending.change == change }
            || (queuedOver[change] ?? -1) >= revision.number
        }
        queuedOver = queuedOver.filter { $0.value >= revision.number }
      }
      failedRetries.formIntersection(progress.changes.map(\.token))
    } else {
      // Withdraw unreadable mail. The empty placeholder cannot tell us which actions settled.
      published = nil
    }
    var imapRoles = [String: String]()
    let resolved = folderState?.folders.resolving(imap?.transport.imapChoices ?? [:])
    for role in ["archive", "trash", "junk", "sent", "drafts"] {
      imapRoles[role] = resolved?.unique(role)
    }
    let inbox = folderState.map { ($0.cache("INBOX")?.messages ?? []) + ($0.snoozedMail ?? []) }
    for (id, window) in windows {
      window.yield(
        Snapshot(
          revision: revision, publication: latest.publication,
          rows: visible.map { row in
            listed(Row(window: id, message: row, imap: inbox?.first { $0.id == row.id }), [:])
          },
          snoozed: snoozed, pending: progress.pending,
          blocked: progress.changes.first?.token,
          rejected: rejected, labels: state.labels ?? [],
          labelsLimited: state.labelsLimited == true, graphRoles: Set(roles.values),
          imapRoles: imapRoles, imap: folderState,
          canMove: folderState?.capabilities?.moves ?? (imap == nil),
          canArchive: progress.canArchive, canTrash: progress.canTrash, coverage: progress))
    }
    if snoozesUnexamined { Task { await examineSnoozes() } }
  }

  /// Nil when the mailbox cannot be read now. Throws only when this device was removed.
  func readable(locally: Bool = false) async throws -> (MailboxDocument, InboxState)? {
    do { return try await readAgain(locally: locally) } catch {
      if error as? MailboxFailure == .deviceRevoked { throw error }
      return nil
    }
  }

  /// Reads the mailbox again whenever a commit overtakes the read, so that another change saved
  /// meanwhile does not fail the caller.
  func readAgain(locally: Bool = false) async throws -> (MailboxDocument, InboxState) {
    var conflicts = 0
    while true {
      let started = latest.revision
      do { return try await read(locally: locally) } catch MailboxFailure.conflict
        where conflicts < 2 || latest.revision > started
      {
        // Commits such as a provider's replies can overtake the read many times.
        conflicts += 1
      }
    }
  }

  func read(displayOnly: Bool = false, locally: Bool = false) async throws -> (
    MailboxDocument, InboxState
  ) {
    guard scope.profile == nil || scope.profile == owner.profile else {
      throw MailboxFailure.invalidated
    }
    for _ in 0...2 {
      let start = latest.publication
      let document = try await locally ? mailbox.readLocally() : mailbox.read()
      guard document.revision.scope == scope else { throw MailboxFailure.invalidated }
      guard document.revision.number >= latest.revision else { throw MailboxFailure.conflict }
      // Availability can change without a commit. Recheck a read overtaken by reconnect.
      if start != latest.publication, document.revision.number == latest.revision,
        document.cacheOnly != latest.cacheOnly
      {
        continue
      }
      guard document.document != nil || document.revision.number == 0 else {
        throw MailboxFailure.unavailable
      }
      if imap != nil {
        var state = try IMAPState.decode(document.document)
        if state.pending?.contains(where: { $0.owner != owner }) == true
          || state.transfers?.contains(where: { $0.owner != owner }) == true
        {
          guard displayOnly, scope.profile == owner.profile else {
            throw MailboxFailure.invalidated
          }
          state.pending = nil
          state.transfers = nil
          return (
            MailboxDocument(revision: document.revision, document: nil, cacheOnly: true),
            state.snapshot()
          )
        }
        let saved = claimingSnoozed(state.snapshot())
        settleUnanswered(document, saved)
        return (document, saved)
      }
      var state = try InboxState.decode(document.document, owner: owner, graph: graph != nil)
      if state.pending?.contains(where: { $0.owner != owner }) == true
        || state.transfers?.contains(where: { $0.owner != owner }) == true
      {
        // Another device moved this connection. The new Profile can read the Inbox,
        // but never project, overwrite or send the previous Profile's pending actions.
        guard displayOnly, scope.profile == owner.profile else { throw MailboxFailure.invalidated }
        state.pending = nil
        state.transfers = nil
        return (MailboxDocument(revision: document.revision, document: nil, cacheOnly: true), state)
      }
      state = claimingSnoozed(state)
      settleUnanswered(document, state)
      return (document, state)
    }
    throw MailboxFailure.conflict
  }

  /// Publishes what `save` changes in the mailbox document itself, as the answer to an invitation
  /// does. Until then the other messages shown would belong to an older revision.
  func publishing<Value: Sendable>(
    _ save: @Sendable () async throws -> Value
  ) async throws -> Value {
    commits += 1
    defer { endCommit() }
    let value = try await save()
    _ = await savedInbox()
    return value
  }

  private func endCommit() {
    commits -= 1
    resumeAwaiting()
  }

  /// Nothing reads a draft ahead: its text can still change.
  func keepsPreview(_ message: InboxMessage) -> Bool {
    message.isDraft || graph != nil && message.isLegacySentDraft
  }

  /// Lists a read message with the text its reader shows. A provider's own preview also has the
  /// text that the sender hid. An entry that repeats the listed preview says the body was read.
  func adoptPreview(_ body: ReaderBody, of message: InboxMessage, ahead: Bool = false) {
    // A Microsoft draft keeps its ID when it is edited and sent, so its text could be out of date.
    let final = graph == nil || ahead ? !keepsPreview(message) : body.isDraft == false
    guard imap == nil, final else { return }
    let shown = body.preview
    // The row can still list the draft, whose preview says nothing about the sent text.
    let same =
      !message.isDraft && !message.preview.isEmpty && shown.hasPrefix(message.preview)
    let preview = same ? message.preview : shown
    let earlier = readerPreview(message.id)
    guard earlier != preview else { return }
    previews[message.id] = preview
    // Texts read ahead are listed several at a time.
    guard !ahead, preview != earlier ?? message.preview else { return }
    publishPreviews()
    bodiesEvicted()
  }

  /// No revision of its own: that would withdraw search rows from the reader that just opened.
  /// Every synchronization commits, and saves the previews.
  func publishPreviews() {
    guard let published else { return }
    publish(
      published, revision: MailboxRevision(scope: scope, number: latest.revision),
      cacheOnly: latest.cacheOnly)
  }

  /// Saves what no synchronization saved while a window was open.
  private func savePreviews() async {
    // After a failure, such as a locked store, the next commit saves them.
    try? await update(checking: { base in
      // A synchronization can have saved them first, also when it could not tell.
      let saved = try InboxState.decode(base.document, owner: owner, graph: graph != nil)
      if saved.saves(previews) { throw CancellationError() }
    }) { _ in }
  }

  /// Nil for a message whose provider preview is right, or whose body was not read.
  func readerPreview(_ id: String) -> String? {
    previews[id] ?? published?.previews?[id] ?? unsavedPreviews[id]
  }

  /// The messages whose saved bodies go with the commit of `next`.
  private func left(
    _ next: inout IMAPState, since earlier: IMAPState, expunged: Set<String> = [],
    files: [String: String]
  ) async -> Set<String> {
    guard let store = mailbox as? any IMAPBodyCache & GmailHistoryStore else { return [] }
    return await next.left(since: earlier, expunged: expunged, files: files, store: store)
  }

  /// Whether the saved mail names an IMAP message that a search found on the server. Otherwise
  /// nothing would remove its body, and one that stayed can be of a message that is gone.
  func lists(_ row: Row) async -> Bool {
    guard row.found, row.imap != nil, let state = published?.imap,
      let store = mailbox as? any GmailHistoryStore
    else { return true }
    return await !state.listed([row.message.id], store: store).isEmpty
  }

  private func forgetBodies(_ ids: Set<String>) {
    for id in ids { forgetText(of: id) }
    bodiesGone(ids)
  }

  /// The saved bodies of the IMAP messages that `left` names go with this commit. `settled` names the
  /// Gmail and Microsoft mail that was read or has left the Inbox, whose saved bodies stay.
  private func commit(
    _ state: InboxState, over base: MailboxDocument, files: [String: String]? = nil,
    left: Set<String> = [], settled: Set<String> = [], rejection: UUID? = nil, absent: Bool = false,
    excluded: (id: UUID, discarded: Bool)? = nil
  ) async throws {
    guard !base.cacheOnly else { throw MailboxFailure.unavailable }
    commits += 1
    defer { endCommit() }
    let aside = Set(state.imap?.aside.map(\.id) ?? [])
    var downloaded = Set<String>()
    if !aside.isEmpty, let imap = state.imap, let store = mailbox as? any GmailHistoryStore {
      // History can have read past a message that came below what it had read.
      downloaded = await imap.named(aside, files: files ?? [:], store: store)
    }
    // A Snooze that is being saved still reads the mail it was chosen for, and this could bring its
    // answer. Saving one asks no server.
    var compared: Int
    repeat {
      while !snoozeChanges.isEmpty {
        await withCheckedContinuation { awaitingSnoozes.append($0) }
      }
      compared = snoozes.revision
      await compareSnoozes(with: base)
    } while !snoozeChanges.isEmpty || snoozes.revision != compared
    var state = state
    if rules != nil {
      let before: InboxState
      if let published, latest.revision == base.revision.number {
        before = published
      } else if imap != nil {
        before = try IMAPState.decode(base.document).snapshot()
      } else {
        before = try InboxState.decode(base.document, owner: owner, graph: graph != nil)
      }
      let since = before.inboxRefreshed ?? before.ruleRun?.began
      let recent = since.map(Self.arrivalCutoff) ?? ""
      state.settle(leaving: before, left: settled, recent: recent)
      state.settleChanged(recent: recent)
    }
    let cached = state.cachedIDs
    let adopted = previews
    let known = unsavedPreviews.merging(state.previews ?? [:]) { $1 }.merging(adopted) { $1 }
    // A message that leaves the cached views can still be listed, such as in older mail. When a
    // newer document is published, this commit conflicts, and what it read can be old.
    if latest.revision <= base.revision.number { unsavedPreviews = known }
    if !known.isEmpty { state.previews = known.filter { cached.contains($0.key) } }
    for item in state.pending ?? [] { try state.validate(item.message) }
    try keepSnoozed(in: &state, over: base, downloaded: downloaded)
    answerSnoozes(in: &state, files: files ?? [:])
    defer {
      // One that came during the save was compared only with the mail before it.
      if snoozes.revision != compared {
        snoozesUnexamined = true
        Task { await examineSnoozes() }
      }
    }
    // An IMAP connection keeps its moves to other connections in its own document.
    var folderState = state.imap
    folderState?.transfers = state.transfers
    folderState?.snoozesAnswered = state.snoozesAnswered
    var left = left.union(folderState?.retired ?? [])
    folderState?.retired = []
    let dropped = aside.subtracting(folderState?.aside.map(\.id) ?? [])
    if !dropped.isEmpty, let folderState, let store = mailbox as? any GmailHistoryStore {
      left.formUnion(
        dropped.subtracting(await folderState.listed(dropped, files: files ?? [:], store: store)))
    }
    let ending = Ending(rejection: rejection, absent: absent, excluded: excluded)
    let save = UUID()
    if ending.change != nil {
      let endings: [UUID] = (folderState?.endings ?? state.endings ?? []).suffix(99) + [save]
      if folderState == nil { state.endings = endings } else { folderState?.endings = endings }
    }
    let text = try folderState?.encoded(over: base.document) ?? state.encoded(over: base.document)
    for change in queued(state) where changeOrigins[change] != nil {
      queuedOver[change] = base.revision.number
    }
    // Another read can find the save before its reply arrives.
    if ending.change != nil { unanswered[save] = (base.revision.number, ending) }
    let revision: MailboxRevision
    var cacheOnly = false
    do {
      let history = try files.map { files in
        guard let names = state.historyNames else { throw MailboxFailure.unavailable }
        return (segments: files, keep: names)
      }
      if !left.isEmpty, let cache = mailbox as? any IMAPBodyCache {
        revision = try await cache.commit(
          document: text, expectedRevision: base.revision, history: history, removing: left)
      } else if let history {
        guard let store = mailbox as? any GmailHistoryStore else {
          throw MailboxFailure.unavailable
        }
        revision = try await store.commit(
          document: text, expectedRevision: base.revision, segments: history.segments,
          keep: history.keep)
      } else {
        revision = try await mailbox.commit(document: text, expectedRevision: base.revision)
      }
    } catch {
      guard error as? MailboxFailure != .conflict else {
        unanswered[save] = nil
        throw error
      }
      // The bodies go before the document is saved, so they can be gone whatever became of it.
      forgetBodies(left)
      // The save can have gone through without its reply.
      let read = try await readable()
      if let saved = read?.0, saved.revision.number > base.revision.number, saved.document == text {
        (revision, cacheOnly) = (saved.revision, saved.cacheOnly)
      } else {
        // Windows show the change as queued until they hear that it was saved after all.
        if ending.change != nil, let (saved, state) = read {
          publish(state, revision: saved.revision, cacheOnly: saved.cacheOnly)
          // Others have saved since, and the read has already ended the change.
          if ended(in: state).contains(save) { return }
        }
        // Another save can have followed this one. It keeps what this one added to the queue.
        let added = unconfirmed.intersection(queued(state)).filter {
          base.document?.contains($0.uuidString) != true
        }
        if let (saved, state) = read, !added.isDisjoint(with: queued(state)) {
          publish(state, revision: saved.revision, cacheOnly: saved.cacheOnly)
          return
        }
        if !unsaved(read, over: base.revision.number) {
          for id in added { unanswerable[id] = base.revision.number }
        }
        throw error
      }
    }
    guard revision.scope == scope else { throw MailboxFailure.invalidated }
    // This compared what it changed of that mailbox, but not with Snoozes that came meanwhile.
    if snoozesCompared == (base.revision.number, compared) {
      snoozesCompared.mail = revision.number
    }
    forgetBodies(left)
    previews = previews.filter { adopted[$0.key] != $0.value }
    if unanswered.removeValue(forKey: save) != nil { end(ending) }
    // What was saved: an IMAP state shows its moves to other connections from its own document.
    publish(folderState?.snapshot() ?? state, revision: revision, cacheOnly: cacheOnly)
    // A later commit under way can have taken the message of later text out of the cached views.
    unsavedPreviews.merge(previews) { $1 }
    if state.snoozesAnswered != nil { Task { await saveEnds() } }
  }

  // Reapply just this transition to the winning document. Never replay a provider call.
  // `rejection` and `excluded` are read after `change`, which can decide them.
  func update<Value>(
    expectedRevision: Int? = nil, settling: IMAPState.Settlement? = nil,
    rejection: @autoclosure () -> UUID? = nil, absent: Bool = false,
    excluded: @autoclosure () -> (id: UUID, discarded: Bool)? = nil,
    checking check: (MailboxDocument) throws -> Void = { _ in },
    _ change: (inout InboxState) throws -> Value
  ) async throws -> Value {
    var conflicts = 0
    while true {
      let started = latest.revision
      do {
        var (base, state) = try await read()
        guard expectedRevision == nil || base.revision.number == expectedRevision else {
          throw MailboxFailure.invalidated
        }
        try check(base)
        let result = try change(&state)
        var files: [String: String]?
        if let settling, let store = mailbox as? any GmailHistoryStore {
          files = try await state.imap?.settleHistory(settling, store: store)
        }
        try await commit(
          state, over: base, files: files,
          left: settling.flatMap { $0.departed ? [$0.item.message.id] : nil } ?? [],
          rejection: rejection(), absent: absent || settling?.absent == true, excluded: excluded())
        return result
      } catch MailboxFailure.conflict where conflicts < 2 || latest.revision > started {
        // The replies to a long change can overtake this one many times.
        conflicts += 1
      }
    }
  }

  /// `acknowledged` is the revision of the reader's own last save. Its saves follow the row's
  /// revision without a gap, and this worker can publish each of them before the search follows it.
  func validate(_ row: Row, in inbox: Inbox, acknowledged: Int? = nil) throws {
    let listed = row.searchRevision ?? latest.revision
    guard row.window == inbox.id, windows[inbox.id] != nil,
      (listed...max(listed, acknowledged ?? listed)).contains(latest.revision),
      let published, row.current(in: published) != nil
    else { throw MailboxFailure.invalidated }
  }

  func bodyAccess(
    _ row: Row, in inbox: Inbox, acknowledged: Int? = nil, locally: Bool = false
  ) async throws -> (cacheOnly: Bool, admission: BodyAdmission?) {
    let (base, state) = try await read(displayOnly: true, locally: locally)
    try validate(row, in: inbox, acknowledged: acknowledged)
    guard row.current(in: state) != nil,
      row.searchRevision == nil || (acknowledged ?? row.searchRevision) == base.revision.number
    else { throw MailboxFailure.invalidated }
    return (
      base.cacheOnly,
      admission(
        for: row.searchRevision == nil ? nil : row.message, imap: row.imap, in: state,
        revision: base.revision)
    )
  }

  private func admission(
    for match: InboxMessage?, imap original: IMAPState.Message? = nil, in state: InboxState,
    revision: MailboxRevision
  ) -> BodyAdmission? {
    if let original, let imap = state.imap {
      // Its ID alone names an IMAP message. A window of an older app can lack its Message-ID.
      guard
        match == nil || imap.history?.contains(where: { $0.lists(original) }) == true
          || (imap.mailboxes.flatMap(\.cache.messages) + imap.aside).contains(where: {
            $0.id.utf8.elementsEqual(original.id.utf8)
          })
      else { return nil }
    } else if let match, !state.messages.contains(where: match.identifies),
      state.views?.contains(where: { $0.messages.contains(where: match.identifies) }) != true
    {
      return nil
    }
    let instant = now()
    return BodyAdmission(
      revision: revision, inbox: state.projected, selected: selected ?? instant, now: instant
    ) { [weak self] in await self?.bodiesChanged(replacing: $0) }
  }

  func needsAuthorization() async { await stop(.authorizationRequired) }

  /// Shows a failure that every other request would meet too, and stops history as well.
  func stop(_ failure: MailboxFailure) async {
    syncFailure = failure
    // Before the wait below, during which another runtime can take over.
    historyStopped = true
    if !windows.isEmpty { _ = await savedInbox() }
  }

  private func pauseGmailReads(until: Int64?) async {
    pauseGmail(until: until)
    if !windows.isEmpty { _ = await savedInbox() }
  }

  func gmailRead<Value: Sendable>(
    _ operation: @Sendable (GmailReader) async throws -> Value
  ) async throws -> Value {
    let reader = try gmail
    do { return try await operation(reader) } catch MailboxFailure.gmailLimit(let until) {
      await pauseGmailReads(until: until)
      throw MailboxFailure.gmailLimit(until: until)
    }
  }

  func downloadGmail(_ file: ReceivedAttachment, row: Row, in inbox: Inbox) async throws -> Data {
    try await BodyReads.shared.load(scope) {
      guard try await !self.bodyAccess(row, in: inbox).cacheOnly else {
        throw MailboxFailure.unavailable
      }
      return try await self.gmailRead { try await $0.download(file, message: row.message) }
    }
  }

  // The request belongs to this connection. A refresh may replace one subscriber's
  // row while another window is opening the same immutable Gmail message.
  // Text that is already `saved`, and a message that was just `read`, are not downloaded again.
  func gmailBody(_ message: InboxMessage, saved: CachedBody?, read ahead: GmailReader.Received?)
    async throws -> CachedBody
  {
    try Task.checkCancellation()
    guard mailbox is any GmailTransport, !latest.cacheOnly,
      try await !read(displayOnly: true).0.cacheOnly
    else { throw MailboxFailure.unavailable }
    var body = try await gmailRead {
      try await $0.body(message, saved: saved, read: ahead)
    }
    if case .gmailLimit(let until) = body.interruption { await pauseGmailReads(until: until) }
    try Task.checkCancellation()
    let (base, state) = try await read(displayOnly: true)
    guard !base.cacheOnly, !latest.cacheOnly, base.revision.number == latest.revision else {
      throw MailboxFailure.invalidated
    }
    // Another body can have taken the room of the saved copy meanwhile, or another window can have
    // saved one that lists fewer files.
    let stored =
      body.interruption == nil
      ? nil : try await CachedBody.read(mailbox, id: message.id, readOnly: true)
    var copy = body
    if let earlier = stored ?? saved {
      // A read with incomplete resources keeps those of an earlier copy.
      if body.interruption != nil {
        body.images = body.images ?? earlier.images
        // The invitation of that copy stays only if this read did not learn about one.
        body.keepsCalendar = body.calendar == nil && body.attachments == nil
        if body.keepsCalendar { body.calendar = earlier.calendar }
      }
      // Each client can recognize files that the other one missed.
      func adding(_ files: [ReceivedAttachment]?) -> [ReceivedAttachment]? {
        [stored, saved].reduce(files) { files, copy in
          guard let more = copy?.files ?? copy?.unconfirmed else { return files }
          let known = Set((files ?? []).map(\.locator))
          return (files ?? []) + more.filter { !known.contains($0.locator) }
        }
      }
      copy = body
      if let found = body.files {
        let files = adding(found)
        let complete =
          earlier.attachments != nil || body.attachments != nil || body.calendar != nil
        // The next open reads an invitation that did not load, as the earlier one can be out of date.
        if body.attachments == nil { copy.listed = files } else { copy.attachments = files }
        body.attachments = complete ? files : nil
        body.listed = complete ? nil : files
      } else {
        // This message has files that cannot be listed, so the earlier list may lack some.
        body.unconfirmed = adding(nil)
        copy = body
      }
    }
    if let store = mailbox as? any WritableBodyStore,
      let current = admission(for: message, in: state, revision: base.revision)
    {
      try await current.save(copy, in: store)
      guard !latest.cacheOnly else { throw MailboxFailure.invalidated }
    }
    return body
  }

  public func archive(_ row: Row, in inbox: Inbox) async throws -> Undo {
    guard row.message.inView("INBOX"), let undo = try await organize(.archive, row, in: inbox)
    else { throw MailboxFailure.invalidated }
    return undo
  }

  @discardableResult
  public func organize(_ action: GmailAction, _ row: Row, in inbox: Inbox) async throws -> Undo? {
    try await organize(action, rows: [row], in: inbox)
  }

  /// Storage did not say whether it saved a window's change.
  struct UnconfirmedChange: Error { let failure: MailboxFailure }

  /// Validate and append all intents against one document. Retrying a CAS never sends mail. A
  /// quiet change, as opening marks mail read, announces no refusal and keeps the latest Undo.
  /// `together` is a change that a person asked for on several messages. `part` is the window's change
  /// that this one belongs to.
  func organize(
    _ action: GmailAction, rows: [Row], in inbox: Inbox, acknowledged: Int? = nil,
    quiet: Bool = false, together: Bool = false, part: UUID? = nil,
    reportSpamFailure: (@Sendable () -> Void)? = nil
  ) async throws -> Undo? {
    guard let first = rows.first, Set(rows.map { $0.message.id }).count == rows.count,
      rows.allSatisfy({ $0.searchRevision == first.searchRevision })
    else { throw MailboxFailure.invalidated }
    for row in rows { try validate(row, in: inbox, acknowledged: acknowledged) }
    let change = Pending.Change(action)
    // Not Spam is the one move back to the Inbox with an Undo, which reports the mail as spam again.
    let notSpam = change.kind == .restore && change.remove == ["SPAM"]
    // These moves exclude Drafts and report a refusal to the window that asked.
    let reported = change.kind == .spam || change.kind == .restore
    let queued = rows.map { _ in UUID() }
    var items = [Undo.Item]()
    unconfirmed.formUnion(queued)
    defer {
      unconfirmed.subtract(queued)
      for id in queued { unanswerable[id] = nil }
    }
    do {
      try await update(expectedRevision: acknowledged ?? first.searchRevision) { state in
        items = []
        if graph != nil {
          guard change.graphValid else { throw MailboxFailure.invalidated }
          if let folder = change.destination {
            guard
              change.kind == .move
                ? state.labels?.contains(where: { $0.id == folder }) == true
                : roles.values.contains(folder)
            else { throw MailboxFailure.unavailable }
          }
        } else if imap == nil
          && (!change.valid || !change.custom.isSubset(of: (state.labels ?? []).map(\.id)))
        {
          throw MailboxFailure.invalidated
        }
        var folderState = state.imap
        var pending = state.pending ?? []
        for (row, id) in zip(rows, queued) {
          guard let message = row.current(in: state) else { throw MailboxFailure.invalidated }
          // A row without a revision can be older than this document, in which another window has
          // set the read state. The change then counts only the messages that still need it.
          guard
            !together || ![.read, .unread].contains(change.kind) || row.searchRevision != nil
              || row.unread(in: state) == row.message.unread
          else { throw MailboxFailure.invalidated }
          guard
            !reported
              || (!message.isDraft && !(state.isGraph && message.isLegacySentDraft))
          else { throw MailboxFailure.invalidated }
          if let original = row.imap {
            guard folderState != nil else { throw MailboxFailure.invalidated }
            try folderState?.enqueue(
              action, id: id, message: original, owner: owner,
              choices: imap?.transport.imapChoices ?? [:],
              protectingDraft: change.kind == .restore,
              folderRole: notSpam
                ? "junk" : change.kind == .restore && change.remove == ["TRASH"] ? "trash" : nil,
              quiet: quiet)
          } else {
            guard folderState == nil, change.kind != .archive || message.inView("INBOX")
            else { throw MailboxFailure.invalidated }
            try state.validate(message)
            pending.append(
              Pending(
                id: id, owner: owner, message: message, action: change, quiet: quiet ? true : nil,
                direct: change.kind == .restore && change.remove == ["TRASH"] ? true : nil))
          }
          if notSpam {
            items.append(Undo.Item(id: id, message: message, change: .init(.spam)))
          } else if change.kind == .spam
            || (message.inView("INBOX") && change.remove.contains("INBOX"))
            || (row.imap != nil && change.kind == .move)
          {
            let original =
              state.isGraph
              ? Array(
                message.labels.filter { $0 != "UNREAD" && !$0.hasPrefix("CATEGORY_") }.prefix(1))
              : change.remove.filter(message.labels.contains)
            guard !state.isGraph || !original.isEmpty else { throw MailboxFailure.invalidated }
            items.append(
              Undo.Item(
                id: id, message: message,
                change: .init(
                  kind: .restore, add: original,
                  remove: change.add.filter { !message.labels.contains($0) })))
          }
        }
        if let folderState { state = folderState.snapshot() } else { state.pending = pending }
      }
    } catch {
      // The change may be saved even if its reply was lost.
      let read = try await readable()
      // Another device can have sent some of it since.
      guard let (base, state) = read, !Set(queued).isDisjoint(with: self.queued(state)) else {
        if part != nil, let before = queued.lazy.compactMap({ self.unanswerable[$0] }).first,
          !unsaved(read, over: before)
        {
          throw UnconfirmedChange(failure: error as? MailboxFailure ?? .unavailable)
        }
        throw error
      }
      publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
    }
    if quiet { return nil }
    if [.read, .unread].contains(change.kind) {
      for row in rows { refusedReads[row.message.id] = nil }
    }
    undoable[inbox.undo] = nil
    // Another window can have changed the messages while this change waited for a lost reply.
    let pending = published?.pending ?? []
    if change.destination != nil {
      // A newer move supersedes a grouped restore if any of its messages moved again.
      let newer = Set(pending.drop { $0.id != queued.last }.dropFirst().map(\.id))
      let moved = Set(rows.map { $0.message.id })
      let relocations = published?.imap?.relocations
      undoable = undoable.filter { _, receipt in
        !receipt.items.contains { item in
          if newer.contains(item.id) { return false }
          if moved.contains(item.message.id) { return true }
          guard let target = relocations?.last(where: { $0.from == item.message.id })?.to else {
            return false
          }
          return moved.contains(target)
        }
      }
    }
    // No list shows the star, so a refusal would otherwise go unseen. So would one of many messages.
    // A move can have no Undo whose toast a refusal ends.
    let origin =
      reported || together || [.star, .unstar, .move].contains(change.kind)
      ? RefusalOrigin(
        subscription: inbox.id, report: reportSpamFailure,
        ignoresGone: together && change.kind == .trash, change: part) : nil
    if let origin {
      for id in queued { changeOrigins[id] = origin }
    }
    guard items.count == rows.count, windows[inbox.id] != nil || inbox.undo != inbox.id,
      !zip(rows, queued).contains(where: { pending.moves($0.message.id, after: $1) })
    else { return nil }
    let receipt = Undo(items: items, spam: reported)
    undoable[inbox.undo] = receipt
    return receipt
  }

  /// What Mark as Read found of a message's automatic read. `refused` left the message unread, and
  /// nobody here has set its read state since.
  enum ReadClaim { case claimed, refused, none }

  /// The person chose Mark as Read while the message's automatic read is still being sent. If the
  /// provider refuses that read, it is sent once more as the person's own, unless a later change
  /// already sets the read state. `report` hears of a second refusal. `shown` is the automatic read
  /// that the person's list showed, because only that one's refusal matters to them.
  func claimRead(
    _ message: String, in inbox: Inbox, shown: String? = nil, report: (@Sendable () -> Void)? = nil
  ) async throws -> ReadClaim {
    let token = UUID()
    func claim(_ state: inout InboxState) -> [String] {
      var ids = [String]()
      for i in (state.pending ?? []).indices {
        guard let read = state.pending?[i], read.silent, read.action.kind == .read,
          read.message.id == message
        else { continue }
        state.pending?[i].quiet = nil
        state.pending?[i].claimed = true
        state.pending?[i].claims = (read.claims ?? []) + [token]
        ids.append(read.id.uuidString)
      }
      for i in (state.imap?.pending ?? []).indices {
        guard let read = state.imap?.pending?[i], read.silent, read.action.kind == .read,
          read.message.id == message
        else { continue }
        state.imap?.pending?[i].quiet = nil
        state.imap?.pending?[i].claimed = true
        state.imap?.pending?[i].claims = (read.claims ?? []) + [token]
        ids.append(read.id)
      }
      return ids
    }
    var unclaimed: ReadClaim {
      shown.map { refusedReads[message]?.contains($0) == true } == true ? .refused : .none
    }
    guard var published, !claim(&published).isEmpty || published.claimRuleRead(message) else {
      return unclaimed
    }
    // The commit that settles the read sees the claim, or this one finds the read gone. That can be
    // before the reply to this one, so who hears of a refusal is known first.
    var asked = Set<String>()
    claiming.insert(token)
    defer { claiming.remove(token) }
    do {
      let claimed = try await update { state in
        let ids = claim(&state), sent = state.claimRuleRead(message)
        for id in ids {
          claimedReads[id, default: [:]][token] = .init(subscription: inbox.id, report: report)
        }
        asked.formUnion(ids)
        return sent || !ids.isEmpty
      }
      return claimed ? .claimed : unclaimed
    } catch {
      // The claim can be saved without its reply. The mailbox has then read it before the automatic
      // read settled, even if others have saved since.
      let read = try await readable()
      guard claiming.contains(token) else {
        if let (base, state) = read {
          publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
        }
        return .claimed
      }
      for id in asked { claimedReads[id]?[token] = nil }
      throw error
    }
  }

  /// Who hears if the read that a person made theirs is refused again. This is known before the save
  /// that sends it once more, because the reply to that save can be lost.
  private func claimOrigin(_ read: String, saved: [UUID]?) -> RefusalOrigin? {
    let claims = (saved ?? []).compactMap { claimedReads[read]?[$0] }
    guard var origin = claims.first else { return nil }
    origin.others = Array(claims.dropFirst())
    return origin
  }

  /// What this Undo can still return, or nil if that is nothing. Another device can have ended part
  /// of the change, and only the document says so.
  private func remaining(of id: UUID, in inbox: Inbox, _ state: InboxState) -> Undo? {
    if let imap = state.imap, let undo = undoable[inbox.undo], undo.id == id {
      for item in undo.items where imap.endedWithoutMove(item.id, original: item.message) {
        excludeFromUndo(item.id)
      }
    }
    guard let undo = undoable[inbox.undo], undo.id == id, !undo.items.isEmpty else { return nil }
    return undo
  }

  func permits(_ undo: Undo, in inbox: Inbox) async throws -> Bool {
    guard let (base, state) = try await readable(locally: true), !base.cacheOnly,
      !undoInFlight.contains(undo.id), let current = remaining(of: undo.id, in: inbox, state)
    else { return false }
    return current.items.allSatisfy {
      state.imap?.permits($0.id, original: $0.message) != false
        && !(state.pending ?? []).moves($0.message.id, after: $0.id)
    }
  }

  /// Returns how many messages it reverses. `report` hears of a permanent refusal, which can arrive
  /// after this list has closed. Without it, the list does.
  @discardableResult
  public func undo(
    _ undo: Undo, in inbox: Inbox, report: (@Sendable () -> Void)? = nil
  ) async throws -> Int {
    guard undoable[inbox.undo]?.id == undo.id, undoInFlight.insert(undo.id).inserted else {
      throw MailboxFailure.invalidated
    }
    defer { undoInFlight.remove(undo.id) }
    let undoID = undo.id
    var inverses = [UUID]()
    defer {
      unconfirmed.subtract(inverses)
      for id in inverses { unanswerable[id] = nil }
    }
    let count = try await update { state in
      guard let undo = remaining(of: undoID, in: inbox, state) else {
        throw MailboxFailure.invalidated
      }
      var ids = [UUID]()
      if var current = state.imap {
        for item in undo.items {
          if let id = try current.undo(
            item.id, original: item.message, owner: owner, spam: undo.spam,
            notSpam: item.change.kind == .spam)
          {
            ids.append(id)
          }
        }
        state = current.snapshot()
      } else {
        var pending = state.pending ?? []
        // A newer move can be saved before its window hears of it and ends this Undo.
        guard !undo.items.contains(where: { pending.moves($0.message.id, after: $0.id) }) else {
          throw MailboxFailure.invalidated
        }
        for item in undo.items {
          try state.validate(item.message)
          if let index = pending.firstIndex(where: {
            $0.id == item.id && [.spam, .restore].contains($0.action.kind) && $0.attempts.isEmpty
          }) {
            pending.remove(at: index)
            continue
          }
          let id = UUID()
          pending.append(
            Pending(
              id: id, owner: owner, message: item.message, action: item.change, undoes: item.id))
          ids.append(id)
        }
        state.pending = pending
      }
      inverses += ids
      unconfirmed.formUnion(ids)
      return undo.items.count
    }
    for id in inverses { changeOrigins[id] = .init(subscription: inbox.id, report: report) }
    if undoable[inbox.undo]?.id == undo.id { undoable[inbox.undo] = nil }
    return count
  }

  public enum Recovery: Sendable { case retry, discard }
  package struct RecoveryRefused: Error {}

  // A transfer can be stopped alongside the provider queue head. Keep their commands
  // separate, even when two windows are observing the same worker.
  private func blockedChanges(_ state: InboxState) -> [BlockedChange] {
    var changes = [BlockedChange]()
    func append(_ id: UUID, _ subject: String, _ operation: BlockedChange.Operation) {
      changes.append(
        BlockedChange(
          scope: scope, token: id, subject: subject, operation: operation,
          recovery: recovering[id]?.action, failed: failedRetries.contains(id)))
    }
    if let head = state.imap?.pending?.first, head.blocked, head.id != sending,
      let folder = head.action.destination
    {
      if blockedMove?.id != head.id { blockedMove = (head.id, UUID()) }
      guard let token = blockedMove?.token else { return [] }
      append(token, head.message.subject, .unconfirmed(from: head.message.folder, to: folder))
    } else {
      blockedMove = nil
    }
    if state.imap == nil, let head = state.pending?.first, head.count >= 5 {
      append(
        head.id, head.message.subject,
        head.action.kind == .archive ? .archive : .change(head.action.kind.rawValue))
    }
    for move in state.transfers ?? [] where move.isBlocked {
      let target = move.destination
      append(
        move.id, move.message.subject, .transfer(target.connection, target.epoch, target.folder))
    }
    return changes
  }

  func republish() {
    guard !windows.isEmpty, let published else { return }
    publish(
      published, revision: .init(scope: scope, number: latest.revision), cacheOnly: latest.cacheOnly
    )
  }

  public func recover(_ id: UUID, _ action: Recovery) async throws {
    guard recovering[id] == nil else { throw MailboxFailure.conflict }
    // IMAP exposes an opaque window token even when the intent's own ID is a UUID.
    let intent = blockedMove.flatMap { $0.token == id ? UUID(uuidString: $0.id) : nil }
    recovering[id] = .init(action: action, intent: intent ?? id)
    recovered.insert(intent ?? id)
    failedRetries.remove(id)
    republish()
    defer {
      recovering[id] = nil
      republish()
    }
    do {
      try await ActionQueue.shared.drain(self, recovery: (id, action))
    } catch MailboxFailure.deviceRevoked {
      throw MailboxFailure.deviceRevoked
    } catch {
      if recovering[id]?.refused == true { throw RecoveryRefused() }
      if action == .retry { failedRetries.insert(id) }
      throw error
    }
    // The original subscription may no longer exist. Report this command's
    // permanent refusal to its caller even if a later head was also refused.
    if recovering[id]?.refused == true { throw RecoveryRefused() }
  }

  /// Whether storage shows that nothing was saved over `revision`. A cached copy cannot tell, and a
  /// newer document can follow a change that was saved and has been sent since.
  private func unsaved(_ read: (MailboxDocument, InboxState)?, over revision: Int) -> Bool {
    guard let document = read?.0 else { return false }
    return !document.cacheOnly && document.revision.number <= revision
  }

  private func queued(_ state: InboxState) -> [UUID] {
    state.imap?.pending?.compactMap { UUID(uuidString: $0.id) } ?? state.pending?.map(\.id) ?? []
  }

  /// Whether a person settled this change, or does so now.
  func settled(_ change: UUID) -> Bool {
    guard recovered.contains(change), let published else { return false }
    return !queued(published).contains(change)
      || recovering.values.contains { $0.intent == change }
  }

  /// Why the queue stopped, and at which change.
  struct Stop {
    let failure: MailboxFailure
    let change: UUID?
  }

  /// One turn of the queue, which ends before a person can settle the change it stopped at.
  func attempt() async throws -> Stop? {
    do {
      try await drain(nil)
      return nil
    } catch MailboxFailure.deviceRevoked {
      throw MailboxFailure.deviceRevoked
    } catch {
      return Stop(
        failure: error as? MailboxFailure ?? .unavailable,
        change: published.flatMap { queued($0).first })
    }
  }

  /// Called by the connection after intake and on reconnect, including without a window.
  public func reconnect() async throws {
    try await ActionQueue.shared.drain(self)
  }

  /// Undo took a change out of the queue before its first attempt.
  struct Withdrawn: Error {}
  /// The person made the rule's read theirs before the rest of the rule was sent.
  private struct ReadClaimed: Error {}

  // A claim can be saved while its read is being sent.
  private nonisolated func requireHead(_ head: Pending, _ state: InboxState) throws {
    var first = state.pending?.first
    first?.quiet = head.quiet
    first?.claimed = head.claimed
    first?.claims = head.claims
    // The person can have claimed the Mark as Read that the rule sent before it.
    first?.rule = head.rule
    guard first != head else { return }
    if head.attempts.isEmpty, state.pending?.contains(where: { $0.id == head.id }) != true {
      throw Withdrawn()
    }
    throw MailboxFailure.invalidated
  }

  private nonisolated func requireHead(_ head: IMAPState.Intent, _ state: IMAPState) throws {
    var first = state.pending?.first
    first?.quiet = head.quiet
    first?.claimed = head.claimed
    first?.claims = head.claims
    // The person can have claimed the Mark as Read that the rule sent before it.
    first?.rule = head.rule
    guard first != head else { return }
    if head.attempts == 0, state.pending?.contains(where: { $0.id == head.id }) != true {
      throw Withdrawn()
    }
    throw MailboxFailure.conflict
  }

  /// Cancellation and a removed device end the work, whatever else went wrong.
  static func ends(_ error: any Error) -> Bool {
    error is CancellationError
      || (error as? MailboxFailure).map([.deviceRevoked, .cancelled].contains) == true
  }

  /// Undo can take a change out of the queue while its preparation fails, which is no failure.
  private func checkWithdrawn(
    after error: any Error, _ check: (InboxState) throws -> Void
  ) async throws {
    guard !Self.ends(error), let state = try await readable()?.1 else { return }
    do { try check(state) } catch let withdrawn as Withdrawn { throw withdrawn } catch {}
  }

  /// One turn of the queue.
  func drain(_ recovery: (UUID, Recovery)?) async throws {
    draining = true
    defer {
      draining = false
      readMovedInto()
    }
    do { return try await dispatch(recovery) } catch is Withdrawn {}
    // The rest of the queue is still to send. The moves to other connections had their attempt.
    while true {
      do { return try await dispatch(nil, transfers: false) } catch is Withdrawn {}
    }
  }

  private func dispatch(_ recovery: (UUID, Recovery)?, transfers: Bool = true) async throws {
    var recovery = recovery
    if let (id, action) = recovery {
      let (base, state) = try await readAgain()
      guard !base.cacheOnly else { throw MailboxFailure.unavailable }
      if let transfer = state.transfers?.first(where: { $0.id == id && $0.isBlocked }) {
        try await recoverTransfer(transfer, action)
        // Discard has no follow-up provider work. Another blocked action on
        // this connection must not turn a successful discard into a failure.
        if action == .discard { return }
        recovery = nil
      }
    } else if transfers {
      // A regular drain also picks up the Trash change queued by a successful copy.
      try await dispatchTransfers()
    }
    if let imap { return try await dispatchIMAP(imap, recovery) }
    // A manual retry authorizes one additional write, never a new automatic budget.
    while true {
      try Task.checkCancellation()
      let (base, state) = try await readAgain()
      publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
      if let (id, _) = recovery {
        guard !base.cacheOnly, let head = state.pending?.first, head.id == id, head.count >= 5
        else { throw MailboxFailure.invalidated }
      }
      guard !base.cacheOnly else { return }
      guard var head = state.pending?.first else {
        if waits[scope].unfinished.contains(.queue) { waits.settle(scope, .queue) }
        return
      }
      guard !unconfirmed.contains(head.id) else { return }
      // Before the message is read, so that a change made elsewhere during the wait counts.
      if (1..<5).contains(head.count), head.refused != true, recovery == nil {
        let delay = Int.random(in: 80...120) << (head.count - 1)
        try await Task.sleep(for: .milliseconds(delay))
      }
      var observed = state
      let undoSpam = head.action.kind == .restore && head.action.remove == ["SPAM"]
      let fromTrash = head.action.kind == .restore && head.action.remove == ["TRASH"]
      let protectsDraft =
        head.action.kind == .spam || undoSpam || fromTrash || head.rule != nil
      func membership(_ item: Pending, write: Bool = false) async throws
        -> (labels: [String], draft: Bool, version: String?)?
      {
        let change = write ? item.action : nil
        if let graph {
          return try await graph.membership(
            item.message, roles: roles, change: change,
            protectingDrafts: protectsDraft)
        }
        let found = try await queueRequest(prepared: write ? item : nil) {
          try await $0.membership(item.message, change: change)
        }
        return found.map { ($0.labels, $0.labels.contains("DRAFT"), $0.version) }
      }
      func applied(_ action: Pending.Change, to labels: [String]) -> [String] {
        graph == nil ? action.applied(to: labels) : action.graphApplied(to: labels)
      }
      let discarding = recovery?.1 == .discard
      var labels: [String]?
      var draft = false
      var version: String?
      var history: String?
      do {
        if let graph, roles.isEmpty { roles = try await graph.discover() }
        // Before the message is read, so that its later history names every later change. Gmail can
        // have forgotten the history since the message itself changed.
        if graph == nil, !discarding, precedesRule(head, in: state) {
          history = try await queueRequest { try await $0.profile().historyId }
        }
        let found = try await membership(head)
        labels = found?.labels
        draft = found?.draft == true
        version = found?.version
      } catch let failure as MailboxFailure {
        try await checkWithdrawn(after: failure) { try requireHead(head, $0) }
        switch failure {
        case .unavailable, .gmailLimit, .authorizationRequired:
          guard discarding else { throw failure }
          // Offline, remove only this overlay. Keep the saved provider state and
          // replay later edits over it. The next sync picks up a lost reply.
          try await update(excluded: (head.id, true)) { state in
            try requireHead(head, state)
            let removed = state.pending?.removeFirst()
            // After a refusal there is nothing to reverse. An uncertain write keeps its Undo.
            if head.refused == true { state.pending?.removeAll { $0.undoes == head.id } }
            if head.rule != nil { abandonRule(after: removed ?? head, in: &state) }
          }
          return
        default: throw failure
        }
      }
      // A message can become a Draft while the queue is offline. Settle
      // through the normal rejection path without sending a modification.
      if !discarding && protectsDraft && draft && head.refused != true { labels = nil }
      // Reconcile but don't move mail again after another client has already taken it out of Spam,
      // or out of Trash before Move to Inbox. Undo of a move to Trash still returns it.
      let restores = undoSpam || head.direct == true
      let undoesNotSpam = head.action.kind == .spam && head.undoes != nil
      func isRestored(_ labels: [String]) -> Bool {
        restores && !labels.contains(head.action.remove[0])
      }
      let sent = !head.attempts.isEmpty
      // The person can have made the rule's Mark as Read theirs.
      let automatic = head.rule != nil && head.claimed != true
      let seen = version
      var confirmed = false
      // The message was changed elsewhere since a rule took it. Another device can have done the
      // rule's work, and the person can have taken that back. After an attempt whose reply was lost,
      // the change can be the rule's own, unless the message does not show it.
      func isReversed(_ labels: [String], _ version: String?) -> Bool {
        guard automatic, let rule = head.rule, let version else { return false }
        guard let attempt = head.attempts.last else {
          return rule.version.map { $0 != version } == true
        }
        return attempt.version.map { $0 != version } == true
          && applied(head.action, to: labels) != labels
      }
      func leaves(_ labels: [String], _ version: String?) -> Bool {
        // Undo of Not Spam leaves mail that has since been filed elsewhere.
        isRestored(labels) || isReversed(labels, version)
          || undoesNotSpam && !labels.contains("INBOX") && !labels.contains("SPAM")
          || automatic && !labels.contains("INBOX")
          // The person read it. Only a rule's own Mark as Read can look the same.
          || head.rule?.read == .no && !(sent && head.action.kind == .read)
            && !labels.contains("UNREAD")
      }
      let alreadyRestored = labels.map(isRestored) == true
      let leaveInPlace = if let labels { leaves(labels, version) } else { false }
      let reversed = if let labels { isReversed(labels, version) } else { false }
      // Unless an attempt whose reply was lost had put it where this change wants it.
      let movedElsewhere =
        alreadyRestored
        && (head.attempts.isEmpty || labels.map { applied(head.action, to: $0) } != labels)
      var catalog: [GmailLabel]?
      if !discarding, head.refused != true, !leaveInPlace, let before = labels,
        applied(head.action, to: before) != before
      {
        guard head.count < 5 || recovery != nil else { throw MailboxFailure.unavailable }
        if graph == nil && !head.action.custom.isEmpty {
          catalog = try await queueRequest { try await $0.labels() }
        }
        if graph != nil || head.action.custom.isSubset(of: (catalog ?? []).map(\.id)) {
          recovery = nil
          let attempt = Pending.Attempt(
            id: UUID(), at: now(), version: head.rule == nil ? nil : version, history: history)
          try await update { current in
            try requireHead(head, current)
            try checkGmailLimit(automatic: true)
            current.pending?[0].attempts.append(attempt)
          }
          head.attempts.append(attempt)
          let (saved, prepared) = try await readAgain()
          guard !saved.cacheOnly else { throw MailboxFailure.invalidated }
          try requireHead(head, prepared)
          // Another save since this pass began can hold another client's move, or show that the
          // message became a Draft. So can the time that the labels took. If it is now to be left
          // alone, the next pass settles the change without sending it.
          if protectsDraft,
            catalog != nil || saved.revision.number != base.revision.number + 1
          {
            let found: (labels: [String], draft: Bool, version: String?)?
            do { found = try await membership(head) } catch {
              try await removeUnsentAttempt(of: head)
              throw error
            }
            guard let found, !leaves(found.labels, found.version), !found.draft else {
              try await removeUnsentAttempt(of: head)
              continue
            }
          }
          // The person made the rule's read theirs meanwhile, so the next pass leaves the message.
          // Another process can have saved that, which only `prepared` shows.
          if [prepared, published].contains(where: {
            $0?.pending?.first?.id == head.id
              && $0?.pending?.first?.rule?.read != head.rule?.read
          }) {
            try await removeUnsentAttempt(of: head)
            continue
          }
          observed = prepared
          let written = try await membership(head, write: true)
          labels = written?.labels
          version = written?.version
          confirmed = true
          if let labels, applied(head.action, to: labels) != labels {
            throw MailboxFailure.unavailable
          }
        } else {
          // A label name can be reused. Never redirect a saved action to the new ID.
          labels = nil
        }
      }
      // What a rule still does to the message needs the version that this change left. If the message
      // may have come back to the Inbox meanwhile, it finds the older version and is left alone.
      if !discarding, head.refused != true, let labels,
        let old = confirmed ? seen : head.attempts.last?.version, version != old,
        precedesRule(head, in: observed)
      {
        // Gmail's reply to a change does not name it.
        if version == nil, let found = try await membership(head),
          Set(found.labels) == Set(labels)
        {
          version = found.version
        }
        if try await mayHaveReturned(head, confirmed: confirmed) { version = old }
      }
      if !discarding && labels == nil && head.refused != true {
        try await update { current in
          try requireHead(head, current)
          current.pending?[0].refused = true
        }
        head.refused = true
        do {
          let found = try await membership(head)
          labels = found?.labels
          draft = found?.draft == true
        } catch {
          try await checkWithdrawn(after: error) { try requireHead(head, $0) }
          throw error
        }
      }
      let gone = labels == nil
      if gone { forgetGone(head.id) }
      var refusal =
        !discarding && head.refused == true
        && (!head.silent || recovering[head.id] != nil)
      var followed = true
      let repeated = UUID()
      var removed = false
      let settled = try await update(
        rejection: refusal ? head.id : nil, absent: gone,
        excluded: removed && (discarding || movedElsewhere) ? (head.id, discarding) : nil
      ) { current in
        removed = false
        try requireHead(head, current)
        // The person claimed it during the check, and would not have it left alone.
        if leaveInPlace, current.pending?.first?.claimed != head.claimed { return false }
        func target(in state: InboxState) -> GmailHistory.Change? {
          let id = head.message.id
          if let row = state.messages.first(where: { $0.id == id }) {
            return .init(id: id, message: row)
          }
          if graph != nil,
            let row = state.views?.lazy.compactMap({ $0.messages.first { $0.id == id } }).first
          {
            return .init(id: id, message: row)
          }
          return state.history?.changes.last { $0.id == id }
        }
        let latest = target(in: current)
        let changed = latest != target(in: observed)
        // Eviction and a deletion already folded into history both leave no
        // target. Recheck membership before applying a potentially stale reply.
        if latest == nil && (changed || current.checkpoint != observed.checkpoint) { return false }
        let cached = latest?.message
        defer {
          let sent = current.pending?.removeFirst()
          removed = true
          if movedElsewhere || head.refused == true {
            current.pending?.removeAll { $0.undoes == head.id }
          }
          if head.rule != nil, head.refused == true || discarding || reversed {
            abandonRule(after: sent ?? head, reversed: reversed, in: &current)
          } else if head.rule != nil, sent?.claimed != true {
            if !head.attempts.isEmpty {
              if head.action.kind == .read {
                current.ruleMarkedRead(
                  head.message.id, confirmed ? .yes : .maybe, by: head.id.uuidString)
              }
              current.ruleChanged(head.message.id, to: version)
            }
          } else if confirmed, head.refused != true {
            // The person's own change, from this device.
            current.ruleChanged(head.message.id, from: seen, to: version)
          }
          let unset = labels != nil && !current.setsRead(head.message.id)
          let lost = !discarding && head.refused == true && unset
          if lost || leaveInPlace && unset, sent?.quiet == true {
            refusedReads[head.message.id, default: []].insert(head.id.uuidString)
          }
          if lost, sent?.claimed == true {
            if head.count < 5 {
              // In the same commit, so no list shows the message unread meanwhile. It is the same
              // read, so the attempts so far count.
              current.pending?.insert(
                Pending(
                  id: repeated, owner: owner, message: head.message, action: head.action,
                  attempts: head.attempts, retryFrom: head.retryFrom), at: 0)
              changeOrigins[repeated] = claimOrigin(head.id.uuidString, saved: sent?.claims)
            } else {
              // It has used all its attempts, and Discard may be waiting for it. Report it instead.
              refusal = true
              changeOrigins[head.id] = claimOrigin(head.id.uuidString, saved: sent?.claims)
            }
          }
        }
        // What the person moved into the Inbox is not new, but Microsoft lists it like new mail.
        if head.refused != true, head.action.add.contains("INBOX") {
          current.settle([head.message.id], recent: "~")
        }
        if let catalog, current.labels == observed.labels { current.adopt(catalog) }
        // Only our requested memberships can supersede an independent refresh.
        // Never revive a row that a newer history page has deleted.
        if changed && (discarding || cached == nil || head.refused == true || leaveInPlace) {
          return true
        }
        let row = labels.map { provider in
          let message = cached ?? head.message
          var row = message.withLabels(
            changed ? applied(head.action, to: message.labels) : provider)
          if graph != nil && draft { row.draft = true }
          return row
        }
        current.apply([head.message.id], rows: row.map { [$0] } ?? [])
        followed = current.changed.contains(head.message.id)
        return true
      }
      if !settled { continue }
      if !followed { followable = latest.revision }
      recovery = nil
      claimedReads[head.id.uuidString] = nil
    }
  }

  /// A Mark as Read of the rule that is dropped or taken back leaves the message unread, as a refused
  /// one does.
  private func abandonRule(
    after head: Pending, reversed: Bool = false, in state: inout InboxState
  ) {
    let reads = state.abandonRule(after: head, reversed: reversed)
    if !reads.isEmpty { refusedReads[head.message.id, default: []].formUnion(reads) }
  }

  private func abandonRule(
    after head: IMAPState.Intent, reversed: Bool = false, in state: inout IMAPState
  ) {
    let reads = state.abandonRule(after: head, reversed: reversed)
    if !reads.isEmpty { refusedReads[head.message.id, default: []].formUnion(reads) }
  }

  /// Whether a rule still does something to the message after `head`, or can once it is read.
  private func precedesRule(_ head: Pending, in state: InboxState) -> Bool {
    state.pending?.contains {
      $0.rule != nil && $0.id != head.id && $0.message.id == head.message.id
    } == true
      || state.rules?.waiting.contains { $0.message.id == head.message.id } == true
      || state.rules?.listed?[head.message.id] != nil
  }

  /// Whether someone may have put the message back in the Inbox, marked it as unread or, in Gmail, taken
  /// a label off around this device's last attempt.
  /// Gmail's history tells. Microsoft names the version that a change made, but after a lost reply only
  /// the time of the last change, which is this device's own if it is close to the attempt.
  private func mayHaveReturned(_ head: Pending, confirmed: Bool) async throws -> Bool {
    guard let attempt = head.attempts.last else { return false }
    guard let graph else {
      guard let history = attempt.history else { return true }
      return try await queueRequest {
        try await $0.mayHaveReturned(head.message.id, after: history)
      }
    }
    guard !confirmed else { return false }
    let sent = Date(timeIntervalSince1970: Double(attempt.at) / 1000)
      .ISO8601Format(.init(includingFractionalSeconds: true))
    return Self.arrivalCutoff(try await graph.modified(head.message.id)) > sent
  }

  // The account scheduler owns the pass. Publish its state to all subscribed windows.
  // A person's attempt can come before a wait that Gmail did not name.
  func scheduledRefresh(manual: @escaping @Sendable () -> Bool = { false }) async throws {
    asked = true
    try checkGmailLimit(automatic: !manual())
    refreshing = true
    if !windows.isEmpty { _ = await savedInbox() }
    var synchronized = false
    do {
      try await reads.refresh(manual: manual) {
        try await self.synchronize(scheduled: true, manual: $0)
      }
      synchronized = true
      try Task.checkCancellation()
      try await reconnect()
      waits.settle(scope)
    } catch {
      if synchronized, syncFailure == .authorizationRequired {
        // The provider refused a body read ahead meanwhile, which still needs a new sign-in.
      } else if case .gmailLimit = error as? MailboxFailure {
        syncFailure = nil
      } else if !(error is CancellationError) && error as? MailboxFailure != .cancelled {
        syncFailure = error as? MailboxFailure ?? .unavailable
      }
      refreshing = false
      if !windows.isEmpty { _ = await savedInbox() }
      throw error
    }
    refreshing = false
    if !windows.isEmpty { _ = await savedInbox() }
  }

  public func refresh(allowBackfill: @Sendable () -> Bool = { true }) async throws {
    try await reads.refresh(manual: { true }) { try await self.synchronize(manual: $0) }
    while mailbox is any GmailHistoryStore, allowBackfill() {
      try Task.checkCancellation()
      // Older mail waits for the next turn when other saves keep coming first.
      do { guard try await backfillStep() else { break } } catch MailboxFailure.conflict { break }
      await Task.yield()
    }
    await categorizationEnds()
  }

  /// `scheduledRefresh` publishes the result of a `scheduled` pass itself.
  private func synchronize(scheduled: Bool = false, manual: () -> Bool = { true }) async throws {
    // Read before the check, so this pass never ends a wait that starts after it.
    let previous = gmailPause?.id
    try checkGmailLimit(automatic: !manual())
    await loadCategories(beginning: timestamp())
    await loadSnoozes()
    do { try await synchronizeMailbox() } catch MailboxFailure.gmailLimit(let until) {
      pauseGmail(until: until)
      if !scheduled && !windows.isEmpty { _ = await savedInbox() }
      throw MailboxFailure.gmailLimit(until: until)
    } catch {
      if error is CancellationError || error as? MailboxFailure == .cancelled { throw error }
      // A manual retry can fail locally before reaching Gmail. Keep the
      // automatic delay in force unless authorization has been refused.
      if error as? MailboxFailure == .authorizationRequired || (gmailPause?.retryAt ?? 0) <= now() {
        endGmailPause(previous)
      }
      syncFailure = error as? MailboxFailure ?? .unavailable
      if !scheduled && !windows.isEmpty { _ = await savedInbox() }
      throw error
    }
    let recovering = previous != nil || syncFailure != nil
    endGmailPause(previous)
    syncFailure = nil
    selected = now()
    bodiesDue = selected
    if !scheduled {
      waits.settle(scope)
      if recovering && !windows.isEmpty { _ = await savedInbox() }
    }
    categorizeSoon()
  }

  private func shownFolders(_ imap: IMAPReader, _ state: IMAPState) -> Set<String> {
    let saved = state.snapshot()
    let open = shownViews.values.map {
      saved.route($0, roles: [], choices: imap.transport.imapChoices)
    }
    return Set(open.filter { $0.count == 1 }.joined())
  }

  func timestamp() -> String {
    Date(timeIntervalSince1970: Double(now()) / 1000).ISO8601Format(
      .init(includingFractionalSeconds: true))
  }

  private func synchronizeMailbox() async throws {
    let started = timestamp()
    if let imap {
      settled.removeAll()
      failedFolders.removeAll()
      let state = try await synchronizeIMAP(imap, folder: "INBOX", started: started)
      // History lists new mail below the newest messages of a folder, where an open list misses it.
      // The list of folders above can be the first, or give a role to another folder.
      for folder in shownFolders(imap, state).sorted() where folder != "INBOX" {
        try await readFolder(imap, folder)
      }
      return
    }
    if let graph {
      historyRun = .init()
      failedFolders.removeAll()
      try await synchronizeGraph(graph, started: started)
      return
    }
    failedFolders.removeAll()
    try await synchronizeGmail(started: started)
  }

  private func synchronizeGmail(started: String) async throws {
    var restarts = 0
    var catalog: [GmailLabel]?
    var versions = [String: String]()
    while true {
      for attempt in 0...2 {
        do {
          try Task.checkCancellation()
          var (base, state) = try await read()
          guard !base.cacheOnly else { throw MailboxFailure.unavailable }
          if catalog == nil { catalog = try await gmail.labels() }
          if let catalog { state.adopt(catalog) }
          let since = state.synchronizedAt
          settleSaved(&state)
          let snoozed = snoozedThreads
          let step = try await gmail.advance(
            &state, initial: base.document == nil, skipping: failedFolders, snoozed: snoozed,
            new: (snoozed ?? []).subtracting(checkedSnoozes))
          if let failed = step.failed {
            // A single unavailable view leaves its saved rows readable.
            failedFolders.insert(failed)
            let (current, saved) = try await read(displayOnly: true)
            publish(saved, revision: current.revision, cacheOnly: current.cacheOnly)
            break
          }
          if step.restart {
            restarts += 1
            guard restarts <= 2 else { throw MailboxFailure.unavailable }
          }
          if step.done { state.synchronizedAt = max(started, state.synchronizedAt ?? "") }
          trimViews(&state)
          // A later page of the history can say that the person moved an arrival in, so the rules and
          // the announcement wait for the last one. A list of the Inbox can come between two pages or
          // follow the last, and history always ends a synchronization.
          let more = rules != nil && !step.done
          versions.merge(step.versions) { first, _ in first }
          // Another device can have filed mail that this one never saw in the Inbox.
          if rules != nil { state.settle(moved: step.moved.union(step.left)) }
          // Gmail forgot what changed since the first listing. What that found is not new, but what a
          // later one found can be.
          if step.expired, since == nil, let run = state.ruleRun, run.relisting == nil,
            let began = run.began
          {
            state.settle([], recent: Self.arrivalCutoff(began))
          }
          let arrivals = try await runRules(
            on: step.arrivals, left: step.left, since: since, started: started,
            versions: versions, relists: step.expired, more: more, in: &state)
          try await commit(state, over: base, settled: step.left)
          checkedSnoozes.formUnion(snoozed ?? [])
          if step.restart || !step.changed.isSubset(of: state.changed) {
            followable = latest.revision
          }
          await report(arrivals)
          if step.done { return }
          break
        } catch MailboxFailure.conflict where attempt < 2 { catalog = nil }
      }
    }
  }

  /// Mail Rules join the commit that saves the arrivals. A crash or a conflict then neither repeats
  /// nor loses what they do. `since` is when the Inbox was last refreshed, nil if never. Arrivals wait
  /// while `more` of the refresh follows, so that it reads the rules once. Returns the arrivals to
  /// announce.
  private func runRules(
    on arrivals: [InboxMessage], left: Set<String> = [], since: String?, started: String,
    versions: [String: String] = [:], relists: Bool = false, more: Bool = false,
    in state: inout InboxState
  ) async throws -> [InboxMessage] {
    guard let rules, !quarantined else { return arrivals }
    // Mail that came after the first listing began is new, also if that refresh was cut short. Microsoft
    // and IMAP report mail that was moved in like new mail. Gmail's history tells, and it names mail
    // that came while the Inbox was being listed.
    guard let since = since ?? state.ruleRun?.began else {
      if graph != nil || imap != nil {
        state.settle([], recent: Self.arrivalCutoff(started))
      }
      var run = state.ruleRun ?? RuleRun()
      run.began = run.began ?? started
      state.ruleRun = run
      return arrivals
    }
    let cutoff = Self.arrivalCutoff(since)
    state.ruleRun?.imports.removeAll { $0.until < since }
    var run = state.ruleRun ?? RuleRun()
    if relists {
      run.relisting = run.relisting ?? owner.profile
      // Gmail forgot the changes that followed these, such as a label that the person took off.
      if graph == nil {
        run.handle(run.waiting.filter { $0.unannounced == true }.map(\.message.id))
      }
    }
    if run.relisting != nil {
      if !more {
        // Nothing tells whether waiting mail that the new list leaves out was filed meanwhile.
        let listed = Set(state.savedInbox.map(\.id))
        for i in run.waiting.indices where !listed.contains(run.waiting[i].message.id) {
          run.waiting[i].unannounced = nil
        }
      }
      run.listed = (run.listed ?? [:]).merging(versions) { first, _ in first }
      state.ruleRun = run
    }
    state.settleWaiting(left: left, more: more)
    // By now the rules know of all mail in the Inbox, so none of it is new when it returns, is marked
    // as unread or is listed again.
    defer {
      if !more, state.ruleRun?.relisting == nil { state.settle([], recent: cutoff) }
      if !more { state.ruleRun?.trim() }
    }
    let versions = run.listed ?? versions
    let known = Set((arrivals + (state.ruleRun?.waiting ?? []).map(\.message)).map(\.id))
    let found =
      !more
      ? state.relisted(since: cutoff, profile: owner.profile).filter { !known.contains($0.id) } : []
    guard !arrivals.isEmpty || !found.isEmpty || state.ruleRun?.waiting.isEmpty == false else {
      return arrivals
    }
    let current: [MailRule]?
    do { current = more ? nil : try await rules() } catch {
      try Task.checkCancellation()
      current = nil
    }
    let new = state.run(
      current, on: arrivals + found, since: cutoff, versions: versions, more: more, owner: owner,
      roles: Set(roles.values), choices: imap?.transport.imapChoices ?? [:])
    return new.filter { known.contains($0.id) }
  }

  /// An app from before Mail Rules saved this Inbox, so none of its mail is new, also if it is listed
  /// again. If that app never finished a refresh, its newest message tells when it listed the Inbox.
  private func settleSaved(_ state: inout InboxState) {
    guard rules != nil, state.ruleRun?.began == nil else { return }
    // The list that follows can leave out saved mail that returns later, so remember it here.
    guard !state.unlisted else { return state.settle([]) }
    // What that app moved into or out of the Inbox, until a refresh of the destination forgets it.
    let moved = (state.imap?.arrivals ?? []).filter {
      $0.folder == "INBOX" || $0.message.folder == "INBOX"
    }.map { RuleRun.key($0.message) }
    guard let refreshed = state.inboxRefreshed ?? state.savedInbox.map(\.receivedAt).max() else {
      return state.settle(moved)
    }
    // A message can carry a date that is still to come.
    let since = min(refreshed, timestamp())
    state.settle(moved, recent: Self.arrivalCutoff(since))
    var run = state.ruleRun ?? RuleRun()
    run.began = since
    // A refresh is saved with the time it began, and can list mail that came until it ended.
    run.updated = min(Self.date(since, after: 300), timestamp())
    state.ruleRun = run
  }

  /// Mail received before the last refresh is not new. Five minutes allow for a provider's clock.
  static func arrivalCutoff(_ refreshed: String) -> String { date(refreshed, after: -300) }

  private static func date(_ text: String, after seconds: TimeInterval) -> String {
    instant(text)?.addingTimeInterval(seconds)
      .ISO8601Format(.init(includingFractionalSeconds: true)) ?? text
  }

  static func instant(_ text: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
      ?? (try? Date.ISO8601FormatStyle().parse(text))
  }

  /// A message moved here from another mailbox is not new, though the provider reports it so. Saved
  /// before the copy is made. A copy lands within the hour or not at all, and the first refresh that
  /// begins after that lists it, so the move then stops counting, also if nothing ever ends it.
  func expectImport(_ id: UUID, of message: InboxMessage, messageID: String) async throws {
    guard rules != nil else { return }
    let item = RuleRun.Import(
      id, of: message, messageID: imap == nil ? nil : "<\(messageID)>", until: date(after: 3600))
    try await update { state in
      var run = state.ruleRun ?? RuleRun()
      run.imports = run.imports.filter { $0.id != id } + [item]
      state.ruleRun = run
    }
  }

  /// The move ended without a known copy. One can still have landed, and the next refresh then lists
  /// it, so the message counts as moved here until that refresh. An IMAP copy can have left before it
  /// and return later, so there it counts for as long as it could be taken for an arrival.
  func endImport(_ id: UUID) async throws {
    guard try await readable()?.1.ruleRun?.imports.contains(where: { $0.id == id }) == true
    else { return }
    let now = date(after: 0)
    try await update { state in
      guard let i = state.ruleRun?.imports.firstIndex(where: { $0.id == id }),
        let received = state.ruleRun?.imports[i].received
      else { return }
      let until = state.imap == nil ? now : max(now, Self.date(received, after: 300))
      state.ruleRun?.imports[i].until = until
    }
  }

  private func date(after seconds: TimeInterval) -> String {
    Date(timeIntervalSince1970: Double(now()) / 1000).addingTimeInterval(seconds)
      .ISO8601Format(.init(includingFractionalSeconds: true))
  }

  /// A confirmed copy is known by its ID. One in an IMAP Inbox can leave and return with another UID
  /// before a refresh shows it, so until one does it is also known by its looks and when it came.
  func settleImport(
    _ move: UUID, _ copy: Transfer.Copy, of message: InboxMessage, messageID: String,
    mark: Transfer.Mark, in folder: String
  ) async throws {
    guard rules != nil else { return }
    let id =
      switch copy {
      case .gmail(let copy): copy.id
      case .graph(let id): id
      case .uid(let uid): "\(mark.uidValidity ?? 0).\(uid).\(folder)"
      }
    let until = max(date(after: 0), Self.date(message.receivedAt, after: 300))
    try await update {
      $0.settle([id], recent: "~")
      $0.ruleRun?.imports.removeAll { $0.id == move }
      if case .uid = copy, folder == "INBOX" {
        $0.ruleRun?.imports.append(
          .init(move, of: message, messageID: "<\(messageID)>", until: until, copy: id))
      }
    }
  }

  // The commit already passed these arrivals, so no later refresh finds them again.
  private func report(_ arrivals: [InboxMessage]) async {
    guard !arrivals.isEmpty else { return }
    await withTaskCancellationShield { await arrived(arrivals) }
  }

  /// One opportunity advances one page or fold. Let foreground work run between steps.
  /// Throws `.conflict` when other saves kept coming first. That is no failure: wait, then step again.
  @discardableResult
  public func backfillStep() async throws -> Bool {
    try checkHistoryLimit()
    return try await reads.background(scope.account.id) { try await self.backfill() }
  }

  private func checkHistoryLimit() throws {
    do { try checkGmailLimit(automatic: true) } catch {
      historyStopped = true
      throw error
    }
  }

  private func backfill() async throws -> Bool {
    let previous = gmailPause?.id
    try checkHistoryLimit()
    do {
      let more = try await download()
      historyStopped = paused
      endGmailPause(previous)
      if !more && !paused { waits.settle(scope, .history) }
      if !more { categorizeSoon() }
      if previous != nil && !windows.isEmpty { _ = await savedInbox() }
      return more
    } catch {
      // Suspension can cancel a wait for the open reader. A real provider
      // response still applies even when the caller has since been cancelled.
      if error is CancellationError || error as? MailboxFailure == .cancelled { throw error }
      // Before the wait below, during which another runtime can take over.
      if error as? MailboxFailure != .conflict { historyStopped = true }
      // Keep Gmail's deadline even if protected storage locked during the request.
      if case .gmailLimit(let until) = error as? MailboxFailure {
        waits.limited(scope, .history)
        pauseGmail(until: until)
      } else if error as? MailboxFailure == .conflict {
        endGmailPause(previous)
      } else {
        backfillFailure = error as? MailboxFailure ?? .unavailable
        paused = true
        endGmailPause(previous)
      }
      if !windows.isEmpty { _ = await savedInbox() }
      throw error
    }
  }

  // A step of one IMAP folder says nothing about the rest of the history, so it leaves `paused`.
  private func download(_ wanted: String? = nil) async throws -> Bool {
    guard let store = mailbox as? any GmailHistoryStore else { throw MailboxFailure.unavailable }
    for attempt in 0...2 {
      do {
        var (base, state) = try await read()
        guard !base.cacheOnly else { throw MailboxFailure.unavailable }
        // This can forget what an older app moved.
        settleSaved(&state)
        let changed = state.changed
        func finished() -> Bool {
          if paused {
            paused = false
            publish(state, revision: base.revision, cacheOnly: false)
          }
          return false
        }
        if let imap, let earlier = state.imap {
          var current = earlier
          let folders = current.folders.filter {
            $0.selectable && !failedFolders.contains($0.name)
          }.sorted { $0.priority < $1.priority }
          let unread = folders.first {
            !settled.contains($0.name) && wanted?.utf8.elementsEqual($0.name.utf8) != false
          }
          // The first history page of a folder also names its window.
          let unnamed =
            wanted == nil && (unread == nil || identificationWait == 0)
            ? folders.first {
              (unread == nil || current.pass($0.name) != nil)
                && current.unidentified($0.name, skipping: unidentified)
            } : nil
          guard let folder = unnamed ?? unread else { return wanted == nil ? finished() : false }
          let step: (files: [String: String], settled: Bool)
          var skipped = unidentified
          do {
            if unnamed == nil {
              step = try await imap.backfill(&current, folder: folder.name, store: store)
            } else {
              switch try await imap.identify(
                &current, folder: folder.name, skipping: &skipped, store: store)
              {
              case .read(let files): step = (files, false)
              case .unchanged:
                unidentified = skipped
                identificationWait = 1
                identificationFailures = 0
                return true
              case .renumbered:
                // A history read discards what is saved of it.
                settled.remove(folder.name)
                step = try await imap.backfill(&current, folder: folder.name, store: store)
              }
            }
          } catch IMAPFailure.missingFolder {
            // Listing the folders again drops this one's mail, also from an open search. The limit
            // ends the download even if every listing names a new folder that cannot be opened.
            if failedFolders.count < 10 {
              try await synchronizeIMAP(imap, folder: nil, started: timestamp())
            }
            // Only now, so that a conflict above does not skip the folder with its mail still listed.
            failedFolders.insert(folder.name)
            return true
          } catch let error as MailboxFailure
            where error != .cancelled && unnamed != nil && unread != nil
          {
            // New mail does not wait for it. If the connection failed, so does the next read.
            identificationFailures = min(identificationFailures + 1, 20)
            identificationWait = 1 << identificationFailures
            return true
          }
          let left = await left(&current, since: earlier, files: step.files)
          try Task.checkCancellation()
          if wanted == nil { paused = false }
          try await commit(current.snapshot(), over: base, files: step.files, left: left)
          // Only now, so that a conflict above does not lose the answers for the other rows.
          unidentified = skipped
          if unnamed == nil {
            identificationWait = max(0, identificationWait - 1)
          } else {
            identificationWait = 1
            identificationFailures = 0
          }
          if step.settled {
            settled.insert(folder.name)
            historyDue.remove(folder.name)
          }
          return true
        }
        if let graph {
          guard state.checkpoint.kind == "graph-current" else { return false }
          if roles.isEmpty { roles = try await graph.discover() }
          var run = historyRun
          let folders = Set(state.graphHistory?.folders.map(\.folder) ?? [])
          guard
            let files = try await graph.backfill(
              &state, roles: roles, run: &run,
              skipping: failedFolders, store: store)
          else { return finished() }
          try Task.checkCancellation()
          paused = false
          try await commit(state, over: base, files: files)
          // Nothing names the mail that went with a removed folder.
          if run.restarted != historyRun.restarted || !changed.isSubset(of: state.changed)
            || !folders.isSubset(of: state.graphHistory?.folders.map(\.folder) ?? [])
          {
            followable = latest.revision
          }
          historyRun = run
          return true
        }
        guard state.checkpoint.kind == "current" else { return false }
        var history = state.history ?? GmailHistory()
        let files: [String: String]
        if history.foldDue {
          files = try await history.fold(from: store)
        } else {
          guard history.current.complete != true else { return finished() }
          if history.total == nil { history.total = try await gmail.profile().messagesTotal }
          if let page = try await gmail.page(label: nil, token: history.current.pageToken) {
            files = try await history.append(page, from: store)
            state.historyAhead = true
          } else {
            history.restart()
            paused = true
            state.history = history
            try await commit(state, over: base, files: [:])
            return false
          }
        }
        try Task.checkCancellation()
        paused = false
        state.history = history
        try await commit(state, over: base, files: files)
        if !changed.isSubset(of: state.changed) { followable = latest.revision }
        return history.foldDue || history.current.complete != true
      } catch MailboxFailure.conflict where attempt < 2 { continue }
    }
    throw MailboxFailure.conflict
  }

  public func historyPage(_ index: Int, in inbox: Inbox, folder: String = "INBOX") async throws
    -> [Row]
  {
    guard windows[inbox.id] != nil, let store = mailbox as? any GmailHistoryStore else {
      throw MailboxFailure.invalidated
    }
    let (base, state) = try await read(displayOnly: true)
    if let current = state.imap {
      guard let history = current.pass(folder) else { return [] }
      let messages = try await history.page(index, from: store)
      try await checkRevision()
      return imapRows(messages, state: current, inbox: inbox, revision: base.revision.number)
    }
    let pass = state.graphHistory?.folders.first { $0.folder == folder }?.history
    guard let history = pass ?? state.history else { return [] }
    func checkRevision() async throws {
      guard try await mailbox.read().revision == base.revision, windows[inbox.id] != nil else {
        throw MailboxFailure.conflict
      }
    }
    let rows: [(message: InboxMessage, segment: String?)]
    do { rows = try await history.page(index, from: store) } catch {
      try await checkRevision()
      throw error
    }
    try await checkRevision()
    return rows.compactMap { row, segment in
      let message = state.project(row)
      guard message.inView(graph == nil ? "ALL_MAIL" : folder), !state.moving(row.id) else {
        return nil
      }
      return listed(
        Row(
          window: inbox.id, message: message, folder: graph == nil ? nil : folder,
          source: (segment, row)))
    }
  }
}

// Share only the budget across connections. Coalesced body bytes stay inside
// the worker that owns the vault handle, even across a generation change.
actor BodyReads {
  static let shared = BodyReads()
  private var active = [String: [MailboxScope.Connection.ID: Int]]()
  private var interactive = [String: Int]()
  private var waiting = [String: [CheckedContinuation<Void, Never>]]()

  func load<Value: Sendable>(
    _ scope: MailboxScope, operation: @Sendable () async throws -> Value
  ) async throws -> Value {
    let account = scope.account.id
    interactive[account, default: 0] += 1
    defer {
      interactive[account]? -= 1
      if interactive[account] == 0 { interactive[account] = nil }
      wake(account)
    }
    while loads(scope) >= 2 || loads(account) >= 4 {
      try Task.checkCancellation()
      await wait(account)
    }
    try Task.checkCancellation()
    return try await run(scope, operation)
  }

  /// Nil when it is not the `turn` of a body that nobody waits for.
  func loadAhead<Value: Sendable>(
    _ scope: MailboxScope, operation: @Sendable () async throws -> Value
  ) async throws -> Value? {
    guard isFree(scope) else { return nil }
    defer { wake(scope.account.id) }
    return try await run(scope, operation)
  }

  func turn(_ scope: MailboxScope) async throws {
    while !isFree(scope) {
      try Task.checkCancellation()
      await wait(scope.account.id)
    }
  }

  /// Nobody waits for a body, the connection loads nothing, and two of the account's four slots stay
  /// free for an open.
  private func isFree(_ scope: MailboxScope) -> Bool {
    interactive[scope.account.id] == nil && loads(scope) == 0 && loads(scope.account.id) < 2
  }

  private func loads(_ scope: MailboxScope) -> Int {
    active[scope.account.id]?[scope.connection.id] ?? 0
  }

  private func loads(_ account: String) -> Int { active[account]?.values.reduce(0, +) ?? 0 }

  private func run<Value: Sendable>(
    _ scope: MailboxScope, _ operation: @Sendable () async throws -> Value
  ) async throws -> Value {
    let account = scope.account.id, connection = scope.connection.id
    active[account, default: [:]][connection, default: 0] += 1
    defer {
      active[account]?[connection]? -= 1
      if active[account]?[connection] == 0 { active[account]?[connection] = nil }
      if active[account]?.isEmpty == true { active[account] = nil }
    }
    return try await operation()
  }

  private func wake(_ account: String) {
    for waiter in waiting.removeValue(forKey: account) ?? [] { waiter.resume() }
  }

  private func wait(_ account: String) async {
    await withTaskCancellationHandler {
      await withCheckedContinuation { waiting[account, default: []].append($0) }
    } onCancel: {
      Task { await self.wake(account) }
    }
  }

  func idle(_ account: String) async throws {
    while interactive[account] != nil {
      try Task.checkCancellation()
      await wait(account)
    }
  }
}

actor ReadScheduler {
  private let slots = WaitLine(slots: 4)

  // Page fan-out and action reconciliation share the connection's four slots.
  func metadata(_ id: GmailMessageID, on transport: any GmailTransport) async throws -> GmailReply {
    try await metadata { try await transport.request(.metadata(id)) }
  }

  func metadata(_ operation: @Sendable () async throws -> GmailReply) async throws -> GmailReply {
    try await slots.run(operation)
  }

  // Says whether a person made or joined a read, also while the read waits for its turn.
  final class Requests: Sendable {
    let callers: Mutex<[@Sendable () -> Bool]>
    init(_ caller: @escaping @Sendable () -> Bool) { callers = Mutex([caller]) }
    func add(_ caller: @escaping @Sendable () -> Bool) { callers.withLock { $0.append(caller) } }
    func manual() -> Bool { callers.withLock { $0.contains { $0() } } }
  }
  // The last read in line for the mailbox, which has no folder, and for each IMAP folder.
  private(set) var joinable = [String?: (work: SharedWork<Void>, requests: Requests)]()
  var requests: Requests? { joinable[nil]?.requests }
  // The last read in line.
  private var current: SharedWork<Void>?
  private(set) var speculative: (work: SharedWork<Bool>, folder: String?)?
  private struct BodyLoad {
    let task: Task<CachedBody?, Error>
    var readers = Set<UUID>()
  }
  enum BodyKey: Hashable {
    case cache(String, readOnly: Bool)
    case gmail(id: String, thread: ProviderThread.ID?, receivedAt: String)
  }
  private var bodies = [BodyKey: BodyLoad]()
  private(set) var endedDownloads = 0

  func body(
    _ id: BodyKey, scope: MailboxScope,
    load operation: @escaping @Sendable () async throws -> CachedBody?
  )
    async throws -> CachedBody?
  {
    try Task.checkCancellation()
    let reader = UUID()
    var load =
      bodies[id]
      ?? BodyLoad(
        task: Task {
          try await BodyReads.shared.load(scope, operation: operation)
        })
    load.readers.insert(reader)
    bodies[id] = load
    defer { release(id, reader) }
    return try await withTaskCancellationHandler {
      try await load.task.value
    } onCancel: {
      Task { await self.release(id, reader) }
    }
  }

  private func release(_ id: BodyKey, _ reader: UUID) {
    guard bodies[id]?.readers.remove(reader) != nil, bodies[id]?.readers.isEmpty == true else {
      return
    }
    bodies.removeValue(forKey: id)?.task.cancel()
    if case .gmail = id { endedDownloads += 1 }
  }

  /// Joins the refresh under way unless `joining` is false: then a new one runs after it, as a
  /// finished refresh stays joinable until its first caller resumes. The operation can ask whether
  /// any of its callers is `manual`. A read of one IMAP `folder` also takes its turn here, and only
  /// that folder's readers join it.
  func refresh(
    joining: Bool = true, folder: String? = nil, manual: @escaping @Sendable () -> Bool = { false },
    _ operation: @escaping @Sendable (_ manual: @Sendable () -> Bool) async throws -> Void
  ) async throws {
    try Task.checkCancellation()
    if joining, let (work, requests) = joinable[folder], work.join() {
      requests.add(manual)
      return try await work.value()
    }
    let requests = Requests(manual)
    // Abandoned work can still be committing. Never run beside it.
    let abandoned = current?.task
    let active = speculative?.work.task
    let work = SharedWork(
      Task {
        _ = await abandoned?.result
        _ = await active?.result
        try Task.checkCancellation()
        try await operation { requests.manual() }
      })
    current = work
    joinable[folder] = (work, requests)
    defer {
      if current === work { current = nil }
      // Its callers can hold the runtime that owns this scheduler.
      if joinable[folder]?.work === work { joinable[folder] = nil }
    }
    try await work.value()
  }

  // Backfill follows a refresh without keeping it alive. A cancelled refresh did not fail.
  func afterRefresh() async throws {
    while let work = current {
      let result = await work.task.result
      if !work.task.isCancelled { try result.get() }
      if current === work { return }
    }
  }

  /// Joins the step under way if it is for the same `folder`. Otherwise this one follows it.
  func background(
    _ account: String, folder: String? = nil,
    _ operation: @escaping @Sendable () async throws -> Bool
  ) async throws -> Bool {
    try await afterRefresh()
    try await BodyReads.shared.idle(account)
    try await afterRefresh()
    try Task.checkCancellation()
    if let (work, joined) = speculative, joined == folder, work.join() {
      return try await work.value()
    }
    let abandoned = speculative?.work.task
    let work = SharedWork(
      Task(priority: .utility) {
        _ = await abandoned?.result
        try Task.checkCancellation()
        return try await operation()
      })
    speculative = (work, folder)
    defer { if speculative?.work === work { speculative = nil } }
    return try await work.value()
  }
}

extension MailboxWorker {
  private func synchronizeGraph(_ graph: GraphReader, started: String, requested: String? = nil)
    async throws
  {
    var views = [String]()
    var discover = true, conflicts = 0
    var versions = [String: String]()
    // Folders with snoozed mail that were looked for and that Microsoft does not list.
    var hidden = Set<String>()
    // Bound each delta round separately. All Mail alone can keep more than 200 folders open.
    var pages = 0
    while pages < 200 {
      do {
        var (base, state) = try await read()
        guard !base.cacheOnly else { throw MailboxFailure.unavailable }
        let files = state.historyNames
        // Adopt discovery once against the revision that preceded its requests.
        // Later pages always carry forward the winning catalog.
        if discover {
          let discovered = try await graph.discover()
          let catalog = try await graph.catalog(discovered)
          let folders = Set((state.labels ?? []).map(\.id)).union(roles.keys)
          if !folders.isSubset(of: catalog.labels.map(\.id) + discovered.keys) { lostFolder = true }
          roles = discovered
          // A Unified Mailbox opened before its folder was known is read once discovery succeeds.
          // The history pass reads All Mail.
          if readsOpenedViews {
            for case .unified(let role) in shownViews.values
            where discovered.values.contains(role.rawValue) {
              if state.views?.contains(where: { $0.label == role.rawValue }) != true {
                try promote(role.rawValue, in: &state)
              }
            }
          }
          views = requested.map { [$0] } ?? (["INBOX"] + (state.views ?? []).map(\.label))
          if let requested { try promote(requested, in: &state) }
          state.labels = catalog.labels
          state.labelsLimited = catalog.limited ? true : nil
          if !catalog.limited {
            let known = Set(catalog.labels.map(\.id)).union(discovered.values)
            state.dropAside { known.isDisjoint(with: $0.labels) }
            state.dropHistory { !known.contains($0) }
          }
          if let history = state.graphHistory {
            let known = Set(history.folders.map(\.folder))
            state.graphHistory?.folders += catalog.labels.filter { !known.contains($0.id) }.map {
              .init(folder: $0.id)
            }
          }
        }
        let view = views[0]
        defer { if views.first != view { pages = 0 } }
        // A view opened since this synchronization began may have evicted this one. Keep it out.
        if view != "INBOX",
          state.views?.contains(where: { $0.label == view }) != true
        {
          views.removeFirst()
          if views.isEmpty { return }
          continue
        }
        let since = state.synchronizedAt
        settleSaved(&state)
        let step: GraphReader.Step, snoozed = snoozedThreads
        do {
          step = try await graph.advance(
            &state, view: view, roles: roles, hidden: hidden, snoozed: snoozed,
            new: (snoozed ?? []).subtracting(checkedSnoozes))
        } catch GraphReader.Missing.listed(let folders) {
          hidden.formUnion(folders)
          discover = true
          continue
        } catch GraphReader.Missing.folder {
          guard view != "INBOX" else { throw MailboxFailure.unavailable }
          state.views?.removeAll { $0.label == view }
          state.dropAside { $0.inView(view) }
          state.dropHistory { $0 == view }
          step = .init(done: true, expired: true)
        } catch MailboxFailure.unavailable where view != "INBOX" {
          // A single unavailable folder leaves its saved rows readable.
          failedFolders.insert(view)
          let (current, saved) = try await read(displayOnly: true)
          publish(saved, revision: current.revision, cacheOnly: current.cacheOnly)
          views.removeFirst()
          if views.isEmpty { return }
          continue
        }
        if step.done && view == "INBOX" {
          state.synchronizedAt = max(started, state.synchronizedAt ?? "")
        }
        failedFolders.remove(view)
        trimViews(&state)
        versions.merge(step.versions) { first, _ in first }
        // Another device can have filed mail that this one never saw in the Inbox.
        if rules != nil, view == "INBOX" { state.settle(moved: step.left.union(step.removed)) }
        // Its last step finds no change. The other folders have no arrivals.
        var arrivals = [InboxMessage]()
        if view == "INBOX" {
          arrivals = try await runRules(
            on: step.arrivals, left: step.left, since: since, started: started,
            versions: versions, relists: step.expired, more: rules != nil && !step.done, in: &state)
        }
        // The files of a folder that is gone go with it.
        try await commit(
          state, over: base, files: state.historyNames == files ? nil : [:],
          settled: view == "INBOX" ? step.left : [])
        checkedSnoozes.formUnion(snoozed ?? [])
        // Nothing names the mail that went with a removed folder.
        if lostFolder || step.expired || !step.changed.isSubset(of: state.changed) {
          followable = latest.revision
          lostFolder = false
        }
        discover = false
        await report(arrivals)
        pages += 1
        if step.done { views.removeFirst() }
        if views.isEmpty { return }
        conflicts = 0
      } catch MailboxFailure.conflict where conflicts < 2 { conflicts += 1 }
    }
    throw MailboxFailure.unavailable
  }

  public func folder(_ label: String, in inbox: Inbox) async throws -> [Row] {
    if let imap {
      let (base, state) = try await read(displayOnly: true)
      guard windows[inbox.id] != nil,
        state.imap?.folders.contains(where: {
          $0.selectable && $0.name.utf8.elementsEqual(label.utf8)
        }) == true
      else { throw MailboxFailure.invalidated }
      if !base.cacheOnly {
        try await reads.refresh(joining: false, folder: label) { _ in
          try await self.synchronizeIMAP(imap, folder: label, started: self.timestamp())
        }
        categorizeSoon()
      }
      guard let current = try await read(displayOnly: true).1.imap,
        let cache = current.cache(label),
        windows[inbox.id] != nil
      else { throw MailboxFailure.unavailable }
      return imapRows(cache.messages, state: current, inbox: inbox)
    }
    if graph == nil {
      guard label != "INBOX" else { throw MailboxFailure.invalidated }
      let view = MailboxSelection.folder(connection: scope.connection.id, name: label)
      if try await selectView(view, in: inbox) != nil { try await synchronize() }
      let (_, state, route) = try await savedState(view, in: inbox)
      guard !route.dropped, let view = state.views?.first(where: { $0.label == label })
      else { throw MailboxFailure.unavailable }
      return view.messages.map(state.project).filter { $0.inView(label) && !state.moving($0.id) }
        .map {
          listed(Row(window: inbox.id, message: $0, folder: label))
        }
    }
    guard let graph, windows[inbox.id] != nil, GraphReader.valid(label), label != "INBOX",
      ["ARCHIVE", "TRASH", "SPAM", "SENT"].contains(label)
        || published?.labels?.contains(where: { $0.id == label }) == true
    else { throw MailboxFailure.invalidated }
    shownViews[inbox.id] = .folder(connection: scope.connection.id, name: label)
    let (base, _) = try await read(displayOnly: true)
    if !base.cacheOnly {
      try await synchronizeGraph(graph, started: "", requested: label)
      categorizeSoon()
    }
    let (_, state) = try await read(displayOnly: true)
    guard windows[inbox.id] != nil, let view = state.views?.first(where: { $0.label == label })
    else { throw MailboxFailure.unavailable }
    return view.messages.map(state.project).filter { $0.inView(label) }.map {
      listed(Row(window: inbox.id, message: $0, folder: label))
    }
  }

  func retainUnified(_ role: MailboxSelection.Role, in inbox: Inbox) {
    guard imap == nil, windows[inbox.id] != nil else { return }
    shownViews[inbox.id] = .unified(role)
  }

  // Resolve unified roles against the current catalog. Microsoft All Mail can show several
  // folders at once. Only distinct views still in the cache count towards the eight.
  private func trimViews(_ state: inout InboxState) {
    guard let views = state.views, views.count > 8 else { return }
    let roles = Set(roles.values)
    let folders = shownViews.values.flatMap { state.route($0, roles: roles, choices: [:]) }
    let shown = Set(folders).intersection(views.map(\.label))
    var spare = 8 - shown.count
    state.views = views.filter { view in
      if shown.contains(view.label) { return true }
      guard spare > 0 else {
        // Snoozed still lists what the folder has.
        state.keepAside(view.messages)
        return false
      }
      spare -= 1
      return true
    }
  }

  // Only an explicit open changes recency. Gmail starts at the history already applied,
  // Microsoft at the start of the folder's own delta round.
  private func promote(_ label: String, in state: inout InboxState) throws {
    var views = state.views ?? []
    let opened: InboxState.View
    if let index = views.firstIndex(where: { $0.label == label }) {
      opened = views.remove(at: index)
    } else if state.isGraph {
      opened = .init(label: label, messages: [])
    } else {
      guard let historyId = state.checkpoint.historyId else { throw MailboxFailure.invalidated }
      opened = .init(label: label, messages: [], listing: .init(historyId: historyId, seen: []))
    }
    state.views = [opened] + views
  }

  // Protect the selection before suspending. Order only the local saves, leaving the provider
  // reads free to join a refresh already under way.
  private func selectView(_ view: MailboxSelection, in inbox: Inbox) async throws -> String? {
    guard windows[inbox.id] != nil else { throw MailboxFailure.invalidated }
    shownViews[inbox.id] = view
    return try await viewOpenings.run {
      let (base, saved, coverage) = try await savedState(view, in: inbox)
      guard !coverage.dropped else { throw MailboxFailure.invalidated }
      // Microsoft's All Mail spans every folder, which the history pass reads.
      guard !base.cacheOnly, coverage.folders.count == 1, let label = coverage.folders.first,
        label != "INBOX"
      else { return nil }
      if saved.views?.first?.label != label {
        try await update { state in
          guard shownViews[inbox.id] == view,
            state.route(view, roles: Set(roles.values), choices: [:]) == [label]
          else { throw MailboxFailure.invalidated }
          try promote(label, in: &state)
          trimViews(&state)
        }
      }
      return label
    }
  }

  /// Saves the view that a Gmail label, a Microsoft folder or a Unified Mailbox lists here and
  /// reads it from the provider, as the React Native client's `openView` does. Later
  /// synchronizations keep it current. An `automatic` opening, which no person asked for, reads
  /// only a view that was not read yet, and leaves a mailbox that failed or waits alone.
  func openView(_ view: MailboxSelection, in inbox: Inbox, automatic: Bool = false) async throws {
    guard readsOpenedViews else { return }
    if let imap {
      do { return try await openFolder(view, imap, in: inbox, automatic: automatic) } catch {
        await showSaved()
        throw error
      }
    }
    var discovered = false
    if graph != nil, case .unified(let role) = view, role != .all, roles.isEmpty,
      try await !read(displayOnly: true).0.cacheOnly
    {
      guard !automatic || (reportedFailure == nil && !paused) else { return }
      // A synchronization finds the role's folder, and reports a refusal as any other does.
      try await reads.refresh(manual: { !automatic }) { try await self.synchronize(manual: $0) }
      discovered = true
    }
    guard let label = try await selectView(view, in: inbox) else { return }
    // That synchronization also reads the folder, unless it passed its views too early.
    if discovered {
      guard !failedFolders.contains(label), try await needsReading(label) else { return }
    }
    if automatic {
      guard reportedFailure == nil, !paused, failedFolders.isEmpty,
        try await needsReading(label)
      else { return }
    }
    // One synchronization at a time. A refresh already under way may have passed its views.
    for pass in 0...1 {
      try await reads.refresh(joining: pass == 0, manual: { !automatic }) {
        try await self.synchronize(manual: $0)
      }
      guard !failedFolders.contains(label), try await needsReading(label) else { return }
    }
  }

  // A synchronization reads only the Inbox and the open folders, so each opening reads its folder.
  // The backfill reads the folders of All Mail.
  private func openFolder(
    _ view: MailboxSelection, _ imap: IMAPReader, in inbox: Inbox, automatic: Bool
  ) async throws {
    guard windows[inbox.id] != nil else { throw MailboxFailure.invalidated }
    shownViews[inbox.id] = view
    let (base, saved, coverage) = try await savedState(view, in: inbox)
    guard !base.cacheOnly, !coverage.dropped, coverage.folders.count == 1,
      let folder = coverage.folders.first, folder != "INBOX"
    else { return }
    if automatic {
      guard reportedFailure == nil, !paused, failedFolders.isEmpty,
        saved.imap?.cache(folder) == nil
      else { return }
    }
    try await reads.refresh(folder: folder, manual: { !automatic }) { _ in
      try await self.readFolder(imap, folder)
    }
  }

  private func needsReading(_ label: String) async throws -> Bool {
    let views = try await read(displayOnly: true).1.views
    guard let view = views?.first(where: { $0.label == label }) else { return false }
    return view.listing != nil || (graph != nil && view.checkpoint == nil)
  }

  public func search(_ query: String, in inbox: Inbox) async throws -> [Row] {
    try await providerSearch(query, in: inbox).rows
  }

  func providerSearch(_ query: String, in inbox: Inbox) async throws -> (rows: [Row], limited: Bool)
  {
    let token = UUID()
    searches[inbox.id] = token
    var found = try await find(query, in: inbox)
    let (latest, state) = try await read()
    guard searches[inbox.id] == token, latest.revision == found.revision, !latest.cacheOnly,
      windows[inbox.id] != nil
    else { throw MailboxFailure.conflict }
    searchLimited = found.limited
    return (
      found.rows(in: state).map { row(for: $0, in: inbox, revision: latest.revision.number) },
      found.limited
    )
  }

  /// Asks the mail server for its first page, or for the one after `earlier`. `list` shows the
  /// answer with what this device has changed since.
  func find(_ query: String, after earlier: Found? = nil, in inbox: Inbox) async throws -> Found {
    guard windows[inbox.id] != nil, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw MailboxFailure.invalidated }
    let (base, state) = try await read()
    guard !base.cacheOnly else { throw MailboxFailure.unavailable }
    if let imap, let saved = state.imap {
      let page: [IMAPReader.Unread]? =
        if case .folders(let unread) = earlier?.next { unread } else { nil }
      let result = try await imap.search(query, page: page)
      return Found(
        imap: result.rows, folders: result.folders, saved: saved, next: result.next,
        cut: result.skipped, revision: base.revision)
    }
    let link: String? = if case .link(let link) = earlier?.next { link } else { nil }
    // A server that leads back to an earlier page would offer more matches without end.
    func notRead(_ next: String?) throws -> String? {
      guard let next else { return nil }
      guard !next.isEmpty, next != link, earlier?.links.contains(next) != true else {
        throw MailboxFailure.unavailable
      }
      return next
    }
    if let graph {
      if roles.isEmpty { roles = try await graph.discover() }
      let result = try await graph.search(query, roles: roles, page: link)
      return Found(
        result.rows, saved: state, next: try notRead(result.next), cut: result.limited,
        revision: base.revision)
    }
    let result = try await gmail.search(query, page: link)
    return Found(
      result.rows, saved: state, next: try notRead(result.next), cut: false, revision: base.revision
    )
  }

  /// Asks the mail server for one message that this device never saved, as a search can show it.
  /// Nil unless its folder still holds it under the same UID.
  func find(message id: String, in inbox: Inbox) async throws -> Found? {
    let (base, state) = try await read()
    guard windows[inbox.id] != nil, !base.cacheOnly, let imap, let saved = state.imap,
      let match = try await imap.message(id)
    else { return nil }
    return Found(
      imap: [match.row], folders: match.folders, saved: saved, next: [], cut: false,
      revision: base.revision)
  }

  /// The found mail that is still in the place where the search found it, at one revision, which
  /// of it has a saved body, and whether the last look was too long ago to follow every change
  /// since. Without `readingBodies`, `bodies` leaves out what is not known yet, and `locally` it
  /// names none.
  func list(
    _ found: Found, in inbox: Inbox, readingBodies: Bool = true, locally: Bool = false
  ) async throws -> (
    found: Found, rows: [Row], bodies: [String: Bool], revision: Int, missed: Bool
  ) {
    var found = found
    let (base, state) = try await read(displayOnly: true, locally: locally)
    guard windows[inbox.id] != nil else { throw MailboxFailure.invalidated }
    guard !base.cacheOnly else { throw MailboxFailure.unavailable }
    let revision = base.revision.number
    let rows = found.rows(in: state, moved: false)
    let missed = found.revision.number < followable
    found.revision = base.revision
    var bodies = [String: Bool]()
    let ids = rows.map(\.message.id)
    var saved = locally ? nil : try await savedBodies(ids)
    // A copy of a message that the saved mail no longer names does not open.
    if let bodies = saved, let imap = state.imap, let store = mailbox as? any GmailHistoryStore {
      saved = await imap.listed(bodies, store: store)
    }
    if let saved { keepTexts(of: saved, among: ids) }
    // Without the list of the saved bodies, reading those that are not known tells which they are.
    // What is known stays, because other windows can show it or still be reading it.
    if saved != nil || readingBodies {
      let saved = saved ?? Set(ids)
      if readingBodies { try await readAllTexts(ids.filter(saved.contains)) }
      for id in ids { bodies[id] = hasBody(id, in: saved) }
    }
    return (
      found, rows.map { row(for: $0, in: inbox, revision: revision) }, bodies, revision, missed
    )
  }

  private func row(for match: Found.Shown, in inbox: Inbox, revision: Int) -> Row {
    listed(
      Row(
        window: inbox.id, message: match.message, imap: match.imap, folder: match.imap?.folder,
        searchRevision: revision, found: true))
  }

  public enum CategoryEdit: Sendable {
    case create(name: String, color: String)
    case recolor(id: String, color: String)
    case delete(id: String)
  }

  private func categoryRequest(_ request: GraphRequest, in inbox: Inbox) async throws -> GmailReply
  {
    guard let graph, windows[inbox.id] != nil, try await !read().0.cacheOnly else {
      throw MailboxFailure.invalidated
    }
    let reply = try await reads.metadata {
      try await self.sendCategoryRequest(request, graph: graph, in: inbox)
    }
    guard windows[inbox.id] != nil else { throw MailboxFailure.invalidated }
    if reply.status == 403 { throw GraphCategory.Failure.permissionDenied }
    if reply.status == 401 { throw MailboxFailure.authorizationRequired }
    return reply
  }

  private func sendCategoryRequest(_ request: GraphRequest, graph: GraphReader, in inbox: Inbox)
    async throws -> GmailReply
  {
    try Task.checkCancellation()
    guard windows[inbox.id] != nil else { throw MailboxFailure.invalidated }
    return try await graph.transport.graph(request)
  }

  public func categories(in inbox: Inbox) async throws -> [GraphCategory] {
    guard let graph else { throw MailboxFailure.invalidated }
    let reply = try await categoryRequest(
      .read(GraphReader.root + "outlook/masterCategories"), in: inbox)
    let page: GraphReader.Page<GraphCategory> = try graph.decode(reply)
    return page.value
  }

  /// Creation and recoloring return Graph's saved value. A successful deletion returns nil.
  public func changeCategory(_ edit: CategoryEdit, in inbox: Inbox) async throws -> GraphCategory? {
    guard let graph else { throw MailboxFailure.invalidated }
    return try await categoryEdits.run { try await edited(edit, graph: graph, in: inbox) }
  }

  private func edited(_ edit: CategoryEdit, graph: GraphReader, in inbox: Inbox) async throws
    -> GraphCategory?
  {
    switch edit {
    case .create(let name, let color):
      guard GraphCategory.label(name) != nil, GraphCategory.validColor(color) else {
        throw MailboxFailure.invalidated
      }
      let reply = try await categoryRequest(.createCategory(name: name, color: color), in: inbox)
      let saved: GraphCategory = try graph.decode(reply, status: 201)
      return saved
    case .recolor(let id, let color):
      guard GraphReader.valid(id), GraphCategory.validColor(color) else {
        throw MailboxFailure.invalidated
      }
      let saved: GraphCategory = try graph.decode(
        await categoryRequest(.recolorCategory(id: id, color: color), in: inbox))
      guard saved.id == id else { throw MailboxFailure.unavailable }
      return saved
    case .delete(let id):
      guard GraphReader.valid(id) else { throw MailboxFailure.invalidated }
      guard try await categoryRequest(.deleteCategory(id: id), in: inbox).status == 204 else {
        throw MailboxFailure.unavailable
      }
      return nil
    }
  }
}

extension MailboxWorker {
  private func imapRows(
    _ rows: [IMAPState.Message], state: IMAPState, inbox: Inbox, revision: Int? = nil
  ) -> [Row] {
    rows.compactMap { original in
      guard let message = state.visible([original]).first else { return nil }
      return listed(
        Row(
          window: inbox.id, message: message, imap: original, folder: original.folder,
          searchRevision: revision))
    }
  }

  func changeIMAP(
    expectedRevision: Int? = nil, settling: IMAPState.Settlement? = nil,
    rejection: UUID? = nil, excluded: (id: UUID, discarded: Bool)? = nil,
    _ operation: (inout IMAPState) throws -> Void
  ) async throws {
    try await update(
      expectedRevision: expectedRevision, settling: settling, rejection: rejection,
      excluded: excluded
    ) { state in
      guard var current = state.imap else { throw MailboxFailure.invalidated }
      try operation(&current)
      state = current.snapshot()
    }
  }

  func refreshSavedSent() async throws {
    guard let imap, let state = try await read().1.imap, let folder = state.folders.unique("sent"),
      state.cache(folder) != nil
    else { return }
    try await synchronizeIMAP(
      imap, folder: folder, started: Date().ISO8601Format(.init(includingFractionalSeconds: true)))
  }

  /// Reads one folder in its turn. One that is unavailable keeps its saved mail listed and is
  /// marked until it is read or the mailbox synchronizes again.
  private func readFolder(_ imap: IMAPReader, _ folder: String) async throws {
    // A move during this read needs another one.
    let moved = movedInto.remove(folder) != nil
    do {
      try await synchronizeIMAP(imap, folder: folder, started: timestamp())
      if failedFolders.remove(folder) != nil { republish() }
      categorizeSoon()
      if historyDue.contains(folder) { readHistory(of: folder) }
    } catch {
      if moved {
        movedInto.insert(folder)
        // Its caller left, but the move still has to show.
        if Task.isCancelled { readMovedInto() }
      }
      if error as? MailboxFailure == .authorizationRequired { await needsAuthorization() }
      guard error is IMAPFailure || error as? MailboxFailure == .unavailable else { throw error }
      failedFolders.insert(folder)
      await showSaved()
    }
  }

  // Protected storage can lock during a read. Its mail then leaves the windows.
  private func showSaved() async {
    if !windows.isEmpty { _ = await savedInbox() }
  }

  // Mail that kept an old UID when it moved is below the newest messages. Only history lists it, and
  // no other pass may be under way. One that fails is tried again with the folder.
  private func readHistory(of folder: String) {
    guard readingHistory.insert(folder).inserted else { return }
    Task(priority: .utility) {
      var conflicts = 0
      while historyDue.contains(folder) {
        do {
          let more = try await reads.background(scope.account.id, folder: folder) {
            try await self.download(folder)
          }
          // The folder is listed but cannot be opened, unless another pass finished it meanwhile.
          guard more || !historyDue.contains(folder) else { throw MailboxFailure.unavailable }
          conflicts = 0
        } catch MailboxFailure.conflict where conflicts < 5 {
          conflicts += 1
          try? await Task.sleep(for: .seconds(1))
        } catch {
          // A reconnect can start it again while the failure below is shown.
          readingHistory.remove(folder)
          movedInto.insert(folder)
          if error as? MailboxFailure == .authorizationRequired { await needsAuthorization() }
          failedFolders.insert(folder)
          return await showSaved()
        }
      }
      readingHistory.remove(folder)
      categorizeSoon()
    }
  }

  /// Lists moved mail where it went. Neither the queue nor the next change waits for it, and its
  /// failure is not one of the move. It retries on reconnect without replaying the move.
  private func readMovedInto() {
    guard let imap, !draining else { return }
    for folder in movedInto where awaitingRead.insert(folder).inserted {
      Task {
        do {
          try await reads.refresh(joining: false, folder: folder) { _ in
            try await self.readDestination(imap, folder)
          }
        } catch { await showSaved() }
      }
    }
  }

  // Reads also when another read has listed the move meanwhile: a person who opened the folder can
  // have joined this one.
  private func readDestination(_ imap: IMAPReader, _ folder: String) async throws {
    let base: MailboxDocument
    let state: InboxState
    do {
      // Until this ends, the read still lists every move, so none needs another.
      defer { awaitingRead.remove(folder) }
      (base, state) = try await read(displayOnly: true)
    }
    guard !base.cacheOnly else { return }
    // The folder can be gone since.
    guard
      state.imap?.folders.contains(where: {
        $0.selectable && $0.name.utf8.elementsEqual(folder.utf8)
      }) == true
    else {
      movedInto.remove(folder)
      historyDue.remove(folder)
      return
    }
    try await readFolder(imap, folder)
  }

  /// Lists what another connection copied here.
  func received(in folders: Set<String>) {
    guard imap != nil else { return }
    movedInto.formUnion(folders)
    readMovedInto()
  }

  /// Without a folder, only the list of folders. Returns the new saved state.
  @discardableResult
  private func synchronizeIMAP(_ imap: IMAPReader, folder: String?, started: String) async throws
    -> IMAPState
  {
    for attempt in 0...2 {
      do {
        var (base, state) = try await read()
        guard !base.cacheOnly else { throw MailboxFailure.unavailable }
        settleSaved(&state)
        guard let current = state.imap else { throw MailboxFailure.unavailable }
        var (next, arrivals, changes) = try await imap.synchronize(
          current, folder: folder, started: started)
        var files: [String: String]?
        var expunged = Set<String>()
        if let folder, let cache = next.cache(folder) {
          expunged = Set(
            changes.filter { $0.value == .departed }.map {
              "\(cache.uidValidity).\($0.key).\(folder)"
            })
        }
        if let store = mailbox as? any GmailHistoryStore {
          // Even without new files, this commit deletes those of a folder that is gone.
          files = [:]
          if let folder, let cache = next.cache(folder) {
            files = try await next.reviseHistory(
              folder, validity: cache.uidValidity, changes: changes, store: store)
          }
        }
        try Task.checkCancellation()
        // The folder read longest ago gives up its place, but not while a window lists it.
        if next.mailboxes.count > 9 {
          // Without its window, a history that an older app kept from before the folder was
          // renumbered would count again.
          next.history = next.history?.filter(next.isCurrent)
          let kept = shownFolders(imap, next).union(["INBOX", folder ?? "INBOX"])
          let hidden = next.mailboxes.lastIndex { !kept.contains($0.name) }
          next.mailboxes.remove(at: hidden ?? next.mailboxes.count - 1)
        }
        var saved = next.snapshot()
        if folder == "INBOX" {
          // Mail that was read or has left the Inbox.
          let left = (current.cache("INBOX")?.messages ?? []).filter {
            switch changes[$0.uid] {
            case .departed, .flags(unread: false, _, _): true
            default: false
            }
          }.map(\.id)
          arrivals = try await runRules(
            on: arrivals, left: Set(left), since: current.cache("INBOX")?.synchronizedAt,
            started: started, in: &saved)
        }
        next = saved.imap ?? next
        let left = await left(&next, since: current, expunged: expunged, files: files ?? [:])
        try await commit(next.snapshot(), over: base, files: files, left: left)
        // Nothing names the mail that went with a folder that is gone or can no longer be opened.
        func readable(_ state: IMAPState) -> Set<Data> {
          Set(state.folders.filter(\.selectable).map { Data($0.name.utf8) })
        }
        if !readable(current).isSubset(of: readable(next)) { followable = latest.revision }
        // The new state no longer names an arrival whose UID the server did not give.
        if let folder, let cache = next.cache(folder), cache.whole != true,
          current.arrivals?.contains(where: { arrival in
            let uid = arrival.uid(at: cache.uidValidity)
            return arrival.folder.utf8.elementsEqual(folder.utf8)
              && !cache.messages.contains { $0.uid == uid }
          }) == true
        {
          settled.remove(folder)
          historyDue.insert(folder)
        }
        await report(arrivals)
        return next
      } catch MailboxFailure.conflict where attempt < 2 { continue }
    }
    throw MailboxFailure.conflict
  }

  private func dispatchIMAP(_ imap: IMAPReader, _ recovery: (UUID, Recovery)?) async throws {
    if let (token, recovery) = recovery {
      guard let blockedMove, token == blockedMove.token,
        let head = try await readAgain().1.imap?.pending?.first, head.id == blockedMove.id,
        head.blocked
      else { throw MailboxFailure.invalidated }
      if recovery == .retry {
        let answer = try await imap.recheck(head)
        try await settleIMAP(head, answer)
      } else if let answer = try await imap.recovered(head) {
        try await settleIMAP(head, answer)
      } else {
        try await changeIMAP(excluded: UUID(uuidString: head.id).map { ($0, true) }) { state in
          guard state.pending?.first?.id == blockedMove.id, state.pending?.first?.blocked == true
          else { throw MailboxFailure.invalidated }
          let removed = state.pending?.removeFirst()
          if head.rule != nil { abandonRule(after: removed ?? head, in: &state) }
        }
      }
    }
    while true {
      try Task.checkCancellation()
      let (base, state) = try await readAgain()
      publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
      guard !base.cacheOnly else { return }
      guard let head = state.imap?.pending?.first else {
        categorizeSoon()
        return
      }
      if let id = UUID(uuidString: head.id), unconfirmed.contains(id) { return }
      // Only a fresh send saves its attempt first. A head already stopped is only reconciled.
      sending = head.blocked ? nil : head.id
      var answered = false
      do {
        let outcome: IMAPReader.Outcome
        do {
          outcome = try await imap.apply(head) {
            try await self.changeIMAP { current in
              try requireHead(head, current)
              guard current.pending?.first?.rule?.read == head.rule?.read else {
                throw ReadClaimed()
              }
              current.pending?[0].attempts = 1
            }
          }
        } catch is ReadClaimed {
          // The next pass leaves the message.
          sending = nil
          continue
        } catch is IMAPFailure {
          outcome = try await imap.refusal(head)
        }
        answered = true
        // A definitive provider answer must reach the owner-checked commit
        // even if the caller cancelled while waiting for it.
        try await Task { try await self.settleIMAP(head, outcome) }.value
        sending = nil
      } catch {
        sending = nil
        // An interrupted change shows as stopped now, not at the next refresh, even when the
        // caller was cancelled.
        if !windows.isEmpty { _ = await Task { await self.savedInbox() }.value }
        if !answered {
          try await checkWithdrawn(after: error) { state in
            if let imap = state.imap { try requireHead(head, imap) }
          }
        }
        throw error
      }
    }
  }

  private func settleIMAP(_ head: IMAPState.Intent, _ outcome: IMAPReader.Outcome) async throws {
    let settling: IMAPState.Settlement? =
      switch outcome {
      case .applied(let copy): .init(item: head, absent: false, moved: copy)
      case .uncertain: .init(item: head, absent: false, moved: nil)
      case .absent: .init(item: head, absent: true, moved: nil)
      case .draft: .init(item: head, absent: false, moved: nil, draft: true)
      case .left(let read):
        // The saved message shows what the server says.
        .init(
          item: .init(
            id: head.id, action: .init(kind: read ? .read : .unread, destination: nil),
            message: head.message, attempts: head.attempts),
          absent: false, moved: nil)
      case .copied, .refused, .partial: nil
      }
    let rejection: UUID? =
      switch outcome {
      case .absent, .refused, .partial, .draft:
        head.silent ? nil : UUID(uuidString: head.id) ?? UUID()
      default: nil
      }
    if case .absent(unsure: false) = outcome, let rejection { forgetGone(rejection) }
    let repeated = UUID()
    try await changeIMAP(settling: settling, rejection: rejection) { current in
      var expected = head
      if current.pending?.first?.attempts == 1 {
        expected.attempts = 1
      }
      try requireHead(expected, current)
      if case .copied(let copy) = outcome {
        current.copied(copy)
        return
      }
      if let copy = head.copied, let folder = head.action.destination {
        current.partialCopies?.removeAll {
          $0.matches(owner, source: head.message.id, target: folder)
        }
        let partial =
          switch outcome {
          case .partial, .draft(partial: true): true
          default: false
          }
        if partial {
          current.partialCopies =
            (current.partialCopies ?? []) + [
              .init(owner: owner, from: head.message.id, destination: folder, copied: copy)
            ]
        }
      }
      let sent = current.pending?.first
      if let settling { current.finish(settling) } else { current.pending?.removeFirst() }
      if head.rule != nil {
        switch outcome {
        case .refused, .partial: abandonRule(after: sent ?? head, in: &current)
        case .absent, .left, .draft:
          abandonRule(after: sent ?? head, reversed: true, in: &current)
        case .applied where head.action.kind == .read && sent?.claimed != true:
          current.ruleMarkedRead(head.message.id, .yes, by: head.id)
        case .uncertain where sent?.claimed != true:
          current.ruleMarkedRead(head.message.id, .maybe, by: head.id)
        default: break
        }
      }
      guard case .refused = outcome,
        current.pending?.contains(where: { $0.repeats(head) }) != true
      else { return }
      if sent?.quiet == true { refusedReads[head.message.id, default: []].insert(head.id) }
      if sent?.claimed == true {
        current.pending?.insert(
          .init(
            id: repeated.uuidString, action: head.action, message: head.message, attempts: 0,
            owner: owner), at: 0)
        changeOrigins[repeated] = claimOrigin(head.id, saved: sent?.claims)
      }
    }
    if let settling, settling.departed, !settling.absent, let destination = head.action.destination
    {
      movedInto.insert(destination)
    }
    claimedReads[head.id] = nil
  }

  /// One active connection watch. Its owner cancels this call on background or removal.
  public func watchIMAP(onChange: (@Sendable () async throws -> Void)? = nil) async throws {
    guard let imap else { throw MailboxFailure.invalidated }
    // A runtime that kept this worker can start before the last one's watch has ended.
    try await watches.run {
      var delay = 5
      while true {
        try Task.checkCancellation()
        let (base, state) = try await read()
        guard !base.cacheOnly, state.imap?.capabilities?.idle == true else { return }
        do {
          if try await imap.wait(seconds: 300) {
            try Task.checkCancellation()
            if let onChange {
              try await onChange()
            } else {
              try await refresh(allowBackfill: { false })
            }
          }
          delay = 5
        } catch MailboxFailure.unavailable {
          try await Task.sleep(for: .seconds(delay))
          delay = min(delay * 2, 300)
        }
      }
    }
  }

  public func imapID(_ row: Row, in inbox: Inbox) throws -> IMAPMessageID {
    try validate(row, in: inbox)
    guard let item = row.imap else { throw MailboxFailure.invalidated }
    return IMAPMessageID(
      scope: scope, folder: item.folder, uidValidity: item.uidValidity, uid: item.uid)
  }

  /// Where the server has the message now. One that it moved without naming the new UID is found by
  /// its Message-ID.
  func locatedID(_ row: Row, in inbox: Inbox) async throws -> IMAPMessageID {
    let id = try imapID(row, in: inbox)
    guard row.moving, let imap, let folder = row.folder,
      try await read(displayOnly: true).1.imap?.pending?.contains(where: {
        $0.message.id == row.message.id && $0.action.destination == folder
      }) != true
    else { return id }
    guard let message = row.imap else { throw MailboxFailure.unavailable }
    let copies: [IMAPState.Message]
    do {
      copies = try await imap.session { try await $0.copies(of: message, in: folder) }
    } catch IMAPFailure.missingFolder { throw MailboxFailure.unavailable }
    guard copies.count == 1 else { throw MailboxFailure.unavailable }
    return .init(
      scope: scope, folder: folder, uidValidity: copies[0].uidValidity, uid: copies[0].uid)
  }
}
