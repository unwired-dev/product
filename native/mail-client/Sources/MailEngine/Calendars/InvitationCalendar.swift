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
  public struct Unverified: Error {}

  private let device: any DeviceCalendarOperations
  private let store: any InvitationEventStore
  private var last: Task<Place, any Error>?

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
      guard let invitation = reader.invitation, let context = reader.context else {
        return .nowhere
      }
      switch await device.access() {
      case .off: return .accessOff
      case .undecided: return .nowhere
      case .on:
        return try await held(
          invitation, in: reader, among: located(invitation, at: context)) ?? .nowhere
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
    guard let invitation = reader.invitation, !invitation.cancelled, !invitation.ambiguous,
      let context = reader.context
    else { throw DeviceCalendarFailure.notSaved }
    guard await device.access() == .on else { throw DeviceCalendarFailure.accessOff }
    let records = try await located(invitation, at: context)
    if let place = try await held(invitation, in: reader, among: records) { return place }

    var skipped: Set<Double> = []
    if let starts = invitation.weeklyStarts {
      for record in records.values.flatMap(\.records)
      where record.shares(invitation) && record.gone != true {
        if let meeting = record.recurrence, starts.contains(meeting),
          try await device.calendar(of: record.event, meeting: nil) != nil
        {
          skipped.insert(meeting)
        }
      }
    }
    let mailbox = context.scope.connection.id.rawValue
    let own = records[mailbox] ?? (revision: 0, records: [])
    // The calendar no longer has an earlier event of this meeting, or `held` had found it.
    let others = own.records.filter {
      !$0.shares(invitation) || $0.recurrence != invitation.recurrence
    }
    let names = Self.names(reader, at: context)
    @Sendable func record(_ event: DeviceEvent.ID, expected: Int) async throws -> Int {
      let record = InvitationEvent(
        uid: invitation.uid, organizer: invitation.organizer, sequence: invitation.sequence,
        recurrence: invitation.recurrence, message: names, event: event)
      return try await write(others + [record], of: mailbox, at: context, expected: expected)
    }
    // No calendar has the event, so its record must not say later that one may have it.
    func forget() async {
      let revision = try? await read(context)[mailbox]?.revision
      if let revision, revision != own.revision {
        _ = try? await write(others, of: mailbox, at: context, expected: revision)
      }
    }
    let event: DeviceEvent.ID, revision: Int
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
        try await reader.requireOpen()
        guard reader.keepsInvitation else { throw DeviceCalendarFailure.notSaved }
        return revision
      }
    } catch {
      await forget()
      throw error
    }
    func saved() async throws -> DeviceCalendar? {
      do { return try await device.calendar(of: event, meeting: nil) } catch { throw Unverified() }
    }
    do {
      _ = try await record(event, expected: revision)
    } catch {
      // The mailbox was removed with its records, so the next copy would add the meeting again.
      try? await device.remove(event)
      if try await saved() == nil {
        await forget()
        throw error
      }
    }
    guard let place = try await saved() else { throw DeviceCalendarFailure.notSaved }
    return .added(to: place, event: event, meeting: nil, here: true)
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

  /// The records, with the events of this meeting as the calendars name them now. The old name of
  /// an event that was moved to another account tells nothing once that account is turned off. The
  /// open mailbox also records what another one added, because that one can be removed. Throws when
  /// that cannot be recorded, so that no card relies on it.
  private func located(_ invitation: Invitation, at context: MessageReader.Context) async throws
    -> Saved
  {
    var saved = try await read(context)
    let open = context.scope.connection.id.rawValue
    var changed: Set<String> = []
    var found: [InvitationEvent] = []
    for (mailbox, records) in saved.mapValues(\.records) {
      for (index, record) in records.enumerated() where record.shares(invitation) {
        let event: DeviceEvent.ID?
        do { event = try await device.current(record.event) } catch { continue }
        var copy = record
        copy.event = event ?? record.event
        copy.gone = event == nil ? true : nil
        if copy != record {
          saved[mailbox]?.records[index] = copy
          changed.insert(mailbox)
        }
        // The message is not in the open mailbox.
        copy.message = []
        if event != nil, mailbox != open, await concerns(copy, invitation) { found.append(copy) }
      }
    }
    var own = saved[open] ?? (revision: 0, records: [])
    for copy in found where !own.records.contains(where: { $0.event == copy.event }) {
      own.records.append(copy)
      changed.insert(open)
    }
    saved[open] = own
    for mailbox in changed {
      guard let (revision, records) = saved[mailbox] else { continue }
      saved[mailbox]?.revision = try await write(
        records, of: mailbox, at: context, expected: revision)
    }
    return saved
  }

  /// Whether the event has the invitation's meeting, or one meeting of its series. The mailbox of
  /// another meeting learns nothing of the event.
  private func concerns(_ record: InvitationEvent, _ invitation: Invitation) async -> Bool {
    if record.recurrence == invitation.recurrence { return true }
    guard let meeting = record.recurrence else {
      let calendar = try? await device.calendar(of: record.event, meeting: invitation.recurrence)
      return calendar != nil
    }
    return invitation.weeklyStarts?.contains(meeting) == true
  }

  private func held(
    _ invitation: Invitation, in reader: MessageReader, among saved: Saved
  ) async throws -> Place? {
    guard let context = reader.context else { return nil }
    let names = Self.names(reader, at: context)
    var other: Place?
    var unknown: DeviceCalendarFailure?
    for (mailbox, records) in saved.mapValues(\.records) {
      for record in records where record.shares(invitation) && record.gone != true {
        // A series has this meeting, unless the meeting was left out or deleted.
        let whole = record.recurrence == nil && invitation.recurrence != nil
        let meeting = whole ? invitation.recurrence : nil
        guard whole || record.recurrence == invitation.recurrence else { continue }
        let found: DeviceCalendar?
        do { found = try await device.calendar(of: record.event, meeting: meeting) } catch {
          unknown = error
          continue
        }
        guard let calendar = found else { continue }
        if mailbox == context.scope.connection.id.rawValue,
          !Set(record.message).isDisjoint(with: names)
        {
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
