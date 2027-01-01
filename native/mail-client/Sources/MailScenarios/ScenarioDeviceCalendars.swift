import Foundation
import MailDomain

/// The calendars of a synthetic device, without its Calendar app or its permission alert.
public actor ScenarioDeviceCalendars: DeviceCalendarOperations {
  public enum State: String, Sendable {
    /// `undecided` allows access when asked, and `refused` does not. `readOnly` loses the chosen
    /// calendar before it adds, and `unsaved` fails the first time. `copied` has the sample
    /// invitation's event already, with the record in `ScenarioInvitationEvents.copied`.
    case allowed, undecided, refused, readOnly, unsaved, copied
  }

  public static let calendars = [
    DeviceCalendar(id: "work", title: "Work", account: "iCloud"),
    DeviceCalendar(id: "home", title: "Home", account: "iCloud"),
    DeviceCalendar(id: "shared", title: "Work", account: "Northwind"),
  ]

  private var state: State
  private var permission: DeviceCalendarAccess
  public private(set) var events: [DeviceEvent.ID: (event: DeviceEvent, calendar: String)] = [:]
  private var count = 0
  private var copied = false
  private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

  /// The state comes from the launch argument `-DeviceCalendarFixture`.
  public init() {
    self.init(
      UserDefaults.standard.string(forKey: "DeviceCalendarFixture").flatMap(State.init)
        ?? .allowed)
  }

  public init(_ state: State) {
    self.state = state
    permission =
      switch state {
      case .undecided, .refused: .undecided
      default: .on
      }
    if state == .copied {
      let time = MeetingTime(.distantPast, allDay: false)
      events[.init(local: "copy", calendar: "work", shared: nil)] = (
        DeviceEvent(title: "", location: nil, start: time, end: nil, timeZone: nil), "work"
      )
    }
  }

  public func access() -> DeviceCalendarAccess { permission }

  public func requestAccess() -> DeviceCalendarAccess {
    if permission == .undecided { permission = state == .refused ? .off : .on }
    return permission
  }

  /// What the person chose in Settings.
  public func set(_ access: DeviceCalendarAccess) {
    permission = access
    changed()
  }

  public func calendars() -> (all: [DeviceCalendar], preferred: DeviceCalendar.ID?) {
    (Self.calendars, "work")
  }

  public func add<Record: Sendable>(
    _ event: DeviceEvent, to calendar: DeviceCalendar.ID,
    record: @Sendable (DeviceEvent.ID) async throws -> Record
  ) async throws -> (event: DeviceEvent.ID, record: Record) {
    guard permission == .on else { throw DeviceCalendarFailure.accessOff }
    guard state != .readOnly, Self.calendars.contains(where: { $0.id == calendar }) else {
      throw DeviceCalendarFailure.calendarUnavailable
    }
    count += 1
    let id = DeviceEvent.ID(local: "event-\(count)", calendar: calendar, shared: nil)
    let record = try await record(id)
    guard state != .unsaved else {
      state = .allowed
      throw DeviceCalendarFailure.notSaved
    }
    events[id] = (event, calendar)
    changed()
    return (id, record)
  }

  public func remove(_ event: DeviceEvent.ID) {
    events[event] = nil
    changed()
  }

  /// Other calendars now have a copy of each event, and the one that was added is not known.
  public func copyEvents() { copied = true }

  public func calendar(of event: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure)
    -> DeviceCalendar?
  {
    if copied { throw .severalCopies }
    guard let saved = events[event] else { return nil }
    if let meeting {
      guard let last = saved.event.lastStart, meeting <= last,
        !saved.event.skipped.contains(meeting)
      else { return nil }
    }
    return Self.calendars.first { $0.id == saved.calendar }
  }

  public func link(to event: DeviceEvent.ID, meeting: Double?) -> URL? { nil }

  public func changes() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    let id = UUID()
    listeners[id] = continuation
    continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
    return stream
  }

  private func forget(_ listener: UUID) { listeners[listener] = nil }

  private func changed() { for listener in listeners.values { listener.yield() } }
}

/// What a synthetic device records of the events it added, until the process ends.
public actor ScenarioInvitationEvents: InvitationEventStore {
  private var documents: [String: StoredPreferences]
  private var left: Int?

  public init(_ documents: [String: StoredPreferences] = [:]) { self.documents = documents }

  /// The sample invitation, added from another copy of it.
  public static let copied = ScenarioInvitationEvents([
    "copy": (
      1,
      #"[{"uid":"roadmap@northwind.example","organizer":"lena.fischer@northwind.example","sequence":0,"message":["copy"],"event":{"local":"copy","calendar":"work"}}]"#
    )
  ])

  public func invitationEvents(beside mailbox: MailboxScope) -> [String: StoredPreferences] {
    documents
  }

  /// Refuses one write after this many more, as for a mailbox that was just removed.
  public func refuse(after writes: Int) { left = writes }

  public func saveInvitationEvents(_ document: String, in scope: MailboxScope, expected: Int)
    throws -> Int
  {
    let mailbox = scope.connection.id.rawValue
    let refused = left == 0
    left = left.flatMap { $0 == 0 ? nil : $0 - 1 }
    guard !refused, documents[mailbox]?.revision ?? 0 == expected else {
      throw MailboxFailure.conflict
    }
    documents[mailbox] = (expected + 1, document)
    return expected + 1
  }
}
