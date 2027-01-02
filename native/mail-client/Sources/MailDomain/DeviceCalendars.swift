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
public struct DeviceEvent: Equatable, Sendable {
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
  /// Throws also when the event is not found.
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
