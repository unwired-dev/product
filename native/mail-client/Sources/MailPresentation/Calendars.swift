import Foundation
import MailDomain
import MailEngine

/// Runs Google's sign-in over the window that asked for it, one sign-in at a time.
public typealias CalendarSignIn =
  @MainActor (
    _ signIn: @MainActor () async throws -> Void
  ) async throws -> Void

/// One account's calendars on this device, shared by its windows and Settings.
@Observable public final class Calendars {
  /// How long events stay current while a window shows them.
  static let lifetime = Duration.seconds(300)

  private struct Read: Hashable {
    let profile: String
    /// Nil reads only the lists of calendars.
    let days: DateInterval?
    let choice: Int
  }

  private struct Edit {
    let calendar: String
    let selected: Bool

    func applied(to choice: Set<String>) -> Set<String> {
      selected ? choice.union([calendar]) : choice.subtracting([calendar])
    }
  }

  private let library: CalendarLibrary
  /// Adds invitations to this device's own calendars. Nil offers nothing.
  public let invitations: InvitationCalendar?
  /// Tells how long ago a read was, whatever the device's clock is set to.
  let instant: @Sendable () -> ContinuousClock.Instant
  /// Moves when what this device holds changed, so every window reads it again.
  private(set) var revision = 0
  /// Moves when a connection or its chosen calendars changed. A read from before misses them.
  private(set) var choice = 0
  /// When the reads were asked for that last failed before they could open this device's connections.
  private var unopened: [Read: ContinuousClock.Instant] = [:]
  private var reading: [Read: Task<Void, Never>] = [:]
  /// Who shows the days of a read or waits for it. It ends when the last of them goes.
  @ObservationIgnored private var watching: [Read: Set<UUID>] = [:]
  @ObservationIgnored private var attempts: [Read: ContinuousClock.Instant] = [:]
  /// What each connection's last saved choice was, and the changes that show before they are saved.
  private var saved: [String: Set<String>] = [:]
  private var edits: [String: [Edit]] = [:]
  @ObservationIgnored private var saving: Task<Void, Never>?
  /// Disconnected here. No window shows them, even while what this device holds cannot be read.
  private(set) var removed: Set<String> = []
  /// The choice that last left each calendar out. Its events are gone, also from what a window showed
  /// before, even when it is chosen again.
  private(set) var dropped: [PersonalCalendar.ID: Int] = [:]
  struct Place: Hashable {
    let window: String
    let profile: String
  }

  /// The event that each window is entering for each Mail Profile. A window starts over when it shows
  /// another Profile or the account's mailboxes change, and an event that the provider may have must
  /// be sent again with the same ID.
  @ObservationIgnored var entering: [Place: NewEvent] = [:]

  public init(
    _ operations: any CalendarOperations, invitations: InvitationCalendar? = nil,
    now: @escaping @Sendable () -> Date = { .now },
    instant: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
  ) {
    library = CalendarLibrary(operations, now: now, instant: instant)
    self.instant = instant
    self.invitations = invitations
  }

  /// Deletes what this device still holds of connections that are gone, such as those of a removed
  /// Mail Profile. What fails is tried again with the next change or launch. Without `profiles`,
  /// which Mail Profiles are left is unknown.
  public func clean(profiles: Set<String>?) {
    if let profiles { forgetEntering { !profiles.contains($0.profile) } }
    Task { [library] in try? await library.clean() }
  }

  /// Drops what a closed window was entering, or every window once the account leaves the device.
  public func forgetEntering(in window: String? = nil) {
    forgetEntering { window == nil || $0.window == window }
  }

  private func forgetEntering(where isGone: (Place) -> Bool) {
    for (place, event) in entering where isGone(place) { event.page.newEvent = nil }
  }

  func isReading(_ profile: String, _ days: DateInterval?) -> Bool {
    reading.keys.contains { $0.profile == profile && $0.days == days }
  }

  /// When the read was asked for that could not open this device's connections.
  func couldNotOpen(_ profile: String, _ days: DateInterval?) -> ContinuousClock.Instant? {
    unopened[Read(profile: profile, days: days, choice: choice)]
  }

  func snapshot(profile: String, days: DateInterval?) async throws -> CalendarSnapshot {
    try await library.cached(profile: profile, days: days)
  }

  /// How long until the days are due again. Another window or the person can have read them since.
  func remaining(profile: String, days: DateInterval?) -> Duration {
    let read = Read(profile: profile, days: days, choice: choice)
    return max(Self.lifetime - (elapsed(since: read) ?? .zero), .seconds(1))
  }

  private func elapsed(since read: Read) -> Duration? {
    attempts[read]?.duration(to: instant())
  }

  /// Reads the days again, or only the lists of calendars without days, unless they were asked for a
  /// moment ago. Windows that show the same days share one read.
  func refresh(profile: String, days: DateInterval?, force: Bool = false) async {
    guard !Task.isCancelled else { return }
    let read = Read(profile: profile, days: days, choice: choice)
    if reading[read] == nil {
      if !force, let elapsed = elapsed(since: read), elapsed < Self.lifetime { return }
      let asked = instant()
      reading[read] = Task {
        let opened = (try? await library.refresh(profile: profile, days: days)) != nil
        // Nobody waits for it, and another read may have taken its place.
        guard !Task.isCancelled else { return }
        unopened[read] = opened ? nil : asked
        // Every read has the lists of calendars.
        let lists = Read(profile: profile, days: nil, choice: read.choice)
        if opened, let failed = unopened[lists], failed <= asked { unopened[lists] = nil }
        attempts[read] = instant()
        reading[read] = nil
        revision += 1
      }
    }
    guard let task = reading[read] else { return }
    let leave = watch(read)
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      Task { @MainActor in leave() }
    }
    leave()
  }

  /// Keeps the reads of the days running, whoever asks for them, until the returned action.
  func watch(profile: String, days: DateInterval?) -> @MainActor () -> Void {
    watch(Read(profile: profile, days: days, choice: choice))
  }

  private func watch(_ read: Read) -> @MainActor () -> Void {
    let id = UUID()
    watching[read, default: []].insert(id)
    return { [self] in
      guard watching[read]?.remove(id) != nil, watching[read]?.isEmpty == true else { return }
      watching[read] = nil
      guard let task = reading[read] else { return }
      reading[read] = nil
      task.cancel()
    }
  }

  private func chosen() {
    choice += 1
    unopened = [:]
    attempts = [:]
    revision += 1
  }

  /// Asks Google for permission and returns the connection's ID.
  @discardableResult func connect(
    profile: String, renewing connection: String? = nil, suggesting address: String?
  ) async throws -> String {
    let id = try await library.connect(
      profile: profile, renewing: connection, suggesting: address)
    removed.remove(id)
    chosen()
    return id
  }

  /// Adds an event and lets every window read its days again.
  func add(_ event: NewCalendarEvent, confirming: Bool) async throws -> CalendarEvent {
    // A refused permission changes what the account can do.
    defer { chosen() }
    return try await library.add(event, confirming: confirming)
  }

  func disconnect(_ connection: CalendarConnection) async throws {
    defer { chosen() }
    try await library.disconnect(connection.id)
    removed.insert(connection.id)
  }

  func selection(_ connection: CalendarConnection) -> Set<String> {
    edits[connection.id, default: []].reduce(saved[connection.id] ?? connection.selected) {
      $1.applied(to: $0)
    }
  }

  /// Shows the change at once and then saves it. A change that cannot be saved is undone alone.
  func select(
    _ calendar: PersonalCalendar.ID, _ selected: Bool, in connection: CalendarConnection,
    refused: @escaping () -> Void
  ) {
    let id = connection.id, edit = Edit(calendar: calendar.calendar, selected: selected)
    edits[id, default: []].append(edit)
    let previous = saving
    saving = Task {
      await previous?.value
      let choice = edit.applied(to: saved[id] ?? connection.selected)
      do {
        try await library.select(choice, connection: id)
        saved[id] = choice
        edits[id]?.removeFirst()
        chosen()
        if !selected { dropped[calendar] = self.choice }
      } catch {
        edits[id]?.removeFirst()
        refused()
        revision += 1
      }
    }
  }
}

