import Foundation
import MailContent
import MailDomain

/// An invitation that the person added to a calendar of this device.
struct InvitationEvent: Codable, Equatable {
  let uid, organizer: String
  let sequence: Int
  /// Which meeting of a series it is.
  let recurrence: Double?
  /// What names the message the person added it from. An IMAP message gets another identifier when
  /// it moves to another folder, but keeps its Message-ID. Empty in what another mailbox recorded.
  var message: [String]
  /// Recorded before the calendar saves the event, so the calendar tells whether it is there.
  var event: DeviceEvent.ID
  /// True once the calendar no longer had the event, because a calendar account that is turned off
  /// cannot tell. The record stays, because an account that was just turned on gets its events back
  /// later.
  var gone: Bool?
  /// The meetings that a series did not have, for the same reason. In order, because a record is
  /// read only when it is written again as it was.
  var missing: [Double]?

  /// Whether both are versions of one meeting or one series. Another organizer can use the same UID.
  func shares(_ invitation: Invitation) -> Bool {
    uid == invitation.uid && organizer.lowercased() == invitation.organizer.lowercased()
  }
}

/// Adds invitations to the calendars of this device when the person asks. It sends nothing, and
/// what it records stays on this device.
public actor InvitationCalendar {
  public enum Place: Equatable, Sendable {
    /// The person refused access to the calendars.
    case accessOff
    case nowhere
    /// `meeting` is the one of a series that the invitation is for. `here` tells an event added
    /// from this message from one added from another copy.
    case added(to: DeviceCalendar, event: DeviceEvent.ID, meeting: Double?, here: Bool)
  }

  /// The calendar saved the event, but nothing tells whether it is still there. Its record stays.
  /// Thrown to every card of the meeting until the event is found.
  public struct Unverified: Error {}

  /// The calendars told something else of the earlier events just before another one was saved, such
  /// as while a calendar account is synchronized.
  private struct Changed: Error {}

  private let device: any DeviceCalendarOperations
  private let store: any InvitationEventStore
  private var last: Task<Place, any Error>?
  /// The first names of events that were saved and not found since. Missing one is no proof that the
  /// person deleted it.
  private var unverified: Set<String> = []

  public init(_ device: any DeviceCalendarOperations, store: any InvitationEventStore) {
    self.device = device
    self.store = store
  }

  public func changes() async -> AsyncStream<Void> { await device.changes() }
  public func requestAccess() async -> DeviceCalendarAccess { await device.requestAccess() }
  public func calendars() async -> (all: [DeviceCalendar], preferred: DeviceCalendar.ID?) {
    await device.calendars()
  }

  /// Opens the event in the Calendar app.
  public func link(to event: DeviceEvent.ID, meeting: Double?) async -> URL? {
    await device.link(to: event, meeting: meeting)
  }

  /// Never asks for permission.
  public func place(of reader: MessageReader) async throws -> Place {
    try await inTurn { [self] in
      guard let invitation = reader.invitation, invitation.fitsCalendar,
        let context = reader.context
      else { return .nowhere }
      switch await device.access() {
      case .off: return .accessOff
      case .undecided: return .nowhere
      case .on:
        return try await held(invitation, in: reader, at: context).place ?? .nowhere
      }
    }
  }

  /// Adds the invitation once, also when another window, mailbox or copy has added it since the
  /// person was asked. Adds nothing when `check` throws, which runs just before the event is saved.
  public func add(
    _ reader: MessageReader, titled title: String, to calendar: DeviceCalendar.ID,
    check: @escaping @Sendable () async throws -> Void = {}
  ) async throws -> Place {
    try await inTurn { [self] in
      try await save(reader, titled: title, to: calendar, check: check)
    }
  }

  /// An event is saved and recorded in several steps, so nothing else reads or writes meanwhile.
  private func inTurn(_ work: @escaping @Sendable () async throws -> Place) async throws -> Place {
    let earlier = last
    let next = Task {
      _ = await earlier?.result
      return try await work()
    }
    last = next
    return try await next.value
  }

  private func save(
    _ reader: MessageReader, titled title: String, to calendar: DeviceCalendar.ID,
    check: @Sendable () async throws -> Void
  ) async throws -> Place {
    try await reader.requireCurrent()
    guard let invitation = reader.invitation, invitation.fitsCalendar,
      let context = reader.context
    else { throw DeviceCalendarFailure.notSaved }
    guard await device.access() == .on else { throw DeviceCalendarFailure.accessOff }
    let (place, records, calendars, asked) = try await held(invitation, in: reader, at: context)
    if let place { return place }

    // The meetings of a series that were added on their own.
    let alone = records.values.flatMap(\.records).filter { record in
      record.shares(invitation) && record.gone != true
        && record.recurrence.map { invitation.weeklyStarts?.contains($0) == true } == true
    }
    guard alone.allSatisfy({ calendars[$0.event] != nil }) else {
      throw DeviceCalendarFailure.unknownPlace
    }
    let skipped = Set(alone.compactMap(\.recurrence))
    let mailbox = context.scope.connection.id.rawValue
    let own = records[mailbox] ?? (revision: 0, records: [])
    let names = Self.names(reader, at: context)
    let known = Set(records.values.flatMap(\.records).map(\.event))
    @Sendable func record(
      _ event: DeviceEvent.ID, without missing: [Double] = [], expected: Int
    ) async throws -> Int {
      let record = InvitationEvent(
        uid: invitation.uid, organizer: invitation.organizer, sequence: invitation.sequence,
        recurrence: invitation.recurrence, message: names, event: event,
        missing: missing.isEmpty ? nil : missing)
      return try await write(own.records + [record], of: mailbox, at: context, expected: expected)
    }
    // No calendar has the event, so its record must not say later that one may have it.
    func forget() async {
      let revision = try? await read(context)[mailbox]?.revision
      if let revision, revision != own.revision {
        _ = try? await write(own.records, of: mailbox, at: context, expected: revision)
      }
    }
    var event: DeviceEvent.ID, revision: Int
    do {
      (event, revision) = try await device.add(
        DeviceEvent(
          title: title, location: invitation.location, start: invitation.start,
          end: invitation.end, timeZone: invitation.timeZone,
          lastStart: invitation.weeklyStarts?.last, skipped: skipped),
        to: calendar
      ) { event in
        let revision = try await record(event, expected: own.revision)
        // The mailbox can have been removed meanwhile, and the files that were missing can show
        // another meeting. The person can open another message during either check.
        try await reader.requireCurrent()
        try await check()
        // A mailbox that added the meeting can have joined the Mail Profile.
        guard
          try await read(context).values.flatMap(\.records).allSatisfy({
            $0.event == event || known.contains($0.event) || !$0.shares(invitation)
          }), await look(for: invitation, in: asked.records) == asked.found
        else { throw Changed() }
        try await reader.requireOpen()
        guard reader.keepsInvitation else { throw DeviceCalendarFailure.notSaved }
        return revision
      }
    } catch {
      await forget()
      guard error is Changed else { throw error }
      // The meeting can be in a calendar after all.
      if let place = try await held(invitation, in: reader, at: context).place { return place }
      throw DeviceCalendarFailure.notSaved
    }
    // Only what the calendar did leave out. It can have kept a meeting that it was told to remove.
    var missing: [Double] = [], seen = false
    for start in skipped.sorted() {
      guard let found = try? await device.find(event, meeting: start) else { continue }
      // The person can have moved it since.
      (event, seen) = (found.event, true)
      if !found.has { missing.append(start) }
    }
    do {
      revision = try await record(event, without: missing, expected: revision)
    } catch {
      // The mailbox was removed with its records, so the next copy would add the meeting again.
      if (try? await device.remove(event)) != nil {
        await forget()
        throw error
      }
    }
    guard let found = try? await device.find(event, meeting: nil) else {
      // An event that was found before can have been deleted since.
      if !seen { unverified.insert(event.local) }
      throw Unverified()
    }
    // It was moved meanwhile. Its old name tells nothing once the account it is in is turned off.
    if found.event != event {
      _ = try? await record(found.event, without: missing, expected: revision)
    }
    return .added(to: found.calendar, event: found.event, meeting: nil, here: true)
  }

  private static func names(_ reader: MessageReader, at context: MessageReader.Context) -> [String]
  {
    [context.row.message.id, reader.messageID].compactMap(\.self)
  }

  private typealias Saved = [String: (revision: Int, records: [InvitationEvent])]

  /// The records of the Mail Profile that has the message.
  private func read(_ context: MessageReader.Context) async throws -> Saved {
    try await store.invitationEvents(beside: context.scope).mapValues { saved in
      let records = try saved.document.map {
        try decodeDraftValue([InvitationEvent].self, Data($0.utf8))
      }
      return (revision: saved.revision, records: records ?? [])
    }
  }

  private func write(
    _ records: [InvitationEvent], of mailbox: String,
    at context: MessageReader.Context, expected: Int
  ) async throws -> Int {
    try await store.saveInvitationEvents(
      String(decoding: try JSONEncoder().encode(records), as: UTF8.self),
      of: mailbox, beside: context.scope, expected: expected)
  }

  private enum Lookup: Equatable {
    case found(DeviceEvent.Found)
    case gone
    /// Nothing tells where the event is now.
    case unknown
  }
  /// What the calendars tell of each event that an invitation shares, by its recorded name.
  private typealias Found = [DeviceEvent.ID: Lookup]

  private func look(for invitation: Invitation, in records: [InvitationEvent]) async -> Found {
    var found: Found = [:]
    // Two mailboxes can have recorded one event.
    for record in records where found[record.event] == nil {
      let meeting = record.recurrence == nil ? invitation.recurrence : nil
      do {
        let place = try await device.find(record.event, meeting: meeting)
        if place != nil { unverified.remove(record.event.local) }
        found[record.event] =
          place.map { .found($0) }
          ?? (unverified.contains(record.event.local) ? .unknown : .gone)
      } catch { found[record.event] = .unknown }
    }
    return found
  }

  /// Where the meeting is, and the records, with the events of this meeting as the calendars name
  /// them now. The old name of an event that was moved to another account tells nothing once that
  /// account is turned off. The open mailbox also records what another one added, because that one
  /// can be removed. Throws when that cannot be recorded, so that no card relies on it. One lookup
  /// of each event decides all of this, because the next one can tell something else. `calendars`
  /// has those with the invitation's meeting or one meeting of its series.
  private func held(
    _ invitation: Invitation, in reader: MessageReader, at context: MessageReader.Context
  ) async throws -> (
    place: Place?, records: Saved, calendars: [DeviceEvent.ID: DeviceCalendar],
    asked: (records: [InvitationEvent], found: Found)
  ) {
    var saved = try await read(context)
    let open = context.scope.connection.id.rawValue
    let asked = saved.values.flatMap(\.records).filter { $0.shares(invitation) }
    let found = await look(for: invitation, in: asked)
    var changed: Set<String> = []
    var copies: [InvitationEvent] = []
    var calendars: [DeviceEvent.ID: DeviceCalendar] = [:]
    for (mailbox, records) in saved.mapValues(\.records) {
      for (index, record) in records.enumerated() where record.shares(invitation) {
        let place: DeviceEvent.Found?
        switch found[record.event] {
        case .found(let found): place = found
        case .gone: place = nil
        case nil, .unknown: continue
        }
        let now = Self.updated(record, for: invitation, found: place)
        if now != record {
          saved[mailbox]?.records[index] = now
          changed.insert(mailbox)
        }
        // The mailbox of another meeting learns nothing of this one.
        guard let place, place.has,
          record.recurrence == nil || record.recurrence == invitation.recurrence
            || record.recurrence.map({ invitation.weeklyStarts?.contains($0) == true }) == true
        else { continue }
        calendars[now.event] = place.calendar
        guard mailbox != open else { continue }
        // The message is not in the open mailbox.
        var copy = now
        copy.message = []
        copies.append(copy)
      }
    }
    var own = saved[open] ?? (revision: 0, records: [])
    for copy in copies where !own.records.contains(where: { $0.event == copy.event }) {
      own.records.append(copy)
      changed.insert(open)
    }
    saved[open] = own
    for mailbox in changed {
      guard let (revision, records) = saved[mailbox] else { continue }
      saved[mailbox]?.revision = try await write(
        records, of: mailbox, at: context, expected: revision)
    }
    let place = try place(
      of: invitation, named: Self.names(reader, at: context), in: open, among: saved, calendars)
    return (place, saved, calendars, (asked, found))
  }

  /// The record as the calendar has the event now.
  private static func updated(
    _ record: InvitationEvent, for invitation: Invitation, found: DeviceEvent.Found?
  ) -> InvitationEvent {
    var record = record
    guard let found else {
      record.gone = true
      return record
    }
    (record.event, record.gone) = (found.event, nil)
    if record.recurrence == nil, let meeting = invitation.recurrence {
      var missing = Set(record.missing ?? [])
      if found.has { missing.remove(meeting) } else { missing.insert(meeting) }
      record.missing = missing.isEmpty ? nil : missing.sorted()
    }
    return record
  }

  private func place(
    of invitation: Invitation, named names: [String], in open: String, among saved: Saved,
    _ calendars: [DeviceEvent.ID: DeviceCalendar]
  ) throws -> Place? {
    var other: Place?
    var unknown: (any Error)?
    for (mailbox, records) in saved.mapValues(\.records) {
      for record in records where record.shares(invitation) && record.gone != true {
        // A series has this meeting, unless the meeting was left out or deleted.
        let whole = record.recurrence == nil && invitation.recurrence != nil
        let meeting = whole ? invitation.recurrence : nil
        guard whole || record.recurrence == invitation.recurrence else { continue }
        if let meeting, record.missing?.contains(meeting) == true { continue }
        guard let calendar = calendars[record.event] else {
          unknown =
            unverified.contains(record.event.local)
            ? Unverified() : unknown ?? DeviceCalendarFailure.unknownPlace
          continue
        }
        if mailbox == open, !Set(record.message).isDisjoint(with: names) {
          return .added(to: calendar, event: record.event, meeting: meeting, here: true)
        }
        other = .added(to: calendar, event: record.event, meeting: meeting, here: false)
      }
    }
    // Adding the meeting again could make two of it.
    if other == nil, let unknown { throw unknown }
    return other
  }
}
