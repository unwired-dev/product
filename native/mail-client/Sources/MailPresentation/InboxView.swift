import MailDomain
import MailEngine
import SwiftUI

extension InboxMessage {
  var received: Date? {
    (try? Date(receivedAt, strategy: .iso8601))
      ?? (try? Date(receivedAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
  }
  var time: String { received?.formatted(date: .omitted, time: .shortened) ?? "" }
  #if os(macOS)
    func readerTime(_ catalog: InterfaceCatalog) -> String {
      guard let received else { return time }
      let locale = catalog.locale
      let calendar = catalog.override == nil ? Calendar.current : locale.calendar
      let style = Date.FormatStyle(locale: locale, calendar: calendar)
      let clock = catalog.clock(received)
      if calendar.isDateInToday(received) {
        return catalog.text("message.today", values: ["time": clock])
      }
      if calendar.isDateInYesterday(received) {
        return catalog.text("message.yesterday", values: ["time": clock])
      }
      var date = style.weekday(.abbreviated).month(.abbreviated).day()
      if !calendar.isDate(received, equalTo: .now, toGranularity: .year) { date = date.year() }
      return catalog.text(
        "message.dated", values: ["date": received.formatted(date), "time": clock])
    }

    func listTime(_ catalog: InterfaceCatalog) -> String {
      guard let received, !Calendar.current.isDateInToday(received) else { return time }
      if Calendar.current.isDateInYesterday(received) { return day(catalog) }
      return received.formatted(.dateTime.weekday(.wide).locale(catalog.locale))
    }
  #endif

  func day(_ catalog: InterfaceCatalog) -> String {
    guard let received else { return "" }
    if Calendar.current.isDateInToday(received) { return catalog.text("inbox.today") }
    if Calendar.current.isDateInYesterday(received) { return catalog.text("inbox.yesterday") }
    #if os(macOS)
      if let previous = Calendar.current.date(byAdding: .weekOfYear, value: -1, to: .now),
        Calendar.current.isDate(received, equalTo: previous, toGranularity: .weekOfYear)
      {
        return catalog.text("inbox.lastWeek")
      }
    #endif
    return received.formatted(
      Date.FormatStyle(date: .abbreviated, time: .omitted, locale: catalog.locale))
  }

  /// The first letters of the sender's first two names.
  var initials: String {
    sender.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
  }
}

/// Names the rows below it, between two rules.
struct ListDivider: View {
  let title: String
  let colors: MailColors
  let compact: Bool
  let scale: CGFloat

  var body: some View {
    let text = scale == 1 ? MailType.standard : .ipadList
    HStack(spacing: 10) {
      colors.rule.frame(height: 1)
      Text(title).fixedSize().accessibilityAddTraits(.isHeader)
      colors.rule.frame(height: 1)
    }
    .font(compact ? .footnote : text.subheadline)
    .fontWeight(.semibold).foregroundStyle(colors.secondary)
    .frame(minHeight: compact ? 38 : 32 * scale)
    .padding(.horizontal, compact ? MailSpacing.xs : 10 * scale)
  }
}

/// Whether an Inbox row starts a day and draws a separator, from its own and its neighbours' days.
nonisolated struct InboxDayMarks {
  /// A header above the row.
  let day: Bool
  /// A separator below the row.
  let separator: Bool

  /// `previous` and `next` are nil at either end of the list.
  init(day: String, previous: String?, next: String?, showDays: Bool, searching: Bool) {
    self.day = showDays && (previous.map { $0 != day } ?? !searching)
    separator = next.map { !showDays || $0 == day } ?? searching
  }
}

extension InterfaceCatalog {
  #if os(macOS)
    /// The hour and minute, without the leading zero that some regions write.
    func clock(_ date: Date, zone: TimeZone = .current) -> String {
      let calendar = override == nil ? Calendar.current : locale.calendar
      var clock = date.formatted(
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone).hour().minute())
      let zero = 0.formatted(.number.locale(locale))
      if clock.hasPrefix(zero) { clock.removeFirst(zero.count) }
      return clock
    }
  #endif

  func rowDate(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> (
    visible: String, spoken: String
  ) {
    // Use each instant’s own offset so a midnight transition still advances the local date.
    let zone = calendar.timeZone
    func localDay(_ instant: Date) -> Int {
      let seconds = instant.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: instant))
      return Int(floor(seconds / 86_400))
    }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone)
    let spoken = date.formatted(style.weekday(.wide).year().month(.wide).day().hour().minute())
    switch localDay(now) - localDay(date) {
    case ...0: style = style.hour().minute()
    case 1: return (text("inbox.yesterday"), spoken)
    case 2..<7: style = style.weekday(.wide)
    default: style = style.month(.abbreviated).day()
    }
    return (date.formatted(style), spoken)
  }

  func rowLabel(_ message: InboxMessage) -> String {
    text(
      message.unread ? "inbox.spokenRow_unread" : "inbox.spokenRow",
      values: ["sender": message.sender, "subject": message.subject])
  }

  func rowLabel(_ row: String, adding detail: String) -> String {
    text("inbox.spokenRow_detail", values: ["row": row, "detail": detail])
  }
}

#if os(iOS)
  /// The outcome of the last change, with Undo, 12pt above whatever it sits on.
  struct ChangeToast: View {
    let model: InboxModel
    let catalog: InterfaceCatalog
    let mobile: MobileScene?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      if model.canUndo {
        HStack(spacing: 26) {
          ChangeLabel(change: model.lastChange, catalog: catalog)
            .labelReservedIconWidth(22).labelIconToTitleSpacing(10).font(.subheadline)
            .foregroundStyle(colors.primary)
          // The action is accent/ink in Light and text/primary in Dark (DESIGN.md › Toast).
          let blocked = mobile?.palette == true || mobile?.composer != nil
          Button(catalog.text("native.undo")) { model.restore() }.keyboardShortcut("z")
            .disabled(blocked)
            .foregroundStyle(scheme == .light ? colors.ink : colors.primary)
            // The explicit colour would hide the system's disabled dimming.
            .opacity(blocked ? 0.4 : 1)
        }
        .fontWeight(.semibold).padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.xl)
        .frame(minHeight: 48).glassEffect().padding(.bottom, MailSpacing.m)
      }
    }
  }
