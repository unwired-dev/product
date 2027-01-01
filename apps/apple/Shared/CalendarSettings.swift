#if REGISTRATION || PILOT_TESTING || os(macOS)
  import MailDomain
  import MailPresentation
  import SwiftUI

  /// Each Mail Profile's calendars, which only that Profile reads.
  struct CalendarSettings: View {
    struct Profile: Identifiable {
      let id, name: String
      /// The Google address that sign-in suggests.
      let address: String?
      /// False where nothing opens the Profile's calendar until it has a mailbox.
      var opens = true
    }
    let calendars: Calendars
    let profiles: [Profile]
    let catalog: InterfaceCatalog
    let regular: Bool
    let present: CalendarSignIn

    var body: some View {
      ForEach(profiles) { profile in
        ProfileCalendars(
          page: CalendarPage(
            calendars, profile: profile.id, name: { profile.name }, suggesting: profile.address,
            catalog: catalog, showsEvents: false, present: present),
          title: profiles.count > 1 ? profile.name : catalog.text("calendar.calendars"),
          note: profile.opens
            ? nil : catalog.text("calendar.noMailbox", values: ["profile": profile.name]),
          catalog: catalog, regular: regular
        )
        .id([profile.id, profile.name])
      }
    }
  }

  private struct ProfileCalendars: View {
    @State private var page: CalendarPage
    let title: String
    let note: String?
    let catalog: InterfaceCatalog
    let regular: Bool
    @Environment(\.colorScheme) private var scheme

    init(
      page: CalendarPage, title: String, note: String?, catalog: InterfaceCatalog, regular: Bool
    ) {
      _page = State(initialValue: page)
      self.title = title
      self.note = note
      self.catalog = catalog
      self.regular = regular
    }

    private var colors: MailColors { MailColors(scheme: scheme) }
    #if os(macOS)
      private let height: CGFloat = 40, rowHeight: CGFloat = 52, icon: CGFloat = 16
    #else
      private var height: CGFloat { regular ? 46 : 52 }
      private var rowHeight: CGFloat { regular ? 61 : 68 }
      private var icon: CGFloat { regular ? 20 : 24 }
    #endif

    var body: some View {
      Card(
        title: title, regular: regular,
        footer: note
          ?? catalog.text(
            page.sources.isEmpty ? "calendar.connectDetail" : "calendar.colors")
      ) {
        ForEach(page.sources) { source in
          ForEach(source.calendars) { calendar in
            row(calendar, in: source.connection)
            CardDivider()
          }
          if let notice = page.notices.first(where: { $0.id == source.id }) {
            attention(notice.title, notice.signIn ? "calendar.signIn" : "common.retry") {
              await page.resolve(notice)
            }
            CardDivider()
          }
          action(
            catalog.text(
              "calendar.disconnectAccount", values: ["address": source.connection.address]),
            color: colors.destructive
          ) { page.disconnecting = source.connection }
          CardDivider()
        }
        if page.unreadable {
          attention(catalog.text("calendar.unreadable"), "common.retry") { await page.refresh() }
        }
        // Without its accounts, the card cannot say that there are none.
        if !page.unreadable || !page.sources.isEmpty {
          if page.unreadable { CardDivider() }
          action(catalog.text("calendar.connect"), color: colors.ink) { page.connect() }
        }
      }
      .calendarPage(page)
    }

    private func row(_ calendar: PersonalCalendar, in connection: CalendarConnection) -> some View {
      Toggle(
        isOn: Binding(
          get: { page.isSelected(calendar.id) },
          set: { page.select(calendar.id, $0, in: connection) })
      ) {
        HStack(spacing: MailSpacing.m) {
          Image(systemName: "calendar").foregroundStyle(colors.ink).frame(width: icon)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(calendar.name)
            Text(catalog.source(calendar.account)).foregroundStyle(colors.secondary)
              #if os(macOS)
                .font(.subheadline)
              #else
                .font(.footnote)
              #endif
          }
          Spacer(minLength: 0)
        }
      }
      .toggleStyle(.switch)
      #if os(iOS)
        .tint(colors.accent)
      #else
        // The switch brightens its tint against the card.
        .tint(colors.accent.mix(with: .black, by: scheme == .light ? 0.125 : 0.02))
      #endif
      .padding(.vertical, MailSpacing.s).frame(minHeight: rowHeight)
    }

    private func attention(
      _ text: String, _ key: String, run: @escaping () async -> Void
    ) -> some View {
      HStack {
        Text(text).foregroundStyle(colors.warning)
        Spacer(minLength: MailSpacing.s)
        Button {
          Task { await run() }
        } label: {
          Text(catalog.text(key)).fontWeight(.semibold).foregroundStyle(colors.ink)
            .frame(minWidth: 44, minHeight: height, alignment: .trailing).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(page.isReading)
      }
      .frame(minHeight: height)
    }

    private func action(_ title: String, color: Color, run: @escaping () -> Void) -> some View {
      Button(action: run) {
        Text(title).foregroundStyle(color)
          .frame(maxWidth: .infinity, minHeight: height, alignment: .leading).contentShape(.rect)
      }
      .buttonStyle(.plain)
    }
  }
#endif
