import CryptoKit
import Foundation
import MailDomain
import MailEngine
import Observation

#if os(iOS)
  import UIKit
#endif

/// Notification payloads are locators, never authority to read a mailbox or send mail.
nonisolated public enum MailDestination: Equatable, Sendable {
  case message(
    account: String, connection: MailboxScope.Connection.ID, epoch: String, message: String)
  case reminder(account: String, draft: Draft.ID)
  case link(URL)

  public init?(notification: [AnyHashable: Any]) {
    guard let account = notification["account"] as? String, !account.isEmpty else { return nil }
    if let draft = (notification["draft"] as? String).flatMap(Draft.ID.init) {
      self = .reminder(account: account, draft: draft)
    } else {
      guard
        let connection = (notification["connection"] as? String).flatMap(
          MailboxScope.Connection.ID.init),
        let epoch = notification["epoch"] as? String, !epoch.isEmpty,
        let message = notification["message"] as? String, !message.isEmpty
      else { return nil }
      self = .message(account: account, connection: connection, epoch: epoch, message: message)
    }
  }
}

extension InterfaceCatalog {
  /// The line under an address in From.
  func senderDetail(provider: String, alias: Bool, standard: Bool) -> String {
    let detail =
      alias ? text("drafts.aliasProvider", values: ["provider": provider]) : provider
    return standard ? text("drafts.defaultIdentity", values: ["provider": detail]) : detail
  }
}

extension Draft.Sender {
  var choiceID: [String] { [connection.rawValue, address] }

  // Same allow-list as mail-core's withMailLink. A link cannot choose From or a reply thread.
  func message(link: URL) throws -> Draft {
    guard link.scheme?.lowercased() == "mailto",
      let parts = URLComponents(url: link, resolvingAgainstBaseURL: false), parts.host == nil
    else { throw DraftFailure.invalid }
    func values(_ name: String) -> [String] {
      (parts.queryItems ?? []).filter { $0.name.lowercased() == name }.compactMap(\.value)
    }
    var draft = message()
    for field in Draft.Field.allCases {
      var recipients = values(field.rawValue.lowercased())
      if field == .to { recipients.insert(parts.path, at: 0) }
      draft.enter(recipients.joined(separator: ", "), in: field, finish: true)
    }
    draft.subject = values("subject").first?.replacing(#/\R+/#, with: " ") ?? ""
    draft.body = Draft.paragraphs(
      (values("body").first ?? "").replacing(scalar: "\u{fffc}", with: ""))
    return draft
  }
}

extension InboxConnection {
  var worker: MailboxWorker { workers[0] }
  var profile: String { worker.scope.profile ?? "personal" }
  var sender: Draft.Sender { .init(connection: worker.scope.connection.id, address: address) }

  // A window's place names its folder and message by digest, never by address, query or identifier.
  func bookmark(_ message: String? = nil) -> String { digest(place + [message]) }
  func bookmark(folder: String) -> String { digest(place + ["folder", folder]) }
  private var place: [String?] {
    let scope = worker.scope
    return [scope.account.id, profile, scope.connection.id.rawValue, scope.connection.epoch]
  }

  var profileBookmark: String { digest([worker.scope.account.id, profile]) }

  private func digest(_ fields: [String?]) -> String {
    guard let bytes = try? JSONEncoder().encode(fields) else { return "" }
    return Data(SHA256.hash(data: bytes)).base64EncodedString()
  }

  /// The connection's own Inbox. Its Profile's other connections are Move destinations only.
  func model(peers: [MailboxWorker]) -> InboxModel {
    InboxModel(
      workers: workers, readOnly: readOnly, assistance: assistance, readOnOpen: readOnOpen,
      peers: peers)
  }
}

struct InboxFilter: Equatable {
  var unread = true
  var today = false

  var excluded = Set<MailboxScope>()
  var active: Bool { unread || today || !excluded.isEmpty }

  func includes(_ message: InboxMessage, now: Date, calendar: Calendar = .autoupdatingCurrent)
    -> Bool
  {
    guard !unread || message.unread else { return false }
    guard today else { return true }
    guard let received = message.received else { return false }
    return calendar.isDate(received, inSameDayAs: now)
  }
}

/// One cache per signed-in runtime, shared by its windows, which also saves and synchronizes its
/// Snoozes. The offline pilot keeps pins in memory.
@Observable public final class MobilePins {
  private let stores: [String: MailCollections]?
  private var values = [String: Set<MailboxProjection.PinID>]()
  private var saving = Set<MailboxProjection.PinID>()
  private var revisions = [String: Int]()
  private var syncing: Task<Void, Never>?
  private var requested = false

  public init() { stores = nil }

  public init(vault: any CollectionOperations, workers: [MailboxWorker]) {
    stores = MailCollections.forAccount(vault, workers: workers)
  }

  func state(_ row: MailboxProjection.Row) -> Bool? {
    guard !saving.contains(row.pin) else { return nil }
    return values[row.id.thread.profile]?.contains(row.pin) ?? (stores == nil ? false : nil)
  }

  /// Nil until the Profile's Pins have been read.
  func pinned(in profile: String) -> Set<MailboxProjection.PinID>? {
    values[profile] ?? (stores == nil ? [] : nil)
  }

  func read(_ profile: String) async {
    if values[profile] == nil, let store = stores?[profile] { await load(store, profile: profile) }
  }

  private func load(_ store: MailCollections, profile: String) async {
    revisions[profile, default: 0] += 1
    let revision = revisions[profile]
    // A failed read keeps the Pins already shown, so that their list and open message stay.
    guard let pins = try? await store.pinned(), revisions[profile] == revision else { return }
    values[profile] = pins
  }

  // Every account poll retries offline edits, even if no window shows their Profile.
  public func reconnect() async {
    guard let stores else { return }
    requested = true
    if let syncing { await syncing.value; return }
    let task = Task {
      defer { syncing = nil }
      while requested {
        requested = false
        for (profile, store) in stores {
          if values[profile] == nil { await load(store, profile: profile) }
          do { try await store.synchronizePins() } catch SyncFailure.changed {
            try? await store.synchronizePins()
          } catch { /* The next account poll retries from the durable document. */  }
          await load(store, profile: profile)
          do { try await store.synchronizeSnoozes() } catch SyncFailure.changed {
            try? await store.synchronizeSnoozes()
          } catch { /* As for Pins, the next account poll retries. */  }
        }
      }
    }
    syncing = task
    await task.value
  }

  /// The pilot without a store offers no Snooze.
  var snoozes: Bool { stores != nil }

  func snooze(_ row: MailboxProjection.Row, _ snooze: Snooze?) async throws {
    guard let store = stores?[row.id.thread.profile] else { throw MailboxFailure.invalidated }
    try await store.snooze(row, snooze)
    Task { await reconnect() }
  }

  func set(_ row: MailboxProjection.Row, pinned: Bool, in mailboxes: [InboxConnection]) async throws
  {
    guard mailboxes.contains(where: { $0.worker.scope == row.id.thread.scope }) else {
      throw MailboxFailure.invalidated
    }
    guard state(row) == !pinned else { return }
    let profile = row.id.thread.profile
    saving.insert(row.pin)
    defer { saving.remove(row.pin) }
    if let stores {
      guard let store = stores[profile] else { throw MailboxFailure.invalidated }
      try await store.pin(row.pin, pinned: pinned)
    }
    if pinned {
      values[profile, default: []].insert(row.pin)
    } else {
      values[profile]?.remove(row.pin)
    }
    if let store = stores?[profile] {
      await load(store, profile: profile)
      Task { await reconnect() }
    }
  }
}

/// One instance per window. The account owns the workers, Draft repository and delivery processor.
@Observable public final class MobileScene {
  let pins: MobilePins
  private let recents: RecentSearches
  let calendars: Calendars?
  private let calendarSignIn: CalendarSignIn?
  /// The active Profile's calendar. Nil where the account has no calendar access to offer.
  private(set) var calendar: CalendarPage?
  /// Whether the calendar stands in for the list and the reader.
  var showsCalendar = false
  var pinError: String?
  /// The message that Snooze Until is open for.
  var snoozing: SnoozeRequest?