/// One request for Google's permission, from its explanation to its outcome.
@Observable final class CalendarRequest: Identifiable {
  let profile: String
  let address: String?
  private let renewing: String?
  private let calendars: Calendars
  private let present: CalendarSignIn
  private(set) var asking = false
  /// The catalog key of what went wrong. Closing Google's page is no failure.
  private(set) var refusal: String?

  init(
    _ calendars: Calendars, profile: String, address: String?, renewing connection: String? = nil,
    present: @escaping CalendarSignIn
  ) {
    self.calendars = calendars
    self.present = present
    self.profile = profile
    self.address = address
    renewing = connection
  }

  /// Returns whether the calendars are connected.
  func ask() async -> Bool {
    guard !asking else { return false }
    asking = true
    defer { asking = false }
    refusal = nil
    do {
      try await present {
        try await calendars.connect(profile: profile, renewing: renewing, suggesting: address)
      }
      return true
    } catch SessionFailure.cancelled { return false } catch is CancellationError {
      return false
    } catch {
      let reason =
        switch error {
        case SessionFailure.declined, CalendarFailure.signInRequired: "declined"
        case SessionFailure.offline: "offline"
        case CalendarFailure.accountChanged: "otherAccount"
        default: "failed"
        }
      refusal = "calendar.consent." + reason
      return false
    }
  }

  func message(_ catalog: InterfaceCatalog) -> String? {
    refusal.map { catalog.text($0, values: ["address": address ?? ""]) }
  }
}

/// The calendar of one window and Mail Profile: the day it shows and what it says about its events.
@Observable public final class CalendarPage {
  /// One account that needs attention, over the events that this device holds.
  public struct Notice: Identifiable, Equatable {
    /// Nil when this device could not read what it holds.
    let connection: CalendarConnection?
    public let title: String
    let detail: String
    /// Signing in brings its events back. Otherwise reading them again may.
    public let signIn: Bool
    public var id: String { connection?.id ?? "" }
  }

  enum Content: Equatable { case loading, unreadable, unconnected, unselected, events }

  /// How much of the calendar iPad and the Mac show at once. iPhone shows its own list, and only
  /// iPad offers a month.
  enum Layout { case day, week, month }

  /// What a window's read depends on. Another page starts its own.
  struct Reading: Equatable {
    let page: ObjectIdentifier
    let days: DateInterval
    let choice: Int
  }

  struct Holding: Equatable {
    let page: ObjectIdentifier
    let revision: Int
  }

  let calendars: Calendars
  let catalog: InterfaceCatalog
  let profile: String
  private let name: () -> String
  var profileName: String { name() }
  /// The Google address that sign-in suggests.
  let suggested: String?
  private let place: Calendars.Place?
  private let present: CalendarSignIn
  private let showsEvents: Bool
  private let now: () -> Date
  var zone: TimeZone { calendar.timeZone }

  /// The day that the person chose. Until then the page shows today, however long its window is open.
  private var chosen: CalendarDate?
  var day: CalendarDate {
    get { chosen ?? today }
    set { chosen = newValue }
  }
  var layout = Layout.day {
    didSet { (open, openDay) = (nil, nil) }
  }
  /// Whether iPhone shows the day's month above its list, in place of the week.
  var isMonthOpen = false
  /// Whether the page shows that list, as on iPhone and in a narrow iPad window. Each keeps its own
  /// choice of how much shows.
  var isList = false
  /// What of the two choices is on screen.
  private var extent: Layout { isList ? isMonthOpen ? .month : .day : layout }
  /// The days on screen. The list goes on to the end of its week.
  var shownDays: [CalendarDate] {
    switch extent {
    case .day: [day]
    case .week: days(inWeekOf: day)
    case .month: weeks.flatMap(\.self)
    }
  }
  private(set) var snapshot: CalendarSnapshot?
  /// The days and the choice that the snapshot is of. Others can be on screen before their own
  /// arrives.
  private var held: Reading?
  private var unheld = false
  /// Whether this device could not say what it holds, or which accounts are connected. What was
  /// shown before stays.
  public var unreadable: Bool {
    if unheld { return true }
    guard let asked = calendars.couldNotOpen(profile, span) else { return false }
    // Each of these days was read since, such as with their month, or its account says that it failed.
    // One that needs sign-in says so itself.
    let parts = sources.filter { !$0.connection.needsSignIn }.flatMap { spanned($0.connection) }
    return !holds(span) || parts.isEmpty
      || !parts.allSatisfy { $0.hasFailed || $0.read?.instant.map { $0 > asked } ?? false }
  }
  /// The read that the person asked for.
  @ObservationIgnored private var asked: Task<Void, Never>?
  /// The event whose details are open.
  var open: CalendarEvent.ID? {
    didSet { if open == nil { openDay = nil } }
  }
  /// The day of the week or month that the details are beside. An event past midnight stands on two.
  /// Without an event, a month lists the day's events there.
  var openDay: CalendarDate?
  var request: CalendarRequest?
  var newEvent: NewEvent? {
    // A page that was replaced has no say any more.
    didSet {
      guard let place, (newEvent ?? oldValue)?.page === self else { return }
      calendars.entering[place] = newEvent
    }
  }
  /// What an alert says about a change that failed.
  var refusal: String?
  /// The account that the person is asked about before it is disconnected.
  public var disconnecting: CalendarConnection?

