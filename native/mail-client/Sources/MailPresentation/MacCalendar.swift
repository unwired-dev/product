#if os(macOS)
  import MailDomain
  import SwiftUI

  /// The calendar column in the list's place: the month and each account's calendars.
  struct MacCalendarColumn: View {
    let page: CalendarPage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      ScrollView {
        VStack(alignment: .leading, spacing: MailSpacing.xxl) {
          MiniMonth(page: page)
          CalendarSources(page: page)
        }
        .padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.xs)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        CalendarFreshness(page: page).font(.caption.weight(.medium))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.m)
          .background(colors.content)
      }
      .foregroundStyle(colors.primary).background(colors.content.ignoresSafeArea())
      .navigationSplitViewColumnWidth(220)
    }
  }

  /// The day in the reader's place.
  struct MacCalendarDay: View {
    let page: CalendarPage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      CalendarDay(page: page, choose: nil)
        .foregroundStyle(colors.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.content.ignoresSafeArea())
        .toolbar {
          ToolbarItem(placement: .navigation) {
            Text(page.monthTitle).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
              .padding(.leading, MailSpacing.s)
          }
          .sharedBackgroundVisibility(.hidden)
          ToolbarItemGroup(placement: .primaryAction) { DayStep(page: page) }
          ToolbarSpacer(.fixed, placement: .primaryAction)
          ToolbarItem(placement: .primaryAction) {
            Button(page.catalog.text("calendar.today")) { page.day = page.today }
          }
        }
    }
  }
#endif
