#if os(macOS)
  import MailEngine
  import SwiftUI

  extension MailView.Role {
    var titleKey: String {
      switch self {
      case .sent: "mailboxes.sent"
      case .archive: "mailboxes.archive"
      case .all: "mailboxes.allMail"
      case .spam: "mailboxes.spam"
      case .trash: "mailboxes.trash"
      }
    }

    /// English, for a window without a catalog.
    var fallback: String {
      switch self {
      case .sent: "Sent"
      case .archive: "Archive"
      case .all: "All Mail"
      case .spam: "Spam"
      case .trash: "Trash"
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

  extension MacInbox {
    private func text(_ key: String, _ fallback: String) -> String {
      outgoing?.catalog.text(key) ?? fallback
    }

    private func address(_ index: Int) -> String { connections[index].address }

    private func folderName(_ index: Int, _ folder: String) -> String {
      if folder == "ARCHIVED" { return text("mailboxes.archive", "Archive") }
      let id = connections[index].workers.first?.scope.connection.id ?? ""
      return folders[id]?.first { $0.id == folder }?.name ?? folder
    }

    /// The list's title for the window's destination.
    var title: String {
      switch destination {
      case .allInboxes: text("inbox.allInboxes", "All Inboxes")
      case .pins: text("mailboxes.pins", "Pins")
      case .unified(let role): text(role.titleKey, role.fallback)
      case .mailbox(let index, let folder):
        folder.map { folderName(index, $0) } ?? text("inbox.title", "Inbox")
      case .search(let saved): saved.name
      }
    }

    func sidebar(colors: MailColors) -> some View {
      MacSidebar(inbox: self, colors: colors)
    }

    fileprivate func open(_ next: Destination) { go(next) }

    fileprivate func shows(_ candidate: Destination) -> Bool {
      outgoing?.folder == nil && destination == candidate
    }

    fileprivate var inboxUnread: Int {
      connections.dropFirst().reduce(0) { total, connection in
        total + (connection.workers.first.flatMap { unread[$0.scope.connection.id] } ?? 0)
      }
    }

    fileprivate func mailboxSections() -> [(key: String, title: String, rows: [SidebarRow])] {
      connections.indices.dropFirst().compactMap { index in
        guard let worker = connections[index].workers.first else { return nil }
        let id = worker.scope.connection.id
        let provider = text("mailProviders." + worker.provider, "")
        let name = address(index)
        var rows = [
          SidebarRow(
            destination: .mailbox(index, folder: nil), symbol: "tray",
            title: text("inbox.title", "Inbox"), count: unread[id] ?? 0)
        ]
        rows += (folders[id] ?? []).map {
          SidebarRow(destination: .mailbox(index, folder: $0.id), symbol: "folder", title: $0.name)
        }
        if worker.hasGmailArchive {
          rows.append(
            SidebarRow(
              destination: .mailbox(index, folder: "ARCHIVED"), symbol: "archivebox",
              title: text("mailboxes.archive", "Archive")))
        }
        let label = { (row: String) in
          self.outgoing?.catalog.text(
            "inbox.rowLabel_mailbox", values: ["row": row, "mailbox": name]) ?? row
        }
        return (
          "mailbox:" + id, provider.isEmpty ? name : provider + " · " + name,
          rows.map { $0.labeled(label($0.title)) }
        )
      }
    }
  }

  private struct SidebarRow: Identifiable {
    let destination: MacInbox.Destination
    let symbol, title: String
    var count = 0
    var label: String?
    var id: String { symbol + "/" + title + "/\(destination.index)/" + (destination.folder ?? "") }

    func labeled(_ text: String) -> Self {
      var copy = self
      copy.label = text
      return copy
    }
  }

  /// The approved frames' sidebar: Profile, Favorites, each mailbox and Saved Searches. The
  /// footer and the window's inset glass come from the split view.
  private struct MacSidebar: View {
    let inbox: MacInbox
    let colors: MailColors

    private var catalog: InterfaceCatalog? { inbox.outgoing?.catalog }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          inbox.profileMenu(colors: colors).padding(.bottom, 4)
          section("favorites", catalog?.text("mailboxes.favorites") ?? "Favorites") {
            row(
              SidebarRow(
                destination: .allInboxes, symbol: "tray.2",
                title: catalog?.text("inbox.allInboxes") ?? "All Inboxes",
                count: inbox.inboxUnread))
            row(
              SidebarRow(
                destination: .pins, symbol: "pin",
                title: catalog?.text("mailboxes.pins") ?? "Pins"))
            ForEach([MailView.Role.sent, .archive, .all, .spam, .trash], id: \.self) { role in
              row(
                SidebarRow(
                  destination: .unified(role), symbol: role.symbol,
                  title: catalog?.text(role.titleKey) ?? role.fallback))
            }
          }
          ForEach(inbox.mailboxSections(), id: \.key) { mailbox in
            section(mailbox.key, mailbox.title) {
              ForEach(mailbox.rows) { row($0) }
            }
          }
          if !inbox.searches.isEmpty {
            section("saved-searches", catalog?.text("savedSearches.heading") ?? "Saved Searches") {
              ForEach(inbox.searches, id: \.id) { search in
                row(
                  SidebarRow(
                    destination: .search(search), symbol: "magnifyingglass", title: search.name))
              }
            }
          }
        }
        .font(.body).foregroundStyle(colors.primary).padding(.horizontal, 16)
      }
    }

    @ViewBuilder private func section<Rows: View>(
      _ key: String, _ title: String, @ViewBuilder rows: () -> Rows
    ) -> some View {
      let collapsed = inbox.collapsed.contains(key)
      Button {
        if collapsed { inbox.collapsed.remove(key) } else { inbox.collapsed.insert(key) }
      } label: {
        HStack(spacing: 6) {
          Text(title).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          Image(systemName: collapsed ? "chevron.right" : "chevron.down")
            .font(.system(size: 10)).frame(width: 12).accessibilityHidden(true)
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
        .padding(.horizontal, 8).padding(.bottom, 5)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .bottomLeading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // A button, so VoiceOver lists the disclosure with the controls.
      .accessibilityLabel(title)
      .accessibilityValue(collapsed ? catalog?.text("mailboxes.collapsed") ?? "Collapsed" : "")
      if !collapsed { rows() }
    }

    private func row(_ row: SidebarRow) -> some View {
      let active = inbox.shows(row.destination)
      return Button {
        inbox.open(row.destination)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: row.symbol).font(.system(size: 13)).frame(width: 16)
            .foregroundStyle(colors.ink).accessibilityHidden(true)
          Text(row.title).fontWeight(active ? .semibold : .regular).lineLimit(1)
          Spacer(minLength: 0)
          if row.count > 0 {
            Text(row.count.formatted()).foregroundStyle(colors.secondary)
              .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(active ? colors.selection : .clear, in: .rect(cornerRadius: 6))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(row.label ?? row.title)
      .accessibilityValue(
        row.count > 0 ? catalog?.text("mailboxes.unread", count: row.count) ?? "" : ""
      )
      .accessibilityAddTraits(active ? .isSelected : [])
    }
  }
#endif