  func canSnooze(_ row: MailboxProjection.Row) -> Bool {
    pins.snoozes && composer == nil && inbox.canSnooze(row)
  }

  /// A message that became a draft takes no new time, but its Thread can still return.
  func canUnsnooze(_ row: MailboxProjection.Row) -> Bool {
    pins.snoozes && composer == nil && row.snooze != nil
  }

  /// Hides the Thread from the Inbox, or brings it back with nil.
  func snooze(_ row: MailboxProjection.Row, _ snooze: Snooze?) {
    // A refresh can change the message while the picker is open.
    guard !retired, let row = inbox.snapshot?.row(row.id),
      snooze == nil ? canUnsnooze(row) : canSnooze(row)
    else { return }
    let inbox = inbox
    Task {
      do {
        try await inbox.snooze(row.id) { try await pins.snooze(row, snooze) }
        catalog.announceSnooze(snooze)
      } catch is SnoozeTimePassed {
        pinError = catalog.text("snooze.timePassed")
      } catch { pinError = catalog.text(snooze == nil ? "snooze.endFailed" : "snooze.failed") }
    }
  }

  func setPin(_ row: MailboxProjection.Row, pinned: Bool) {
    Task {
      guard !retired, inbox.snapshot?.row(row.id) != nil else {
        return
      }
      do { try await pins.set(row, pinned: pinned, in: profileMailboxes) } catch {
        pinError = catalog.text(pinned ? "pins.pinFailed" : "pins.unpinFailed")
      }
    }
  }

  public let writing: WritingSettings?
  public var signatureIdentities: [WritingSettings.Identity] {
    connections.compactMap(WritingSettings.Identity.init)
  }
  let connections: [InboxConnection]
  let drafts: DraftRepository
  let catalog: InterfaceCatalog
  private let transfer: (@Sendable () -> any RemoteImages)?
  private let preferences: PreferenceStore?
  private var defaultSenders: [String: Draft.Sender] = [:]
  private var defaultAliases: [String: Draft.Sender] = [:]
  private var senderRevisions: [String: String]? = [:]
  public var senderRevision: String? { senderRevisions?[activeProfile] }
  private var aliases: [MailboxScope: [Draft.Sender]] = [:]
  private var knownAliases: [MailboxScope: [Draft.Sender]] = [:]
  private var aliasRevision = 0
  let outbox: OutboxProcessor?
  /// The active Profile's Outbox, with the actions that the Mac also offers.
  private(set) var outgoing: Outgoing?
  /// The Outbox while it stands in for the list. A search lists matching mail instead.
  var shownOutbox: Outgoing? { outgoing?.folder == .outbox && !searching ? outgoing : nil }
  /// A question that Outbox actions ask before they could lose or repeat a message.
  private(set) var question: Outgoing.Question?
  @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
  /// The mailbox on screen, by identity rather than position. The combined views keep the last one,
  /// whose Profile they list.
  private(set) var selection: MailboxScope
  private(set) var destination: MailboxDestination
  private(set) var mailboxes = SidebarMailboxes()
  private(set) var profiles = [ProfileDetails]()
  var collapsed = Set<String>()
  /// Mailboxes takes the list's place: iPhone's first page, and the sidebar of an iPad window that
  /// is too narrow for three columns.
  var showsMailboxes = false {
    didSet {
      guard showsMailboxes else { return }
      inbox.forgetStep()
      keepPlace()
    }
  }
  private(set) var inbox: InboxModel
  /// The selection always names one of `connections`, which a scene never changes.
  var connection: InboxConnection {
    connections.first { $0.worker.scope == selection } ?? connections[0]
  }
  public var activeProfile: String { connection.profile }
  var composer: ComposerModel? {
    didSet {
      moveRequests += 1
      if composer != nil { inbox.forgetLinks() }
    }
  }
  var compact = false
  var commandSource: UUID?
  var palette = false {
    didSet {
      moveRequests += 1
      if !palette {
        commandSource = nil
        movePicker = false
        requestedMove = nil
      }
    }
  }
  /// The palette shows its Move picker, whose wider field covers the iPad list's Refresh button.
  var movePicker = false
  /// Consumed by the next palette only. A replacement palette starts at its command list.
  var requestedMove: (target: MailboxProjection.ID, peers: [SearchCoordinator.MoveTarget])?
  /// A later shortcut or a visit to a text field or palette supersedes a pending folder read.
  @ObservationIgnored private var moveRequests = 0

  /// A Draft is open or on its way, which would put its composer under an open picker.
  private var composing: Bool { composer != nil || opening || undoing }

  var moveShortcutTarget: MailboxProjection.ID? {
    guard !retired, !account, !draftList, !editingFilters, !searchFocused, !palette,
      !composing, !inbox.saving, !inbox.readOnly, readerMailbox != nil
    else { return nil }
    return inbox.selected?.id
  }

  private var movesLocally: Bool { inbox.canArchive || !inbox.destinations.isEmpty }

  /// Whether the open message can go to a folder, Archive or another connection.
  var offersMove: Bool {
    guard !composing, !inbox.saving, !inbox.readOnly, readerMailbox != nil,
      let row = inbox.selected
    else { return false }
    return movesLocally
      || (profileMailboxes.count > 1 && inbox.snapshot?.canTransfer(row) == true)
  }

  /// Opens the picker at once for a tap. Other connections' folders load inside it.
  func openMovePicker() {
    guard offersMove, let target = inbox.selected?.id else { return }
    requestedMove = (target, [])
    palette = true
  }

  /// Opens the picker for V, once the message is known to have a destination.
  func openMovePicker(for target: MailboxProjection.ID) async {
    guard moveShortcutTarget == target else { return }
    var peers = [SearchCoordinator.MoveTarget]()
    // Archive and the message's own folders are immediately available. Only wait for other
    // connections when one of them would have to provide the first enabled row.
    if !movesLocally {
      moveRequests += 1
      let request = moveRequests
      let model = inbox
      let selections = model.selections
      peers = await model.moveTargets(for: target)
      guard request == moveRequests, !peers.isEmpty, model === inbox,
        model.selections == selections,
        moveShortcutTarget == target
      else { return }
    }
    requestedMove = (target, peers)
    palette = true
  }

