import EventKit
import Foundation
import MailDomain
import PrivateInbox

extension AppleSession {
  /// For whichever account a mailbox is of.
  public var invitationEvents: some InvitationEventStore { AppleInvitationEvents(vault: vault) }
}

@MainActor private struct AppleInvitationEvents: InvitationEventStore {
  let vault: SessionVault

  func invitationEvents(beside mailbox: MailboxScope) async throws
    -> [String: StoredInvitationEvents]
  {
    do {
      return try await vault.calendars(account: mailbox.account.id)
        .invitationEvents(beside: Self.mailbox(mailbox))
    } catch {
      throw AppleSession.sessionFailure(error)
    }
  }

  func saveInvitationEvents(
    _ document: String, of id: String, files: UUID?, beside mailbox: MailboxScope,
    expected: Int
  ) async throws -> Int {
    do {
      return try await vault.calendars(account: mailbox.account.id).saveInvitationEvents(
        document, of: id, files: files, beside: Self.mailbox(mailbox), expected: expected)
    } catch { throw AppleSession.sessionFailure(error) }
  }

  private static func mailbox(_ scope: MailboxScope) -> CalendarAccess.Mailbox {
    .init(
      id: scope.connection.id.rawValue, epoch: scope.connection.epoch,
      generation: scope.generation, profile: scope.profile)
  }
}