#endif

/// iPhone and iPad show no toast for Move to Inbox from Trash, and the reader it closes takes
/// VoiceOver's focus along.
@MainActor func announceRestore(_ catalog: InterfaceCatalog) {
  var text = AttributedString(catalog.text("inbox.changed.restore"))
  text.accessibilitySpeechAnnouncementPriority = .high
  AccessibilityNotification.Announcement(text).post()
}

/// What the toast says the last change did.
struct ChangeLabel: View {
  let change: SearchCoordinator.Action
  let catalog: InterfaceCatalog

  var body: some View {
    switch change {
    case .archive: Label(catalog.text("inbox.changed.archive"), systemImage: "archivebox")
    case .trash: Label(catalog.text("inbox.changed.trash"), systemImage: "trash")
    case .spam: Label(catalog.text("inbox.changed.spam"), systemImage: "xmark.bin")
    case .restore:
      Label(catalog.text("inbox.changed.restore"), systemImage: "tray.and.arrow.down")
    case .move: Label(catalog.text("inbox.changed.move"), systemImage: "folder")
    case .toggleRead: Label(catalog.text("inbox.changed.toggleRead"), systemImage: "envelope")
    }
  }
}

public struct InboxConnection: Identifiable {
  public let address: String
  let providerLabel: String?
  let previousAliases: [String]
  public let workers: [MailboxWorker]
  let readOnly: Bool
  let canSend: Bool
  let assistance: AssistanceSettings?
  let readOnOpen: ReadOnOpen?
  let reconnect: () async -> Void

  public init(
    address: String, worker: MailboxWorker, canSend: Bool = true,
    providerLabel: String? = nil, previousAliases: [String] = [],
    assistance: AssistanceSettings? = nil, readOnOpen: ReadOnOpen? = nil,
    reconnect: @escaping () async -> Void
  ) {
    self.address = address
    self.providerLabel = providerLabel
    self.previousAliases = previousAliases
    self.canSend = canSend
    workers = [worker]
    readOnly = false
    self.assistance = assistance
    self.readOnOpen = readOnOpen
    self.reconnect = reconnect
  }

  public init(readOnlyInboxes: [InboxConnection]) {
    address = ""
    providerLabel = nil
    previousAliases = []
    canSend = false
    readOnly = true
    workers = readOnlyInboxes.flatMap(\.workers)
    // The windows of one account share its settings; each message uses its own mailbox's Profile.
    let shared = readOnlyInboxes.first?.assistance
    assistance = readOnlyInboxes.allSatisfy { $0.assistance === shared } ? shared : nil
    // One account's mailboxes read the same storage.
    readOnOpen = readOnlyInboxes.first?.readOnOpen
    reconnect = {}
  }

  /// IMAP at an Apple address is iCloud.
  var isICloud: Bool {
    let domain = address.split(separator: "@").last?.lowercased() ?? ""
    return workers.first?.provider == "imap"
      && ["icloud.com", "me.com", "mac.com"].contains(domain)
  }

  func name(_ catalog: InterfaceCatalog) -> String {
    readOnly ? catalog.text("inbox.allInboxes") : address
  }

  func providerName(_ catalog: InterfaceCatalog) -> String {
    guard let worker = workers.first else { return "" }
    return catalog.text(
      isICloud ? "invitation.providers.icloud" : "mailProviders." + worker.provider)
  }

  /// The connection's heading: its provider and address.
  func title(_ catalog: InterfaceCatalog) -> String? {
    guard !readOnly else { return nil }
    let provider = providerName(catalog)
    return catalog.text(
      "mailboxes.connectionTitle", values: ["provider": provider, "address": address])
  }

  /// The mailbox, which stays the same when connections are added, removed or reordered. Nil for
  /// All Inboxes.
  public var id: MailboxScope? { readOnly ? nil : workers.first?.scope }
}

struct MailWindow<Document: View, Settings: View>: View {
  let model: InboxModel
  let connections: [InboxConnection]
  @Binding var connection: InboxConnection.ID
  let catalog: InterfaceCatalog
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  let settings: () -> Settings
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @State private var today = Date.now
    @AppStorage("dev.unwired.preference.command-palette-hint") private var hint = ""
  #else
    private var desktop: MacInbox?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var active
  #endif
  @State private var attempt = 0
  @State private var visibility = NavigationSplitViewVisibility.automatic
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    private var compact: Bool { size == .compact }
    private var scale: CGFloat { compact ? 1 : MailScale.ipadList }
  #else
    private var compact: Bool { false }
    private var scale: CGFloat { 1 }
  #endif

  private var colors: MailColors { MailColors(scheme: scheme) }
  @Environment(ListSettings.self) private var listSettings: ListSettings?
  private var text: MailType { scale == 1 ? .standard : .ipadList }
  /// The selection always names one of `connections`, which a window never changes.
  private var current: InboxConnection {
    connections.first { $0.id == connection } ?? connections[0]
  }

  init(
    model: InboxModel, connections: [InboxConnection], connection: Binding<InboxConnection.ID>,
    catalog: InterfaceCatalog,
    render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document,
    settings: @escaping () -> Settings
  ) {
    self.settings = settings
    self.model = model
    self.connections = connections
    _connection = connection
    self.catalog = catalog
    self.render = render
  }

