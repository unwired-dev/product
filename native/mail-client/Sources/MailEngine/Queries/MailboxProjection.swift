import Foundation
import MailDomain

/// The view stored by profile-windows.ts. A missing connection must never widen a saved query.
public enum MailboxSelection: Sendable, Equatable {
  public enum Role: String, Sendable, Codable {
    case sent = "SENT"
    case archive = "ARCHIVE"
    case all = "ALL_MAIL"
    case spam = "SPAM"
    case trash = "TRASH"
  }
  case inboxes, pins, snoozed, unified(Role)
  case folder(connection: MailboxScope.Connection.ID, name: String)

  /// Whether it lists what this product keeps of saved mail, which no mail server can search.
  package var isProductOwned: Bool { self == .pins || self == .snoozed }

  /// Whether it stands for the Inbox. Another view can find its mail there alone.
  var listsInbox: Bool {
    switch self {
    case .inboxes, .folder: true
    case .pins, .snoozed, .unified: false
    }
  }
}

extension MailboxWorker.Row {
  // The maintained Pins record identifies IMAP by UIDVALIDITY, UID and folder.
  var pinKey: String { (imap == nil ? message.thread?.rawValue : nil) ?? message.id }
}

public struct MailboxProjection: Sendable {
  package init() {}

  public struct ThreadID: Sendable, Hashable {
    public let scope: MailboxScope
    public let profile, thread: String
  }

  public struct PinID: Sendable, Hashable {
    let scope: MailboxScope
    let profile, key: String
  }

  public struct ID: Sendable, Hashable {
    public let thread: ThreadID
    public let message, receivedAt: String
  }

  public struct Row: Identifiable, Sendable {
    public let id: ID
    public var message: InboxMessage { source.message }
    public var preview: String { source.preview }
    public var pin: PinID {
      .init(scope: id.thread.scope, profile: id.thread.profile, key: source.pinKey)
    }
    public let savedBody: Bool?
    /// A search found it only by its saved body.
    let matchedBody: Bool
    /// The mailbox revision this row was listed at, so that its open reader follows later commits.
    /// The Inbox's first page lists rows that need none.
    package var readerRevision: Int? { source.searchRevision }
    var source: MailboxWorker.Row
    /// A mail server's match. Only the saved copy of a message can change.
    package fileprivate(set) var found: Bool
    /// A search read its saved body after the servers' matches showed, so it is listed below them.
    package internal(set) var belowServers = false
    public var categories: Set<SystemCategory> { source.categories }
    /// The folder or label this row was listed from, when its view names one.
    package var folder: String? { source.folder ?? source.imap?.folder }

    init(
      _ row: MailboxWorker.Row, scope: MailboxScope, profile: String, savedBody: Bool? = nil,
      matchedBody: Bool = false, found: Bool = false
    ) {
      source = row
      self.found = found
      self.savedBody = savedBody
      self.matchedBody = matchedBody
      let message = row.message
      id = ID(
        thread: ThreadID(
          scope: scope, profile: profile,
          thread: message.thread?.rawValue ?? message.id),
        message: message.id, receivedAt: message.receivedAt)
    }

    package static func newer(_ a: Self, _ b: Self) -> Bool {
      if a.message.receivedAt != b.message.receivedAt {
        return a.message.receivedAt > b.message.receivedAt
      }
      let left = a.id.thread.scope.connection.id, right = b.id.thread.scope.connection.id
      return left == right ? a.message.id > b.message.id : left < right
    }
  }

  public enum Server: Sendable, Equatable {
    case offline, searching, complete, limited, failed(MailboxFailure)
  }

