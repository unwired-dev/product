import MailDomain
import MailEngine
import SwiftUI

extension PersonalCalendar {
  /// Google's own color for the calendar.
  nonisolated var tint: Color {
    guard let color, color.count == 7, let rgb = Int(color.dropFirst(), radix: 16) else {
      return .gray
    }
    return Color(
      red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }

  /// Whether white on the color reaches 3:1, the least contrast of a control's mark.
  nonisolated var takesWhite: Bool { Color.white.contrast(with: tint) >= 3 }
}

extension MailColors {
  /// How much of a calendar's color lies over the day, which shows through its events.
  nonisolated var eventTint: Double { scheme == .light ? 0.16 : 0.3 }

  /// That tint on the plain day, for behind an event's text and for a day that is not fully read.
  nonisolated func eventFill(_ tint: Color) -> Color {
    content.mix(with: tint, by: eventTint, in: .device)
  }

  /// An event's time. Many of Google's colors leave the secondary color too faint in Dark.
  nonisolated func eventTime(_ tint: Color) -> Color {
    secondary.contrast(with: eventFill(tint)) >= 4.5 ? secondary : primary
  }
}

extension Color {
  /// The contrast ratio of two opaque colors.
  nonisolated func contrast(with other: Color) -> Double {
    func light(_ color: Color) -> Double {
      let color = color.resolve(in: EnvironmentValues())
      return 0.05 + 0.2126 * Double(color.linearRed) + 0.7152 * Double(color.linearGreen)
        + 0.0722 * Double(color.linearBlue)
    }
    let (first, second) = (light(self), light(other))
    return max(first, second) / min(first, second)
  }
}

/// The calendar's filled buttons, in the size of the window that holds them.
struct CalendarButton: ButtonStyle {
  enum Tone { case primary, quiet }
  let tone: Tone
  let colors: MailColors
  var wide = false
  /// In a notice, which the Mac draws lighter.
  var notice = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    #if os(macOS)
      let height: CGFloat = 28
      let shape = AnyShape(.rect(cornerRadius: MailRadius.control))
      let font = Font.body.weight(notice ? .regular : .semibold)
      let inset = notice ? MailSpacing.m : MailSpacing.l
    #else
      let inset = MailSpacing.l
      let height: CGFloat = wide ? 50 : 44
      let shape = AnyShape(.capsule)
      let font =
        wide
        ? Font.footnote.weight(tone == .primary ? .semibold : .regular)
        : .body.weight(.semibold)
    #endif
    configuration.label.font(font).multilineTextAlignment(.center)
      .foregroundStyle(tone == .primary ? colors.accentOnFill : colors.primary)
      .padding(.horizontal, inset)
      .frame(maxWidth: wide ? .infinity : nil, minHeight: height)
      .background(tone == .primary ? colors.accent : colors.quiet, in: shape)
      .contentShape(shape)
      .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
  }
}

/// Everything a window presents over its calendar: Google's permission, a new event, failures and
/// removal.
private struct CalendarPresentation: ViewModifier {
  @Bindable var page: CalendarPage

  func body(content: Content) -> some View {
    content
      .sheet(item: $page.request) { CalendarConsent(request: $0, page: page) }
      .sheet(item: $page.newEvent) { NewEventForm(event: $0) }
      .alert(
        page.refusal ?? "",
        isPresented: Binding(get: { page.refusal != nil }, set: { if !$0 { page.refusal = nil } })
      ) {
        Button(page.catalog.text("common.ok")) {}
      }
      .alert(
        page.catalog.text("calendar.disconnectTitle"),
        isPresented: Binding(
          get: { page.disconnecting != nil }, set: { if !$0 { page.disconnecting = nil } }),
        presenting: page.disconnecting
      ) { connection in
        Button(page.catalog.text("calendar.disconnect"), role: .destructive) {
          Task { await page.disconnect(connection) }
        }
        Button(page.catalog.text("common.cancel"), role: .cancel) {}
      } message: {
        Text(
          page.catalog.text(
            "calendar.disconnectDetail",
            values: ["address": $0.address, "profile": page.profileName]))
      }
  }
}

extension View {
  #if os(iOS)
    /// The frames' sheet, whose glass is lighter in Light and opaque in Dark.
    func calendarSheet(_ colors: MailColors) -> some View {
      presentationDragIndicator(.visible).presentationBackground {
        Color.clear.glassEffect(.regular.tint(colors.glassTint), in: .rect)
          .overlay(colors.scheme == .dark ? colors.panel : colors.sheetGlassShade)
      }
    }
  #endif

