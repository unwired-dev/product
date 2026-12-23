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

  public struct MacProfileAvatar: View {
    // Same curated identifiers as mail-core's profile-windows.ts.
    public static let symbols = [
      "person": "person.fill", "people": "person.2", "laptop": "laptopcomputer",
      "book": "text.book.closed", "airplane": "airplane", "cart": "cart",
      "paintbrush": "paintbrush", "star": "star",
    ]
    @Environment(\.colorScheme) private var scheme
    private let name: String
    private let icon, color: String?
    private let size: CGFloat

    public init(name: String, icon: String?, color: String?, size: CGFloat) {
      self.name = name
      self.icon = icon
      self.color = color
      self.size = size
    }

    public var body: some View {
      Group {
        if let symbol = Self.symbols[icon ?? ""] {
          Image(systemName: symbol).symbolRenderingMode(.monochrome).font(.system(size: 10))
            .accessibilityHidden(true)
        } else {
          Text(String(name.prefix(1)).uppercased()).font(.system(size: 11, weight: .semibold))
            .accessibilityHidden(true)
        }
      }.foregroundStyle(MailColors.brandOnDeep).frame(width: size, height: size)
        .background(MailColors(scheme: scheme).profile(color ?? "graphite"), in: Circle())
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
          MacProfileAvatar(name: name, icon: details?.icon, color: details?.color, size: 22)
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
        catalog.text(
          "profiles.appearanceValue",
          values: [
            "name": name,
            "icon": catalog.text("profiles.icons." + (details?.icon ?? "firstLetter")),
            "color": catalog.text("profiles.colors." + (details?.color ?? "graphite")),
          ])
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

  /// Encoded only in the account's encrypted window-places document.
  public struct MacPlace: Codable, Equatable {
    struct View: Codable, Equatable {
      let mailbox: MailboxScope.Connection.ID?
      var folder, unified: String?
      var pins, outbox, drafts: Bool?

      var isInbox: Bool {
        (folder == nil || folder == "INBOX") && unified == nil && pins != true && outbox != true
          && drafts != true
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
      case reply, replyAll, forward, toggleRead, drafts, pin, spam, restore, moveTo, exportPDF
      case messageZoom, zoomIn, zoomOut, actualSize, showOriginal
    }

    /// What the window's list shows.
    enum Destination: Equatable {
      case allInboxes, pins, unified(MailboxSelection.Role), mailbox(MailboxScope, folder: String?)
      case search(SavedSearch)

      /// Nil for the views that combine every mailbox.
      var scope: MailboxScope? {
        if case .mailbox(let mailbox, _) = self { return mailbox }
        return nil
      }
      /// Nil for an Inbox.
      var folder: String? {
        if case .mailbox(_, let folder) = self { return folder }
        return nil
      }
      var isInbox: Bool { self == .allInboxes || (scope != nil && folder == nil) }
    }

    public let profile: String
    let connections: [InboxConnection]
    public let outgoing: MacOutgoing?
    let catalog: InterfaceCatalog
    private let senders: MacSenders
    private(set) var destination: Destination
    /// The connection the destination lists: its mailbox, or All Inboxes for the combined views.
    private var listed: InboxConnection {
      connections.first { $0.id == destination.scope } ?? connections[0]
    }
    var showingArchive: Bool { destination.folder == "ARCHIVED" }
    /// Learned from each list's coverage, so other views keep the last known counts and folders.
    /// Unread mail by folder, with the Inbox as "INBOX".
    private(set) var unread: [MailboxScope.Connection.ID: [String: Int]] = [:]
    private(set) var folders: [MailboxScope.Connection.ID: [GmailLabel]] = [:]
    /// The folders whose last read failed, which the sidebar marks in place of their counts.
    private(set) var failedFolders: [MailboxScope.Connection.ID: Set<String>] = [:]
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
    public var updatedAt: Date?
    public var profiles: MacProfiles?
    /// Opens the Profile menu below the switcher's frame in the window.
    public var showProfiles: (CGRect) -> Void = { _ in }
    public var settings: () -> Void = {}
    public var manageProfiles: () -> Void = {}
    public var moveTo: () -> Void = {}
    public var zoom: Int? {
      get { model.messageZoom?.percent }
      set { if zoomable { model.messageZoom = newValue.map(MessageZoom.init) } }
    }
    public var zoomable: Bool { outgoing?.folder == nil && model.body?.rich != nil }
    /// The open message's own zoom, or the one this device uses for every message.
    public var shownZoom: MessageZoom {
      model.messageZoom
        ?? MessageZoom(UserDefaults.standard.integer(forKey: MessageZoom.defaultKey))
    }
    public var showZoom: () -> Void = {}

    /// The last change with any Undo it has, which Edit ▸ Undo (⌘Z) also runs.
    var showsToast: Bool {
      (allows(.undo) || model.confirmsRestore) && outgoing?.folder == nil
    }
    @ViewBuilder public func changeToast(colors: MailColors) -> some View {
      if showsToast {
        HStack(spacing: 26) {
          ChangeLabel(change: model.lastChange, catalog: catalog)
            .labelReservedIconWidth(22).labelIconToTitleSpacing(10).font(.title3).lineLimit(1)
          if allows(.undo) {
            Button(catalog.text("native.undo")) { self.run(.undo) }
              .buttonStyle(.plain).font(.title2).fixedSize()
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
    public var collections: MailCollections?
    public var pinsChanged: () -> Void = {}
    private var pins: Set<MailboxProjection.PinID>?
    private var pinning = false
    public var selectedID: MailboxProjection.ID? {
      outgoing?.folder == nil ? model.selected?.id : nil
    }
    public var selectedMessage: InboxMessage? {
      outgoing?.folder == nil ? model.selected?.message : nil
    }
    /// Whether the open message is in Spam or Trash, where Move to Inbox replaces the removals.
    public var removed: MailboxSelection.Role? {
      selectedID == nil ? nil : model.removed
    }
    /// The message and the role are those the person was offered, which can change under an open menu.
    public func restore(_ id: MailboxProjection.ID, from role: MailboxSelection.Role) {
      model.change(.restore, id, removed: role) { [catalog] in announceRestore(catalog) }
    }
    public var pinned: Bool { model.selected.map(isPinned) ?? false }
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
      // A restored selection waits for the first Pins.
      if usesPins { reload(keepingPending: first) }
    }

    /// Pins and a Saved Search over Pins list the window's pinned Threads.
    private var usesPins: Bool {
      if case .search(let saved) = destination { return saved.view == .pins }
      return destination == .pins
    }

    private func togglePin() {
      guard let collections, let thread = model.selected?.pin else { return }
      let add = !pinned
      pinning = true
      Task {
        defer { pinning = false }
        do {
          try await collections.pin(thread, pinned: add)
          pinsChanged()
        } catch { model.actionRefused() }
      }
    }

    public func move(_ destination: GmailLabel, selection: MailboxProjection.ID) {
      guard selectedID == selection, allows(.moveTo), destinations.contains(destination) else {
        return
      }
      model.change(.move(destination.id), selection)
    }

    /// The Profile's other connections' folders for the open Move picker.
    private var moveTargets:
      (selection: MailboxProjection.ID, targets: [SearchCoordinator.MoveTarget])?

    public func moveTargets(for selection: MailboxProjection.ID) -> [SearchCoordinator.MoveTarget] {
      moveTargets?.selection == selection && selectedID == selection
        ? moveTargets?.targets ?? [] : []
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
        let headers = reader.correspondence,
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
    public var printMessage: () -> Void = {}
    public var exportMessage: () -> Void = {}
    public var showOriginal: (MacMessageSource) -> Void = { _ in }
    public var invalidatePlace: () -> Void = {}

    public init?(
      profile: String, connections: [InboxConnection],
      senders: MacSenders? = nil, outgoing: MacOutgoing? = nil, restoring place: MacPlace? = nil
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
      if let view = saved?.view, view.outbox != true, view.drafts != true, view.folder != "" {
        let role = view.unified.flatMap(MailboxSelection.Role.init(rawValue:))
        if let restored, let mailbox = restored.id, view.unified == nil, view.pins != true {
          let folder = view.folder == "INBOX" ? nil : view.folder
          // Only Gmail has the local Archive view.
          let gmail = restored.workers.first?.hasGmailArchive == true
          resolved = folder != "ARCHIVED" || gmail
          start = .mailbox(mailbox, folder: resolved ? folder : nil)
        } else if view.mailbox == nil, view.folder == nil, view.unified == nil, view.pins == true {
          start = .pins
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
        case .pins, .unified: true
        default: false
        }
      if resolved, anyFolder || folder == start.folder {
        pending = saved?.selected
      }
      outgoing?.outboxEmptied = { [weak self] in self?.choose(nil) }
    }

    public var place: MacPlace? {
      if let folder = outgoing?.folder {
        return MacPlace(
          profile: profile,
          view: .init(mailbox: nil, outbox: folder == .outbox, drafts: folder == .drafts),
          selected: nil)
      }
      if noMailboxes { return MacPlace(profile: profile, view: .init(mailbox: nil), selected: nil) }
      guard let snapshot = model.snapshot else { return nil }
      let folder = destination.folder
      let selected = model.selection.map { id in
        let coverage = snapshot.coverage.first { $0.scope == id.thread.scope }
        // Pins and Unified Mailboxes name the folder the selected message was listed from.
        var listed = folder
        switch destination {
        case .pins: listed = snapshot.rows.first { $0.id == id }?.folder
        case .unified:
          listed = snapshot.rows.first { $0.id == id }?.folder ?? coverage?.folders.first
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
      if outgoing?.folder == nil, let mailbox { return senders.sender(of: mailbox) }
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
      let view: MailboxSelection
      switch destination {
      case .allInboxes: view = .inboxes
      case .pins: view = .pins
      case .unified(let role): view = .unified(role)
      case .mailbox(_, let folder):
        view =
          folder.flatMap { name in mailbox.map { .folder(connection: $0, name: name) } }
          ?? .inboxes
      case .search(let saved):
        view = saved.view
        text = [saved.query, query].filter { !$0.isEmpty }.joined(separator: " ")
      }
      await current.observe(
        profile: profile, view: view, pins: pins ?? [], query: text,
        initialPages: pending?.pages ?? 0, observeRecovery: true, automatic: reopened
      ) { [weak self] value in
        // A replaced model's last projection belongs to the view it showed.
        guard let self, model === current else { return nil }
        // A folder the provider removed lists its mailbox's Inbox, so the window names the Inbox.
        if case .mailbox(let mailbox, let folder?) = destination, folder != "ARCHIVED",
          value.coverage.contains(where: { $0.dropped })
        {
          destination = .mailbox(mailbox, folder: nil)
        }
        learn(value)
        guard let restored = pending else { return nil }
        guard current.selection == nil else { pending = nil; return nil }
        let row = value.rows.first {
          let connection = $0.id.thread.scope.connection
          return connection.id == restored.mailbox && $0.id.message == restored.id
            && (restored.epoch == nil || restored.epoch == connection.epoch)
            && (restored.receivedAt == nil || restored.receivedAt == $0.id.receivedAt)
        }
        // A mailbox that failed to open may still bring the message back.
        if row != nil
          || !value.coverage.contains(where: {
            $0.scope.connection.id == restored.mailbox && $0.failure != nil
          })
        {
          pending = nil
        }
        return row?.id
      }
    }

    // Replacing results must not disable the active field and drop keyboard focus.
    public func canEditSearch(focused: Bool) -> Bool {
      outgoing?.folder == nil && !noMailboxes && (focused || model.snapshot != nil)
    }

    public func search(_ text: String) {
      guard text != query else { return }
      query = text
      reload()
    }

    /// Keeps each mailbox's folders, unread counts and failed folders for the sidebar.
    private func learn(_ value: MailboxProjection) {
      for status in value.coverage {
        let id = status.scope.connection.id
        guard status.failure == nil else {
          unread[id] = nil
          continue
        }
        let labels = status.sectionFolders
        // Saved mail alone may not know an IMAP server's folders yet.
        if folders[id] != labels, !labels.isEmpty || !status.cacheOnly { folders[id] = labels }
        if unread[id] != status.unread { unread[id] = status.unread }
        let failed = status.failedFolders.subtracting(["INBOX"])
        if failedFolders[id, default: []] != failed { failedFolders[id] = failed }
      }
    }

    /// A refused action stays reported when a mailbox's attempt replaces the runtime.
    public func keepNotices(of previous: MacInbox) {
      previous.model.keepFailures()
      model.notices = previous.model.notices
      model.notices.keep(connections)
    }

    private func reload(keepingPending: Bool = false) {
      if !keepingPending { pending = nil }
      reopened = false
      // Leaving the view forgets its summary before the next render.
      model.dismissAssistance()
      // A delayed provider refusal belongs to this window even after a search edit.
      let notices = model.notices
      model = InboxModel(
        workers: listed.workers, assistance: listed.assistance, readOnOpen: listed.readOnOpen,
        peers: connections.dropFirst().flatMap(\.workers))
      model.notices = notices
    }

    func go(_ next: Destination) {
      outgoing?.folder = nil
      guard next != destination, connections.contains(where: { $0.id == next.scope }) else {
        return
      }
      destination = next
      reload()
    }

    func choose(_ next: InboxConnection.ID) {
      go(next.map { .mailbox($0, folder: nil) } ?? .allInboxes)
    }

    private func adjacent(_ offset: Int) -> MailboxProjection.ID? {
      guard let rows = model.snapshot.map({ $0.rows + $0.online }) else { return nil }
      guard let index = rows.firstIndex(where: { $0.id == model.selection }) else {
        return offset > 0 ? rows.first?.id : nil
      }
      return rows.indices.contains(index + offset) ? rows[index + offset].id : nil
    }

    public func allows(_ command: Command) -> Bool {
      if outgoing?.folder != nil && command != .newMessage && command != .allInboxes
        && command != .drafts
      {
        return false
      }
      return switch command {
      case .newMessage: sender != nil && model.snapshot != nil
      case .allInboxes: true
      case .goToArchive: !showingArchive && archiveMailbox != nil
      case .drafts: outgoing != nil
      case .reply, .replyAll, .forward:
        model.body != nil
          && selectedID.flatMap { senders.sender(of: $0.thread.scope.connection.id) } != nil
          && selectedMessage?.draft != true
          && (command != .forward || model.body?.canForwardAsText == true)
      case .toggleRead: model.selected.map(model.canMarkRead) == true
      case .moveTo: canMoveToArchive || (!model.saving && !destinations.isEmpty)
      case .pin: !pinning && pins != nil && selectedID != nil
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
      case .archive: model.canArchive
      case .delete:
        !model.saving && model.selected.map { model.snapshot?.canTrash($0) == true } == true
      case .undo: model.canUndo
      case .print, .exportPDF: model.selected != nil && model.body != nil
      case .showOriginal: original != nil
      }
    }

    func refresh() async {
      guard allows(.refresh) else { return }
      // A saved search can show fewer connections than the window has.
      await model.tryAgain(syncRows)
    }

    public func run(_ command: Command) {
      guard allows(command) else { return }
      switch command {
      case .newMessage: compose()
      case .reply: respond(.reply)
      case .replyAll: respond(.replyAll)
      case .forward: respond(.forward)
      case .toggleRead: if let selectedID { model.change(.toggleRead, selectedID) }
      case .moveTo: moveTo()
      case .drafts: outgoing?.folder = .drafts
      case .pin: togglePin()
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
      }
    }

    private var original: MacMessageSource? {
      guard let id = selectedID, let message = selectedMessage,
        let worker = connections.dropFirst().compactMap(\.workers.first)
          .first(where: { $0.scope == id.thread.scope }), worker.readsSource
      else { return nil }
      return MacMessageSource(id: id, message: message, worker: worker, catalog: catalog)
    }

    public var printPage: (MailboxProjection.ID, String)? {
      guard let row = model.selected, let body = model.body else { return nil }
      return (row.id, MessageReader.printPage(row.message, body: body))
    }

    public func view<Document: View>(
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
    ) -> some View {
      MailWindow(
        desktop: self, connection: Binding(get: { self.destination.scope }, set: choose),
        render: render
      )
      .id(ObjectIdentifier(model))
      .onChange(of: place) { if self.place != nil { self.invalidatePlace() } }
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
    }
  }
#endif
