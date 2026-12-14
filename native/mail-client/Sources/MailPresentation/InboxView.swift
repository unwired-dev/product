import MailDomain
import MailEngine
import SwiftUI

extension InboxMessage {
  private var received: Date? { try? Date(receivedAt, strategy: .iso8601) }
  var time: String { received?.formatted(date: .omitted, time: .shortened) ?? "" }
  var day: String {
    guard let received else { return "" }
    if Calendar.current.isDateInToday(received) { return "Today" }
    if Calendar.current.isDateInYesterday(received) { return "Yesterday" }
    return received.formatted(date: .abbreviated, time: .omitted)
  }
}

// Shared mail-core content and graphite tokens, in sRGB.
struct MailColors {
  let scheme: ColorScheme
  var content: Color { scheme == .light ? .white : Color(white: 30 / 255) }
  var primary: Color { (scheme == .light ? Color.black : .white).opacity(0.85) }
  var secondary: Color {
    scheme == .light
      ? Color(red: 79 / 255, green: 79 / 255, blue: 84 / 255)
      : Color(red: 176 / 255, green: 176 / 255, blue: 181 / 255)
  }
  var accent: Color {
    scheme == .light
      ? Color(red: 58 / 255, green: 61 / 255, blue: 68 / 255)
      : Color(red: 106 / 255, green: 110 / 255, blue: 120 / 255)
  }
}

public struct InboxView: View {
  public struct Connection {
    let address: String
    let worker: MailboxWorker
    let reconnect: () async -> Void

    public init(address: String, worker: MailboxWorker, reconnect: @escaping () async -> Void) {
      self.address = address
      self.worker = worker
      self.reconnect = reconnect
    }
  }

  let connections: [Connection]
  @State private var connection = 0

  public init(connections: [Connection]) { self.connections = connections }

  public var body: some View {
    if connections.indices.contains(connection) {
      MailWindow(
        model: InboxModel(worker: connections[connection].worker), connections: connections,
        connection: $connection
      )
      .id(connection)
    }
  }
}

private struct MailWindow: View {
  @State var model: InboxModel
  let connections: [InboxView.Connection]
  @Binding var connection: Int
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

  var body: some View {
    Group {
      if compact {
        NavigationStack {
          list
            .navigationTitle("Inbox")
            .navigationSubtitle(subtitle)
            #if os(iOS)
              .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .navigation) { accounts } }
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
                  list.toolbar { ToolbarItem(placement: .navigation) { accounts } }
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
    .task { await model.observe(profile: "personal") }
  }

  private var columns: some View {
    NavigationSplitView {
      List {
        Label("Personal", systemImage: "person.crop.circle.fill").fontWeight(.semibold)
        Section("Gmail") {
          ForEach(connections.indices, id: \.self) { index in
            Button {
              connection = index
            } label: {
              Label(connections[index].address, systemImage: "tray")
            }
            .buttonStyle(.plain)
            .frame(minHeight: scale == 1 ? 28 : 44)
            .accessibilityAddTraits(index == connection ? .isSelected : [])
          }
        }
      }
      .navigationSplitViewColumnWidth(236 * scale + 16)
      .navigationTitle("")
    } content: {
      list.navigationSplitViewColumnWidth(340 * scale)
    } detail: {
      detail()
    }
    .navigationSplitViewStyle(.balanced)
  }

  private func refresh() async {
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
      Reader(model: model, message: message, compact: compact, narrow: narrow)
        .id(message.id)
    } else {
      Text("No Thread Selected").font(scale == 1 ? .title3 : .body).foregroundStyle(colors.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.content.ignoresSafeArea())
    }
  }

  private var subtitle: String {
    let count = model.snapshot?.rows.filter { $0.message.unread }.count ?? 0
    return "\(connections[connection].address) · \(count) unread"
  }

  @ViewBuilder private var list: some View {
    if let snapshot = model.snapshot {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: compact ? .center : .leading, spacing: 5) {
          if !compact {
            Text("Inbox").font(scale == 1 ? .title3 : .headline).fontWeight(.semibold)
            Text(subtitle).font(scale == 1 ? .subheadline : .footnote).foregroundStyle(colors.secondary)
          }
          if snapshot.cacheOnly {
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
        .padding(.vertical, 10).padding(.horizontal, 14)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(snapshot.rows.enumerated(), id: \.element.message.id) { index, row in
              let day = row.message.day
              if index == 0 || day != snapshot.rows[index - 1].message.day {
                HStack(spacing: 10) {
                  Rectangle().frame(height: 1).opacity(0.15)
                  Text(day).fixedSize().accessibilityAddTraits(.isHeader)
                  Rectangle().frame(height: 1).opacity(0.15)
                }
                .font(compact || scale > 1 ? .footnote : .subheadline)
                .fontWeight(.semibold).foregroundStyle(colors.secondary)
                .frame(minHeight: compact ? 38 : 32 * scale)
                .padding(.horizontal, compact ? 4 : 12 * scale)
              }
              messageRow(row.message)
            }
          }.padding(.horizontal, compact ? 16 : 6 * scale)
        }
        .refreshable { await refresh() }
        .safeAreaInset(edge: .bottom) {
          if model.canUndo {
            HStack(spacing: 16) {
              Label("Archived", systemImage: "archivebox")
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
        ToolbarItem {
          Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await refresh() }
          }.keyboardShortcut("r")
        }
      }
    } else if model.unavailable {
      ContentUnavailableView("Inbox Unavailable", systemImage: "lock")
    } else {
      ProgressView()
    }
  }

  private func messageRow(_ message: InboxMessage) -> some View {
    let selected = !compact && model.selection == message.id
    return Button {
      model.select(message.id)
    } label: {
      HStack(alignment: .top, spacing: 6) {
        Circle().fill(selected ? .white : colors.accent)
          .frame(width: 8 * scale, height: 8 * scale)
          .padding(.top, 4 * scale).opacity(message.unread ? 1 : 0)
        VStack(alignment: .leading, spacing: compact ? 2 : 1) {
          HStack {
            Text(message.sender)
              .font(compact || scale == 1 ? .body : .subheadline)
              .fontWeight(message.unread || compact ? .semibold : .regular)
            Spacer()
            Text(message.time).font(compact || scale == 1 ? .subheadline : .footnote)
              .foregroundStyle(selected ? .white : colors.secondary)
          }
          Text(message.subject)
          Text(message.preview).foregroundStyle(selected ? .white : colors.secondary)
        }
        .font(compact || scale != 1 ? .subheadline : .body)
        .lineLimit(type.isAccessibilitySize ? nil : 1)
      }
      .foregroundStyle(selected ? Color.white : colors.primary)
      .fontWeight(.regular)
      .padding(.horizontal, compact ? 2 : 8 * scale)
      .padding(.vertical, compact ? 12 : 7 * scale)
      .frame(minHeight: compact ? 97 : 68 * scale)
      .background(selected ? colors.accent : .clear, in: RoundedRectangle(cornerRadius: 7 * scale))
      .overlay(alignment: .bottom) { if !selected { Divider() } }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      (message.unread ? "Unread, " : "") + message.sender + ", " + message.subject
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
