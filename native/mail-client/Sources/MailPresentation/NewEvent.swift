import Foundation
import MailDomain
import MailEngine

#if os(iOS)
  import UIKit
#endif

/// What the person enters for a new event, until the provider has it.
@Observable final class NewEvent: Identifiable {
  enum Failure: Equatable {
    /// Nothing was added.
    case offline, unsaved, refused
    /// It may have been added. The same event is sent again, so what was entered stays as it is.
    case unconfirmed
    /// It was added, and then deleted or moved to another calendar. Google tells no difference, so
    /// the event is not added again.
    case deleted
  }

  /// Another one once the account's mailboxes changed, which replaces what every window shows.
  var page: CalendarPage
  /// The device can move to another zone while the person enters hours of this one.
  let clock: Calendar
  var title = ""
  var allDay = false {
    didSet {
      guard allDay != oldValue else { return }
      // An event until midnight does not take up the day that begins then.
      if allDay { untilMidnight = end > start && end == clock.startOfDay(for: end) }
      if untilMidnight {
        // A day can begin at 1:00, so the hour does not lead back to midnight.
        let day = clock.date(byAdding: .day, value: allDay ? -1 : 1, to: end) ?? end
        end = clock.startOfDay(for: day)
      }
    }
  }
  /// Whether the hours of an all-day event end at the midnight after its last day.
  private var untilMidnight = false
  /// Moves the end along, so that the event keeps its length.
  var start: Date {
    didSet {
      let days = day(start).days(since: day(oldValue))
      end =
        allDay
        ? clock.date(byAdding: .day, value: days, to: end) ?? start
        : end + start.timeIntervalSince(oldValue)
    }
  }
  var end: Date
  var calendar: PersonalCalendar.ID? {
    didSet {
      // What went wrong is about the other calendar.
      guard calendar != oldValue else { return }
      failure = nil
      refusal = nil
      chosen = calendars.first { $0.id == calendar }
      chosenTitle = chosen.map(title)
    }
  }
  /// The calendar as it was chosen: its account can be disconnected while the form is open.
  private var chosen: PersonalCalendar?
  /// What told it apart from its account's other calendars then.
  private var chosenTitle: String?
  private(set) var isSaving = false
  private(set) var failure: Failure?
  /// Why the last sign-in did not give the permission.
  private(set) var refusal: String?
  /// Whether the provider can have the event already. Nothing else can be entered then.
  private(set) var isUnconfirmed = false
  // Google takes lowercase hexadecimal digits.
  private let event = UUID().uuidString.lowercased().replacing("-", with: "")

  init(_ page: CalendarPage, now: Date, clock: Calendar? = nil) {
    self.page = page
    let clock = clock ?? page.calendar
    self.clock = clock
    let day = page.day.interval(in: clock.timeZone)?.start ?? now
    let first =
      (page.day == page.today
        ? clock.dateInterval(of: .hour, for: now)?.end
        : clock.date(bySettingHour: 9, minute: 0, second: 0, of: day)) ?? day
    start = first
    end = first + 3_600
    // Google's ID for an account's own calendar is its address.
    let calendars = page.writable
    chosen = calendars.first { $0.id.calendar == $0.account } ?? calendars.first
    calendar = chosen?.id
    chosenTitle = chosen.map(title)
  }

  /// The calendars to choose from. The chosen one stays when it takes no more events.
  var calendars: [PersonalCalendar] {
    let calendars = page.sources.flatMap(\.calendars).filter { calendar in
      calendar.id == self.calendar || page.writable.contains { $0.id == calendar.id }
    }
    guard let chosen, !calendars.contains(where: { $0.id == chosen.id }) else { return calendars }
    return calendars + [chosen]
  }

  /// A calendar's name, with its ID where another one of the account has the same name. For a
  /// calendar that somebody shares, that is often their address.
  func title(of calendar: PersonalCalendar) -> String {
    if let chosenTitle, calendar.id == chosen?.id,
      !page.sources.contains(where: { $0.id == calendar.id.connection })
    {
      return chosenTitle
    }
    let isNamesake = page.sources.flatMap(\.calendars).contains {
      $0.name == calendar.name && $0.id != calendar.id && $0.id.connection == calendar.id.connection
    }
    return isNamesake
      ? page.catalog.text(
        "calendar.eventCalendar",
        values: ["calendar": calendar.name, "address": calendar.id.calendar])
      : calendar.name
  }

  /// A calendar's title with its account, unless the form shows no other account. No two
  /// calendars have the same.
  func label(of calendar: PersonalCalendar) -> String {
    let title = title(of: calendar), isNamesake = title != calendar.name
    // The chosen calendar's account can be disconnected already.
    let accounts = Set(page.sources.map(\.id) + [chosen?.id.connection].compactMap(\.self))
    let isOnlyAccount = accounts == [calendar.id.connection]
    // The ID of an account's own calendar is its address already.
    if isNamesake, isOnlyAccount || calendar.id.calendar == calendar.account { return title }
    return isOnlyAccount
      ? page.catalog.text("calendar.newEvent.calendarName", values: ["calendar": title])
      : page.catalog.text(
        "calendar.eventCalendar", values: ["calendar": title, "address": calendar.account])
  }

  var isLocked: Bool { isSaving || isUnconfirmed }

  private var source: CalendarSnapshot.Source? {
    page.sources.first { $0.id == calendar?.connection }
  }

