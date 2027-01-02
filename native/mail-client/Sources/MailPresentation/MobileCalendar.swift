#if os(iOS)
  import MailDomain
  import SwiftUI

  /// iPhone's Calendar page: a week to choose a day from, and what the rest of that week holds.
  struct MobileCalendar: View {
    @Bindable var page: CalendarPage
    /// The bar's inset does not reach into the navigation stack.
    let end: CGFloat
    @State private var choosing = false
    @Environment(\.colorScheme) private var scheme

    private var colors: MailColors { MailColors(scheme: scheme) }
    private var catalog: InterfaceCatalog { page.catalog }

    var body: some View {
      VStack(spacing: 0) {
        if page.content == .events {
          month
          WeekStrip(page: page)
          agenda
        } else {
          CalendarPane(page: page) { CalendarMessage(page: page) { choosing = true } }
        }
      }
      .foregroundStyle(colors.primary).background(colors.content.ignoresSafeArea())
      .navigationTitle(catalog.text("calendar.title")).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          MobileAccountTitle(catalog.text("calendar.title"))
        }
        if !page.sources.isEmpty {
          ToolbarItem(placement: .primaryAction) {
            Button(catalog.text("calendar.calendars"), systemImage: "checklist") {
              choosing = true
            }
            .topBarGlass()
          }
        }
        if page.offersNewEvent {
          ToolbarSpacer(.fixed, placement: .primaryAction)
          ToolbarItem(placement: .primaryAction) {
            Button(
              catalog.text("calendar.newEvent.title"), systemImage: "plus", action: page.compose
            )
            .topBarGlass()
          }
        }
      }
      .sheet(isPresented: $choosing) { calendars }
      .sheet(
        isPresented: Binding(get: { page.opened != nil }, set: { if !$0 { page.open = nil } })
      ) {
        if let opened = page.opened { details(opened) }
      }
    }

    /// The shown month, and the way back to the present day.
    private var month: some View {
      HStack(spacing: MailSpacing.s) {
        Text(page.monthTitle).font(.headline).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        if page.day != page.today {
          Button {
            page.day = page.today
          } label: {
            Text(catalog.text("calendar.today")).frame(minHeight: 44).contentShape(.rect)
          }
          .buttonStyle(.plain)
        }
      }
      .frame(minHeight: 44).padding(.horizontal, MailSpacing.l)
    }

    private var agenda: some View {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          CalendarNotices(page: page, notices: page.notices(on: page.agenda)).padding(
            .top, MailSpacing.s)
          if let loading = page.loading(on: page.agenda) {
            Text(loading).font(.footnote).foregroundStyle(colors.secondary)
              .padding(.vertical, MailSpacing.s)
          }
          ForEach(page.agenda, id: \.self) { day in
            let events = page.events(on: day)
            // The chosen day answers even when it is free.
            if day == page.day || !events.isEmpty {
              heading(day)
              if events.isEmpty {
                Text(page.emptyDay).foregroundStyle(colors.secondary)
                  .padding(.horizontal, MailSpacing.l)
                  .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                  .background(colors.quiet, in: .rect(cornerRadius: MailRadius.profileSwitcher))
              } else {
                group(events, on: day)
              }
            }
          }
          CalendarFreshness(page: page, days: page.agenda).font(.footnote).padding(
            .top, MailSpacing.l)
        }
        .padding(.horizontal, MailSpacing.l).padding(.bottom, end + MailSpacing.l)
      }
      .refreshable { await page.refresh() }
    }

    private func heading(_ day: CalendarDate) -> some View {
      let date = page.format(day) { $0.weekday(.wide).month(.abbreviated).day() }
      return Text(
        day == page.today ? catalog.text("calendar.todayDate", values: ["date": date]) : date
      )
      .font(.subheadline.weight(.semibold)).padding(.top, MailSpacing.m)
      .padding(.bottom, MailSpacing.m).accessibilityAddTraits(.isHeader)
    }

    private func group(_ events: [CalendarEvent], on day: CalendarDate) -> some View {
      VStack(spacing: 0) {
        ForEach(events) { event in
          if event.id != events.first?.id {
            colors.separator.frame(height: 1)
          }
          Button {
            page.open = event.id
          } label: {
            HStack(spacing: MailSpacing.m) {
              RoundedRectangle(cornerRadius: 2).fill(page.calendar(of: event)?.tint ?? .gray)
                .frame(width: 4).padding(.vertical, MailSpacing.m)
              VStack(alignment: .leading, spacing: 1) {
                Text(page.title(event)).lineLimit(2)
                Text(page.time(event, on: day)).font(.subheadline).foregroundStyle(colors.secondary)
              }
              .padding(.vertical, MailSpacing.s)
              Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading).padding(.horizontal, MailSpacing.l)
            .frame(minHeight: 62).fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
          }
          .buttonStyle(.plain).accessibilityLabel(page.spoken(event, on: day))
        }
      }
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.profileSwitcher))
    }

    private var calendars: some View {
      CalendarSheet(title: catalog.text("calendar.calendars"), catalog: catalog) {
        CalendarSources(page: page, scale: MailScale.ipadList)
        CalendarFreshness(page: page, days: page.agenda).font(.caption.weight(.medium))
      }
    }

    private func details(_ event: CalendarEvent) -> some View {
      CalendarSheet(title: page.title(event), catalog: catalog) {
        EventDetails(page: page, event: event, titled: false)
      }
    }
  }

  /// A sheet as high as its content, with Close beside its title.
  private struct CalendarSheet<Content: View>: View {
    let title: String
    let catalog: InterfaceCatalog
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: MailSpacing.l) {
          Text(title).font(.headline).multilineTextAlignment(.center)
            .padding(.horizontal, 52).frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityAddTraits(.isHeader)
            .overlay(alignment: .topLeading) {
              Button {
                dismiss()
              } label: {
                GlassSymbol(symbol: "xmark", diameter: 44)
              }
              .buttonStyle(.plain).accessibilityLabel(catalog.text("calendar.close"))
            }
          content
        }
        .padding(MailSpacing.l).padding(.top, 13)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .foregroundStyle(MailColors(scheme: scheme).primary)
      .presentationDetents(height > 0 ? [.height(height)] : [.medium])
      .calendarSheet(MailColors(scheme: scheme))
    }
  }

  /// Weeks to swipe through. The day keeps its weekday in the week that a swipe reaches.
  private struct WeekStrip: View {
    @Bindable var page: CalendarPage
    /// Two years on either side of today, or as far as the shown day.
    private var weeks: ClosedRange<Int> { min(-104, current - 1)...max(104, current + 1) }
    @State private var shown: Int?
    @Environment(\.colorScheme) private var scheme

    /// The shown day's week, counted from the present one.
    private var current: Int {
      let days = page.calendar.dateComponents(
        [.day], from: page.date(page.days(inWeekOf: page.today)[0]),
        to: page.date(page.days(inWeekOf: page.day)[0])
      ).day
      return (days ?? 0) / 7
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(Array(weeks), id: \.self) { week in
            HStack(spacing: 0) {
              ForEach(page.days(inWeekOf: page.day(week * 7, from: page.today)), id: \.self) {
                cell($0, colors: colors)
              }
            }
            .padding(.horizontal, MailSpacing.l).containerRelativeFrame(.horizontal)
          }
        }
        .scrollTargetLayout()
      }
      .scrollTargetBehavior(.paging).scrollIndicators(.hidden).scrollPosition(id: $shown)
      .frame(height: 54)
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
      .onChange(of: current, initial: true) {
        if shown != current { shown = current }
      }
      .onScrollPhaseChange { _, phase in
        guard phase == .idle, let shown, shown != current else { return }
        page.day = page.day((shown - current) * 7, from: page.day)
      }
    }

    private func cell(_ day: CalendarDate, colors: MailColors) -> some View {
      let selected = day == page.day
      return Button {
        page.day = day
      } label: {
        VStack(spacing: 2) {
          Text(page.format(day) { $0.weekday(.narrow) }).font(.footnote.weight(.semibold))
            .foregroundStyle(colors.secondary)
          Text(page.format(day) { $0.day() }).font(.body.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
            .frame(width: 34, height: 34)
            .background { DayMark(selected: selected, today: day == page.today, colors: colors) }
        }
        .frame(maxWidth: .infinity).contentShape(.rect)
      }
      .buttonStyle(.plain).accessibilityLabel(page.spoken(day))
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }

  /// iPad's day, beside Mailboxes.
  struct PadCalendar: View {
    @Bindable var page: CalendarPage
    /// Brings Mailboxes back. Nil while they show.
    let showSidebar: (() -> Void)?
    @State private var choosing = false
    @Environment(\.colorScheme) private var scheme
    @Environment(MobileScene.self) private var scene: MobileScene?

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let catalog = page.catalog
      VStack(spacing: MailSpacing.s) {
        HStack(spacing: MailSpacing.m) {
          if let showSidebar {
            Button(action: showSidebar) {
              Label(catalog.text("native.showSidebar"), systemImage: "sidebar.leading")
                .labelStyle(.iconOnly).frame(width: 46, height: 41)
                .touchTarget(width: 46, height: 41)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
          }
          Button {
            choosing = true
          } label: {
            Label(catalog.text("calendar.showCalendars"), systemImage: "calendar")
              .labelStyle(.iconOnly).frame(width: 46, height: 41)
              .touchTarget(width: 46, height: 41)
          }
          .glassEffect(.regular.interactive(), in: .capsule)
          .popover(isPresented: $choosing) {
            calendars.background { ArrowlessPopover(above: false, gap: 10) }
          }
          Text(page.monthTitle).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
            // The swipe's 44pt target leaves the row as high as its buttons.
            .commandHeader(scene).frame(height: 41)
          Spacer(minLength: 0)
          HStack(spacing: 0) {
            Button(catalog.text("calendar.previousDay"), systemImage: "chevron.left") {
              page.day = page.day(-1, from: page.day)
            }
            Button(catalog.text("calendar.nextDay"), systemImage: "chevron.right") {
              page.day = page.day(1, from: page.day)
            }
          }
          .labelStyle(StepLabel()).glassEffect(.regular.interactive(), in: .capsule)
          Button {
            page.day = page.today
          } label: {
            Text(catalog.text("calendar.today")).font(.subheadline)
              .padding(.horizontal, MailSpacing.xl).frame(minHeight: 41).touchTarget(height: 41)
          }
          .glassEffect(.regular.interactive(), in: .capsule)
          if page.offersNewEvent {
            Button(action: page.compose) {
              Label(catalog.text("calendar.newEvent.title"), systemImage: "plus")
                .labelStyle(.iconOnly).frame(width: 46, height: 41)
                .touchTarget(width: 46, height: 41)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
          }
        }
        .buttonStyle(.plain).padding(.horizontal, MailSpacing.l).padding(.top, MailSpacing.l)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        CalendarDay(page: page, scale: MailScale.ipadList) { choosing = true }
      }
      .foregroundStyle(colors.primary).background(colors.content.ignoresSafeArea())
      .toolbarVisibility(.hidden, for: .navigationBar)
    }

    private var calendars: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: MailSpacing.s) {
          Text(page.catalog.text("calendar.calendars")).font(.headline)
            .accessibilityAddTraits(.isHeader)
          MiniMonth(page: page, scale: MailScale.ipadList)
          CalendarSources(page: page, scale: MailScale.ipadList).padding(.vertical, MailSpacing.m)
          CalendarFreshness(page: page, days: [page.day]).font(.caption.weight(.medium))
        }
        .padding([.horizontal, .bottom], MailSpacing.l).padding(.top, 14)
      }
      .scrollBounceBehavior(.basedOnSize).frame(width: 340).frame(maxHeight: 640)
      .foregroundStyle(MailColors(scheme: scheme).primary)
    }

    private struct StepLabel: LabelStyle {
      func makeBody(configuration: Configuration) -> some View {
        // A bare icon would leave VoiceOver without the button's name.
        Label(configuration).labelStyle(.iconOnly).font(.subheadline.weight(.semibold))
          .frame(width: 44, height: 41).touchTarget(height: 41)
      }
    }
  }
#endif