  public struct Coverage: Sendable {
    public let scope: MailboxScope
    public internal(set) var folders = [String]()
    public internal(set) var dropped = false
    public internal(set) var downloaded = 0
    public internal(set) var total: Int?
    public internal(set) var complete = false
    /// Whether the mailbox and the view's folders have listed their mail once.
    package internal(set) var listed = false
    public internal(set) var failedFolders = Set<String>()
    /// The snoozed Threads that an Inbox leaves out.
    var hidden = Set<String>()
    /// The mail kept for Snoozed, which a Snooze can change without a new revision.
    var kept = Set<String>()
    public internal(set) var failure: MailboxFailure?
    /// Whether the view's saved mail could not all be read, so that a missing message may return.
    /// Gmail's history is one pass for every view.
    package var unreadable: Bool {
      failure != nil || missesSnoozes || !failedFolders.isDisjoint(with: folders + ["ALL_MAIL"])
    }
    public internal(set) var savedBodies = 0
    public internal(set) var checkedBodies = 0
    public internal(set) var bodyFailure = false
    /// Whether a search has still to read downloaded history or saved bodies.
    package internal(set) var searchPending = false
    /// Whether some Microsoft history was not read, so that any message of the mailbox can still
    /// prove to be a draft. A message that moved can be listed from one folder and known to be a
    /// draft only in another.
    var draftsUnknown = false
    public internal(set) var server: Server = .offline
    /// Whether the server can be asked for the matches after those it sent, also when it was asked
    /// and failed.
    package internal(set) var hasNextMatches = false
    /// Whether the search ended early, or left out a folder that the server no longer selects.
    package internal(set) var cut = false
    public internal(set) var cacheOnly = true
    public internal(set) var paused = false
    public internal(set) var refreshing = false
    public internal(set) var syncFailure: MailboxFailure?
    /// How many times Gmail's usage limit stopped this mailbox today, for its status text.
    public internal(set) var limits = 0
    /// When the Inbox last finished synchronizing.
    public internal(set) var synchronizedAt: Date?
    /// Why saved Categories could not be read or saved. Category views may then miss mail.
    public internal(set) var categoryFailure: MailboxFailure?
    /// Why the saved Snoozes could not be read.
    package internal(set) var snoozeFailure: MailboxFailure?
    /// Whether this is Snoozed and the saved Snoozes, which name its mail, could not be read.
    var missesSnoozes = false
    var downloading = false
    var pages = 0
    package var revision: Int?
    package internal(set) var revealed = 0
    public internal(set) var pending = 0
    /// The automatic read still being sent for each message, which the list already shows as read.
    var reads = [String: String]()
    // A queued change or cross-provider move waits for the person to retry or discard it.
    package internal(set) var changes = [BlockedChange]()
    package var blocked: Bool { !changes.isEmpty }
    package internal(set) var destinations = [GmailLabel]()
    /// The destinations that a Mail Rule can move mail to.
    package internal(set) var ruleFolders = [GmailLabel]()
    /// Whether a Mail Rule can archive.
    package internal(set) var rulesArchive = false
    /// Whether a message can have several of the destinations at once.
    package internal(set) var takesLabels = false
    /// The labels or folders the mailbox's own sidebar section lists: an IMAP server's selectable
    /// folders, with or without MOVE, less the Inbox and those a Unified Mailbox already lists.
    package internal(set) var sectionFolders = [GmailLabel]()
    /// Unread saved mail by folder, as the React Native sidebar counts it: the Inbox, and a Gmail
    /// label's or Microsoft folder's saved view. All Mail, Spam, Trash and IMAP folders have none.
    package internal(set) var unread = [String: Int]()
    package internal(set) var canArchive = false
    var canTrash = false
    var canSpam = false
    var canRestore = false
    var protectedFolders = Set<String>()
    // IMAP's Trash and Spam folders, by name.
    var removedFolders = [String: MailboxSelection.Role]()
    // IMAP's Drafts folders. A server need not flag what they hold as drafts.
    var draftFolders = Set<String>()
    // IMAP folders that list the mail of the others again, also of Spam and Trash.
    var virtualFolders = Set<String>()
    var graph = false
    // Whether this read missed saved mail. A failed synchronization alone misses none.
    var partial = false
  }