  /// Reads the page's days while the view shows them, and presents what the page asks.
  public func calendarPage(_ page: CalendarPage) -> some View {
    task(id: page.reading) { await page.observe() }
      .task(id: page.holding) { await page.reload() }
      .modifier(CalendarPresentation(page: page))
  }
}

/// Explains what the separate permission does before Google asks for it.
struct CalendarConsent: View {
  let request: CalendarRequest
  let page: CalendarPage
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dismiss) private var dismiss

  private var colors: MailColors { MailColors(scheme: scheme) }
  private var catalog: InterfaceCatalog { page.catalog }
  #if os(macOS)
    private let body15 = Font.body, rowPadding: CGFloat = 13
    private let below: CGFloat = 0, above: CGFloat = 10
    private var card: Color { colors.quiet }
  #else
    private let body15 = Font.subheadline, rowPadding: CGFloat = 14.5
    private let below: CGFloat = 2, above: CGFloat = 12
    private var card: Color { colors.content }
  #endif

  var body: some View {
    let profile = ["profile": page.profileName]
    ScrollView {
      VStack(alignment: .leading, spacing: MailSpacing.m) {
        Text(catalog.text("calendar.consent.title")).font(.headline)
          .frame(maxWidth: .infinity, minHeight: 44).accessibilityAddTraits(.isHeader)
          #if os(iOS)
            .overlay(alignment: .leading) {
              Button {
                dismiss()
              } label: {
                GlassSymbol(symbol: "xmark", diameter: 44)
              }
              .buttonStyle(.plain).disabled(request.asking)
              .accessibilityLabel(catalog.text("calendar.close"))
            }
          #endif
          .padding(.bottom, below)
        Text(
          request.address.map {
            catalog.text(
              "calendar.consent.intro", values: profile.merging(["address": $0]) { $1 })
          } ?? catalog.text("calendar.consent.introAny", values: profile)
        )
        .font(body15).foregroundStyle(colors.secondary).padding(.horizontal, MailSpacing.l)
        VStack(alignment: .leading, spacing: 0) {
          row("calendar", "read")
          colors.separator.frame(height: 1)
          row("envelope.open", "mail")
          colors.separator.frame(height: 1)
          row("person.crop.rectangle.stack", "profile", values: profile)
        }
        .padding(.horizontal, MailSpacing.l)
        .background(card, in: .rect(cornerRadius: MailRadius.window))
        Text(request.message(catalog) ?? catalog.text("calendar.consent.footer"))
          .foregroundStyle(request.refusal == nil ? colors.secondary : colors.destructive)
          .font(body15).padding(.horizontal, MailSpacing.l)
        VStack(spacing: 10) {
          Button {
            Task { if await request.ask() { dismiss() } }
          } label: {
            ZStack {
              Text(catalog.text("calendar.consent.continue")).opacity(request.asking ? 0 : 1)
              if request.asking { ProgressView().controlSize(.small) }
            }
          }
          .buttonStyle(CalendarButton(tone: .primary, colors: colors, wide: true))
          .keyboardShortcut(.defaultAction).disabled(request.asking)
          Button(catalog.text("calendar.consent.notNow")) { dismiss() }
            .buttonStyle(CalendarButton(tone: .quiet, colors: colors, wide: true))
            .keyboardShortcut(.cancelAction).disabled(request.asking)
        }
        .padding(.top, above)
      }
      .padding(MailSpacing.l)
      #if os(iOS)
        .padding(.top, 13)
      #endif
    }
    .scrollBounceBehavior(.basedOnSize)
    .foregroundStyle(colors.primary)
    .interactiveDismissDisabled(request.asking)
    .onChange(of: request.refusal) {
      if let message = request.message(catalog) {
        AccessibilityNotification.Announcement(message).post()
      }
    }
    #if os(macOS)
      .frame(width: 370).fixedSize(horizontal: false, vertical: true)
    #else
      .calendarSheet(colors)
    #endif
  }

  private func row(_ symbol: String, _ key: String, values: [String: String] = [:]) -> some View {
    HStack(spacing: MailSpacing.m) {
      Image(systemName: symbol).foregroundStyle(colors.ink)
        #if os(iOS)
          .font(.callout)
        #endif
        .frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(catalog.text("calendar.consent." + key, values: values))
        Text(catalog.text("calendar.consent.\(key)Detail")).font(.footnote)
          .foregroundStyle(colors.secondary)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, rowPadding).accessibilityElement(children: .combine)
  }
}