  public var account = false {
    didSet {
      if account {
        inbox.forgetLinks()
      } else if oldValue {
        inbox.loadRefusedAttachments()
      }
    }
  }
  public var showSendingIdentities = false
  /// The mailbox whose password Settings shows when it opens at the mailboxes.
  public private(set) var settingsMailbox: MailboxScope.Connection.ID?
  var draftList = false {
    didSet { if draftList { inbox.forgetLinks() } }
  }
  var readerWidth: CGFloat = 0
  let hasSettings: Bool
  /// Asks the provider for access to one connection's mail again, then synchronizes it.
  @ObservationIgnored public var authorize: ((MailboxScope.Connection.ID) -> Void)?
  public typealias SavePDF =
    @MainActor (Data, String, @MainActor (URL) async throws -> Bool) async throws -> Bool
  let savePDF: SavePDF?
  var hasAccount: Bool { outbox != nil }
  var query = ""
  var filter = InboxFilter()
  var filtering = false {
    didSet {
      guard filtering else { return }
      showsMailboxes = false
      // The filter is of the list that the Outbox stands in for.
      outgoing?.folder = nil
      showsCalendar = false
      keepPlace()
    }
  }
  var editingFilters = false
  /// Whether Sync Status shows its details. They stay open as a pause turns into a failure.
  var syncDetails = false
  var syncSummary: SyncSummary? { SyncSummary(inbox.syncStatus, catalog: catalog) }
  var sidebarWidth: CGFloat = 0
  /// The room iPhone's lists leave to end above the search bar and most of its fade. The bar's
  /// inset does not reach into the navigation stack.
  var listEnd: CGFloat = 0
  /// Where No Thread Selected is in the window, which the title of Search Mail shares on iPad.
  var emptyReaderLine: CGFloat?
  var searchFocused = false {
    didSet { moveRequests += 1 }
  }
  var searching = false {
    didSet {
      if searching {
        cancelReveal()
        showsMailboxes = false
        showsCalendar = false
        if !oldValue {
          keepPlace()
          recents.read()
          coverReader()
        }
      } else {
        // The Outbox returns to its place, without a result that the search opened.
        if outgoing?.folder == .outbox { inbox.closeReader() }
        query = ""
        searchAll = false
        loaded()
      }
      outgoing?.covered = searching
    }
  }
  /// Search is open with nothing typed, so the recent searches cover the list.
  var startsSearch: Bool {
    searching && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  /// The active Profile's searches, newest first. Nil until they are read.
  var recentSearches: [String]? { recents[activeProfile] }

  /// Keeps the search that the person ran: they pressed Return, opened a result or chose it again.
  func keepSearch() {
    if searching { recents.add(query, in: activeProfile) }
  }

  func runSearch(_ text: String) {
    query = text
    keepSearch()
  }

  func removeSearch(_ text: String) { recents.remove(text, in: activeProfile) }

  /// The message that Search closed beside the list, whether its opening had marked it, and how far
  /// back the list went. It waits while its mailbox cannot be read, until another message opens.
  private struct Covered {
    let id: MailboxProjection.ID
    let settled: Bool
    let pages: Int
    /// Whether it came from the mail server and was never saved.
    let online: Bool
    /// The count of opened messages when the wait began.
    var waits: Int?
  }
  @ObservationIgnored private var closed: Covered?
  private var covered: Covered? {
    get { closed?.waits ?? inbox.openings == inbox.openings ? closed : nil }
    set { closed = newValue }
  }
  /// A lookup is opening that message again. Search can open once more before it ends.
  @ObservationIgnored private var uncovering = false

  /// Beside the list, the reader is empty until a result opens, also after a failed save.
  private func coverReader() {
    guard !compact else { return }
    if let id = inbox.selection {
      covered = Covered(
        id: id, settled: inbox.settledReader == id, pages: listedPages,
        online: inbox.selected?.found == true)
    } else {
      covered?.waits = nil
    }
    inbox.closeReader()
  }

  /// Closing Search opens that message again, also one that the list does not show.
  private func uncoverReader() {
    guard !searching, !uncovering, let covered else { return }
    let inbox = inbox, since = inbox.selections, openings = inbox.openings
    let scope = covered.id.thread.scope
    guard profileMailboxes.contains(where: { $0.worker.scope == scope }) else {
      self.covered = nil
      return
    }
    if inbox.snapshot?.rows.contains(where: { $0.id == covered.id }) == true {
      self.covered = nil
      inbox.select(covered.id)
      if covered.settled { inbox.endOpening() }
      return
    }
    func unreadable() -> Bool {
      inbox.snapshot?.coverage.contains { $0.scope == scope && $0.unreadable } == true
    }
    guard !unreadable() else {
      self.covered?.waits = openings
      return
    }
    uncovering = true
    revealTask = Task {
      let found = await inbox.reveal(
        covered.id.message, thread: false, in: scope, since: since, online: covered.online)
      // Opening Search again cancels the lookup.
      guard !Task.isCancelled else { return }
      uncovering = false
      guard found || !unreadable() else {
        self.covered?.waits = openings
        return
      }
      self.covered = nil
      if found, covered.settled, let open = inbox.selection,
        open.message == covered.id.message, open.thread.scope == scope
      {
        inbox.endOpening()
      }
    }
  }
  var profileMailboxes: [InboxConnection] { connections(in: activeProfile) }
  public func connections(in profile: String) -> [InboxConnection] {
    connections.filter {
      $0.worker.scope.account == connection.worker.scope.account && $0.profile == profile
    }
  }
  var allInboxes: Bool { destination == .allInboxes }
  var combined: Bool { destination.scope == nil || searchAll }
  var title: String { mailboxes.title(destination, catalog: catalog) }
  /// The mailbox, or the mailboxes together, that the list's subtitle names.
  var scopeName: String {
    if allInboxes { return catalog.text("inbox.allInboxes") }
    return destination.scope == nil ? catalog.text("mailboxes.allMailboxes") : connection.address
  }
  /// What a search covers: every Inbox, the open view or one mailbox's Inbox.
  var searchScope: String {
    if searchAll || allInboxes { return catalog.text("search.allMailboxes") }
    if case .mailbox(_, nil) = destination { return connection.address }
    return title
  }
  var filterMailboxes: [InboxConnection] {
    guard destination.scope == nil, let snapshot = inbox.snapshot else { return [] }
    let visible = Set(snapshot.coverage.map(\.scope))
    return profileMailboxes.filter { visible.contains($0.worker.scope) }
  }

  private var notices = [String: InboxModel.Notices]()

  private func replaceInbox() {
    inbox.select(nil)
    let openings = inbox.openings
    inbox =
      combined
      ? InboxModel(
        workers: profileMailboxes.map(\.worker),
        // A mailbox hidden from All Inboxes still takes moved messages and has its own Sent mail.
        preferences: allInboxes || searchAll ? preferences : nil,
        readOnOpen: connection.readOnOpen, peers: connections.map(\.worker))
      : connection.model(peers: connections.map(\.worker))
    if let previous = notices[connection.profileBookmark] {
      inbox.notices = previous
    } else {
      notices[connection.profileBookmark] = inbox.notices
    }
    inbox.transfer = transfer
    inbox.openings = openings
  }

  var searchAll = false {
    didSet {
      guard oldValue != searchAll && destination.scope != nil else { return }
      let previous = inbox
      replaceInbox()
      inbox.keepUndo(of: previous)
    }
  }
  var readerMailbox: InboxConnection? {
    guard let id = inbox.selection else { return nil }
    return profileMailboxes.first { $0.worker.scope == id.thread.scope }
  }
  /// Whether signing in can help after `failure`. Otherwise its notice offers Try Again. Settings
  /// cannot take a new password for a mailbox saved without a server for sending.
  func offersSignIn(after failure: MailboxFailure, to mailbox: InboxConnection?) -> Bool {
    guard let mailbox, hasSettings, failure == .authorizationRequired else { return false }
    return mailbox.worker.provider != "imap" || mailbox.canSend
  }
  /// Opens where a refused mailbox gets its permission again.
  func signIn(to mailbox: InboxConnection) {
    guard let authorize, mailbox.worker.provider != "imap" else {
      // Settings asks for the password only once the mailbox itself was refused, and one message
      // can find that first. A known refusal stays, because a failed check would hide it.
      let status = inbox.snapshot?.coverage.first { $0.scope == mailbox.worker.scope }
      if status?.sync != .refused { Task { await mailbox.reconnect() } }
      return navigate(.sendingIdentities(mailbox.worker.scope.connection.id))
    }
    authorize(mailbox.worker.scope.connection.id)
  }
  /// Moves a message out of Trash or Spam. A reader opened from a notification or Search can
  /// still show the message in the Inbox, and on iPhone it would cover the toast with Undo.
  func moveToInbox(_ id: MailboxProjection.ID, from role: MailboxSelection.Role) {
    // A refresh replaces the reader under an open menu, so only the message and the role count.
    guard composer == nil else { return }
    inbox.change(.restore, id, removed: role) { [weak self] in
      guard let self else { return }
      announceChange("restore", catalog)
      if compact, inbox.selection == id { inbox.select(nil) }
    }
  }
  var newMessageSender: Draft.Sender? {
    if compact, let readerMailbox {
      if readerMailbox.canSend { return readerMailbox.sender }
    } else if destination.scope != nil, !showsCalendar, !(compact && showsMailboxes) {
      // The calendar and iPhone's Mailboxes page show no mailbox of their own.
      return connection.canSend ? connection.sender : nil
    }
    return profileSender
  }

  public var profileSender: Draft.Sender? {
    guard senderRevisions != nil else { return nil }
    return defaultSenders[activeProfile] ?? profileMailboxes.first(where: \.canSend)?.sender
  }

  public var sendingConnections:
    [(scope: MailboxScope, sender: Draft.Sender, provider: String, aliases: [Draft.Sender])]
  {
    profileMailboxes.filter(\.canSend).map {
      ($0.worker.scope, $0.sender, $0.providerLabel ?? $0.address, aliases[$0.worker.scope] ?? [])
    }
  }

  public func chooseDefault(
    _ scope: MailboxScope, replacing revision: String?,
    synchronize: (SessionCoordinator.SyncCommand) -> Void
  ) {
    guard !retired, senderRevisions != nil,
      let choice = sendingConnections.first(where: { $0.scope == scope })
    else { return }
    if outbox == nil {
      defaultSenders[activeProfile] = choice.sender
      defaultAliases[activeProfile] = nil
    } else {
      synchronize(.chooseSender(scope, address: choice.sender.address, replacing: revision))
    }
  }

  var senderProfileName: String {
    profile(activeProfile).name
  }

  func profile(_ id: String) -> ProfileDetails {
    profiles.first { $0.id == id }
      ?? (
        id, catalog.text(hasAccount ? "profiles.primary" : "profiles.sample"), nil, nil, false, nil
      )
  }

  /// The Profiles with a mailbox to show, in the account's order.
  public var openProfiles: [String] {
    let account = connection.worker.scope.account
    let own = connections.filter { $0.worker.scope.account == account }.map(\.profile)
    let known = profiles.map(\.id).filter(own.contains)
    return own.reduce(into: known) { if !$0.contains($1) { $0.append($1) } }
  }

  /// Reads the names, colors and icons again. A failed read keeps the last ones.
  private func readProfiles() {
    if let list = try? preferences?.profiles() { profiles = list }
  }

  public func senderDescription(_ sender: Draft.Sender) -> String {
    guard
      let mailbox = profileMailboxes.first(where: { $0.sender.connection == sender.connection }),
      let provider = mailbox.providerLabel
    else { return "" }
    return catalog.senderDetail(
      provider: provider, alias: mailbox.sender.address != sender.address,
      standard: sender == profileSender)
  }

  private var senders: [Draft.Sender] {
    profileMailboxes.filter(\.canSend).flatMap { [$0.sender] + (aliases[$0.worker.scope] ?? []) }
  }

  /// Lists a verified alias at once, in Sending Identities and in From.
  public func add(_ alias: Draft.Sender, in scope: MailboxScope) {
    guard !retired else { return }
    aliasRevision += 1
    func adding(_ list: [Draft.Sender]?) -> [Draft.Sender] {
      (list ?? []).filter { $0.address.lowercased() != alias.address.lowercased() } + [alias]
    }
    aliases[scope] = adding(aliases[scope]).sorted { $0.address < $1.address }
    knownAliases[scope] = adding(knownAliases[scope])
    composer?.senders = senders
  }

  public func refreshSenders() async {
    readProfiles()
    guard let outbox else { return }
    let profile = connection.profileBookmark
    for mailbox in profileMailboxes where mailbox.canSend {
      let scope = mailbox.worker.scope
      let revision = aliasRevision
      let choices = try? await outbox.aliases(in: scope)
      guard !retired, !Task.isCancelled, profile == connection.profileBookmark else { return }
      // This answer may predate an alias verified while it was read.
      guard revision == aliasRevision else { return await refreshSenders() }
      // A failed read keeps the list: the Outbox checks the alias again before each send.
      aliases[scope] = choices?.current ?? aliases[scope] ?? []
      if let choices {
        var seen = Set<String>()
        let earlier = knownAliases[scope] ?? []
        knownAliases[scope] = (choices.current + choices.known + earlier).filter {
          seen.insert($0.address.lowercased()).inserted
        }
      }
      composer?.senders = senders
    }
  }

  /// The providers, by Profile, of the mailboxes that wait for sign-in. They have no connection.
  /// Nil when they could not be read, so rows name the address.
  public var signedOut: [String: [String]]? = [:]

  /// The mailbox a row names in a view of several: its provider, or its address when another
  /// mailbox shares that provider.
  func rowMailbox(for id: MailboxProjection.ID) -> String? {
    let mailboxes = profileMailboxes
    guard combined,
      let mailbox = mailboxes.first(where: { $0.worker.scope == id.thread.scope })
    else { return nil }
    let provider = mailbox.providerName(catalog)
    let shared =
      mailboxes.count { $0.providerName(catalog) == provider } > 1
      || signedOut.map { $0[mailbox.profile]?.contains(mailbox.providerLabel ?? provider) == true }
        ?? true
    return shared ? mailbox.address : provider
  }
  var failure = false
  /// Forward refused, because the files of the original message are not known.
  var forwardRefused = false
  var undo: OutboxEntry?
  private var undoing = false
  private(set) var opening = false
  private var routed = false
  private var retired = false
  private var pending: Route?
  private var requested: (id: String, thread: Bool, online: Bool)?
  @ObservationIgnored private(set) var revealTask: Task<Void, Never>?
  // The place that this window opened with, until a person chooses another view.
  private var restored: String?
  private var restoredFolder: String?
  private var restoredPages = 0
  private var reopened = false
  /// This window's name among the saved places.
  private let window: String
  private let places: (any PlaceOperations)?
  /// The window's last place, also from the account's last runtime. It may not be saved yet, and
  /// it outlives the open message, which closes when the window hides its mail.
  @ObservationIgnored private var kept: (place: Place, saved: Bool)?
  @ObservationIgnored private(set) var reopening: Task<Void, Never>?
  @ObservationIgnored private var unsaved: Data?
  @ObservationIgnored private(set) var saving: Task<Void, Never>?
  /// The last runtime's saves of this window. They end first, so that none replaces a newer place.
  @ObservationIgnored private let earlierSaving: Task<Void, Never>?

  public init(
    connections: [InboxConnection], drafts: DraftRepository, outbox: OutboxProcessor?,
    defaultSenders: [String: Draft.Sender] = [:], catalog: InterfaceCatalog,
    preferences: PreferenceStore? = nil, writing: WritingSettings? = nil,
    pins: MobilePins = MobilePins(), recents: RecentSearches = RecentSearches(),
    calendars: Calendars? = nil, calendarSignIn: CalendarSignIn? = nil, settings: Bool = false,
    savePDF: SavePDF? = nil,
    transfer: (@Sendable () -> any RemoteImages)? = nil, window: String = "",
    places: (any PlaceOperations)? = nil, replacing previous: MobileScene? = nil
  ) {
    precondition(!connections.isEmpty && connections.allSatisfy { $0.workers.count == 1 })
    self.connections = connections
    self.pins = pins
    self.recents = recents
    self.calendars = calendars
    self.calendarSignIn = calendarSignIn
    self.savePDF = savePDF
    self.window = window
    self.places = places
    kept = previous?.kept
    earlierSaving = previous?.saving ?? previous?.earlierSaving
    self.preferences = preferences
    self.writing = writing
    self.drafts = drafts
    self.outbox = outbox
    hasSettings = outbox != nil || settings
    self.catalog = catalog
    self.transfer = transfer
    let initial =
      outbox == nil
      ? connections[0]
      : connections.first {
        $0.profile == Self.startupProfile(account: $0.worker.scope.account.id)
      } ?? connections[0]
    selection = initial.worker.scope
    destination = .mailbox(initial.worker.scope, folder: nil)
    inbox = initial.model(peers: connections.map(\.worker))
    // A refused action stays reported when a mailbox's attempt replaces the runtime.
    previous?.inbox.keepFailures()
    notices = previous?.notices ?? [:]
    for notice in notices.values { notice.keep(connections) }
    if let previous = notices[initial.profileBookmark] { inbox.notices = previous }
    notices[initial.profileBookmark] = inbox.notices
    inbox.transfer = transfer
    for item in connections {
      let scope = item.worker.scope
      knownAliases[scope] = item.previousAliases.map {
        Draft.Sender(connection: scope.connection.id, address: $0)
      }
      if outbox == nil { aliases[scope] = knownAliases[scope] }
    }
    updateDefaults(defaultSenders, revisions: [:])
    readProfiles()
    followOutbox()
    followCalendar()
  }

  /// Shows the active Profile's calendars from here on.
  private func followCalendar() {
    guard let calendars, let calendarSignIn else { return }
    let id = activeProfile
    calendar = CalendarPage(
      calendars, profile: id, name: { [weak self] in self?.profile(id).name ?? "" },
      suggesting: calendarAddress(in: id), catalog: catalog, present: calendarSignIn)
    #if os(iOS)
      if UIDevice.current.userInterfaceIdiom == .pad { calendar?.layout = .week }
    #endif
  }

  /// The Google address that a Profile's calendar sign-in suggests.
  public func calendarAddress(in profile: String) -> String? {
    connections(in: profile).first { $0.worker.provider == "gmail" }?.address
  }

  /// Lists the active Profile's Outbox from here on.
  private func followOutbox() {
    guard let outbox else { return }
    answerQuestion(false)
    let next = Outgoing(
      profile: activeProfile, outbox: outbox, catalog: catalog,
      open: { [weak self, profile = activeProfile] in self?.edit($0, in: profile) })
    next.openRefused = { [weak self, profile = activeProfile] in
      self?.edit($0, in: profile, refused: $1)
    }
    next.confirm = { [weak self] question in
      // The wait must not keep a closed window's scene, whose end answers no.
      await withCheckedContinuation {
        guard let self else { return $0.resume(returning: false) }
        self.answerQuestion(false)
        self.answer = $0
        self.question = question
      }
    }
    next.isCurrent = { [weak self, weak next] in self?.outgoing === next }
    next.openInvitation = { [weak self] entry, message in
      guard let self,
        let mailbox = connections.first(where: {
          entry.belongs(to: $0.worker.scope) && $0.profile == self.activeProfile
        })
      else { self?.failure = true; return }
      // An Outbox that empties while still open would close the message.
      outgoing?.folder = nil
      reveal(mailbox.worker.scope, message, online: true)
    }
    next.outboxEmptied = { [weak self] in
      // An open Mailboxes stays, and only what it covers changes.
      guard let self else { return }
      let shown = showsMailboxes
      switchTo(.allInboxes)
      showsMailboxes = shown
    }
    outgoing = next
    Task { await next.reload() }
  }

  isolated deinit { answer?.resume(returning: false) }

  func answerQuestion(_ value: Bool) {
    question = nil
    answer?.resume(returning: value)
    answer = nil
  }

  /// Opens a Draft that left the Outbox. A Draft that is already open closes first.
  private func edit(_ draft: Draft, in profile: String, refused: (any Error)? = nil) {
    if undo?.id == draft.id { undo = nil }
    // If the person changed the Profile meanwhile, it waits in its own Profile's Drafts.
    guard activeProfile == profile else { return }
    navigate(.draft(draft.id, refused: refused))
  }

  public func updateDefaults(
    _ values: [String: Draft.Sender], revisions: [String: String]?, aliasProfiles: Set<String> = []
  ) {
    defaultSenders = values
    defaultAliases = values.filter { aliasProfiles.contains($0.key) }
    senderRevisions = revisions
    for item in connections {
      let scope = item.worker.scope
      if let sender = values[item.profile], sender.connection == item.sender.connection,
        sender != item.sender, knownAliases[scope]?.contains(sender) != true
      {
        knownAliases[scope, default: []].append(sender)
      }
    }
  }

  private static func startupProfile(account: String) -> String {
    UserDefaults.standard.string(forKey: "dev.unwired.preference.startup-profile:\(account)")
      ?? "default"
  }

  public func checkpoint() {
    guard let composer, !composer.closed, !composer.busy else { return }
    composer.collectText()
    Task { try? await composer.session.checkpoint() }
  }

  /// Returns an open composer's last text for the account's next runtime.
  @discardableResult func retire() -> UnsavedDraft? {
    retired = true
    answerQuestion(false)
    cancelReveal()
    pending = nil
    inbox.select(nil)
    return composer?.retire()
  }

  /// Digests, a Unified Mailbox's role and a count.
  struct Place: Equatable {
    var mailbox, unifiedProfile, view, reader: String?
    var pages = 0
  }

  /// Nil once the account's next runtime took over, whose window continues from it.
  var place: Place? {
    guard !retired else { return nil }
    // A relaunch reopens the message that Search covers.
    let open = inbox.selection ?? covered?.id
    let owner =
      profileMailboxes.first { $0.worker.scope == open?.thread.scope } ?? connection
    let outbox = open == nil && outgoing?.folder == .outbox
    let view: String? =
      switch destination {
      case .allInboxes, .search: nil
      case .snoozed: "SNOOZED"
      case .pins: "PINS"
      case .unified(let role): role.rawValue
      // A result of a Search in every mailbox reopens in its mailbox's Inbox.
      case .mailbox(_, let folder):
        searchAll && inbox.selection != nil ? nil : folder.map { owner.bookmark(folder: $0) }
      }
    return Place(
      mailbox: owner.bookmark(),
      unifiedProfile: outbox || showsCalendar || destination.scope == nil
        ? connection.profileBookmark : nil,
      view: showsCalendar
        ? "CALENDAR"
        : outbox ? (outgoing?.emptied == true ? nil : "OUTBOX") : view ?? restoredFolder,
      reader: open.map { owner.bookmark($0.message) } ?? restored,
      pages: inbox.selection == nil ? pagesBehindSearch : listedPages)
  }

  /// How many older pages the list shows.
  private var listedPages: Int { inbox.snapshot?.coverage.map(\.revealed).max() ?? 0 }
  /// How many of them it shows again once it lists what Search or a relaunch covers.
  private var pagesBehindSearch: Int { covered?.pages ?? restoredPages }

  /// The saved form of a `Place`. It names the mailbox, so that removing the mailbox clears it. What
  /// is left reopens the Profile.
  private struct SavedPlace: Codable {
    struct View: Codable { var mailbox, folder, unified: String? }
    struct Selection: Codable {
      let mailbox, id: String
      let pages: Int
    }
    let profile: String
    let view: View
    let selected: Selection?
  }

  /// Saves the place at once, because iOS gives an app that it ends on screen no later chance. A
  /// choice that leaves the place as it is calls this too, so that an earlier one being read or
  /// waiting for its Profile does not open over it, now or in the next launch.
  func keepPlace() {
    guard let place else { return }
    reopening?.cancel()
    kept = (place, false)
    guard let places,
      let owner = connections.first(where: { $0.bookmark() == place.mailbox })
    else { return }
    let mailbox = owner.worker.scope.connection.id.rawValue
    let unified = place.unifiedProfile != nil
    unsaved = try? JSONEncoder().encode(
      SavedPlace(
        profile: owner.profile,
        view: .init(
          mailbox: mailbox, folder: unified ? nil : place.view,
          unified: unified ? place.view ?? "INBOXES" : nil),
        selected: place.reader.map { .init(mailbox: mailbox, id: $0, pages: place.pages) }))
    guard saving == nil else { return }
    saving = Task {
      await earlierSaving?.value
      while let next = unsaved {
        unsaved = nil
        let saved = (try? await places.save(next, window: window)) != nil
        if unsaved == nil { kept?.saved = saved }
      }
      saving = nil
    }
  }

  /// Opens this window where it last was. A place that cannot open now, as while its mailbox is
  /// unavailable, stays saved until the person goes elsewhere.
  func reopen() {
    if let kept {
      restore(kept.place)
      if reopened { keepPlace(); return }
    }
    guard let places else { return }
    let start = place
    reopening = Task {
      guard let data = try? await places.place(window: window),
        let saved = try? JSONDecoder().decode(SavedPlace.self, from: data),
        // The person can already have gone elsewhere, or chosen the list that is open.
        !Task.isCancelled, place == start, !searching,
        // Only a removal takes the mailbox from a saved place. Any other place that did not open
        // waits for its mailbox, and one that was not saved has only earlier places here.
        kept.map({ $0.saved && saved.view.mailbox == nil }) ?? true
      else { return }
      let peers = connections(in: saved.profile)
      let named = peers.first { $0.worker.scope.connection.id.rawValue == saved.view.mailbox }
      let unified = saved.view.unified != nil || saved.view.mailbox == nil
      restore(
        Place(
          mailbox: named?.bookmark(), unifiedProfile: unified ? peers.first?.profileBookmark : nil,
          view: unified ? saved.view.unified : saved.view.folder, reader: saved.selected?.id,
          pages: saved.selected?.pages ?? 0))
      if reopened, let place { kept = (place, true) }
    }
  }

  func restore(_ place: Place) {
    guard !routed, composer == nil, !opening else { return }
    let named = connections.first { $0.bookmark() == place.mailbox }
    if let profile = place.unifiedProfile {
      // A mailbox that is gone keeps the view of its Profile's others, without the message.
      let owner = named.flatMap { $0.profileBookmark == profile ? $0 : nil }
      guard let target = owner ?? connections.first(where: { $0.profileBookmark == profile })
      else { return }
      let role = place.view.flatMap(MailboxSelection.Role.init(rawValue:))
      switchTo(
        place.view == "PINS"
          ? .pins : place.view == "SNOOZED" ? .snoozed : role.map { .unified($0) } ?? .allInboxes,
        in: target.worker.scope)
      if place.view == "OUTBOX" { outgoing?.showOutbox() }
      showsCalendar = place.view == "CALENDAR" && calendar != nil
      if owner == nil { return }
    } else if let named {
      switchTo(.mailbox(named.worker.scope, folder: nil))
      restoredFolder = place.view
    } else {
      return
    }
    restored = place.reader
    restoredPages = place.reader == nil ? 0 : place.pages
    reopened = true
  }

  /// What the list reads. A new value starts the read again.
  struct Listing: Equatable {
    let inbox: ObjectIdentifier
    let query: String
    /// Whether it reads Pins. Nil until they can be read.
    let pins: Bool?
  }
  var listing: Listing {
    Listing(
      inbox: ObjectIdentifier(inbox), query: query,
      pins: destination == .pins && !searchAll
        ? pins.pinned(in: activeProfile).map { _ in true } : false)
  }

  func observe() async {
    await reopening?.value
    guard !Task.isCancelled else { return }
    let current = inbox
    if let saved = restoredFolder {
      // Only the folder's digest is saved, so its mailbox's own folders name it before the first list.
      let mailbox = connection
      current.markUnavailable(false)
      let saves = await mailbox.worker.savedCoverage()
      guard current === inbox, !Task.isCancelled else { return }
      // Saved mail that cannot be read now does not mean that the folder is gone.
      guard saves.failure == nil else { current.markUnavailable(); return }
      restoredFolder = nil
      let offered =
        saves.sectionFolders.map(\.id) + (mailbox.worker.hasGmailArchive ? ["ARCHIVED"] : [])
      if let folder = offered.first(where: { mailbox.bookmark(folder: $0) == saved }) {
        destination = .mailbox(selection, folder: folder)
      } else {
        restored = nil
      }
    }
    await readHidden()
    guard current === inbox, !Task.isCancelled else { return }
    let query = query, pins = pins, profile = activeProfile
    guard let readsPins = listing.pins else {
      current.markUnavailable(false)
      await pins.read(profile)
      if !Task.isCancelled, pins.pinned(in: profile) == nil { current.markUnavailable() }
      return
    }
    // A changed set of Pins lists again in the same read, which keeps the open message.
    var listed = pins.pinned(in: profile)
    let following = Task {
      guard readsPins else { return }
      // Another Profile's Pins change the same store.
      for await latest in Observations({ pins.pinned(in: profile) }) where latest != listed {
        listed = latest
        await current.pinsChanged()
      }
    }
    defer { following.cancel() }
    await current.observe(
      profile: profile, view: searchAll ? .inboxes : destination.selection,
      pins: { readsPins ? pins.pinned(in: profile) ?? [] : [] },
      query: query, initialPages: query.isEmpty ? pagesBehindSearch : 0, observeOthers: true,
      automatic: reopened
    ) { [weak self] value in
      guard let self, current === inbox else { return nil }
      var learned = mailboxes
      learned.learn(value.coverage + value.otherConnections)
      if learned != mailboxes { mailboxes = learned }
      // Its mailbox may list it again, which this window shows next.
      if covered?.waits != nil { Task { self.uncoverReader() } }
      // A folder the provider removed lists its mailbox's Inbox, so the window names the Inbox.
      if case .mailbox(let mailbox, let folder?) = destination,
        folder != "ARCHIVED" || !connection.worker.hasGmailArchive,
        value.coverage.contains(where: \.dropped)
      {
        // The open message reopens if the Inbox lists it.
        if let open = current.selection { restored = readerMailbox?.bookmark(open.message) }
        let settled = current.settledReader
        destination = .mailbox(mailbox, folder: nil)
        // A new read, so the folder's return does not list its mail as the Inbox.
        replaceInbox()
        inbox.settled = settled
        return nil
      }
      return reopen(in: value)
    }
  }

  /// Reads which mailboxes the active Profile hides from All Inboxes.
  func readHidden() async {
    let current = inbox, mailboxes = profileMailboxes.map(\.worker)
    guard let preferences,
      let visible = try? await preferences.visibleInboxes(mailboxes, profile: activeProfile),
      current === inbox, !Task.isCancelled
    else { return }
    self.mailboxes.hidden = Set(mailboxes.map(\.scope.connection.id))
      .subtracting(visible.map(\.scope.connection.id))
  }

  /// The restored message, once its mailbox lists it. That mailbox may still bring it back if it
  /// could not be read.
  private func reopen(in value: MailboxProjection) -> MailboxProjection.ID? {
    // Search leaves the reader empty, and closing it brings the message back.
    guard let saved = restored, query.isEmpty, !searching else { return nil }
    let owners = profileMailboxes
    let row =
      inbox.selection != nil
      ? nil
      : value.rows.first { row in
        owners.contains {
          $0.worker.scope == row.id.thread.scope && $0.bookmark(row.id.message) == saved
        }
      }
    if row != nil || inbox.selection != nil
      || !value.coverage.contains(where: { $0.scope == connection.worker.scope && $0.unreadable })
    {
      restored = nil
      restoredPages = 0
    }
    return row?.id
  }

  /// Learns the saved mail that the window does not follow: the other Profiles', for their menu,
  /// and this one's while its list cannot be read.
  func readSavedMailboxes() async {
    for connection in connections
    where inbox.unavailable || connection.profile != activeProfile {
      let status = await connection.worker.savedCoverage()
      guard !Task.isCancelled else { return }
      var learned = mailboxes
      learned.learn([status])
      if learned != mailboxes { mailboxes = learned }
    }
  }

  func loaded() {
    guard inbox.loadedQuery == "", let snapshot = inbox.snapshot else { return }
    uncoverReader()
    if let id = reopen(in: snapshot) { inbox.select(id) }
    let connection = connection
    if let requested {
      self.requested = nil
      let row = snapshot.rows.first {
        requested.thread ? $0.id.thread.thread == requested.id : $0.id.message == requested.id
      }
      inbox.forgetStep()
      inbox.select(row?.id)
      failure = false
      guard row == nil else { return }
      // Older or moved mail is not listed. Look it up in the connection's saved mail. Any later
      // selection, as by another destination, navigation or retirement, supersedes the lookup.
      let inbox = inbox, since = inbox.selections
      revealTask = Task {
        let found = await inbox.reveal(
          requested.id, thread: requested.thread, in: connection.worker.scope, since: since,
          online: requested.online)
        if !found, !Task.isCancelled, inbox.selections == since, inbox === self.inbox {
          failure = true
        }
      }
    }
  }

  /// When the Inbox that iPad's heading names was last up to date: its oldest shown mailbox. Only
  /// the Inbox saves that time, and Sync Status speaks for a mailbox that is not up to date.
  var updatedAt: Date? {
    guard destination.isInbox, inbox.syncStatus == .idle else { return nil }
    return inbox.syncRows(connections).updated
  }

  var showsCurrentResults: Bool {
    inbox.loadedQuery == query
      && (!searching || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  /// The recent searches cover the list as it was, so that it is in its place when Search closes.
  func listedRows(_ rows: [MailboxProjection.Row], now: Date) -> [MailboxProjection.Row] {
    startsSearch && inbox.loadedQuery == query
      ? rows.filter { shows($0, now: now) } : visibleRows(rows, now: now)
  }

  func visibleRows(_ rows: [MailboxProjection.Row], now: Date) -> [MailboxProjection.Row] {
    guard showsCurrentResults else { return [] }
    return rows.filter { shows($0, now: now) }
  }

  private func shows(_ row: MailboxProjection.Row, now: Date) -> Bool {
    guard filtering && (!searching || startsSearch) else { return true }
    return !filter.excluded.contains(row.id.thread.scope) && filter.includes(row.message, now: now)
  }

  /// The messages that the list shows above and below the open one, and the older mail to load while
  /// none is below, because the reader covers the end of the list, which loads it otherwise.
  struct ReaderNeighbors {
    var previous, next: MailboxProjection.ID?
    var older: MailboxProjection.Page?
  }

  /// Opening a message can end its own place in a filtered list, so the whole list's order finds its
  /// neighbors. A message held outside the list has none.
  var readerNeighbors: ReaderNeighbors {
    guard !composing, showsCurrentResults, let snapshot = inbox.snapshot else { return .init() }
    let rows = snapshot.rows + snapshot.online
    guard let index = rows.firstIndex(where: { $0.id == inbox.selection }) else { return .init() }
    let now = Date.now
    let next = rows[(index + 1)...].first { shows($0, now: now) }?.id
    return ReaderNeighbors(
      previous: rows[..<index].last { shows($0, now: now) }?.id, next: next,
      older: next == nil && !searching ? snapshot.nextPage : nil)
  }

  func step(to neighbor: KeyPath<ReaderNeighbors, MailboxProjection.ID?>) {
    if let id = readerNeighbors[keyPath: neighbor] { inbox.step(to: id) }
  }

  func applyFilter(_ value: InboxFilter) {
    filter = value
    filtering = value.active
    reconcileFilter(visible: filterMailboxes.map(\.worker.scope))
    editingFilters = false
  }

  func reconcileFilter(visible: [MailboxScope]) {
    filter.excluded.formIntersection(visible.count > 1 ? visible : [])
    if !filter.active {
      filtering = false
      filter = InboxFilter()
    }
  }

  private func switchTo(_ next: MailboxDestination, in mailbox: MailboxScope? = nil) {
    let target = next.scope ?? mailbox ?? selection
    guard let owner = connections.first(where: { $0.worker.scope == target }) else { return }
    applyFilter(InboxFilter(unread: false))
    // Going to the Inbox of a mailbox whose saved folder is still being found ends that search.
    let finding = restoredFolder != nil
    requested = nil
    restored = nil
    restoredFolder = nil
    restoredPages = 0
    reopened = false
    covered = nil
    searching = false
    showsMailboxes = false
    if target != selection || next != destination || finding {
      let moved = owner.profileBookmark != connection.profileBookmark
      if moved { undo = nil }
      selection = target
      destination = next
      replaceInbox()
      if moved {
        followOutbox()
        followCalendar()
      }
    }
  }

  enum Route {
    case list(MailboxDestination), calendar, profile(String), profileOutbox(String)
    case incoming(MailDestination)
    case draft(Draft.ID, refused: (any Error)?)
    case inbox, allInboxes, search, outbox, drafts, account
    case sendingIdentities(MailboxScope.Connection.ID? = nil)
  }

  func navigate(_ route: Route) {
    guard !retired, !opening else { return }
    // Choosing the current Profile again changes nothing, so an open composer stays.
    if case .profile(activeProfile) = route { keepPlace(); return }
    palette = false
    editingFilters = false
    guard let composer else { show(route); return }
    guard pending == nil, !composer.busy, !composer.question else { return }
    // The list can load while the composer closes, and must not open an earlier destination. The
    // message that Search closed still opens, as Keep Editing can end the move.
    if !uncovering { cancelReveal() }
    pending = route
    Task {
      await composer.perform(.close)
      if !composer.closed && !composer.question { pending = nil }
    }
  }

  /// A Profile whose mailboxes all wait for sign-in has no Inbox here, and so no Outbox.
  public func showsOutbox(in profile: String) -> Bool { !connections(in: profile).isEmpty }

  /// Leaves Settings for the Profile's Outbox.
  public func showOutbox(in profile: String) {
    navigate(.profileOutbox(profile))
  }

  func finishNavigation() {
    guard let pending else { return }
    self.pending = nil
    show(pending)
  }

  public func receive(_ destination: MailDestination) {
    routed = true
    navigate(.incoming(destination))
  }

  private func show(_ route: Route) {
    if case .profileOutbox(let id) = route {
      guard showsOutbox(in: id) else { return }
      if id != activeProfile { show(.profile(id)) }
      return show(.outbox)
    }
    defer {
      switch route {
      case .drafts, .draft, .account, .sendingIdentities: break
      // The route can end where the window already was, and then nothing else saves the place.
      default: keepPlace()
      }
    }
    cancelReveal(for: route)
    account = false
    showSendingIdentities = false
    draftList = false
    switch route {
    // These cover the list or leave it as it is.
    case .drafts, .draft, .account, .sendingIdentities: break
    case .search, .outbox: showsCalendar = false
    case .list, .calendar, .profile, .profileOutbox, .incoming, .inbox, .allInboxes:
      outgoing?.folder = nil
      showsCalendar = false
    }
    switch route {
    case .profile(let id):
      guard let owner = connections(in: id).first else { return }
      let shown = showsMailboxes
      inbox.select(nil)
      switchTo(.allInboxes, in: owner.worker.scope)
      // Its mailboxes replace the last Profile's where the person chose it.
      showsMailboxes = shown
    case .profileOutbox: break
    case .allInboxes: list(.allInboxes)
    case .inbox: list(.mailbox(selection, folder: nil))
    case .list(let next): list(next)
    case .search:
      searching = true
      inbox.select(nil)
    case .account: account = true
    case .sendingIdentities(let mailbox):
      showSendingIdentities = true
      settingsMailbox = mailbox
      account = true
    case .drafts:
      draftList = true
      drafts.requestSync()
    case .draft(let id, let refused): open(id: id, refused: refused)
    case .outbox:
      leaveList()
      applyFilter(InboxFilter(unread: false))
      outgoing?.showOutbox()
    case .calendar:
      leaveList()
      showsCalendar = calendar != nil
    case .incoming(let destination): handle(destination)
    }
  }

  /// Closes the reader for a page that stands in for the list. A message still being restored must
  /// not open over it.
  private func leaveList() {
    inbox.closeReader()
    restored = nil
    restoredPages = 0
    covered = nil
    searching = false
    showsMailboxes = false
  }

  private func list(_ next: MailboxDestination) {
    inbox.select(nil)
    covered = nil
    restored = nil
    restoredPages = 0
    if next != destination || restoredFolder != nil {
      switchTo(next)
    } else {
      let before = listing
      searching = false
      inbox.openAgain(relisting: listing != before)
    }
    showsMailboxes = false
  }

  private func handle(_ destination: MailDestination) {
    switch destination {
    case .message(let account, let connection, let epoch, let message):
      guard
        let target = connections.first(where: {
          let scope = $0.worker.scope
          return scope.account.id == account && scope.connection.id == connection
            && scope.connection.epoch == epoch
        })
      else { failure = true; return }
      reveal(target.worker.scope, message)
    case .reminder(let account, let id):
      guard account == connection.worker.scope.account.id else { failure = true; return }
      open(id: id, reminder: true)
    case .link(let url):
      if url.scheme?.lowercased() == "unwired-mail" { follow(url); return }
      guard senderRevisions != nil else { failure = true; return }
      do {
        let owner = connection.worker.scope.account.id
        let profile = hasAccount ? Self.startupProfile(account: owner) : connection.profile
        let candidates = connections.filter {
          $0.worker.scope.account.id == owner && $0.profile == profile
        }
        let sender = defaultSenders[profile] ?? candidates.first(where: \.canSend)?.sender
        guard let sender,
          let target = candidates.first(where: { $0.sender.connection == sender.connection })
            ?? candidates.first
        else { throw DraftFailure.unavailable }
        let draft = try sender.message(link: url)
        switchTo(.mailbox(target.worker.scope, folder: nil))
        open(new: draft)
      } catch { failure = true }
    }
  }

  private func cancelReveal(for route: Route? = nil) {
    requested = nil
    if uncovering {
      switch route {
      // These only cover the list, so the message that Search closed still opens behind them.
      case .account, .sendingIdentities, .drafts, .draft, .incoming(.reminder): return
      // Search keeps the message for its next close.
      case .search, nil: break
      default: covered = nil
      }
      uncovering = false
    }
    revealTask?.cancel()
  }

  private func reveal(
    _ target: MailboxScope, _ id: String, thread: Bool = false, online: Bool = false
  ) {
    switchTo(.mailbox(target, folder: nil))
    requested = (id, thread, online)
    loaded()
  }

  // Expo Router's message and thread links. Legacy links address the Default Profile.
  private func follow(_ url: URL) {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.user == nil, parts.password == nil, parts.port == nil
    else { failure = true; return }
    if (parts.host ?? "").isEmpty && parts.path.isEmpty { show(.inbox); return }
    let items = parts.queryItems ?? []
    let path = parts.percentEncodedPath.split(separator: "/")
    let selectedProfile = items.first { $0.name == "profileId" }
    let legacy = connection.worker.scope.profile == nil ? "personal" : "default"
    let profile = selectedProfile == nil ? legacy : selectedProfile?.value
    guard let profile, !profile.isEmpty, let kind = parts.host,
      ["message", "thread"].contains(kind),
      path.count == 1, let id = path[0].removingPercentEncoding, !id.isEmpty,
      Set(items.map(\.name)).count == items.count,
      let mailbox = items.first(where: { $0.name == "mailbox" })?.value
        .flatMap(MailboxScope.Connection.ID.init),
      items.allSatisfy({
        $0.name == "mailbox" || ($0.name == "profileId" && $0.value == profile)
          || ($0.name == "folder" && $0.value?.isEmpty == false)
      }),
      let target = connections.first(where: {
        $0.profile == profile && $0.worker.scope.connection.id == mailbox
      })
    else { failure = true; return }
    reveal(target.worker.scope, id, thread: kind == "thread")
  }

  func undoSend(_ entry: OutboxEntry) {
    guard !undoing, entry == undo, let outbox else { return }
    undoing = true
    let profile = connection.profile
    Task {
      defer { undoing = false }
      do {
        let draft = try await outbox.undo(entry, profile: profile)
        if entry == undo { undo = nil }
        if connection.profile == profile, composer == nil { open(id: draft.id) }
      } catch { failure = true }
    }
  }

  var canRespond: Bool {
    // Do not choose the primary sender while the first alias lookup is still in flight.
    guard let mailbox = readerMailbox, mailbox.canSend, aliases[mailbox.worker.scope] != nil else {
      return false
    }
    return inbox.body != nil && (!hasAccount || inbox.presentation?.correspondence != nil)
      && !opening && composer == nil
  }

  func respond(_ kind: Draft.Response.Kind) {
    guard canRespond, let mailbox = readerMailbox, let message = inbox.selected?.message,
      let body = inbox.body
    else { return }
    let reader = inbox.presentation
    if kind == .forward, reader?.attachmentInventoryComplete != true {
      forwardRefused = true
      return
    }
    // The search index may include Bcc. Only the opened body supplies correspondence headers.
    var headers = reader?.correspondence ?? [:]
    if headers["from"] == nil { headers["from"] = message.address }
    let identities = profileMailboxes.flatMap {
      [$0.sender] + (knownAliases[$0.worker.scope] ?? [])
    }
    let sender = mailbox.sender.receiving(headers, among: identities)
    let draft = sender.response(
      kind, message: message.id, thread: message.thread,
      subject: message.subject, headers: headers, received: message.receivedAt,
      readable: body.plainText,
      identities: identities.map(\.address), files: reader?.attachments ?? [])
    let files = kind == .forward ? reader.map { $0.attachments.map($0.forwardedFile) } : nil
    open(new: draft, forwarding: files)
  }

  var recoveryProfile: String? {
    guard !retired, !opening, composer == nil, !account, !draftList, !editingFilters, !palette,
      !failure, !forwardRefused
    else { return nil }
    return connection.profile
  }

  func recovery(in profile: String) async -> Draft? {
    guard recoveryProfile == profile else { return nil }
    do {
      let records = try await drafts.recovered(profile: profile)
      guard !Task.isCancelled, recoveryProfile == profile else { return nil }
      return records.first
    } catch { return nil }
  }

  func answerRecovery(id: Draft.ID, profile: String, restore: Bool) {
    guard recoveryProfile == profile else { return }
    if restore { open(id: id, recovering: true); return }
    opening = true
    Task {
      defer { opening = false }
      guard !retired, connection.profile == profile, composer == nil else { return }
      do { try await drafts.discardRecovery(id: id, profile: profile) } catch { failure = true }
    }
  }

  func open(
    new: Draft? = nil, id: Draft.ID? = nil, recovering: Bool = false, reminder: Bool = false,
    forwarding: [@Sendable () async throws -> Data]? = nil, refused: (any Error)? = nil
  ) {
    guard !retired, !opening, composer == nil else { return }
    let draft = new ?? (id == nil ? newMessageSender?.message() : nil)
    if id == nil {
      guard let draft else { return }
      let sender = Draft.Sender(connection: draft.connection, address: draft.from)
      guard
        sender == defaultSenders[connection.profile]
          || profileMailboxes.contains(where: {
            $0.canSend
              && ($0.sender == sender || knownAliases[$0.worker.scope]?.contains(sender) == true)
          })
      else { return }
    }
    opening = true
    // Keep the alias choice that supplied From, even if sync changes the default before creation.
    Task { [self, defaultAliases] in
      defer { opening = false }
      do {
        if reminder, let id {
          // A reminder may arrive in a different Profile from the one on screen.
          var visited = Set<String>()
          for item in connections where visited.insert(item.profile).inserted {
            if try await drafts.list(profile: item.profile).contains(where: { $0.draft.id == id }) {
              guard !retired else { return }
              switchTo(.mailbox(item.worker.scope, folder: nil))
              break
            }
          }
        }
        let profile = connection.profile
        // All Inboxes can use a synced alias while its mailbox waits for authorization.
        let alias = defaultAliases[profile]
        let session: DraftSession
        if let id {
          session = try await drafts.open(id: id, profile: profile, restoring: recovering)
        } else {
          guard let draft else { return }
          let signed =
            writing?.signing(draft, in: profileMailboxes, isAlias: { $0 == alias }) ?? draft
          let value = try await drafts.create(signed, profile: profile)
          session = try await drafts.open(id: value.draft.id, profile: profile)
        }
        guard !retired else { drafts.takeBack(session.retire()); return }
        composer = ComposerModel(
          session: session, senders: senders, assistance: connection.assistance,
          compact: compact
        ) { [weak self] revision in
          guard let self, !retired, let outbox else { throw DraftFailure.unavailable }
          undo = try await outbox.admit(revision, profile: profile)
        }
        if let writing {
          composer?.use(
            writing, profile: profile, connections: profileMailboxes, isAlias: { $0 == alias })
        }
        if let refused { composer?.explainRefusedSend(refused) }
        composer?.mobileOwner = self
        composer?.onKeepEditing = { [weak self] in self?.pending = nil }
        if let forwarding, let composer, let assets = new?.attachments {
          for (asset, read) in zip(assets, forwarding) {
            await composer.importForwardedFile(asset, read: read)
          }
        }
      } catch { failure = true }
    }
  }
}
