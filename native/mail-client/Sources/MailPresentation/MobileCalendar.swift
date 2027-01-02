#if os(iOS)
  import MailDomain
  import SwiftUI

  /// iPhone's Calendar page: a week or a month to choose a day from, and what the rest of the day's
  /// week holds.
  struct MobileCalendar: View {
    @Bindable var page: CalendarPage
    /// The bar's inset does not reach into the navigation stack.
    let end: CGFloat
    @State private var choosing = false
    @State private var position = ScrollPosition()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var colors: MailColors { MailColors(scheme: scheme) }
    private var catalog: InterfaceCatalog { page.catalog }
    /// What the messages above and below the list tell about.
    private var days: [CalendarDate] { page.isMonthOpen ? page.shownDays : page.agenda }

    var body: some View {
      VStack(spacing: 0) {
        if page.content == .events {
          month
          if !page.isMonthOpen { WeekStrip(page: page).transition(.opacity) }
          agenda
        } else {
          CalendarPane(page: page) { CalendarMessage(page: page) { choosing = true } }
        }
      }
      .foregroundStyle(colors.primary).background(colors.content.ignoresSafeArea())
      .onAppear { page.isList = true }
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

    /// The month's name, which opens the month below it, and Today.
    private var month: some View {
      HStack(spacing: MailSpacing.l) {
        Button {
          withAnimation(reduceMotion ? nil : .snappy) { page.isMonthOpen.toggle() }
        } label: {
          HStack(spacing: MailSpacing.s) {
            Text(page.monthTitle).contentTransition(.identity)
            Image(systemName: page.isMonthOpen ? "chevron.up" : "chevron.down")
              .fontWeight(.regular).foregroundStyle(colors.ink).accessibilityHidden(true)
          }
          .font(.headline).frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(page.monthTitle).accessibilityAddTraits(.isHeader)
        .accessibilityValue(catalog.text(page.isMonthOpen ? "common.expanded" : "common.collapsed"))
        Spacer(minLength: 0)
        if page.day != page.today {
          Button {
            withAnimation(reduceMotion ? nil : .snappy) { page.day = page.today }
          } label: {
            Text(catalog.text("calendar.today")).frame(minWidth: 44, minHeight: 44)
              .contentShape(.rect)
          }
          .transition(.opacity)
        }
      }
      .buttonStyle(.plain).padding(.horizontal, MailSpacing.l)
      .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var agenda: some View {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          // It scrolls with the list, which a short window would leave no room for.
          if page.isMonthOpen { MobileMonth(page: page).transition(.opacity) }
          ForEach(page.notices(on: days), content: notice)
          if let loading = page.loading(on: days) {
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
          CalendarFreshness(page: page, days: days).font(.footnote).padding(
            .top, MailSpacing.l)
        }
        .padding(.horizontal, MailSpacing.l).padding(.bottom, end + MailSpacing.l)
      }
      .scrollPosition($position).refreshable { await page.refresh() }
      // The month opens above the list, which can be scrolled far down.
      .onChange(of: page.isMonthOpen) {
        guard page.isMonthOpen else { return }
        withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(edge: .top) }
      }
    }

    private func notice(_ notice: CalendarPage.Notice) -> some View {
      VStack(alignment: .leading, spacing: MailSpacing.xs) {
        VStack(alignment: .leading, spacing: MailSpacing.xs) {
          Text(notice.title).frame(minHeight: 22)
          if !notice.detail.isEmpty {
            Text(notice.detail).font(.subheadline).foregroundStyle(colors.secondary)
              .frame(minHeight: 20)
          }
        }
        .accessibilityElement(children: .combine)
        Button {
          Task { await page.resolve(notice) }
        } label: {
          Text(catalog.text(notice.signIn ? "calendar.signIn" : "common.retry"))
            .fontWeight(.semibold).frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(page.isReading).opacity(page.isReading ? 0.4 : 1)
      }
      .fixedSize(horizontal: false, vertical: true).padding(MailSpacing.l)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.profileSwitcher))
      .padding(.top, MailSpacing.m).transition(.opacity)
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
            // A wider iPad window opens the details beside this day.
            page.openDay = day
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
        CalendarFreshness(page: page, days: days).font(.caption.weight(.medium))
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
    @State private var weeks: ClosedRange<Int>
    @State private var shown: Int?
    @Environment(\.colorScheme) private var scheme

    init(page: CalendarPage) {
      self.page = page
      // The strip begins again below a month, which can be years away.
      weeks = page.nearbyWeeks
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let current = page.weekOffset
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(weeks, id: \.self) { week in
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
        // A new event can be years away.
        if current <= weeks.lowerBound || current >= weeks.upperBound { weeks = page.nearbyWeeks }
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

  /// iPad's month, week or day, beside Mailboxes. A large iPhone in landscape shows a day here too.
  struct PadCalendar: View {
    @Bindable var page: CalendarPage
    /// Brings Mailboxes back. Nil while they show.
    let showSidebar: (() -> Void)?
    @State private var choosing = false
    /// The side that the next days come from. Nil fades them in.
    @State private var edge: Edge?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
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
            .modifier(HeaderGlass(interactive: true))
          }
          Button {
            choosing = true
          } label: {
            Label(catalog.text("calendar.showCalendars"), systemImage: "calendar")
              .labelStyle(.iconOnly).frame(width: 46, height: 41)
              .touchTarget(width: 46, height: 41)
          }
          .modifier(HeaderGlass(interactive: true))
          .popover(isPresented: $choosing) {
            calendars.background { ArrowlessPopover(above: false, gap: 10) }
          }
          // A narrow pane leaves out the time zone first.
          ViewThatFits(in: .horizontal) {
            HStack(spacing: MailSpacing.m) {
              title(page.monthTitle)
              Spacer(minLength: 0)
              Text(page.zoneTitle).font(.subheadline).lineLimit(1)
                .padding(.horizontal, MailSpacing.xl).frame(minWidth: 136, minHeight: 41)
                .modifier(HeaderGlass(interactive: false))
                .accessibilityLabel(
                  catalog.text("calendar.timeZoneLabel", values: ["zone": page.zoneTitle]))
            }
            title(page.monthTitle).frame(maxWidth: .infinity, alignment: .leading)
            title(page.format(page.day) { $0.month(.abbreviated).year() })
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .layoutPriority(-1)
          if UIDevice.current.userInterfaceIdiom == .pad { layouts(colors) }
          Button {
            change(from: nil) { page.day = page.today }
          } label: {
            Text(catalog.text("calendar.today")).font(.subheadline)
              .padding(.horizontal, MailSpacing.xl).frame(minHeight: 41).touchTarget(height: 41)
          }
          .modifier(HeaderGlass(interactive: true))
          if page.offersNewEvent {
            Button(action: page.compose) {
              Label(catalog.text("calendar.newEvent.title"), systemImage: "plus")
                .labelStyle(.iconOnly).frame(width: 46, height: 41)
                .touchTarget(width: 46, height: 41)
            }
            .modifier(HeaderGlass(interactive: true))
          }
        }
        .buttonStyle(.plain).padding(.horizontal, MailSpacing.l).padding(.top, MailSpacing.l)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        ZStack {
          Group {
            if page.layout == .month, page.content == .events {
              CalendarPane(page: page) {
                MonthGrid(
                  page: page,
                  select: { day in
                    // A day of the month before or after brings that month.
                    if day.month == page.day.month {
                      (page.day, page.openDay) = (day, day)
                    } else {
                      change(from: nil) { (page.day, page.openDay) = (day, day) }
                    }
                  },
                  showDay: { change(from: nil) { page.layout = .day } }
                )
                .padding(.trailing, MailSpacing.s)
              }
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            } else {
              CalendarDay(page: page, scale: MailScale.ipadList) { choosing = true }
            }
          }
          .id(page.shownDays)
          .transition(edge.flatMap { reduceMotion ? nil : .push(from: $0) } ?? .opacity)
        }
        // A swipe's days stay in the pane, and the hours go on below the home indicator.
        .mask { Rectangle().ignoresSafeArea(edges: .bottom) }
        .gesture(StepGesture { step(direction == .rightToLeft ? -$0 : $0) })
        .accessibilityScrollAction {
          if $0 == .leading { step(-1) } else if $0 == .trailing { step(1) }
        }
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
          CalendarFreshness(page: page, days: page.shownDays, splits: true)
            .font(.caption.weight(.medium))
        }
        .padding([.horizontal, .bottom], MailSpacing.l).padding(.top, 14)
      }
      .scrollBounceBehavior(.basedOnSize).frame(width: 340).frame(maxHeight: 640)
      .foregroundStyle(MailColors(scheme: scheme).primary)
    }

    private func step(_ direction: Int) {
      guard page.content == .events else { return }
      change(from: direction > 0 ? .trailing : .leading) { page.step(direction) }
    }

    private func change(from edge: Edge?, _ body: @escaping () -> Void) {
      self.edge = edge
      // The days on screen leave by the transition that they were last drawn with.
      Task { withAnimation(.snappy) { body() } }
    }

    private func title(_ text: String) -> some View {
      Text(text).font(.headline).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
        // The swipe's 44pt target leaves the row as high as its buttons.
        .commandHeader(scene).frame(height: 41)
    }

    /// The system's segmented control takes Search's accent in the whole app, and cannot leave its
    /// own track out.
    private func layouts(_ colors: MailColors) -> some View {
      HStack(spacing: 0) {
        ForEach([CalendarPage.Layout.day, .week, .month], id: \.self) { layout in
          let chosen = page.layout == layout
          Button {
            change(from: nil) { page.layout = layout }
          } label: {
            Text(
              page.catalog.text(
                layout == .day
                  ? "calendar.day" : layout == .week ? "calendar.week" : "calendar.month")
            )
            .font(.subheadline.weight(chosen ? .semibold : .regular)).lineLimit(1)
            .padding(.horizontal, MailSpacing.s).frame(minWidth: 66, minHeight: 32)
            .background(chosen ? colors.quiet : .clear, in: .capsule).touchTarget(height: 32)
          }
          .accessibilityAddTraits(chosen ? .isSelected : [])
        }
      }
      .padding(4.5).modifier(HeaderGlass(interactive: true)).fixedSize()
      .accessibilityElement(children: .contain)
      .accessibilityLabel(page.catalog.text("calendar.layout"))
    }
  }

  /// The glass that the frames give small controls.
  private struct HeaderGlass: ViewModifier {
    let interactive: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
      let colors = MailColors(scheme: scheme)
      content.glassEffect(.regular.tint(colors.glassTint).interactive(interactive), in: .capsule)
        // The system's glass brings the other half of the frames' shadow.
        .shadow(color: colors.smallGlassShadow.opacity(0.5), radius: 4, y: 2)
    }
  }

  /// A swipe to the side, with a finger or on a trackpad, beside a scroll up or down. A swipe to the
  /// left gives 1.
  struct StepGesture: UIGestureRecognizerRepresentable {
    let step: (Int) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
      let pan = UIPanGestureRecognizer()
      pan.allowedScrollTypesMask = .continuous
      pan.maximumNumberOfTouches = 1
      pan.delegate = context.coordinator
      return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
      guard pan.state == .ended else { return }
      // Where the swipe was going counts, so that a short flick is enough.
      let reach = pan.translation(in: pan.view).x + pan.velocity(in: pan.view).x / 5
      if abs(reach) > 80 { step(reach < 0 ? 1 : -1) }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
      func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: pan.view)
        return abs(speed.x) > 2 * abs(speed.y)
      }
    }
  }
#endif