  public internal(set) var rows = [Row]()
  public internal(set) var online = [Row]()
  /// Whether this is a search that also asks the mail servers. Pins and Snoozed search saved mail
  /// alone.
  package internal(set) var searchesServers = false
  /// A message opened outside the list, as from a notification, from any saved folder.
  package internal(set) var held = [Row]()
  public internal(set) var coverage = [Coverage]()
  // What an IMAP scan by conversation read but does not list: every draft, and the messages
  // that left or are moving away, by ID.
  var drafts = [IMAPState.Message]()
  var moving = [String: IMAPState.Message]()
  // The saved bodies a search of one mailbox has still to read, newest first. Nil until it has asked
  // which are saved.
  var unreadBodies: [String]?
  /// The count of `BodyWrites` when a search asked which bodies are saved.
  var bodyWrites: Int?
  /// The saved bodies that this search itself failed to read.
  var failedBodies = Set<String>()
  var scan: SavedScan?
  // Sidebars count these mailboxes, and the Mac keeps their recovery available, without widening
  // the list or sync counts.
  package internal(set) var otherConnections = [Coverage]()
  /// The projection of a window that shows no recovery notices for the mailboxes it does not list.
  package var listed: Self {
    var copy = self
    copy.otherConnections = []
    return copy
  }
  package var recoveryUnavailable: Bool { otherConnections.contains { $0.failure != nil } }
  package struct Page: Sendable, Equatable {
    let subscription: UUID
    let index: Int
  }
  package internal(set) var nextPage: Page?
  /// The mailbox that refused a Spam report or cross-provider move this window queued.
  package internal(set) var refused: MailboxScope?
  public var unread: Int { listedSaved.count { $0.message.unread } }
  /// The saved messages in the list. A search can list one among the servers' matches.
  package var listedSaved: [Row] { rows + online.filter { !$0.found } }
  /// The saved messages, which alone can change.
  var savedRows: [Row] { listedSaved + held }
  package func row(_ id: ID) -> Row? {
    rows.first { $0.id == id } ?? held.first { $0.id == id } ?? online.first { $0.id == id }
  }
  public var threads: [ThreadID: [Row]] { Dictionary(grouping: rows + online, by: \.id.thread) }
}

extension InboxState {
  // Resolve roles from provider evidence only. A virtual IMAP folder may also contain Junk.
  func route(_ view: MailboxSelection, roles: Set<String>, choices: [String: String]) -> [String] {
    let folders = imap?.folders.resolving(choices).filter(\.selectable)
    let custom = (labels ?? []).map(\.id)
    let graphViews = roles.union((views ?? []).map(\.label)).union(
      (graphHistory?.folders ?? []).map(\.folder))
    let offered =
      isGraph
      ? graphViews.union(custom) : Set(custom + ["ALL_MAIL", "ARCHIVED", "SENT", "SPAM", "TRASH"])
    switch view {
    case .inboxes: return ["INBOX"]
    case .snoozed:
      // A snoozed Thread can leave the Inbox, and it stays in Snoozed.
      if let folders {
        return folders.filter {
          $0.name == "INBOX"
            || Set($0.roles).isDisjoint(with: ["junk", "trash", "flagged", "drafts"])
        }.map(\.name)
      }
      guard isGraph else { return ["ALL_MAIL"] }
      return ["INBOX"] + offered.subtracting(["INBOX", "SPAM", "TRASH"]).sorted()
    case .pins:
      if let folders { return folders.map(\.name) }
      return ["INBOX"] + offered.sorted().filter { $0 != "INBOX" }
    case .folder(_, let name):
      if name == "INBOX" { return [name] }
      if let folders {
        return folders.contains { $0.name.utf8.elementsEqual(name.utf8) } ? [name] : ["INBOX"]
      }
      return offered.contains(name) ? [name] : ["INBOX"]
    case .unified(let role):
      if let folders {
        if role == .all {
          guard !folders.contains(where: { $0.roles.contains("all") }),
            folders.unique("junk") != nil, folders.unique("trash") != nil
          else { return [] }
          return folders.filter { Set($0.roles).isDisjoint(with: ["junk", "trash", "flagged"]) }
            .map(\.name)
        }
        let key = role == .spam ? "junk" : role.rawValue.lowercased()
        guard let name = folders.unique(key),
          !folders.contains(where: { $0.name == name && $0.roles.contains("all") })
        else { return [] }
        return [name]
      }
      if !isGraph { return [role == .archive ? "ARCHIVED" : role.rawValue] }
      if role == .all {
        return ["INBOX"] + offered.subtracting(["INBOX", "SPAM", "TRASH"]).sorted()
      }
      return graphViews.contains(role.rawValue) ? [role.rawValue] : []
    }
  }
}

extension MailboxProjection.Coverage {
  /// What synchronization is doing for one connection. A failure replaces progress.
  package enum Sync: Equatable {
    case current, checking, downloading, limited(until: Int64?), refused, failed
    case unreadable(MailboxFailure)
  }

