import EventKit
import Foundation
import MailDomain
import PrivateInbox

extension AppleSession {
  public func invitationEvents(account: MailboxScope.Account) throws -> some InvitationEventStore {
    try read { AppleInvitationEvents(access: try vault.calendars(account: account.id)) }
  }
}

@MainActor private struct AppleInvitationEvents: InvitationEventStore {
  let access: CalendarAccess

  func invitationEvents() async throws -> [String: StoredPreferences] {
    do { return try await access.invitationEvents() } catch {
      throw AppleSession.sessionFailure(error)
    }
  }

  func saveInvitationEvents(_ document: String, mailbox: String, expected: Int) async throws -> Int
  {
    do {
      return try await access.saveInvitationEvents(document, mailbox: mailbox, expected: expected)
    } catch { throw AppleSession.sessionFailure(error) }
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
    _ = try? await store.requestFullAccessToEvents()
    // A store from before the answer keeps no calendars.
    store.reset()
    return access()
  }

  public func calendars() -> (all: [DeviceCalendar], preferred: DeviceCalendar.ID?) {
    let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
    return (writable.map(Self.calendar), store.defaultCalendarForNewEvents?.calendarIdentifier)
  }

  private static func calendar(_ calendar: EKCalendar) -> DeviceCalendar {
    DeviceCalendar(
      id: calendar.calendarIdentifier, title: calendar.title, account: calendar.source?.title ?? "")
  }

  public func add(_ meeting: DeviceEvent, to id: DeviceCalendar.ID)
    throws(DeviceCalendarFailure) -> DeviceEvent.ID
  {
    guard access() == .on else { throw .accessOff }
    guard let calendar = store.calendar(withIdentifier: id), calendar.allowsContentModifications
    else { throw .calendarUnavailable }
    let event = EKEvent(eventStore: store)
    event.calendar = calendar
    event.title = meeting.title
    event.location = meeting.location
    event.isAllDay = meeting.start.allDay
    if meeting.start.allDay {
      // DATE endpoints are UTC days, and the last one is not part of the meeting.
      event.startDate = Self.localDay(meeting.start.at)
      event.endDate = Self.localDay(meeting.end.map { $0.at - 86_400_000 } ?? meeting.start.at)
    } else {
      event.timeZone = meeting.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
      event.startDate = Self.date(meeting.start.at)
      event.endDate = Self.date(meeting.end?.at ?? meeting.start.at)
    }
    if let last = meeting.lastStart {
      event.addRecurrenceRule(
        EKRecurrenceRule(
          recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(end: Self.date(last))))
    }
    do { try store.save(event, span: .futureEvents, commit: true) } catch {
      store.reset()
      throw .notSaved
    }
    guard let local = event.eventIdentifier else { throw .notSaved }
    let saved = DeviceEvent.ID(local: local, shared: event.calendarItemExternalIdentifier)
    do {
      for start in meeting.skipped { try skip(Self.date(start), of: local, in: calendar) }
    } catch {
      try remove(saved)
      throw .notSaved
    }
    return saved
  }

  private func skip(_ start: Date, of event: String, in calendar: EKCalendar) throws {
    let span = store.predicateForEvents(
      withStart: start, end: start.addingTimeInterval(1), calendars: [calendar])
    let meeting = store.events(matching: span).first {
      $0.eventIdentifier == event && $0.startDate == start
    }
    if let meeting { try store.remove(meeting, span: .thisEvent, commit: true) }
  }

  public func remove(_ id: DeviceEvent.ID) throws(DeviceCalendarFailure) {
    guard let event = event(id) else { return }
    do { try store.remove(event, span: .futureEvents, commit: true) } catch {
      store.reset()
      throw .notSaved
    }
  }

  public func calendar(of id: DeviceEvent.ID) -> DeviceCalendar? {
    event(id)?.calendar.map(Self.calendar)
  }

  // EventKit has no link to an event. These are what the Calendar apps themselves open.
  public func link(to id: DeviceEvent.ID) -> URL? {
    guard let event = event(id) else { return nil }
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

  private func event(_ id: DeviceEvent.ID) -> EKEvent? {
    store.event(withIdentifier: id.local)
      ?? id.shared.flatMap { store.calendarItems(withExternalIdentifier: $0).first as? EKEvent }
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

  private static func localDay(_ at: Double) -> Date {
    var days = Calendar(identifier: .gregorian)
    days.timeZone = .gmt
    let day = days.dateComponents([.year, .month, .day], from: date(at))
    days.timeZone = .current
    return days.date(from: day) ?? date(at)
  }
}
