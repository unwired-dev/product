import MailDomain
import MailEngine
import SwiftUI

extension InboxMessage {
  private var received: Date? { try? Date(receivedAt, strategy: .iso8601) }
  var time: String { received?.formatted(date: .omitted, time: .shortened) ?? "" }
  #if os(macOS)
    func readerTime(_ catalog: InterfaceCatalog?) -> String {
      guard let catalog, let received else { return time }
      let locale = catalog.locale
      let calendar = catalog.override == nil ? Calendar.current : locale.calendar
      let style = Date.FormatStyle(locale: locale, calendar: calendar)
      var clock = received.formatted(style.hour().minute())
      let zero = 0.formatted(.number.locale(locale))
      if clock.hasPrefix(zero) { clock.removeFirst(zero.count) }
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

    var listTime: String {
      guard let received, !Calendar.current.isDateInToday(received) else { return time }
      if Calendar.current.isDateInYesterday(received) { return day }
      return received.formatted(.dateTime.weekday(.wide))
    }
  #endif

  var day: String {
    guard let received else { return "" }
    if Calendar.current.isDateInToday(received) { return "Today" }
    if Calendar.current.isDateInYesterday(received) { return "Yesterday" }
    #if os(macOS)
      if let previous = Calendar.current.date(byAdding: .weekOfYear, value: -1, to: .now),
        Calendar.current.isDate(received, equalTo: previous, toGranularity: .weekOfYear)
      {
        return "Last Week"
      }
    #endif
    return received.formatted(date: .abbreviated, time: .omitted)
  }
}

// Shared mail-core content and graphite tokens, in sRGB.
public struct MailColors {
  let scheme: ColorScheme
  public init(scheme: ColorScheme) { self.scheme = scheme }
  private func token(_ light: Int, _ dark: Int) -> Color {
    let rgb = scheme == .light ? light : dark
    return Color(
      red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }

  public var content: Color { token(0xFFFFFF, 0x1E1E1E) }
  public var primary: Color { (scheme == .light ? Color.black : .white).opacity(0.85) }
  public var secondary: Color { token(0x4F4F54, 0xB0B0B5) }
  public var accent: Color { token(0x3A3D44, 0x6A6E78) }
  public var ink: Color { token(0x3A3D44, 0xC8CBD2) }
  public var disabled: Color { token(0x60626A, 0xA2A5AE) }
  public var destructive: Color { token(0xD70015, 0xFF6961) }
  public var selection: Color { ink.opacity(scheme == .light ? 0.12 : 0.16) }
  public var panel: Color { token(0xF8F8F8, 0x1A1A1A) }
  public var focusRing: Color { accent.opacity(scheme == .light ? 0.32 : 0.28) }
  public var quiet: Color { scheme == .light ? .black.opacity(0.05) : .white.opacity(0.06) }
  /// A control on a selected row, darker so its white label keeps its contrast.
  var selectedQuiet: Color { .black.opacity(0.2) }
  var unread: Color { token(0x3A3D44, 0x7A7E88) }
  /// The frames' separator token, for a line on a sidebar or panel.
  public var separator: Color { (scheme == .light ? Color.black : .white).opacity(0.1) }
  var rule: Color { token(0xE5E5E5, 0x353535) }
  var monogram: Color { token(0x15171B, 0x6A6E78) }
  var warning: Color { token(0x9A5B00, 0xFFB340) }
  func profile(_ name: String) -> Color {
    switch name {
    case "blue": token(0x0A58CA, 0x3B6FD6)
    case "brown": token(0x7A5C3E, 0x8C6A4A)
    case "green": token(0x237A3A, 0x2A8443)
    case "indigo": token(0x3634A3, 0x5E5CE6)
    case "pink": token(0xC2185B, 0xD6336C)
    case "purple": token(0x8944AB, 0x9558BB)
    case "teal": token(0x0E7490, 0x117C97)
    default: monogram
    }
  }
  var avatar: Color { token(0xF1F1F4, 0x2C2C2E) }
  var avatarEdge: Color { token(0xD8D8DB, 0x424243) }
}

public struct InboxConnection {
  public let address: String
  public let workers: [MailboxWorker]
  let readOnly: Bool
  let assistance: AssistanceSettings?
  let reconnect: () async -> Void

  public init(
    address: String, worker: MailboxWorker, assistance: AssistanceSettings? = nil,
    reconnect: @escaping () async -> Void
  ) {
    self.address = address
    workers = [worker]
    readOnly = false
    self.assistance = assistance
    self.reconnect = reconnect
  }

  public init(readOnlyInboxes: [InboxConnection]) {
    address = "All Inboxes"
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
        connection: $connection, render: render
      )
      .id(connections[connection].workers.map(ObjectIdentifier.init))
      .id(connections[connection].readOnly)
    }
  }
}