  /// Without events, as in Settings, the page reads only which calendars there are. A page goes
  /// on with the event that its `window` was entering for the Profile.
  public init(
    _ calendars: Calendars, profile: String, name: @escaping () -> String,
    suggesting address: String?, catalog: InterfaceCatalog, showsEvents: Bool = true,
    window: String? = nil, present: @escaping CalendarSignIn, now: @escaping () -> Date = { .now }
  ) {
    self.calendars = calendars
    self.profile = profile
    self.name = name
    suggested = address
    self.catalog = catalog
    self.showsEvents = showsEvents
    self.present = present
    self.now = now
    place = window.map { .init(window: $0, profile: profile) }
    guard let place, let event = calendars.entering[place] else { return }
    (chosen, snapshot, held) = (event.page.chosen, event.page.snapshot, event.page.held)
    event.page = self
    newEvent = event
  }

  // MARK: Dates

  /// Google's dates are Gregorian. The week starts where the region starts it.
  var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = catalog.locale
    calendar.timeZone = .current
    calendar.firstWeekday = Calendar.current.firstWeekday
    return calendar
  }
  var today: CalendarDate {
    access(keyPath: \.today)
    return CalendarDate(now(), in: zone)
  }

  /// Tells whatever shows today that another day began.
  func beginDay() { withMutation(keyPath: \.today) {} }

  func date(_ day: CalendarDate) -> Date { day.interval(in: zone)?.start ?? now() }

  func day(_ offset: Int, from day: CalendarDate) -> CalendarDate {
    let start = date(day)
    return CalendarDate(calendar.date(byAdding: .day, value: offset, to: start) ?? start, in: zone)
  }

  private func week(of day: CalendarDate) -> DateInterval {
    calendar.dateInterval(of: .weekOfYear, for: date(day))
      ?? DateInterval(start: date(day), duration: 7 * 86_400)
  }
  var reading: Reading {
    Reading(page: ObjectIdentifier(self), days: period, choice: calendars.choice)
  }
  /// The weeks on screen: the day's own, or all of its month's.
  private var period: DateInterval {
    guard extent == .month, let month = calendar.dateInterval(of: .month, for: date(day)) else {
      return week(of: day)
    }
    let first = CalendarDate(month.start, in: zone), last = CalendarDate(month.end - 1, in: zone)
    return DateInterval(start: week(of: first).start, end: week(of: last).end)
  }
  /// The days to read. Without events there are none.
  private var span: DateInterval? { showsEvents ? period : nil }
  var holding: Holding { Holding(page: ObjectIdentifier(self), revision: calendars.revision) }

  /// Shows the days before or after the ones on screen.
  func step(_ direction: Int) {
    if layout == .month {
      stepMonth(direction)
    } else {
      day = day(direction * (layout == .week ? 7 : 1), from: day)
    }
  }

  /// Keeps the day of the month, or takes the last one of a shorter month.
  func stepMonth(_ direction: Int) {
    guard let next = calendar.date(byAdding: .month, value: direction, to: date(day)) else {
      return
    }
    day = CalendarDate(next, in: zone)
  }

  func days(inWeekOf day: CalendarDate) -> [CalendarDate] {
    let first = CalendarDate(week(of: day).start, in: zone)
    return (0..<7).map { self.day($0, from: first) }
  }

  /// The day's week, counted from the present one.
  var weekOffset: Int {
    let days = calendar.dateComponents(
      [.day], from: date(days(inWeekOf: today)[0]), to: date(days(inWeekOf: day)[0])
    ).day
    return (days ?? 0) / 7
  }
  /// The weeks to swipe through: two years on either side of today and of the day.
  var nearbyWeeks: ClosedRange<Int> { min(0, weekOffset) - 104...max(0, weekOffset) + 104 }

  /// What iPhone shows: the day and the rest of its week.
  var agenda: [CalendarDate] { days(inWeekOf: day).filter { $0 >= day } }

  /// The weeks that show the day's month, which can begin and end in its neighbours.
  var month: [[CalendarDate]] {
    // Its days lead to an earlier week, also from a month that begins with one.
    let first = self.day(-1, from: CalendarDate(year: day.year, month: day.month, day: 1))
    return (0..<6).map { days(inWeekOf: self.day($0 * 7, from: first)) }
  }

  /// The weeks with a day of the day's month.
  var weeks: [[CalendarDate]] {
    let first = CalendarDate(year: day.year, month: day.month, day: 1)
    return (0..<6).map { days(inWeekOf: self.day($0 * 7, from: first)) }
      .filter { $0.contains { $0.month == day.month } }
  }

  /// The time zone that the days are in.
  var zoneTitle: String {
    // At noon, after any clock change of the day.
    let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date(day)) ?? date(day)
    return catalog.zoneTitle(zone, at: noon)
  }

  func format(_ day: CalendarDate, _ style: (Date.FormatStyle) -> Date.FormatStyle) -> String {
    date(day).formatted(
      style(Date.FormatStyle(locale: catalog.locale, calendar: calendar, timeZone: zone)))
  }
  var monthTitle: String { format(day) { $0.month(.wide).year() } }
  /// A line of the day: 14:00, or 2 PM where a clock has twelve hours. Minutes show only where a
  /// clock change left some.
  func hour(_ date: Date) -> String {
    let twelve = [.oneToTwelve, .zeroToEleven].contains(catalog.locale.hourCycle)
    guard twelve, calendar.component(.minute, from: date) == 0 else {
      return catalog.clock(date, zone: zone)
    }
    return date.formatted(
      Date.FormatStyle(locale: catalog.locale, calendar: calendar, timeZone: zone).hour())
  }
  func spoken(_ day: CalendarDate) -> String {
    format(day) { $0.weekday(.wide).month(.wide).day().year() }
  }

  // MARK: Reading

  /// Shows what this device holds and reads it again while the window shows it. A read that the
  /// person asked for ends with it, unless another window shows the same days.
  func observe() async {
    let leave = calendars.watch(profile: profile, days: span)
    await withTaskCancellationHandler {
      await follow()
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.asked?.cancel()
        leave()
      }
    }
  }

  private func follow() async {
    let days = period
    await load(days)
    while !Task.isCancelled {
      // Moving quickly through the weeks asks Google only for the last one.
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      if snapshot?.sources.isEmpty == false {
        // Days that are still missing are asked for again, however recent the last try.
        await calendars.refresh(
          profile: profile, days: showsEvents ? days : nil,
          force: incomplete().contains { !$0.needsSignIn })
        guard !Task.isCancelled else { return }
        await load(days)
      }
      do {
        try await Task.sleep(
          for: calendars.remaining(profile: profile, days: showsEvents ? days : nil))
      } catch { return }
    }
  }

  /// Shows what this device holds now.
  func reload() async { await load(period) }

  private func load(_ days: DateInterval) async {
    let reading = reading
    do {
      let value = try await calendars.snapshot(
        profile: profile, days: showsEvents ? days : nil)
      guard !Task.isCancelled, days == period else { return }
      snapshot = value
      held = reading
      unheld = false
      if let open, !value.events.contains(where: { $0.id == open && !$0.declined }) {
        self.open = nil
      }
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return }
      unheld = true
    }
  }

  /// Reads the days again now, for as long as the window shows them.
  public func refresh() async {
    asked?.cancel()
    let task = Task { await read() }
    asked = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func read() async {
    let days = period
    if snapshot == nil { await load(days) }
    await calendars.refresh(profile: profile, days: showsEvents ? days : nil, force: true)
    await load(days)
  }

  // MARK: Content

  public var sources: [CalendarSnapshot.Source] {
    (snapshot?.sources ?? []).filter { !calendars.removed.contains($0.id) }
  }

  /// Whether the snapshot tells about these days. Others can be on screen until it is looked up.
  private func holds(_ days: DateInterval?) -> Bool {
    guard let held = held?.days, let days else { return false }
    return held.start <= days.start && held.end >= days.end
  }
  private func holds(_ day: CalendarDate) -> Bool { holds(day.interval(in: zone)) }

  /// The account's chosen calendars that the snapshot tells about. One that was chosen since, even
  /// again, was not looked up yet.
  private func known(_ connection: CalendarConnection) -> Set<String> {
    calendars.selection(connection).intersection(connection.selected).filter {
      let id = PersonalCalendar.ID(connection: connection.id, calendar: $0)
      return calendars.dropped[id, default: 0] <= held?.choice ?? 0
    }
  }

  private func isKnown(_ calendar: PersonalCalendar.ID) -> Bool {
    sources.first { $0.id == calendar.connection }
      .map { known($0.connection).contains(calendar.calendar) } ?? false
  }

  var content: Content {
    guard snapshot != nil else { return unreadable ? .unreadable : .loading }
    if sources.isEmpty { return .unconnected }
    let selected = sources.contains { !calendars.selection($0.connection).isEmpty }
    return selected ? .events : .unselected
  }

  public func isSelected(_ calendar: PersonalCalendar.ID) -> Bool {
    sources.first { $0.id == calendar.connection }
      .map { calendars.selection($0.connection).contains(calendar.calendar) } ?? false
  }

  /// The calendars on screen, without those of an account that needs its permission again.
  private var usable: [PersonalCalendar] {
    sources.filter { !$0.connection.needsSignIn }.flatMap(\.calendars)
      .filter { isSelected($0.id) }
  }
  /// The calendars on screen that the person can add events to.
  var writable: [PersonalCalendar] { usable.filter(\.isWritable) }
  /// The ones that take no events, also while their account needs its permission again.
  var readOnly: [PersonalCalendar] {
    sources.flatMap(\.calendars).filter { isSelected($0.id) && !$0.isWritable }
  }

  /// An open form keeps its button, also once its account needs the permission again.
  var offersNewEvent: Bool { newEvent != nil || !writable.isEmpty }

  func compose() { newEvent = NewEvent(self, now: now()) }

  /// The event whose details are open, while its calendar shows.
  var opened: CalendarEvent? {
    snapshot?.events.first { $0.id == open && isKnown($0.id.calendar) }
  }

  func events(on day: CalendarDate) -> [CalendarEvent] { events(on: [day])[0] }

  /// The events of each day.
  func events(on days: [CalendarDate]) -> [[CalendarEvent]] {
    // An event that the person declined stays out, as the approved display settings start.
    // Those of days that were not looked up stay out too: how old they are is not known yet.
    let events = (snapshot?.events ?? []).filter { !$0.declined && isKnown($0.id.calendar) }
    return days.map { holds($0) ? events.events(on: $0, in: zone) : [] }
  }

  /// Where a day opens: at 8:00, or the line before an earlier event.
  var opening: Double { Self.opening(day, events(on: day), in: calendar) }

  /// Counts the hours that really pass, as the day's lines do when clocks change.
  static func opening(_ day: CalendarDate, _ events: [CalendarEvent], in calendar: Calendar)
    -> Double
  {
    guard let start = day.interval(in: calendar.timeZone)?.start,
      let eight = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: start)
    else { return 8 }
    let times = events.compactMap { event -> Date? in
      if case .timed(let time, _) = event.time { max(time, start) } else { nil }
    }
    // Where clocks change by half an hour, 8:00 is between two lines.
    let hours = eight.timeIntervalSince(start) / 3600
    guard let first = times.min(), first < eight else { return hours }
    return (first.timeIntervalSince(start) / 3600).rounded(.down)
  }

  func calendar(of event: CalendarEvent) -> PersonalCalendar? { calendar(event.id.calendar) }

  func calendar(_ id: PersonalCalendar.ID) -> PersonalCalendar? {
    sources.first { $0.id == id.connection }?.calendars.first { $0.id == id }
  }

  /// What is known of some days for the account's chosen calendars.
  private func parts(_ connection: CalendarConnection, on days: [CalendarDate])
    -> [CalendarSnapshot.Part]
  {
    let spans = days.filter(holds).compactMap { $0.interval(in: zone) }
    return known(connection).flatMap {
      snapshot?.parts[.init(connection: connection.id, calendar: $0)] ?? []
    }.filter { part in spans.contains { $0.start < part.days.end && $0.end > part.days.start } }
  }

  /// The accounts with a chosen calendar whose events for some days, or else for the weeks on
  /// screen, are not on this device.
  private func incomplete(on days: [CalendarDate]? = nil) -> [CalendarConnection] {
    let days = (days ?? (extent == .month ? shownDays : self.days(inWeekOf: day))).filter(holds)
    guard !days.isEmpty else { return [] }
    return sources.map(\.connection).filter {
      known($0) != calendars.selection($0) || parts($0, on: days).contains { $0.read == nil }
    }
  }
  /// Whether events of the day can be missing from it.
  var isIncomplete: Bool { isIncomplete(on: day) }
  func isIncomplete(on day: CalendarDate) -> Bool {
    !holds(day) || !incomplete(on: [day]).isEmpty
  }
  /// Whether this device still looks up what it holds of the weeks on screen.
  var isLookingUp: Bool { !holds(period) && !unreadable }
  /// What a day without events says. Only a day that was read is free.
  var emptyDay: String {
    catalog.text(isIncomplete ? "calendar.notLoaded" : "calendar.noEvents")
  }

  /// What VoiceOver says with the name of one of the week's days.
  func summary(of day: CalendarDate) -> String {
    if isIncomplete(on: day) { return catalog.text("calendar.notLoaded") }
    return events(on: day).isEmpty ? catalog.text("calendar.noEvents") : ""
  }

  /// The same for a day of the month, where nothing else speaks its events.
  func summary(of day: CalendarDate, with events: [CalendarEvent]) -> String {
    guard !events.isEmpty else { return summary(of: day) }
    let titles = events.map(title).formatted(
      .list(type: .and, width: .narrow).locale(catalog.locale))
    return isIncomplete(on: day)
      ? catalog.text("calendar.partlyLoaded", values: ["events": titles]) : titles
  }

  /// The days on screen that are not fully read, as runs of neighbors.
  var gaps: [[CalendarDate]] { gaps(in: shownDays) }

  /// A month can miss one account at both ends and another throughout, so that a run there ends
  /// where the missing accounts change.
  func gaps(in days: [CalendarDate]) -> [[CalendarDate]] {
    var missing: [String] = []
    return days.filter(isIncomplete(on:)).reduce(into: []) { runs, day in
      let accounts = extent == .month ? incomplete(on: [day]).map(\.id) : []
      if let last = runs.last?.last, self.day(1, from: last) == day, accounts == missing {
        runs[runs.count - 1].append(day)
      } else {
        runs.append([day])
      }
      missing = accounts
    }
  }

  /// The days that miss the account's events, as runs of neighbors.
  private func gaps(of connection: CalendarConnection, in days: [CalendarDate])
    -> [[CalendarDate]]
  {
    days.filter { day in incomplete(on: [day]).contains { $0.id == connection.id } }
      .reduce(into: []) { runs, day in
        if let last = runs.last?.last, self.day(1, from: last) == day {
          runs[runs.count - 1].append(day)
        } else {
          runs.append([day])
        }
      }
  }

  /// Names an account whose events are missing from a run of the week's days, and those days.
  func missing(on run: [CalendarDate]) -> String? {
    let accounts = incomplete(on: run)
    let failed = accounts.filter { $0.needsSignIn || failures.contains($0.id) }
    // A notice already names the one that failed.
    let loading =
      isReading ? accounts.first { account in !failed.contains { $0.id == account.id } } : nil
    guard let waiting = loading ?? failed.first else { return nil }
    let days = run.filter { day in incomplete(on: [day]).contains { $0.id == waiting.id } }
    let message = catalog.text(
      loading == nil ? "calendar.missingDays" : "calendar.loadingDays",
      values: [
        "address": extent == .month ? waiting.address : catalog.source(waiting.address),
        "days": names([days]),
      ])
    return namingOthers(message, on: days)
  }

  /// Adds that other accounts' events are there on the days that miss one's.
  private func namingOthers(_ message: String, on days: [CalendarDate]) -> String {
    let unread = incomplete(on: days).map(\.id)
    let others = sources.contains {
      !unread.contains($0.id) && !parts($0.connection, on: days).isEmpty
    }
    return others ? catalog.text("calendar.othersShown", values: ["message": message]) : message
  }

  /// Lists runs of neighboring days, each by its first and last. A month has a weekday more than once.
  private func names(_ runs: [[CalendarDate]]) -> String {
    func name(_ day: CalendarDate?) -> String {
      day.map { format($0) { extent == .month ? $0.month(.wide).day() : $0.weekday(.wide) } } ?? ""
    }
    return runs.map { run in
      run.count == 1
        ? name(run.first)
        : catalog.text(
          "calendar.dayRange", values: ["first": name(run.first), "last": name(run.last)])
    }.formatted(.list(type: .and).locale(catalog.locale))
  }

  /// The accounts whose newest request for some of these days failed.
  private var failures: Set<String> {
    Set(
      sources.filter { source in
        span == nil || source.connection.selected.isEmpty
          ? source.isUnlisted : spanned(source.connection).contains(where: \.hasFailed)
      }.map(\.id))
  }

  /// What is known of the days to read for the account's chosen calendars.
  private func spanned(_ connection: CalendarConnection) -> [CalendarSnapshot.Part] {
    guard let span else { return [] }
    return known(connection).flatMap {
      snapshot?.parts[.init(connection: connection.id, calendar: $0)] ?? []
    }.filter { $0.days.start < span.end && $0.days.end > span.start }
  }
  public var isReading: Bool { calendars.isReading(profile, span) }

  /// Names an account whose first read of the days still runs.
  func loading(on days: [CalendarDate]) -> String? {
    guard isReading,
      let waiting = incomplete(on: days).first(where: {
        !$0.needsSignIn && !failures.contains($0.id)
      })
    else { return nil }
    if extent == .month {
      let gaps = gaps(of: waiting, in: days)
      return namingOthers(
        catalog.text(
          "calendar.loadingDays", values: ["address": waiting.address, "days": names(gaps)]),
        on: gaps.flatMap(\.self))
    }
    return catalog.text(
      "calendar.loading", values: ["address": catalog.source(waiting.address)])
  }

  public var notices: [Notice] { notices(on: shownDays) }

  /// The accounts that need attention in this week, with what that means for the days on screen.
  func notices(on days: [CalendarDate]) -> [Notice] {
    // Without anything to show, that is the page's whole message.
    let own =
      unreadable && snapshot != nil
      ? [
        Notice(
          connection: nil, title: catalog.text("calendar.unreadable"), detail: "", signIn: false)
      ] : []
    return own
      + sources.compactMap { source in
        let connection = source.connection
        let refused = connection.needsSignIn
        guard refused || failures.contains(connection.id) else { return nil }
        let updated = (updated(connection, on: days)?.date).map(time)
        let missing = incomplete(on: days).contains { $0.id == connection.id }
        let gaps = extent == .day ? [] : gaps(of: connection, in: days)
        let detail =
          if let updated, !gaps.isEmpty, gaps.joined().count < days.count {
            catalog.text(
              gaps.joined().count == 1 ? "calendar.showingDay" : "calendar.showingDays",
              values: ["time": updated, "days": names(gaps)])
          } else if let updated {
            catalog.text(
              missing ? "calendar.showingPartly" : "calendar.showing", values: ["time": updated])
          } else { missing ? catalog.text("calendar.notLoaded") : "" }
        return Notice(
          connection: connection,
          title: catalog.text(
            refused ? "calendar.signInDetail" : "calendar.refreshFailed",
            values: [
              // The week names it as its days do.
              "address": extent == .week && !refused
                ? catalog.source(connection.address) : connection.address
            ]),
          detail: detail, signIn: refused)
      }
  }

  /// A time today, or with its date.
  private func time(_ date: Date) -> String {
    CalendarDate(date, in: zone) == today
      ? catalog.clock(date, zone: zone)
      : catalog.clock(
        date, on: Date.FormatStyle(calendar: calendar, timeZone: zone).month(.abbreviated).day())
  }

  /// When the oldest of what the account shows on some days was read. A long event can be older than
  /// its days.
  private func updated(
    _ connection: CalendarConnection, on days: [CalendarDate]
  ) -> CalendarSnapshot.Read? {
    let events = days.flatMap(events(on:)).filter { $0.id.calendar.connection == connection.id }
    return
      (parts(connection, on: days).compactMap(\.read) + events.compactMap { snapshot?.reads[$0.id] })
      .min()
  }

  /// When the events on some days were read, for the calendar that waited longest.
  func freshness(on days: [CalendarDate]) -> String? { freshness(of: sources, on: days) }

  /// The same, and apart from it what the accounts that couldn't refresh still show.
  func freshnessLines(on days: [CalendarDate]) -> [String?] {
    let failed = failures
    let stale = sources.filter { $0.connection.needsSignIn || failed.contains($0.id) }
    let read = stale.compactMap { updated($0.connection, on: days) }.min()
    return [
      freshness(of: sources.filter { source in !stale.contains { $0.id == source.id } }, on: days),
      read.map { catalog.text("calendar.stale", values: ["time": time($0.date)]) },
    ]
  }

  private func freshness(of sources: [CalendarSnapshot.Source], on days: [CalendarDate]) -> String?
  {
    guard let read = sources.compactMap({ updated($0.connection, on: days) }).min()
    else { return nil }
    guard let instant = read.instant else {
      return catalog.text("calendar.updated", values: ["time": time(read.date)])
    }
    // The device's clock can have been set since.
    let age = instant.duration(to: calendars.instant()) / .seconds(1)
    return catalog.updated(read.date, now: read.date + age)
  }

  // MARK: Actions

  public func select(
    _ calendar: PersonalCalendar.ID, _ selected: Bool, in connection: CalendarConnection
  ) {
    calendars.select(calendar, selected, in: connection) { [weak self] in
      guard let self else { return }
      refusal = catalog.text("calendar.saveFailed")
    }
  }

  func disconnect(_ connection: CalendarConnection) async {
    do { try await calendars.disconnect(connection) } catch {
      refusal = catalog.text("calendar.disconnectFailed")
    }
  }

  public func connect() {
    request = CalendarRequest(
      calendars, profile: profile, address: suggested, present: present)
  }

  func renewal(of connection: CalendarConnection) -> CalendarRequest {
    CalendarRequest(
      calendars, profile: profile, address: connection.address, renewing: connection.id,
      present: present)
  }

  func signIn(to connection: CalendarConnection) async {
    let request = renewal(of: connection)
    if await !request.ask() { refusal = request.message(catalog) }
  }

  /// Does what can bring the account's events back.
  public func resolve(_ notice: Notice) async {
    if notice.signIn, let connection = notice.connection {
      await signIn(to: connection)
    } else {
      await refresh()
    }
  }

  // MARK: Events

  func title(_ event: CalendarEvent) -> String {
    let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return title.isEmpty ? catalog.text("calendar.untitled") : title
  }

  /// A week gives both passes of a repeated hour one place, so their times name the zone.
  private func clock(_ date: Date) -> String {
    layout == .week ? catalog.distinctClock(date, zone: zone) : catalog.clock(date, zone: zone)
  }

  /// The event's time as one of its days shows it.
  func time(_ event: CalendarEvent, on day: CalendarDate) -> String {
    guard case .timed(let start, let end) = event.time, let interval = day.interval(in: zone) else {
      return catalog.text("calendar.allDayEvent")
    }
    let from = clock(start), to = clock(end)
    switch (start < interval.start, end > interval.end) {
    case (true, true): return catalog.text("calendar.allDayEvent")
    case (true, false): return catalog.text("calendar.ends", values: ["time": to])
    case (false, true): return catalog.text("calendar.starts", values: ["time": from])
    case (false, false):
      return start == end
        ? from : catalog.text("invitation.dateRange", values: ["start": from, "end": to])
    }
  }

  /// The event's whole time, with its date or dates.
  func when(_ event: CalendarEvent) -> String {
    func long(_ day: CalendarDate) -> String {
      format(day) { $0.weekday(.wide).day().month(.wide) }
    }
    func range(_ start: String, _ end: String) -> String {
      catalog.text("invitation.dateRange", values: ["start": start, "end": end])
    }
    switch event.time {
    case .allDay(let start, let end):
      let last = max(start, day(-1, from: end))
      return catalog.text(
        "calendar.when",
        values: [
          "date": start == last ? long(start) : range(long(start), long(last)),
          "time": catalog.text("calendar.allDayEvent"),
        ])
    case .timed(let start, let end):
      let first = CalendarDate(start, in: zone), last = CalendarDate(end, in: zone)
      let from = clock(start), to = clock(end)
      func at(_ day: CalendarDate, _ time: String) -> String {
        catalog.text("calendar.when", values: ["date": long(day), "time": time])
      }
      if first != last { return range(at(first, from), at(last, to)) }
      return at(
        first,
        start == end ? from : catalog.text("invitation.times", values: ["start": from, "end": to]))
    }
  }

  /// The time in an event of the week, where only its start has room.
  func start(_ event: CalendarEvent, on day: CalendarDate) -> String {
    guard case .timed(let start, _) = event.time, CalendarDate(start, in: zone) == day else {
      return time(event, on: day)
    }
    return clock(start)
  }

  /// With its date in a week, which shows others beside it.
  func spoken(_ event: CalendarEvent, on day: CalendarDate) -> String {
    catalog.text(
      "calendar.spokenEvent",
      values: [
        "title": title(event), "time": layout == .week ? when(event) : time(event, on: day),
        "calendar": calendar(of: event)?.name ?? "",
      ])
  }

  /// Namesakes are told apart by how many came before.
  struct Attendee: Identifiable {
    struct ID: Hashable { let name: String, namesakes: Int }
    let id: ID
    let text: String
  }

  func attendees(_ event: CalendarEvent) -> [Attendee] {
    var names: [String: Int] = [:]
    return event.attendees.enumerated().map { index, name in
      defer { names[name, default: 0] += 1 }
      return Attendee(
        id: .init(name: name, namesakes: names[name, default: 0]),
        text: index == 0 && event.organized
          ? catalog.text("calendar.organizer", values: ["name": name]) : name)
    }
  }
}

