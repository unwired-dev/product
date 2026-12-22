#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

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

  extension MacInbox {
    private func folderName(_ mailbox: MailboxScope, _ folder: String) -> String {
      if folder == "ARCHIVED" { return catalog.text("mailboxes.archive") }
      return folders[mailbox.connection.id]?.first { $0.id == folder }?.name ?? folder
    }

    /// The list's title for the window's destination.
    var title: String {
      switch destination {
      case .allInboxes: catalog.text("inbox.allInboxes")
      case .pins: catalog.text("mailboxes.pins")
      case .unified(let role): catalog.text(role.titleKey)
      case .mailbox(let mailbox, let folder):
        folder.map { folderName(mailbox, $0) } ?? catalog.text("inbox.title")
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
        total + (connection.workers.first.flatMap { unread[$0.scope.connection.id]?["INBOX"] } ?? 0)
      }
    }

    fileprivate func mailboxSections() -> [(key: String, title: String, rows: [SidebarRow])] {
      connections.dropFirst().compactMap { connection in
        guard let worker = connection.workers.first else { return nil }
        let mailbox = worker.scope
        let id = mailbox.connection.id
        let name = connection.address
        let counts = unread[id] ?? [:]
        var rows = [
          SidebarRow(
            destination: .mailbox(mailbox, folder: nil), symbol: "tray",
            title: catalog.text("inbox.title"), count: counts["INBOX"] ?? 0)
        ]
        rows += (folders[id] ?? []).map { folder in
          // As in the React Native sidebar, a failed read names the folder, or the view and provider.
          let failure =
            failedFolders[id]?.contains(folder.id) != true
            ? nil
            : worker.provider == "imap"
              ? catalog.text("imap.foldersUnavailable")
              : catalog.text(
                "mailboxes.viewUnavailable",
                values: [
                  "view": folder.name, "provider": catalog.text("mailProviders." + worker.provider),
                ])
          return SidebarRow(
            destination: .mailbox(mailbox, folder: folder.id), symbol: "folder", title: folder.name,
            count: counts[folder.id] ?? 0, failure: failure)
        }
        if worker.hasGmailArchive {
          rows.append(
            SidebarRow(
              destination: .mailbox(mailbox, folder: "ARCHIVED"), symbol: "archivebox",
              title: catalog.text("mailboxes.archive")))
        }
        let label = { (row: String) in
          self.catalog.text("inbox.rowLabel_mailbox", values: ["row": row, "mailbox": name])
        }
        return (
          "mailbox:" + id.rawValue,
          title(of: mailbox) ?? name,
          rows.map { $0.labeled(label($0.title)) }
        )
      }
    }
  }

  private struct SidebarRow: Identifiable {
    let destination: MacInbox.Destination
    let symbol, title: String
    var count = 0
    /// A failed read, shown in place of the count.
    var failure: String?
    var label: String?
    var id: String {
      let mailbox = destination.scope?.connection.id.rawValue ?? ""
      return symbol + "/" + title + "/" + mailbox + "/" + (destination.folder ?? "")
    }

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

    private var catalog: InterfaceCatalog { inbox.catalog }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          inbox.profileMenu(colors: colors).padding(.bottom, MailSpacing.xs)
          section("favorites", catalog.text("mailboxes.favorites")) {
            row(
              SidebarRow(
                destination: .allInboxes, symbol: "tray.2",
                title: catalog.text("inbox.allInboxes"),
                count: inbox.inboxUnread))
            row(
              SidebarRow(
                destination: .pins, symbol: "pin",
                title: catalog.text("mailboxes.pins")))
            ForEach([MailboxSelection.Role.sent, .archive, .all, .spam, .trash], id: \.self) {
              role in
              row(
                SidebarRow(
                  destination: .unified(role), symbol: role.symbol,
                  title: catalog.text(role.titleKey)))
              if role == .sent { inbox.outgoing?.outboxRow(colors: colors) }
            }
          }
          ForEach(inbox.mailboxSections(), id: \.key) { mailbox in
            section(mailbox.key, mailbox.title) {
              ForEach(mailbox.rows) { row($0) }
            }
          }
          if !inbox.searches.isEmpty {
            section("saved-searches", catalog.text("savedSearches.heading")) {
              ForEach(inbox.searches, id: \.id) { search in
                row(
                  SidebarRow(
                    destination: .search(search), symbol: "magnifyingglass", title: search.name))
              }
            }
          }
        }
        .font(.body).foregroundStyle(colors.primary).padding(.horizontal, MailSpacing.l)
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
        .padding(.horizontal, MailSpacing.s).padding(.bottom, 5)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .bottomLeading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // A button, so VoiceOver lists the disclosure with the controls.
      .accessibilityLabel(title)
      .accessibilityValue(collapsed ? catalog.text("mailboxes.collapsed") : "")
      if !collapsed { rows() }
    }

    private func row(_ row: SidebarRow) -> some View {
      let active = inbox.shows(row.destination)
      return Button {
        inbox.open(row.destination)
      } label: {
        HStack(spacing: MailSpacing.s) {
          Image(systemName: row.symbol).font(.system(size: 13)).frame(width: 16)
            .foregroundStyle(colors.ink).accessibilityHidden(true)
          Text(row.title).fontWeight(active ? .semibold : .regular).lineLimit(1)
          Spacer(minLength: 0)
          if row.failure != nil {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 13))
              .foregroundStyle(colors.warning).accessibilityHidden(true)
          } else if row.count > 0 {
            Text(row.count.formatted(.number.locale(catalog.locale))).foregroundStyle(
              colors.secondary
            )
            .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, MailSpacing.s)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(active ? colors.selection : .clear, in: .rect(cornerRadius: MailRadius.control))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(row.label ?? row.title)
      .accessibilityValue(
        row.failure ?? (row.count > 0 ? catalog.text("mailboxes.unread", count: row.count) : "")
      )
      .accessibilityAddTraits(active ? .isSelected : [])
    }
  }
#endif