  /// Whether the chosen calendar's account needs its permission again, whatever found that out. It
  /// does not bring back a calendar that is not selected any more.
  var needsSignIn: Bool { isReachable && source?.connection.needsSignIn == true }

  private var takesEvents: Bool { failure != .refused && isWritable }
  private var isWritable: Bool { page.writable.contains { $0.id == calendar } }

  /// Whether an unconfirmed event can still be looked for.
  private var isReachable: Bool {
    failure != .deleted && calendar.map(page.isSelected) == true
  }

  var isValid: Bool {
    // An event that can be there already is looked for first, also in a calendar that takes no more.
    guard isUnconfirmed ? isReachable : takesEvents else { return false }
    return allDay ? day(start) <= day(end) : start < end
  }

  #if os(macOS)
    private static let offline = "calendar.newEvent.offline_mac"
  #else
    private static var offline: String {
      UIDevice.current.userInterfaceIdiom == .phone
        ? "calendar.newEvent.offline_iphone" : "calendar.newEvent.offline_ipad"
    }
  #endif

  /// Why the event is not added, and what helps.
  var message: String? {
    if needsSignIn {
      let message = refusal ?? page.catalog.text("calendar.newEvent.signIn")
      guard isUnconfirmed else { return message }
      return page.catalog.text(
        "calendar.newEvent.unconfirmedSignIn", values: ["signIn": message])
    }
    let key: String? =
      switch failure {
      case .deleted: "calendar.newEvent.deleted"
      case .unconfirmed where !isReachable: "calendar.newEvent.unreachable"
      case .unconfirmed: "calendar.newEvent.unconfirmed"
      case _ where !takesEvents && !isSaving: "calendar.newEvent.refused"
      case .offline: Self.offline
      case .unsaved: "calendar.newEvent.unsaved"
      case .refused: "calendar.newEvent.refused"
      case nil: nil
      }
    return key.map { page.catalog.text($0) }
  }

  /// Which zone the times are in, and which calendars cannot be chosen.
  var note: String {
    let catalog = page.catalog
    // Here no heading names their account, as in the menu.
    let readOnly = page.readOnly.map { calendar in
      let title = title(of: calendar)
      let isNamesake = (page.sources.flatMap(\.calendars) + [chosen].compactMap(\.self)).contains {
        $0.id.connection != calendar.id.connection
          && [$0.name, self.title(of: $0), label(of: $0)].contains(title)
      }
      return isNamesake ? label(of: calendar) : title
    }
    let note =
      allDay
      ? catalog.text("calendar.newEvent.allDayNote")
      : catalog.text(
        "calendar.newEvent.timedNote",
        values: ["zone": catalog.zoneTitle(clock.timeZone, from: start, to: end)])
    if readOnly.isEmpty { return note }
    return catalog.text(
      readOnly.count == 1 ? "calendar.newEvent.readOnlyOne" : "calendar.newEvent.readOnlyMany",
      values: [
        "note": note, "calendars": readOnly.formatted(.list(type: .and).locale(catalog.locale)),
      ])
  }

  private func day(_ date: Date) -> CalendarDate { CalendarDate(date, in: clock.timeZone) }

  private var time: CalendarEvent.Time {
    guard allDay else { return .timed(start: start, end: end) }
    return .allDay(start: day(start), end: day(end).next)
  }

  /// Adds the event once, however often it is asked. Closes the form and returns true when the
  /// provider has it.
  @discardableResult func add() async -> Bool {
    guard !isSaving, isValid, let calendar else { return false }
    isSaving = true
    failure = nil
    refusal = nil
    defer { isSaving = false }
    do {
      let added = try await page.calendars.add(
        NewCalendarEvent(
          id: .init(calendar: calendar, event: event),
          title: title.trimmingCharacters(in: .whitespacesAndNewlines), time: time,
          zone: clock.timeZone),
        confirming: isUnconfirmed)
      // Another device can have moved it, and this one can show its times in another zone by now.
      page.day =
        switch added.time {
        case .allDay(let start, _): start
        case .timed(let start, _): CalendarDate(start, in: page.calendar.timeZone)
        }
      if page.newEvent === self { page.newEvent = nil }
      return true
    } catch CalendarFailure.unconfirmed {
      isUnconfirmed = true
      failure = .unconfirmed
    } catch CalendarFailure.deleted {
      isUnconfirmed = true
      failure = .deleted
    } catch CalendarFailure.signInRequired {
      // The account tells that it needs the permission, unless it was given again meanwhile.
      failure = isUnconfirmed ? .unconfirmed : .unsaved
      await page.reload()
    } catch CalendarFailure.refused, CalendarFailure.removed {
      isUnconfirmed = false
      failure = .refused
      await page.reload()
      // The calendar tells it from now on, until a later list says that it takes events again.
      if !isWritable { failure = nil }
    } catch {
      isUnconfirmed = false
      switch error {
      case SessionFailure.offline: failure = .offline
      default: failure = .unsaved
      }
    }
    return false
  }

  /// Asks Google for the permission again. What was entered stays.
  func signIn() async {
    guard !isSaving, let source else { return }
    isSaving = true
    defer { isSaving = false }
    let request = page.renewal(of: source.connection)
    if await request.ask() {
      failure = isUnconfirmed ? .unconfirmed : nil
      // The account's calendars take events again.
      await page.reload()
    }
    refusal = request.message(page.catalog)
  }
}
