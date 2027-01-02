import MailDomain
import SwiftUI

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

/// A week by the hour, for iPad and the Mac. Its days stand beside each other, so each hour is where clocks show it.
struct WeekGrid: View {
  typealias Slot = CalendarWeek.Slot

  let page: CalendarPage
  var scale: CGFloat = 1
  @State private var position = ScrollPosition()
  @State private var width: CGFloat = 0
  /// The hours on screen. Nothing draws them, so scrolling does not update the week.
  @State private var visible = CGRect.zero
  @State private var lanePosition = ScrollPosition()
  @State private var visibleLanes = CGRect.zero
  @FocusState private var focus: Slot?
  @Environment(\.colorScheme) private var scheme

  private var colors: MailColors { MailColors(scheme: scheme) }
  private var hour: CGFloat { 60 * scale }
  private var gutter: CGFloat { 52 * scale }
  /// The space above the first hour.
  private var above: CGFloat { scale == 1 ? 7 : 10 }
  /// From one all-day event to the next. Three or more on iPad each need their own height of a touch.
  private func pitch(_ lanes: Int) -> CGFloat {
    lanes > shownLanes ? max(touch, 22 * scale + 2) : 22 * scale + 2
  }
  #if os(iOS)
    private let touch: CGFloat = 44
    private let shownLanes = 2
    private let trailing: CGFloat = 0
    private let floor = Edge.Set.bottom
  #else
    private let touch: CGFloat = 0
    private let shownLanes = 4
    private let trailing: CGFloat = 21
    private let floor: Edge.Set = []
  #endif
  private let small = Font.caption.weight(.medium)
  private var column: CGFloat { max(0, (width - gutter - trailing) / 7) }