/// Stands in for the events while there are none to list.
struct CalendarMessage: View {
  let page: CalendarPage
  /// Opens the list of calendars. Nil where that list is on screen.
  let choose: (() -> Void)?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = MailColors(scheme: scheme)
    let catalog = page.catalog
    VStack(spacing: MailSpacing.l) {
      switch page.content {
      case .loading: ProgressView()
      case .unreadable:
        text("calendar.unreadable")
        Button(catalog.text("common.retry")) { Task { await page.refresh() } }
          .buttonStyle(CalendarButton(tone: .quiet, colors: colors))
      case .unconnected:
        text("calendar.connectDetail")
        Button(catalog.text("calendar.connect"), action: page.connect)
          .buttonStyle(CalendarButton(tone: .primary, colors: colors))
      case .unselected:
        text("calendar.chooseDetail")
        if let choose {
          Button(catalog.text("calendar.choose"), action: choose)
            .buttonStyle(CalendarButton(tone: .quiet, colors: colors))
        }
      case .events: EmptyView()
      }
    }
    .foregroundStyle(colors.secondary).padding(MailSpacing.l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func text(_ key: String) -> some View {
    Text(page.catalog.text(key)).multilineTextAlignment(.center)
  }
}

/// The accounts whose events may be out of date, each with what can bring them back.
struct CalendarNotices: View {
  let page: CalendarPage
  let notices: [CalendarPage.Notice]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    let colors = MailColors(scheme: scheme)
    #if os(macOS)
      let detail = Font.caption.weight(.medium)
      let (gap, inset): (CGFloat, CGFloat) = (3, 5)
    #else
      let detail = Font.subheadline
      let (gap, inset): (CGFloat, CGFloat) = (2, 6)
    #endif
    ForEach(notices) { notice in
      let layout =
        type.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: MailSpacing.s))
        : AnyLayout(HStackLayout(spacing: MailSpacing.m))
      layout {
        let label = Label {
          VStack(alignment: .leading, spacing: gap) {
            Text(notice.title).fontWeight(.semibold).foregroundStyle(colors.primary)
            if !notice.detail.isEmpty {
              Text(notice.detail).font(detail).foregroundStyle(colors.secondary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(colors.warning)
            .accessibilityHidden(true)
        }
        #if os(macOS)
          .labelStyle(CenteredLabel())
        #endif
        label.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityElement(children: .combine)
        Button(page.catalog.text(notice.signIn ? "calendar.signIn" : "common.retry")) {
          Task { await page.resolve(notice) }
        }
        .buttonStyle(CalendarButton(tone: .quiet, colors: colors, notice: true))
        .disabled(page.isReading)
      }
      .padding(.horizontal, MailSpacing.m).padding(.vertical, inset)
      .background(colors.warning.opacity(0.14), in: .rect(cornerRadius: MailRadius.card))
      .transition(.opacity)
    }
  }
}

#if os(macOS)
  /// The system's label puts its symbol beside the first line.
  private struct CenteredLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: MailSpacing.s) {
        configuration.icon
        configuration.title
      }
    }
  }
#endif

/// The accounts' calendars, each with a checkbox in Google's color, and how fresh they are.
struct CalendarSources: View {
  let page: CalendarPage
  var scale: CGFloat = 1
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let colors = MailColors(scheme: scheme)
    let text = scale == 1 ? MailType.standard : .ipadList
    VStack(alignment: .leading, spacing: MailSpacing.l) {
      ForEach(page.sources) { source in
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: MailSpacing.xs) {
            Text(page.catalog.source(source.connection.address))
              .lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let notice = page.notices.first(where: { $0.id == source.id }) {
              Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(colors.warning)
                .accessibilityLabel(notice.title)
            }
          }
          .font(.caption.weight(.medium)).foregroundStyle(colors.secondary)
          .padding(.bottom, scale == 1 ? MailSpacing.xs : MailSpacing.s)
          .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
          ForEach(source.calendars) { calendar in
            Toggle(
              isOn: Binding(
                get: { page.isSelected(calendar.id) },
                set: { page.select(calendar.id, $0, in: source.connection) })
            ) {
              Text(calendar.name).font(text.body).lineLimit(2)
            }
            .toggleStyle(CalendarCheckbox(calendar: calendar, scale: scale, colors: colors))
          }
        }
      }
    }
  }
}

