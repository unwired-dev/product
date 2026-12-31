import Foundation
import MailDomain
import Testing

@Suite struct PersonalCalendarTests {
  private let prague = TimeZone(identifier: "Europe/Prague")!
  private let calendar = PersonalCalendar.ID(connection: "gmail", calendar: "primary")

  private func event(_ id: String, _ time: CalendarEvent.Time) -> CalendarEvent {
    CalendarEvent(
      id: .init(calendar: calendar, event: id), title: id, location: nil, time: time)
  }

  private func timed(_ id: String, _ start: String, _ end: String) throws -> CalendarEvent {
    event(
      id,
      .timed(start: try Date(start, strategy: .iso8601), end: try Date(end, strategy: .iso8601)))
  }

  @Test func daysFollowTheClockChange() throws {
    let spring = CalendarDate(year: 2026, month: 3, day: 29)
    let autumn = CalendarDate(year: 2026, month: 10, day: 25)
    #expect(spring.interval(in: prague)?.duration == 82_800.0)
    #expect(autumn.interval(in: prague)?.duration == 90_000.0)
    // 23:30 in Prague on the 25-hour day, which a fixed 24-hour day would drop.
    let late = try timed("late", "2026-10-25T22:30:00Z", "2026-10-25T22:45:00Z")
    #expect(late.occurs(on: autumn, in: prague))
    #expect(!late.occurs(on: CalendarDate(year: 2026, month: 10, day: 26), in: prague))
  }

  @Test func allDayEventsKeepTheirDatesInEveryTimeZone() {
    let trip = event(
      "trip",
      .allDay(
        start: CalendarDate(year: 2026, month: 11, day: 7),
        end: CalendarDate(year: 2026, month: 11, day: 9)))
    for zone in ["Pacific/Kiritimati", "Pacific/Pago_Pago", "Europe/Prague"] {
      let zone = TimeZone(identifier: zone)!
      let days = (6...9).filter {
        trip.occurs(on: CalendarDate(year: 2026, month: 11, day: $0), in: zone)
      }
      #expect(days == [7, 8])
    }
  }

  @Test func aDayListsAllDayThenTimedEventsAndLeavesOutTheNeighbours() throws {
    let day = CalendarDate(year: 2026, month: 11, day: 4)
    let events = [
      try timed("review", "2026-11-04T13:00:00Z", "2026-11-04T14:00:00Z"),
      try timed("overnight", "2026-11-03T22:00:00Z", "2026-11-04T01:00:00Z"),
      try timed("ends at midnight", "2026-11-03T21:00:00Z", "2026-11-03T23:00:00Z"),
      try timed("starts at midnight", "2026-11-04T23:00:00Z", "2026-11-05T00:00:00Z"),
      event("birthday", .allDay(start: day, end: CalendarDate(year: 2026, month: 11, day: 5))),
    ]
    #expect(
      events.events(on: day, in: prague).map(\.id.event) == ["birthday", "overnight", "review"])
  }
}