struct MailWindow<Document: View>: View {
  @State private var model: InboxModel
  let connections: [InboxConnection]
  @Binding var connection: Int
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  #if os(macOS)
    var desktop: MacInbox?
  #endif
  @State private var attempt = 0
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
    render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
  ) {
    _model = State(initialValue: model)
    self.connections = connections
    _connection = connection
    self.render = render
  }

  #if os(macOS)
    init(
      desktop: MacInbox, connection: Binding<Int>,
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
    ) {
      self.init(
        model: desktop.model, connections: desktop.connections, connection: connection,
        render: render)
      self.desktop = desktop
    }
  #endif

  var body: some View {
    Group {
      if compact {
        NavigationStack {
          list()
            .navigationTitle("Inbox")
            #if os(iOS)
              .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
              ToolbarItem(placement: .navigation) { accounts }
              ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                  Text("Inbox").font(.headline).foregroundStyle(colors.primary)
                  Text(subtitle).font(.caption).foregroundStyle(colors.secondary)
                }
                .lineLimit(1)
              }
            }
            .navigationDestination(
              isPresented: Binding(
                get: { model.selected != nil }, set: { if !$0 { model.select(nil) } }
              )
            ) { detail() }
        }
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
    .task(id: attempt) {
      #if os(macOS)
        if let desktop { await desktop.observe(); return }
      #endif
      await model.observe(
        profile: connections[connection].workers.first?.scope.profile ?? "personal")
    }
  }

  private var columns: some View {
    NavigationSplitView {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          #if os(macOS)
            if let desktop {
              desktop.profileMenu(colors: colors)
            }
          #else
            HStack(spacing: 8 * scale) {
              let diameter: CGFloat = scale == 1 ? 22 : 28
              Image(systemName: "person.fill")
                .font(.system(size: diameter / 2))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(colors.monogram, in: Circle())
                .accessibilityHidden(true)
              Text("Personal").fontWeight(.semibold)
            }
            .padding(.leading, 8)
            .frame(minHeight: 32 * scale)
            .padding(.top, scale == 1 ? 4 : 10)
          #endif
          #if os(macOS)
            let section = desktop?.outgoing?.catalog.text("mailboxes.favorites")
          #else
            let section: String? = nil
          #endif
          Text(section ?? "Gmail").font(scale == 1 ? .subheadline : .footnote)
            .fontWeight(.semibold).foregroundStyle(colors.secondary)
            .padding(.leading, 8).padding(.top, 14).padding(.bottom, 4)
          ForEach(connections.indices, id: \.self) { index in
            #if os(macOS)
              let active =
                desktop?.outgoing?.folder == nil && desktop?.showingArchive != true
                && index == connection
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
                active ? colors.selection : .clear,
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
      .navigationSplitViewColumnWidth(236 * scale + 16)
      .navigationTitle("")
      #if os(macOS)
        .safeAreaInset(edge: .bottom) {
          desktop?.sidebarActions(colors: colors)
        }
      #endif
    } content: {
      #if os(macOS)
        if let outgoing = desktop?.outgoing, outgoing.folder != nil {
          outgoing.list(colors: colors)
        } else if let desktop, desktop.noMailboxes {
          desktop.emptyInbox(colors: colors)
        } else {
          list().navigationSplitViewColumnWidth(340)
        }
      #else
        list().navigationSplitViewColumnWidth(340 * scale)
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
      #endif
    }
    .navigationSplitViewStyle(.balanced)
  }

  private func refresh() async {
    #if os(macOS)
      if let desktop { await desktop.refresh(); return }
    #endif
    await connections[connection].reconnect()
    await model.reconnect()
  }

  private var accounts: some View {
    Menu("Mailboxes", systemImage: "tray") {
      Picker("Inbox", selection: $connection) {
        ForEach(connections.indices, id: \.self) { index in
          Text(connections[index].address).tag(index)
        }
      }
    }
  }

  @ViewBuilder private func detail(narrow: Bool = false) -> some View {
    if let message = model.selected?.message {
      #if os(macOS)
        let timestamp = message.readerTime(desktop?.outgoing?.catalog)
      #else
        let timestamp = message.time
      #endif
      Reader(
        render: render, model: model, message: message, compact: compact, narrow: narrow,
        timestamp: timestamp
      )
      .id(model.selection)
      #if os(macOS)
        .toolbar {
          if desktop == nil {
            ToolbarItem {
              Button("Archive", systemImage: "archivebox") { model.archive() }.disabled(
                !model.canArchive)
            }
          }
        }
      #endif
    } else {
      #if os(macOS)
        MacNoThread(colors: colors)
      #else
        Text("No Thread Selected").font(scale == 1 ? .title3 : .body).foregroundStyle(
          colors.secondary
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.content.ignoresSafeArea())
      #endif
    }
  }

  private var subtitle: String {
    #if os(macOS)
      if let desktop, let catalog = desktop.outgoing?.catalog {
        let unread =
          model.unread == 0
          ? catalog.text("inbox.noUnread") : catalog.text("inbox.unread", count: model.unread)
        if let updated = desktop.updatedAt,
          Date.now.timeIntervalSince(updated) < 60 && !model.readOnly
        {
          return catalog.text(
            "inbox.statusUpdated",
            values: ["status": unread, "updated": catalog.text("inbox.updatedJustNow")])
        }
        return unread
      }
    #endif
    return "\(connections[connection].address) · \(model.unread) unread"
  }

  @ViewBuilder private func list(narrow: Bool = false) -> some View {
    if let snapshot = model.snapshot {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: compact ? .center : .leading, spacing: 1) {
          if !compact {
            #if os(iOS)
              Text("Inbox").font(.headline).frame(minHeight: 23)
            #endif
            Text(subtitle).font(scale == 1 ? .subheadline : .footnote).foregroundStyle(
              colors.secondary)
          }
          if model.readOnly {
            Text("Read only until refreshed").font(.caption)
          }
          if model.actionFailed {
            Text("Couldn’t update Inbox").font(.caption)
          }
          if snapshot.pending > 0 {
            Text("\(snapshot.pending) waiting to sync").font(.caption)
          }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        #if os(iOS)
          .padding(.top, narrow ? 8 : 11)
        #endif
        .padding(.bottom, 10).padding(.horizontal, 14 * scale)
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(snapshot.rows.enumerated(), id: \.element.id) { index, row in
                let day = row.message.day
                if index == 0 || day != snapshot.rows[index - 1].message.day {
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
                let next =
                  snapshot.rows.indices.contains(index + 1) ? snapshot.rows[index + 1].message : nil
                messageRow(row, separator: next?.day == day).id(row.id)
              }
              if let page = snapshot.nextPage {
                Color.clear.frame(height: 0).accessibilityHidden(true)
                  .task(id: page) { await model.showOlder(page) }
              }
            }.padding(.horizontal, compact ? 16 : 6 * scale)
          }
          #if os(macOS)
            .onChange(of: model.selection) { if let id = model.selection { proxy.scrollTo(id) } }
            .overlay {
              if let desktop, let catalog = desktop.outgoing?.catalog, desktop.query.isEmpty,
                snapshot.rows.isEmpty, !model.actionFailed, !desktop.showingArchive, !model.readOnly
              {
                VStack(spacing: 7) {
                  Image(systemName: "tray.2").font(.system(size: 26)).padding(.bottom, 11)
                  .accessibilityHidden(true)
                  Text(catalog.text("inbox.empty")).font(.system(size: 15, weight: .semibold))
                  let scope =
                    connection == 0
                    ? catalog.text("inbox.allInboxes") : connections[connection].address
                  Text(catalog.text("inbox.emptyDetail", values: ["scope": scope]))
                  .multilineTextAlignment(.center).padding(.horizontal, 16)
                }.foregroundStyle(colors.secondary).padding(.top, 35)
              }
            }
          #endif
        }
        .refreshable { await refresh() }
        .safeAreaInset(edge: .bottom) {
          if model.canUndo {
            HStack(spacing: 16) {
              #if os(macOS)
                switch model.lastChange {
                case .trash: Label("Moved to Trash", systemImage: "trash")
                case .archive: Label("Archived", systemImage: "archivebox")
                case .move: Label("Moved", systemImage: "folder")
                default: EmptyView()
                }
              #else
                Label("Archived", systemImage: "archivebox")
              #endif
              Button("Undo") { model.restore() }.keyboardShortcut("z")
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
            let title = connections[connection].address == "All Inboxes" ? "All Inboxes" : "Inbox"
            Text(
              desktop?.showingArchive == true
                ? desktop?.outgoing?.catalog.text("native.archive") ?? "Archive" : title
            )
            .font(.title3.weight(.semibold))
            .padding(.leading, 9).padding(.top, 10)
          }
          .sharedBackgroundVisibility(.hidden)
        #endif
        ToolbarItem {
          Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await refresh() }
          }.keyboardShortcut("r")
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

  private func messageRow(_ row: MailboxProjection.Row, separator: Bool) -> some View {
    let message = row.message
    let selected = !compact && model.selection == row.id
    let dot: CGFloat = compact ? 9 : 8 * scale
    let rowHeight: CGFloat = scale > 1 && !selected && separator ? 69 : 68
    return Button {
      model.select(row.id)
    } label: {
      HStack(alignment: .top, spacing: compact ? 7 : 6) {
        Circle().fill(selected ? .white : colors.unread)
          .frame(width: dot, height: dot)
          .padding(.top, compact ? 7 : 4 * scale).opacity(message.unread ? 1 : 0)
        VStack(alignment: .leading, spacing: scale > 1 ? 2 * scale : compact ? 2 : 1) {
          HStack {
            Text(message.sender)
              .font(compact || scale == 1 ? .body : .subheadline)
              .fontWeight(message.unread || compact ? .semibold : .regular)
            Spacer()
            #if os(macOS)
              let date = message.listTime
            #else
              let date = message.time
            #endif
            Text(date).font(compact || scale == 1 ? .subheadline : .footnote)
              .foregroundStyle(selected ? .white : colors.secondary)
          }
          .frame(minHeight: compact ? 22 : nil)
          Text(message.subject).frame(minHeight: compact ? 20 : nil)
          Text(message.preview).foregroundStyle(selected ? .white : colors.secondary)
            .frame(minHeight: compact ? 20 : nil)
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
    .accessibilityLabel(
      (message.unread ? "Unread, " : "") + message.sender + ", " + message.subject
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
