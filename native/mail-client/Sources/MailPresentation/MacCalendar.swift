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

  /// Names the account that is missing from some days, where its height leaves it readable.
  private struct Gap: View {
    let text: String
    let width: CGFloat
    let colors: MailColors
    /// The place for a height that no event takes up, or that hides no event's title.
    let place: (_ height: CGFloat, _ besideTitles: Bool) -> CGFloat?
    @State private var height: CGFloat = 0

    var body: some View {
      let free = place(height, false)
      let top = free ?? place(height, true)
      // A narrow day gives its width to the text.
      let inset = min(MailSpacing.l, max(1, (width - 64) / 2))
      Text(text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
        .background {
          if free == nil {
            colors.content.overlay(colors.quiet)
              .padding(.vertical, -4).padding(.horizontal, -min(4, inset))
          }
        }
        .padding(.horizontal, inset).padding(.top, top ?? 0).opacity(top == nil ? 0 : 1)
    }
  }

  /// A week by the hour. Its days stand beside each other, so each hour is where clocks show it.
  struct WeekGrid: View {
    typealias Slot = CalendarWeek.Slot

    let page: CalendarPage
    @State private var position = ScrollPosition()
    @State private var width: CGFloat = 0
    /// The hours on screen. Nothing draws them, so scrolling does not update the week.
    @State private var visible = CGRect.zero
    @State private var lanePosition = ScrollPosition()
    @State private var visibleLanes = CGRect.zero
    @FocusState private var focus: Slot?
    @Environment(\.colorScheme) private var scheme

    private var colors: MailColors { MailColors(scheme: scheme) }
    private let hour: CGFloat = 60
    private let gutter: CGFloat = 52
    private let small = Font.caption.weight(.medium)
    private var column: CGFloat { max(0, (width - gutter - 21) / 7) }

    var body: some View {
      let week = CalendarWeek(page.shownDays, calendar: page.calendar, events: page.events(on:))
      let opening = week.opening(in: page.calendar) * hour
      VStack(spacing: 0) {
        header(week)
        colors.separator.frame(height: 1)
        ScrollView {
          hours(week, opening: opening)
            .padding(.top, 7).padding(.bottom, MailSpacing.s)
            .background(alignment: .topLeading) {
              gaps(week, over: { $0 }) { _ in colors.quiet }
            }
            .overlay(alignment: .topLeading) {
              gaps(week, over: { named($0, in: week) }) {
                missing($0, in: week, opening: opening)
              }
              .allowsHitTesting(false)
            }
        }
        .scrollPosition($position).refreshable { await page.refresh() }
        .onChange(of: week.days, initial: true) { position.scrollTo(y: opening) }
        .onChange(of: opening) { reopen(opening) }
        .onScrollGeometryChange(for: CGRect.self) {
          $0.visibleRect
        } action: { old, new in
          visible = new
          // A notice that slides in, or another all-day event, moves the hours.
          if old.height != new.height {
            reopen(opening)
            reveal(week, from: old)
          }
        }
        .onChange(of: focus) { old, _ in
          // When a refresh moves an event to another day, SwiftUI gives its focus to the next one.
          if let old, let moved = week.current(old), moved != old { Task { select(moved) } }
          // Moving the focus does not scroll by itself.
          reveal(week)
        }
        .onChange(of: focus.flatMap(week.start(of:))) { reveal(week) }
      }
      .background(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
          ForEach(week.days.indices, id: \.self) { index in
            colors.separator.frame(width: 1).padding(.leading, x(index))
          }
        }
        .padding(.top, MailSpacing.xs)
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func x(_ day: Int) -> CGFloat { gutter + CGFloat(day) * column }

    /// The week's events can arrive after it opened, and leave alone what the person scrolled.
    private func reopen(_ opening: CGFloat) {
      if !position.isPositionedByUser, focus == nil { position.scrollTo(y: opening) }
    }

    /// Scrolls to the event that has the focus, unless its start is on screen or was off it before.
    private func reveal(_ week: CalendarWeek, from old: CGRect? = nil) {
      guard let start = focus.flatMap(week.start(of:)) else { return }
      let top = start / 3_600 * hour
      // The hours begin at 7pt.
      if let old, top + 7 < old.minY || top + 7 >= old.maxY { return }
      if top < visible.minY || top + hour / 2 > visible.maxY {
        // With the hour before it, as far as a short window has room.
        let before = min(hour, max(0, (visible.height - hour / 2) / 2))
        position.scrollTo(y: max(0, top - before))
      }
    }

    private func lane(_ week: CalendarWeek) -> Int? {
      week.bars.first { $0.id == focus?.event }?.lane
    }

    /// The same among the all-day events.
    private func revealLane(_ week: CalendarWeek) {
      guard let lane = lane(week) else { return }
      let top = CGFloat(lane) * 24
      if top < visibleLanes.minY || top + 26 > visibleLanes.maxY {
        lanePosition.scrollTo(y: max(0, top - 24))
      }
    }

    private func header(_ week: CalendarWeek) -> some View {
      // A narrow day has no room for its name beside its date.
      let stacks = column / 2 + 32 > column
      let heading =
        stacks ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
      return VStack(spacing: 9) {
        HStack(spacing: 0) {
          ForEach(week.days, id: \.self) { day in
            let today = day == page.today
            heading {
              Text(page.format(day) { $0.weekday(.abbreviated) }).foregroundStyle(colors.secondary)
                .frame(width: stacks ? nil : column / 2 + 4, alignment: .trailing)
              Text(page.format(day) { $0.day() }).fontWeight(.semibold)
                .foregroundStyle(today ? colors.accentOnFill : colors.primary)
                .frame(width: 24, height: stacks ? 24 : nil)
                .background {
                  DayMark(selected: today, today: today, colors: colors).frame(height: 24)
                }
            }
            .font(.subheadline).lineLimit(1)
            .frame(width: column, alignment: stacks ? .center : .leading).frame(minHeight: 24)
            .accessibilityElement()
            .accessibilityLabel(
              today
                ? page.catalog.text("calendar.todayDate", values: ["date": page.spoken(day)])
                : page.spoken(day)
            )
            .accessibilityValue(page.summary(of: day)).accessibilityAddTraits(.isHeader)
          }
        }
        .padding(.leading, gutter).frame(maxWidth: .infinity, alignment: .leading)
        allDay(week)
      }
      .padding(.top, 7).padding(.bottom, 10)
    }

    private func allDay(_ week: CalendarWeek) -> some View {
      let lanes = (week.bars.map(\.lane).max() ?? 0) + 1
      let bars = ZStack(alignment: .topLeading) {
        ForEach(week.bars) { bar in
          let slot = Slot(event: bar.id, day: week.days[bar.days.lowerBound], isAllDay: true)
          chip(bar.event, at: slot, in: week)
            .frame(width: max(0, CGFloat(bar.days.count) * column - 4))
            .padding(.leading, x(bar.days.lowerBound) + 2).padding(.top, CGFloat(bar.lane) * 24)
        }
      }
      .frame(maxWidth: .infinity, minHeight: 22, alignment: .topLeading)
      // Half a chip shows that more than four follow. A selected event's outline needs 2pt around it.
      return ScrollView { bars.padding(.vertical, 2) }
        .scrollPosition($lanePosition)
        .onScrollGeometryChange(for: CGRect.self) {
          $0.visibleRect
        } action: {
          visibleLanes = $1
        }
        .onChange(of: focus) { revealLane(week) }
        .onChange(of: lane(week)) { revealLane(week) }
        .scrollDisabled(lanes <= 4)
        .fixedSize(horizontal: false, vertical: lanes <= 4).frame(height: lanes > 4 ? 109 : nil)
        .padding(.top, -2).padding(.bottom, lanes > 4 ? 0 : -2)
        .overlay(alignment: .topLeading) {
          Text(page.catalog.text("calendar.allDay")).font(small).foregroundStyle(colors.secondary)
            .frame(width: gutter - 6, height: 22, alignment: .trailing)
            .accessibilityHidden(true)
        }
    }

    private func hours(_ week: CalendarWeek, opening: CGFloat) -> some View {
      // A day without a clock change names the hours for all seven.
      let midnight =
        week.days.compactMap { $0.interval(in: page.zone) }.first { $0.duration == 86_400 }?.start
      return ZStack(alignment: .topLeading) {
        VStack(spacing: 0) {
          ForEach(0..<24, id: \.self) { index in
            HStack(alignment: .top, spacing: 0) {
              Text(midnight.map { page.hour($0 + TimeInterval(index) * 3_600) } ?? "")
                .font(small).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(colors.secondary)
                .frame(width: gutter - 6, height: 14, alignment: .trailing)
                .padding(.trailing, 6).offset(y: -7).accessibilityHidden(true)
              colors.separator.frame(height: 1)
            }
            .frame(height: hour, alignment: .top)
          }
        }
        HStack(spacing: 0) {
          ForEach(Array(zip(week.days, week.blocks)), id: \.0) { day, blocks in
            ZStack(alignment: .topLeading) {
              ForEach(blocks) { block in
                let slot = Slot(event: block.id, day: day)
                let part = max(0, column - 4) / CGFloat(block.columns)
                chip(
                  block.event, at: slot, in: week,
                  // The frames draw a quarter of an hour a little longer, to hold its title.
                  height: max(16, (block.end - block.start) / 3_600 * hour - 2)
                )
                .frame(width: max(0, part - 1))
                .padding(.leading, 2 + part * CGFloat(block.column))
                .padding(.top, block.start / 3_600 * hour + 1)
                .accessibilitySortPriority(-block.start)
                // The next event leaves the selected one's outline whole.
                .zIndex(focus == slot || isOpen(slot) ? 1 : 0)
              }
            }
            .frame(width: column, height: 24 * hour, alignment: .topLeading)
            .accessibilityElement(children: .contain).accessibilityLabel(page.spoken(day))
          }
        }
        .padding(.leading, gutter)
        TimelineView(.everyMinute) { context in
          let now = CalendarDate(context.date, in: page.calendar.timeZone)
          if let today = week.days.firstIndex(of: now) {
            HStack(spacing: 0) {
              Circle().frame(width: 8, height: 8)
              Rectangle().frame(height: 2)
            }
            .foregroundStyle(.red).frame(width: column + 4).padding(.leading, x(today) - 4)
            .offset(y: page.calendar.timeOfDay(context.date) / 3_600 * hour - 3)
          }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        if page.isLookingUp {
          ProgressView().frame(maxWidth: .infinity).padding(.leading, gutter)
            .offset(y: opening + 18)
        }
      }
      .frame(height: 24 * hour, alignment: .top)
    }

    /// Draws for each run of days that are not fully read, over the days that `reach` gives.
    private func gaps(
      _ week: CalendarWeek, over reach: @escaping ([CalendarDate]) -> [CalendarDate],
      content: @escaping ([CalendarDate]) -> some View
    ) -> some View {
      ZStack(alignment: .topLeading) {
        ForEach(page.gaps, id: \.first) { run in
          let days = reach(run)
          let first = days.first.flatMap(week.days.firstIndex(of:)) ?? 0
          content(run).frame(width: gapWidth(days)).padding(.leading, x(first) + 1)
        }
      }
    }

    private func gapWidth(_ days: [CalendarDate]) -> CGFloat {
      max(0, CGFloat(days.count) * column - 1)
    }

    /// The days that a run's message stands on: the whole week where the run has no room for words.
    private func named(_ run: [CalendarDate], in week: CalendarWeek) -> [CalendarDate] {
      gapWidth(run) < 64 ? week.days : run
    }

    /// The account that is missing from a run of days, below the events that would cover it, or over
    /// the rest of long ones that leave no place.
    @ViewBuilder private func missing(
      _ run: [CalendarDate], in week: CalendarWeek, opening: CGFloat
    )
      -> some View
    {
      let days = named(run, in: week)
      if let missing = page.missing(on: run) {
        Gap(
          text: missing, width: gapWidth(days), colors: colors,
          place: { height, besideTitles in
            // With 8pt around it, clear of outlines. The hours begin at 7pt.
            week.free(
              on: days, from: (opening + 9) / hour * 3_600, for: (height + 16) / hour * 3_600,
              besideTitles: besideTitles
            ).map { $0 / 3_600 * hour + 15 }
          }
        )
        .font(small).foregroundStyle(colors.secondary)
      }
    }

    private func isOpen(_ slot: Slot) -> Bool {
      page.open == slot.event && page.openDay == slot.day
    }

    private func select(_ slot: Slot) {
      // SwiftUI loses track of a focus that a click or a refresh gave, and then ignores a new one.
      NSApp.keyWindow?.selectNextKeyView(nil)
      focus = slot
    }

    private func open(_ slot: Slot) {
      select(slot)
      page.openDay = slot.day
      page.open = slot.event
    }

    private func chip(
      _ event: CalendarEvent, at slot: Slot, in week: CalendarWeek, height: CGFloat? = nil
    ) -> some View {
      EventChip(
        page: page, event: event, day: slot.day, height: height, narrow: true,
        focused: focus == slot,
        isOpen: Binding(
          get: { isOpen(slot) },
          set: { if $0 { open(slot) } else if isOpen(slot) { page.open = nil } })
      )
      .focusable().focusEffectDisabled().focused($focus, equals: slot)
      .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
        let direction: CalendarWeek.Direction =
          switch press.key {
          case .upArrow: .up
          case .downArrow: .down
          case .leftArrow: .left
          default: .right
          }
        if let next = week.neighbor(of: slot, direction) {
          page.open = nil
          select(next)
        }
        return .handled
      }
      // The details leave the keyboard to the week.
      .onKeyPress(.escape) {
        guard page.open != nil else { return .ignored }
        page.open = nil
        return .handled
      }
      .onKeyPress(keys: [.return, .space]) { _ in
        open(slot)
        return .handled
      }
    }
  }
#endif
