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
      content.background(MailColors(scheme: scheme).panel, in: Capsule())
        .glassEffect()
        .shadow(color: .black.opacity(scheme == .light ? 0.08 : 0.30), radius: 4, y: 2)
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
    private static let symbols = [
      "person": "person.fill", "people": "person.2", "laptop": "laptopcomputer",
      "book": "text.book.closed", "airplane": "airplane", "cart": "cart",
      "paintbrush": "paintbrush", "star": "star",
    ]
    @Environment(\.colorScheme) private var scheme
    private let name: String
    private let style: (icon: String?, color: String?)?
    private let size: CGFloat

    public init(name: String, style: (icon: String?, color: String?)?, size: CGFloat) {
      self.name = name
      self.style = style
      self.size = size
    }

    public var body: some View {
      Group {
        if let symbol = Self.symbols[style?.icon ?? ""] {
          Image(systemName: symbol).symbolRenderingMode(.monochrome).font(.system(size: 10))
            .accessibilityHidden(true)
        } else {
          Text(String(name.prefix(1)).uppercased()).font(.system(size: 11, weight: .semibold))
            .accessibilityHidden(true)
        }
      }.foregroundStyle(.white).frame(width: size, height: size)
        .background(MailColors(scheme: scheme).profile(style?.color ?? "graphite"), in: Circle())
    }
  }

  /// Keeps the label's color while its menu is open and deepens the fill instead.
  private struct SwitcherStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.label.background(
        Color.primary.opacity(configuration.isPressed ? 0.06 : 0), in: .rect(cornerRadius: 6))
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
          Text(catalog.text("commands.shortcut")).font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6).frame(minWidth: 29, minHeight: 17)
            .background(MailColors(scheme: scheme).quiet, in: .rect(cornerRadius: 5))
        }
        .font(.system(size: 13)).foregroundStyle(MailColors(scheme: scheme).secondary)
        .padding(.leading, 14).padding(.trailing, 8)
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
      let mailbox: String?
      var folder, unified: String?
      var pins, outbox, drafts: Bool?

      var isInbox: Bool {
        (folder == nil || folder == "INBOX") && unified == nil && pins != true && outbox != true
          && drafts != true
      }
    }
    struct Selection: Codable, Equatable {
      let mailbox, id: String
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
      case reply, replyAll, forward, toggleRead, drafts, pin, moveTo, zoomIn, zoomOut, actualSize
    }

    public let profile: String
    let connections: [InboxConnection]
    public let outgoing: MacOutgoing?
    let catalog: InterfaceCatalog
    private let sendable: [String]
    public var defaultSender: String?
    private let profileAddresses: [String]
    private var index: Int
    private(set) var showingArchive = false
    private var archiveIndex: Int? {
      guard let scope = selectedID?.thread.scope else { return nil }
      return connections.indices.dropFirst().first {
        guard let worker = connections[$0].workers.first else { return false }
        return worker.scope == scope && worker.hasGmailArchive
      }
    }
    private var pending: MacPlace.Selection?
    private(set) var model: InboxModel
    private(set) var query = ""
    public private(set) var searchRequest = 0
    public var updatedAt: Date?
    public var profiles: [String: String] = [:]
    public var profileStyle: (icon: String?, color: String?)?
    public var switchProfile: (String) -> Void = { _ in }
    public var settings: () -> Void = {}
    public var manageProfiles: () -> Void = {}
    public var moveTo: () -> Void = {}
    public var zoom: Int? {
      get { model.messageZoom?.percent }
      set { if zoomable { model.messageZoom = newValue.map(MessageZoom.init) } }
    }
    public var zoomable: Bool { outgoing?.folder == nil && model.body?.rich != nil }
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
    public var pinned: Bool { model.selected.map { pins?.contains($0.pin) == true } ?? false }
    // Archive removes INBOX in Gmail. It is not a user label.
    public var canMoveToArchive: Bool {
      !showingArchive && archiveIndex != nil && allows(.archive)
    }

    public var destinations: [GmailLabel] {
      guard let row = model.selected, selectedID != nil else { return [] }
      return model.snapshot?.destinations(for: row) ?? []
    }
    public var receivingAddress: String? {
      guard let scope = selectedID?.thread.scope else { return nil }
      return connections.dropFirst().first { $0.workers.first?.scope == scope }?.address
    }

    public func refreshPins() async {
      guard let collections else { return }
      let updated = try? await collections.pinned()
      if !Task.isCancelled { pins = updated }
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

    public func response(
      _ kind: Draft.Response.Kind, selection: MailboxProjection.ID,
      transfer: @escaping @Sendable () -> any RemoteImages
    ) async throws -> (Draft, MessageReader) {
      guard let coordinator = model.window, let address = receivingAddress, selectedID == selection,
        let message = selectedMessage, sendable.contains(selection.thread.scope.connection.id)
      else { throw DraftFailure.stale }
      let reader = try await coordinator.presentation(selection, transfer: transfer)
      guard coordinator === model.window, selectedID == selection,
        let headers = reader.correspondence,
        kind != .forward
          || (allows(.forward) && reader.attachmentInventoryComplete
            && reader.body.canForwardAsText)
      else { await reader.close(); throw DraftFailure.unavailable }
      let sender = Draft.Sender(connection: selection.thread.scope.connection.id, address: address)
      let draft = sender.response(
        kind, message: message.id, thread: message.threadId.isEmpty ? nil : message.threadId,
        subject: message.subject, headers: headers, received: message.receivedAt,
        readable: reader.body.plainText, identities: profileAddresses, files: reader.attachments)
      return (draft, reader)
    }
    public var printMessage: () -> Void = {}
    public var invalidatePlace: () -> Void = {}

    public init?(
      profile: String, connections: [InboxConnection], sendable: [String]? = nil,
      defaultSender: String? = nil, profileAddresses: [String]? = nil,
      outgoing: MacOutgoing? = nil, restoring place: MacPlace? = nil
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
      self.sendable = sendable ?? connections.compactMap { $0.workers.first?.scope.connection.id }
      self.defaultSender = defaultSender
      self.profileAddresses = profileAddresses ?? connections.map(\.address)
      let items = [InboxConnection(readOnlyInboxes: connections)] + connections
      self.connections = items
      let saved = place?.profile == profile ? place : nil
      if saved?.view.drafts == true { outgoing?.folder = .drafts }
      if saved?.view.outbox == true { outgoing?.folder = .outbox }
      let restored = saved?.view.mailbox.flatMap { mailbox in
        connections.firstIndex { $0.workers.first?.scope.connection.id == mailbox }.map { $0 + 1 }
      }
      let start = restored ?? 0
      index = start
      model = InboxModel(workers: items[start].workers, assistance: items[start].assistance)
      showingArchive =
        restored != nil && saved?.view.folder == "ARCHIVED"
        && items[start].workers.first?.hasGmailArchive == true
      if let saved, saved.view.isInbox || showingArchive,
        saved.view.mailbox == nil || restored != nil,
        (saved.selected?.folder ?? "INBOX") == (showingArchive ? "ARCHIVED" : "INBOX")
      {
        pending = saved.selected
      }
      outgoing?.outboxEmptied = { [weak self] in self?.choose(0) }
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
      let folder = showingArchive ? "ARCHIVED" : nil
      let selected = model.selection.map { id in
        MacPlace.Selection(
          mailbox: id.thread.scope.connection.id, id: id.message,
          epoch: id.thread.scope.connection.epoch, receivedAt: id.receivedAt, folder: folder,
          pages: snapshot.coverage.first { $0.scope == id.thread.scope }?.revealed)
      }
      return MacPlace(
        profile: profile, view: .init(mailbox: mailbox, folder: folder),
        selected: selected ?? pending)
    }

    private var mailbox: String? {
      index == 0 ? nil : connections[index].workers.first?.scope.connection.id
    }

    public var sender: String? {
      if outgoing?.folder == nil, let mailbox { return sendable.contains(mailbox) ? mailbox : nil }
      return defaultSender ?? sendable.first
    }

    var noMailboxes: Bool { connections[0].workers.isEmpty }

    func observe() async {
      guard !noMailboxes else { return }
      let view: MailView =
        if showingArchive, let mailbox {
          .folder(connection: mailbox, name: "ARCHIVED")
        } else { .inboxes }
      await model.observe(
        profile: profile, view: view, query: query, initialPages: pending?.pages ?? 0
      ) { [weak self] value in
        guard let self, let restored = pending else { return nil }
        guard model.selection == nil else { pending = nil; return nil }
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

    private func reload() {
      pending = nil
      model = InboxModel(
        workers: connections[index].workers, assistance: connections[index].assistance)
    }

    func choose(_ next: Int) {
      outgoing?.folder = nil
      guard next != index || showingArchive, connections.indices.contains(next) else { return }
      showingArchive = false
      index = next
      reload()
    }

    private func adjacent(_ offset: Int) -> MailboxProjection.ID? {
      guard let rows = model.snapshot?.rows else { return nil }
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
      case .goToArchive: !showingArchive && archiveIndex != nil
      case .drafts: outgoing != nil
      case .reply, .replyAll, .forward:
        model.body != nil
          && selectedID.map { sendable.contains($0.thread.scope.connection.id) } == true
          && selectedMessage?.draft != true
          && (command != .forward || model.body?.canForwardAsText == true)
      case .toggleRead: model.selected.map(model.canMarkRead) == true
      case .moveTo: canMoveToArchive || (!model.saving && !destinations.isEmpty)
      case .pin: !pinning && pins != nil && selectedID != nil
      case .zoomIn, .zoomOut, .actualSize: zoomable
      case .refresh: model.snapshot != nil
      case .search: canEditSearch(focused: false)
      case .nextMessage: adjacent(1) != nil
      case .previousMessage: adjacent(-1) != nil
      case .archive: model.canArchive
      case .delete:
        !model.saving && model.selected.map { model.snapshot?.canTrash($0) == true } == true
      case .undo: model.canUndo
      case .print: model.selected != nil && model.body != nil
      }
    }

    func refresh() async {
      guard allows(.refresh) else { return }
      let current = model
      let selected = index == 0 ? connections.dropFirst() : connections[index...index]
      for connection in selected { await connection.reconnect() }
      if model === current { await current.reconnect() }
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
      case .zoomIn, .zoomOut, .actualSize:
        let current =
          model.messageZoom
          ?? MessageZoom(UserDefaults.standard.integer(forKey: "UnwiredMessageZoom"))
        let next =
          command == .actualSize
          ? MessageZoom(100) : command == .zoomIn ? current.larger : current.smaller
        if let next { zoom = next.percent }
      case .allInboxes: choose(0)
      case .goToArchive:
        guard let archiveIndex else { return }
        index = archiveIndex
        showingArchive = true
        reload()
      case .search: searchRequest += 1
      case .refresh: Task { await refresh() }
      case .nextMessage: model.select(adjacent(1))
      case .previousMessage: model.select(adjacent(-1))
      case .archive: model.archive()
      case .delete: if let selectedID { model.change(.trash, selectedID) }
      case .undo: model.restore()
      case .print: printMessage()
      }
    }

    public var printPage: (MailboxProjection.ID, String)? {
      guard let row = model.selected, let body = model.body else { return nil }
      return (row.id, MessageReader.printPage(row.message, body: body))
    }

    public func view<Document: View>(
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
    ) -> some View {
      MailWindow(
        desktop: self, connection: Binding(get: { self.index }, set: choose), render: render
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
              catalog.text("inbox.noMailboxesDetail", values: ["profile": profiles[profile] ?? ""])
            )
            .frame(maxWidth: 260).multilineTextAlignment(.center)
            Button(action: manageProfiles) {
              Text(catalog.text("profiles.manage")).padding(.horizontal, 12).frame(height: 28)
                .background(colors.quiet, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(colors.primary).padding(.top, 20)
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
      let icon = profileStyle?.icon ?? "firstLetter"
      let color = profileStyle?.color ?? "graphite"
      let name = profiles[profile] ?? profile
      let appearance = outgoing.map {
        [
          name, $0.catalog.text("profiles.icons." + icon),
          $0.catalog.text("profiles.colors." + color),
        ]
        .joined(separator: ", ")
      }
      return Menu {
        Picker(
          catalog.text("profiles.mailProfile"),
          selection: Binding(get: { self.profile }, set: { self.switchProfile($0) })
        ) {
          ForEach(profiles.keys.sorted(), id: \.self) { key in
            Text(self.profiles[key] ?? key).tag(key)
          }
        }
        .pickerStyle(.inline).labelsHidden()
        if let catalog = outgoing?.catalog {
          Divider()
          Button(
            catalog.text("profiles.manage"), systemImage: "gearshape", action: manageProfiles
          ).labelStyle(.titleAndIcon)
        }
      } label: {
        HStack(spacing: 8) {
          MacProfileAvatar(name: name, style: profileStyle, size: 22)
          Text(name).fontWeight(.semibold).lineLimit(1)
          Spacer(minLength: 0)
          Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(
            colors.secondary)
        }.padding(.horizontal, 8).frame(height: 28)
          .background(colors.quiet, in: .rect(cornerRadius: 6))
          .contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(SwitcherStyle()).menuIndicator(.hidden)
      .accessibilityLabel(catalog.text("profiles.mailProfile"))
      .accessibilityValue(appearance ?? name)
      .padding(.top, 6).padding(.bottom, 2)
    }

    func sidebarActions(colors: MailColors) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        colors.separator.frame(height: 1)
        outgoing?.sidebar(colors: colors)
        Button(action: settings) {
          Label {
            Text(self.catalog.text("native.settingsTitle"))
          } icon: {
            Image(systemName: "gearshape").foregroundStyle(colors.ink).accessibilityHidden(true)
          }
          .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
          .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }.foregroundStyle(colors.primary).padding(.horizontal, 16).padding(.bottom, 18)
    }
  }
#endif
