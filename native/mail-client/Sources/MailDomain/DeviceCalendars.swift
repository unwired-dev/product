import Foundation

/// A calendar of this device, from any account the person added to it.
public struct DeviceCalendar: Identifiable, Hashable, Sendable {
  /// Two accounts can have the same name, and each a calendar with the same title.
  public struct Account: Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
      self.id = id
      self.name = name
    }
  }

  public let id: String
  public let title: String
  public let account: Account

  public init(id: String, title: String, account: Account) {
    self.id = id
    self.title = title
    self.account = account
  }
}

/// A meeting to save in a calendar of this device.
public struct DeviceEvent: Codable, Equatable, Sendable {
  public let title: String
  public let location: String?
  public let start: MeetingTime
  public let end: MeetingTime?
  /// Nil when the meeting was written in UTC or has no time.
  public let timeZone: String?
  /// When the last meeting of a weekly series starts, in milliseconds since 1970.
  public let lastStart: Double?
  /// The starts of the meetings in the series that the calendar already has on their own.
  public let skipped: Set<Double>

  public init(
    title: String, location: String?, start: MeetingTime, end: MeetingTime?, timeZone: String?,
    lastStart: Double? = nil, skipped: Set<Double> = []
  ) {
    self.title = title
    self.location = location
    self.start = start
    self.end = end
    self.timeZone = timeZone
    self.lastStart = lastStart
    self.skipped = skipped
  }

  /// How the calendar names an event. It has the first name before it is saved. A calendar server
  /// can replace that one. Then `shared` finds it, and `calendar` tells it from its copies in other
  /// calendars. `account` tells an event that is gone from one whose account is turned off.
  public struct ID: Codable, Hashable, Sendable {
    public let local: String
    public let calendar: DeviceCalendar.ID
    public let account: String
    public let shared: String?

    public init(local: String, calendar: DeviceCalendar.ID, account: String, shared: String?) {
      self.local = local
      self.calendar = calendar
      self.account = account
      self.shared = shared
    }
  }
}

extension DeviceEvent {
  /// Where an event is now. The person can have moved it, also to another account.
  public struct Found: Equatable, Sendable {
    public let event: ID
    public let calendar: DeviceCalendar
    /// Whether a series has the meeting that was asked for.
    public let has: Bool

    public init(event: ID, calendar: DeviceCalendar, has: Bool) {
      self.event = event
      self.calendar = calendar
      self.has = has
    }
  }
}

extension DeviceEvent {
  /// When each meeting of a weekly series starts. Nil for a single meeting.
  public var starts: [Double]? {
    guard let lastStart else { return nil }
    let days = days
    let first = Date(timeIntervalSince1970: start.at / 1000)
    return (0..<9999).lazy.compactMap {
      days.date(byAdding: .weekOfYear, value: $0, to: first)
    }.map { ($0.timeIntervalSince1970 * 1000).rounded() }.prefix { $0 <= lastStart }
  }

  /// Which meeting of the series `old` became, when the organizer moved the whole series here. A
  /// series that starts some weeks later has lost its first meetings.
  public func start(of old: Double, in series: DeviceEvent) -> Double? {
    guard series.starts?.contains(old) == true, let now = start(after: old, in: series) else {
      return nil
    }
    return starts?.contains(now) == true ? now : nil
  }

  /// The same for a meeting that one of the series does not have, as if both had no end.
  public func start(after old: Double, in series: DeviceEvent) -> Double? {
    let week = 604_800_000.0
    // A clock change moves a start by an hour.
    let shift = start.at - series.start.at
    let weeks = Int((shift + (shift < 0 ? -3_600_000 : 3_600_000)) / week)
    let index = Int(((old - series.start.at) / week).rounded())
    return days.date(
      byAdding: .weekOfYear, value: index - weeks, to: Date(timeIntervalSince1970: start.at / 1000)
    ).map { ($0.timeIntervalSince1970 * 1000).rounded() }
  }

  private var days: Calendar {
    var days = Calendar(identifier: .gregorian)
    days.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
    return days
  }

  package func leavingOut(_ skipped: Set<Double>) -> DeviceEvent {
    DeviceEvent(
      title: title, location: location, start: start, end: end, timeZone: timeZone,
      lastStart: lastStart, skipped: skipped)
  }

  /// Whether both are at the same times, each meeting of a series included.
  public func sameTime(as other: DeviceEvent) -> Bool {
    sameHours(as: other) && lastStart == other.lastStart
  }

  /// Whether a series only got more or fewer meetings, so that those of both are the same.
  public func sameHours(as other: DeviceEvent) -> Bool {
    start == other.start && end == other.end && timeZone == other.timeZone
      && (lastStart == nil) == (other.lastStart == nil)
  }
}

