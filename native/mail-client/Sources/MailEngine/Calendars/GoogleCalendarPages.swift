import Foundation
import MailDomain

/// Decodes pages of Google Calendar's `calendarList.list` and `events.list`, and encodes new events.
enum GoogleCalendarPages {
  struct Page<Item> {
    let items: [Item]
    let next: String?
  }

  private struct Calendars: Decodable {
    struct Item: Decodable {
      let id: String
      let summary: String?
      let summaryOverride: String?
      let backgroundColor: String?
      let accessRole: String?
    }
    let items: [Item]?
    let nextPageToken: String?
  }

  private struct Events: Decodable {
    struct Moment: Decodable {
      let date: String?
      let dateTime: String?
    }
    struct Person: Decodable {
      let email: String?
      let displayName: String?
      let organizer: Bool?
      let resource: Bool?
      let responseStatus: String?
      let `self`: Bool?
    }
    struct Item: Decodable {
      let id: String
      let status: String?
      let summary: String?
      let location: String?
      let start: Moment?
      let end: Moment?
      let attendees: [Person]?
    }
    let items: [Item]?
    let nextPageToken: String?
  }

  static func calendars(_ data: Data, connection: CalendarConnection) throws
    -> Page<PersonalCalendar>
  {
    let page = try JSONDecoder().decode(Calendars.self, from: data)
    return Page(
      items: (page.items ?? []).map {
        PersonalCalendar(
          id: .init(connection: connection.id, calendar: $0.id),
          name: $0.summaryOverride ?? $0.summary ?? $0.id, account: connection.address,
          color: $0.backgroundColor,
          isWritable: ["owner", "writer", "writerWithoutPrivateAccess"].contains($0.accessRole))
      }, next: page.nextPageToken)
  }

  static func events(_ data: Data, calendar: PersonalCalendar.ID) throws -> Page<CalendarEvent> {
    let page = try JSONDecoder().decode(Events.self, from: data)
    return Page(
      items: try (page.items ?? []).filter { $0.status != "cancelled" }.map {
        try event($0, calendar)
      }, next: page.nextPageToken)
  }

  /// The event that was asked for, or nil when it was deleted.
  static func event(_ data: Data, id: CalendarEvent.ID) throws -> CalendarEvent? {
    let item = try JSONDecoder().decode(Events.Item.self, from: data)
    guard item.id == id.event else { throw CocoaError(.coderInvalidValue) }
    return item.status == "cancelled" ? nil : try event(item, id.calendar)
  }

  static func body(_ event: NewCalendarEvent) throws -> Data {
    struct Moment: Encodable {
      var date: String?
      var dateTime: String?
      var timeZone: String?
    }
    struct Item: Encodable {
      let id, summary: String
      let start, end: Moment
    }
    let moments: (Moment, Moment)
    switch event.time {
    case .allDay(let start, let end):
      // No time zone: the dates are the same everywhere.
      func moment(_ day: CalendarDate) -> Moment {
        Moment(date: String(format: "%04d-%02d-%02d", day.year, day.month, day.day))
      }
      moments = (moment(start), moment(end))
    case .timed(let start, let end):
      func moment(_ time: Date) -> Moment {
        Moment(
          dateTime: time.formatted(
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: event.zone)),
          timeZone: event.zone.identifier)
      }
      moments = (moment(start), moment(end))
    }
    return try JSONEncoder().encode(
      Item(id: event.id.event, summary: event.title, start: moments.0, end: moments.1))
  }

  private static func event(_ item: Events.Item, _ calendar: PersonalCalendar.ID) throws
    -> CalendarEvent
  {
    let time: CalendarEvent.Time
    if let start = item.start?.date, let end = item.end?.date {
      time = .allDay(start: try date(start), end: try date(end))
    } else if let start = item.start?.dateTime, let end = item.end?.dateTime {
      time = .timed(
        start: try Date(start, strategy: .iso8601), end: try Date(end, strategy: .iso8601))
    } else {
      throw CocoaError(.coderInvalidValue)
    }
    let people = (item.attendees ?? []).filter { $0.resource != true }
    let organizers = people.filter { $0.organizer == true }
    return CalendarEvent(
      id: .init(calendar: calendar, event: item.id), title: item.summary,
      location: item.location, time: time,
      attendees: (organizers + people.filter { $0.organizer != true }).compactMap {
        $0.displayName ?? $0.email
      },
      organized: organizers.first.map { $0.displayName ?? $0.email } ?? nil != nil,
      declined: people.contains { $0.`self` == true && $0.responseStatus == "declined" })
  }

  private static func date(_ value: String) throws -> CalendarDate {
    let parts = value.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { throw CocoaError(.coderInvalidValue) }
    return CalendarDate(year: parts[0], month: parts[1], day: parts[2])
  }
}
