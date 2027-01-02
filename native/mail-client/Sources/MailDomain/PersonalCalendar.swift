public import Foundation

/// A calendar listed by a mailbox's separate calendar grant.
public struct PersonalCalendar: Identifiable, Hashable, Codable, Sendable {
  public struct ID: Hashable, Codable, Sendable {
    public let connection: String
    public let calendar: String

    public init(connection: String, calendar: String) {
      self.connection = connection
      self.calendar = calendar
    }
  }

  public let id: ID
  public let name: String
  /// The account that lists the calendar, shown as its provenance.
  public let account: String
  /// The provider's `#rrggbb` color.
  public let color: String?
  /// Nil in a list that was saved before the apps added events.
  private let writable: Bool?
  /// Whether the account may add events to it.
  public var isWritable: Bool { writable == true }

  public init(id: ID, name: String, account: String, color: String?, isWritable: Bool = false) {
    self.id = id
    self.name = name
    self.account = account
    self.color = color
    writable = isWritable
  }

  /// The same calendar once it takes no events.
  public var readOnly: PersonalCalendar {
    PersonalCalendar(id: id, name: name, account: account, color: color)
  }
}

/// A date without a time or a time zone, as providers give all-day events.
public struct CalendarDate: Hashable, Codable, Sendable, Comparable {
  public let year: Int
  public let month: Int
  public let day: Int

  public init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  public init(_ date: Date, in zone: TimeZone) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(year: parts.year!, month: parts.month!, day: parts.day!)
  }

  /// The instants the date covers in a time zone: 23 or 25 hours when clocks change.
  public func interval(in zone: TimeZone) -> DateInterval? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: year, month: month, day: day))
      .flatMap { calendar.dateInterval(of: .day, for: $0) }
  }

  /// How many days later it is. Where clocks change at midnight, hours cannot tell.
  public func days(since other: Self) -> Int {
    guard let start = other.interval(in: .gmt), let end = interval(in: .gmt) else { return 0 }
    return Int(end.start.timeIntervalSince(start.start) / 86_400)
  }

  /// The next date, also where a zone skipped it.
  public var next: Self { interval(in: .gmt).map { Self($0.end, in: .gmt) } ?? self }

  public static func < (left: Self, right: Self) -> Bool {
    (left.year, left.month, left.day) < (right.year, right.month, right.day)
  }
}

public struct CalendarEvent: Identifiable, Hashable, Codable, Sendable {
  public struct ID: Hashable, Codable, Sendable {
    public let calendar: PersonalCalendar.ID
    public let event: String

    public init(calendar: PersonalCalendar.ID, event: String) {
      self.calendar = calendar
      self.event = event
    }
  }

  public enum Time: Hashable, Codable, Sendable {
    case timed(start: Date, end: Date)
    /// `end` is the first date after the event.
    case allDay(start: CalendarDate, end: CalendarDate)
  }

  public let id: ID
  public let title: String?
  public let location: String?
  public let time: Time
  /// The names or addresses of the people invited, the organizer first.
  public let attendees: [String]
  /// Whether the first attendee organizes the event.
  public let organized: Bool
  /// Whether the account's own answer is no.
  public let declined: Bool

  public init(
    id: ID, title: String?, location: String?, time: Time, attendees: [String] = [],
    organized: Bool = false, declined: Bool = false
  ) {
    self.id = id
    self.title = title
    self.location = location
    self.time = time
    self.attendees = attendees
    self.organized = organized
    self.declined = declined
  }

  /// Whether the event takes up any of a date as seen in a time zone. All-day events keep
  /// their own dates in every time zone.
  public func occurs(on date: CalendarDate, in zone: TimeZone) -> Bool {
    switch time {
    case .allDay(let start, let end):
      return start <= date && (date < end || date == start)
    case .timed(let start, let end):
      guard let day = date.interval(in: zone) else { return false }
      return start < day.end && (end > day.start || start >= day.start)
    }
  }
}

extension Sequence where Element == CalendarEvent {
  /// A date's events: all-day events first, then timed events by start.
  public func events(on date: CalendarDate, in zone: TimeZone) -> [CalendarEvent] {
    func start(_ event: CalendarEvent) -> Date {
      if case .timed(let start, _) = event.time { start } else { .distantPast }
    }
    return filter { $0.occurs(on: date, in: zone) }.sorted {
      (start($0), $0.title ?? "", $0.id.event) < (start($1), $1.title ?? "", $1.id.event)
    }
  }
}

/// An event that the person is about to add. Its ID stays the same however often it is sent.
public struct NewCalendarEvent: Sendable {
  public let id: CalendarEvent.ID
  public let title: String
  public let time: CalendarEvent.Time
  /// The zone that the person saw a timed event's hours in.
  public let zone: TimeZone

  public init(id: CalendarEvent.ID, title: String, time: CalendarEvent.Time, zone: TimeZone) {
    self.id = id
    self.title = title
    self.time = time
    self.zone = zone
  }
}

/// A Google account that one Mail Profile may read calendars from and add events to.
public struct CalendarConnection: Identifiable, Hashable, Sendable {
  public let id: String
  public let profile: String
  public let address: String
  /// The calendars whose events are read.
  public let selected: Set<String>
  public let needsSignIn: Bool

  public init(
    id: String, profile: String, address: String, selected: Set<String>, needsSignIn: Bool
  ) {
    self.id = id
    self.profile = profile
    self.address = address
    self.selected = selected
    self.needsSignIn = needsSignIn
  }
}

public enum CalendarFailure: Error {
  case signInRequired, accountChanged, removed
  /// Another writer saved the cache first.
  case conflict
  /// The calendar takes no events from this account. Nothing was added.
  case refused
  /// The provider may have added the event.
  case unconfirmed
  /// The event was added and then deleted or moved to another calendar elsewhere.
  case deleted
}

/// Calendar access, separate from every mailbox's permission. Provider answers are the
/// Google Calendar API's own JSON pages.
public protocol CalendarOperations: Sendable {
  /// Every Mail Profile's connections.
  func connections() async throws -> [CalendarConnection]
  /// Asks for permission and returns the connection's ID.
  func connect(profile: String, renewing: String?, suggesting address: String?) async throws
    -> String
  func disconnect(_ connection: String) async throws
  func select(_ calendars: Set<String>, connection: String) async throws
  func calendars(_ connection: String, page: String?) async throws -> Data
  func events(_ calendar: PersonalCalendar.ID, in span: DateInterval, page: String?) async throws
    -> Data
  /// Adds an event, given as the provider's own JSON, and returns it as saved. After an unconfirmed
  /// answer `confirming` first looks whether it is there.
  func add(_ body: Data, as event: CalendarEvent.ID, confirming: Bool) async throws -> Data
  func cache() async throws -> StoredPreferences
  func saveCache(_ document: String, expected: Int) async throws -> Int
}
