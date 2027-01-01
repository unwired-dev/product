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
    DeviceCalendar(id: "work", title: "Work", account: .init(id: "icloud", name: "iCloud")),
    DeviceCalendar(id: "home", title: "Home", account: .init(id: "icloud", name: "iCloud")),
    DeviceCalendar(id: "shared", title: "Work", account: .init(id: "northwind", name: "Northwind")),
  ]

  private var state: State
  private var permission: DeviceCalendarAccess
  private var writable = calendars
  public private(set) var events: [DeviceEvent.ID: (event: DeviceEvent, calendar: String)] = [:]
  private var count = 0
  private var keepsSkipped = false
  private var destination: DeviceCalendar.ID?
  private var lost: Set<DeviceEvent.ID> = []
  private var lookups: [Lookup] = []
  private var names: [DeviceEvent.ID: Lookup] = [:]
  private var moved: [DeviceEvent.ID: DeviceEvent.ID] = [:]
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
      events[.init(local: "copy", calendar: "work", account: "", shared: nil)] = (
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
    (writable, "work")
  }

  /// Every calendar became read-only, or takes events again.
  public func setWritable(_ writable: Bool) { self.writable = writable ? Self.calendars : [] }

  public func add<Record: Sendable>(
    _ event: DeviceEvent, to calendar: DeviceCalendar.ID,
    record: @Sendable (DeviceEvent.ID) async throws -> Record,
    confirm: @Sendable (DeviceEventSearch) throws -> Void
  ) async throws -> (event: DeviceEvent.ID, record: Record) {
    try requireWritable(calendar)
    count += 1
    let id = DeviceEvent.ID(
      local: "event-\(count)", calendar: calendar, account: "", shared: nil)
    let record = try await record(id)
    try requireWritable(calendar)
    try confirm(find)
    guard state != .unsaved else {
      state = .allowed
      throw DeviceCalendarFailure.notSaved
    }
    let whole = DeviceEvent(
      title: event.title, location: event.location, start: event.start, end: event.end,
      timeZone: event.timeZone, lastStart: event.lastStart)
    events[id] = (keepsSkipped ? whole : event, calendar)
    changed()
    if let destination {
      self.destination = nil
      _ = move(id, to: destination)
    }
    return (id, record)
  }

  /// A series keeps the meetings that it was to leave out, as when its calendar became read-only.
  public func keepSkipped() { keepsSkipped = true }

  private func requireWritable(_ calendar: DeviceCalendar.ID) throws(DeviceCalendarFailure) {
    guard permission == .on else { throw .accessOff }
    guard state != .readOnly, writable.contains(where: { $0.id == calendar }) else {
      throw .calendarUnavailable
    }
  }

  public func remove(_ event: DeviceEvent.ID) throws(DeviceCalendarFailure) {
    guard !lost.contains(event), events[event] != nil else { throw .unknownPlace }
    events[event] = nil
    changed()
  }

  /// The calendar account brings an event back.
  public func restore(_ event: DeviceEvent.ID, as saved: (event: DeviceEvent, calendar: String)) {
    events[event] = saved
    changed()
  }

  /// The person moved the event to a calendar of another account. Its old name finds it only while
  /// that account is turned on.
  public func move(_ event: DeviceEvent.ID, to calendar: DeviceCalendar.ID) -> DeviceEvent.ID {
    let id = DeviceEvent.ID(
      local: event.local + "-moved", calendar: calendar, account: "", shared: nil)
    events[id] = events.removeValue(forKey: event).map { ($0.event, calendar) }
    moved[event] = id
    changed()
    return id
  }

  /// The person moves the next event as soon as it is added.
  public func moveNext(to calendar: DeviceCalendar.ID) { destination = calendar }

  /// Nothing tells where the event is now, such as while its calendar account is turned off.
  public func lose(_ event: DeviceEvent.ID) { lost.insert(event) }

  /// The calendar account is turned on again.
  public func find(_ event: DeviceEvent.ID) { lost.remove(event) }

  public enum Lookup: Sendable { case found, absent, unknown }

  /// What the next lookups tell while a calendar account is synchronized.
  public func answer(_ lookups: [Lookup]) { self.lookups = lookups }
  /// What this name of an event tells meanwhile. An older one can tell more.
  public func answer(_ lookup: Lookup, to name: DeviceEvent.ID) { names[name] = lookup }

  public func find(_ event: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure)
    -> DeviceEvent.Found?
  {
    switch names[event] ?? (lookups.isEmpty ? .found : lookups.removeFirst()) {
    case .found: break
    case .absent: return nil
    case .unknown: throw .unknownPlace
    }
    if lost.contains(event) { throw .unknownPlace }
    let id = moved[event] ?? event
    guard !lost.contains(id), let saved = events[id],
      let calendar = Self.calendars.first(where: { $0.id == saved.calendar })
    else { return nil }
    return .init(
      event: id, calendar: calendar, has: meeting.map { Self.has($0, in: saved.event) } ?? true)
  }

  private static func has(_ meeting: Double, in series: DeviceEvent) -> Bool {
    guard let last = series.lastStart, meeting >= series.start.at, meeting <= last,
      !series.skipped.contains(meeting)
    else { return false }
    var days = Calendar(identifier: .gregorian)
    days.timeZone = series.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
    let weeks = Int(((meeting - series.start.at) / 604_800_000).rounded())
    let start = Date(timeIntervalSince1970: series.start.at / 1000)
    return days.date(byAdding: .weekOfYear, value: weeks, to: start)
      == Date(timeIntervalSince1970: meeting / 1000)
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
      #"[{"uid":"roadmap@northwind.example","organizer":"lena.fischer@northwind.example","sequence":0,"message":["copy"],"event":{"local":"copy","calendar":"work","account":""}}]"#
    )
  ])

  public func invitationEvents(beside mailbox: MailboxScope) -> [String: StoredInvitationEvents] {
    documents.mapValues { (nil, [], $0.revision, $0.document) }
  }

  /// Refuses one write after this many more, as for a mailbox that was just removed.
  public func refuse(after writes: Int) { left = writes }

  public func saveInvitationEvents(
    _ document: String, of mailbox: String, files: UUID?, beside scope: MailboxScope,
    expected: Int
  ) throws -> Int {
    let refused = left == 0
    left = left.flatMap { $0 == 0 ? nil : $0 - 1 }
    guard !refused, documents[mailbox]?.revision ?? 0 == expected else {
      throw MailboxFailure.conflict
    }
    documents[mailbox] = (expected + 1, document)
    return expected + 1
  }
}
