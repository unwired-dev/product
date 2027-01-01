#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  extension MacInbox {
    /// The list's title for the window's destination.
    var title: String { mailboxes.title(destination, catalog: catalog) }

    func sidebar(colors: MailColors) -> some View {
      SidebarList(
        mailboxes: mailboxes, connections: Array(connections.dropFirst()), searches: searches,
        collapsed: Binding(get: { self.collapsed }, set: { self.collapsed = $0 }),
        catalog: catalog, shows: { !self.coversMail && self.destination == $0 },
        open: { self.go($0) },
        calendar: calendar.map { _ in
          SidebarCalendar(
            shown: showsCalendar, open: { self.showCalendar() },
            openWindow: { self.openCalendar() }, openSettings: { self.calendarSettings() })
        }, profile: { profileMenu(colors: colors) },
        outbox: { outgoing?.outboxRow(colors: colors) }
      )
      // Keeps the last row and its focus ring off the footer.
      .contentMargins(.bottom, MailSpacing.xs, for: .scrollContent)
      // Tab goes through every row before the footer, also the rows scrolled away.
      .focusSection()
    }
  }
#endif
