import Foundation
import MailDomain

/// What the person enters for a new event, until the provider has it.
@Observable final class NewEvent: Identifiable {
  enum Failure: Equatable {
    /// Nothing was added.
    case offline, unsaved, refused
    /// It may have been added. The same event is sent again, so what was entered stays as it is.
    case unconfirmed
    case signIn
  }

  let page: CalendarPage
  /// The device can move to another zone while the person enters hours of this one.
  let clock: Calendar
  var title = ""
  var allDay = false {
    didSet {
      // An event until midnight does not take up the day that begins then.
      if allDay, end > start, end == clock.startOfDay(for: end) {
        end = max(start, clock.date(byAdding: .day, value: -1, to: end) ?? start)
      }
    }
  }
  /// Moves the end along, so that the event keeps its length.
  var start: Date {
    didSet {
      let days = clock.dateComponents(
        [.day], from: clock.startOfDay(for: oldValue), to: clock.startOfDay(for: start))
      end =
        allDay
        ? clock.date(byAdding: .day, value: days.day ?? 0, to: end) ?? start
        : end + start.timeIntervalSince(oldValue)
    }
  }
  var end: Date
  var calendar: PersonalCalendar.ID?
  private(set) var saving = false
  private(set) var failure: Failure?
  /// Why the last sign-in did not give the permission.
  private(set) var refusal: String?
  /// Whether the provider can have the event already. Nothing else can be entered then.
  private(set) var isUnconfirmed = false
  // Google takes lowercase hexadecimal digits.
  private let event = UUID().uuidString.lowercased().replacing("-", with: "")

  init(_ page: CalendarPage, now: Date) {
    self.page = page
    let clock = page.calendar
    self.clock = clock
    let day = page.date(page.day)
    let first =
      (page.day == page.today
        ? clock.dateInterval(of: .hour, for: now)?.end
        : clock.date(bySettingHour: 9, minute: 0, second: 0, of: day)) ?? day
    start = first
    end = first + 3_600
    // Google's ID for an account's own calendar is its address.
    let calendars = page.writable
    calendar = (calendars.first { $0.id.calendar == $0.account } ?? calendars.first)?.id
  }

  /// The calendars to choose from. The chosen one stays when it takes no more events.
  var calendars: [PersonalCalendar] {
    page.sources.flatMap(\.calendars).filter { calendar in
      calendar.id == self.calendar || page.writable.contains { $0.id == calendar.id }
    }
  }

  var isLocked: Bool { saving || isUnconfirmed }

  var isValid: Bool {
    guard page.writable.contains(where: { $0.id == calendar }) else { return false }
    return allDay ? day(start) <= day(end) : start <= end
  }

  private func day(_ date: Date) -> CalendarDate { CalendarDate(date, in: clock.timeZone) }

  private var time: CalendarEvent.Time {
    guard allDay else { return .timed(start: start, end: end) }
    let next = clock.date(byAdding: .day, value: 1, to: clock.startOfDay(for: end)) ?? end
    return .allDay(start: day(start), end: day(next))
  }

  /// Adds the event once, however often it is asked. Returns whether the provider has it.
  func add() async -> Bool {
    guard !saving, isValid, let calendar else { return false }
    saving = true
    failure = nil
    refusal = nil
    defer { saving = false }
    do {
      try await page.calendars.add(
        NewCalendarEvent(
          id: .init(calendar: calendar, event: event),
          title: title.trimmingCharacters(in: .whitespacesAndNewlines), time: time,
          zone: clock.timeZone),
        confirming: isUnconfirmed)
      page.day = day(start)
      return true
    } catch CalendarFailure.unconfirmed {
      isUnconfirmed = true
      failure = .unconfirmed
    } catch CalendarFailure.signInRequired {
      failure = .signIn
    } catch {
      isUnconfirmed = false
      switch error {
      case CalendarFailure.refused, CalendarFailure.removed: failure = .refused
      case SessionFailure.offline: failure = .offline
      default: failure = .unsaved
      }
    }
    return false
  }

  /// Asks Google for the permission again. What was entered stays.
  func signIn() async {
    guard !saving, let source = page.sources.first(where: { $0.id == calendar?.connection })
    else { return }
    saving = true
    defer { saving = false }
    let request = page.renewal(of: source.connection)
    if await request.ask() { failure = isUnconfirmed ? .unconfirmed : nil }
    refusal = request.message(page.catalog)
  }
}