  package var sync: Sync {
    if let failure = failure ?? snoozeFailure { return .unreadable(failure) }
    // Nothing else recovers before the grant does.
    if syncFailure == .authorizationRequired { return .refused }
    if !failedFolders.isEmpty { return .failed }
    switch syncFailure {
    case .gmailLimit(let until): return .limited(until: until)
    case .some: return .failed
    case nil:
      return paused ? .failed : downloading ? .downloading : refreshing ? .checking : .current
    }
  }

  /// One a person asked to synchronize again is checking until that attempt ends.
  package func sync(asking: Set<MailboxScope>) -> Sync {
    asking.contains(scope) && sync != .downloading ? .checking : sync
  }
}

extension MailboxProjection {
  /// Whether the message is a draft, or can still prove to be one. Drafts offer fewer commands.
  package func mayBeDraft(_ row: Row) -> Bool {
    row.message.draft == true
      || coverage.contains { status in
        status.scope == row.id.thread.scope && status.draftsUnknown
      }
  }

  package func canTrash(_ row: Row) -> Bool { removalSource(row)?.canTrash == true }
  package func canSpam(_ row: Row) -> Bool { removalSource(row)?.canSpam == true }

  /// Whether a message is in Spam or Trash, where Move to Inbox replaces the removals.
  package func removed(_ row: Row) -> MailboxSelection.Role? {
    if let folder = row.source.imap?.folder {
      return coverage.first { $0.scope == row.id.thread.scope }?.removedFolders[folder]
    }
    return row.message.inView("TRASH") ? .trash : row.message.inView("SPAM") ? .spam : nil
  }

  /// Whether a change of the message can be saved. One that waits to move takes no other.
  private func changes(_ row: Row) -> Bool {
    !row.found && !row.source.moving && !mayBeDraft(row)
  }

  /// Whether a change of its read state or star can be saved now.
  package func takesFlags(_ row: Row) -> Bool {
    changes(row)
      && coverage.contains {
        $0.scope == row.id.thread.scope && !$0.cacheOnly && $0.failure == nil
      }
  }

  package func canRestore(_ row: Row) -> Bool {
    guard removed(row) != nil, changes(row), !row.message.isDraft,
      let status = coverage.first(where: { $0.scope == row.id.thread.scope })
    else { return false }
    return !status.cacheOnly && status.failure == nil && status.canRestore
  }

  private func removalSource(_ row: Row) -> Coverage? {
    guard let status = coverage.first(where: { $0.scope == row.id.thread.scope }),
      !status.cacheOnly, status.failure == nil, changes(row), !row.message.isDraft,
      !row.message.inView("TRASH"), !row.message.inView("SPAM")
    else { return nil }
    if let folder = row.source.imap?.folder, status.protectedFolders.contains(folder) { return nil }
    if status.graph && row.message.isLegacySentDraft { return nil }
    return status
  }

  init(inbox: MailboxWorker.Snapshot, profile: String) {
    coverage = [inbox.coverage]
    coverage[0].revision = inbox.revision.number
    rows = inbox.rows.map { Row($0, scope: inbox.revision.scope, profile: profile) }
  }

  init(unreadable: Coverage) { coverage = [unreadable] }

  /// A search of these mailboxes whose saved mail is still to be read.
  package init(searching workers: [MailboxWorker], in view: MailboxSelection) {
    searchesServers = true
    coverage = workers.map(\.scope).filter { scope in
      if case .folder(let connection, _) = view { return scope.connection.id == connection }
      return true
    }.map { scope in
      var status = Coverage(scope: scope)
      status.server = .searching
      return status
    }
  }

  init(parts: [MailboxProjection], subscription: UUID, pages: Int) {
    coverage = parts.flatMap(\.coverage)
    let rank = Dictionary(
      uniqueKeysWithValues: coverage.enumerated().map { ($0.element.scope, $0.offset) })
    rows = parts.flatMap(\.rows).sorted {
      if $0.id.receivedAt != $1.id.receivedAt { return $0.id.receivedAt > $1.id.receivedAt }
      let left = $0.id.thread.scope, right = $1.id.thread.scope
      if left != right { return rank[left, default: 0] < rank[right, default: 0] }
      return $0.id.message < $1.id.message
    }
    if coverage.contains(where: { $0.revealed < $0.pages }) {
      nextPage = Page(subscription: subscription, index: pages + 1)
    }
  }

