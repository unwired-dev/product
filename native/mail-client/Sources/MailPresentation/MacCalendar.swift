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
        CalendarFreshness(page: page, days: page.shownDays, splits: true).font(
          .caption.weight(.medium)
        )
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

  /// The week or the day in the reader's place.
  struct MacCalendarDay: View {
    @Bindable var page: CalendarPage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      CalendarDay(page: page, choose: nil)
        .foregroundStyle(colors.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.content.ignoresSafeArea())
        .onReceive(
          NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)
        ) { _ in page.beginDay() }
        .toolbar {
          ToolbarItem {
            Text(page.monthTitle).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
              .padding(.leading, MailSpacing.m)
          }
          .sharedBackgroundVisibility(.hidden)
          ToolbarSpacer(.flexible)
          ToolbarItem {
            Text(page.zoneTitle).padding(.horizontal, 19)
              .accessibilityLabel(
                page.catalog.text("calendar.timeZoneLabel", values: ["zone": page.zoneTitle]))
          }
          ToolbarSpacer(.fixed)
          ToolbarItem {
            Picker(page.catalog.text("calendar.layout"), selection: $page.layout) {
              Text(page.catalog.text("calendar.day")).tag(CalendarPage.Layout.day)
              Text(page.catalog.text("calendar.week")).tag(CalendarPage.Layout.week)
            }
            .pickerStyle(.segmented).labelsHidden()
          }
          ToolbarSpacer(.fixed)
          ToolbarItem {
            Button {
              page.day = page.today
            } label: {
              Text(page.catalog.text("calendar.today")).fontWeight(.regular).frame(minWidth: 58)
            }
          }
          if page.offersNewEvent {
            ToolbarSpacer(.fixed)
            ToolbarItem {
              Button(
                page.catalog.text("calendar.newEvent.title"), systemImage: "plus",
                action: page.compose)
            }
          }
        }
    }
  }
#endif
