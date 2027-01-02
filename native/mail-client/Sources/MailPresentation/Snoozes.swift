import Foundation
import MailEngine
import SwiftUI

/// A time that the Snooze menu offers, on the hour in the device's time zone.
public enum SnoozeTime: String, CaseIterable, Sendable {
  case laterToday, tonight, tomorrow, weekend, nextWeek

  public var symbol: String { self == .tonight ? "moon" : "clock" }

  /// Nil once it has passed, or where another choice already names the same morning.
  public func date(after now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
    func next(_ hour: Int, weekday: Int? = nil) -> Date? {
      calendar.nextDate(
        after: now, matching: DateComponents(hour: hour, minute: 0, weekday: weekday),
        matchingPolicy: .nextTime)
    }
    let weekday = calendar.component(.weekday, from: now)
    switch self {
    case .laterToday: return next(18).flatMap { calendar.isDate($0, inSameDayAs: now) ? $0 : nil }
    case .tonight: return next(21).flatMap { calendar.isDate($0, inSameDayAs: now) ? $0 : nil }
    case .tomorrow:
      return calendar.date(byAdding: .day, value: 1, to: now).flatMap {
        calendar.date(bySettingHour: 8, minute: 0, second: 0, of: $0)
      }
    case .weekend: return weekday == 1 || weekday == 7 ? nil : next(9, weekday: 7)
    // On a Monday morning, that is not today.
    case .nextWeek:
      return weekday == 1
        ? nil
        : next(8, weekday: 2).flatMap {
          calendar.isDate($0, inSameDayAs: now)
            ? calendar.date(byAdding: .day, value: 7, to: $0) : $0
        }
    }
  }
}

extension InterfaceCatalog {
  /// The moment under a choice: "Today, 18:00" or "Tue 13 Oct, 8:00".
  public func snoozeMoment(
    _ date: Date, now: Date = .now, calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    let time = clock(date, zone: calendar.timeZone)
    return calendar.isDate(date, inSameDayAs: now)
      ? text("snooze.todayAt", values: ["time": time])
      : text("snooze.dateAt", values: ["date": snoozeDay(date, calendar), "time": time])
  }

  private func snoozeDay(_ date: Date, _ calendar: Calendar) -> String {
    date.formatted(
      Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        .weekday(.abbreviated).day().month(.abbreviated))
  }

  /// When a Snoozed row returns, in place of the time it was received.
  func snoozeStamp(
    _ snooze: Snooze, compact: Bool = false, now: Date = .now,
    calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    guard case .until(let date) = snooze else { return text("snooze.onReply") }
    let time = clock(date, zone: calendar.timeZone)
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
      ).day ?? 0
    switch days {
    case ...0:
      return text(compact ? "snooze.todayAt_iphone" : "snooze.todayAt", values: ["time": time])
    case 1: return text("snooze.tomorrow")
    case 2..<7:
      let day = date.formatted(
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
          .weekday(.abbreviated))
      return text("snooze.dayAt", values: ["day": day, "time": time])
    default: return snoozeDay(date, calendar)
    }
  }

  /// "Snoozed until today at 18:00", for the reader's notice and for VoiceOver in the list.
  func snoozedUntil(
    _ snooze: Snooze, now: Date = .now, calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    guard case .until(let date) = snooze else { return text("snooze.untilReply") }
    let time = clock(date, zone: calendar.timeZone)
    if calendar.isDate(date, inSameDayAs: now) {
      return text("snooze.untilToday", values: ["time": time])
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(date, inSameDayAs: tomorrow)
    {
      return text("snooze.untilTomorrow", values: ["time": time])
    }
    return text("snooze.untilDate", values: ["date": snoozeDay(date, calendar), "time": time])
  }

  func snoozeZone(at date: Date, zone: TimeZone = .current) -> String {
    let style: TimeZone.NameStyle =
      zone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard
    let city = String(zone.identifier.split(separator: "/").last ?? "")
    return text(
      "snooze.zone",
      values: [
        "zone": zone.localizedName(for: style, locale: locale) ?? zone.identifier,
        "city": city.replacing("_", with: " "),
      ])
  }

  /// Says what the list does not show: the Thread left it, or came back.
  func announceSnooze(_ snooze: Snooze?) {
    AccessibilityNotification.Announcement(snooze.map { snoozedUntil($0) } ?? text("snooze.ended"))
      .post()
  }
}

