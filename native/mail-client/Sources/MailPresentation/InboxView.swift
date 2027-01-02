import MailDomain
import MailEngine
import SwiftUI

extension InboxMessage {
  var received: Date? {
    (try? Date(receivedAt, strategy: .iso8601))
      ?? (try? Date(receivedAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
  }
  /// When a message came, in the reader. The iPhone reader names only the time of a message from
  /// today, the weekday of one from the last week and the date of an older one.
  func readerTime(_ catalog: InterfaceCatalog, short: Bool = false) -> String {
    guard let received else { return "" }
    let locale = catalog.locale
    let calendar = catalog.override == nil ? Calendar.current : locale.calendar
    let style = Date.FormatStyle(locale: locale, calendar: calendar)
    let clock = catalog.clock(received)
    if calendar.isDateInToday(received) {
      return short ? clock : catalog.text("message.today", values: ["time": clock])
    }
    if !short, calendar.isDateInYesterday(received) {
      return catalog.text("message.yesterday", values: ["time": clock])
    }
    let today = calendar.startOfDay(for: .now)
    if short, let week = calendar.date(byAdding: .day, value: -6, to: today), received >= week {
      return received.formatted(style.weekday(.abbreviated))
    }
    var date = style.month(.abbreviated).day()
    if !calendar.isDate(received, equalTo: .now, toGranularity: .year) { date = date.year() }
    if short { return received.formatted(date) }
    return catalog.text(
      "message.dated",
      values: ["date": received.formatted(date.weekday(.abbreviated)), "time": clock])
  }

  #if os(macOS)
    func listTime(_ catalog: InterfaceCatalog) -> String {
      guard let received else { return "" }
      if Calendar.current.isDateInToday(received) { return catalog.clock(received) }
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
  var spoken: String?
  let colors: MailColors
  let compact: Bool
  let scale: CGFloat

  var body: some View {
    let text = scale == 1 ? MailType.standard : .ipadList
    HStack(spacing: 10) {
      colors.rule.frame(height: 1)
      Text(title).fixedSize().accessibilityAddTraits(.isHeader)
        .accessibilityLabel(spoken ?? title)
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
  /// The hour and minute, without the leading zero that some regions write.
  public func clock(_ date: Date, zone: TimeZone = .current) -> String {
    let calendar = override == nil ? Calendar.current : locale.calendar
    return clock(date, on: Date.FormatStyle(calendar: calendar, timeZone: zone))
  }

  /// A day with its time, joined as the region writes them, around the same hour as `clock`.
  public func clock(_ date: Date, on day: Date.FormatStyle) -> String {
    var text = date.formatted(day.locale(locale).hour().minute().attributedStyle)
    let zero = 0.formatted(.number.locale(locale))
    // A region that writes 0:05 keeps the only digit of its hour.
    if let hour = text.runs[\.dateField].first(where: { $0.0 == .hour })?.1,
      text.characters[hour].count > 1, text.characters[hour].starts(with: zero)
    {
      text.characters.remove(at: hour.lowerBound)
    }
    return String(text.characters)
  }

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
    let spoken = clock(date, on: style.weekday(.wide).year().month(.wide).day())
    switch localDay(now) - localDay(date) {
    case ...0: return (clock(date, zone: zone), spoken)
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
      if model.offersUndo {
        HStack(spacing: 26) {
          ChangeLabel(change: model.lastChange, catalog: catalog)
            .labelReservedIconWidth(22).labelIconToTitleSpacing(10).font(.subheadline)
            .foregroundStyle(colors.primary)
          // The action is accent/ink in Light and text/primary in Dark (DESIGN.md › Toast).
          let blocked = mobile?.palette == true || mobile?.composer != nil
          Button(catalog.text("native.undo")) { model.restore() }.keyboardShortcut("z")
            .disabled(blocked || !model.canUndo)
            .foregroundStyle(scheme == .light ? colors.ink : colors.primary)
            // The explicit colour would hide the system's disabled dimming.
            // Not while an edited search opens, which would flicker at every letter.
            .opacity(blocked ? 0.4 : 1)
        }
        .fontWeight(.semibold).padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.xl)
        .frame(minHeight: 48).glassEffect().padding(.bottom, MailSpacing.m)
      }
    }
  }
#endif

/// iPhone and iPad show no toast for a change without Undo: Move to Inbox from Trash, whose reader
/// closes with VoiceOver's focus, the star, which nothing on screen shows, and a move of mail that
/// has left the Inbox.
@MainActor func announceChange(_ change: String, _ catalog: InterfaceCatalog) {
  announce(catalog.text("inbox.changed." + change))
}

@MainActor public func announce(_ message: String) {
  var text = AttributedString(message)
  text.accessibilitySpeechAnnouncementPriority = .high
  AccessibilityNotification.Announcement(text).post()
}

/// Names a star change that its provider refused, over the reader or whatever else is open. The next
/// refusal follows once the person has read this one.
struct StarRefusal: ViewModifier {
  let notices: InboxModel.Notices
  let connections: [InboxConnection]
  let catalog: InterfaceCatalog
  var active = true
  @State private var shown: UUID?

  func body(content: Content) -> some View {
    // A reply can still arrive for a mailbox that was removed meanwhile. Its mail stays unnamed.
    let waiting =
      active
      ? notices.refusedStars.filter { star in connections.contains { $0.id == star.scope } } : []
    let current = waiting.first { $0.id == shown }
    content
      .alert(
        current.map(text) ?? "",
        isPresented: Binding(
          get: { current != nil },
          set: { if !$0 { notices.refusedStars.removeAll { $0.id == shown } } })
      ) {
        Button(catalog.text("common.ok")) {}
      }
      .onChange(of: current == nil ? waiting.first?.id : nil, initial: true) { _, next in
        if let next { shown = next }
      }
  }

  private func text(_ refused: InboxModel.Notices.RefusedStar) -> String {
    let connection = connections.first { $0.id == refused.scope }
    let subject = refused.message.subject
    return catalog.text(
      refused.starred ? "gmailActions.rejected_star" : "gmailActions.rejected_unstar",
      values: [
        "provider": connection?.providerName(catalog) ?? "",
        "subject": subject.isEmpty ? catalog.text("notifications.noSubject") : subject,
      ])
  }
}

/// What the toast says the last change did.
struct ChangeLabel: View {
  let change: SearchCoordinator.Action
  var selection: (count: Int, unread: Bool)?
  let catalog: InterfaceCatalog

  /// What a change of several messages did.
  static func text(
    _ change: SearchCoordinator.Action, _ selection: (count: Int, unread: Bool),
    _ catalog: InterfaceCatalog
  ) -> String {
    let done =
      switch change {
      case .archive: "archive"
      case .trash: "trash"
      default: selection.unread ? "read" : "unread"
      }
    return catalog.text("selection.changed_" + done, count: selection.count)
  }

  var body: some View {
    if let selection {
      let symbol =
        switch change {
        case .archive: "archivebox"
        case .trash: "trash"
        default: "envelope"
        }
      Label(Self.text(change, selection, catalog), systemImage: symbol)
    } else {
      one
    }
  }

  @ViewBuilder private var one: some View {
    switch change {
    case .archive: Label(catalog.text("inbox.changed.archive"), systemImage: "archivebox")
    case .trash: Label(catalog.text("inbox.changed.trash"), systemImage: "trash")
    case .spam: Label(catalog.text("inbox.changed.spam"), systemImage: "xmark.bin")
    case .restore:
      Label(catalog.text("inbox.changed.restore"), systemImage: "tray.and.arrow.down")
    case .move: Label(catalog.text("inbox.changed.move"), systemImage: "folder")
    case .toggleRead: Label(catalog.text("inbox.changed.toggleRead"), systemImage: "envelope")
    case .star(true): Label(catalog.text("inbox.changed.star"), systemImage: "star")
    case .star(false): Label(catalog.text("inbox.changed.unstar"), systemImage: "star.slash")
    }
  }
}

public struct InboxConnection: Identifiable {
  public let address: String
  let providerLabel: String?
  let previousAliases: [String]
  let imapHost, smtpHost: String?
  public let workers: [MailboxWorker]
  let readOnly: Bool
  let canSend: Bool
  let assistance: AssistanceSettings?
  let readOnOpen: ReadOnOpen?
  let reconnect: () async -> Void

  public init(
    address: String, worker: MailboxWorker, canSend: Bool = true,
    providerLabel: String? = nil, previousAliases: [String] = [], imapHost: String? = nil,
    smtpHost: String? = nil,
    assistance: AssistanceSettings? = nil, readOnOpen: ReadOnOpen? = nil,
    reconnect: @escaping () async -> Void
  ) {
    self.address = address
    self.providerLabel = providerLabel
    self.previousAliases = previousAliases
    self.imapHost = imapHost
    self.smtpHost = smtpHost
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
    imapHost = nil
    smtpHost = nil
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

  /// The catalog key of a mailbox's provider. IMAP at an Apple address is iCloud Mail.
  public static func providerKey(_ provider: String, address: String) -> String {
    isICloud(provider, address: address) ? "imap.providers.icloud" : "mailProviders." + provider
  }

  private static func isICloud(_ provider: String, address: String) -> Bool {
    let domain = address.split(separator: "@").last?.lowercased() ?? ""
    return provider == "imap" && ["icloud.com", "me.com", "mac.com"].contains(domain)
  }

  var isICloud: Bool {
    workers.first.map { Self.isICloud($0.provider, address: address) } ?? false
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

#if os(iOS)
  /// A pushed page's closure does not redraw when a model it read changes. A view of its own does.
  private struct PushedPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
  }
#endif

extension EnvironmentValues {
  /// False while a Mac or iPad window builds its list and reader, so the sidebar waits for the
  /// next pass.
  @Entry public var showsSidebar = true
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
    @Environment(\.controlActiveState) private var active
    @State private var bottomInset: CGFloat = 0
  #endif
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.showsSidebar) private var showsSidebar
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
  #if os(iOS)
    private var pinFont: Font { .caption2 }
    private var pinScale: Image.Scale { compact ? .medium : .small }
    private var clipFont: Font { compact ? .footnote : .caption2 }
    /// At the largest text sizes the iPad frames draw this line one style smaller.
    private var emptyFont: Font {
      compact ? .title3 : type.isAccessibilitySize ? .callout : .body
    }
  #else
    private let pinFont = Font.system(size: 8)
    private let pinScale = Image.Scale.medium
    private let clipFont = Font.system(size: 9)
  #endif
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
        #if os(iOS)
          if let mobile {
            stack(mobile)
              // A window can also grow from here straight to three columns.
              .onAppear { visibility = .all }
          }
        #endif
      } else {
        #if os(iOS)
          if let mobile, mobile.showsCalendar, let page = mobile.calendar {
            calendar(page, in: mobile)
          } else {
            GeometryReader { bounds in
              if bounds.size.width < threeColumnWidth || type.isAccessibilitySize {
                // A three-column split overlays the reader in portrait. Keep both mail panes visible.
                let listWidth = min(391, bounds.size.width * 0.47)
                HStack(spacing: 0) {
                  NavigationStack {
                    ZStack {
                      if let mobile, mobile.showsMailboxes {
                        MobileSidebar(scene: mobile) {
                          withAnimation { mobile.showsMailboxes = false }
                        }
                        .sidebarPanel(scale: scale)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                        .zIndex(1)
                      } else {
                        list(narrow: true)
                      }
                    }
                    .animation(
                      .search(opening: mobile?.searching == true), value: mobile?.searching
                    )
                    .toolbarVisibility(.hidden, for: .navigationBar)
                  }
                  .frame(width: listWidth)
                  // The search bar keeps clear of Mailboxes, as beside three columns.
                  .onChange(of: mobile?.showsMailboxes == true ? listWidth + 1 : 0, initial: true) {
                    let width = $1
                    // Opening Search closes Mailboxes, and the field grows on one curve.
                    withAnimation(mobile?.searching == true ? .search(opening: true) : .default) {
                      mobile?.sidebarWidth = width
                    }
                  }
                  colors.rule.frame(width: 1).ignoresSafeArea(edges: .bottom)
                  NavigationStack { detail(narrow: true) }
                    .onGeometryChange(for: CGFloat.self) {
                      $0.size.width
                    } action: {
                      mobile?.readerWidth = $0
                    }
                }
                .background(colors.content.ignoresSafeArea())
                // Not on disappearance: a replaced window disappears after its successor is measured.
                .onAppear {
                  // Each rotation starts with the list beside the reader.
                  mobile?.showsMailboxes = false
                  // The columns return with a rotation. The system can otherwise leave only the reader.
                  visibility = .all
                }
              } else {
                columns.onAppear { mobile?.showsMailboxes = false }
              }
            }
          }
        #else
          columns
        #endif
      }
    }
    .tint(colors.primary)
    .task(id: listSettings.map(ObjectIdentifier.init)) { await listSettings?.load() }
    .onReceive(NotificationCenter.default.publisher(for: PreferenceStore.inboxChanged)) { _ in
      Task {
        #if os(iOS)
          await mobile?.readHidden()
        #endif
        if await model.listsOtherMailboxes() { attempt += 1 }
      }
    }
    #if os(iOS)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
      ) { _ in
        today = .now
      }
      .task(id: Observation(listing: mobile?.listing, attempt: attempt)) {
        await mobile?.observe()
      }
    #else
      .task(id: [ObjectIdentifier(model), attempt] as [AnyHashable]) { await desktop?.observe() }
      // Drafts and the Outbox replace the reader, so its summary goes.
      .onChange(of: desktop?.outgoing?.folder != nil) {
        if desktop?.outgoing?.folder != nil { model.dismissAssistance() }
      }
    #endif
  }

  #if os(iOS)
    private struct Observation: Equatable {
      let listing: MobileScene.Listing?
      let attempt: Int
    }

    /// Each page is a value in the scene's path. When four `navigationDestination(isPresented:)`
    /// pushed them, SwiftUI asked for them again and again in the launch's first frame, for seconds
    /// on a busy CPU (#4724).
    private func stack(_ mobile: MobileScene) -> some View {
      NavigationStack(path: Bindable(mobile).pages) {
        MobileMailboxes(scene: mobile)
          .navigationDestination(for: MobileScene.Page.self) { page in
            PushedPage {
              switch page {
              case .list: list(mobile)
              case .calendar:
                if let page = mobile.calendar {
                  MobileCalendar(page: page, end: mobile.listEnd).calendarPage(page)
                }
              case .reader: detail()
              case .settings: settings()
              }
            }
          }
      }
    }

    /// The calendar needs the room of the list and the reader, so Mailboxes covers it where both
    /// do not fit.
    private func calendar(_ page: CalendarPage, in mobile: MobileScene) -> some View {
      NavigationSplitView(columnVisibility: $visibility) {
        VStack(spacing: 0) {
          if showsSidebar {
            MobileSidebar(scene: mobile) { withAnimation { visibility = .detailOnly } }
          }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .sidebarPanel(scale: scale)
        .navigationSplitViewColumnWidth(236 * scale + 16)
      } detail: {
        PadCalendar(
          page: page,
          showSidebar: visibility == .detailOnly ? { withAnimation { visibility = .all } } : nil
        )
        .calendarPage(page).onAppear { page.isList = false }
      }
      .navigationSplitViewStyle(.balanced)
      .onAppear { visibility = .all }
      .onDisappear { visibility = .all }
    }

    private func list(_ mobile: MobileScene) -> some View {
      list()
        .navigationTitle(title)
        .toolbarVisibility(
          mobile.searching && UIDevice.current.userInterfaceIdiom == .phone
            ? .hidden : .automatic,
          for: .navigationBar
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .principal) {
            if UIDevice.current.userInterfaceIdiom == .pad {
              CommandInput(scene: mobile)
            } else {
              VStack(spacing: 0) {
                Text(title).font(.headline).lineHeight(.multiple(factor: 22 / 17))
                  .foregroundStyle(colors.primary)
                Text(subtitle).font(.caption).lineHeight(.multiple(factor: 16 / 12))
                  .foregroundStyle(colors.secondary)
              }
              .lineLimit(type.isAccessibilitySize ? nil : 1).frame(maxWidth: .infinity)
              .accessibilityElement(children: .combine)
              .commandHeader(mobile)
            }
          }
        }
    }

    /// The iPhone frames call All Inboxes "Inbox" over a subtitle that names it.
    private var title: String {
      if mobile?.shownOutbox != nil { return catalog.text("outbox.heading") }
      guard let mobile, !(compact && mobile.allInboxes) else { return catalog.text("inbox.title") }
      return mobile.title
    }
  #endif

  private var columns: some View {
    NavigationSplitView(columnVisibility: $visibility) {
      VStack(alignment: .leading, spacing: 0) {
        #if os(macOS)
          if showsSidebar {
            desktop?.sidebar(colors: colors)
            desktop?.sidebarActions(colors: colors)
          }
        #else
          if let mobile, showsSidebar {
            MobileSidebar(scene: mobile) { withAnimation { visibility = .doubleColumn } }
          }
        #endif
      }
      .navigationTitle("")
      #if os(macOS)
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
          if let desktop, desktop.showsCalendar, let page = desktop.calendar {
            MacCalendarColumn(page: page)
          } else if let desktop, let outgoing = desktop.outgoing, outgoing.folder != nil {
            outgoing.list(in: desktop, colors: colors)
          } else if let desktop, desktop.noMailboxes {
            desktop.emptyInbox(colors: colors)
          } else {
            // Another mailbox's list and reader start afresh. The sidebar keeps its place and focus.
            Group {
              if let desktop { list().macSelectButton(desktop, colors: colors) } else { list() }
            }
            .id(ObjectIdentifier(model)).navigationSplitViewColumnWidth(340)
          }
        }
        .toolbar { if !sidebarShown { sidebarToggle } }
      #else
        list()
          .toolbarVisibility(mobile == nil ? .automatic : .hidden, for: .navigationBar)
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named("mail-window")).minX
          } action: {
            mobile?.sidebarWidth = max(0, $0)
          }
          // The split view ignores a width that other modifiers wrap.
          .navigationSplitViewColumnWidth(340 * scale)
      #endif
    } detail: {
      #if os(macOS)
        Group {
          if let desktop, desktop.showsCalendar, let page = desktop.calendar {
            MacCalendarDay(page: page).calendarPage(page)
          } else if let desktop, let outgoing = desktop.outgoing, outgoing.folder != nil {
            outgoing.detail(in: desktop, colors: colors)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(colors.content.ignoresSafeArea())
          } else {
            detail().id(ObjectIdentifier(model))
          }
        }
        // The end of a message scrolls clear of the window's Search bar and its fade.
        .safeAreaPadding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .anchorPreference(key: MacCommandAnchor.self, value: .bounds) { $0 }
      #else
        detail()
          .animation(
            .search(opening: mobile?.searching == true), value: mobile?.searching == true
          )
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
        // A replaced view must not undo the person's own choice.
        guard desktop?.wide != $0 else { return }
        desktop?.wide = $0
        visibility = $0 ? .all : .doubleColumn
      }
      .onChange(of: sidebarShown, initial: true) { desktop?.sidebarShown = sidebarShown }
      // On the Mac the split view keeps its bottom safe area from its columns.
      .onGeometryChange(for: CGFloat.self) {
        $0.safeAreaInsets.bottom
      } action: {
        bottomInset = $0
      }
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

  @ViewBuilder private func detail(narrow: Bool = false) -> some View {
    #if os(iOS)
      if let outbox = mobile?.shownOutbox, let entry = outbox.selectedEntry {
        MobileOutboxReader(model: outbox, entry: entry, narrow: narrow).id(entry.id)
      } else {
        message(narrow: narrow)
      }
    #else
      message(narrow: narrow)
    #endif
  }

  @ViewBuilder private func message(narrow: Bool) -> some View {
    if let message = model.selected?.message, let open = model.open {
      Reader(
        render: render, model: model, connections: connections, message: message, open: open,
        compact: compact, narrow: narrow, catalog: catalog
      )
      .id(model.selection)
      #if os(macOS)
        .environment(desktop)
      #endif
    } else {
      #if os(macOS)
        if let desktop, model.selecting != nil {
          MacSelectedMessages(inbox: desktop, model: model, colors: colors)
        } else {
          MacNoThread(colors: colors, catalog: catalog)
        }
      #else
        Text(catalog.text("message.empty")).font(emptyFont).foregroundStyle(colors.secondary)
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).midY
          } action: {
            mobile?.emptyReaderLine = $0
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          // The frames center it between the status bar and the screen's end or the keyboard.
          .padding(.top, compact ? 0 : 32)
          .ignoresSafeArea(.container, edges: compact ? [] : .vertical)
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
    let snoozed = catalog.text("snooze.count", count: model.snapshot?.rows.count ?? 0)
    let snoozesFailed = model.snapshot.map(snoozesFailed) == true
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
        // A mailbox that could not be searched may still have matches.
        return search.scope
      }
      if listsSnoozed {
        return snoozesFailed ? "" : catalog.text("snooze.status", values: ["snoozed": snoozed])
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
      if let mobile {
        if let outbox = mobile.shownOutbox { return outbox.summary }
        if listsSnoozed {
          if snoozesFailed { return compact ? mobile.profile(mobile.activeProfile).name : "" }
          return compact
            ? catalog.text(
              "inbox.subtitleLabel",
              values: ["scope": mobile.profile(mobile.activeProfile).name, "status": snoozed])
            : catalog.text("snooze.status", values: ["snoozed": snoozed])
        }
        let unread =
          model.unread > 0
          ? unread : catalog.text(compact ? "inbox.allRead" : "inbox.noUnread")
        // Beside the sidebar, the title alone names a view of every mailbox.
        if !compact && mobile.destination.scope == nil { return unread }
        return catalog.text(
          "inbox.subtitleLabel", values: ["scope": mobile.scopeName, "status": unread])
      }
    #endif
    return catalog.text(
      "inbox.subtitleLabel",
      values: ["scope": current.name(catalog), "status": unread])
  }

  /// An empty list then does not say that nothing is snoozed.
  private func snoozesFailed(_ snapshot: MailboxProjection) -> Bool {
    snapshot.rows.isEmpty && snapshot.coverage.contains { $0.snoozeFailure != nil }
  }

  /// Snoozed rows show when they return, in the order they arrived and without day headings.
  private var listsSnoozed: Bool {
    #if os(macOS)
      desktop?.destination == .snoozed
    #else
      mobile?.destination == .snoozed && mobile?.searchAll != true
    #endif
  }

  @ViewBuilder private func list(narrow: Bool = false) -> some View {
    #if os(iOS)
      if let mobile, !compact {
        // Keep the command anchor mounted while a search replaces the list subscription.
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 10) {
            // The hidden navigation bar would otherwise carry the system's button.
            if narrow || visibility == .doubleColumn || visibility == .detailOnly {
              Button {
                withAnimation {
                  if narrow { mobile.showsMailboxes = true } else { visibility = .all }
                }
              } label: {
                Label(mobile.catalog.text("native.showSidebar"), systemImage: "sidebar.leading")
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }
              .labelStyle(.iconOnly).buttonStyle(.plain).font(.body.weight(.light))
              .dynamicTypeSize(.large)
            }
            CommandInput(scene: mobile)
            Spacer(minLength: 0)
            Button(catalog.text("native.refresh"), systemImage: "arrow.clockwise") {
              Task { await refresh() }
            }
            .labelStyle(.iconOnly).topBarGlass().buttonStyle(.glass).dynamicTypeSize(.large)
            .touchTarget(width: 42, height: 35)
            // The Move picker's wider field covers it, and the open palette takes every tap.
            .opacity(mobile.movePicker ? 0 : 1)
          }
          .padding(.horizontal, 14 * scale).padding(.top, 14)
          listContents.frame(maxWidth: .infinity, maxHeight: .infinity)
            // The frames start Search 4pt higher in portrait than in landscape.
            .padding(.top, narrow && mobile.searching ? -4 : 0)
        }
        .background(colors.content.ignoresSafeArea())
      } else {
        listContents
      }
    #else
      listContents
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
          Image(systemName: "xmark").font(.caption2).foregroundStyle(colors.secondary)
            .frame(width: 44, height: 44).background(colors.quiet, in: Circle()).contentShape(
              Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(catalog.text("commands.dismissHint"))
        .frame(maxWidth: stacked ? .infinity : nil, alignment: .trailing)
      }
      .padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.s)
      .padding(.vertical, MailSpacing.m)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
      .padding(.bottom, MailSpacing.s)
    }
  #endif

  @ViewBuilder private var listContents: some View {
    #if os(iOS)
      if let mobile, let outbox = mobile.shownOutbox {
        MobileOutbox(model: outbox, compact: compact, end: mobile.listEnd)
      } else {
        messages
      }
    #else
      messages
    #endif
  }

  private var displayed: MailboxProjection? {
    #if os(iOS)
      // The recent searches do not wait for the list that they cover.
      model.displayed ?? (mobile?.startsSearch == true ? MailboxProjection() : nil)
    #else
      model.displayed
    #endif
  }

  @ViewBuilder private var messages: some View {
    if let snapshot = displayed {
      #if os(iOS)
        let rows = mobile?.listedRows(snapshot.rows, now: today) ?? snapshot.rows
        let searching = mobile?.searching == true
        let starting = mobile?.startsSearch == true
        let showHint =
          compact && !searching && mobile != nil && hint != "seen"
          && UIDevice.current.userInterfaceIdiom == .phone
        let showDays = !listsSnoozed && (!searching || UIDevice.current.userInterfaceIdiom == .pad)
        let search =
          searching && !starting && (model.snapshot == nil || mobile?.showsCurrentResults == true)
          ? searchStatus : nil
      #else
        let rows = snapshot.rows
        let searching = false
        let showHint = false
        let showDays = !listsSnoozed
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
              Text(title).font(text.title3Emphasized).frame(minHeight: 23).padding(.top, 7)
            #endif
            #if os(macOS)
              Group {
                if let desktop, let picked = desktop.picked {
                  MacSelectionStatus(inbox: desktop, picked: picked)
                } else {
                  Text(subtitle)
                }
              }
              .font(!notices.isEmpty && type > .large ? .body : text.subheadline)
              .foregroundStyle(colors.secondary)
            #else
              // A wide iPhone has this heading too, and its frames give no time.
              let updated =
                UIDevice.current.userInterfaceIdiom == .pad && !listsSnoozed
                ? mobile?.updatedAt : nil
              // The time counts up without a new snapshot.
              TimelineView(.everyMinute) { timeline in
                Text(
                  updated.map {
                    catalog.text(
                      "inbox.statusUpdated",
                      values: [
                        "status": subtitle, "updated": catalog.updated($0, now: timeline.date),
                      ])
                  } ?? subtitle
                )
                .font(text.subheadline).foregroundStyle(colors.secondary)
              }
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
          if model.showsSaving {
            Text(catalog.text("gmailActions.saving"))
              .font(compact ? .caption : text.subheadline).foregroundStyle(colors.secondary)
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
          if searching, let mobile, mobile.destination.scope != nil,
            mobile.profileMailboxes.count > 1
          {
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
        let emptyPage = !searching && rows.isEmpty ? snapshot.nextPage : nil
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              #if os(iOS)
                if showHint, let mobile { commandHint(mobile.catalog) }
                if compact, listsSnoozed, !searching, !rows.isEmpty, let mobile {
                  ClockLine(text: mobile.catalog.text("snooze.note"))
                    .font(.footnote).foregroundStyle(colors.secondary)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .padding(.horizontal, MailSpacing.m)
                    .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
                    .padding(.top, 7).padding(.bottom, 1)
                }
              #endif
              #if os(iOS)
                if searching, !starting, !rows.isEmpty, let mobile {
                  SearchHeading(
                    title: mobile.catalog.text("search.topResults"), colors: colors,
                    compact: compact
                  )
                  .accessibilityLabel(
                    mobile.catalog.text(
                      "search.topResultsLabel", count: rows.count + snapshot.online.count,
                      values: ["scope": mobile.searchScope]))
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
                      .padding(.leading, model.selecting == nil ? 0 : MailSpacing.xxl)
                    #else
                      .padding(.top, compact ? 0 : 5 * scale)
                    #endif
                }
                messageRow(row, separator: marks.separator).id(row.id)
              }
              if let search {
                ServerResults(
                  status: search, query: shownQuery, catalog: catalog, colors: colors,
                  compact: compact, scale: scale,
                  more: { Task { await model.searchMore() } },
                  retry: { Task { await model.searchAgain(connections) } }
                ) {
                  let below = snapshot.online.filter(\.belowServers)
                  ForEach(snapshot.online.filter { !$0.belowServers }) {
                    messageRow($0, separator: true, dated: true)
                  }
                  if !below.isEmpty {
                    let title = catalog.text("search.saved")
                    ResultsHeading(
                      title: title,
                      spoken: search.hasHeading
                        ? nil : search.summary.map { catalog.rowLabel(title, adding: $0) },
                      colors: colors, compact: compact, scale: scale, spaced: true)
                    ForEach(below) { messageRow($0, separator: true, dated: true) }
                  }
                }
              }
              if !searching, !rows.isEmpty, let page = snapshot.nextPage {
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
          // SwiftUI never runs the task at the end of a list without rows (#4906).
          .task(id: emptyPage) { if let emptyPage { await model.showOlder(emptyPage) } }
          .overlay(alignment: searchAlignment) { if !compact { searchState(search) } }
          #if os(iOS)
            // The frames' header fade reaches 12pt over the hint.
            .overlay(alignment: .top) {
              if showHint {
                LinearGradient(
                  colors: [colors.content.opacity(0.3), colors.content.opacity(0)],
                  startPoint: .top, endPoint: .bottom
                ).frame(height: 12).allowsHitTesting(false)
              }
            }
            .contentMargins(.bottom, mobile?.listEnd ?? 0, for: .scrollContent)
            // A list that the compact reader covers does not scroll, so it waits for Back. A wide
            // iPhone's list is new and scrolls at once. The center keeps the row clear of the
            // floating bar.
            .onChange(
              of: compact && model.selection != nil ? nil : model.stepped.first, initial: true
            ) {
              if let id = model.takeStep(in: rows + snapshot.online) {
                proxy.scrollTo(id, anchor: .center)
              }
            }
            // Closing the reader leaves a wide list where it is.
            .onChange(of: model.selection == nil) { _, closed in
              if closed && !compact { model.stepped = [] }
            }
          #endif
          #if os(macOS)
            .onChange(of: notices, initial: true) {
              if active == .key { desktop?.announceRecoveryChanges() }
            }
            .onChange(of: model.failure) { last, failure in
              if failure.isNew(since: last), active == .key {
                announce(catalog.text("inbox.updateFailed"))
              }
            }
            .onChange(of: model.selection) { if let id = model.selection { proxy.scrollTo(id) } }
            .onChange(of: model.selecting?.last) { _, last in
              if let last { proxy.scrollTo(last) }
            }
            .overlay {
              if let desktop, let catalog = desktop.outgoing?.catalog, desktop.query.isEmpty,
                snapshot.rows.isEmpty, notices.isEmpty, !model.actionFailed,
                desktop.destination.isInbox,
                !model.readOnly
              {
                let scope =
                  connection == nil
                  ? catalog.text("inbox.allInboxes") : current.address
                emptyList("tray.2", catalog.text("inbox.emptyDetail", values: ["scope": scope]))
              }
            }
          #endif
          .overlay {
            if listsSnoozed, !searching, !model.isSearch, snapshot.rows.isEmpty {
              if snoozesFailed(snapshot) {
                emptyList(
                  "clock", catalog.text("snooze.listFailed"), title: catalog.text("snooze.snoozed"))
              } else {
                emptyList("clock", catalog.text("snooze.emptyDetail"))
              }
            }
          }
        }
        .refreshable { await refresh() }
        #if os(iOS)
          // Only the opacity animates, so the list does not slide under the scope control. Typing
          // changes it at once.
          .animation(starting || !searching ? .search(opening: searching) : nil) {
            $0.opacity(starting ? 0 : 1)
          }
          .allowsHitTesting(!starting).accessibilityHidden(starting)
          .overlay {
            ZStack {
              if starting, let mobile {
                SearchStart(scene: mobile, compact: compact, colors: colors)
                .transition(.opacity)
              }
            }
            .animation(.search(opening: searching), value: searching)
          }
          // Another mailbox's list starts at its top.
          .id(ObjectIdentifier(model))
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
              .font(text.title3Emphasized).macListTitle(desktop)
              .padding(.leading, 9).padding(.top, 10)
          }
          .sharedBackgroundVisibility(.hidden)
        #else
          // The Mac frames have no Refresh button: View ▸ Refresh (⌘R) refreshes.
          ToolbarItem {
            Button(catalog.text("native.refresh"), systemImage: "arrow.clockwise") {
              Task { await refresh() }
            }
            .topBarGlass()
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

  private func emptyList(_ symbol: String, _ detail: String, title: String? = nil) -> some View {
    let title = title ?? catalog.text("inbox.empty")
    #if os(macOS)
      return VStack(spacing: 7) {
        Image(systemName: symbol).font(.system(size: 26)).padding(.bottom, 11)
          .accessibilityHidden(true)
        Text(title).font(.system(size: 15, weight: .semibold))
        Text(detail).multilineTextAlignment(.center).padding(.horizontal, MailSpacing.l)
      }.foregroundStyle(colors.secondary).padding(.top, 35)
    #else
      return ContentUnavailableView(title, systemImage: symbol, description: Text(detail))
    #endif
  }

  /// Nil without a query.
  private var searchStatus: SearchStatus? {
    guard model.isSearch, let snapshot = model.displayed else { return nil }
    // A folder or a Unified Mailbox is searched, not its whole mailbox.
    #if os(macOS)
      let view = desktop.flatMap { $0.destination.isInbox ? nil : $0.title }
    #else
      let view = mobile.flatMap { $0.searchAll || $0.destination.isInbox ? nil : $0.title }
    #endif
    return SearchStatus(
      snapshot, asking: model.asking, in: view, connections: connections, catalog: catalog)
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
      SearchMessage(
        title: catalog.text("search.noResults"),
        detail: compact
          ? catalog.text("search.empty", values: ["query": shownQuery])
          : catalog.text(
            "search.noResultsDetail", values: ["scope": search.scope, "query": shownQuery]),
        colors: colors, compact: compact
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

  /// A `dated` row has no heading with its day above it.
  private func messageRow(
    _ row: MailboxProjection.Row, separator: Bool, dated: Bool = false
  ) -> some View {
    let message = row.message
    var strongSender = model.loadedQuery == "" && (message.unread || compact)
    let selected = !compact && model.selection == row.id
    let chosen = model.selecting.map { $0.chosen.contains(row.id) }
    let dot: CGFloat = compact ? 9 : 8 * scale
    #if os(iOS)
      let dense = listSettings?.choice == .density(.compact)
      let previewLines = type.isAccessibilitySize && !dense ? 2 : 1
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
      let returns = listsSnoozed ? row.snooze : nil
      let time =
        returns.map { catalog.snoozeStamp($0, compact: compact, now: today) } ?? stamp?.visible
        ?? message.received.map { catalog.clock($0) } ?? ""
      if let stamp { label = catalog.rowLabel(label, adding: stamp.spoken) }
      let mailbox = mobile?.rowMailbox(for: row.id)
      if let mailbox {
        label = catalog.rowLabel(
          label, adding: catalog.text("inbox.inMailbox", values: ["mailbox": mailbox]))
      }
      // The line that names the mailbox makes its row taller.
      let compactHeight: CGFloat = (dense ? 82 : 97) + (mailbox == nil ? 0 : 22)
      let rowHeight: CGFloat =
        (dense ? 60 : (scale > 1 && !selected && separator ? 69 : 68))
        + (mailbox == nil ? 0 : 15.5)
      let lineSpacing: CGFloat = compact ? 2 : (mailbox == nil ? 2 : 1) * scale
      // iPhone's frame leaves more room between the separator and the row below it.
      let separatorInset: CGFloat = compact && mailbox != nil ? 2.5 : 0
      let pinned = mobile?.pins.state(row) == true
    #else
      strongSender = message.unread
      // Saved rows show the weekday below a heading with their date.
      let stamp = dated ? message.received.map { catalog.rowDate($0, now: .now) } : nil
      let returns = listsSnoozed ? row.snooze : nil
      let time =
        returns.map { catalog.snoozeStamp($0) } ?? stamp?.visible ?? message.listTime(catalog)
      if let stamp { label = catalog.rowLabel(label, adding: stamp.spoken) }
      let pinned = desktop?.isPinned(row) == true
      let compactHeight: CGFloat = 0
      let lineSpacing: CGFloat = 1
      let separatorInset: CGFloat = 0
    #endif
    if let returns { label = catalog.rowLabel(label, adding: catalog.snoozedUntil(returns)) }
    if message.attachment == true {
      label = catalog.rowLabel(label, adding: catalog.text("inbox.attachment"))
    }
    if pinned {
      label = catalog.text("inbox.rowLabel_pinned", values: ["row": label])
    }
    if model.isSearch, let saved = row.savedBody {
      label = catalog.rowLabel(
        label, adding: catalog.text(saved ? "search.saved" : "search.download"))
    }
    return Button {
      #if os(macOS)
        if chosen != nil {
          return model.toggle(
            row.id, extending: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        }
      #endif
      model.select(row.id)
    } label: {
      HStack(alignment: .top, spacing: compact ? 7 : 6) {
        Circle().fill(selected ? colors.accentOnFill : colors.unread)
          .frame(width: dot, height: dot)
          .padding(.top, compact ? 7 : 4 * scale).opacity(message.unread ? 1 : 0)
        VStack(alignment: .leading, spacing: lineSpacing) {
          HStack {
            resultText(message.sender)
              .font(text.body)
              .fontWeight(strongSender ? .semibold : .regular)
            Spacer()
            HStack(spacing: 5) {
              // The frames draw the Pin in the warning colour and the paperclip beside the time.
              if pinned {
                Image(systemName: "pin.fill").font(pinFont).imageScale(pinScale)
                  .foregroundStyle(selected ? colors.accentOnFill : colors.warning)
                  .accessibilityHidden(true)
              }
              if message.attachment == true {
                Image(systemName: "paperclip").font(clipFont)
                  .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
                  .accessibilityHidden(true)
              }
              if compact, returns != nil {
                Image(systemName: "clock").font(.caption).foregroundStyle(colors.secondary)
                  .accessibilityHidden(true)
              }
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
            row.preview, match: selected ? colors.accentOnFill : colors.primary
          )
          .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
          .frame(minHeight: compact ? 20 : nil)
          .lineLimit(previewLines)
          #if os(iOS)
            preview
            if let mailbox {
              Text(mailbox).font(.footnote)
                .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
                .truncationMode(.middle).frame(minHeight: compact ? 18 : 16)
                .padding(.top, compact ? 2 : 3)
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
      .frame(minHeight: compact ? compactHeight : rowHeight * scale)
      .background(
        selected ? colors.accent : chosen == true ? colors.selection : .clear,
        in: RoundedRectangle(cornerRadius: MailRadius.row * scale)
      )
      .overlay {
        if separator && !selected {
          (chosen == true ? colors.separator : colors.rule).frame(height: 1)
            .padding(.bottom, separatorInset).frame(maxHeight: .infinity, alignment: .bottom)
            .clipShape(.rect(cornerRadius: chosen == true ? MailRadius.row * scale : 0))
        }
      }
      #if os(macOS)
        .pickMark(chosen, colors: colors)
      #endif
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected || chosen == true ? .isSelected : [])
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
        if let mobile, mobile.canSnooze(row) {
          Menu(mobile.catalog.text("snooze.action"), systemImage: "clock") {
            SnoozeMenuItems(scene: mobile, row: row)
          }
        }
        if !model.readOnly {
          if model.canMarkRead(row) {
            Button(
              catalog.text(message.unread ? "message.markRead" : "message.markUnread"),
              systemImage: "envelope"
            ) {
              model.change(.toggleRead, row.id, unread: message.unread)
            }
          }
          if model.canArchive(row) {
            Button(catalog.text("native.archive"), systemImage: "archivebox") {
              model.change(.archive, row.id)
            }
          }
          // Only the open message's row offers it, as the reader does.
          if let mobile, model.selected?.id == row.id, mobile.offersMove {
            Button(mobile.catalog.text("commands.move"), systemImage: "folder") {
              if model.selected?.id == row.id { mobile.openMovePicker() }
            }
          }
          if model.canTrash(row) {
            Button(catalog.text("native.delete"), systemImage: "trash", role: .destructive) {
              model.change(.trash, row.id)
            }
          }
          if let mobile, let removed = model.snapshot?.removed(row), model.canRestore(row) {
            Button(
              catalog.text(
                removed == .spam ? "contextMenu.notSpam" : "contextMenu.restore"),
              systemImage: "tray.and.arrow.down"
            ) { mobile.moveToInbox(row.id, from: removed) }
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