private struct CalendarCheckbox: ToggleStyle {
  let calendar: PersonalCalendar
  let scale: CGFloat
  let colors: MailColors

  func makeBody(configuration: Configuration) -> some View {
    let white = calendar.takesWhite
    return Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: MailSpacing.s * scale) {
        RoundedRectangle(cornerRadius: 4 * scale)
          .fill(configuration.isOn ? calendar.tint : .clear)
          // A color too light for a white mark is also faint on a light page.
          .strokeBorder(configuration.isOn && white ? .clear : colors.secondary)
          .overlay {
            if configuration.isOn {
              Image(systemName: "checkmark").font(.system(size: 8 * scale, weight: .bold))
                .foregroundStyle(white ? .white : .black)
            }
          }
          .frame(width: 14 * scale, height: 14 * scale)
        configuration.label.foregroundStyle(colors.primary)
        Spacer(minLength: 0)
      }
      .frame(minHeight: scale == 1 ? 26 : 44).contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }
    }
  }
}

/// A month whose days open in the window.
struct MiniMonth: View {
  let page: CalendarPage
  var scale: CGFloat = 1
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = MailColors(scheme: scheme)
    let touch = scale != 1
    let shown = page.shownDays
    VStack(alignment: .leading, spacing: touch ? 5 : MailSpacing.s) {
      Text(page.monthTitle).font(.subheadline.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          ForEach(page.month[0], id: \.self) { day in
            Text(page.format(day) { $0.weekday(.narrow) })
              .font(.caption.weight(.medium)).foregroundStyle(colors.secondary)
              .frame(maxWidth: .infinity, minHeight: 21 * scale).accessibilityHidden(true)
          }
        }
        ForEach(page.month, id: \.first) { week in
          HStack(spacing: 0) {
            ForEach(week, id: \.self) { day in
              // A month is on screen as a whole, and keeps one day selected.
              cell(
                day, shown: page.layout == .month ? day == page.day : shown.contains(day),
                touch: touch, colors: colors)
            }
          }
          .background {
            if page.layout == .week, week.contains(page.day) {
              colors.quiet.frame(height: touch ? 32 : 20)
                .clipShape(.rect(cornerRadius: touch ? 7 : 5))
            }
          }
        }
      }
    }
    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
  }

  private func cell(_ day: CalendarDate, shown: Bool, touch: Bool, colors: MailColors)
    -> some View
  {
    // A week shows as a band, and the disc is today's.
    let filled = day == (page.layout == .week ? page.today : page.day)
    return Button {
      page.day = day
    } label: {
      Text(page.format(day) { $0.day() })
        .font(touch ? .subheadline.weight(.medium) : .caption.weight(.medium))
        .foregroundStyle(
          filled
            ? colors.accentOnFill
            : day.month == page.day.month ? colors.primary : colors.secondary
        )
        .frame(maxWidth: .infinity, minHeight: touch ? 32 * scale : 21)
        .background {
          DayMark(selected: filled, today: day == page.today, colors: colors)
            .padding(page.layout == .week ? 1.5 : 0)
        }
        .contentShape(.rect)
    }
    .buttonStyle(.plain).accessibilityLabel(page.spoken(day))
    .accessibilityAddTraits(shown ? .isSelected : [])
  }
}

/// The disc behind the shown day, or the ring around today.
struct DayMark: View {
  let selected, today: Bool
  let colors: MailColors

  var body: some View {
    if selected {
      Circle().fill(colors.accent)
    } else if today {
      Circle().strokeBorder(colors.accent)
    }
  }
}

/// One day by the hour, for iPad and the Mac.
struct DayGrid: View {
  @Bindable var page: CalendarPage
  var scale: CGFloat = 1
  @State private var position = ScrollPosition()
  @State private var width: CGFloat = 0
  @Environment(\.colorScheme) private var scheme

  private var colors: MailColors { MailColors(scheme: scheme) }
  private var hour: CGFloat { 60 * scale }
  private var gutter: CGFloat { 52 * scale }
  #if os(iOS)
    private let touch: CGFloat = 44
  #else
    private let touch: CGFloat = 0
  #endif
  private let small = Font.caption.weight(.medium)
  /// What this device holds usually shows at once, before this can be seen.
  private let late = AnyTransition.opacity.animation(.easeIn(duration: 0.3))

