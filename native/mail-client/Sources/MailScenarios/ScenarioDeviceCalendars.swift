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
  /// The meetings of a series that were changed alone, by the start they had at first.
  public private(set) var meetings: [DeviceEvent.ID: [Double: DeviceEvent]] = [:]
  /// How often a change was saved.
  public private(set) var saves = 0
  private var gone: Set<DeviceCalendar.ID> = []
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

  /// After an `update` the sample invitation is in the Work calendar.
  public init(_ state: State, after update: InvitationUpdateSample? = nil) {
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
    guard let update else { return }
    events[InvitationUpdateSample.event] = update.calendar.map { ($0, "work") }
    switch update {
    case .accessOff: permission = .off
    case .unsaved, .unsavedCancellation: writable = []
    case .calendarGone:
      gone = ["work"]
      writable.removeAll { $0.id == "work" }
    default: break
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
    events[id] = (keepsSkipped ? event.leavingOut([]) : event, calendar)
    changed()
    if let destination {
      self.destination = nil
      _ = move(id, to: destination)
    }
    return (id, record)
  }

  /// A series keeps the meetings that it was to leave out, as when its calendar became read-only.
  public func keepSkipped() { keepsSkipped = true }

  /// The calendar does not save the next change.
  public func refuseNext() { state = .unsaved }

  private func requireWritable(_ calendar: DeviceCalendar.ID) throws(DeviceCalendarFailure) {
    guard permission == .on else { throw .accessOff }
    guard state != .readOnly, writable.contains(where: { $0.id == calendar }) else {
      throw .calendarUnavailable
    }
  }

  public func has(_ calendar: DeviceCalendar.ID) -> Bool {
    !gone.contains(calendar) && Self.calendars.contains { $0.id == calendar }
  }

  /// The person deleted a calendar with its events.
  public func delete(_ calendar: DeviceCalendar.ID) {
    gone.insert(calendar)
    writable.removeAll { $0.id == calendar }
    events = events.filter { $0.value.calendar != calendar }
    changed()
  }

  /// The person deleted one meeting of a series. As in EventKit, a series without its last meeting
  /// gets shorter.
  public func delete(_ meeting: Double, of event: DeviceEvent.ID) {
    guard let (series, calendar) = events[event] else { return }
    let skipped = series.skipped.union([meeting])
    events[event] = (
      DeviceEvent(
        title: series.title, location: series.location, start: series.start, end: series.end,
        timeZone: series.timeZone,
        lastStart: series.starts?.last { !skipped.contains($0) } ?? series.lastStart,
        skipped: skipped), calendar
    )
    changed()
  }

  /// The person edited the event.
  public func edit(_ event: DeviceEvent.ID, to edited: DeviceEvent) {
    guard let calendar = events[event]?.calendar else { return }
    events[event] = (edited, calendar)
    changed()
  }

  private func changeable(_ event: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure)
    -> (id: DeviceEvent.ID, event: DeviceEvent, calendar: String)?
  {
    guard permission == .on else { throw .accessOff }
    guard let found = try find(event, meeting: meeting), found.has,
      let (saved, calendar) = events[found.event]
    else { return nil }
    guard writable.contains(where: { $0.id == calendar }) else { throw .calendarUnavailable }
    guard state != .unsaved else {
      state = .allowed
      throw .notSaved
    }
    saves += 1
    return (found.event, saved, calendar)
  }

  public func update(
    _ event: DeviceEvent.ID, meeting: Double?, from old: DeviceEvent?, tried: [DeviceEvent],
    to new: DeviceEvent
  ) throws(DeviceCalendarFailure) -> DeviceEvent.Found? {
    guard let (id, saved, calendar) = try changeable(event, meeting: meeting) else { return nil }
    let now = meeting.map { meetings[id]?[$0] ?? old ?? new } ?? saved
    // As in `AppleDeviceCalendars`, what was tried counts only where the event has it.
    let moves = old?.sameTime(as: new) != true || tried.contains { $0.sameTime(as: now) }
    let title =
      old.map { $0.title != new.title } == true || tried.contains { $0.title == now.title }
    let location =
      old.map { $0.location != new.location } == true
      || tried.contains { $0.location == now.location }
    let series = (tried + [new]).last { $0.sameTime(as: saved) } ?? old ?? saved
    let time = moves ? new : now
    let merged = DeviceEvent(
      title: title ? new.title : now.title,
      location: location ? new.location : now.location,
      start: time.start, end: time.end, timeZone: time.timeZone, lastStart: time.lastStart,
      skipped: moves
        ? new.skipped.union(saved.skipped.compactMap { new.start(of: $0, in: series) })
        : now.skipped.union(new.skipped))
    if let meeting {
      meetings[id, default: [:]][meeting] = merged
    } else {
      events[id] = (merged, calendar)
      if !saved.sameHours(as: new) { meetings[id] = nil }
    }
    changed()
    return try find(id, meeting: nil)
  }

  public func lost(
    _ event: DeviceEvent.ID, from old: DeviceEvent?, tried: [DeviceEvent], to new: DeviceEvent
  ) -> Set<Double> {
    guard let saved = events[moved[event] ?? event]?.event else { return [] }
    let series = tried.last { $0.sameTime(as: saved) } ?? old ?? saved
    return Set(
      saved.skipped.filter { new.start(of: $0, in: series) == nil }
        .compactMap { (old ?? new).start(after: $0, in: series) })
  }

  public func cancel(_ event: DeviceEvent.ID, meeting: Double?) throws(DeviceCalendarFailure)
    -> Bool
  {
    guard let (id, saved, calendar) = try changeable(event, meeting: meeting) else { return false }
    events[id] = meeting.map { (saved.leavingOut(saved.skipped.union([$0])), calendar) }
    changed()
    return true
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
    !series.skipped.contains(meeting) && series.starts?.contains(meeting) == true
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

  /// What adding the sample invitation recorded before the update.
  public init(_ update: InvitationUpdateSample) throws {
    self.init(["copy": (1, try update.record)])
  }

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
