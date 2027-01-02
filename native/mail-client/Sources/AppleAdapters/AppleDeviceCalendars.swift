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
    event.isAllDay = meeting.start.allDay
    if meeting.start.allDay {
      // DATE endpoints are UTC days, and the last one is not part of the meeting.
      event.startDate = Self.start(meeting.start)
      event.endDate = Self.localDay(meeting.end.map { $0.at - 86_400_000 } ?? meeting.start.at)
    } else {
      event.timeZone = meeting.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
      event.startDate = Self.start(meeting.start)
      event.endDate = Self.date(meeting.end?.at ?? meeting.start.at)
    }
    if let last = meeting.lastStart {
      event.addRecurrenceRule(
        EKRecurrenceRule(
          recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(end: Self.date(last))))
    }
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
