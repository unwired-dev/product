#if os(iOS)
  import MailDomain
  import SwiftUI

  /// iPhone's month above its list, with a dot for each calendar that has events on a day.
  struct MobileMonth: View {
    let page: CalendarPage
    /// The side that the next month comes from. Nil fades it in.
    @State private var edge: Edge?
    @State private var width: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    private var column: CGFloat { width / 7 }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let weeks = page.weeks
      VStack(spacing: 2) {
        HStack(spacing: 0) {
          ForEach(weeks[0], id: \.self) { day in
            Text(page.format(day) { $0.weekday(.narrow) }).font(.footnote.weight(.semibold))
              .foregroundStyle(colors.secondary).frame(maxWidth: .infinity, minHeight: 18)
          }
        }
        .accessibilityHidden(true)
        ZStack {
          days(weeks, colors: colors).id(weeks[0])
            .transition(edge.map { .push(from: $0) } ?? .opacity)
        }
        .clipped()
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      .contentShape(.rect)
      .gesture(StepGesture { step(direction == .rightToLeft ? -$0 : $0) })
      .accessibilityScrollAction {
        if $0 == .leading { step(-1) } else if $0 == .trailing { step(1) }
      }
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func step(_ direction: Int) {
      change(from: direction > 0 ? .trailing : .leading) { page.stepMonth(direction) }
    }

    private func change(from edge: Edge?, _ body: @escaping () -> Void) {
      self.edge = edge
      // The month on screen leaves by the transition that it was last drawn with.
      // A month with more weeks moves the list, so Reduce Motion gets no animation.
      Task { withAnimation(reduceMotion ? nil : .snappy) { body() } }
    }

    private func days(_ weeks: [[CalendarDate]], colors: MailColors) -> some View {
      let events = page.events(on: weeks.flatMap(\.self))
      return VStack(spacing: 0) {
        ForEach(weeks.indices, id: \.self) { row in
          let week = weeks[row]
          HStack(spacing: 0) {
            ForEach(week.indices, id: \.self) { index in
              cell(week[index], events[row * 7 + index], colors: colors)
            }
          }
          .padding(.top, row == 0 ? MailSpacing.xs : 0)
          .padding(.bottom, row == weeks.count - 1 ? MailSpacing.xs : 0)
          .background(alignment: .leading) {
            ForEach(page.gaps(in: week), id: \.first) { run in
              colors.quiet.frame(width: CGFloat(run.count) * column)
                .padding(.leading, CGFloat(week.firstIndex(of: run[0]) ?? 0) * column)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      }
      .clipShape(.rect(cornerRadius: MailRadius.profileSwitcher))
    }

    private func cell(_ day: CalendarDate, _ events: [CalendarEvent], colors: MailColors)
      -> some View
    {
      let selected = day == page.day
      let calendars = events.reduce(into: [PersonalCalendar.ID]()) { calendars, event in
        if !calendars.contains(event.id.calendar) { calendars.append(event.id.calendar) }
      }
      return Button {
        // Another month's day brings that month.
        change(from: nil) { page.day = day }
      } label: {
        Text(page.format(day) { $0.day() }).font(.body.weight(selected ? .semibold : .regular))
          .foregroundStyle(
            selected
              ? colors.accentOnFill
              : day.month == page.day.month ? colors.primary : colors.secondary
          )
          .frame(width: 32, height: 32)
          .background { DayMark(selected: selected, today: day == page.today, colors: colors) }
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
          .overlay(alignment: .bottom) {
            // Three fit below the date. Its list names every calendar's events.
            HStack(spacing: MailSpacing.xs) {
              ForEach(calendars.prefix(3), id: \.self) { calendar in
                Circle().fill(page.calendar(calendar)?.tint ?? .gray).frame(width: 5, height: 5)
              }
            }
            .padding(.bottom, 3)
          }
          .contentShape(.rect)
      }
      .buttonStyle(.plain).accessibilityLabel(page.spoken(day))
      .accessibilityValue(page.summary(of: day, with: events))
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }

  /// iPad's month. A day opens its events beside it.
  struct MonthGrid: View {
    @Bindable var page: CalendarPage
    /// Selects a day and opens its events.
    let select: (CalendarDate) -> Void
    let showDay: () -> Void
    @State private var size = CGSize.zero
    /// The heights of a date and of an event's line, which grow with the type.
    @ScaledMetric(relativeTo: .footnote) private var date: CGFloat = 24
    @ScaledMetric(relativeTo: .caption) private var line: CGFloat = 20
    @Environment(\.colorScheme) private var scheme

    private var colors: MailColors { MailColors(scheme: scheme) }
    private var column: CGFloat { size.width / 7 }
    /// From a week's top to its first event.
    private var top: CGFloat { date + MailSpacing.xs }

    var body: some View {
      let weeks = page.weeks
      let events = page.events(on: weeks.flatMap(\.self))
      // A short window scrolls. Each day keeps room for two lines.
      let height = max(size.height / CGFloat(weeks.count), top + 2 * line + MailSpacing.xs)
      let rows = Int((height - top - MailSpacing.xs) / line)
      let lists = weeks.indices.map {
        MonthWeek(weeks[$0], events: Array(events[$0 * 7..<($0 + 1) * 7]), rows: rows)
      }
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          ForEach(weeks[0], id: \.self) { day in
            Text(page.format(day) { $0.weekday(.abbreviated) }).font(.footnote)
              .foregroundStyle(colors.secondary).lineLimit(1).padding(.leading, MailSpacing.m)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .frame(minHeight: 34).padding(.top, 3).accessibilityHidden(true)
        ScrollView {
          ZStack(alignment: .topLeading) {
            // Below the events, whose titles can cross them.
            ForEach(1..<7, id: \.self) { index in
              colors.separator.frame(width: 1, height: CGFloat(weeks.count) * height)
                .padding(.leading, CGFloat(index) * column)
            }
            ForEach(weeks.indices, id: \.self) { row in
              week(
                weeks[row], events: Array(events[row * 7..<(row + 1) * 7]), list: lists[row],
                rows: rows, height: height
              )
              .frame(height: height, alignment: .top).padding(.top, CGFloat(row) * height)
            }
            ForEach(page.gaps, id: \.first) { run in
              missing(run, in: weeks, lists: lists, height: height)
            }
            .allowsHitTesting(false)
            if page.isLookingUp {
              ProgressView().frame(width: size.width, height: size.height)
            }
          }
          .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .refreshable { await page.refresh() }
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          size = $0
        }
        // The last week ends just above the window's edge.
        .padding(.bottom, MailSpacing.xs).ignoresSafeArea(edges: .bottom)
      }
      .frame(minWidth: 0, maxWidth: .infinity)
    }

    private func week(
      _ days: [CalendarDate], events: [[CalendarEvent]], list: MonthWeek, rows: Int, height: CGFloat
    ) -> some View {
      ZStack(alignment: .topLeading) {
        ForEach(page.gaps(in: days), id: \.first) { run in
          colors.quiet.frame(width: CGFloat(run.count) * column, height: height)
            .padding(.leading, x(days.firstIndex(of: run[0]) ?? 0))
        }
        HStack(spacing: 0) {
          ForEach(days.indices, id: \.self) { index in
            cell(days[index], events[index], height: height)
          }
        }
        ForEach(list.lines) { line in
          event(line, on: days[line.days.lowerBound])
            .frame(
              width: max(0, CGFloat(line.days.count) * column - 2 * MailSpacing.xs),
              height: self.line
            )
            .padding(.leading, x(line.days.lowerBound) + MailSpacing.xs)
            .padding(.top, top + CGFloat(line.row) * self.line)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        ForEach(days.indices.filter { list.more[$0] > 0 }, id: \.self) { index in
          Text(page.catalog.text("calendar.more", count: list.more[index])).font(.caption)
            .foregroundStyle(colors.secondary).lineLimit(1).minimumScaleFactor(0.5)
            .frame(width: max(0, column - MailSpacing.s), height: line, alignment: .leading)
            .padding(.leading, x(index) + MailSpacing.s)
            .padding(.top, top + CGFloat(rows - 1) * line)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        colors.separator.frame(height: 1)
      }
    }

    private func x(_ index: Int) -> CGFloat { CGFloat(index) * column }

    private func cell(_ day: CalendarDate, _ events: [CalendarEvent], height: CGFloat) -> some View
    {
      let selected = day == page.day
      return Button {
        select(day)
      } label: {
        Text(page.format(day) { $0.day() }).font(.footnote.weight(.semibold))
          .foregroundStyle(
            selected
              ? colors.accentOnFill
              : day.month == page.day.month ? colors.primary : colors.secondary
          )
          .frame(width: date, height: date)
          .background { DayMark(selected: selected, today: day == page.today, colors: colors) }
          .padding(MailSpacing.xs)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .contentShape(.rect)
      }
      .buttonStyle(MonthDayStyle(pressed: colors.quiet)).frame(height: height)
      .accessibilityLabel(page.spoken(day))
      .accessibilityValue(page.summary(of: day, with: events))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .popover(
        isPresented: Binding(
          get: { page.openDay == day },
          set: { if !$0, page.openDay == day { (page.open, page.openDay) = (nil, nil) } })
      ) {
        // Many events or attendees scroll.
        ViewThatFits(in: .vertical) {
          MonthDay(page: page, day: day, events: events, showDay: showDay)
          ScrollView { MonthDay(page: page, day: day, events: events, showDay: showDay) }
        }
        .frame(width: 360).frame(maxHeight: 640)
        // The frames start it 22pt into the day, and not centered on it.
        .background { ArrowlessPopover(above: nil, gap: MailSpacing.s, inset: 22) }
      }
    }

    private func event(_ line: MonthWeek.Line, on day: CalendarDate) -> some View {
      let tint = page.calendar(of: line.event)?.tint ?? .gray
      let timed = if case .timed = line.event.time { true } else { false }
      return HStack(spacing: MailSpacing.xs) {
        if timed { tint.frame(width: 3).padding(.vertical, 3) }
        Text(page.title(line.event)).fontWeight(.medium).foregroundStyle(colors.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        // A narrow day gives its width to the title.
        if timed, column >= 110 {
          Text(page.start(line.event, on: day)).foregroundStyle(colors.secondary)
            .layoutPriority(1)
        }
      }
      .font(.caption).lineLimit(1).padding(.leading, timed ? 0 : MailSpacing.xs)
      .frame(maxHeight: .infinity)
      // Dark keeps this tint too, unlike a week's.
      .background(timed ? .clear : tint.opacity(0.16), in: .rect(cornerRadius: 4))
    }

    /// Names the account that is missing from a run of days, in the first of its weeks with the most
    /// room below the events of others. Without any room, only the shading and a notice tell.
    @ViewBuilder private func missing(
      _ run: [CalendarDate], in weeks: [[CalendarDate]], lists: [MonthWeek], height: CGFloat
    ) -> some View {
      let places = weeks.indices.compactMap { row -> (row: Int, days: Range<Int>, used: Int)? in
        let days = weeks[row].indices.filter { run.contains(weeks[row][$0]) }
        guard let first = days.first, let last = days.last else { return nil }
        // The words need about half of the month's width, and can stand on the week's other days,
        // unless those have a message of their own.
        let shared = weeks[row].contains { !run.contains($0) && page.isIncomplete(on: $0) }
        let wide = shared || CGFloat(days.count) * column >= 440 ? first..<last + 1 : 0..<7
        return (row, wide, lists[row].used[wide].max() ?? 0)
      }
      if let message = page.missing(on: run),
        let place = places.min(by: { ($0.used, $1.days.count) < ($1.used, $0.days.count) })
      {
        let above = top + CGFloat(place.used) * line, free = height - above
        if free >= line + MailSpacing.m {
          Text(message).font(.caption.weight(.medium)).foregroundStyle(colors.secondary)
            .multilineTextAlignment(.center).lineLimit(free >= 2 * line + MailSpacing.l ? 2 : 1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, MailSpacing.m).padding(.vertical, MailSpacing.s)
            .background(colors.content, in: .rect(cornerRadius: MailRadius.row))
            .padding(.horizontal, MailSpacing.s)
            .frame(width: CGFloat(place.days.count) * column, height: free)
            .padding(.leading, x(place.days.lowerBound))
            .padding(.top, CGFloat(place.row) * height + above)
        }
      }
    }
  }

  private struct MonthDayStyle: ButtonStyle {
    let pressed: Color

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.background(configuration.isPressed ? pressed : .clear)
    }
  }

  /// A day's events over the month, and the details of the one that was chosen there.
  private struct MonthDay: View {
    let page: CalendarPage
    let day: CalendarDate
    let events: [CalendarEvent]
    let showDay: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      if let opened = page.opened {
        EventDetails(page: page, event: opened).padding(.horizontal, MailSpacing.l)
          .padding(.vertical, 14)
      } else {
        VStack(alignment: .leading, spacing: MailSpacing.m) {
          Text(page.format(day) { $0.weekday(.wide).day().month(.wide) }).font(.headline)
            .frame(minHeight: 23).accessibilityAddTraits(.isHeader)
          VStack(alignment: .leading, spacing: 0) {
            ForEach(events) { event in
              if event.id != events.first?.id { colors.separator.frame(height: 1) }
              row(event, colors: colors)
            }
            if events.isEmpty || page.isIncomplete(on: day) {
              Text(page.summary(of: day)).font(.subheadline).foregroundStyle(colors.secondary)
                .frame(minHeight: 44)
            }
          }
          Button(action: showDay) {
            Text(page.catalog.text("calendar.showDay")).font(.footnote.weight(.semibold))
              .foregroundStyle(colors.ink).frame(maxWidth: .infinity, minHeight: 44)
              .background(colors.quiet, in: .rect(cornerRadius: 18)).contentShape(.rect)
          }
          .buttonStyle(.plain)
        }
        .foregroundStyle(colors.primary).padding([.horizontal, .bottom], MailSpacing.l)
        .padding(.top, MailSpacing.m)
      }
    }

    private func row(_ event: CalendarEvent, colors: MailColors) -> some View {
      Button {
        page.open = event.id
      } label: {
        HStack(spacing: MailSpacing.m) {
          RoundedRectangle(cornerRadius: 2).fill(page.calendar(of: event)?.tint ?? .gray)
            .frame(width: 4).padding(.vertical, 10)
          VStack(alignment: .leading, spacing: 0) {
            Text(page.title(event)).font(.subheadline).lineLimit(2)
            Text(page.time(event, on: day)).font(.footnote).foregroundStyle(colors.secondary)
          }
          .padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.forward").foregroundStyle(colors.ink)
            .accessibilityHidden(true)
        }
        .frame(minHeight: 54).fixedSize(horizontal: false, vertical: true).contentShape(.rect)
      }
      .buttonStyle(.plain).accessibilityLabel(page.spoken(event, on: day))
    }
  }
#endif