  public enum SyncStatus: Equatable, Sendable {
    case idle
    case updating(count: Int, percent: Int?)
    case paused(count: Int, until: Int64?)
    case attention(count: Int)
  }

  public var syncStatus: SyncStatus { syncStatus(asking: []) }

  /// Only the connections in this projection participate. Count a connection once,
  /// even if a failed storage read hides a previous Gmail pause. One a person asked to
  /// synchronize again counts as updating until that attempt ends.
  package func syncStatus(asking: Set<MailboxScope>) -> SyncStatus {
    var failures = 0, limits = 0, updating = 0
    var until: Int64?
    var downloaded = 0.0, total = 0.0
    for item in coverage {
      switch item.sync(asking: asking) {
      case .unreadable, .refused, .failed: failures += 1
      case .limited(let deadline):
        limits += 1
        until = deadline
      case .checking: updating += 1
      case .downloading:
        updating += 1
        if let size = item.total, size > 0 {
          downloaded += Double(min(item.downloaded, size))
          total += Double(size)
        }
      case .current: break
      }
    }
    if failures > 0 { return .attention(count: failures + limits) }
    if limits > 0 { return .paused(count: limits, until: limits == 1 ? until : nil) }
    guard updating > 0 else { return .idle }
    return .updating(count: updating, percent: total > 0 ? Int(downloaded * 100 / total) : nil)
  }

  package var needsAttention: Bool {
    if case .attention = syncStatus { return true }
    return recoveryUnavailable || coverage.contains(where: \.blocked)
  }

  func change(_ action: SearchCoordinator.Action, _ row: Row, in view: MailboxSelection)
    -> GmailAction?
  {
    switch action {
    case .archive: return .archive
    case .trash: return .trash
    case .spam: return .spam
    case .restore: return removed(row).map { .restore(from: $0.rawValue) }
    case .move(let destination):
      return .move(to: destination, from: moveSource(row, in: view))
    case .toggleRead: return row.message.unread ? .read : .unread
    case .star(let starred): return starred ? .star : .unstar
    }
  }

  /// A label's list moves its message out of that label and keeps the others. An IMAP message is in
  /// one folder, whatever list shows it.
  func moveSource(_ row: Row, in view: MailboxSelection) -> String {
    if let folder = row.source.imap?.folder { return folder }
    guard case .folder(_, let label) = view, row.message.labels.contains(label) else {
      return "INBOX"
    }
    return label
  }

  /// This list as a change to one message will leave it, while the device still saves that change.
  /// `row` is the message when the person chose the change, because the list can lose it meanwhile.
  /// Spam and Not Spam also change the rest of its Thread, as `spamTargets` does.
  package func previewing(
    _ action: SearchCoordinator.Action, of row: Row, in view: MailboxSelection, query: String,
    open: ID?
  ) -> Self {
    let query = SavedQuery(query)
    guard let change = change(action, row, in: view).map(Pending.Change.init) else { return self }
    let notSpam = action == .restore && removed(row) == .spam
    guard action == .spam || notSpam else {
      return self.row(row.id).map {
        previewing(action, change, of: $0, in: view, query: query, open: open)
      } ?? self
    }
    return (rows + online + held).filter {
      guard $0.id.thread == row.id.thread else { return false }
      // A mail server's match stands for its saved copy, which the change includes.
      var saved = $0
      saved.found = false
      return notSpam ? removed(saved) == .spam && canRestore(saved) : canSpam(saved)
    }.reduce(self) { $0.previewing(action, change, of: $1, in: view, query: query, open: open) }
  }

