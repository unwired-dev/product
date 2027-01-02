import MailDomain
import MailEngine
import SwiftUI

/// What a window's message list shows.
enum MailboxDestination: Equatable {
  case allInboxes, snoozed, pins, unified(MailboxSelection.Role), mailbox(
    MailboxScope, folder: String?)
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
  var selection: MailboxSelection {
    switch self {
    case .allInboxes: .inboxes
    case .snoozed: .snoozed
    case .pins: .pins
    case .unified(let role): .unified(role)
    case .mailbox(let mailbox, let folder):
      folder.map { .folder(connection: mailbox.connection.id, name: $0) } ?? .inboxes
    case .search(let saved): saved.view
    }
  }
}

extension MailboxSelection.Role {
  var titleKey: String {
    switch self {
    case .sent: "mailboxes.sent"
    case .archive: "mailboxes.archive"
    case .all: "mailboxes.allMail"
    case .spam: "mailboxes.spam"
    case .trash: "mailboxes.trash"
    }
  }

  var symbol: String {
    switch self {
    case .sent: "paperplane"
    case .archive: "archivebox"
    case .all: "tray.2"
    case .spam: "xmark.bin"
    case .trash: "trash"
    }
  }
}

/// Each mailbox's folders, unread counts and failed folders, learned from the coverage a window
/// reads. A mailbox that has not answered yet keeps its last known values.
struct SidebarMailboxes: Equatable {
  /// Unread mail by folder, with the Inbox as "INBOX".
  private(set) var unread: [MailboxScope.Connection.ID: [String: Int]] = [:]
  private(set) var folders: [MailboxScope.Connection.ID: [GmailLabel]] = [:]
  /// The folders whose last read failed, which the sidebar marks in place of their counts.
  private(set) var failed: [MailboxScope.Connection.ID: Set<String>] = [:]
  /// The mailboxes whose provider refused this device's access.
  private(set) var signedOut = Set<MailboxScope.Connection.ID>()

  /// The mailboxes that All Inboxes leaves out, and so its count.
  var hidden = Set<MailboxScope.Connection.ID>()

  mutating func learn(_ statuses: [MailboxProjection.Coverage]) {
    for status in statuses {
      let id = status.scope.connection.id
      if status.syncFailure == .authorizationRequired {
        signedOut.insert(id)
      } else {
        signedOut.remove(id)
      }
      guard status.failure == nil else {
        unread[id] = nil
        continue
      }
      // Saved mail alone may not know an IMAP server's folders yet.
      if !status.sectionFolders.isEmpty || !status.cacheOnly { folders[id] = status.sectionFolders }
      unread[id] = status.unread
      failed[id] = status.failedFolders.subtracting(["INBOX"])
    }
  }

  func title(_ destination: MailboxDestination, catalog: InterfaceCatalog) -> String {
    switch destination {
    case .allInboxes: return catalog.text("inbox.allInboxes")
    case .snoozed: return catalog.text("snooze.snoozed")
    case .pins: return catalog.text("mailboxes.pins")
    case .unified(let role): return catalog.text(role.titleKey)
    case .mailbox(_, nil): return catalog.text("inbox.title")
    case .mailbox(let mailbox, let folder?):
      // Gmail's local Archive is not a folder, but a mail server can have a folder of that name.
      return folders[mailbox.connection.id]?.first { $0.id == folder }?.name
        ?? (folder == "ARCHIVED" ? catalog.text("mailboxes.archive") : folder)
    case .search(let saved): return saved.name
    }
  }

  /// The unread mail in the Inboxes of `connections`.
  func inboxUnread(_ connections: [InboxConnection]) -> Int {
    connections.reduce(0) { total, connection in
      total + (connection.id.flatMap { unread[$0.connection.id]?["INBOX"] } ?? 0)
    }
  }

