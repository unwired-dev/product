import MailDomain
import MailEngine
import SwiftUI

extension InboxMessage {
  var received: Date? {
    (try? Date(receivedAt, strategy: .iso8601))
      ?? (try? Date(receivedAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
  }
  var time: String { received?.formatted(date: .omitted, time: .shortened) ?? "" }
  var day: String {
    guard let received else { return "" }
    if Calendar.current.isDateInToday(received) { return "Today" }
    if Calendar.current.isDateInYesterday(received) { return "Yesterday" }
    return received.formatted(date: .abbreviated, time: .omitted)
  }
}

extension InterfaceCatalog {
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
}

// Shared mail-core content and graphite tokens, in sRGB.
public nonisolated struct MailColors {
  public init(scheme: ColorScheme) { self.scheme = scheme }
  let scheme: ColorScheme
  private func token(_ light: Int, _ dark: Int) -> Color {
    let rgb = scheme == .light ? light : dark
    return Color(
      red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }

  public var content: Color { token(0xFFFFFF, 0x1E1E1E) }
  public var primary: Color { (scheme == .light ? Color.black : .white).opacity(0.85) }
  public var warning: Color { token(0x9A5B00, 0xFFB340) }
  public var destructive: Color { token(0xD70015, 0xFF6961) }
  public var secondary: Color { token(0x4F4F54, 0xB0B0B5) }
  public var control: Color { scheme == .light ? .black.opacity(0.08) : .white.opacity(0.07) }
  public var quiet: Color { scheme == .light ? .black.opacity(0.05) : .white.opacity(0.06) }
  var track: Color { scheme == .light ? .black.opacity(0.09) : .white.opacity(0.16) }
  var filterSheet: Color { token(0xF8F8F8, 0x1A1A1A) }
  var filterRow: Color { token(0xEBEBEB, 0x272727) }
  var commandField: Color { token(0xF2F2F2, 0x2B2B2B) }
  public var disabledText: Color { token(0x60626A, 0xA2A5AE) }
  public var disabledFill: Color {
    scheme == .light ? token(0x3A3D44, 0).opacity(0.1) : .white.opacity(0.08)
  }
  public var accent: Color { token(0x3A3D44, 0x6A6E78) }
  public var ink: Color { token(0x3A3D44, 0xC8CBD2) }
  public var selection: Color { ink.opacity(scheme == .light ? 0.12 : 0.16) }
  public var onDevice: Color { token(0xA3321F, 0xFF9E88) }
  var unread: Color { token(0x3A3D44, 0x7A7E88) }
  /// Tints iPhone and iPad Liquid Glass, so that it reads as the panel surface over content.
  public var glassTint: Color { token(0xC6C6C6, 0x3B3B3B) }
  public var rule: Color { token(0xE5E5E5, 0x353535) }
  /// Keeps its contrast on a filled card, where `rule` is too faint.
  var separator: Color { (scheme == .light ? Color.black : .white).opacity(0.1) }
  public var monogram: Color { token(0x15171B, 0x6A6E78) }
  var avatar: Color { token(0xF1F1F4, 0x2C2C2E) }
  var avatarEdge: Color { token(0xD8D8DB, 0x424243) }
}

public struct InboxConnection {
  let address: String
  let providerLabel: String?
  let previousAliases: [String]
  let workers: [MailboxWorker]
  let readOnly: Bool
  let canSend: Bool
  let assistance: AssistanceSettings?
  let reconnect: () async -> Void

  public init(
    address: String, worker: MailboxWorker, canSend: Bool = true,
    providerLabel: String? = nil, previousAliases: [String] = [],
    assistance: AssistanceSettings? = nil,
    reconnect: @escaping () async -> Void
  ) {
    self.address = address
    self.providerLabel = providerLabel
    self.previousAliases = previousAliases
    self.canSend = canSend
    workers = [worker]
    readOnly = false
    self.assistance = assistance
    self.reconnect = reconnect
  }

  public init(readOnlyInboxes: [InboxConnection]) {
    address = "All Inboxes"
    providerLabel = nil
    previousAliases = []
    canSend = false
    readOnly = true
    workers = readOnlyInboxes.flatMap(\.workers)
    assistance = nil
    reconnect = {}
  }
}

public struct InboxView<Document: View>: View {
  let connections: [InboxConnection]
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  @State private var connection = 0

  public init(
    connections: [InboxConnection], render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
  ) {
    self.connections = connections
    self.render = render
  }

  public var body: some View {
    if connections.indices.contains(connection) {
      MailWindow(
        model: InboxModel(
          workers: connections[connection].workers, readOnly: connections[connection].readOnly,
          assistance: connections[connection].assistance),
        connections: connections,
        connection: $connection, render: render, settings: { EmptyView() }
      )
      .id(connections[connection].workers.map(ObjectIdentifier.init))
      .id(connections[connection].readOnly)
    }
  }
}

struct MailWindow<Document: View, Settings: View>: View {
  @State private var model: InboxModel
  let connections: [InboxConnection]
  @Binding var connection: Int
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  let settings: () -> Settings
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @State private var today = Date.now
    @AppStorage("dev.unwired.preference.command-palette-hint") private var hint = ""
  #endif
  @State private var attempt = 0
  @State private var visibility = NavigationSplitViewVisibility.automatic
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    private var compact: Bool { size == .compact }
    private var scale: CGFloat { compact ? 1 : 1.15 }
  #else
    private var compact: Bool { false }
    private var scale: CGFloat { 1 }
  #endif

  private var colors: MailColors { MailColors(scheme: scheme) }

  init(
    model: InboxModel, connections: [InboxConnection], connection: Binding<Int>,
    render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document,
    settings: @escaping () -> Settings
  ) {
    self.settings = settings
    _model = State(initialValue: model)
    self.connections = connections
    _connection = connection
    self.render = render
  }

  var body: some View {
    Group {
      if compact {
        NavigationStack {
          list()
            .navigationTitle("Inbox")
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
                      Text("Inbox").font(.headline).foregroundStyle(colors.primary)
                      Text(subtitle).font(.caption).foregroundStyle(colors.secondary)
                    }
                    .lineLimit(1).frame(maxWidth: .infinity)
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
    #if os(iOS)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
      ) { _ in
        today = .now
      }
      .task(id: mobile?.query ?? "") {
        await model.observe(profile: connections[connection].profile, query: mobile?.query ?? "")
      }
      .id(attempt)
    #else
      .task(id: attempt) { await model.observe(profile: connections[connection].profile) }
    #endif
  }

  private var columns: some View {
    NavigationSplitView(columnVisibility: $visibility) {
      VStack(alignment: .leading, spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8 * scale) {
              let diameter: CGFloat = scale == 1 ? 22 : 28
              Image(systemName: "person.fill")
                .font(.system(size: diameter / 2))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(colors.monogram, in: Circle())
                .accessibilityHidden(true)
              #if os(iOS)
                Text(mobile?.hasAccount == true ? "Profile" : "Personal").fontWeight(.semibold)
              #else
                Text("Personal").fontWeight(.semibold)
              #endif
            }
            .padding(.leading, 8)
            .frame(minHeight: 32 * scale)
            .padding(.top, scale == 1 ? 4 : 10)
            Text(scale == 1 ? "Gmail" : "Mailboxes").font(scale == 1 ? .subheadline : .footnote)
              .fontWeight(.semibold).foregroundStyle(colors.secondary)
              .padding(.leading, 8).padding(.top, 14).padding(.bottom, 4)
            #if os(iOS)
              if let mobile {
                Button(mobile.catalog.text("inbox.allInboxes"), systemImage: "tray.2") {
                  mobile.navigate(.allInboxes)
                }
                .fontWeight(mobile.allInboxes ? .semibold : .regular)
                .buttonStyle(.plain).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(
                  mobile.allInboxes ? colors.ink.opacity(0.12) : .clear, in: .rect(cornerRadius: 7)
                )
                .accessibilityAddTraits(mobile.allInboxes ? .isSelected : [])
              }
            #endif
            ForEach(connections.indices, id: \.self) { index in
              #if os(iOS)
                let active = index == connection && mobile?.allInboxes != true
              #else
                let active = index == connection
              #endif
              Button {
                connection = index
              } label: {
                HStack {
                  Image(systemName: "tray").foregroundStyle(colors.ink).accessibilityHidden(true)
                  Text(connections[index].address).fontWeight(active ? .semibold : .regular)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: scale == 1 ? 28 : 44, alignment: .leading)
                .background(
                  active ? colors.ink.opacity(scheme == .light ? 0.12 : 0.16) : .clear,
                  in: RoundedRectangle(cornerRadius: 6 * scale)
                )
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityAddTraits(active ? .isSelected : [])
            }
          }
          .font(scale == 1 ? .body : .subheadline)
          .foregroundStyle(colors.primary)
          .padding(.horizontal, 16 * scale)
        }
        #if os(iOS)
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
      .navigationSplitViewColumnWidth(236 * scale + 16)
      .navigationTitle("")
    } content: {
      list().navigationSplitViewColumnWidth(340 * scale)
        #if os(iOS)
          .toolbarVisibility(mobile == nil ? .automatic : .hidden, for: .navigationBar)
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named("mail-window")).minX
          } action: {
            mobile?.sidebarWidth = max(0, $0)
          }
        #endif
    } detail: {
      detail()
        #if os(iOS)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.width
          } action: {
            mobile?.readerWidth = $0
          }
        #endif
    }
    .navigationSplitViewStyle(.balanced)
  }