/// Says when the open message's Thread returns to the Inbox, and offers to change or end that.
struct SnoozeNotice<Change: View>: View {
  let snooze: Snooze
  let compact: Bool
  let colors: MailColors
  let catalog: InterfaceCatalog
  let end: () -> Void
  @ViewBuilder let change: Change

  var body: some View {
    #if os(macOS)
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        symbol.foregroundStyle(colors.ink)
        VStack(alignment: .leading, spacing: 2) {
          Text(catalog.snoozedUntil(snooze)).fontWeight(.semibold)
          detail
          actions.padding(.top, 6)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, MailSpacing.m).padding(.horizontal, 14)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
    #else
      VStack(alignment: .leading, spacing: MailSpacing.xs * scale) {
        HStack(alignment: .firstTextBaseline, spacing: compact ? MailSpacing.xs : 5) {
          symbol.font(.footnote).foregroundStyle(colors.secondary)
            .frame(width: compact ? 14.5 : nil)
            // The frame's iPad clock stands above the baseline of its title.
            .offset(y: compact ? 0 : -2.5)
          Text(catalog.snoozedUntil(snooze)).fontWeight(.semibold)
        }
        // The frame's first line takes only its letters' height.
        .padding(.vertical, compact ? -1.3 : 0)
        detail.lineHeight(.multiple(factor: compact ? 16.0 / 13 : 18.0 / 15))
          .padding(.top, compact ? 0 : -2.5)
        actions.fontWeight(.semibold)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(compact ? 12 : 13.8)
      .background(colors.quiet, in: .rect(cornerRadius: compact ? MailRadius.card : 11.5))
    #endif
  }

  private var scale: CGFloat {
    #if os(macOS)
      1
    #else
      compact ? 1 : MailScale.ipadList
    #endif
  }

  private var symbol: some View { Image(systemName: "clock").accessibilityHidden(true) }

  private var detail: some View {
    Text(catalog.text("snooze.detail")).foregroundStyle(colors.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var actions: some View {
    HStack(spacing: MailSpacing.s * scale) {
      Button(catalog.text("snooze.end"), action: end)
      change
    }
  }
}

/// A line of small text that starts with a clock.
struct ClockLine: View {
  let text: String

  var body: some View {
    HStack(alignment: alignment, spacing: 6) {
      Image(systemName: "clock").font(symbol).frame(width: 14).accessibilityHidden(true)
      Text(text)
    }
  }

  #if os(macOS)
    private let symbol = Font.subheadline
    private let alignment = VerticalAlignment.firstTextBaseline
  #else
    private let symbol = Font.caption2
    private let alignment = VerticalAlignment.center
  #endif
}

/// Choose Date & Time…: the system's calendar and time. Days before today cannot be chosen, and
/// Snooze waits for a time that has not passed.
public struct SnoozeDatePicker: View {
  let catalog: InterfaceCatalog
  let compact: Bool
  let back: (() -> Void)?
  let cancel: () -> Void
  let set: (Date) -> Void
  @State private var date: Date
  /// The latest instant that Snooze found passed, so a time that passed while open shows it.
  @State private var checked = Date.distantPast
  @Environment(\.colorScheme) private var scheme

  public init(
    catalog: InterfaceCatalog, start: Date, compact: Bool = false, back: (() -> Void)? = nil,
    cancel: @escaping () -> Void, set: @escaping (Date) -> Void
  ) {
    self.catalog = catalog
    self.compact = compact
    self.back = back
    self.cancel = cancel
    self.set = set
    _date = State(initialValue: start)
  }

  private var colors: MailColors { MailColors(scheme: scheme) }

  public var body: some View {
    TimelineView(.everyMinute) { timeline in
      let passed = date <= max(timeline.date, checked)
      VStack(alignment: .leading, spacing: MailSpacing.m) {
        heading
        DatePicker(
          catalog.text("snooze.until"), selection: $date,
          in: Calendar.autoupdatingCurrent.startOfDay(for: timeline.date)...,
          displayedComponents: .date
        )
        .datePickerStyle(.graphical).labelsHidden().tint(colors.accent)
        .frame(maxWidth: .infinity)
        HStack {
          Text(catalog.text("snooze.time")).accessibilityHidden(true)
          Spacer()
          DatePicker(
            catalog.text("snooze.time"), selection: $date, displayedComponents: .hourAndMinute
          )
          #if os(macOS)
            .datePickerStyle(.stepperField)
          #endif
          .labelsHidden()
        }
        .padding(.leading, compact ? 5 : 0)
        if passed {
          Label(catalog.text("snooze.timePassed"), systemImage: "exclamationmark.triangle.fill")
            .font(caption).foregroundStyle(colors.destructive)
        }
        if !compact { colors.separator.frame(height: 1) }
        zone.font(caption).foregroundStyle(colors.secondary)
          .fixedSize(horizontal: false, vertical: true)
        if compact { confirm(passed: passed) } else { buttons(passed: passed) }
      }
      .onChange(of: passed) {
        if passed {
          AccessibilityNotification.Announcement(catalog.text("snooze.timePassed")).post()
        }
      }
    }
    .foregroundStyle(colors.primary)
  }

  private func submit() {
    if date > .now { set(date) } else { checked = .now }
  }

  private var title: some View {
    Label(catalog.text("snooze.until"), systemImage: "clock").fontWeight(.semibold)
      .accessibilityAddTraits(.isHeader)
  }

  private func buttons(passed: Bool) -> some View {
    HStack(spacing: MailSpacing.s) {
      Spacer()
      Button(catalog.text("common.cancel"), action: cancel)
        .keyboardShortcut(.cancelAction)
        .buttonStyle(SnoozeButton(colors: colors))
      Button(catalog.text("snooze.set"), action: submit)
        .keyboardShortcut(.defaultAction).fontWeight(.semibold)
        .buttonStyle(SnoozeButton(colors: colors, prominent: true))
        .disabled(passed)
    }
  }

  private func confirm(passed: Bool) -> some View {
    Button(action: submit) {
      Text(catalog.text("snooze.set")).font(.headline).foregroundStyle(colors.accentOnFill)
        .frame(maxWidth: .infinity, minHeight: 50).background(colors.accent, in: .capsule)
    }
    .buttonStyle(.plain).disabled(passed).opacity(passed ? 0.35 : 1)
  }

  #if os(macOS)
    private let caption = Font.subheadline
    private var heading: some View { title.labelStyle(Heading()).offset(y: -3) }
    private var zone: some View { ClockLine(text: catalog.snoozeZone(at: date)) }
  #else
    private var caption: Font { .footnote }

    @ViewBuilder private var zone: some View {
      let text = catalog.snoozeZone(at: date)
      if compact {
        ClockLine(text: text).padding(.leading, 5).padding(.vertical, MailSpacing.xs)
      } else {
        ClockLine(text: text).lineHeight(.multiple(factor: 16.0 / 13))
          .padding(.bottom, -2)
      }
    }

    @ViewBuilder private var heading: some View {
      if compact {
        ZStack {
          Text(catalog.text("snooze.until")).font(.headline).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity)
          if let back {
            Button(catalog.text("message.back"), systemImage: "chevron.left", action: back)
              .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(.circle)
              .buttonStyle(.plain)
              .glassEffect(.regular.tint(colors.glassTint).interactive(), in: .circle)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .frame(minHeight: 44)
      } else {
        title
      }
    }
  #endif
}

/// The message whose Snooze page is open, and whether that starts at the calendar.
struct SnoozeRequest: Identifiable {
  let row: MailboxProjection.Row
  var choosing = false
  var id: MailboxProjection.ID { row.id }

  /// Where its calendar starts.
  var start: Date {
    if case .until(let date) = row.snooze { return date }
    return SnoozeTime.tomorrow.date(after: .now) ?? .now
  }
}

#if os(macOS)
  /// The frame sets the title closer to its symbol than a Label does.
  private struct Heading: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: 5) {
        configuration.icon
        configuration.title
      }
    }
  }
#endif

struct SnoozeButton: ButtonStyle {
  let colors: MailColors
  var prominent = false
  @Environment(\.isEnabled) private var enabled
  #if os(macOS)
    private let scale: CGFloat = 1
  #else
    private let scale = MailScale.ipadList
  #endif

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(prominent ? colors.accentOnFill : colors.primary)
      .padding(.horizontal, MailSpacing.m * scale).frame(minHeight: 28 * scale)
      .background(
        prominent ? colors.accent : colors.quiet,
        in: .rect(cornerRadius: MailRadius.control * scale)
      )
      .contentShape(.rect)
      .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
      #if os(iOS)
        .touchTarget(height: 28 * scale)
      #endif
  }
}