extension InterfaceCatalog {
  /// Where a calendar comes from: its provider and account.
  public func source(_ address: String) -> String {
    text("calendar.source", values: ["address": address])
  }

  /// A zone's short name at a time, such as CET.
  func zoneName(_ zone: TimeZone, at date: Date) -> String {
    // American English has no short names for Europe's zones, such as CET, and British has.
    let names = [locale, Locale(identifier: "en_GB")].map {
      date.formatted(Date.FormatStyle(locale: $0, timeZone: zone).timeZone(.specificName(.short)))
    }
    return names.first { !$0.hasPrefix("GMT") } ?? names[0]
  }

  /// A zone's place and short name, such as Prague · CET. Zones such as GMT have no place.
  func zoneTitle(_ zone: TimeZone, at date: Date) -> String {
    let name = zoneName(zone, at: date)
    guard zone.identifier.contains("/"), !zone.identifier.hasPrefix("Etc/") else { return name }
    let style = Date.FormatStyle(locale: locale, timeZone: zone).timeZone(.exemplarLocation)
    return text("calendar.timeZone", values: ["place": date.formatted(style), "zone": name])
  }

  /// Also names the zone at the end when clocks change before it, such as Prague · CEST–CET.
  func zoneTitle(_ zone: TimeZone, from start: Date, to end: Date) -> String {
    let title = zoneTitle(zone, at: start), last = zoneName(zone, at: end)
    return last == zoneName(zone, at: start)
      ? title : text("calendar.timeZoneChange", values: ["timeZone": title, "last": last])
  }

