#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  public struct MacCommandAnchor: PreferenceKey {
    public static var defaultValue: Anchor<CGRect>? { nil }
    public static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
      value = nextValue() ?? value
    }
  }

  public struct MacControlGlass: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    public init() {}

    public func body(content: Content) -> some View {
      let colors = MailColors(scheme: scheme)
      content.background(colors.panel, in: Capsule())
        .glassEffect()
        .shadow(color: colors.smallGlassShadow, radius: 4, y: 2)
    }
  }

  /// Centered on the whole window, behind its toolbar and the Search bar.
  struct MacNoThread: View {
    let colors: MailColors
    let catalog: InterfaceCatalog

    var body: some View {
      Text(catalog.text("message.empty")).font(.title3.weight(.semibold))
        .foregroundStyle(colors.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(colors.content)
        .ignoresSafeArea()
    }
  }

  private struct MacProfileSwitcher: View {
    let inbox: MacInbox
    let colors: MailColors
    @State private var frame = CGRect.zero
    @State private var open = false

    var body: some View {
      let catalog = inbox.catalog
      let details = inbox.profiles?[inbox.profile]
      let name = inbox.profiles?.name(inbox.profile) ?? inbox.profile
      Button {
        // Returns when the menu closes.
        open = true
        inbox.showProfiles(frame)
        open = false
      } label: {
        HStack(spacing: MailSpacing.s) {
          ProfileAvatar(name: name, icon: details?.icon, color: details?.color, size: 22)
          Text(name).fontWeight(.semibold).lineLimit(1)
          Spacer(minLength: 0)
          Image(systemName: "chevron.down").font(.system(size: 10))
            .foregroundStyle(colors.secondary).accessibilityHidden(true)
        }.padding(.horizontal, MailSpacing.s).frame(height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(SwitcherStyle(open: open, colors: colors))
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        frame = $0
      }
      .accessibilityLabel(catalog.text("profiles.mailProfile"))
      .accessibilityValue(
        catalog.profileValue(name, icon: details?.icon, color: details?.color)
      )
      .padding(.top, 6).padding(.bottom, 2)
    }
  }

  /// Keeps the label's color while its menu is open and deepens the fill instead.
  private struct SwitcherStyle: ButtonStyle {
    let open: Bool
    let colors: MailColors

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.background(
        open || configuration.isPressed ? colors.selection : colors.quiet,
        in: .rect(cornerRadius: MailRadius.control))
    }
  }

  public struct MacCommandButton: View {
    private let catalog: InterfaceCatalog
    private let compact: Bool
    private let width: CGFloat
    private let height: CGFloat
    @Environment(\.colorScheme) private var scheme
    private let action: () -> Void

    public init(
      catalog: InterfaceCatalog, compact: Bool = false, width: CGFloat = 301, height: CGFloat = 36,
      action: @escaping () -> Void
    ) {
      self.catalog = catalog
      self.compact = compact
      self.width = width
      self.height = height
      self.action = action
    }

    public var body: some View {
      Button(action: action) {
        HStack(spacing: 10) {
          Image(systemName: "command").font(.system(size: 11)).frame(width: 14)
            .accessibilityHidden(true)
          if !compact {
            Text(catalog.text("commands.open"))
            Spacer(minLength: 0)
          }
          Text(catalog.text("commands.shortcut")).font(.caption.weight(.medium))
            .padding(.horizontal, 6).frame(minWidth: 29, minHeight: 17)
            .background(MailColors(scheme: scheme).quiet, in: .rect(cornerRadius: 5))
        }
        .font(.body).foregroundStyle(MailColors(scheme: scheme).secondary)
        .padding(.leading, 14).padding(.trailing, MailSpacing.s)
        .frame(width: compact ? 75 : width, height: compact ? 32 : height)
      }
      .buttonStyle(.plain).modifier(MacControlGlass()).help(catalog.text("commands.openPalette"))
      .accessibilityLabel(catalog.text("commands.open"))
      .anchorPreference(key: MacCommandAnchor.self, value: .bounds) { $0 }
    }
  }

  /// What providers refused in each Profile. A window keeps it while it shows another Profile and
  /// when a mailbox's attempt replaces the runtime.
  @MainActor public final class MacNotices {
    fileprivate var profiles = [String: InboxModel.Notices]()
    private var account: MailboxScope.Account?

    public init() {}

    /// Forgets the mailboxes that a replaced runtime no longer has, and everything for another
    /// account, because a refusal need not name a mailbox. While the account's runtime is
    /// unavailable there are no connections to compare, so everything stays.
    public func keep(_ connections: [InboxConnection]?) {
      guard let connections else { return }
      let current = connections.first?.worker.scope.account
      if current != account { profiles = [:] }
      account = current
      for notices in profiles.values { notices.keep(connections) }
    }
  }

  /// Encoded only in the account's encrypted window-places document.
  public struct MacPlace: Codable, Equatable {
    struct View: Codable, Equatable {
      let mailbox: MailboxScope.Connection.ID?
      var folder, unified: String?
      var pins, snoozed, outbox, drafts, calendar: Bool?

      var isInbox: Bool {
        (folder == nil || folder == "INBOX") && unified == nil && pins != true && snoozed != true
          && outbox != true && drafts != true && calendar != true
      }
    }
    struct Selection: Codable, Equatable {
      let mailbox: MailboxScope.Connection.ID
      let id: String
      let epoch, receivedAt: String?
      var folder: String?
      var pages: Int?
    }
    public let profile: String
    let view: View
    let selected: Selection?

    public static func calendar(of profile: String) -> MacPlace {
      MacPlace(profile: profile, view: .init(mailbox: nil, calendar: true), selected: nil)
    }
  }

  private extension ReaderBody {
    // The native composer cannot retain the positions of resolved images in quoted text.
    var canForwardAsText: Bool { rich?.inlineImages.isEmpty != false }
  }

  /// Window-local command validation and dispatch use the same subscription as the reader.
  @Observable public final class MacInbox {
    public enum Command: String, CaseIterable {
      case newMessage, search, refresh, nextMessage, previousMessage, allInboxes, goToArchive,
        archive, delete, undo, print
      case reply, replyAll, forward, toggleRead, drafts, pin, snooze, unsnooze, star, spam,
        restore, moveTo, exportPDF
      case messageZoom, zoomIn, zoomOut, actualSize, showOriginal
      /// Select and Done, then the commands that change what is picked.
      case selectMessages, selectAll, extendDown, extendUp, clearSelection
      /// What Drafts and the Outbox offer for the picked messages.
      case moveToDrafts, sendAgain, deleteSelected
    }

    typealias Destination = MailboxDestination

    public let profile: String
    let connections: [InboxConnection]
    public let outgoing: Outgoing?
    /// Nil where the account has no calendar access to offer.
    let calendar: CalendarPage?
    /// Whether the calendar stands in for the list and the reader.
    public private(set) var showsCalendar = false {
      didSet { model.readerCovered = coversMail }
    }
    /// Whether Drafts, the Outbox or the calendar stand in for the mail.
    var coversMail: Bool { outgoing?.folder != nil || showsCalendar }
    let catalog: InterfaceCatalog
    private let senders: MacSenders
    private(set) var destination: Destination
    /// The connection the destination lists: its mailbox, or All Inboxes for the combined views.
    private var listed: InboxConnection {
      connections.first { $0.id == destination.scope } ?? connections[0]
    }
    var showingArchive: Bool { destination.folder == "ARCHIVED" }
    private(set) var mailboxes = SidebarMailboxes()
    var unread: [MailboxScope.Connection.ID: [String: Int]] { mailboxes.unread }
    var folders: [MailboxScope.Connection.ID: [GmailLabel]] { mailboxes.folders }
    var failedFolders: [MailboxScope.Connection.ID: Set<String>] { mailboxes.failed }
    private(set) var searches: [SavedSearch] = []
    public internal(set) var sidebarShown = true
    /// Whether the window was last wide enough for the sidebar.
    @ObservationIgnored var wide: Bool?
    var collapsed: Set<String> = []
    private var archiveMailbox: MailboxScope? {
      guard let scope = selectedID?.thread.scope else { return nil }
      let gmail = connections.dropFirst().contains {
        $0.workers.first.map { $0.scope == scope && $0.hasGmailArchive } == true
      }
      return gmail ? scope : nil
    }
    private var pending: MacPlace.Selection?
    // The place that a window opened with, until a person chooses another view.
    private var reopened: Bool
    private(set) var model: InboxModel
    // A search replaces the list and its model, but the window already spoke these states.
    @ObservationIgnored var announcedRecoveries = [BlockedChange.ID: String]()
    private(set) var query = ""
    public private(set) var searchRequest = 0
    /// Counts the searches that the window ended, also one still being typed.
    public private(set) var searchEnds = 0
    public var updatedAt: Date?
    public var profiles: MacProfiles?
    /// Opens the Profile menu below the switcher's frame in the window.
    public var showProfiles: (CGRect) -> Void = { _ in }
    public var settings: () -> Void = {}
    public var manageProfiles: () -> Void = {}
    public var signIn: MacSignIn?
    public var moveTo: () -> Void = {}
    public var zoom: Int? {
      get { model.messageZoom?.percent }
      set { if zoomable { model.messageZoom = newValue.map(MessageZoom.init) } }
    }
    public var zoomable: Bool { !coversMail && model.body?.rich != nil }
    /// The open message's own zoom, or the one this device uses for every message.
    public var shownZoom: MessageZoom {
      model.messageZoom
        ?? MessageZoom(UserDefaults.standard.integer(forKey: MessageZoom.defaultKey))
    }
    public var showZoom: () -> Void = {}
    /// Opens the Snooze menu below the clicked button, or below the toolbar.
    public var showSnooze: (CGRect?) -> Void = { _ in }

    /// The last change with any Undo it has, which Edit ▸ Undo (⌘Z) also runs, and still does once
    /// a refusal or a discarded part has ended the toast.
    var showsToast: Bool {
      (model.offersUndo && !model.changeReduced || model.confirmsChange) && !coversMail
    }
    @ViewBuilder public func changeToast(colors: MailColors) -> some View {
      if showsToast {
        HStack(spacing: 26) {
          ChangeLabel(change: model.lastChange, selection: model.lastSelection, catalog: catalog)
            .labelReservedIconWidth(22).labelIconToTitleSpacing(10).font(.title3).lineLimit(1)
          if model.offersUndo {
            Button(catalog.text("native.undo")) { self.run(.undo) }
              .buttonStyle(.plain).font(.title2).fixedSize().disabled(!allows(.undo))
              .foregroundStyle(colors.scheme == .light ? colors.ink : colors.primary)
          }
        }
        .fontWeight(.semibold).foregroundStyle(colors.primary)
        .padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.xl).frame(minHeight: 48)
        .modifier(MacControlGlass()).padding(.horizontal, MailSpacing.l)
      }
    }
    public var compose: () -> Void = {}
    public var respond: (Draft.Response.Kind) -> Void = { _ in }
    /// Fetches the images a person allows. Without it, the reader offers none.
    @ObservationIgnored public var transfer: (@Sendable () -> any RemoteImages)? {
      didSet { offerImages() }
    }
    public var collections: MailCollections?
    public var pinsChanged: () -> Void = {}
    /// Tells VoiceOver what a change of several messages did.
    @ObservationIgnored public var announce: (String) -> Void = { _ in }
    private var pins: Set<MailboxProjection.PinID>?
    private var pinning = false
    public var selectedID: MailboxProjection.ID? {
      coversMail ? nil : model.selected?.id
    }
    public var selectedMessage: InboxMessage? {
      coversMail ? nil : model.selected?.message
    }
    /// Whether the open message is in Spam or Trash, where Move to Inbox replaces the removals.
    public var removed: MailboxSelection.Role? {
      selectedID == nil ? nil : model.removed
    }
    /// The message and the role are those the person was offered, which can change under an open menu.
    public func restore(_ id: MailboxProjection.ID, from role: MailboxSelection.Role) {
      model.change(.restore, id, removed: role) { [catalog] in announceChange("restore", catalog) }
    }
    public func toggleRead(_ id: MailboxProjection.ID, unread: Bool) {
      model.change(.toggleRead, id, unread: unread)
    }
    /// The provider's star, which only the Command Palette offers.
    public var starred: Bool { selectedMessage?.starred == true }
    public func star(_ id: MailboxProjection.ID, _ starred: Bool) {
      model.change(.star(starred), id) { [catalog] in
        announceChange(starred ? "star" : "unstar", catalog)
      }
    }
    /// How many listed messages are picked, or nil outside selecting.
    public var selectionCount: Int? {
      !coversMail && model.selecting != nil ? model.chosen.count : nil
    }
    /// The picked messages, or nil outside selecting.
    public var selectedIDs: Set<MailboxProjection.ID>? {
      coversMail ? nil : model.selecting?.chosen
    }
    /// How many rows of the list on screen are picked and can be, or nil outside selecting.
    var picked: (count: Int, total: Int)? {
      if let outgoing, outgoing.folder != nil {
        return outgoing.selecting.map { ($0.chosen.count, outgoing.selectable.count) }
      }
      return model.selecting.map { ($0.chosen.count, model.selectable.count) }
    }
    /// The messages that Pin, Mark as Read and the removals act on.
    private var targets: [MailboxProjection.Row] {
      guard !coversMail else { return [] }
      return model.selecting == nil ? [model.selected].compactMap(\.self) : model.chosen
    }
    /// What the Delete key does. In Drafts and the Outbox only the selection pane offers Delete.
    public var deleteKey: Command {
      outgoing?.folder != nil && outgoing?.selecting != nil ? .deleteSelected : .delete
    }
    public var hasUnread: Bool { targets.contains(where: \.message.unread) }
    /// Whether every target's Thread is pinned, so that Pin unpins them.
    public var pinned: Bool { !targets.isEmpty && targets.allSatisfy(isPinned) }
    func isPinned(_ row: MailboxProjection.Row) -> Bool { pins?.contains(row.pin) == true }
    // Archive removes INBOX in Gmail. It is not a user label.
    public var canMoveToArchive: Bool {
      !showingArchive && archiveMailbox != nil && allows(.archive)
    }

    public var destinations: [GmailLabel] {
      guard let row = model.selected, selectedID != nil else { return [] }
      return model.snapshot?.destinations(for: row) ?? []
    }
    public var receivingAddress: String? {
      guard let scope = selectedID?.thread.scope else { return nil }
      return connections.dropFirst().first { $0.workers.first?.scope == scope }?.address
    }

    public func refreshCollections() async {
      guard let collections else { return }
      let updated = try? await collections.pinned()
      let saved = try? await collections.searches()
      guard !Task.isCancelled else { return }
      if let saved { searches = saved }
      // Drafts or the Outbox stay open while the search behind them changes.
      if case .search(let shown) = destination, let saved {
        let current = saved.first { $0.id == shown.id }
        destination = current.map(Destination.search) ?? .allInboxes
        // A rename keeps the list and its selection.
        if current?.view != shown.view || current?.query != shown.query { reload() }
      }
      // A failed read keeps the Pins this window has.
      guard let updated, updated != pins else { return }
      let first = pins == nil
      pins = updated
      guard usesPins else { return }
      // A new model also reads a list that failed. Only one that works can be selecting, and
      // keeps what is picked. A restored selection waits for the first Pins.
      if model.selecting == nil {
        reload(keepingPending: first)
      } else {
        await model.pinsChanged()
      }
    }

    /// Pins and a Saved Search over Pins list the window's pinned Threads.
    private var usesPins: Bool {
      if case .search(let saved) = destination { return saved.view == .pins }
      return destination == .pins
    }

    private func togglePin() {
      guard let collections else { return }
      let rows = targets, add = !pinned
      let current = model, selected = current.selecting != nil, picked = current.picks
      pinning = true
      Task {
        defer { pinning = false }
        do {
          // Some can be pinned already, also by another window.
          let changed = try await collections.pin(Set(rows.map(\.pin)), pinned: add)
          // A selection made meanwhile stays.
          if selected {
            if current.picks == picked { current.pick(nil) }
            announce(
              catalog.text(
                add ? "selection.changed_pin" : "selection.changed_unpin",
                count: rows.count { changed.contains($0.pin) }))
          }
          pinsChanged()
        } catch { model.actionRefused() }
      }
    }

    /// The open message's Snooze. Nil while its Thread is in the Inbox.
    public var snoozed: Snooze? { selectedID == nil ? nil : model.selected?.snooze }

    /// Where Choose Date & Time… starts.
    var snoozeStart: Date {
      if case .until(let date) = snoozed { return date }
      return SnoozeTime.tomorrow.date(after: .now) ?? .now
    }

    /// Hides the open message's Thread from the Inbox, or brings it back with nil.
    public func snooze(_ snooze: Snooze?) {
      guard let collections, allows(snooze == nil ? .unsnooze : .snooze), let row = model.selected
      else { return }
      let model = model
      Task {
        do {
          try await model.snooze(row.id) { try await collections.snooze(row, snooze) }
          catalog.announceSnooze(snooze)
          pinsChanged()
        } catch { model.actionRefused() }
      }
    }

    public func move(_ destination: GmailLabel, selection: MailboxProjection.ID) {
      guard selectedID == selection, allows(.moveTo), destinations.contains(destination) else {
        return
      }
      model.change(.move(destination.id), selection) { [catalog] in
        announceChange("move", catalog)
      }
    }

    /// The Profile's other connections' folders for the open Move picker.
    private var moveTargets:
      (selection: MailboxProjection.ID, targets: [SearchCoordinator.MoveTarget])?

    public func moveTargets(for selection: MailboxProjection.ID) -> [SearchCoordinator.MoveTarget] {
      // A row withdrawn or taken out of the Inbox since they loaded cannot move there.
      guard moveTargets?.selection == selection, selectedID == selection, let row = model.selected,
        model.snapshot?.canTransfer(row) == true
      else { return [] }
      return moveTargets?.targets ?? []
    }

    public func loadMoveTargets(for selection: MailboxProjection.ID) async {
      let current = model
      let targets = await current.moveTargets(for: selection)
      guard model === current, selectedID == selection, !Task.isCancelled else { return }
      moveTargets = (selection, targets)
    }

    public func move(to target: SearchCoordinator.MoveTarget, selection: MailboxProjection.ID) {
      guard selectedID == selection, allows(.moveTo), moveTargets(for: selection).contains(target)
      else { return }
      model.move(selection, to: target)
    }

    /// A connection's heading: its provider and address.
    public func title(of scope: MailboxScope) -> String? {
      connections.dropFirst().first { $0.workers.first?.scope == scope }?.title(catalog)
    }

    public func response(
      _ kind: Draft.Response.Kind, selection: MailboxProjection.ID,
      transfer: @escaping @Sendable () -> any RemoteImages
    ) async throws -> (Draft, MessageReader) {
      let scope = selection.thread.scope
      await senders.loaded(scope)
      guard let coordinator = model.window, selectedID == selection,
        let message = selectedMessage, let mailbox = senders.sender(of: scope.connection.id)
      else { throw DraftFailure.stale }
      let reader = try await coordinator.presentation(selection, transfer: transfer)
      guard coordinator === model.window, selectedID == selection,
        let headers = reader.correspondence, takesResponse,
        kind != .forward
          || (allows(.forward) && reader.attachmentInventoryComplete
            && reader.body.canForwardAsText)
      else { await reader.close(); throw DraftFailure.unavailable }
      let recognized = senders.recognized(in: profile)
      let draft = mailbox.receiving(headers, among: recognized).response(
        kind, message: message.id, thread: message.thread,
        subject: message.subject, headers: headers, received: message.receivedAt,
        readable: reader.body.plainText, identities: recognized.map(\.address),
        files: reader.attachments)
      return (draft, reader)
    }
    /// Says that a message could not be opened.
    public var openFailed: () -> Void = {}
    // The message to open once its mailbox's list is read.
    @ObservationIgnored private var requested: String?
    @ObservationIgnored private var opening: Task<Void, Never>?
    public var printMessage: () -> Void = {}
    public var exportMessage: () -> Void = {}
    public var showOriginal: (MacMessageSource) -> Void = { _ in }
    public var openCalendar: () -> Void = {}
    public var calendarSettings: () -> Void = {}
    public var invalidatePlace: () -> Void = {}

    public init?(
      profile: String, connections: [InboxConnection],
      senders: MacSenders? = nil, outgoing: Outgoing? = nil, calendar: CalendarPage? = nil,
      restoring place: MacPlace? = nil
    ) {
      let account = connections.first?.workers.first?.scope.account
      guard !profile.isEmpty, outgoing == nil || outgoing?.profile == profile,
        !connections.isEmpty || outgoing != nil,
        connections.allSatisfy({ connection in
          guard connection.workers.count == 1, let worker = connection.workers.first else {
            return false
          }
          return worker.scope.account == account && (worker.scope.profile ?? "personal") == profile
        })
      else { return nil }
      self.profile = profile
      self.outgoing = outgoing
      self.calendar = calendar
      calendar?.layout = .week
      catalog = outgoing?.catalog ?? InterfaceCatalog()
      self.senders = senders ?? MacSenders(connections: connections)
      let items = [InboxConnection(readOnlyInboxes: connections)] + connections
      self.connections = items
      let saved = place?.profile == profile ? place : nil
      if saved?.view.drafts == true { outgoing?.folder = .drafts }
      if saved?.view.outbox == true { outgoing?.folder = .outbox }
      let restored = saved?.view.mailbox.flatMap { mailbox in
        connections.first { $0.workers.first?.scope.connection.id == mailbox }
      }
      // A view this window cannot show opens All Inboxes without the saved selection.
      var start = Destination.allInboxes
      var resolved = false
      if let view = saved?.view, view.outbox != true, view.drafts != true, view.calendar != true,
        view.folder != ""
      {
        let role = view.unified.flatMap(MailboxSelection.Role.init(rawValue:))
        if let restored, let mailbox = restored.id, view.unified == nil, view.pins != true,
          view.snoozed != true
        {
          let folder = view.folder == "INBOX" ? nil : view.folder
          // Only Gmail has the local Archive view. A mail server may name its own folder so.
          let worker = restored.workers.first
          let archive = worker?.hasGmailArchive == true || worker?.provider == "imap"
          resolved = folder != "ARCHIVED" || archive
          start = .mailbox(mailbox, folder: resolved ? folder : nil)
        } else if view.mailbox == nil, view.folder == nil, view.unified == nil, view.pins == true {
          start = .pins
          resolved = true
        } else if view.mailbox == nil, view.folder == nil, view.unified == nil,
          view.snoozed == true
        {
          start = .snoozed
          resolved = true
        } else if view.mailbox == nil, view.folder == nil, view.pins != true, let role {
          start = .unified(role)
          resolved = true
        } else {
          resolved = view.mailbox == nil && view.folder == nil && view.unified == nil
        }
      }
      destination = start
      reopened = place != nil
      let opened = items.first { $0.id == start.scope } ?? items[0]
      model = InboxModel(
        workers: opened.workers, assistance: opened.assistance, readOnOpen: opened.readOnOpen,
        peers: connections.flatMap(\.workers))
      // Pins and Unified Mailboxes name each selection's own folder; their rows scope it.
      let folder = saved?.selected?.folder.flatMap { $0 == "INBOX" ? nil : $0 }
      let anyFolder =
        switch start {
        case .pins, .snoozed, .unified: true
        default: false
        }
      if resolved, anyFolder || folder == start.folder {
        pending = saved?.selected
      }
      showsCalendar = saved?.view.calendar == true && calendar != nil
      model.readerCovered = coversMail
      outgoing?.coversReader = { [weak self] covered in
        guard let self else { return }
        if covered {
          showsCalendar = false
          model.pick(nil)
        }
        model.readerCovered = coversMail
      }
      outgoing?.outboxEmptied = { [weak self] in self?.choose(nil) }
      outgoing?.openInvitation = { [weak self] in self?.open($1, of: $0) }
    }

    /// Opens a message in its mailbox's Inbox, or from saved mail once it has left the Inbox.
    private func open(_ message: String, of entry: OutboxEntry) {
      guard let scope = connections.compactMap(\.id).first(where: entry.belongs(to:))
      else { return openFailed() }
      go(.mailbox(scope, folder: nil))
      opening?.cancel()
      requested = message
      if model.loadedQuery != nil, let listed = model.snapshot, let row = takeRequested(in: listed)
      {
        model.select(row)
      }
    }

    /// The requested message's row. One that is not listed is looked up in saved mail.
    private func takeRequested(in listed: MailboxProjection) -> MailboxProjection.ID? {
      guard let message = requested, let scope = destination.scope else { return nil }
      requested = nil
      if let row = listed.rows.first(where: { $0.id.message == message }) { return row.id }
      // The lookup withdraws an unlisted message that is still open behind the Outbox. Closing it
      // first keeps that from counting as newer navigation.
      model.select(nil)
      let model = model, since = model.selections
      opening = Task { [weak self] in
        if await !model.reveal(
          message, thread: false, in: scope, since: since, online: true),
          !Task.isCancelled, self?.model === model, model.selections == since
        {
          self?.openFailed()
        }
      }
      return nil
    }

    public var place: MacPlace? {
      if let folder = outgoing?.folder {
        return MacPlace(
          profile: profile,
          view: .init(mailbox: nil, outbox: folder == .outbox, drafts: folder == .drafts),
          selected: nil)
      }
      if showsCalendar { return .calendar(of: profile) }
      if noMailboxes { return MacPlace(profile: profile, view: .init(mailbox: nil), selected: nil) }
      guard let snapshot = model.snapshot else { return nil }
      let folder = destination.folder
      let selected = model.selection.map { id in
        let coverage = snapshot.coverage.first { $0.scope == id.thread.scope }
        // Pins and Unified Mailboxes name the folder the selected message was listed from.
        var listed = folder
        switch destination {
        case .pins, .snoozed: listed = snapshot.rows.first { $0.id == id }?.folder
        case .unified:
          listed = snapshot.listedSaved.first { $0.id == id }?.folder ?? coverage?.folders.first
        default: break
        }
        return MacPlace.Selection(
          mailbox: id.thread.scope.connection.id, id: id.message,
          epoch: id.thread.scope.connection.epoch, receivedAt: id.receivedAt,
          folder: listed == "INBOX" ? nil : listed, pages: coverage?.revealed)
      }
      // The shared place has no Saved Search. Its window reopens in All Inboxes.
      let view: MacPlace.View =
        switch destination {
        case .pins: .init(mailbox: nil, pins: true)
        case .snoozed: .init(mailbox: nil, snoozed: true)
        case .unified(let role): .init(mailbox: nil, unified: role.rawValue)
        default: .init(mailbox: mailbox, folder: folder)
        }
      if case .search = destination {
        return MacPlace(profile: profile, view: view, selected: nil)
      }
      return MacPlace(profile: profile, view: view, selected: selected ?? pending)
    }

    private var mailbox: MailboxScope.Connection.ID? { destination.scope?.connection.id }

    public var sender: Draft.Sender? {
      if !coversMail, let mailbox { return senders.sender(of: mailbox) }
      return senders.defaultSender(in: profile)
    }

    var noMailboxes: Bool { connections[0].workers.isEmpty }

    func observe() async {
      guard !noMailboxes else { return }
      // A view change or reload during the read belongs to another model.
      let current = model
      // A restored selection in Pins needs the pinned Threads before the first list.
      if usesPins, pins == nil, let collections {
        current.markUnavailable(false)
        do {
          let loaded = try await collections.pinned()
          guard model === current, !Task.isCancelled else { return }
          pins = loaded
        } catch {
          if model === current, !Task.isCancelled { current.markUnavailable() }
          return
        }
      }
      var text = query
      if case .search(let saved) = destination {
        text = [saved.query, query].filter { !$0.isEmpty }.joined(separator: " ")
      }
      await current.observe(
        profile: profile, view: destination.selection, pins: { [weak self] in self?.pins ?? [] },
        query: text,
        initialPages: pending?.pages ?? 0, observeRecovery: true, automatic: reopened
      ) { [weak self] value in
        // A replaced model's last projection belongs to the view it showed.
        guard let self, model === current else { return nil }
        // A folder the provider removed lists its mailbox's Inbox, so the window names the Inbox.
        if case .mailbox(let mailbox, let folder?) = destination,
          folder != "ARCHIVED" || listed.workers.first?.hasGmailArchive != true,
          value.coverage.contains(where: { $0.dropped })
        {
          destination = .mailbox(mailbox, folder: nil)
        }
        var learned = mailboxes
        learned.learn(value.coverage + value.otherConnections)
        if learned != mailboxes { mailboxes = learned }
        if let row = takeRequested(in: value) { return row }
        guard let restored = pending else { return nil }
        guard current.selection == nil else { pending = nil; return nil }
        let row = value.rows.first {
          let connection = $0.id.thread.scope.connection
          return connection.id == restored.mailbox && $0.id.message == restored.id
            && (restored.epoch == nil || restored.epoch == connection.epoch)
            && (restored.receivedAt == nil || restored.receivedAt == $0.id.receivedAt)
        }
        // A mailbox that could not be read may still bring the message back.
        if row != nil
          || !value.coverage.contains(where: {
            $0.scope.connection.id == restored.mailbox && $0.unreadable
          })
        {
          pending = nil
        }
        return row?.id
      }
    }

    // Replacing results must not disable the active field and drop keyboard focus.
    public func canEditSearch(focused: Bool) -> Bool {
      !coversMail && !noMailboxes && (focused || model.snapshot != nil)
    }

    func endSearch() {
      searchEnds += 1
      search("")
    }

    public func search(_ text: String) {
      guard text != query else { return }
      query = text
      // An edited query is not a new opening of its view.
      let previous = model
      reload()
      model.opened = previous.opened
      model.keepUndo(of: previous)
    }

    /// Continues the refusals that `notices` holds for this Profile.
    public func share(_ notices: MacNotices) {
      model.notices = notices.profiles[profile, default: model.notices]
      notices.profiles[profile] = model.notices
    }

    /// Ends the reader at once, before the window takes away its view. A link that is still being
    /// checked then opens nothing.
    public func closeReader() { model.closeReader() }

    public func forgetLinks() { model.forgetLinks() }

    /// Lets the window's notices outlive this inbox with the failures it reports.
    public func keepFailures() { model.keepFailures() }

    private func offerImages() {
      model.transfer = transfer
      model.readiesResponses = false
    }

    private func reload(keepingPending: Bool = false) {
      opening?.cancel()
      requested = nil
      if !keepingPending { pending = nil }
      reopened = false
      // Leaving the view forgets its summary before the next render.
      model.dismissAssistance()
      // A delayed provider refusal belongs to this window even after a search edit.
      let notices = model.notices
      closeReader()
      model = InboxModel(
        workers: listed.workers, assistance: listed.assistance, readOnOpen: listed.readOnOpen,
        peers: connections.dropFirst().flatMap(\.workers))
      offerImages()
      model.notices = notices
      model.readerCovered = coversMail
    }

    func showCalendar() {
      outgoing?.folder = nil
      model.dismissAssistance()
      model.pick(nil)
      showsCalendar = true
    }

    func go(_ next: Destination) {
      // After the reload, so the reader of the view being left does not come back meanwhile.
      defer {
        outgoing?.folder = nil
        showsCalendar = false
      }
      guard next != destination else { return model.openAgain() }
      guard connections.contains(where: { $0.id == next.scope }) else { return }
      destination = next
      reload()
    }

    func choose(_ next: InboxConnection.ID) {
      go(next.map { .mailbox($0, folder: nil) } ?? .allInboxes)
    }

    private func adjacent(_ offset: Int) -> MailboxProjection.ID? {
      guard model.selecting == nil, let rows = model.snapshot.map({ $0.rows + $0.online })
      else { return nil }
      guard let index = rows.firstIndex(where: { $0.id == model.selection }) else {
        return offset > 0 ? rows.first?.id : nil
      }
      return rows.indices.contains(index + offset) ? rows[index + offset].id : nil
    }

    private var takesResponse: Bool {
      model.selected.flatMap { model.snapshot?.mayBeDraft($0) } == false
    }

    public func allows(_ command: Command) -> Bool {
      if coversMail, ![.newMessage, .allInboxes, .drafts].contains(command) {
        return showsCalendar ? command == .refresh : outgoing?.allows(command) == true
      }
      return switch command {
      case .newMessage: sender != nil && model.snapshot != nil
      case .allInboxes: true
      case .goToArchive: !showingArchive && archiveMailbox != nil
      case .drafts: outgoing != nil
      case .reply, .replyAll, .forward:
        model.body != nil
          && selectedID.flatMap { senders.sender(of: $0.thread.scope.connection.id) } != nil
          && takesResponse
          && (command != .forward || model.body?.canForwardAsText == true)
      case .toggleRead:
        model.selecting == nil
          ? model.selected.map(model.canMarkRead) == true : model.offersSelection(.toggleRead)
      case .moveTo: canMoveToArchive || (!model.saving && !destinations.isEmpty)
      case .pin: !pinning && pins != nil && !targets.isEmpty
      case .snooze:
        collections != nil && selectedID != nil
          && model.selected.map(model.canSnooze) == true
      case .unsnooze: collections != nil && snoozed != nil
      case .star: model.selected.map(model.canStar) == true
      case .spam: model.selected.map(model.canSpam) == true
      case .restore: model.selected.map(model.canRestore) == true
      case .messageZoom: zoomable
      case .actualSize: zoomable && shownZoom.percent != 100
      case .zoomIn: zoomable && shownZoom.larger != nil
      case .zoomOut: zoomable && shownZoom.smaller != nil
      case .refresh: model.snapshot != nil
      case .search: canEditSearch(focused: false)
      case .nextMessage: adjacent(1) != nil
      case .previousMessage: adjacent(-1) != nil
      case .archive:
        model.selecting == nil ? model.canArchive : model.offersSelection(.archive)
      case .delete:
        model.selecting == nil
          ? model.selected.map(model.canTrash) == true : model.offersSelection(.trash)
      case .undo: model.canUndo
      case .print, .exportPDF: model.selected != nil && model.body != nil
      case .showOriginal: original != nil
      case .selectMessages, .selectAll, .extendDown, .extendUp, .clearSelection:
        model.allowsSelecting(command)
      case .moveToDrafts, .sendAgain, .deleteSelected: false
      }
    }

    func refresh() async {
      guard allows(.refresh) else { return }
      if showsCalendar { await calendar?.refresh(); return }
      // A saved search can show fewer connections than the window has.
      await model.tryAgain(syncRows)
    }

    public func run(_ command: Command) {
      guard allows(command) else { return }
      if let outgoing, outgoing.folder != nil,
        ![.newMessage, .allInboxes, .drafts].contains(command)
      {
        return outgoing.run(command)
      }
      switch command {
      case .archive where model.selecting != nil: changeSelection(.archive)
      case .delete where model.selecting != nil: changeSelection(.trash)
      case .toggleRead where model.selecting != nil: changeSelection(.toggleRead)
      case .newMessage: compose()
      case .reply: respond(.reply)
      case .replyAll: respond(.replyAll)
      case .forward: respond(.forward)
      case .toggleRead: if let selectedID { model.change(.toggleRead, selectedID) }
      case .moveTo: moveTo()
      case .drafts: outgoing?.folder = .drafts
      case .pin: togglePin()
      case .snooze: showSnooze(nil)
      case .unsnooze: snooze(nil)
      case .star: if let selectedID { star(selectedID, !starred) }
      case .spam: if let selectedID { model.change(.spam, selectedID) }
      case .restore:
        if let selectedID, let removed { restore(selectedID, from: removed) }
      case .messageZoom: showZoom()
      case .zoomIn: zoom = shownZoom.larger?.percent
      case .zoomOut: zoom = shownZoom.smaller?.percent
      case .actualSize: zoom = 100
      case .allInboxes: choose(nil)
      case .goToArchive:
        guard let archiveMailbox else { return }
        go(.mailbox(archiveMailbox, folder: "ARCHIVED"))
      case .search: searchRequest += 1
      case .refresh: Task { await refresh() }
      case .nextMessage: model.select(adjacent(1))
      case .previousMessage: model.select(adjacent(-1))
      case .archive: model.archive()
      case .delete: if let selectedID { model.change(.trash, selectedID) }
      case .undo: model.restore()
      case .print: printMessage()
      case .exportPDF: exportMessage()
      case .showOriginal: if let original { showOriginal(original) }
      case .selectMessages, .selectAll, .extendDown, .extendUp, .clearSelection:
        // The message of a restored window no longer opens once it can be read.
        pending = nil
        model.runSelecting(command)
      case .moveToDrafts, .sendAgain, .deleteSelected: break
      }
    }

    private func changeSelection(_ action: SearchCoordinator.Action) {
      model.changeSelection(action) { [catalog, announce] in
        // The pane that VoiceOver was in closes with the selection.
        announce(ChangeLabel.text(action, ($0, $1), catalog))
      }
    }

    private var original: MacMessageSource? {
      guard let id = selectedID, let message = selectedMessage,
        let worker = connections.dropFirst().compactMap(\.workers.first)
          .first(where: { $0.scope == id.thread.scope }), worker.readsSource
      else { return nil }
      return MacMessageSource(id: id, message: message, worker: worker, catalog: catalog)
    }

    /// The page of the open message, and whether it can still be handed over.
    public var printPage: (MailboxProjection.ID, String, isCurrent: @MainActor () -> Bool)? {
      guard let row = model.selected, let body = model.body else { return nil }
      let reader = model.presentation
      return (
        row.id, MessageReader.printPage(row.message, body: body),
        { [model] in reader?.keepsBody ?? (model.presentation == nil) }
      )
    }

    public func view<Document: View>(
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
    ) -> some View {
      MailWindow(
        desktop: self, connection: Binding(get: { self.destination.scope }, set: choose),
        render: render
      )
      .onChange(of: place) { if self.place != nil { self.invalidatePlace() } }
      .modifier(
        StarRefusal(notices: model.notices, connections: connections, catalog: catalog))
    }

    @ViewBuilder func emptyInbox(colors: MailColors) -> some View {
      if let catalog = outgoing?.catalog {
        VStack(alignment: .leading, spacing: 0) {
          Text(catalog.text("profiles.noMailboxes")).font(.subheadline).padding(.leading, 14)
          VStack(spacing: 6) {
            Image(systemName: "tray.2").font(.system(size: 26)).padding(.bottom, 14)
              .accessibilityHidden(true)
            Text(catalog.text("inbox.noMailboxes")).font(.system(size: 15, weight: .semibold))
            Text(
              catalog.text(
                "inbox.noMailboxesDetail", values: ["profile": profiles?.name(profile) ?? ""])
            )
            .frame(maxWidth: 260).multilineTextAlignment(.center)
            Button(action: manageProfiles) {
              Text(catalog.text("profiles.manage")).padding(.horizontal, MailSpacing.m)
                .frame(height: 28)
                .background(colors.quiet, in: .rect(cornerRadius: MailRadius.control))
                .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(colors.primary).padding(.top, MailSpacing.xl)
          }.padding(.top, 44).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(colors.secondary).background(colors.content.ignoresSafeArea())
        .navigationSplitViewColumnWidth(340)
        .toolbar {
          ToolbarItem(placement: .navigation) {
            Text(catalog.text("inbox.allInboxes")).font(.title3.weight(.semibold))
              .padding(.leading, 9).padding(.top, 10)
          }.sharedBackgroundVisibility(.hidden)
        }
      }
    }

    func profileMenu(colors: MailColors) -> some View {
      MacProfileSwitcher(inbox: self, colors: colors)
    }

    func sidebarActions(colors: MailColors) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        MacSyncWarning(inbox: self, colors: colors)
        colors.separator.frame(height: 1)
        outgoing?.sidebar(colors: colors)
        Button(action: settings) {
          Label {
            Text(self.catalog.text("native.settingsTitle"))
          } icon: {
            Image(systemName: "gearshape").foregroundStyle(colors.ink).accessibilityHidden(true)
          }
          .padding(.horizontal, MailSpacing.s)
          .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
          .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }.foregroundStyle(colors.primary).padding(.horizontal, MailSpacing.l).padding(.bottom, 18)
        .focusSection()
    }
  }
#endif