/// The calendars in the device's Calendar app.
public actor AppleDeviceCalendars: DeviceCalendarOperations {
  private let store = EKEventStore()

  public init() {}

  // Write-only access cannot list calendars or find an event again.
  public func access() -> DeviceCalendarAccess {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .notDetermined: .undecided
    case .fullAccess: .on
    default: .off
    }
  }

  public func requestAccess() async -> DeviceCalendarAccess {
    if access() == .undecided {
      _ = try? await store.requestFullAccessToEvents()
      // A store from before the answer keeps no calendars.
      store.reset()
    }
    return access()
  }

  public func calendars() -> (all: [DeviceCalendar], preferred: DeviceCalendar.ID?) {
    let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
    return (writable.map(Self.calendar), store.defaultCalendarForNewEvents?.calendarIdentifier)
  }

  private static func calendar(_ calendar: EKCalendar) -> DeviceCalendar {
    DeviceCalendar(
      id: calendar.calendarIdentifier, title: calendar.title,
      account: .init(
        id: calendar.source?.sourceIdentifier ?? "", name: calendar.source?.title ?? ""))
  }

  public func add<Record: Sendable>(
    _ meeting: DeviceEvent, to id: DeviceCalendar.ID,
    record: @Sendable (DeviceEvent.ID) async throws -> Record,
    confirm: @Sendable (DeviceEventSearch) throws -> Void
  ) async throws -> (event: DeviceEvent.ID, record: Record) {
    var calendar = try writable(id)
    let event = EKEvent(eventStore: store)
    event.calendar = calendar
    event.title = meeting.title
    event.location = meeting.location
    Self.set(event, at: meeting)
    event.recurrenceRules = Self.rules(meeting)
    let record = try await record(
      DeviceEvent.ID(
        local: event.calendarItemIdentifier, calendar: id,
        account: calendar.source?.sourceIdentifier ?? "", shared: nil))
    // Recording can take long enough for the calendar to change.
    calendar = try writable(id)
    try confirm(find)
    event.calendar = calendar
    do { try store.save(event, span: .futureEvents, commit: true) } catch {
      store.reset()
      _ = try writable(id)
      throw DeviceCalendarFailure.notSaved
    }
    // Saving gives the event the name that its copies share.
    let name = Self.name(event, in: calendar)
    guard !meeting.skipped.isEmpty else { return (name, record) }
    do {
      // A search finds the meetings of a series only once it is committed.
      for start in meeting.skipped {
        guard let meeting = self.meeting(Self.date(start), of: event) else {
          throw DeviceCalendarFailure.notSaved
        }
        try store.remove(meeting, span: .thisEvent, commit: false)
      }
      try store.commit()
    } catch {
      store.reset()
      // The series would have the meetings twice. When it cannot be removed, it was added.
      guard (try? remove(name)) != nil else { return (name, record) }
      _ = try writable(id)
      throw DeviceCalendarFailure.notSaved
    }
    return (name, record)
  }

  private static func set(_ event: EKEvent, at meeting: DeviceEvent) {
    event.isAllDay = meeting.start.allDay
    event.startDate = start(meeting.start)
    if meeting.start.allDay {
      // DATE endpoints are UTC days, and the last one is not part of the meeting.
      event.endDate = localDay(meeting.end.map { $0.at - 86_400_000 } ?? meeting.start.at)
    } else {
      event.timeZone = meeting.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
      event.endDate = date(meeting.end?.at ?? meeting.start.at)
    }
  }

  private static func rules(_ meeting: DeviceEvent) -> [EKRecurrenceRule]? {
    meeting.lastStart.map {
      [
        EKRecurrenceRule(
          recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(end: date($0)))
      ]
    }
  }

  public func has(_ calendar: DeviceCalendar.ID) -> Bool {
    store.calendar(withIdentifier: calendar) != nil
  }

  /// The event or the one meeting of it, in a calendar that takes changes.
  private func changeable(_ id: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure)
    -> (event: EKEvent, calendar: EKCalendar)?
  {
    guard access() == .on else { throw .accessOff }
    // The store can still have the event as it was before the person changed it, while a search finds
    // its meetings as they are now. They would look deleted.
    store.reset()
    guard let whole = try event(id), let calendar = whole.calendar else { return nil }
    guard let event = meeting == nil ? whole : self.meeting(Self.date(meeting ?? 0), of: whole)
    else { return nil }
    guard calendar.allowsContentModifications else { throw .calendarUnavailable }
    return (event, calendar)
  }

  public func update(
    _ id: DeviceEvent.ID, meeting: Double?, from old: DeviceEvent?, tried: [DeviceEvent],
    to new: DeviceEvent
  ) throws(DeviceCalendarFailure) -> DeviceEvent.Found? {
    guard let (event, calendar) = try changeable(id, meeting: meeting) else { return nil }
    // A change that was made but not recorded is at its times already.
    let made = (tried + [new]).last { has(event, timesOf: $0) }
    let series = meeting == nil ? made ?? old ?? Self.series(event) : nil
    // The person gave it another recurrence, which this would replace.
    guard series != nil || meeting != nil || !event.hasRecurrenceRules else { throw .unknownPlace }
    // What was tried counts only where the event has it, because it may never have been made.
    let moved = tried.contains {
      !$0.sameTime(as: new)
        && (meeting == nil ? has(event, timesOf: $0) : has(event, hoursOf: $0))
    }
    let moves =
      (meeting != nil || !has(event, timesOf: new)) && (old?.sameTime(as: new) != true || moved)
    // Nothing tells what the person edited in an event of an older version of the app.
    let title =
      !new.title.isEmpty && event.title != new.title
      && (old.map { $0.title != new.title } == true || tried.contains { $0.title == event.title })
    let location =
      event.location != new.location
      && (old.map { $0.location != new.location } == true
        || tried.contains { $0.location == event.location })
    var deleted: [Double] = []
    var kept: [(start: Double, details: Details)] = []
    do {
      if moves, let series, series.lastStart != nil {
        let (gone, changed) = gaps(of: event, in: series)
        deleted = gone.compactMap { new.start(of: $0, in: series) }
        // A meeting that was changed on its own would stay at its time, so it starts over with what
        // the person added to it.
        let stays = has(event, hoursOf: new)
        for (start, meeting) in changed {
          if let start = start.flatMap({ new.start(of: $0, in: series) }) {
            // Nothing would bring it back to a series that only got more or fewer meetings.
            guard !stays else { continue }
            kept.append((start, Details(meeting, in: event)))
          }
          try store.remove(meeting, span: .thisEvent, commit: false)
        }
      }
      if title { event.title = new.title }
      if location { event.location = new.location }
      if moves {
        Self.set(event, at: new)
        if meeting == nil { event.recurrenceRules = Self.rules(new) }
      }
      try store.save(event, span: meeting == nil ? .futureEvents : .thisEvent, commit: false)
      // Saving other times brings back what the person deleted, so both are one change.
      for start in new.skipped.union(deleted) {
        guard let meeting = self.meeting(Self.date(start), of: event) else { continue }
        try store.remove(meeting, span: .thisEvent, commit: false)
      }
      for (start, details) in kept where !new.skipped.contains(start) {
        guard let meeting = self.meeting(Self.date(start), of: event) else { continue }
        details.add(to: meeting)
        try store.save(meeting, span: .thisEvent, commit: false)
      }
      try store.commit()
    } catch {
      store.reset()
      throw .notSaved
    }
    guard let whole = meeting == nil ? event : try self.event(id) else { return nil }
    return .init(
      event: Self.name(whole, in: calendar), calendar: Self.calendar(calendar), has: true)
  }

  public func lost(
    _ id: DeviceEvent.ID, from old: DeviceEvent?, tried: [DeviceEvent], to new: DeviceEvent
  ) throws(DeviceCalendarFailure) -> Set<Double> {
    guard let (event, _) = try changeable(id, meeting: nil),
      let series = tried.last(where: { has(event, timesOf: $0) }) ?? old
        ?? Self.series(event), series.lastStart != nil
    else { return [] }
    return Set(
      gaps(of: event, in: series).0.filter { new.start(of: $0, in: series) == nil }
        .compactMap { (old ?? new).start(after: $0, in: series) })
  }

  public func cancel(_ id: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure) -> Bool {
    guard let (event, _) = try changeable(id, meeting: meeting) else { return false }
    do {
      try store.remove(event, span: meeting == nil ? .futureEvents : .thisEvent, commit: true)
    } catch {
      store.reset()
      throw .notSaved
    }
    return true
  }

  /// What one meeting of a series has of its own, other than its time.
  private struct Details {
    /// Nil when it has those of the series. A place can also be left out.
    let title, location: String??
    let notes: String?
    let url: URL?
    let alarms: [EKAlarm]?
    let availability: EKEventAvailability

    init(_ meeting: EKEvent, in series: EKEvent) {
      title = meeting.title == series.title ? nil : .some(meeting.title)
      location = meeting.location == series.location ? nil : .some(meeting.location)
      (notes, url, availability) = (meeting.notes, meeting.url, meeting.availability)
      alarms = meeting.alarms?.compactMap { $0.copy() as? EKAlarm }
    }

    func add(to meeting: EKEvent) {
      if let title { meeting.title = title }
      if let location { meeting.location = location }
      (meeting.notes, meeting.url, meeting.alarms) = (notes, url, alarms)
      if availability != .notSupported { meeting.availability = availability }
    }
  }

  private func has(_ event: EKEvent, timesOf version: DeviceEvent) -> Bool {
    has(event, hoursOf: version)
      && event.recurrenceRules?.first?.recurrenceEnd?.endDate == version.lastStart.map(Self.date)
  }

  private func has(_ event: EKEvent, hoursOf version: DeviceEvent) -> Bool {
    let times = EKEvent(eventStore: store)
    Self.set(times, at: version)
    return event.isAllDay == times.isAllDay && event.startDate == times.startDate
      && event.endDate == times.endDate && event.timeZone == times.timeZone
  }

  /// A weekly series as the calendar has it. Nil when it also repeats otherwise.
  private static func series(_ event: EKEvent) -> DeviceEvent? {
    guard let rules = event.recurrenceRules, rules.count == 1, let rule = rules.first,
      rule.frequency == .weekly, rule.interval == 1, let end = rule.recurrenceEnd?.endDate,
      !event.isAllDay, repeatsOnce(rule, as: event)
    else { return nil }
    func at(_ date: Date) -> Double { date.timeIntervalSince1970 * 1000 }
    return DeviceEvent(
      title: event.title ?? "", location: event.location,
      start: MeetingTime(at: at(event.startDate), allDay: false),
      end: MeetingTime(at: at(event.endDate), allDay: false),
      timeZone: event.timeZone?.identifier, lastStart: at(end))
  }

  /// Whether a weekly rule has only the weekday that the event starts on.
  private static func repeatsOnce(_ rule: EKRecurrenceRule, as event: EKEvent) -> Bool {
    guard let days = rule.daysOfTheWeek, !days.isEmpty else { return true }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = event.timeZone ?? .current
    return days.map(\.dayOfTheWeek.rawValue)
      == [calendar.component(.weekday, from: event.startDate)]
  }

  /// Which meetings of the series the person deleted, and those that were changed on their own with
  /// the start they have in `series`.
  private func gaps(of event: EKEvent, in series: DeviceEvent)
    -> ([Double], [(start: Double?, meeting: EKEvent)])
  {
    let starts = series.starts ?? []
    let rule = event.recurrenceRules?.first
    // The person can have moved the whole series.
    let shift = event.startDate.timeIntervalSince(Self.start(series.start)) * 1000
    let now = DeviceEvent(
      title: "", location: nil,
      start: MeetingTime(at: series.start.at + shift, allDay: series.start.allDay), end: nil,
      timeZone: event.timeZone?.identifier ?? series.timeZone,
      // A day more, for a clock change.
      lastStart: series.lastStart.map { $0 + shift + 86_400_000 })
    let (found, alone) = meetings(of: event, in: now)
    let names = Dictionary(
      zip((now.starts ?? []).map(Self.date), starts), uniquingKeysWith: { first, _ in first })
    let changed = alone.map { (start: names[$0.occurrenceDate], meeting: $0) }
    // Nothing tells which meetings are gone from a series that also repeats otherwise.
    guard shift == 0 || rule?.frequency == .weekly && rule?.interval == 1 else {
      return ([], changed)
    }
    let end = rule?.recurrenceEnd?.endDate
    let deleted = zip(starts, now.starts ?? []).filter { start, now in
      // A series that is moved to a later time loses its last meeting, because its end stays.
      let lost = end.map { Self.date(start) <= $0 && Self.date(now) > $0 } == true
      return !lost && !found.contains(Self.date(now))
    }
    return (deleted.map(\.0), changed)
  }

  /// When the meetings that the series still has were to start at first, and those that were changed
  /// on their own. Calendar searches at most four years.
  private func meetings(of series: EKEvent, in old: DeviceEvent) -> (Set<Date>, [EKEvent]) {
    guard let name = series.calendarItemExternalIdentifier else { return ([], []) }
    let margin = 730.0 * 86_400
    let last = Self.date(old.lastStart ?? old.start.at).addingTimeInterval(margin)
    var from = Self.date(old.start.at).addingTimeInterval(-margin)
    var starts: Set<Date> = [], changed: [EKEvent] = []
    while from < last {
      let to = min(from.addingTimeInterval(1400 * 86_400), last)
      for event in store.events(
        matching: store.predicateForEvents(
          withStart: from, end: to, calendars: [series.calendar]))
      {
        let own = event.calendarItemExternalIdentifier
        guard own == name || own?.hasPrefix(name + "/RID=") == true else { continue }
        // A meeting across the edge of two searches is found twice.
        if starts.insert(event.occurrenceDate).inserted, own != name { changed.append(event) }
      }
      from = to
    }
    return (starts, changed)
  }

  private func writable(_ id: DeviceCalendar.ID) throws(DeviceCalendarFailure) -> EKCalendar {
    guard access() == .on else { throw .accessOff }
    guard let calendar = store.calendar(withIdentifier: id), calendar.allowsContentModifications
    else { throw .calendarUnavailable }
    return calendar
  }

  private static func name(_ event: EKEvent, in calendar: EKCalendar) -> DeviceEvent.ID {
    DeviceEvent.ID(
      local: event.calendarItemIdentifier, calendar: calendar.calendarIdentifier,
      account: calendar.source?.sourceIdentifier ?? "",
      shared: event.calendarItemExternalIdentifier)
  }

  /// One meeting of a series, also when the person moved it. Calendar searches at most four years.
  private func meeting(_ start: Date, of series: EKEvent) -> EKEvent? {
    guard let name = series.calendarItemExternalIdentifier else { return nil }
    for days in [1.0, 730] {
      let margin = days * 86_400
      let span = store.predicateForEvents(
        withStart: start.addingTimeInterval(-margin), end: start.addingTimeInterval(margin),
        calendars: [series.calendar])
      // A meeting that was changed has the name of its series with an addition.
      let found = store.events(matching: span).first {
        guard $0.occurrenceDate == start, let own = $0.calendarItemExternalIdentifier else {
          return false
        }
        return own == name || own.hasPrefix(name + "/RID=")
      }
      if let found { return found }
    }
    return nil
  }

  /// Removes what was just added, so a copy that only shares the server's name is never removed.
  public func remove(_ id: DeviceEvent.ID) throws(DeviceCalendarFailure) {
    guard let event = store.calendarItem(withIdentifier: id.local) as? EKEvent else {
      throw .unknownPlace
    }
    do { try store.remove(event, span: .futureEvents, commit: true) } catch {
      store.reset()
      throw .notSaved
    }
  }

  public func find(_ id: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure)
    -> DeviceEvent.Found?
  {
    guard let event = try event(id), let calendar = event.calendar else { return nil }
    return .init(
      event: Self.name(event, in: calendar), calendar: Self.calendar(calendar),
      has: meeting.map { self.meeting(Self.date($0), of: event) != nil } ?? true)
  }

  // EventKit has no link to an event. These are what the Calendar apps themselves open.
  public func link(to id: DeviceEvent.ID, meeting: Double?) -> URL? {
    guard let whole = try? event(id),
      let event = meeting.map({ self.meeting(Self.date($0), of: whole) }) ?? whole
    else { return nil }
    #if os(iOS)
      return URL(string: "calshow:\(Int(event.startDate.timeIntervalSinceReferenceDate))")
    #else
      // A series needs the meeting's start too.
      let start = event.startDate.formatted(
        .verbatim(
          "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)Z",
          locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt,
          calendar: Calendar(identifier: .gregorian)))
      let meeting = event.hasRecurrenceRules ? start + "/" : ""
      return URL(
        string: "ical://ekevent/\(meeting)\(event.calendarItemIdentifier)?method=show&options=more")
    #endif
  }

  private func event(_ id: DeviceEvent.ID) throws(DeviceCalendarFailure) -> EKEvent? {
    if let event = store.calendarItem(withIdentifier: id.local) as? EKEvent { return event }
    let copies = id.shared.map { store.calendarItems(withExternalIdentifier: $0) } ?? []
    if let own = copies.first(where: { $0.calendar?.calendarIdentifier == id.calendar }) {
      return own as? EKEvent
    }
    guard Set(copies.map(\.calendar?.calendarIdentifier)).count < 2 else { throw .unknownPlace }
    // An account that is turned off takes its events along, and brings them back later. Meanwhile a
    // copy in another account does not tell whether the event was moved there.
    guard store.source(withIdentifier: id.account) != nil else { throw .unknownPlace }
    return copies.first as? EKEvent
  }

  public func changes() -> AsyncStream<Void> {
    AsyncStream { continuation in
      let reading = Task {
        for await _ in NotificationCenter.default.notifications(named: .EKEventStoreChanged) {
          continuation.yield()
        }
      }
      continuation.onTermination = { _ in reading.cancel() }
    }
  }

  private static func date(_ at: Double) -> Date { Date(timeIntervalSince1970: at / 1000) }

  private static func start(_ time: MeetingTime) -> Date {
    time.allDay ? localDay(time.at) : date(time.at)
  }

  private static func localDay(_ at: Double) -> Date {
    var days = Calendar(identifier: .gregorian)
    days.timeZone = .gmt
    let day = days.dateComponents([.year, .month, .day], from: date(at))
    days.timeZone = .current
    return days.date(from: day) ?? date(at)
  }
}