  private func refresh() async {
    #if os(iOS)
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
    await connections[connection].reconnect()
    await model.reconnect()
  }

  #if os(iOS)
    @ViewBuilder private var mobileMenu: some View {
      if let mobile {
        Button("Drafts", systemImage: "doc") { mobile.navigate(.drafts) }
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
    Menu("Mailboxes", systemImage: "tray") {
      #if os(iOS)
        mobileMenu
        let selection = Binding<Int?>(
          get: { mobile?.allInboxes == true ? nil : connection },
          set: { if let index = $0 { connection = index } else { mobile?.navigate(.allInboxes) } })
        Picker("Inbox", selection: selection) {
          if let mobile { Text(mobile.catalog.text("inbox.allInboxes")).tag(nil as Int?) }
          ForEach(connections.indices, id: \.self) { index in
            Text(connections[index].address).tag(Optional(index))
          }
        }
      #else
        Picker("Inbox", selection: $connection) {
          ForEach(connections.indices, id: \.self) { index in
            Text(connections[index].address).tag(index)
          }
        }
      #endif
    }
  }

  @ViewBuilder private func detail(narrow: Bool = false) -> some View {
    if let message = model.selected?.message {
      Reader(render: render, model: model, message: message, compact: compact, narrow: narrow)
        .id(model.selection)
    } else {
      Text("No Thread Selected").font(scale == 1 ? .title3 : .body).foregroundStyle(
        colors.secondary
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(colors.content.ignoresSafeArea())
    }
  }

  private var subtitle: String {
    #if os(iOS)
      if let mobile, mobile.allInboxes {
        return compact
          ? "\(mobile.catalog.text("inbox.allInboxes")) · \(model.unread) unread"
          : "\(model.unread) unread"
      }
    #endif
    return "\(connections[connection].address) · \(model.unread) unread"
  }

  @ViewBuilder private func list(narrow: Bool = false) -> some View {
    #if os(iOS)
      if let mobile, !compact {
        // Keep the command anchor mounted while a search replaces the list subscription.
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 10) {
            // The hidden navigation bar would otherwise carry the system's button.
            if !narrow && (visibility == .doubleColumn || visibility == .detailOnly) {
              Button(mobile.catalog.text("native.showSidebar"), systemImage: "sidebar.leading") {
                withAnimation { visibility = .all }
              }
              .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
              .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            CommandInput(scene: mobile)
            if !narrow {
              Spacer(minLength: 0)
              Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                .labelStyle(.iconOnly).buttonStyle(.glass)
            }
          }
          .padding(.horizontal, 14 * scale).padding(.top, narrow ? 8 : 14)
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
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        : AnyLayout(HStackLayout(spacing: 12))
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
      .padding(.leading, 16).padding(.trailing, stacked ? 8 : -8).padding(.vertical, 12)
      .background(colors.quiet, in: .rect(cornerRadius: 10)).padding(.bottom, 8)
    }
  #endif

  @ViewBuilder private func listContents(narrow: Bool) -> some View {
    if let snapshot = model.snapshot {
      #if os(iOS)
        let rows = mobile?.visibleRows(snapshot.rows, now: today) ?? snapshot.rows
        let searching = mobile?.searching == true
        let showHint =
          compact && !searching && mobile != nil && hint != "seen"
          && UIDevice.current.userInterfaceIdiom == .phone
        let showDays = !searching || UIDevice.current.userInterfaceIdiom == .pad
      #else
        let rows = snapshot.rows
        let searching = false
        let showHint = false
        let showDays = true
      #endif
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: compact ? .center : .leading, spacing: 1) {
          if !compact && !searching {
            #if os(iOS)
              Text(
                mobile.map { $0.catalog.text($0.allInboxes ? "inbox.allInboxes" : "inbox.title") }
                  ?? "Inbox"
              )
              .font(.headline).frame(minHeight: 23).padding(.top, narrow ? 0 : 7)
            #endif
            Text(subtitle).font(scale == 1 ? .subheadline : .footnote).foregroundStyle(
              colors.secondary)
          }
          if model.readOnly && !snapshot.coverage.isEmpty {
            Text("Read only until refreshed").font(.caption)
          }
          if model.actionFailed {
            Text("Couldn’t update Inbox").font(.caption)
            #if os(iOS)
              if searching {
                Button("Try Again") {
                  model.acknowledgeFailure()
                  attempt += 1
                }.frame(minHeight: 44)
              }
            #endif
          }
          if snapshot.pending > 0 {
            Text("\(snapshot.pending) waiting to sync").font(.caption)
          }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        #if os(iOS)
          .padding(.top, searching || showHint || (!compact && mobile != nil) ? 0 : 11)
        #endif
        .padding(.bottom, searching ? (compact ? 4 : 3) : (showHint ? 8 : 10)).padding(
          .horizontal, 14 * scale)
        #if os(iOS)
          if searching, let mobile, !mobile.allInboxes, mobile.profileMailboxes.count > 1 {
            @Bindable var scene = mobile
            Picker(scene.catalog.text("search.title"), selection: $scene.searchAll) {
              Text(scene.catalog.text("search.allMailboxes")).tag(true)
              Text(scene.catalog.text("search.currentMailbox")).tag(false)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44).padding(.horizontal, 16).padding(.bottom, compact ? 33 : 20)
          }
        #endif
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
                      "search.topResultsLabel", count: rows.count, values: ["scope": scope]))
              } else if rows.isEmpty, let mobile, mobile.showsCurrentResults {
                if !searching && !snapshot.rows.isEmpty {
                  Text(mobile.catalog.text("filters.emptyDetail")).foregroundStyle(colors.secondary)
                    .padding()
                } else if !mobile.query.isEmpty && !model.actionFailed {
                  ContentUnavailableView.search(text: mobile.query)
                }
              }
            #endif
            ForEach(rows.enumerated(), id: \.element.id) { index, row in
              let day = row.message.day
              if showDays && (index == 0 ? !searching : day != rows[index - 1].message.day) {
                HStack(spacing: 10) {
                  colors.rule.frame(height: 1)
                  Text(day).fixedSize().accessibilityAddTraits(.isHeader)
                  colors.rule.frame(height: 1)
                }
                .font(compact || scale > 1 ? .footnote : .subheadline)
                .fontWeight(.semibold).foregroundStyle(colors.secondary)
                .frame(minHeight: compact ? 38 : 32 * scale)
                .padding(.horizontal, compact ? 4 : 10 * scale)
              }
              let next = rows.indices.contains(index + 1) ? rows[index + 1].message : nil
              messageRow(row, separator: next.map { !showDays || $0.day == day } ?? searching)
            }
            if !searching, let page = snapshot.nextPage {
              Color.clear.frame(height: 0).accessibilityHidden(true)
                .task(id: page) { await model.showOlder(page) }
            }
          }.padding(.horizontal, compact ? 16 : 6 * scale)
        }
        .refreshable { await refresh() }
        .safeAreaInset(edge: .bottom) {
          if model.canUndo {
            HStack(spacing: 16) {
              switch model.lastChange {
              case .archive: Label("Archived", systemImage: "archivebox")
              case .trash: Label("Moved to Trash", systemImage: "trash")
              case .spam: Label("Moved to Spam", systemImage: "xmark.bin")
              case .toggleRead: Label("Read Status Changed", systemImage: "envelope")
              }
              Button("Undo") { model.restore() }.keyboardShortcut("z")
                #if os(iOS)
                  .disabled(mobile?.palette == true || mobile?.composer != nil)
                #endif
            }
            .fontWeight(.semibold).padding(.horizontal, 18)
            .frame(minHeight: 48).glassEffect().padding(.bottom, 12)
          }
        }
      }
      .foregroundStyle(colors.primary)
      .background(colors.content.ignoresSafeArea())
      .toolbar {
        #if os(macOS)
          ToolbarItem(placement: .navigation) {
            Text("Inbox").font(.title3.weight(.semibold))
              .padding(.leading, 9).padding(.top, 10)
          }
          .sharedBackgroundVisibility(.hidden)
        #endif
        ToolbarItem {
          Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await refresh() }
          }
          #if os(macOS)
            .keyboardShortcut("r")
          #endif
        }
      }
    } else if model.unavailable {
      ContentUnavailableView {
        Label("Inbox Unavailable", systemImage: "lock")
      } actions: {
        Button("Try Again") { attempt += 1 }
      }
    } else {
      ProgressView()
    }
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
    let rowHeight: CGFloat = scale > 1 && !selected && separator ? 69 : 68
    var label = (message.unread ? "Unread, " : "") + message.sender + ", " + message.subject
    #if os(iOS)
      if mobile?.searching == true && UIDevice.current.userInterfaceIdiom == .phone {
        strongSender = true
      }
      let stamp = message.received.flatMap { mobile?.catalog.rowDate($0, now: today) }
      let time = stamp?.visible ?? message.time
      if let stamp { label += ", " + stamp.spoken }
      let mailbox = mobile?.mailboxLabel(for: row.id)
      if let mailbox { label += ", " + mailbox }
      let pinned = mobile?.pins.state(row) == true
      if pinned, let mobile {
        label = mobile.catalog.text("inbox.rowLabel_pinned", values: ["row": label])
      }
      if let mobile, mobile.searching, let saved = row.savedBody {
        label += ", " + mobile.catalog.text(saved ? "search.saved" : "search.download")
      }
    #else
      let time = message.time
    #endif
    return Button {
      model.select(row.id)
    } label: {
      HStack(alignment: .top, spacing: compact ? 7 : 6) {
        Circle().fill(selected ? .white : colors.unread)
          .frame(width: dot, height: dot)
          .padding(.top, compact ? 7 : 4 * scale).opacity(message.unread ? 1 : 0)
        VStack(alignment: .leading, spacing: scale > 1 ? 2 * scale : compact ? 2 : 1) {
          HStack {
            resultText(message.sender)
              .font(compact || scale == 1 ? .body : .subheadline)
              .fontWeight(strongSender ? .semibold : .regular)
            Spacer()
            Text(time).font(compact || scale == 1 ? .subheadline : .footnote)
              #if os(iOS)
                .layoutPriority(1)
              #endif
              .foregroundStyle(selected ? .white : colors.secondary)
          }
          .frame(minHeight: compact ? 22 : nil)
          resultText(message.subject).frame(minHeight: compact ? 20 : nil)
          let preview = resultText(message.preview, match: selected ? .white : colors.primary)
            .foregroundStyle(selected ? .white : colors.secondary)
            .frame(minHeight: compact ? 20 : nil)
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
                    selected ? .white : colors.secondary
                  )
                  .truncationMode(.middle).layoutPriority(1)
                }
              }
            } else {
              preview
            }
          #else
            preview
          #endif
        }
        .font(compact || scale != 1 ? .subheadline : .body)
        .lineLimit(type.isAccessibilitySize ? nil : 1)
      }
      .foregroundStyle(selected ? Color.white : colors.primary)
      .fontWeight(.regular)
      .padding(.leading, compact ? 2 : 8 * scale)
      .padding(.trailing, compact ? 0 : 12 * scale)
      .padding(.vertical, compact ? 12 : 7 * scale)
      .frame(minHeight: compact ? 97 : rowHeight * scale)
      .background(selected ? colors.accent : .clear, in: RoundedRectangle(cornerRadius: 7 * scale))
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
        Button("Open", systemImage: "envelope.open") { model.select(row.id) }
        if let mobile, let pinned = mobile.pins.state(row) {
          Button(
            mobile.catalog.text(pinned ? "contextMenu.unpin" : "contextMenu.pin"),
            systemImage: pinned ? "pin.slash" : "pin"
          ) { mobile.setPin(row, pinned: !pinned) }
        }
        if !model.readOnly {
          if model.canMarkRead(row) {
            Button(message.unread ? "Mark as Read" : "Mark as Unread", systemImage: "envelope") {
              model.change(.toggleRead, row.id)
            }
          }
          if model.snapshot?.canTrash(row) == true {
            Button("Delete", systemImage: "trash", role: .destructive) {
              model.change(.trash, row.id)
            }
          }
          if model.snapshot?.canArchive(row) == true {
            Button("Archive", systemImage: "archivebox") { model.change(.archive, row.id) }
          }
        }
      }
      .accessibilityAction(named: "Open Command Palette") { mobile?.palette = true }
      .accessibilityActions {
        if let mobile, mobile.composer == nil, model.canSpam(row) {
          Button(mobile.catalog.text("contextMenu.spam")) { model.change(.spam, row.id) }
        }
      }
    #endif
  }
}
