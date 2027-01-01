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
  /// The accounts whose last read of some days failed, by Mail Profile.
  private var failed: [String: [DateInterval: Set<String>]] = [:]
  /// The reads that last failed before they could open this device's connections.
  private var unopened: Set<Read> = []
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
  /// Mail Profile. What fails is tried again with the next change or launch.
  public func clean() { Task { try? await library.clean() } }

  func isReading(_ profile: String, _ days: DateInterval?) -> Bool {
    reading.keys.contains { $0.profile == profile && $0.days == days }
  }

  func failures(_ profile: String, _ days: DateInterval) -> Set<String> {
    failed[profile]?[days] ?? []
  }

  func couldNotOpen(_ profile: String, _ days: DateInterval?) -> Bool {
    unopened.contains(Read(profile: profile, days: days, choice: choice))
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
      reading[read] = Task {
        let failures = try? await library.refresh(profile: profile, days: days)
        // Nobody waits for it, and another read may have taken its place.
        guard !Task.isCancelled else { return }
        if failures == nil { unopened.insert(read) }
        if let failures, read.choice == choice {
          if let days { failed[profile, default: [:]][days] = failures.isEmpty ? nil : failures }
          unopened.subtract([read, Read(profile: profile, days: nil, choice: choice)])
        }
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
    unopened = []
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

  /// What a window's read depends on. Another page starts its own.
  struct Reading: Equatable {
    let page: ObjectIdentifier
    let week: DateInterval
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
  private(set) var snapshot: CalendarSnapshot?
  /// The week and the choice that the snapshot is of. Others can be on screen before their own
  /// arrives.
  private var held: Reading?
  private var unheld = false
  /// Whether this device could not say what it holds, or which accounts are connected. What was
  /// shown before stays.
  public var unreadable: Bool { unheld || calendars.couldNotOpen(profile, span) }
  /// The read that the person asked for.
  @ObservationIgnored private var asked: Task<Void, Never>?
  /// The event whose details are open.
  var open: CalendarEvent.ID?
  var request: CalendarRequest?
  /// What an alert says about a change that failed.
  var refusal: String?
  /// The account that the person is asked about before it is disconnected.
  public var disconnecting: CalendarConnection?

  /// Without events, as in Settings, the page reads only which calendars there are.
  public init(
    _ calendars: Calendars, profile: String, name: @escaping () -> String,
    suggesting address: String?, catalog: InterfaceCatalog, showsEvents: Bool = true,
    present: @escaping CalendarSignIn, now: @escaping () -> Date = { .now }
  ) {
    self.calendars = calendars
    self.profile = profile
    self.name = name
    suggested = address
    self.catalog = catalog
    self.showsEvents = showsEvents
    self.present = present
    self.now = now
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
  var today: CalendarDate { CalendarDate(now(), in: zone) }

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
    Reading(page: ObjectIdentifier(self), week: week(of: day), choice: calendars.choice)
  }
  /// The days to read. Without events there are none.
  private var span: DateInterval? { showsEvents ? week(of: day) : nil }
  var holding: Holding { Holding(page: ObjectIdentifier(self), revision: calendars.revision) }

  func days(inWeekOf day: CalendarDate) -> [CalendarDate] {
    let first = CalendarDate(week(of: day).start, in: zone)
    return (0..<7).map { self.day($0, from: first) }
  }

  /// What iPhone shows: the day and the rest of its week.
  var agenda: [CalendarDate] { days(inWeekOf: day).filter { $0 >= day } }

  /// The weeks that show the day's month, which can begin and end in its neighbours.
  var month: [[CalendarDate]] {
    let first = CalendarDate(year: day.year, month: day.month, day: 1)
    return (0..<6).map { days(inWeekOf: self.day($0 * 7, from: first)) }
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
    let days = week(of: day)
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
  func reload() async { await load(week(of: day)) }

  private func load(_ days: DateInterval) async {
    let reading = reading
    do {
      let value = try await calendars.snapshot(
        profile: profile, days: showsEvents ? days : nil)
      guard !Task.isCancelled, days == week(of: day) else { return }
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
    let days = week(of: day)
    if snapshot == nil { await load(days) }
    await calendars.refresh(profile: profile, days: showsEvents ? days : nil, force: true)
    await load(days)
  }

  // MARK: Content

  public var sources: [CalendarSnapshot.Source] {
    (snapshot?.sources ?? []).filter { !calendars.removed.contains($0.id) }
  }

  /// What this device holds of the week on screen. Nil until it was looked up.
  private var shown: CalendarSnapshot? { held?.week == week(of: day) ? snapshot : nil }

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

  /// The event whose details are open, while its calendar shows.
  var opened: CalendarEvent? {
    snapshot?.events.first { $0.id == open && isKnown($0.id.calendar) }
  }

  func events(on day: CalendarDate) -> [CalendarEvent] {
    // An event that the person declined stays out, as the approved display settings start.
    // Another week's events stay out too: how old they are here is not known yet.
    (shown?.events ?? []).filter { !$0.declined && isKnown($0.id.calendar) }
      .events(on: day, in: zone)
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

  func calendar(of event: CalendarEvent) -> PersonalCalendar? {
    sources.first { $0.id == event.id.calendar.connection }?.calendars
      .first { $0.id == event.id.calendar }
  }

  /// What is known of some days for the account's chosen calendars.
  private func parts(_ connection: CalendarConnection, on days: [CalendarDate])
    -> [CalendarSnapshot.Part]
  {
    let spans = days.compactMap { $0.interval(in: zone) }
    return known(connection).flatMap {
      shown?.parts[.init(connection: connection.id, calendar: $0)] ?? []
    }.filter { part in spans.contains { $0.start < part.days.end && $0.end > part.days.start } }
  }

  /// The accounts with a chosen calendar whose events for some days, or else for the week on screen,
  /// are not on this device.
  private func incomplete(on days: [CalendarDate]? = nil) -> [CalendarConnection] {
    guard shown != nil else { return [] }
    let days = days ?? self.days(inWeekOf: day)
    return sources.map(\.connection).filter {
      known($0) != calendars.selection($0) || parts($0, on: days).contains { $0.read == nil }
    }
  }
  /// Whether events of the day can be missing from it.
  var isIncomplete: Bool { shown == nil || !incomplete(on: [day]).isEmpty }
  /// Whether this device still looks up what it holds of the week on screen.
  var isLookingUp: Bool { shown == nil && !unreadable }
  /// What a day without events says. Only a day that was read is free.
  var emptyDay: String {
    catalog.text(isIncomplete ? "calendar.notLoaded" : "calendar.noEvents")
  }

  private var failures: Set<String> {
    guard let span else { return Set(sources.filter(\.isUnlisted).map(\.id)) }
    return calendars.failures(profile, span)
  }
  public var isReading: Bool { calendars.isReading(profile, span) }

  /// Names an account whose first read of the days still runs.
  func loading(on days: [CalendarDate]) -> String? {
    guard isReading,
      let waiting = incomplete(on: days).first(where: {
        !$0.needsSignIn && !failures.contains($0.id)
      })
    else { return nil }
    return catalog.text(
      "calendar.loading", values: ["address": catalog.source(waiting.address)])
  }

  public var notices: [Notice] { notices(on: [day]) }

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
        let detail =
          if let updated {
            catalog.text(
              missing ? "calendar.showingPartly" : "calendar.showing", values: ["time": updated])
          } else { missing ? catalog.text("calendar.notLoaded") : "" }
        return Notice(
          connection: connection,
          title: catalog.text(
            refused ? "calendar.signInDetail" : "calendar.refreshFailed",
            values: ["address": connection.address]),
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
      (parts(connection, on: days).compactMap(\.read) + events.compactMap { shown?.reads[$0.id] })
      .min()
  }

  /// When the events on some days were read, for the calendar that waited longest.
  func freshness(on days: [CalendarDate]) -> String? {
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

  func signIn(to connection: CalendarConnection) async {
    let request = CalendarRequest(
      calendars, profile: profile, address: connection.address, renewing: connection.id,
      present: present)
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

  /// The event's time as one of its days shows it.
  func time(_ event: CalendarEvent, on day: CalendarDate) -> String {
    guard case .timed(let start, let end) = event.time, let interval = day.interval(in: zone) else {
      return catalog.text("calendar.allDayEvent")
    }
    let from = catalog.clock(start, zone: zone), to = catalog.clock(end, zone: zone)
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
      let from = catalog.clock(start, zone: zone), to = catalog.clock(end, zone: zone)
      func at(_ day: CalendarDate, _ time: String) -> String {
        catalog.text("calendar.when", values: ["date": long(day), "time": time])
      }
      if first != last { return range(at(first, from), at(last, to)) }
      return at(
        first,
        start == end ? from : catalog.text("invitation.times", values: ["start": from, "end": to]))
    }
  }

  func spoken(_ event: CalendarEvent, on day: CalendarDate) -> String {
    catalog.text(
      "calendar.spokenEvent",
      values: [
        "title": title(event), "time": time(event, on: day),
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

  /// Events that overlap, also through others, share the width equally.
  static func blocks(_ events: [CalendarEvent], in day: DateInterval) -> [DayBlock] {
    var blocks = events.compactMap { event -> DayBlock? in
      guard case .timed(let start, let end) = event.time else { return nil }
      let from = max(0, start.timeIntervalSince(day.start))
      let to = min(day.duration, max(end.timeIntervalSince(day.start), from + shortest))
      return DayBlock(event: event, start: min(from, day.duration - shortest), end: to)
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