  /// A time, with its zone's name in an hour that clocks repeat: 2:15 CEST, and then 2:15 CET.
  func distinctClock(_ date: Date, zone: TimeZone) -> String {
    let time = clock(date, zone: zone)
    guard let (change, repeated) = zone.clockChange(after: date - 7_200),
      date >= change - repeated, date < change + repeated
    else { return time }
    return text(
      "calendar.timeInZone", values: ["time": time, "zone": zoneName(zone, at: date)])
  }
}

extension [CGRect] {
  /// Each rectangle, from the top one down, made `reach` tall where the others and the day's hours
  /// leave space. No two share any of it, and each stays centered where it can.
  nonisolated func extended(to reach: CGFloat, within height: CGFloat) -> [CGRect] {
    var targets = self
    func free(_ index: Int) -> (above: CGFloat, below: CGFloat) {
      let box = targets[index]
      let near = targets.filter { $0.minX < box.maxX && $0.maxX > box.minX }
      let above = near.filter { $0.midY < box.midY }.map(\.maxY).max() ?? 0
      let below = near.filter { $0.midY > box.midY }.map(\.minY).min() ?? height
      return (Swift.max(0, box.minY - above), Swift.max(0, below - box.maxY))
    }
    // Upward first leaves the most space to those below, which then let each move back down.
    for index in indices {
      let space = free(index), missing = Swift.max(0, reach - self[index].height)
      let up = Swift.min(space.above, missing)
      targets[index].origin.y -= up
      targets[index].size.height += up + Swift.min(space.below, missing - up)
    }
    for index in indices.reversed() {
      let shift = self[index].midY - targets[index].midY
      targets[index].origin.y += Swift.max(0, Swift.min(shift, free(index).below))
    }
    return targets
  }
}