  #if os(macOS)
    init(
      desktop: MacInbox, connection: Binding<InboxConnection.ID>,
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
    ) where Settings == EmptyView {
      self.init(
        model: desktop.model, connections: desktop.connections, connection: connection,
        catalog: desktop.catalog, render: render, settings: { EmptyView() })
      self.desktop = desktop
      _visibility = State(initialValue: desktop.sidebarShown ? .automatic : .doubleColumn)
    }
  #endif

  var body: some View {
    Group {
      if compact {
        NavigationStack {
          list()
            .navigationTitle(catalog.text("inbox.title"))
            #if os(iOS)
              .toolbarVisibility(
                mobile?.searching == true && UIDevice.current.userInterfaceIdiom == .phone
                  ? .hidden : .automatic,
                for: .navigationBar
              )
              .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
              ToolbarItem(placement: .navigation) { accounts }
              ToolbarItem(placement: .principal) {
                #if os(iOS)
                  if let mobile, UIDevice.current.userInterfaceIdiom == .pad {
                    CommandInput(scene: mobile)
                  } else {
                    VStack(spacing: 0) {
                      Text(catalog.text("inbox.title")).font(.headline)
                        .foregroundStyle(colors.primary)
                      Text(subtitle).font(.caption).foregroundStyle(colors.secondary)
                    }
                    .lineLimit(type.isAccessibilitySize ? nil : 1).frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    .commandHeader(mobile)
                  }
                #endif
              }
            }
            .navigationDestination(
              isPresented: Binding(
                get: { model.selected != nil }, set: { if !$0 { model.select(nil) } }
              )
            ) { detail() }
            #if os(iOS)
              .navigationDestination(
                isPresented: Binding(
                  get: { UIDevice.current.userInterfaceIdiom == .phone && mobile?.account == true },
                  set: { mobile?.account = $0 }
                )
              ) { settings() }
            #endif
        }
        #if os(iOS)
          // A window can also grow from here straight to three columns.
          .onAppear { visibility = .all }
        #endif
      } else {
        #if os(iOS)
          GeometryReader { bounds in
            if bounds.size.width < 1100 || type.isAccessibilitySize {
              // A three-column split overlays the reader in portrait. Keep both mail panes visible.
              HStack(spacing: 0) {
                NavigationStack {
                  list(narrow: true).toolbar { ToolbarItem(placement: .navigation) { accounts } }
                }
                .frame(width: min(391, bounds.size.width * 0.47))
                Divider()
                NavigationStack { detail(narrow: true) }
                  .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                  } action: {
                    mobile?.readerWidth = $0
                  }
              }
              // Not on disappearance: a replaced window disappears after its successor is measured.
              .onAppear {
                mobile?.sidebarWidth = 0
                // The columns return with a rotation. The system can otherwise leave only the reader.
                visibility = .all
              }
            } else {
              columns
            }
          }
        #else
          columns
        #endif
      }
    }
    .tint(colors.primary)
    .task(id: listSettings.map(ObjectIdentifier.init)) { await listSettings?.load() }
    #if os(iOS)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
      ) { _ in
        today = .now
      }
      .task(id: mobile?.query ?? "") {
        await model.observe(profile: current.profile, query: mobile?.query ?? "")
      }
      .id(attempt)
    #else
      .task(id: attempt) { await desktop?.observe() }
      // Drafts and the Outbox replace the reader, so its summary goes.
      .onChange(of: desktop?.outgoing?.folder != nil) {
        if desktop?.outgoing?.folder != nil { model.dismissAssistance() }
      }
    #endif
  }

  private var columns: some View {
    NavigationSplitView(columnVisibility: $visibility) {
      VStack(alignment: .leading, spacing: 0) {
        #if os(macOS)
          desktop?.sidebar(colors: colors)
        #else
          if let mobile {
            // The frames draw it inside the panel. The system's button floats above it.
            Button {
              withAnimation { visibility = .doubleColumn }
            } label: {
              Label(mobile.catalog.text("native.hideSidebar"), systemImage: "sidebar.leading")
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.body.weight(.light))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 14).padding(.trailing, 14)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              HStack(spacing: MailSpacing.s * scale) {
                // The #2193 frames keep this 28pt monogram at the largest text size too.
                let diameter: CGFloat = scale == 1 ? 22 : 28
                Image(systemName: "person.fill")
                  .font(.system(size: diameter / 2))
                  .foregroundStyle(colors.accentOnFill)
                  .frame(width: diameter, height: diameter)
                  .background(colors.monogram, in: Circle())
                  .accessibilityHidden(true)
                Text(
                  catalog.text(mobile?.hasAccount == true ? "profiles.title" : "profiles.sample")
                ).fontWeight(.semibold)
              }
              .padding(.leading, MailSpacing.s)
              .frame(minHeight: 32 * scale)
              .padding(.top, scale == 1 ? MailSpacing.xs : 5)
              let section = catalog.text("mailboxes.title")
              Text(section).font(text.subheadline)
                .fontWeight(.semibold).foregroundStyle(colors.secondary)
                .padding(.leading, MailSpacing.s).padding(.top, 14).padding(.bottom, MailSpacing.xs)
              if let mobile {
                Button(mobile.catalog.text("inbox.allInboxes"), systemImage: "tray.2") {
                  mobile.navigate(.allInboxes)
                }
                .fontWeight(mobile.allInboxes ? .semibold : .regular)
                .buttonStyle(.plain).padding(.horizontal, MailSpacing.s)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(
                  mobile.allInboxes ? colors.ink.opacity(0.12) : .clear,
                  in: .rect(cornerRadius: 7)
                )
                .accessibilityAddTraits(mobile.allInboxes ? .isSelected : [])
              }
              ForEach(connections) { item in
                let active = item.id == connection && mobile?.allInboxes != true
                Button {
                  connection = item.id
                } label: {
                  HStack {
                    Image(systemName: "tray").foregroundStyle(colors.ink).accessibilityHidden(true)
                    Text(item.name(catalog)).fontWeight(active ? .semibold : .regular)
                  }
                  .padding(.horizontal, MailSpacing.s)
                  .frame(maxWidth: .infinity, minHeight: scale == 1 ? 28 : 44, alignment: .leading)
                  .background(
                    active ? colors.selection : .clear,
                    in: RoundedRectangle(cornerRadius: MailRadius.control * scale)
                  )
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
              }
            }
            .font(text.body)
            .foregroundStyle(colors.primary)
            .padding(.horizontal, MailSpacing.l * scale)
          }
          if let mobile {
            VStack(alignment: .leading, spacing: 0) {
              Divider()
              mobileMenu
            }
            .font(.subheadline).padding(.horizontal, 29)
            .padding(.bottom, mobile.hasSettings ? 0 : 34)
          }
        #endif
      }
      .navigationTitle("")
      #if os(macOS)
        .safeAreaInset(edge: .bottom) {
          desktop?.sidebarActions(colors: colors)
        }
        .toolbar(removing: .sidebarToggle)
        .toolbar {
          if sidebarShown {
            ToolbarSpacer(.flexible)
            sidebarToggle
          }
        }
      #else
        .toolbarVisibility(mobile == nil ? .automatic : .hidden, for: .navigationBar)
      #endif
      .sidebarPanel(scale: scale)
      .navigationSplitViewColumnWidth(236 * scale + 16)
    } content: {
      #if os(macOS)
        Group {
          if let outgoing = desktop?.outgoing, outgoing.folder != nil {
            outgoing.list(colors: colors)
          } else if let desktop, desktop.noMailboxes {
            desktop.emptyInbox(colors: colors)
          } else {
            list().navigationSplitViewColumnWidth(340)
          }
        }
        .toolbar { if !sidebarShown { sidebarToggle } }
      #else
        list().navigationSplitViewColumnWidth(340 * scale)
          .toolbarVisibility(mobile == nil ? .automatic : .hidden, for: .navigationBar)
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named("mail-window")).minX
          } action: {
            mobile?.sidebarWidth = max(0, $0)
          }
      #endif
    } detail: {
      #if os(macOS)
        Group {
          if let outgoing = desktop?.outgoing, outgoing.folder != nil {
            outgoing.detail(colors: colors)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(colors.content.ignoresSafeArea())
          } else {
            detail()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .anchorPreference(key: MacCommandAnchor.self, value: .bounds) { $0 }
      #else
        detail()
          .onGeometryChange(for: CGFloat.self) {
            $0.size.width
          } action: {
            mobile?.readerWidth = $0
          }
      #endif
    }
    .navigationSplitViewStyle(.balanced)
    #if os(macOS)
      .windowButtons(at: sidebarShown ? CGPoint(x: 24, y: 27) : CGPoint(x: 14, y: 23))
      // The frames' 900pt window hides the sidebar, and widening it brings the sidebar back.
      .onGeometryChange(for: Bool.self) {
        $0.size.width > 900
      } action: {
        // A search replaces this view. That must not undo the person's own choice.
        guard desktop?.wide != $0 else { return }
        desktop?.wide = $0
        visibility = $0 ? .all : .doubleColumn
      }
      .onChange(of: sidebarShown, initial: true) { desktop?.sidebarShown = sidebarShown }
    #endif
  }

  #if os(macOS)
    private var sidebarShown: Bool { visibility != .doubleColumn && visibility != .detailOnly }

    /// The frames draw it without the system button's glass circle, level with the window buttons.
    @ToolbarContentBuilder private var sidebarToggle: some ToolbarContent {
      ToolbarItem(placement: sidebarShown ? .automatic : .navigation) {
        Button {
          withAnimation { visibility = sidebarShown ? .doubleColumn : .all }
        } label: {
          Label(
            catalog.text(sidebarShown ? "native.hideSidebar" : "native.showSidebar"),
            systemImage: "sidebar.leading"
          )
          .labelStyle(.iconOnly).frame(width: 32, height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).font(.system(size: 14, weight: .light))
        .padding(.top, sidebarShown ? 16 : 8).padding(.trailing, sidebarShown ? 10 : 0)
        .offset(x: -1.5, y: -0.5)
      }
      .sharedBackgroundVisibility(.hidden)
    }
  #endif

  private func refresh() async {
    #if os(macOS)
      if let desktop { await desktop.refresh(); return }
    #else
      if let mobile { Task { await mobile.pins.reconnect() } }
      if let mobile, mobile.combined {
        if await model.refreshSearch(
          profile: mobile.connection.profile, connections: mobile.profileMailboxes),
          mobile.inbox === model
        {
          attempt += 1
        }
        return
      }
    #endif
    await model.synchronize([current])
  }

  #if os(iOS)
    @ViewBuilder private var mobileMenu: some View {
      if let mobile {
        Button(catalog.text("drafts.heading"), systemImage: "doc") { mobile.navigate(.drafts) }
          .frame(minHeight: 44)
        if mobile.hasSettings {
          Button(mobile.catalog.text("settings.title"), systemImage: "gearshape") {
            mobile.navigate(.account)
          }
          .frame(minHeight: 44)
        }
      }
    }
  #endif

  private var accounts: some View {
    Menu(catalog.text("mailboxes.title"), systemImage: "tray") {
      #if os(iOS)
        mobileMenu
        let selection = Binding<InboxConnection.ID>(
          get: { mobile?.allInboxes == true ? nil : connection },
          set: { if let id = $0 { connection = id } else { mobile?.navigate(.allInboxes) } })
        Picker(catalog.text("inbox.title"), selection: selection) {
          if let mobile {
            Text(mobile.catalog.text("inbox.allInboxes")).tag(nil as InboxConnection.ID)
          }
          ForEach(connections) { item in
            Text(item.address).tag(item.id)
          }
        }
      #else
        Picker(catalog.text("inbox.title"), selection: $connection) {
          ForEach(connections) { item in
            Text(item.name(catalog)).tag(item.id)
          }
        }
      #endif
    }
  }

  @ViewBuilder private func detail(narrow: Bool = false) -> some View {
    if let message = model.selected?.message {
      #if os(macOS)
        let timestamp = message.readerTime(catalog)
      #else
        let timestamp = message.time
      #endif
      Reader(
        render: render, model: model, message: message, compact: compact, narrow: narrow,
        timestamp: timestamp, catalog: catalog
      )
      .id(model.selection)
    } else {
      #if os(macOS)
        MacNoThread(colors: colors, catalog: catalog)
      #else
        Text(catalog.text("message.empty")).font(scale == 1 ? .title3 : .body).foregroundStyle(
          colors.secondary
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.content.ignoresSafeArea())
      #endif
    }
  }

  #if os(macOS)
    private var listTitle: String {
      if case .search = desktop?.destination { return desktop?.title ?? "" }
      if model.isSearch { return catalog.text("search.title") }
      return desktop?.title ?? catalog.text("inbox.title")
    }
  #endif

  private var subtitle: String {
    let unread = catalog.text("inbox.unread", count: model.unread)
    #if os(macOS)
      if let desktop, !model.blockedChanges.isEmpty {
        return desktop.recoverySubtitle(unread: unread)
      }
      if let search = searchStatus {
        if search.searching {
          return catalog.text("search.searchingScope", values: ["scope": search.scope])
        }
        let count = model.snapshot.map { $0.rows.count + $0.online.count } ?? 0
        if count > 0 || (search.noResults && !model.actionFailed) {
          if case .search = desktop?.destination {
            return catalog.text("savedSearches.subtitle", count: count)
          }
          return catalog.text(
            "search.subtitleRegular", count: count, values: ["scope": search.scope])
        }
      }
      if let desktop, desktop.outgoing != nil {
        let unread = model.unread == 0 ? catalog.text("inbox.noUnread") : unread
        if let updated = desktop.updatedAt,
          Date.now.timeIntervalSince(updated) < 60 && !model.readOnly
        {
          return catalog.text(
            "inbox.statusUpdated",
            values: ["status": unread, "updated": catalog.text("inbox.updatedJustNow")])
        }
        return unread
      }
    #else
      if mobile?.allInboxes == true {
        return compact
          ? catalog.text(
            "inbox.subtitleLabel",
            values: ["scope": catalog.text("inbox.allInboxes"), "status": unread]) : unread
      }
    #endif
    return catalog.text(
      "inbox.subtitleLabel",
      values: ["scope": current.name(catalog), "status": unread])
  }

  @ViewBuilder private func list(narrow: Bool = false) -> some View {
    #if os(iOS)
      if let mobile, !compact {
        // Keep the command anchor mounted while a search replaces the list subscription.
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 10) {
            // The hidden navigation bar would otherwise carry the system's button.
            if !narrow && (visibility == .doubleColumn || visibility == .detailOnly) {
              Button {
                withAnimation { visibility = .all }
              } label: {
                Label(mobile.catalog.text("native.showSidebar"), systemImage: "sidebar.leading")
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }
              .labelStyle(.iconOnly).buttonStyle(.plain).font(.body.weight(.light))
            }
            CommandInput(scene: mobile)
            if !narrow {
              Spacer(minLength: 0)
              Button(catalog.text("native.refresh"), systemImage: "arrow.clockwise") {
                Task { await refresh() }
              }
              .labelStyle(.iconOnly).buttonStyle(.glass)
              // The Move picker's wider field covers it, and the open palette takes every tap.
              .opacity(mobile.movePicker ? 0 : 1)
            }
          }
          .padding(.horizontal, 14 * scale).padding(.top, narrow ? MailSpacing.s : 14)
          listContents(narrow: narrow).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(colors.content.ignoresSafeArea())
      } else {
        listContents(narrow: narrow)
      }
    #else
      listContents(narrow: narrow)
    #endif
  }

  #if os(iOS)
    private func commandHint(_ catalog: InterfaceCatalog) -> some View {
      let stacked = type.isAccessibilitySize
      let layout =
        stacked
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: MailSpacing.m))
        : AnyLayout(HStackLayout(spacing: MailSpacing.m))
      return layout {
        Image(systemName: "hand.draw").font(.body).foregroundStyle(colors.ink)
          .frame(width: 26).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(catalog.text("commands.hint")).font(.subheadline.weight(.semibold))
            .frame(minHeight: 40, alignment: .leading)
          Text(catalog.text("commands.hintDetail")).font(.footnote).foregroundStyle(
            colors.secondary
          )
          .frame(minHeight: 36, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        Button {
          hint = "seen"
        } label: {
          Image(systemName: "xmark").font(.footnote).foregroundStyle(colors.secondary)
            .frame(width: 44, height: 44).background(colors.quiet, in: Circle()).contentShape(
              Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(catalog.text("commands.dismissHint"))
        .frame(maxWidth: stacked ? .infinity : nil, alignment: .trailing)
      }
      .padding(.leading, MailSpacing.l).padding(.trailing, stacked ? MailSpacing.s : -MailSpacing.s)
      .padding(.vertical, MailSpacing.m)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
      .padding(.bottom, MailSpacing.s)
    }
  #endif

  @ViewBuilder private func listContents(narrow: Bool) -> some View {
    if let snapshot = model.displayed {
      #if os(iOS)
        let rows = mobile?.visibleRows(snapshot.rows, now: today) ?? snapshot.rows
        let searching = mobile?.searching == true
        let showHint =
          compact && !searching && mobile != nil && hint != "seen"
          && UIDevice.current.userInterfaceIdiom == .phone
        let showDays = !searching || UIDevice.current.userInterfaceIdiom == .pad
        let search =
          searching && (model.snapshot == nil || mobile?.showsCurrentResults == true)
          ? searchStatus : nil
      #else
        let rows = snapshot.rows
        let searching = false
        let showHint = false
        let showDays = true
        let search = searchStatus
      #endif
      #if os(macOS)
        let notices = desktop == nil ? [] : model.blockedChanges
        let pending =
          snapshot.pending
          - (desktop == nil
            ? 0
            : snapshot.coverage.reduce(0) {
              $0 + $1.changes.count
            })
        let showFailure =
          model.otherFailure
          || (notices.isEmpty && snapshot.coverage.contains(where: \.blocked))
      #else
        let pending = snapshot.pending
        let showFailure = model.otherFailure || snapshot.coverage.contains(where: \.blocked)
      #endif
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: compact ? .center : .leading, spacing: 1) {
          if !compact && !searching {
            #if os(iOS)
              Text(catalog.text(mobile?.allInboxes == true ? "inbox.allInboxes" : "inbox.title"))
                .font(text.title3Emphasized).frame(minHeight: 23).padding(.top, narrow ? 0 : 7)
            #endif
            #if os(macOS)
              Text(subtitle)
                .font(!notices.isEmpty && type > .large ? .body : text.subheadline)
                .foregroundStyle(colors.secondary)
            #else
              Text(subtitle).font(text.subheadline).foregroundStyle(colors.secondary)
            #endif
          }
          if model.readOnly && model.snapshot?.coverage.isEmpty == false {
            Text(catalog.text("inbox.readOnly")).font(.caption)
          }
          if showFailure {
            Text(catalog.text("inbox.updateFailed")).font(.caption)
            #if os(iOS)
              if searching {
                Button(catalog.text("common.retry")) {
                  model.acknowledgeFailure()
                  attempt += 1
                }.frame(minHeight: 44)
              }
            #endif
          }
          if pending > 0 {
            Text(catalog.text("inbox.pending", count: pending)).font(.caption)
          }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        #if os(iOS)
          .padding(.top, searching || showHint || (!compact && mobile != nil) ? 0 : 11)
        #endif
        .padding(
          .bottom, searching ? (compact ? MailSpacing.xs : 3) : (showHint ? MailSpacing.s : 10)
        ).padding(
          .horizontal, 14 * scale)
        #if os(iOS)
          if searching, let mobile, !mobile.allInboxes, mobile.profileMailboxes.count > 1 {
            @Bindable var scene = mobile
            Picker(scene.catalog.text("search.title"), selection: $scene.searchAll) {
              Text(scene.catalog.text("search.allMailboxes")).tag(true)
              Text(scene.catalog.text("search.currentMailbox")).tag(false)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44).padding(.horizontal, MailSpacing.l).padding(
              .bottom, compact ? 33 : MailSpacing.xl)
          }
        #endif
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              #if os(iOS)
                if showHint, let mobile { commandHint(mobile.catalog) }
              #endif
              #if os(iOS)
                if searching, !rows.isEmpty, let mobile {
                  let scope =
                    mobile.combined
                    ? mobile.catalog.text("search.allMailboxes") : mobile.connection.address
                  Text(mobile.catalog.text("search.topResults"))
                    .font(.footnote.weight(.semibold)).foregroundStyle(colors.secondary)
                    .frame(maxWidth: .infinity, minHeight: compact ? 21 : 24, alignment: .leading)
                    .padding(.bottom, compact ? 0 : 7)
                    .padding(.leading, compact ? 18 : 10)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(
                      mobile.catalog.text(
                        "search.topResultsLabel", count: rows.count + snapshot.online.count,
                        values: ["scope": scope]))
                } else if rows.isEmpty, let mobile, mobile.showsCurrentResults {
                  if !searching && !snapshot.rows.isEmpty {
                    Text(mobile.catalog.text("filters.emptyDetail")).foregroundStyle(
                      colors.secondary
                    )
                    .padding()
                  }
                }
              #endif
              #if os(macOS)
                if let desktop {
                  ForEach(notices) { change in
                    RecoveryNotice(inbox: desktop, change: change, colors: colors)
                      .padding(
                        .bottom, change.id == notices.last?.id ? MailSpacing.xs : MailSpacing.s)
                  }
                }
              #endif
              ForEach(rows.enumerated(), id: \.element.id) { index, row in
                let day = row.message.day(catalog)
                let marks = InboxDayMarks(
                  day: day, previous: index == 0 ? nil : rows[index - 1].message.day(catalog),
                  next: rows.indices.contains(index + 1)
                    ? rows[index + 1].message.day(catalog) : nil,
                  showDays: showDays, searching: searching)
                if marks.day {
                  ListDivider(title: day, colors: colors, compact: compact, scale: scale)
                    #if os(macOS)
                      // The frames leave 4pt more above each later day than above the first.
                      .padding(.top, index == 0 ? 0 : MailSpacing.xs)
                    #endif
                }
                messageRow(row, separator: marks.separator).id(row.id)
              }
              if let search {
                ServerResults(
                  status: search, query: shownQuery, catalog: catalog, colors: colors,
                  compact: compact, scale: scale,
                  retry: { Task { await model.searchAgain(connections) } }
                ) {
                  ForEach(snapshot.online) { messageRow($0, separator: true) }
                }
              }
              if !searching, let page = snapshot.nextPage {
                Color.clear.frame(height: 0).accessibilityHidden(true)
                  .task(id: page) { await model.showOlder(page) }
              }
            }
            .padding(.horizontal, compact ? MailSpacing.l : 6 * scale)
            #if os(macOS)
              .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.recoveryReturns)
            #endif
          }
          .overlay(alignment: searchAlignment) { if !compact { searchState(search) } }
          #if os(macOS)
            .onChange(of: notices, initial: true) {
              if active == .key { desktop?.announceRecoveryChanges() }
            }
            .onChange(of: model.selection) { if let id = model.selection { proxy.scrollTo(id) } }
            .overlay {
              if let desktop, let catalog = desktop.outgoing?.catalog, desktop.query.isEmpty,
                snapshot.rows.isEmpty, notices.isEmpty, !model.actionFailed,
                desktop.destination.isInbox,
                !model.readOnly
              {
                VStack(spacing: 7) {
                  Image(systemName: "tray.2").font(.system(size: 26)).padding(.bottom, 11)
                  .accessibilityHidden(true)
                  Text(catalog.text("inbox.empty")).font(.system(size: 15, weight: .semibold))
                  let scope =
                    connection == nil
                    ? catalog.text("inbox.allInboxes") : current.address
                  Text(catalog.text("inbox.emptyDetail", values: ["scope": scope]))
                  .multilineTextAlignment(.center).padding(.horizontal, MailSpacing.l)
                }.foregroundStyle(colors.secondary).padding(.top, 35)
              }
            }
          #endif
        }
        .refreshable { await refresh() }
        #if os(iOS)
          .safeAreaInset(edge: .bottom) {
            // The window draws the toast above its search bar, which a docked Draft hides on iPad.
            if let mobile, !mobile.compact, let composer = mobile.composer,
              composer.placement(compact: false) != .card
            {
              ChangeToast(model: model, catalog: catalog, mobile: mobile)
            }
          }
        #endif
      }
      .overlay {
        // The iPhone frames center it on the screen, whatever stands above the list.
        if compact {
          searchState(search).frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container)
        }
      }
      .foregroundStyle(colors.primary)
      .background(colors.content.ignoresSafeArea())
      .toolbar {
        #if os(macOS)
          ToolbarItem(placement: .navigation) {
            Text(listTitle)
              .font(text.title3Emphasized).lineLimit(1)
              .padding(.leading, 9).padding(.top, 10)
          }
          .sharedBackgroundVisibility(.hidden)
        #else
          // The Mac frames have no Refresh button: View ▸ Refresh (⌘R) refreshes.
          ToolbarItem {
            Button(catalog.text("native.refresh"), systemImage: "arrow.clockwise") {
              Task { await refresh() }
            }
          }
        #endif
      }
    } else if model.unavailable {
      ContentUnavailableView {
        Label(catalog.text("native.inboxUnavailable"), systemImage: "lock")
      } actions: {
        Button(catalog.text("common.retry")) { attempt += 1 }
      }
    } else {
      ProgressView()
    }
  }

  /// Nil without a query.
  private var searchStatus: SearchStatus? {
    guard model.isSearch, let snapshot = model.displayed else { return nil }
    return SearchStatus(
      snapshot, asking: model.asking, connections: connections, catalog: catalog)
  }

  private var shownQuery: String {
    model.loadedQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  #if os(macOS)
    private var searchAlignment: Alignment { .center }
  #else
    private var searchAlignment: Alignment { .top }
  #endif

  /// What stands in for the list while nothing is in it.
  private func searchState(_ search: SearchStatus?) -> some View {
    ZStack { if let search { emptyState(search) } }
      .animation(.easeOut(duration: 0.15), value: search?.searching)
  }

  @ViewBuilder private func emptyState(_ search: SearchStatus) -> some View {
    if search.noResults && !model.actionFailed {
      #if os(macOS)
        // A folder's saved mail was searched, not its whole mailbox's.
        let scope =
          desktop.map { $0.destination.isInbox ? search.scope : $0.title } ?? search.scope
      #else
        let scope = search.scope
      #endif
      NoResults(
        detail: compact
          ? catalog.text("search.empty", values: ["query": shownQuery])
          : catalog.text("search.noResultsDetail", values: ["scope": scope, "query": shownQuery]),
        catalog: catalog, colors: colors, compact: compact
      )
      #if os(iOS)
        .padding(.top, compact ? 0 : 136)
      #endif
      .allowsHitTesting(false)
    }
    #if os(iOS)
      if search.searching && !search.hasRows {
        SearchProgress(status: search, catalog: catalog, colors: colors, compact: compact)
          .padding(.top, compact ? 0 : 24).allowsHitTesting(false)
      }
    #endif
  }

  private func resultText(_ text: String, match ink: Color? = nil) -> Text {
    #if os(iOS)
      if let mobile, mobile.searching {
        var result = AttributedString(text)
        for word in mobile.query.split(whereSeparator: \.isWhitespace) {
          var start = text.startIndex
          while let match = text.range(
            of: word, options: [.caseInsensitive, .diacriticInsensitive],
            range: start..<text.endIndex), !match.isEmpty, let span = Range(match, in: result)
          {
            if let ink { result[span].swiftUI.foregroundColor = ink }
            // The iPhone frame marks a preview match by color alone.
            if ink == nil || !compact {
              result[span].inlinePresentationIntent = .stronglyEmphasized
            }
            start = match.upperBound
          }
        }
        return Text(result)
      }
    #endif
    return Text(text)
  }

  private func messageRow(_ row: MailboxProjection.Row, separator: Bool) -> some View {
    let message = row.message
    var strongSender = model.loadedQuery == "" && (message.unread || compact)
    let selected = !compact && model.selection == row.id
    let dot: CGFloat = compact ? 9 : 8 * scale
    #if os(iOS)
      let dense = listSettings?.choice == .density(.compact)
      let previewLines = type.isAccessibilitySize && !dense ? 2 : 1
      let rowHeight: CGFloat = dense ? 60 : (scale > 1 && !selected && separator ? 69 : 68)
    #else
      let dense = false
      let previewLines = listSettings?.previewLines ?? 1
      let rowHeight: CGFloat = previewLines == 0 ? 51 : 68
    #endif
    var label = catalog.rowLabel(message)
    #if os(iOS)
      if mobile?.searching == true && UIDevice.current.userInterfaceIdiom == .phone {
        strongSender = true
      }
      let stamp = mobile == nil ? nil : message.received.map { catalog.rowDate($0, now: today) }
      let time = stamp?.visible ?? message.time
      if let stamp { label = catalog.rowLabel(label, adding: stamp.spoken) }
      let mailbox = mobile?.mailboxLabel(for: row.id)
      if let mailbox { label = catalog.rowLabel(label, adding: mailbox) }
      let pinned = mobile?.pins.state(row) == true
      if pinned {
        label = catalog.text("inbox.rowLabel_pinned", values: ["row": label])
      }
      if let mobile, mobile.searching, let saved = row.savedBody {
        label = catalog.rowLabel(
          label, adding: catalog.text(saved ? "search.saved" : "search.download"))
      }
    #else
      strongSender = message.unread
      let time = message.listTime(catalog)
      let pinned = desktop?.isPinned(row) == true
      if message.attachment == true {
        label = catalog.rowLabel(label, adding: catalog.text("inbox.attachment"))
      }
      if pinned {
        label = catalog.text("inbox.rowLabel_pinned", values: ["row": label])
      }
    #endif
    return Button {
      model.select(row.id)
    } label: {
      HStack(alignment: .top, spacing: compact ? 7 : 6) {
        Circle().fill(selected ? colors.accentOnFill : colors.unread)
          .frame(width: dot, height: dot)
          .padding(.top, compact ? 7 : 4 * scale).opacity(message.unread ? 1 : 0)
        VStack(alignment: .leading, spacing: scale > 1 ? 2 * scale : compact ? 2 : 1) {
          HStack {
            resultText(message.sender)
              .font(text.body)
              .fontWeight(strongSender ? .semibold : .regular)
            Spacer()
            HStack(spacing: 5) {
              #if os(macOS)
                // The frames draw the Pin in the warning colour and the paperclip beside the time.
                if pinned {
                  Image(systemName: "pin.fill").font(.system(size: 8))
                    .foregroundStyle(selected ? colors.accentOnFill : colors.warning)
                    .accessibilityHidden(true)
                }
                if message.attachment == true {
                  Image(systemName: "paperclip").font(.system(size: 9))
                    .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
                    .accessibilityHidden(true)
                }
              #endif
              Text(time).font(text.subheadline)
                .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
            }
            #if os(iOS)
              .layoutPriority(1)
            #endif
          }
          .frame(minHeight: compact ? 22 : nil)
          resultText(message.subject).frame(minHeight: compact ? 20 : nil)
            .lineLimit(dense || type.isAccessibilitySize ? nil : 1)
          let preview = resultText(
            message.preview, match: selected ? colors.accentOnFill : colors.primary
          )
          .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
          .frame(minHeight: compact ? 20 : nil)
          .lineLimit(previewLines)
          #if os(iOS)
            if mailbox != nil || pinned {
              let layout =
                type.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
              layout {
                preview.frame(maxWidth: .infinity, alignment: .leading)
                if pinned { Image(systemName: "pin.fill").accessibilityHidden(true).font(.caption) }
                if let mailbox {
                  Text(mailbox).font(.footnote).foregroundStyle(
                    selected ? colors.accentOnFill : colors.secondary
                  )
                  .truncationMode(.middle).layoutPriority(1)
                }
              }
            } else {
              preview
            }
          #else
            if previewLines > 0 { preview }
          #endif
        }
        .font(compact ? .subheadline : text.body)
        .lineLimit(type.isAccessibilitySize ? nil : 1)
      }
      .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
      .fontWeight(.regular)
      .padding(.leading, compact ? 2 : MailSpacing.s * scale)
      .padding(.trailing, compact ? 0 : MailSpacing.m * scale)
      .padding(
        .vertical, compact ? (dense ? MailSpacing.s : MailSpacing.m) : (dense ? 4 : 7) * scale
      )
      .frame(minHeight: compact ? (dense ? 82 : 97) : rowHeight * scale)
      .background(
        selected ? colors.accent : .clear,
        in: RoundedRectangle(cornerRadius: MailRadius.row * scale)
      )
      .overlay(alignment: .bottom) {
        if separator && !selected { colors.rule.frame(height: 1) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected ? .isSelected : [])
    #if os(iOS)
      .contextMenu {
        Button(catalog.text("attachment.open"), systemImage: "envelope.open") {
          model.select(row.id)
        }
        if let mobile, let pinned = mobile.pins.state(row) {
          Button(
            mobile.catalog.text(pinned ? "contextMenu.unpin" : "contextMenu.pin"),
            systemImage: pinned ? "pin.slash" : "pin"
          ) { mobile.setPin(row, pinned: !pinned) }
        }
        if !model.readOnly {
          if model.canMarkRead(row) {
            Button(
              catalog.text(message.unread ? "message.markRead" : "message.markUnread"),
              systemImage: "envelope"
            ) {
              model.change(.toggleRead, row.id)
            }
          }
          if model.snapshot?.canTrash(row) == true {
            Button(catalog.text("native.delete"), systemImage: "trash", role: .destructive) {
              model.change(.trash, row.id)
            }
          }
          if model.snapshot?.canArchive(row) == true {
            Button(catalog.text("native.archive"), systemImage: "archivebox") {
              model.change(.archive, row.id)
            }
          }
        }
      }
      .accessibilityAction(named: catalog.text("commands.openPalette")) { mobile?.palette = true }
      .accessibilityActions {
        if let mobile, mobile.composer == nil, model.canSpam(row) {
          Button(mobile.catalog.text("contextMenu.spam")) { model.change(.spam, row.id) }
        }
      }
    #endif
  }
}