  var body: some View {
    let events = page.events(on: page.day)
    let allDay = events.filter { if case .allDay = $0.time { true } else { false } }
    VStack(spacing: 0) {
      header(allDay)
      colors.separator.frame(height: 1)
      if let interval = page.day.interval(in: page.zone) {
        ScrollView {
          hours(interval, DayBlock.blocks(events, in: interval))
            .padding(.top, scale == 1 ? 7 : 10).padding(.bottom, MailSpacing.s)
        }
        .scrollPosition($position).refreshable { await page.refresh() }
        .onChange(of: page.day, initial: true) { position.scrollTo(y: page.opening * hour) }
        .onChange(of: page.opening) {
          // The day's events can arrive after it opened, and leave alone what the person scrolled.
          if !position.isPositionedByUser { position.scrollTo(y: page.opening * hour) }
        }
        .onScrollGeometryChange(for: CGFloat.self) {
          $0.containerSize.height
        } action: { _, _ in
          // A notice that slides in moves the hours by a few points on the Mac.
          if !position.isPositionedByUser { position.scrollTo(y: page.opening * hour) }
        }
      }
    }
    .background(alignment: .leading) {
      colors.separator.frame(width: 1).padding(.leading, gutter).padding(.top, MailSpacing.xs)
    }
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  private func header(_ allDay: [CalendarEvent]) -> some View {
    VStack(spacing: 9 * scale) {
      HStack(spacing: 4 * scale) {
        Text(page.format(page.day) { $0.weekday(.abbreviated) }).foregroundStyle(colors.secondary)
        let today = page.day == page.today
        Text(page.format(page.day) { $0.day() }).fontWeight(.semibold)
          .foregroundStyle(today ? colors.accentOnFill : colors.primary)
          .frame(width: 24 * scale)
          .background {
            DayMark(selected: today, today: today, colors: colors).frame(height: 24 * scale)
          }
      }
      .font(scale == 1 ? .subheadline : .footnote)
      .frame(maxWidth: .infinity, minHeight: 24 * scale).padding(.leading, gutter)
      .accessibilityElement().accessibilityLabel(page.spoken(page.day))
      .accessibilityAddTraits(.isHeader)
      HStack(alignment: .top, spacing: 0) {
        Text(page.catalog.text("calendar.allDay")).font(small).foregroundStyle(colors.secondary)
          .frame(width: gutter - MailSpacing.s, height: 22 * scale, alignment: .trailing)
          .padding(.trailing, MailSpacing.s).accessibilityHidden(true)
        Group {
          // Three or more events each need their own height of a touch.
          let shown = touch > 0 ? 2 : 4
          if allDay.count > shown {
            // Half a chip shows that more follow, and the hours keep their place. A selected
            // event's outline needs 2pt on every side.
            ScrollView { chips(allDay, pitch: max(touch, 22 * scale + 2)).padding(.vertical, 2) }
              .frame(height: CGFloat(shown) * max(touch, 22 * scale + 2) + 11 * scale + 2)
              .padding(.top, -2)
          } else {
            chips(allDay)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 22 * scale, alignment: .top)
      }
    }
    .padding(.top, 7 * scale).padding(.bottom, 10 * scale)
  }

  /// Events that scroll stand `pitch` apart, and take touches from the space below them.
  private func chips(_ allDay: [CalendarEvent], pitch: CGFloat? = nil) -> some View {
    VStack(spacing: pitch.map { $0 - 22 * scale } ?? 2) {
      ForEach(allDay) { event in
        // The outer chips take touches from the free space around them.
        let free = max(0, touch - 22 * scale) / (allDay.count == 1 ? 2 : 1)
        chip(
          event, above: pitch == nil && event.id == allDay.first?.id ? free : 0,
          below: pitch != nil || event.id == allDay.last?.id ? free : 0)
      }
    }
    .padding(.bottom, pitch == nil ? 0 : max(0, touch - 22 * scale))
    .padding(.leading, 2 * scale).padding(.trailing, 2)
  }

  private func hours(_ interval: DateInterval, _ blocks: [DayBlock]) -> some View {
    // On the days when clocks change, 23 or 25 lines name the hours that really pass.
    let count = Int((interval.duration / 3600).rounded(.up))
    return ZStack(alignment: .topLeading) {
      if page.isIncomplete {
        colors.quiet.padding(.leading, gutter).transition(late)
      }
      VStack(spacing: 0) {
        ForEach(0..<count, id: \.self) { index in
          HStack(alignment: .top, spacing: 0) {
            Text(page.hour(interval.start.addingTimeInterval(TimeInterval(index) * 3600)))
              .font(small).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(colors.secondary)
              .frame(width: gutter - MailSpacing.s, height: 14, alignment: .trailing)
              .padding(.trailing, MailSpacing.s).offset(y: -7).accessibilityHidden(true)
            colors.separator.frame(height: 1)
          }
          .frame(height: hour, alignment: .top)
        }
      }
      // A short event also takes touches from the free space around it.
      let targets = Dictionary(
        zip(
          blocks.map(\.id),
          blocks.map(box).extended(to: touch, within: interval.duration / 3600 * hour)),
        uniquingKeysWith: { first, _ in first })
      ForEach(blocks.filter { box($0).height < touch }) { block in
        let box = targets[block.id] ?? .zero
        Button {
          page.open = block.event.id
        } label: {
          Color.clear.contentShape(.rect)
        }
        .buttonStyle(.plain).frame(width: box.width, height: box.height)
        .offset(x: box.minX, y: box.minY).accessibilityHidden(true)
      }
      ZStack(alignment: .topLeading) {
        ForEach(blocks) { block in
          let box = box(block)
          // The frames draw a quarter of an hour a little longer than it lasts, to hold its title.
          chip(block.event, height: max(box.height, 16 * scale)).frame(width: box.width)
            .offset(x: box.minX, y: box.minY).accessibilitySortPriority(-block.start)
            // The next event leaves the selected one's outline whole.
            .zIndex(page.open == block.event.id ? 1 : 0)
        }
      }
      if page.day == page.today { now(interval) }
      if page.isLookingUp {
        ProgressView().frame(maxWidth: .infinity).padding(.leading, gutter)
          .offset(y: page.opening * hour + 18).transition(late)
      }
      if let loading = page.loading(on: [page.day]) {
        Text(loading).font(small).foregroundStyle(colors.secondary).multilineTextAlignment(.center)
          .padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.s)
          .background(colors.content, in: .capsule)
          .frame(maxWidth: .infinity).padding(.leading, gutter).offset(y: page.opening * hour + 18)
      }
    }
    .frame(height: interval.duration / 3600 * hour, alignment: .top)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      width = $0
    }
    .accessibilityElement(children: .contain)
  }