/// Where a day's timed events stand beside each other. Offsets are seconds from the day's start.
nonisolated struct DayBlock: Identifiable, Equatable {
  /// A shorter event is drawn this long, so that its title fits.
  static let shortest: TimeInterval = 900

  let event: CalendarEvent
  let start, end: TimeInterval
  var column = 0
  var columns = 1
  var id: CalendarEvent.ID { event.id }

  /// Events that overlap, also through others, share the width equally. Offsets count the time that
  /// really passes, or with a calendar what its clock shows, which days beside each other share.
  static func blocks(
    _ events: [CalendarEvent], in day: DateInterval, clock: Calendar? = nil
  ) -> [DayBlock] {
    let length = clock == nil ? day.duration : 86_400
    func offset(_ date: Date) -> TimeInterval {
      guard let clock else { return date.timeIntervalSince(day.start) }
      return date < day.start ? 0 : date >= day.end ? length : clock.timeOfDay(date)
    }
    var blocks = events.compactMap { event -> DayBlock? in
      guard case .timed(let start, let end) = event.time else { return nil }
      var from = offset(start)
      var to = offset(end)
      // An event that runs while clocks go back takes up all of the hour that they repeat.
      if let clock,
        let (change, repeated) = clock.timeZone.clockChange(after: max(start, day.start)),
        change <= min(end, day.end)
      {
        if change < end { from = min(from, offset(change)) }
        to = max(to, offset(change) + repeated)
      }
      from = max(0, from)
      to = min(length, max(to, from + shortest))
      return DayBlock(event: event, start: min(from, length - shortest), end: to)
    }.sorted { ($0.start, $1.end) < ($1.start, $0.end) }
    var group = 0..<0
    var ends = [TimeInterval]()
    func close() { for index in group { blocks[index].columns = ends.count } }
    for index in blocks.indices {
      if ends.allSatisfy({ $0 <= blocks[index].start }) {
        close()
        group = index..<index
        ends = []
      }
      let column = ends.firstIndex { $0 <= blocks[index].start } ?? ends.count
      if column == ends.count { ends.append(0) }
      ends[column] = blocks[index].end
      blocks[index].column = column
      group = group.lowerBound..<index + 1
    }
    close()
    return blocks
  }
}

