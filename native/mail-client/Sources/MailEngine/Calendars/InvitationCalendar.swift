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
  /// it moves to another folder, but keeps its Message-ID.
  let message: [String]
  /// These find the event when the app ended before it could record the event's name.
  let calendar: DeviceCalendar.ID
  let title: String
  let start: MeetingTime
  /// Nil until the calendar has saved the event.
  var event: DeviceEvent.ID?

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
    /// `here` tells an event added from this message from one added from another copy.
    case added(to: DeviceCalendar, event: DeviceEvent.ID, here: Bool)
  }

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
  public func link(to event: DeviceEvent.ID) async -> URL? { await device.link(to: event) }

  /// Never asks for permission.
  public func place(of reader: MessageReader) async throws -> Place {
    try await inTurn { [self] in
      guard let invitation = reader.invitation, let context = reader.context else {
        return .nowhere
      }
      switch await device.access() {
      case .off: return .accessOff
      case .undecided: return .nowhere
      case .on: return try await held(invitation, in: reader, among: read(context)) ?? .nowhere
      }
    }
  }

  /// Adds the invitation once, also when another window, mailbox or copy has added it since the
  /// person was asked.
  public func add(
    _ reader: MessageReader, titled title: String, to calendar: DeviceCalendar.ID
  ) async throws -> Place {
    try await inTurn { [self] in try await save(reader, titled: title, to: calendar) }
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
    _ reader: MessageReader, titled title: String, to calendar: DeviceCalendar.ID
  ) async throws -> Place {
    try await reader.requireCurrent()
    guard let invitation = reader.invitation, !invitation.cancelled, !invitation.ambiguous,
      let context = reader.context
    else { throw DeviceCalendarFailure.notSaved }
    guard await device.access() == .on else { throw DeviceCalendarFailure.accessOff }
    let saved = try await read(context)
    if let place = await held(invitation, in: reader, among: saved) { return place }

    var skipped: Set<Double> = []
    if invitation.weeklyStarts != nil {
      for record in saved.values.flatMap(\.records) where record.shares(invitation) {
        if let meeting = record.recurrence, let event = record.event,
          await device.calendar(of: event, meeting: nil) != nil
        {
          skipped.insert(meeting)
        }
      }
    }
    let mailbox = context.scope.connection.id.rawValue
    let own = saved[mailbox] ?? (revision: 0, records: [])
    // The calendar no longer has an earlier event of this meeting, or `held` had found it.
    let others = own.records.filter {
      !$0.shares(invitation) || $0.recurrence != invitation.recurrence
    }
    var record = InvitationEvent(
      uid: invitation.uid, organizer: invitation.organizer, sequence: invitation.sequence,
      recurrence: invitation.recurrence, message: Self.names(reader, at: context),
      calendar: calendar, title: title, start: invitation.start)
    // Recorded first, so that an event is found also when the app ends before its name is recorded.
    let revision = try await write(others + [record], for: mailbox, expected: own.revision)
    let event: DeviceEvent.ID
    do {
      // The mailbox can have been removed or given to another Mail Profile meanwhile, and the files
      // that were missing can show another meeting.
      try await reader.requireCurrent()
      guard reader.keepsInvitation else { throw DeviceCalendarFailure.notSaved }
      event = try await device.add(
        DeviceEvent(
          title: title, location: invitation.location, start: invitation.start,
          end: invitation.end, timeZone: invitation.timeZone,
          lastStart: invitation.weeklyStarts?.last, skipped: skipped),
        to: calendar)
    } catch {
      _ = try? await write(others, for: mailbox, expected: revision)
      throw error
    }
    record.event = event
    do {
      _ = try await write(others + [record], for: mailbox, expected: revision)
    } catch {
      // The mailbox was removed with its records, so the next copy would add the meeting again.
      try? await device.remove(event)
      if await device.calendar(of: event, meeting: nil) == nil { throw error }
    }
    guard let place = await device.calendar(of: event, meeting: nil) else {
      throw DeviceCalendarFailure.notSaved
    }
    return .added(to: place, event: event, here: true)
  }

  private static func names(_ reader: MessageReader, at context: MessageReader.Context) -> [String]
  {
    [context.row.message.id, reader.messageID].compactMap(\.self)
  }

  private typealias Saved = [String: (revision: Int, records: [InvitationEvent])]

  /// The records of the Mail Profile that has the message.
  private func read(_ context: MessageReader.Context) async throws -> Saved {
    let documents = try await store.invitationEvents(beside: context.scope.connection.id.rawValue)
    var saved = try documents.mapValues { saved in
      let records = try saved.document.map {
        try decodeDraftValue([InvitationEvent].self, Data($0.utf8))
      }
      return (revision: saved.revision, records: records ?? [])
    }
    for (mailbox, own) in saved {
      var records = own.records
      for (index, record) in records.enumerated() where record.event == nil {
        records[index].event = await device.event(
          titled: record.title, at: record.start, in: record.calendar)
      }
      guard records != own.records else { continue }
      // The person can rename or move the event later. Until it is recorded, it is looked up again.
      let revision = try? await write(records, for: mailbox, expected: own.revision)
      saved[mailbox] = (revision ?? own.revision, records)
    }
    return saved
  }

  private func write(_ records: [InvitationEvent], for mailbox: String, expected: Int) async throws
    -> Int
  {
    try await store.saveInvitationEvents(
      String(decoding: try JSONEncoder().encode(records), as: UTF8.self), mailbox: mailbox,
      expected: expected)
  }

  private func held(
    _ invitation: Invitation, in reader: MessageReader, among saved: Saved
  ) async -> Place? {
    guard let context = reader.context else { return nil }
    let names = Self.names(reader, at: context)
    var other: Place?
    for (mailbox, records) in saved.mapValues(\.records) {
      for record in records where record.shares(invitation) {
        // A series has this meeting, unless the meeting was left out or deleted.
        let whole = record.recurrence == nil && invitation.recurrence != nil
        guard whole || record.recurrence == invitation.recurrence, let event = record.event,
          let calendar = await device.calendar(
            of: event, meeting: whole ? invitation.recurrence : nil)
        else { continue }
        if mailbox == context.scope.connection.id.rawValue,
          !Set(record.message).isDisjoint(with: names)
        {
          return .added(to: calendar, event: event, here: true)
        }
        other = .added(to: calendar, event: event, here: false)
      }
    }
    return other
  }
}
