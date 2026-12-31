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
        CalendarFreshness(page: page, days: [page.day]).font(.caption.weight(.medium))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, MailSpacing.l).padding(.top, MailSpacing.m).padding(.bottom, 19)
          .background(colors.content)
      }
      .foregroundStyle(colors.primary).background(colors.content.ignoresSafeArea())
      .navigationSplitViewColumnWidth(220)
      .toolbar {
        // Without an item of its own, this column's part of the toolbar takes the day's title.
        ToolbarItem(placement: .navigation) {
          Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
        }
        .sharedBackgroundVisibility(.hidden)
      }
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
          ToolbarItem {
            Text(page.monthTitle).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
              .padding(.leading, MailSpacing.m)
          }
          .sharedBackgroundVisibility(.hidden)
          ToolbarSpacer(.flexible)
          ToolbarItemGroup { DayStep(page: page) }
          ToolbarSpacer(.fixed)
          ToolbarItem {
            Button {
              page.day = page.today
            } label: {
              Text(page.catalog.text("calendar.today")).fontWeight(.regular).frame(minWidth: 58)
            }
          }
        }
    }
  }
#endif
