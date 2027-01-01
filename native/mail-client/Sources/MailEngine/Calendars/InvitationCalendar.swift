import Foundation
import MailContent
import MailDomain

/// An invitation that the person added to a calendar of this device.
struct InvitationEvent: Codable, Equatable {
  let uid, organizer: String
  let sequence: Int
  /// Which meeting of a series it is.
  let recurrence: Double?
  /// When the last meeting of a weekly series starts.
  let lastStart: Double?
  /// What names the message the person added it from. An IMAP message gets another identifier when
  /// it moves to another folder, but keeps its Message-ID.
  let message: Set<String>
  let event: DeviceEvent.ID

  /// Whether the event is this meeting, in any version of it. Another organizer can use the same
  /// UID. A series has each of its meetings.
  func holds(_ invitation: Invitation) -> Bool {
    guard uid == invitation.uid, organizer.lowercased() == invitation.organizer.lowercased() else {
      return false
    }
    if recurrence == invitation.recurrence { return true }
    guard recurrence == nil, let lastStart, let meeting = invitation.recurrence else {
      return false
    }
    return meeting <= lastStart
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
  private var adding: Task<Place, any Error>?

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
    guard let invitation = reader.invitation, let context = reader.context else { return .nowhere }
    switch await device.access() {
    case .off: return .accessOff
    case .undecided: return .nowhere
    case .on: break
    }
    // An event is in its calendar before it is recorded.
    _ = await adding?.result
    return try await held(invitation, in: reader, at: context, among: read()) ?? .nowhere
  }

  /// Adds the invitation once. Another window, mailbox or copy can have added it since the person
  /// was asked, so one addition ends before the next begins.
  public func add(
    _ reader: MessageReader, titled title: String, to calendar: DeviceCalendar.ID
  ) async throws -> Place {
    let earlier = adding
    let next = Task {
      _ = await earlier?.result
      return try await save(reader, titled: title, to: calendar)
    }
    adding = next
    return try await next.value
  }

  private func save(
    _ reader: MessageReader, titled title: String, to calendar: DeviceCalendar.ID
  ) async throws -> Place {
    // The mailbox can have been removed, or given to another Mail Profile.
    try await reader.requireCurrent()
    guard let invitation = reader.invitation, !invitation.cancelled, !invitation.ambiguous,
      let context = reader.context
    else { throw DeviceCalendarFailure.notSaved }
    guard await device.access() == .on else { throw DeviceCalendarFailure.accessOff }
    let saved = try await read()
    if let place = await held(invitation, in: reader, at: context, among: saved) { return place }
    let mailbox = context.scope.connection.id.rawValue
    let own = saved[mailbox] ?? (revision: 0, records: [])

    var skipped: Set<Double> = []
    for record in saved.values.flatMap(\.records)
    where record.uid == invitation.uid
      && record.organizer.lowercased() == invitation.organizer.lowercased()
    {
      if let meeting = record.recurrence, await device.calendar(of: record.event) != nil {
        skipped.insert(meeting)
      }
    }
    let event = try await device.add(
      DeviceEvent(
        title: title, location: invitation.location, start: invitation.start, end: invitation.end,
        timeZone: invitation.timeZone, lastStart: invitation.weeklyStarts?.last, skipped: skipped),
      to: calendar)
    let record = InvitationEvent(
      uid: invitation.uid, organizer: invitation.organizer, sequence: invitation.sequence,
      recurrence: invitation.recurrence, lastStart: invitation.weeklyStarts?.last,
      message: Self.names(reader, at: context), event: event)
    do {
      // An earlier event of this meeting is gone, or `held` had found it.
      let records = own.records.filter { !$0.holds(invitation) } + [record]
      let document = String(decoding: try JSONEncoder().encode(records), as: UTF8.self)
      _ = try await store.saveInvitationEvents(
        document, mailbox: mailbox, expected: own.revision)
    } catch {
      // Without a record the next copy would add the meeting again.
      try await device.remove(event)
      throw error
    }
    guard let place = await device.calendar(of: event) else {
      throw DeviceCalendarFailure.notSaved
    }
    return .added(to: place, event: event, here: true)
  }

  private static func names(_ reader: MessageReader, at context: MessageReader.Context)
    -> Set<String>
  {
    Set([context.row.message.id, reader.messageID].compactMap(\.self))
  }

  private typealias Saved = [String: (revision: Int, records: [InvitationEvent])]

  private func read() async throws -> Saved {
    try await store.invitationEvents().mapValues { saved in
      let records = try saved.document.map {
        try JSONDecoder().decode([InvitationEvent].self, from: Data($0.utf8))
      }
      return (saved.revision, records ?? [])
    }
  }

  private func held(
    _ invitation: Invitation, in reader: MessageReader, at context: MessageReader.Context,
    among saved: Saved
  ) async -> Place? {
    let mailbox = context.scope.connection.id.rawValue
    var other: Place?
    for (id, records) in saved.mapValues(\.records) {
      for record in records where record.holds(invitation) {
        guard let calendar = await device.calendar(of: record.event) else { continue }
        if id == mailbox, !record.message.isDisjoint(with: Self.names(reader, at: context)) {
          return .added(to: calendar, event: record.event, here: true)
        }
        other = .added(to: calendar, event: record.event, here: false)
      }
    }
    return other
  }
}