#if os(macOS)

  /// Opens the Snooze menu below itself.
  struct MacSnoozeChange: View {
    let inbox: MacInbox
    @State private var frame = CGRect.zero

    var body: some View {
      Button(inbox.catalog.text("snooze.change")) { inbox.showSnooze(frame) }
        .disabled(!inbox.allows(.snooze))
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: {
          frame = $0
        }
    }
  }

  /// Choose Date & Time…, for a popover below the toolbar.
  public struct MacSnoozePanel: View {
    let inbox: MacInbox
    let close: () -> Void

    public init(inbox: MacInbox, close: @escaping () -> Void) {
      self.inbox = inbox
      self.close = close
    }

    public var body: some View {
      SnoozeDatePicker(catalog: inbox.catalog, start: inbox.snoozeStart, cancel: close) {
        inbox.snooze(.until($0))
        close()
      }
      .padding(MailSpacing.l).frame(width: 280)
    }
  }
#endif

#if os(iOS)
  /// The Snooze menu of a message, as the iPad frames draw it below the toolbar.
  struct SnoozeMenuItems: View {
    let scene: MobileScene
    let row: MailboxProjection.Row
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let catalog = scene.catalog
      Group { items(catalog) }.tint(MailColors(scheme: scheme).secondary)
    }

    @ViewBuilder private func items(_ catalog: InterfaceCatalog) -> some View {
      Section(catalog.text("snooze.title", values: ["subject": row.message.subject])) {
        ForEach(SnoozeTime.allCases, id: \.self) { time in
          if let date = time.date(after: .now) {
            Button {
              scene.snooze(row, .until(date))
            } label: {
              Label(catalog.text("snooze." + time.rawValue), systemImage: time.symbol)
              Text(catalog.snoozeMoment(date))
            }
          }
        }
      }
      Section {
        Button(catalog.text("snooze.reply"), systemImage: "arrowshape.turn.up.left") {
          scene.snooze(row, .reply)
        }
        Button(catalog.text("snooze.choose"), systemImage: "plus") {
          scene.snoozing = SnoozeRequest(row: row, choosing: true)
        }
      }
      if row.snooze != nil {
        Button(catalog.text("snooze.end"), systemImage: "tray.and.arrow.down") {
          scene.snooze(row, nil)
        }
      }
    }
  }

  extension MobileScene {
    /// The open message's calendar hangs from iPad's Snooze button. A row's is a sheet.
    var snoozesInReader: Bool {
      UIDevice.current.userInterfaceIdiom == .pad && !compact && snoozing?.choosing == true
        && snoozing?.id == inbox.selected?.id
    }
  }

  /// Choose Date & Time… for iPad's open message, below its Snooze button.
  struct SnoozePopover: View {
    let scene: MobileScene
    let request: SnoozeRequest
    let anchor: UIView?

    var body: some View {
      // The largest text sizes are taller than the popover can be.
      ViewThatFits(in: .vertical) {
        calendar
        ScrollView { calendar }
      }
      .frame(width: 359)
      .background { ArrowlessPopover(above: false, reader: anchor) }
    }

    private var calendar: some View {
      SnoozeDatePicker(
        catalog: scene.catalog, start: request.start, cancel: { scene.snoozing = nil }
      ) {
        scene.snooze(request.row, .until($0))
        scene.snoozing = nil
      }
      // The toolbar's larger symbols reach its popovers.
      .font(.subheadline).imageScale(.medium).padding(MailSpacing.l)
    }
  }

  /// Snooze Until: iPhone's sheet of times, and the calendar behind Choose Date & Time….
  struct SnoozeSheet: View {
    let scene: MobileScene
    let request: SnoozeRequest
    @State private var choosing: Bool
    @State private var height: CGFloat = 400
    @State private var bottom: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(scene: MobileScene, request: SnoozeRequest) {
      self.scene = scene
      self.request = request
      _choosing = State(initialValue: request.choosing)
    }

    private var catalog: InterfaceCatalog { scene.catalog }
    private var colors: MailColors { MailColors(scheme: scheme) }

    var body: some View {
      ScrollView {
        Group {
          if choosing {
            SnoozeDatePicker(
              catalog: catalog, start: request.start, compact: true,
              back: request.choosing ? nil : { move(to: false) }, cancel: close
            ) { finish(.until($0)) }
          } else {
            times
          }
        }
        .padding(.horizontal, MailSpacing.l).padding(.top, choosing ? 30 : 37)
        .padding(.bottom, choosing ? MailSpacing.xl : 27)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      // The page's own bottom space covers the Home indicator's.
      .ignoresSafeArea(edges: .bottom)
      .onGeometryChange(for: CGFloat.self) {
        $0.safeAreaInsets.bottom
      } action: {
        bottom = $0
      }
      .presentationDetents([.height(height - bottom)]).glassSheet(colors)
    }

    private func move(to calendar: Bool) {
      withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { choosing = calendar }
    }

    private func close() { scene.snoozing = nil }

    private func finish(_ snooze: Snooze?) {
      scene.snooze(request.row, snooze)
      close()
    }

    private var times: some View {
      let now = Date.now
      // The sheet leaves Tonight to the calendar, as its frame does.
      let offered = SnoozeTime.allCases.filter { $0 != .tonight }.compactMap { time in
        time.date(after: now).map { (time, $0) }
      }
      return VStack(spacing: 14) {
        Text(catalog.text("snooze.until")).font(.headline).accessibilityAddTraits(.isHeader)
          .padding(.bottom, MailSpacing.s)
        VStack(spacing: 0) {
          ForEach(offered, id: \.0) { time, date in
            row(
              "snooze." + time.rawValue,
              symbol: [.weekend, .nextWeek].contains(time) ? "calendar" : "clock",
              detail: detail(time, date)
            ) { finish(.until(date)) }
            colors.rule.frame(height: 1)
          }
          row("snooze.choose", symbol: "calendar.badge.plus") { move(to: true) }
        }
        .background(colors.content, in: .rect(cornerRadius: MailRadius.mailboxGroup))
        let waits = request.row.snooze == .reply
        row(
          "snooze.reply", symbol: "arrowshape.turn.up.left",
          detail: catalog.text(waits ? "snooze.on" : "snooze.off")
        ) { finish(waits ? nil : .reply) }
        .background(colors.content, in: .capsule)
      }
      .foregroundStyle(colors.primary)
    }

    /// Today's choice shows its time alone.
    private func detail(_ time: SnoozeTime, _ date: Date) -> String {
      let clock = catalog.clock(date)
      guard time != .laterToday else { return clock }
      let day = date.formatted(.dateTime.weekday(.abbreviated).locale(catalog.locale))
      return catalog.text("snooze.dayAt", values: ["day": day, "time": clock])
    }

    private func row(
      _ key: String, symbol: String, detail: String? = nil, action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        HStack(spacing: MailSpacing.m) {
          Image(systemName: symbol).font(.subheadline).foregroundStyle(colors.ink)
            .frame(width: 18).accessibilityHidden(true)
          Text(catalog.text(key)).frame(maxWidth: .infinity, alignment: .leading)
          if let detail { Text(detail).foregroundStyle(colors.secondary) }
        }
        .padding(.horizontal, MailSpacing.l).frame(minHeight: 48).contentShape(.rect)
      }
      .buttonStyle(.plain)
    }
  }
#endif
