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

  /// The meeting of this series that the invitation is for.
  func meeting(for invitation: Invitation) -> Double? {
    recurrence == nil ? invitation.recurrence : nil
  }

  /// Takes what the calendars told of the event, but not the message that another mailbox recorded.
  mutating func follow(_ other: InvitationEvent) {
    (event, gone, missing) = (other.event, other.gone, other.missing)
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

  /// Just before the event was saved, the calendars told something else of the earlier events, such
  /// as while a calendar account is synchronized, or a mailbox had recorded another one.
  private struct Changed: Error { let found: Found }

  private let device: any DeviceCalendarOperations
  private let store: any InvitationEventStore
  private var last: Task<Place, any Error>?
  /// The first names of events that were saved and not found since. Missing one is no proof that the
  /// person deleted it.
  private var unverified: Set<String> = []
  /// What the calendars told of the events of a mailbox when that could not be recorded, by their
  /// recorded names. A calendar account can be turned off before the next try, and the record alone
  /// would then let its event be added again.
  private var unrecorded: [String: [DeviceEvent.ID: InvitationEvent]] = [:]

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
  /// person was asked. Adds nothing when `check` throws, which runs twice before the event is saved.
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
    let (place, records, calendars, told) = try await held(invitation, in: reader, at: context)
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
    @Sendable func record(_ event: InvitationEvent, expected: Int) async throws -> Int {
      try await write(own.records + [event], of: mailbox, at: context, expected: expected)
    }
    @Sendable func new(_ event: DeviceEvent.ID) -> InvitationEvent {
      InvitationEvent(
        uid: invitation.uid, organizer: invitation.organizer, sequence: invitation.sequence,
        recurrence: invitation.recurrence, message: names, event: event)
    }
    // No calendar has the event, so its record must not say later that one may have it.
    func forget() async {
      let revision = try? await read(context)[mailbox]?.revision
      if let revision, revision != own.revision {
        _ = try? await write(own.records, of: mailbox, at: context, expected: revision)
      }
    }
    let earlier = Self.shared(records, by: invitation)
    let missed = unverified
    let event: DeviceEvent.ID
    var saved: (record: InvitationEvent, revision: Int)
    do {
      (event, saved) = try await device.add(
        DeviceEvent(
          title: title, location: invitation.location, start: invitation.start,
          end: invitation.end, timeZone: invitation.timeZone,
          lastStart: invitation.weeklyStarts?.last, skipped: skipped),
        to: calendar,
        record: { event in
          let revision = try await record(new(event), expected: own.revision)
          // The mailbox can have been removed meanwhile, and the files that were missing can show
          // another meeting. The person can open another message during the checks.
          try await reader.requireCurrent()
          // Again for what changed during the first check, which can wait for a mail server.
          for _ in 0..<2 {
            try await check()
            // A mailbox that added the meeting can have joined the Mail Profile.
            let now = Self.shared(try await read(context), by: invitation, except: event)
            guard now == earlier else { throw Changed(found: [:]) }
          }
          try await reader.requireOpen()
          guard reader.keepsInvitation else { throw DeviceCalendarFailure.notSaved }
          return (new(event), revision)
        },
        confirm: { find in
          var found: Found = [:]
          for record in earlier.values.flatMap(\.self) where found[record.event] == nil {
            do {
              found[record.event] = Lookup(
                try find(record.event, record.meeting(for: invitation)), of: record.event,
                unverified: missed)
            } catch { found[record.event] = .unknown }
          }
          guard found == told else { throw Changed(found: found) }
        })
    } catch {
      await forget()
      guard let changed = error as? Changed else { throw error }
      for case (let event, .found) in changed.found { unverified.remove(event.local) }
      // The meeting can be in a calendar after all.
      let place: Place?
      do {
        place = try await held(invitation, in: reader, at: context, after: changed.found).place
      } catch {
        for (mailbox, records) in earlier {
          for record in records {
            guard case .found(let found) = changed.found[record.event] else { continue }
            unrecorded[mailbox, default: [:]][record.event] = Self.updated(
              record, for: invitation, found: found)
          }
        }
        throw error
      }
      guard let place else { throw DeviceCalendarFailure.notSaved }
      return place
    }
    var added = new(event)
    unverified.insert(event.local)
    // Only what the calendar did leave out. It can have kept a meeting that it was told to remove.
    var missing: [Double] = []
    for start in skipped.sorted()
    where await follow(&added, for: invitation, meeting: start)?.has == false {
      missing.append(start)
    }
    added.missing = missing.isEmpty ? nil : missing
    do {
      saved = (added, try await record(added, expected: saved.revision))
    } catch {
      // The mailbox was removed with its records, so the next copy would add the meeting again.
      if (try? await device.remove(added.event)) != nil {
        unverified.remove(event.local)
        await forget()
        throw error
      }
    }
    let found = await follow(&added, for: invitation)
    if added != saved.record {
      do { _ = try await record(added, expected: saved.revision) } catch {
        unrecorded[mailbox, default: [:]][saved.record.event] = added
      }
    }
    guard let found else { throw Unverified() }
    return .added(to: found.calendar, event: found.event, meeting: nil, here: true)
  }

  private static func names(_ reader: MessageReader, at context: MessageReader.Context) -> [String]
  {
    [context.row.message.id, reader.messageID].compactMap(\.self)
  }

  private typealias Saved = [String: (revision: Int, records: [InvitationEvent])]

  /// What each mailbox recorded of the invitation.
  private static func shared(
    _ saved: Saved, by invitation: Invitation, except event: DeviceEvent.ID? = nil
  ) -> [String: [InvitationEvent]] {
    saved.mapValues { $0.records.filter { $0.shares(invitation) && $0.event != event } }
      .filter { !$0.value.isEmpty }
  }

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

    init(_ found: DeviceEvent.Found?, of event: DeviceEvent.ID, unverified: Set<String>) {
      self = found.map(Self.found) ?? (unverified.contains(event.local) ? .unknown : .gone)
    }
  }
  /// What the calendars tell of each event that an invitation shares, by its recorded name.
  private typealias Found = [DeviceEvent.ID: Lookup]

  /// Keeps what was learned `earlier`, which the next lookup may no longer tell.
  private func look(
    for invitation: Invitation, in records: [InvitationEvent], after earlier: Found = [:]
  ) async -> Found {
    var found = earlier.filter { $0.value != .unknown }
    // Two mailboxes can have recorded one event.
    for record in records where found[record.event] == nil {
      found[record.event] = await lookup(record.event, meeting: record.meeting(for: invitation))
    }
    return found
  }

  /// The person can move or delete an event from the moment it is saved. What one lookup told of that
  /// can be unknown to the next one, so each of them updates the record.
  private func follow(
    _ record: inout InvitationEvent, for invitation: Invitation, meeting: Double? = nil
  ) async -> DeviceEvent.Found? {
    switch await lookup(record.event, meeting: meeting) {
    case .found(let found):
      record = Self.updated(record, for: invitation, found: found)
      return found
    case .gone: record = Self.updated(record, for: invitation, found: nil)
    case .unknown: break
    }
    return nil
  }

  private func lookup(_ event: DeviceEvent.ID, meeting: Double?) async -> Lookup {
    do {
      let found = try await device.find(event, meeting: meeting)
      if found != nil { unverified.remove(event.local) }
      return Lookup(found, of: event, unverified: unverified)
    } catch { return .unknown }
  }

  /// Where the meeting is, and the records, with the events of this meeting as the calendars name
  /// them now. The old name of an event that was moved to another account tells nothing once that
  /// account is turned off. The open mailbox also records what another one added, because that one
  /// can be removed. Throws when that cannot be recorded, so that no card relies on it. One lookup
  /// of each event decides all of this, because the next one can tell something else. `calendars`
  /// has those with the invitation's meeting or one meeting of its series, and `told` what the
  /// lookups told, by the names that the events have now.
  private func held(
    _ invitation: Invitation, in reader: MessageReader, at context: MessageReader.Context,
    after earlier: Found = [:]
  ) async throws -> (
    place: Place?, records: Saved, calendars: [DeviceEvent.ID: DeviceCalendar], told: Found
  ) {
    let stored = try await read(context)
    var saved = stored
    for (mailbox, records) in stored.mapValues(\.records) {
      for (index, record) in records.enumerated() {
        if let now = unrecorded[mailbox]?[record.event] {
          saved[mailbox]?.records[index].follow(now)
        }
      }
    }
    let open = context.scope.connection.id.rawValue
    let found = await look(
      for: invitation, in: saved.values.flatMap(\.records).filter { $0.shares(invitation) },
      after: earlier)
    var told: Found = [:]
    var copies: [InvitationEvent] = []
    var calendars: [DeviceEvent.ID: DeviceCalendar] = [:]
    for (mailbox, records) in saved.mapValues(\.records) {
      for (index, record) in records.enumerated() where record.shares(invitation) {
        let place: DeviceEvent.Found?
        switch found[record.event] {
        case .found(let found): place = found
        case .gone: place = nil
        case nil, .unknown:
          told[record.event] = .unknown
          continue
        }
        let now = Self.updated(record, for: invitation, found: place)
        told[now.event] = found[record.event]
        saved[mailbox]?.records[index] = now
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
    }
    saved[open] = own
    for (mailbox, records) in stored.mapValues(\.records) {
      unrecorded[mailbox] = nil
      for (record, now) in zip(records, saved[mailbox]?.records ?? []) where now != record {
        unrecorded[mailbox, default: [:]][record.event] = now
      }
    }
    for (mailbox, (revision, records)) in saved where records != stored[mailbox]?.records ?? [] {
      saved[mailbox]?.revision = try await write(
        records, of: mailbox, at: context, expected: revision)
      unrecorded[mailbox] = nil
    }
    let place = try place(
      of: invitation, named: Self.names(reader, at: context), in: open, among: saved, calendars)
    return (place, saved, calendars, told)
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