  private func previewing(
    _ action: SearchCoordinator.Action, _ change: Pending.Change, of row: Row,
    in view: MailboxSelection, query: SavedQuery, open: ID?
  ) -> Self {
    let id = row.id
    guard let status = coverage.first(where: { $0.scope == id.thread.scope }) else { return self }
    let unread = action == .toggleRead ? !row.message.unread : row.message.unread
    func show(_ rows: [Row], while stays: (Row, InboxMessage) -> Bool) -> [Row] {
      rows.compactMap { row in
        guard row.id == id else { return row }
        var row = row, changed = row.message
        changed.labels =
          status.graph
          ? change.graphApplied(to: changed.labels) : change.applied(to: changed.labels)
        changed.unread = unread
        // An IMAP move leaves every list until the server names the message's new place.
        guard action.stays || (row.source.imap == nil && stays(row, changed)) else {
          return nil
        }
        row.source.message = changed
        return row
      }
    }
    func listed(_ row: Row, _ changed: InboxMessage) -> Bool {
      view == .pins || status.folders.contains(where: changed.inView)
    }
    var copy = self
    copy.rows = show(rows, while: listed)
    // A mail server's match leaves with the place where the search found it. A saved match listed
    // among them leaves with its list.
    copy.online = show(online) { row, changed in
      row.found
        ? changed.stays(at: row.source.place(in: status), graph: status.graph)
        : listed(row, changed)
    }
    copy.held = show(held, while: listed)
    // Reading a message ends its match of is:unread, but it stays while open.
    if action == .toggleRead && !unread && id != open {
      if query.unreadOnly {
        copy.rows.removeAll { $0.id == id }
        // A saved match can also be listed among the servers'.
        copy.online.removeAll { $0.id == id && !$0.found }
      }
      if query.gmailRequiresUnread && !status.graph && row.source.imap == nil {
        copy.online.removeAll { $0.id == id }
      }
    }
    // The reader closes with its row in the list.
    let shown = (rows + online).contains { $0.id == id }
    if shown && !(copy.rows + copy.online).contains(where: { $0.id == id }) {
      copy.held.removeAll { $0.id == id }
    }
    return copy
  }

  package func removing(_ id: ID) -> Self {
    var copy = self
    copy.rows.removeAll { $0.id == id }
    copy.online.removeAll { $0.id == id }
    copy.held.removeAll { $0.id == id }
    return copy
  }

  /// Whether the message's provider has a star. Microsoft has none.
  package func takesStar(_ row: Row) -> Bool {
    coverage.contains { $0.scope == row.id.thread.scope && !$0.graph }
  }

  /// Whether the row's Thread takes a time. Only the Inbox hides a snoozed Thread, so other mail has
  /// nothing to return to. Snoozed lists no draft, which would be in neither.
  package func canSnooze(_ row: Row) -> Bool {
    !row.message.isDraft && !mayBeDraft(row)
      && (row.snooze != nil || !row.found && row.message.inView("INBOX"))
  }

  package func canArchive(_ row: Row) -> Bool {
    changes(row) && row.message.inView("INBOX")
      && coverage.contains { $0.scope == row.id.thread.scope && !$0.cacheOnly && $0.canArchive }
  }

  /// The message's own folders or labels that it can move to. Mail in Spam or Trash has none,
  /// because Move to Inbox takes it out. Gmail and Microsoft offer only their own labels and
  /// folders, never the Inbox.
  package func destinations(for row: Row) -> [GmailLabel] {
    guard changes(row), row.message.inView("INBOX") || removalSource(row) != nil,
      let status = coverage.first(where: { $0.scope == row.id.thread.scope }),
      !status.cacheOnly, status.failure == nil
    else { return [] }
    if let folder = row.source.imap?.folder {
      return status.destinations.filter { !$0.id.utf8.elementsEqual(folder.utf8) }
    }
    return status.destinations.filter { $0.id != "INBOX" && !row.message.labels.contains($0.id) }
  }

  /// Whether the message's own mailbox lets it go to another connection: once copied, it must be
  /// able to go to Trash.
  package func canTransfer(_ row: Row) -> Bool {
    changes(row) && row.message.inView("INBOX")
      && coverage.contains {
        $0.scope == row.id.thread.scope && !$0.cacheOnly && $0.failure == nil && $0.canTrash
      }
  }

  package var pending: Int { coverage.reduce(0) { $0 + $1.pending } }
  /// The automatic reads that each mailbox's rows show before the provider has taken them.
  package var reads: [MailboxScope: [String: String]] {
    coverage.reduce(into: [:]) { $0[$1.scope] = $1.reads }
  }
  package var cacheOnly: Bool { coverage.allSatisfy(\.cacheOnly) }
}