extension TimeZone {
  /// The next time that clocks change, and how much they repeat. They skip a negative time.
  nonisolated func clockChange(after date: Date) -> (Date, repeated: TimeInterval)? {
    nextDaylightSavingTimeTransition(after: date).map {
      ($0, TimeInterval(secondsFromGMT(for: $0 - 1) - secondsFromGMT(for: $0)))
    }
  }
}

extension Calendar {
  /// The seconds since midnight that a clock shows, whatever the day's clock changes.
  nonisolated func timeOfDay(_ date: Date) -> TimeInterval {
    let parts = dateComponents([.hour, .minute, .second], from: date)
    return TimeInterval(
      (parts.hour ?? 0) * 3_600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0))
  }
}

/// An all-day event over the days of a week that it covers.
nonisolated struct WeekBar: Identifiable, Equatable {
  let event: CalendarEvent
  /// Positions in the week.
  let days: ClosedRange<Int>
  var lane = 0
  var id: CalendarEvent.ID { event.id }

  /// Each event takes the first lane that is free on all its days.
  static func bars(_ events: [CalendarEvent], over days: [CalendarDate]) -> [WeekBar] {
    var bars = events.compactMap { event -> WeekBar? in
      guard case .allDay(let start, let end) = event.time,
        let first = days.firstIndex(where: { $0 >= start && ($0 < end || $0 == start) }),
        let last = days.lastIndex(where: { $0 < end || $0 == start })
      else { return nil }
      return WeekBar(event: event, days: first...max(first, last))
    }.sorted {
      ($0.days.lowerBound, $1.days.count, $0.event.title ?? "", $0.id.event)
        < ($1.days.lowerBound, $0.days.count, $1.event.title ?? "", $1.id.event)
    }
    var ends = [Int]()
    for index in bars.indices {
      let days = bars[index].days
      let lane = ends.firstIndex { $0 < days.lowerBound } ?? ends.count
      if lane == ends.count { ends.append(0) }
      ends[lane] = days.upperBound
      bars[index].lane = lane
    }
    return bars
  }
}