  private func box(_ block: DayBlock) -> CGRect {
    let part = max(0, width - gutter - 2) / CGFloat(block.columns)
    return CGRect(
      x: gutter + 2 + part * CGFloat(block.column), y: block.start / 3600 * hour + 1,
      width: max(0, part - 2), height: (block.end - block.start) / 3600 * hour - 1)
  }

  private func now(_ interval: DateInterval) -> some View {
    TimelineView(.everyMinute) { context in
      HStack(spacing: 0) {
        Circle().frame(width: 8, height: 8)
        Rectangle().frame(height: 2)
      }
      .foregroundStyle(.red)
      .padding(.leading, gutter - 4)
      .offset(y: context.date.timeIntervalSince(interval.start) / 3600 * hour - 4)
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }

  private func chip(
    _ event: CalendarEvent, height: CGFloat? = nil, above: CGFloat = 0, below: CGFloat = 0
  ) -> some View {
    EventChip(
      page: page, event: event, day: page.day, scale: scale, height: height, above: above,
      below: below, radius: 3 * scale,
      isOpen: Binding(
        get: { page.open == event.id },
        set: { if $0 { page.open = event.id } else if page.open == event.id { page.open = nil } }))
  }
}

/// An event, by its length or as an all-day chip, with the space around it that takes touches. It
/// opens the event's details.
struct EventChip: View {
  let page: CalendarPage
  let event: CalendarEvent
  let day: CalendarDate
  var scale: CGFloat = 1
  /// Nil for an all-day event.
  var height: CGFloat?
  var above: CGFloat = 0
  var below: CGFloat = 0
  var radius: CGFloat = 4
  /// One of the week's narrow events, whose details open beside it.
  var narrow = false
  var focused = false
  @Binding var isOpen: Bool
  /// iPad's week has narrow days.
  @ScaledMetric(relativeTo: .caption) private var weekText = 11.5
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = MailColors(scheme: scheme)
    let tint = page.calendar(of: event)?.tint ?? .gray
    let size = height ?? 22 * scale
    Button {
      isOpen = true
    } label: {
      HStack(alignment: .top, spacing: MailSpacing.xs) {
        if height != nil { tint.frame(width: 3 * scale) }
        VStack(alignment: .leading, spacing: 0) {
          // Gives way to larger type.
          if height != nil { Spacer(minLength: 0).frame(maxHeight: 3 * scale) }
          Text(page.title(event)).foregroundStyle(colors.primary)
          if size >= 34 * scale {
            Text(narrow ? page.start(event, on: day) : page.time(event, on: day))
              .foregroundStyle(colors.eventTime(tint))
              // Half of a day on iPad has no room for 10:00 AM.
              .minimumScaleFactor(narrow && scale > 1 ? 0.75 : 1)
          }
        }
        // The hour lines stay out of the text.
        .font(
          narrow && scale > 1 ? .system(size: weekText, weight: .medium) : .caption.weight(.medium)
        )
        .lineLimit(1).background(colors.eventFill(tint))
        .padding(.leading, height == nil ? 6 * scale : 0)
        .frame(maxHeight: height == nil ? .infinity : nil)
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, minHeight: size, maxHeight: size, alignment: .topLeading)
      .background(
        page.isIncomplete(on: day) ? colors.eventFill(tint) : tint.opacity(colors.eventTint)
      )
      .clipShape(.rect(cornerRadius: radius))
      .padding(.top, above).padding(.bottom, below).contentShape(.rect)
      .padding(.top, -above).padding(.bottom, -below)
    }
    .buttonStyle(.plain)
    #if os(macOS)
      .overlay {
        if isOpen || focused {
          // Around the event, so that its bar stays visible.
          RoundedRectangle(cornerRadius: radius + 2).strokeBorder(colors.accent, lineWidth: 2)
          .padding(-2)
        }
      }
    #endif
    .accessibilityLabel(page.spoken(event, on: day))
    .popover(isPresented: $isOpen, arrowEdge: arrowEdge) {
      // Many attendees scroll.
      ViewThatFits(in: .vertical) {
        details
        ScrollView { details }
      }
      .frame(maxHeight: 640)
      #if os(macOS)
        // Over the system's glass, which is too light in Dark for secondary text.
        .presentationBackground(colors.panel.opacity(0.75))
      #else
        .background {
          ArrowlessPopover(
            above: nil, gap: narrow ? MailSpacing.m : MailSpacing.s, beside: narrow)
        }
      #endif
    }
  }