public enum DeviceCalendarAccess: Sendable { case undecided, off, on }

public enum DeviceCalendarFailure: Error {
  case accessOff
  /// The chosen calendar is gone or takes no events.
  case calendarUnavailable
  case notSaved
  /// Nothing tells where the event is now: its calendar account is turned off, or several calendars
  /// have a copy of it.
  case unknownPlace
}

/// Looks for an event as `DeviceCalendarOperations.find` does.
public typealias DeviceEventSearch =
  (_ event: DeviceEvent.ID, _ meeting: Double?) throws(DeviceCalendarFailure) -> DeviceEvent.Found?

/// The calendars of this device. Only `requestAccess` may ask the person for permission.
public protocol DeviceCalendarOperations: Sendable {
  func access() async -> DeviceCalendarAccess
  func requestAccess() async -> DeviceCalendarAccess
  /// The calendars that take events, and the one that gets new events by default.
  func calendars() async -> (all: [DeviceCalendar], preferred: DeviceCalendar.ID?)
  /// Passes the event's name to `record` before it saves the event, so that an event is known also
  /// when the app ends meanwhile. Recording can take long, so `confirm` then looks at the calendars
  /// in one step with the save. It saves nothing when either throws.
  func add<Record: Sendable>(
    _ event: DeviceEvent, to calendar: DeviceCalendar.ID,
    record: @Sendable (DeviceEvent.ID) async throws -> Record,
    confirm: @Sendable (DeviceEventSearch) throws -> Void
  ) async throws -> (event: DeviceEvent.ID, record: Record)
  /// Gives the event, or one meeting of it, what its organizer changed from `old` to `new`. Without
  /// `old` it gets only the time of `new`. The event can also have one of the versions that were
  /// `tried` in between, or none of them. What the person changed meanwhile stays, and so do the gaps of the meetings
  /// that they deleted from a series. Nil once the event or the meeting is gone.
  func update(
    _ event: DeviceEvent.ID, meeting: Double?, from old: DeviceEvent?, tried: [DeviceEvent],
    to new: DeviceEvent
  ) async throws(DeviceCalendarFailure) -> DeviceEvent.Found?
  /// The meetings that the person deleted from a series and that `new` does not have, by the starts
  /// they have in `old`. Only before the calendar is asked for `new`: it can make a series shorter
  /// when its last meeting is deleted, which then looks the same.
  func lost(
    _ event: DeviceEvent.ID, from old: DeviceEvent?, tried: [DeviceEvent], to new: DeviceEvent
  ) async throws(DeviceCalendarFailure) -> Set<Double>
  /// Removes what its organizer cancelled: the event, or one meeting of it. False if it was gone.
  func cancel(_ event: DeviceEvent.ID, meeting: Double?) async throws(DeviceCalendarFailure) -> Bool
  /// Whether this device still has the calendar, also one that takes no events.
  func has(_ calendar: DeviceCalendar.ID) async -> Bool
  /// Removes an event that was just added. Throws also when the event is not found.
  func remove(_ event: DeviceEvent.ID) async throws(DeviceCalendarFailure)
  /// Nil once the event is gone. `meeting` names one meeting of a series by the start it had at
  /// first, in milliseconds since 1970.
  func find(_ event: DeviceEvent.ID, meeting: Double?) async throws(DeviceCalendarFailure)
    -> DeviceEvent.Found?
  /// Opens the event, or one meeting of it, in the device's calendar app.
  func link(to event: DeviceEvent.ID, meeting: Double?) async -> URL?
  /// Yields when another app, a calendar account or the person changed the calendars.
  func changes() async -> AsyncStream<Void>
}

/// What a mailbox recorded. `files` changes only when the mailbox is removed with its records, and
/// `mail` whenever the mailbox or the Outbox was written, which have its responses.
public typealias StoredInvitationEvents = (
  files: UUID?, mail: [String], revision: Int, document: String?
)

/// Which invitations were added to a calendar of this device, by the mailbox they came to. It never
/// leaves the device. Both throw once the mailbox was removed, connected again or given to another
/// Mail Profile.
public protocol InvitationEventStore: Sendable {
  /// The mailboxes of the Mail Profile that has this one.
  func invitationEvents(beside mailbox: MailboxScope) async throws
    -> [String: StoredInvitationEvents]
  /// Saves what `id` recorded, which is this mailbox or one beside it. Also throws when `id` was
  /// removed since `files` was read.
  func saveInvitationEvents(
    _ document: String, of id: String, files: UUID?, beside mailbox: MailboxScope,
    expected: Int
  ) async throws -> Int
}