/// Where a week of a month lists its events: all-day ones over the days they cover, and the others in
/// the lines that those leave free.
nonisolated struct MonthWeek {
  struct Line: Identifiable, Equatable {
    struct ID: Hashable { let event: CalendarEvent.ID, day: Int }

    let event: CalendarEvent
    /// Positions in the week.
    let days: ClosedRange<Int>
    let row: Int
    var id: ID { ID(event: event.id, day: days.lowerBound) }
  }

  let lines: [Line]
  /// How many events each day has no line for. Its last line says so.
  let more: [Int]
  /// How many lines each day takes up.
  let used: [Int]

  init(_ days: [CalendarDate], events: [[CalendarEvent]], rows: Int) {
    var known = Set<CalendarEvent.ID>()
    var lines = WeekBar.bars(events.joined().filter { known.insert($0.id).inserted }, over: days)
      .map { Line(event: $0.event, days: $0.days, row: $0.lane) }
    for (index, events) in events.enumerated() {
      var taken = Set(lines.filter { $0.days.contains(index) }.map(\.row))
      for event in events {
        guard case .timed = event.time else { continue }
        let row = (0...).first { !taken.contains($0) } ?? 0
        taken.insert(row)
        lines.append(Line(event: event, days: index...index, row: row))
      }
    }
    let all = days.indices.map { index in lines.filter { $0.days.contains(index) } }
    // A day with too many keeps its last line for how many more it has.
    let free = all.map { day in day.contains { $0.row >= rows } ? rows - 1 : rows }
    self.lines = lines.filter { line in line.days.allSatisfy { line.row < free[$0] } }
    let shown = Set(self.lines.map(\.id))
    more = all.map { $0.filter { !shown.contains($0.id) }.count }
    used = all.map { day in min(rows, (day.map(\.row).max() ?? -1) + 1) }
  }
}

/// Where a week's events stand, and which of them an arrow key reaches next.
nonisolated struct CalendarWeek {
  /// An event on one of its days. An event past midnight stands on two.
  struct Slot: Hashable {
    let event: CalendarEvent.ID
    let day: CalendarDate
    var isAllDay = false
  }

  enum Direction { case up, down, left, right }

  let days: [CalendarDate]
  let bars: [WeekBar]
  /// The timed events of each day.
  let blocks: [[DayBlock]]
  private let columns: [[(slot: Slot, start: TimeInterval)]]

  init(_ days: [CalendarDate], calendar: Calendar, events: (CalendarDate) -> [CalendarEvent]) {
    let all = days.map(events)
    var known = Set<CalendarEvent.ID>()
    let bars = WeekBar.bars(all.joined().filter { known.insert($0.id).inserted }, over: days)
    let blocks = zip(days, all).map { day, events in
      day.interval(in: calendar.timeZone).map { DayBlock.blocks(events, in: $0, clock: calendar) }
        ?? []
    }
    self.days = days
    self.bars = bars
    self.blocks = blocks
    columns = days.indices.map { index in
      // An event of several days takes the focus on its first one.
      bars.filter { $0.days.lowerBound == index }.sorted { $0.lane < $1.lane }
        .map { (Slot(event: $0.id, day: days[index], isAllDay: true), -1) }
        + blocks[index].map { (Slot(event: $0.id, day: days[index]), $0.start) }
    }
  }

  /// The first hour to show: 8:00, or the line before an earlier event that begins in the week.
  func opening(in calendar: Calendar) -> Double {
    let starts = zip(days, blocks).flatMap { day, blocks in
      blocks.filter {
        if case .timed(let start, _) = $0.event.time {
          CalendarDate(start, in: calendar.timeZone) == day
        } else {
          false
        }
      }.map(\.start)
    }
    return min(8, ((starts.min() ?? .infinity) / 3_600).rounded(.down))
  }

  /// The first time from another that no event on these days takes up for a while, or in which none
  /// shows its title and time or ends.
  func free(
    on days: [CalendarDate], from: TimeInterval, for length: TimeInterval,
    besideTitles: Bool = false
  ) -> TimeInterval? {
    var time = from
    let blocks = zip(self.days, blocks).filter { days.contains($0.0) }.flatMap(\.1)
    // The title and time of an event take up to 40 minutes.
    let taken = blocks.flatMap { block in
      besideTitles
        ? [(block.start, min(block.end, block.start + 2_400)), (block.end, block.end)]
        : [(block.start, block.end)]
    }
    for (start, end) in taken.sorted(by: { $0.0 < $1.0 }) where start < time + length {
      time = max(time, end)
    }
    return time + length <= 86_400 ? time : nil
  }

  func start(of slot: Slot) -> TimeInterval? {
    columns.joined().first { $0.slot == slot && $0.start >= 0 }?.start
  }

  /// The slot, or where its event stands once a refresh has moved it.
  func current(_ slot: Slot) -> Slot? {
    let slots = columns.joined().map(\.slot).filter { $0.event == slot.event }
    return slots.contains(slot) ? slot : slots.first
  }

  /// The event before or after on the same day, or the one nearest in time on the next day with any.
  func neighbor(of slot: Slot, _ direction: Direction) -> Slot? {
    guard let column = columns.firstIndex(where: { $0.contains { $0.slot == slot } }),
      let row = columns[column].firstIndex(where: { $0.slot == slot })
    else { return nil }
    let start = columns[column][row].start
    func nearest(_ column: [(slot: Slot, start: TimeInterval)]?) -> Slot? {
      column?.min { abs($0.start - start) < abs($1.start - start) }?.slot
    }
    switch direction {
    case .up: return row > 0 ? columns[column][row - 1].slot : nil
    case .down:
      return row + 1 < columns[column].count ? columns[column][row + 1].slot : nil
    case .left: return nearest(columns[..<column].last { !$0.isEmpty })
    case .right: return nearest(columns[(column + 1)...].first { !$0.isEmpty })
    }
  }
}