  private var arrowEdge: Edge {
    #if os(macOS)
      narrow ? .trailing : .top
    #else
      // Without an arrow at its top or bottom, ArrowlessPopover leaves no room for the last line.
      .trailing
    #endif
  }

  private var details: some View {
    EventDetails(page: page, event: event).padding(.horizontal, MailSpacing.l)
      .padding(.vertical, 14).frame(width: scale == 1 ? 300 : 360)
  }
}

/// An event's time, place, calendar and people. Nothing here changes the event.
struct EventDetails: View {
  let page: CalendarPage
  let event: CalendarEvent
  /// iPhone's sheet names the event in its own title.
  var titled = true
  @Environment(\.colorScheme) private var scheme
  #if os(macOS)
    private let strong = Font.title3.weight(.semibold), line = Font.subheadline
    private let small = Font.subheadline, note = Font.caption.weight(.medium)
    private let spacing: CGFloat = 6, above: CGFloat = 3, below: CGFloat = 3, lines: CGFloat = 0
    private let heading: CGFloat = 0
  #else
    private let strong = Font.headline, line = Font.subheadline
    private let small = Font.footnote, note = Font.footnote
    private let spacing = MailSpacing.m, above: CGFloat = 0, below = MailSpacing.m
    private let lines: CGFloat = 2, heading: CGFloat = 1.5
  #endif