  func favorites(_ connections: [InboxConnection], catalog: InterfaceCatalog) -> [SidebarRow] {
    let roles = [MailboxSelection.Role.sent, .archive, .all, .spam, .trash]
    return [
      SidebarRow(
        destination: .allInboxes, symbol: "tray.2", title: title(.allInboxes, catalog: catalog),
        count: inboxUnread(
          connections.filter { $0.id.map { !hidden.contains($0.connection.id) } ?? true })),
      SidebarRow(
        destination: .snoozed, symbol: "clock", title: title(.snoozed, catalog: catalog)),
      SidebarRow(destination: .pins, symbol: "pin", title: title(.pins, catalog: catalog)),
    ]
      + roles.map {
        SidebarRow(
          destination: .unified($0), symbol: $0.symbol, title: title(.unified($0), catalog: catalog)
        )
      }
  }

  func sections(_ connections: [InboxConnection], catalog: InterfaceCatalog) -> [SidebarSection] {
    connections.compactMap { connection in
      guard let worker = connection.workers.first else { return nil }
      let mailbox = worker.scope
      let id = mailbox.connection.id
      let counts = unread[id] ?? [:]
      @MainActor func row(_ folder: String?, _ symbol: String, failure: String? = nil) -> SidebarRow
      {
        let destination = MailboxDestination.mailbox(mailbox, folder: folder)
        let title = title(destination, catalog: catalog)
        return SidebarRow(
          destination: destination, symbol: symbol, title: title,
          count: counts[folder ?? "INBOX"] ?? 0, failure: failure,
          label: catalog.text(
            "inbox.rowLabel_mailbox", values: ["row": title, "mailbox": connection.address]))
      }
      var rows = [row(nil, "tray")]
      rows += (folders[id] ?? []).map { folder in
        // As in the React Native sidebar, a failed read names the folder, or the view and provider.
        let failure =
          failed[id]?.contains(folder.id) != true
          ? nil
          : worker.provider == "imap"
            ? catalog.text("imap.foldersUnavailable")
            : catalog.text(
              "mailboxes.viewUnavailable",
              values: [
                "view": folder.name, "provider": catalog.text("mailProviders." + worker.provider),
              ])
        return row(folder.id, "folder", failure: failure)
      }
      if worker.hasGmailArchive { rows.append(row("ARCHIVED", "archivebox")) }
      return SidebarSection(
        id: "mailbox:" + id.rawValue, title: connection.title(catalog) ?? connection.address,
        rows: rows)
    }
  }
}

struct SidebarSection: Identifiable {
  let id, title: String
  let rows: [SidebarRow]
}

struct SidebarRow: Identifiable {
  let destination: MailboxDestination
  let symbol, title: String
  var count = 0
  /// A failed read, shown in place of the count.
  var failure: String?
  var label: String?
  var id: String {
    // Saved Searches can share a name.
    if case .search(let saved) = destination { return "search:" + saved.id }
    let mailbox = destination.scope?.connection.id.rawValue ?? ""
    return symbol + "/" + title + "/" + mailbox + "/" + (destination.folder ?? "")
  }

  /// What VoiceOver says after the row's name.
  func value(_ catalog: InterfaceCatalog) -> String {
    failure ?? (count > 0 ? catalog.text("mailboxes.unread", count: count) : "")
  }
}

extension InterfaceCatalog {
  /// The line under a Profile in the Profile menu.
  func profileDetail(providers: [String], signIn: Bool, unread: Int) -> String {
    let joined = providers.dropFirst().reduce(providers.first ?? text("profiles.noMailboxes")) {
      text("profiles.connections", values: ["connections": $0, "provider": $1])
    }
    return text(
      signIn ? "profiles.detail_authorization" : "profiles.detail", count: unread,
      values: ["connections": joined])
  }

  /// What VoiceOver says for a Profile Switcher's value.
  func profileValue(_ name: String, icon: String?, color: String?) -> String {
    text(
      "profiles.appearanceValue",
      values: [
        "name": name, "icon": text("profiles.icons." + (icon ?? "firstLetter")),
        "color": text("profiles.colors." + (color ?? "graphite")),
      ])
  }
}

struct SidebarCalendar {
  let shown: Bool
  let open: () -> Void
  /// The Mac row's context menu.
  var openWindow: (() -> Void)?
  var openSettings: (() -> Void)?
}