  var body: some View {
    let week = CalendarWeek(page.shownDays, calendar: page.calendar, events: page.events(on:))
    let opening = week.opening(in: page.calendar) * hour
    VStack(spacing: 0) {
      header(week)
      colors.separator.frame(height: 1)
      ScrollView {
        hours(week, opening: opening)
          .padding(.top, above).padding(.bottom, MailSpacing.s)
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
      .padding(.top, MailSpacing.xs).ignoresSafeArea(edges: floor)
    }
    // The columns take their width from the pane, and must not hold it open when it narrows.
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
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
    if let old, top + above < old.minY || top + above >= old.maxY { return }
    if top < visible.minY || top + hour / 2 > visible.maxY {
      // With the hour before it, as far as a short window has room.
      let before = min(hour, max(0, (visible.height - hour / 2) / 2))
      position.scrollTo(y: max(0, top - before))
    }
  }

  private func lane(_ week: CalendarWeek) -> Int? {
    week.bars.first { $0.id == focus?.event }?.lane
  }

  private func lanes(_ week: CalendarWeek) -> Int { (week.bars.map(\.lane).max() ?? 0) + 1 }

  /// The same among the all-day events.
  private func revealLane(_ week: CalendarWeek) {
    guard let lane = lane(week) else { return }
    let pitch = pitch(lanes(week))
    let top = CGFloat(lane) * pitch
    if top < visibleLanes.minY || top + pitch + 2 > visibleLanes.maxY {
      lanePosition.scrollTo(y: max(0, top - pitch))
    }
  }

  private func header(_ week: CalendarWeek) -> some View {
    // A narrow day has no room for its name beside its date.
    let stacks = column / 2 + 32 * scale > column
    let heading =
      stacks ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 4 * scale))
    return VStack(spacing: 9 * scale) {
      HStack(spacing: 0) {
        ForEach(week.days, id: \.self) { day in
          let today = day == page.today
          heading {
            Text(page.format(day) { $0.weekday(.abbreviated) }).foregroundStyle(colors.secondary)
              .frame(width: stacks ? nil : column / 2 + 4 * scale, alignment: .trailing)
            Text(page.format(day) { $0.day() }).fontWeight(.semibold)
              .foregroundStyle(today ? colors.accentOnFill : colors.primary)
              .frame(width: 24 * scale, height: stacks ? 24 * scale : nil)
              .background {
                DayMark(selected: today, today: today, colors: colors).frame(height: 24 * scale)
              }
          }
          .font(scale == 1 ? .subheadline : .footnote).lineLimit(1)
          .frame(width: column, alignment: stacks ? .center : .leading).frame(minHeight: 24 * scale)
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
    .padding(.top, 7 * scale).padding(.bottom, 10 * scale)
  }

  private func allDay(_ week: CalendarWeek) -> some View {
    let lanes = lanes(week), pitch = pitch(lanes), scrolls = lanes > shownLanes
    // The outer events take touches from the free space around them, and ones that scroll from the
    // space below each.
    let free = max(0, touch - 22 * scale) / (lanes == 1 ? 2 : 1)
    let bars = ZStack(alignment: .topLeading) {
      ForEach(week.bars) { bar in
        let slot = Slot(event: bar.id, day: week.days[bar.days.lowerBound], isAllDay: true)
        chip(
          bar.event, at: slot, in: week, above: !scrolls && bar.lane == 0 ? free : 0,
          below: scrolls || bar.lane == lanes - 1 ? free : 0
        )
        .frame(width: max(0, CGFloat(bar.days.count) * column - 4))
        .padding(.leading, x(bar.days.lowerBound) + 2).padding(.top, CGFloat(bar.lane) * pitch)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 22 * scale, alignment: .topLeading)
    return Group {
      if touch > 0, !scrolls {
        // A scroll view would keep touches outside its bounds from the events.
        bars
      } else {
        // Half a chip shows that more follow. A selected event's outline needs 2pt around it.
        ScrollView {
          bars.padding(.vertical, 2).padding(.bottom, scrolls ? max(0, touch - 22 * scale) : 0)
        }
        .scrollPosition($lanePosition)
        .onScrollGeometryChange(for: CGRect.self) {
          $0.visibleRect
        } action: {
          visibleLanes = $1
        }
        .onChange(of: focus) { revealLane(week) }
        .onChange(of: lane(week)) { revealLane(week) }
        .scrollDisabled(!scrolls)
        .fixedSize(horizontal: false, vertical: !scrolls)
        .frame(height: scrolls ? CGFloat(shownLanes) * pitch + 11 * scale + 2 : nil)
        .padding(.top, -2).padding(.bottom, scrolls ? 0 : -2)
      }
    }
    .overlay(alignment: .topLeading) {
      Text(page.catalog.text("calendar.allDay")).font(small).foregroundStyle(colors.secondary)
        .frame(width: gutter - 6 * scale, height: 22 * scale, alignment: .trailing)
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
              .frame(width: gutter - 6 * scale, height: 14, alignment: .trailing)
              .padding(.trailing, 6 * scale).offset(y: -7).accessibilityHidden(true)
            colors.separator.frame(height: 1)
          }
          .frame(height: hour, alignment: .top)
        }
      }
      HStack(spacing: 0) {
        ForEach(Array(zip(week.days, week.blocks)), id: \.0) { day, blocks in
          ZStack(alignment: .topLeading) {
            if touch > 0 { targets(blocks, on: day) }
            ForEach(blocks) { block in
              let slot = Slot(event: block.id, day: day)
              let box = box(block)
              chip(
                block.event, at: slot, in: week,
                // The frames draw a quarter of an hour a little longer, to hold its title.
                height: max(16 * scale, box.height)
              )
              .frame(width: box.width)
              .padding(.leading, box.minX).padding(.top, box.minY)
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

  /// Where an event stands in its day.
  private func box(_ block: DayBlock) -> CGRect {
    let part = max(0, column - 4) / CGFloat(block.columns)
    return CGRect(
      x: 2 + part * CGFloat(block.column), y: block.start / 3_600 * hour + 1,
      width: max(0, part - 1), height: (block.end - block.start) / 3_600 * hour - 2)
  }

  /// On iPad a short event also takes touches from the free space around it.
  private func targets(_ blocks: [DayBlock], on day: CalendarDate) -> some View {
    let boxes = blocks.map(box)
    let reached = zip(blocks, zip(boxes, boxes.extended(to: touch, within: 24 * hour)))
    return ForEach(reached.filter { $1.0.height < touch }, id: \.0.id) { block, boxes in
      Button {
        open(Slot(event: block.id, day: day))
      } label: {
        Color.clear.contentShape(.rect)
      }
      .buttonStyle(.plain).frame(width: boxes.1.width, height: boxes.1.height)
      .padding(.leading, boxes.1.minX).padding(.top, boxes.1.minY).accessibilityHidden(true)
    }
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
          // With 8pt around it, clear of outlines.
          week.free(
            on: days, from: (opening + 9) / hour * 3_600, for: (height + 16) / hour * 3_600,
            besideTitles: besideTitles
          ).map { $0 / 3_600 * hour + above + 8 }
        }
      )
      .font(small).foregroundStyle(colors.secondary)
    }
  }

  private func isOpen(_ slot: Slot) -> Bool {
    // A narrower window can open an all-day event from any of its days, which share one bar here.
    page.open == slot.event && (slot.isAllDay || page.openDay == slot.day)
  }

  private func select(_ slot: Slot) {
    #if os(macOS)
      // SwiftUI loses track of a focus that a click or a refresh gave, and then ignores a new one.
      NSApp.keyWindow?.selectNextKeyView(nil)
      focus = slot
    #endif
  }

  private func open(_ slot: Slot) {
    select(slot)
    page.openDay = slot.day
    page.open = slot.event
  }

  private func chip(
    _ event: CalendarEvent, at slot: Slot, in week: CalendarWeek, height: CGFloat? = nil,
    above: CGFloat = 0, below: CGFloat = 0
  ) -> some View {
    EventChip(
      page: page, event: event, day: slot.day, scale: scale, height: height, above: above,
      below: below,
      radius: 4 * scale, narrow: true,
      focused: focus == slot,
      isOpen: Binding(
        get: { isOpen(slot) },
        set: { if $0 { open(slot) } else if isOpen(slot) { page.open = nil } })
    )
    #if os(macOS)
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
    #endif
  }
}