  var body: some View {
    let colors = MailColors(scheme: scheme)
    VStack(alignment: .leading, spacing: spacing) {
      if titled {
        Text(page.title(event)).font(strong).accessibilityAddTraits(.isHeader)
          .padding(.bottom, heading)
      }
      Text(page.when(event)).font(titled ? small : .body)
        .foregroundStyle(titled ? colors.secondary : colors.primary)
      if let place = event.location, !place.isEmpty {
        Text(place).font(titled ? small : line).foregroundStyle(colors.secondary)
          .textSelection(.enabled)
      }
      if let calendar = page.calendar(of: event) { source(calendar, colors) }
      let attendees = page.attendees(event)
      if !attendees.isEmpty {
        if titled { colors.separator.frame(height: 1) }
        VStack(alignment: .leading, spacing: lines) {
          Text(page.catalog.text("calendar.attendees")).font(note).foregroundStyle(colors.secondary)
            .accessibilityAddTraits(.isHeader).padding(.bottom, below - lines)
          ForEach(attendees) { Text($0.text).font(line) }
        }
        .padding(.top, titled ? above : MailSpacing.xs)
      }
    }
    .foregroundStyle(colors.primary).fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func source(_ calendar: PersonalCalendar, _ colors: MailColors) -> some View
  {
    #if os(macOS)
      HStack(spacing: 6) {
        // As in the frames, a little below the middle of the text.
        Circle().fill(calendar.tint).frame(width: 10, height: 10).offset(y: 2)
          .accessibilityHidden(true)
        Text(
          page.catalog.text(
            "calendar.eventCalendar",
            values: ["calendar": calendar.name, "address": calendar.account])
        )
        .font(line)
      }
      .padding(.top, 6).padding(.bottom, 8)
    #else
      HStack(spacing: MailSpacing.m) {
        Circle().fill(calendar.tint).frame(width: 12, height: 12).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: titled ? 0 : 2) {
          Text(calendar.name).font(titled ? line : .body)
          Text(page.catalog.source(calendar.account)).font(titled ? small : line)
            .foregroundStyle(colors.secondary)
        }
      }
      .accessibilityElement(children: .combine)
      .padding(.horizontal, titled ? 0 : MailSpacing.l)
      .padding(.vertical, titled ? MailSpacing.xs : MailSpacing.m)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(titled ? .clear : colors.quiet, in: .rect(cornerRadius: MailRadius.window))
    #endif
  }
}

/// How old the events are, which the account that waited longest decides.
struct CalendarFreshness: View {
  let page: CalendarPage
  /// The days on screen.
  let days: [CalendarDate]
  /// A line of its own for the accounts that couldn't refresh.
  var splits = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let lines = splits ? page.freshnessLines(on: days) : [page.freshness(on: days)]
      VStack(alignment: .leading, spacing: 0) {
        ForEach(lines.compactMap(\.self), id: \.self) { Text($0) }
      }
      .foregroundStyle(MailColors(scheme: scheme).secondary)
    }
  }
}

/// The hours of one day or of a week, with whatever needs the person's attention above
/// them, or the message that stands in for them.
struct CalendarDay: View {
  let page: CalendarPage
  var scale: CGFloat = 1
  let choose: (() -> Void)?

  var body: some View {
    CalendarPane(page: page) {
      if page.content != .events {
        CalendarMessage(page: page, choose: choose)
      } else if page.layout == .day {
        // The frames' iPad pane ends before the window does.
        DayGrid(page: page, scale: scale).padding(.trailing, scale == 1 ? 0 : MailSpacing.s)
      } else {
        WeekGrid(page: page, scale: scale).padding(.trailing, scale == 1 ? 0 : MailSpacing.s)
      }
    }
  }
}

/// The accounts' notices, which scroll when they would take more than two fifths of the pane, above
/// the rest of it.
struct CalendarPane<Content: View>: View {
  let page: CalendarPage
  @ViewBuilder let content: Content
  @State private var height: CGFloat = 0
  @State private var noticesHeight: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let notices = page.notices
    VStack(spacing: 0) {
      ScrollView {
        VStack(spacing: MailSpacing.s) { CalendarNotices(page: page, notices: notices) }
          .padding(.horizontal, MailSpacing.l)
          #if os(macOS)
            .padding(.top, notices.isEmpty ? 0 : 6)
            .padding(.bottom, notices.isEmpty ? 0 : MailSpacing.xs)
          #endif
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            noticesHeight = $0
          }
      }
      .scrollBounceBehavior(.basedOnSize).frame(height: min(noticesHeight, height * 0.4))
      content
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      height = $0
    }
    .animation(reduceMotion ? nil : .default, value: notices)
    .animation(reduceMotion ? nil : .default, value: noticesHeight)
  }
}