/// The approved Mac and iPad frames' sidebar: Profile, Favorites, each mailbox and Saved Searches.
/// The footer and the inset glass come from the window.
struct SidebarList<Profile: View, Outbox: View>: View {
  let mailboxes: SidebarMailboxes
  let connections: [InboxConnection]
  var searches = [SavedSearch]()
  @Binding var collapsed: Set<String>
  let catalog: InterfaceCatalog
  var scale: CGFloat = 1
  let shows: (MailboxDestination) -> Bool
  let open: (MailboxDestination) -> Void
  /// The Calendar row, in the windows that have a calendar.
  var calendar: SidebarCalendar?
  @ViewBuilder let profile: Profile
  @ViewBuilder let outbox: Outbox
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type
  #if os(macOS)
    @FocusState private var focused: String?
  #endif
  @State private var position = ScrollPosition(edge: .top)

  private var colors: MailColors { MailColors(scheme: scheme) }
  /// iPad's rows and headers are 44pt targets that touch each other.
  private var touch: Bool { scale != 1 }
  private var text: MailType { touch ? .ipadList : .standard }
  private var lines: Int? { type.isAccessibilitySize ? nil : 1 }
  /// Keeps larger text off the edges of its row.
  private var rim: CGFloat { touch ? MailSpacing.xs : 0 }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        item("profile", profile.padding(.bottom, touch ? 0 : MailSpacing.xs))
        section("favorites", catalog.text("mailboxes.favorites")) {
          ForEach(mailboxes.favorites(connections, catalog: catalog)) { favorite in
            row(favorite)
            if favorite.destination == .pins, let calendar {
              row(
                "calendar", symbol: "calendar", title: catalog.text("calendar.title"),
                active: calendar.shown, open: calendar.open
              )
              .contextMenu {
                Group {
                  if let openWindow = calendar.openWindow {
                    Button(
                      catalog.text("calendar.openInNewWindow"), systemImage: "square.stack",
                      action: openWindow)
                  }
                  if let openSettings = calendar.openSettings {
                    Divider()
                    Button(
                      catalog.text("calendar.openSettings"), systemImage: "gearshape",
                      action: openSettings)
                  }
                }
                // A tinted symbol would stay dark on the highlighted item.
                .labelStyle(.titleAndIcon).tint(Color?.none)
              }
            }
            if favorite.destination == .unified(.sent) { item("outbox", outbox) }
          }
        }
        ForEach(mailboxes.sections(connections, catalog: catalog)) { mailbox in
          section(mailbox.id, mailbox.title, largest: .accessibility1) {
            ForEach(mailbox.rows) { row($0) }
          }
        }
        if !searches.isEmpty {
          section("saved-searches", catalog.text("savedSearches.heading")) {
            ForEach(searches, id: \.id) { search in
              row(
                SidebarRow(
                  destination: .search(search), symbol: "magnifyingglass", title: search.name))
            }
          }
        }
      }
      .font(text.body).foregroundStyle(colors.primary)
      .scrollTargetLayout()
      .padding(.horizontal, MailSpacing.s + MailSpacing.s * scale)
    }
    .scrollPosition($position)
    #if os(macOS)
      // Moving the focus does not scroll by itself.
      .onChange(of: focused) { if let focused { position.scrollTo(id: focused) } }
    #endif
  }

  /// A part of the list that scrolls into view, on the Mac also when it takes the focus.
  private func item(_ id: String, _ content: some View) -> some View {
    content.id(id)
      #if os(macOS)
        // On iPad this made SwiftUI redraw the list for seconds at launch (#4961).
        .focused($focused, equals: id)
      #endif
  }

  @ViewBuilder private func section<Rows: View>(
    _ key: String, _ title: String, largest: DynamicTypeSize = .accessibility3,
    @ViewBuilder rows: () -> Rows
  ) -> some View {
    let hidden = collapsed.contains(key)
    let header = Button {
      collapsed.formSymmetricDifference([key])
    } label: {
      HStack(spacing: 6) {
        // An address shrinks to a line of its own before it breaks.
        Text(title).lineLimit(type.isAccessibilitySize ? 2 : 1).truncationMode(.middle)
          .minimumScaleFactor(type.isAccessibilitySize ? 0.6 : 1)
          // The frames' line height for an address of two lines.
          .lineHeight(
            touch && largest == .accessibility1 && type.isAccessibilitySize
              ? .multiple(factor: 27 / 23) : nil)
        Spacer(minLength: 0)
        Image(systemName: hidden ? "chevron.right" : "chevron.down")
          .font(.system(size: touch ? 8 * scale : 10)).frame(width: touch ? nil : 12)
          .accessibilityHidden(true)
      }
      .font(text.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
      .padding(.horizontal, MailSpacing.s * scale).padding(.bottom, touch ? rim : 5).padding(
        .top, rim
      )
      .frame(
        maxWidth: .infinity, minHeight: touch ? 44 : 30,
        alignment: touch ? .leading : .bottomLeading
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .dynamicTypeSize(...largest)
    // A button, so VoiceOver lists the disclosure with the controls.
    .accessibilityLabel(title)
    .accessibilityValue(hidden ? catalog.text("mailboxes.collapsed") : "")
    item(key, header)
    if !hidden { rows() }
  }

  private func row(_ row: SidebarRow) -> some View {
    self.row(
      row.id, symbol: row.symbol, title: row.title, active: shows(row.destination),
      count: row.count, failed: row.failure != nil, label: row.label, value: row.value(catalog)
    ) { open(row.destination) }
  }

  private func row(
    _ id: String, symbol: String, title: String, active: Bool, count: Int = 0,
    failed: Bool = false, label: String? = nil, value: String = "", open: @escaping () -> Void
  ) -> some View {
    let button = Button(action: open) {
      HStack(spacing: MailSpacing.s * scale) {
        SidebarSymbol(name: symbol, scale: scale)
          .foregroundStyle(colors.ink)
        Text(title).fontWeight(active ? .semibold : .regular).lineLimit(lines)
        Spacer(minLength: 0)
        SidebarCount(count: count, failed: failed, catalog: catalog, colors: colors)
          .foregroundStyle(colors.secondary)
          .dynamicTypeSize(...DynamicTypeSize.accessibility2)
      }
      .padding(.horizontal, MailSpacing.s * scale).padding(.vertical, rim)
      .frame(maxWidth: .infinity, minHeight: touch ? 44 : 28, alignment: .leading)
      .background(
        active ? colors.selection : .clear, in: .rect(cornerRadius: MailRadius.control * scale)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label ?? title)
    .accessibilityValue(value)
    .accessibilityAddTraits(active ? .isSelected : [])
    // A menu or the Command Palette can choose a row that is scrolled away.
    return item(id, button).onChange(of: active) { if active { position.scrollTo(id: id) } }
  }
}

/// A row's symbol, which keeps its size while the text grows.
struct SidebarSymbol: View {
  let name: String
  let scale: CGFloat

  var body: some View {
    Image(systemName: name).frame(width: 16 * scale).dynamicTypeSize(.large)
      .accessibilityHidden(true)
  }
}

/// A row's unread mail, or the mark of a folder whose last read failed.
struct SidebarCount: View {
  let count: Int
  let failed: Bool
  let catalog: InterfaceCatalog
  let colors: MailColors

  var body: some View {
    if failed {
      Image(systemName: "exclamationmark.triangle").foregroundStyle(colors.warning)
        .accessibilityHidden(true)
    } else if count > 0 {
      Text(count.formatted(.number.locale(catalog.locale))).accessibilityHidden(true)
    }
  }
}

public struct ProfileAvatar: View {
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
    // The Mac's avatars keep one symbol size. The larger ones of iPhone and iPad scale it.
    let scale = max(1, size / 24)
    Group {
      if let symbol = Self.symbols[icon ?? ""] {
        Image(systemName: symbol).symbolRenderingMode(.monochrome)
          .font(.system(size: 10 * scale)).accessibilityHidden(true)
      } else {
        Text(String(name.prefix(1)).uppercased())
          .font(.system(size: 11 * scale, weight: .semibold)).accessibilityHidden(true)
      }
    }.foregroundStyle(MailColors.brandOnDeep).frame(width: size, height: size)
      .background(MailColors(scheme: scheme).profile(color ?? "graphite"), in: Circle())
  }
}
