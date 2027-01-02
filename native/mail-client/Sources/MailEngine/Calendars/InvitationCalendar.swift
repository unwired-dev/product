import Foundation
import MailContent
import MailDomain

/// Adds invitations to the calendars of this device when the person asks, and keeps those events as
/// their organizers change them. It sends nothing, and what it records stays on this device.
public actor InvitationCalendar {
  public enum Place: Equatable, Sendable {
    /// The person refused access to the calendars.
    case accessOff
    case nowhere
    /// `meeting` is the one of a series that the invitation is for. `here` tells an event added
    /// from this message from one added from another copy.
    case added(to: DeviceCalendar, event: DeviceEvent.ID, meeting: Double?, here: Bool)
    /// The invitation changes what the person added earlier, or is older than that.
    case update(Update)
    /// The organizer cancelled the meeting, and no calendar has it.
    case cancelled
  }

  /// What became of an organizer's change. `was` is what the calendar had before it.
  public enum Update: Equatable, Sendable {
    public struct Event: Equatable, Sendable {
      public let calendar: DeviceCalendar
      public let id: DeviceEvent.ID
      public let meeting: Double?
    }

    /// `offline` tells that the mailbox could not be reached when the organizer sent it.
    case moved(Event, was: DeviceEvent, offline: Bool)
    case removed(calendar: String)
    /// The calendar has a newer version.
    case older(Event)
    /// Someone else than the organizer sent it.
    case stranger(Event, sender: String)
    /// The person deleted the event, so it is not added again.
    case deleted(was: DeviceEvent?)
    case accessOff(calendar: String, was: DeviceEvent)
    case calendarGone(String, was: DeviceEvent?)
    /// The calendar did not save it, such as one that became read-only. It is tried again.
    case unsaved(Event, was: DeviceEvent)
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
  /// What each mailbox is to record until that is written. A write can fail, and a mailbox can leave
  /// the Mail Profile before it. A calendar account that is turned off before the next try tells
  /// nothing, and the old record alone could then let an event be added again, or block one that is
  /// in no calendar. Nothing else writes these records.
  private var pending: [String: (files: UUID?, records: [InvitationEvent])] = [:]
  /// What the searches for changes read, so that a change that waits is not read again.
  private var read: [MessageKey: Invitation?] = [:]
  private var failures: [MessageKey: Int] = [:]
  /// The organizers with a message that could not be read, by the mailbox that has it. It can be their
  /// last version, so a synchronization of this mailbox or of one beside it changes nothing of them.
  private var unread: [String: Set<String>] = [:]

  private struct MessageKey: Hashable {
    let scope: MailboxScope
    let message: String
  }

  public init(_ device: any DeviceCalendarOperations, store: any InvitationEventStore) {
    self.device = device
    self.store = store
  }

  /// Drops what a mailbox that was removed was still to record and what was read from it, also from an addition that still runs.
  public func forget(_ mailbox: MailboxScope.Connection.ID) async {
    _ = await last?.result
    pending[mailbox.rawValue] = nil
    unread[mailbox.rawValue] = nil
    read = read.filter { $0.key.scope.connection.id != mailbox }
    failures = failures.filter { $0.key.scope.connection.id != mailbox }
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

  /// Never asks for permission. Applies the invitation first if its organizer changes with it what the
  /// person added.
  public func place(of reader: MessageReader) async throws -> Place {
    try await inTurn { [self] in
      guard let invitation = reader.invitation, let context = reader.context else {
        return .nowhere
      }
      let row = context.row
      return try await place(
        of: Mail(
          invitation: invitation, sender: row.message.address,
          names: Self.names(reader, at: context),
          refused: await context.worker.isJunk(row.message) || row.message.severalSenders == true
            || reader.severalSenders,
          offline: false, opened: true),
        at: context.scope)
    }
  }

  /// A message with an invitation.
  private struct Mail: Sendable {
    let invitation: Invitation
    let sender: String
    let names: [String]
    /// It is junk, or has more senders than `sender`, which can hide who sent it.
    let refused: Bool
    let offline: Bool
    /// Whether the person opened it, and a synchronization did not find it.
    let opened: Bool

    var fromOrganizer: Bool { sender.lowercased() == invitation.organizer.lowercased() }
    var changesCalendar: Bool {
      !invitation.ambiguous && (invitation.cancelled || invitation.fitsCalendar)
    }

    var counts: Bool { fromOrganizer && !refused && changesCalendar && !invitation.unclearStamp }

    /// Whether both are about the same meeting in one version, but differ. As in
    /// `InvitationEvent.contradicts`.
    func contradicts(_ other: Mail) -> Bool {
      let (one, other) = (invitation, other.invitation)
      guard one.sequence == other.sequence else { return false }
      let both = one.stamp != nil && other.stamp != nil
      guard !both || one.stamp == other.stamp else { return false }
      guard one.cancelled == other.cancelled else { return both }
      return !one.cancelled
        && (one.start != other.start || one.end != other.end || one.timeZone != other.timeZone
          || one.weeklyStarts != other.weeklyStarts || one.summary != other.summary
          || one.location != other.location)
    }
  }

  /// Reads what organizers of added events sent to the Inbox since, and applies their last changes
  /// without opening the messages. What could not be read or applied is tried again at the next
  /// synchronization.
  func catchUp(_ worker: MailboxWorker, offline: Bool) async {
    let scope = worker.scope, mailbox = scope.connection.id.rawValue
    guard await device.access() == .on, let saved = try? await read(scope)[mailbox] else { return }
    struct Meeting: Hashable {
      let uid, organizer: String
      let recurrence: Double?
      var searched: String?
      init(_ record: InvitationEvent) {
        (uid, organizer) = (record.uid, record.organizer.lowercased())
        (recurrence, searched) = (record.recurrence, record.searched)
      }
      init(_ invitation: Invitation) {
        (uid, organizer) = (invitation.uid, invitation.organizer.lowercased())
        recurrence = invitation.recurrence
      }
    }
    var organizers: [String: String] = [:]
    var searched: Set<Meeting> = []
    for record in saved.records where record.gone != true {
      let meeting = Meeting(record), from = record.searched ?? ""
      organizers[meeting.organizer] = min(organizers[meeting.organizer] ?? from, from)
      searched.insert(meeting)
    }
    guard !organizers.isEmpty else {
      self.unread[mailbox] = nil
      return
    }
    // A mailbox that was connected again can give its messages the names of earlier ones.
    func stays(_ key: MessageKey) -> Bool {
      key.scope == scope || key.scope.connection.id != scope.connection.id
    }
    read = read.filter { stays($0.key) }
    failures = failures.filter { stays($0.key) }
    let messages = await worker.inboxMail(from: organizers)
    var mails: [(mail: Mail, message: InboxMessage)] = []
    /// The first message of each organizer that is to be tried again.
    var waiting: [String: String] = [:]
    var unread: Set<String> = []
    func wait(for message: InboxMessage) {
      let sender = message.address.lowercased()
      waiting[sender] = min(waiting[sender] ?? message.receivedAt, message.receivedAt)
    }
    for message in messages {
      guard !Task.isCancelled else { return }
      let key = MessageKey(scope: scope, message: message.id)
      if read[key] == nil {
        // A message that can never be read is not asked for at each synchronization, only again
        // once the app starts.
        guard failures[key, default: 0] < 3 else {
          unread.insert(message.address.lowercased())
          continue
        }
        do { read[key] = .some(try await worker.invitation(in: message)) } catch {
          if [.unavailable, .invalidated].contains(error as? MailboxFailure) {
            failures[key, default: 0] += 1
          }
          unread.insert(message.address.lowercased())
        }
      }
      guard case .some(.some(let invitation)) = read[key],
        saved.records.contains(where: { $0.concerns(invitation) })
      else { continue }
      let mail = Mail(
        invitation: invitation, sender: message.address, names: [message.id],
        refused: message.severalSenders == true, offline: offline, opened: false)
      // One that cannot be applied does not stand in for an earlier one that can.
      if mail.counts {
        mails.append((mail, message))
      }
    }
    // Only the last version of a meeting is applied, and a series before its single meetings of the
    // same version.
    func rank(_ mail: Mail, _ message: InboxMessage) -> (Int, Double, Double, String) {
      let invitation = mail.invitation
      // As in `InvitationEvent.age`, a cancellation without a time stamp counts.
      return (
        invitation.sequence, invitation.stamp ?? (invitation.cancelled ? .infinity : 0),
        invitation.recurrence ?? 0, message.receivedAt
      )
    }
    mails.sort { rank($0.mail, $0.message) < rank($1.mail, $1.message) }
    self.unread[mailbox] = unread
    // Also those that a later version replaces, because what waits is made before that one.
    do {
      _ = try await inTurn { [self, mails] in
        var saved = try await read(scope)
        for (mail, _) in mails { Self.holdBack(mail, in: &saved) }
        try await settle(&saved, at: scope)
        return .nowhere
      }
      for beside in try await read(scope).keys { unread.formUnion(self.unread[beside] ?? []) }
    } catch { return }
    var last: [Meeting: Int] = [:]
    for (index, (mail, _)) in mails.enumerated() { last[Meeting(mail.invitation)] = index }
    // A meeting without a time stamp comes after its series of the same version, which can add it.
    let turns = last.values.map { index in
      let invitation = mails[index].mail.invitation
      let follows = invitation.recurrence != nil && invitation.stamp == nil
      return (invitation.sequence, follows ? 1 : 0, index)
    }
    for (_, _, index) in turns.sorted(by: <) {
      guard !Task.isCancelled else { return }
      let (mail, message) = mails[index]
      let waits = unread.contains(message.address.lowercased())
      let versions = mails.filter { Meeting($0.mail.invitation) == Meeting(mail.invitation) }
      // Nothing tells which of these the organizer wrote last, so the calendar keeps what it has.
      // While the last version waits, the person can also open an earlier one.
      let unclear = (waits ? versions : [mails[index]]).last { version in
        versions.contains { $0.mail.contradicts(version.mail) }
      }
      if let unclear {
        let all = [unclear] + versions.filter { $0.mail.contradicts(unclear.mail) }
        for (_, message) in all { wait(for: message) }
        _ = try? await inTurn { [self] in
          // What waits is made before these, but not while another message can contradict it.
          if !waits { try await finish(at: scope, opened: false) { $0.concerns(mail.invitation) } }
          try await holdBack(all.map(\.mail), at: scope)
          return .nowhere
        }
        continue
      }
      guard !waits else { continue }
      do {
        let place = try await inTurn { [self] in try await place(of: mail, at: scope) }
        switch place {
        case .accessOff, .update(.accessOff): return
        default: break
        }
      } catch { wait(for: message) }
    }
    let found = Dictionary(
      messages.map { ($0.address.lowercased(), $0.receivedAt) }, uniquingKeysWith: max)
    _ = try? await inTurn { [self, searched, waiting, unread] in
      var saved = try await read(scope)
      for (index, record) in (saved[mailbox]?.records ?? []).enumerated() {
        let organizer = record.organizer.lowercased()
        // An event that was added meanwhile was not looked for.
        guard searched.contains(Meeting(record)), !unread.contains(organizer),
          let to = waiting[organizer] ?? found[organizer], to > record.searched ?? ""
        else { continue }
        saved[mailbox]?.records[index].searched = to
      }
      try await settle(&saved, at: scope)
      try await finish(at: scope, opened: false) {
        !unread.contains($0.organizer.lowercased())
      }
      return .nowhere
    }
  }

  /// Makes the changes that a calendar did not save, or that were interrupted. Their messages can
  /// have left the Inbox. What only another mailbox recorded waits for a synchronization of that one,
  /// unless the person `opened` a message. Throws once the mailbox was removed, whose changes are not
  /// made anymore.
  private func finish(
    at scope: MailboxScope, opened: Bool, _ concerns: (InvitationEvent) -> Bool
  ) async throws {
    var tried: [(event: DeviceEvent.ID, change: InvitationChange)] = []
    while true {
      var saved = try await read(scope)
      let own = Set(saved[scope.connection.id.rawValue]?.records.map(\.event) ?? [])
      // A series before its single meetings, which have other names once it has moved.
      let waiting = saved.sorted { $0.key < $1.key }.flatMap(\.value.records)
        .filter { (opened || own.contains($0.event)) && concerns($0) }
        .flatMap { record in
          (record.changes ?? []).filter {
            $0.waits && ($0.meeting == nil || record.change(nil)?.waits != true)
          }
          .sorted { $0.meeting ?? 0 < $1.meeting ?? 0 }.map { (record, $0) }
        }
      guard
        let (record, next) = waiting.first(where: { record, change in
          !tried.contains { $0 == (record.event, change) }
        })
      else { return }
      var change = next
      tried.append((record.event, change))
      if change.held == true {
        change.held = nil
        tried.append((record.event, change))
        do { try await self.record(change, of: record.event, among: &saved, at: scope) } catch {
          continue
        }
      }
      _ = try? await make(change, to: record, among: &saved, at: scope)
      change.checked = true
      tried.append((record.event, change))
    }
  }

  private func place(of mail: Mail, at scope: MailboxScope) async throws -> Place {
    let invitation = mail.invitation
    guard mail.changesCalendar else { return .nowhere }
    let access = await device.access()
    let none: Place = invitation.cancelled ? .cancelled : .nowhere
    guard access != .undecided else { return none }
    var recorded = try await read(scope)
    if mail.counts, Self.holdBack(mail, in: &recorded) { try await settle(&recorded, at: scope) }
    switch access {
    case .undecided: return none
    case .off:
      var saved = recorded
      let known = Self.known(invitation, in: saved)
      guard known.live, known.age != .older else { return invitation.cancelled ? none : .accessOff }
      if known.age == .newer, mail.counts {
        var place: Place?
        for record in known.records {
          let change = Self.change(of: record, by: mail, held: true)
          guard !record.lacks(change) else { continue }
          // The message can have left the Inbox once access is back.
          Self.each(record.event, in: &saved) { $0.record(change) }
          // An older version of the app did not record what the card tells.
          guard let calendar = record.calendar, let was = change.was else { continue }
          place = place ?? .update(.accessOff(calendar: calendar, was: was))
        }
        try await settle(&saved, at: scope)
        return place ?? (invitation.cancelled ? none : .accessOff)
      }
      try await renew(known, by: mail, among: &saved, at: scope)
      return invitation.cancelled ? Self.removal(of: invitation, in: known.records) : .accessOff
    case .on: break
    }

    let waiting = recorded.values.flatMap(\.records).contains { record in
      record.concerns(invitation) && record.changes?.contains { $0.pending == true } == true
    }
    if waiting {
      // What the organizer sent before this is made first, because this can depend on it.
      try await finish(at: scope, opened: mail.opened) { $0.concerns(invitation) }
      recorded = try await read(scope)
      let known = Self.known(invitation, in: recorded)
      let blocked = known.records.filter {
        known.live && $0.meeting(for: invitation) != nil && $0.change(nil)?.waits == true
      }
      if !blocked.isEmpty {
        // This one waits for its series, and its message can have left the Inbox by then.
        for record in blocked where known.age == .newer && mail.counts {
          let change = Self.change(of: record, by: mail, held: true)
          guard !record.lacks(change) else { continue }
          Self.each(record.event, in: &recorded) { $0.record(change) }
        }
        try await settle(&recorded, at: scope)
        throw DeviceCalendarFailure.unknownPlace
      }
    }

    var (held, saved, calendars, _) = try await self.held(
      invitation, in: recorded, named: mail.names, at: scope)
    let known = Self.known(invitation, in: saved)
    // Also for an event whose calendar account is turned off, because the message can have left the
    // Inbox once that is back.
    if known.age == .newer, known.live, mail.counts,
      let place = try await apply(mail, to: known.records, in: calendars, among: &saved, at: scope)
    {
      return place
    }
    // Also while nothing tells where the event is, for the same reason.
    try await renew(known, by: mail, among: &saved, at: scope)
    let place = try held.get()
    guard !known.records.isEmpty else { return place ?? none }
    let event: Update.Event? = known.records.lazy.compactMap { record in
      calendars[record.event].map {
        Update.Event(calendar: $0, id: record.event, meeting: record.meeting(for: invitation))
      }
    }.first
    switch known.age {
    case .older:
      // The meeting was cancelled or deleted after this version, so this one is not offered.
      guard known.live, let event else { return .cancelled }
      // The calendar does not have the newer one yet.
      guard
        !known.records.contains(where: {
          ($0.change($0.meeting(for: invitation)) ?? $0.change(nil))?.pending == true
        })
      else { throw DeviceCalendarFailure.unknownPlace }
      return .update(.older(event))
    case .same:
      guard mail.fromOrganizer, !mail.refused else {
        return invitation.cancelled ? .cancelled : place ?? none
      }
      // Two versions that nothing tells apart. The calendar can have another time than this one.
      guard known.records.allSatisfy({ $0.agrees(with: invitation) }) else {
        throw DeviceCalendarFailure.unknownPlace
      }
      if invitation.cancelled { return Self.removal(of: invitation, in: known.records) }
      // An older version of the app did not record what the calendar had.
      let changed = known.records.filter { record in
        record.change(record.meeting(for: invitation)).map { $0.was != nil || record.added == nil }
          == true
      }
      if !known.live, !changed.isEmpty { return await deletion(of: invitation, in: changed) }
      guard let event,
        let change = known.records.lazy.compactMap({
          $0.change($0.meeting(for: invitation))
        }).first, let was = change.was, change.event?.sameTime(as: was) == false
      else { return place ?? none }
      return .update(.moved(event, was: was, offline: change.offline == true))
    case .newer: break
    }

    // Such a message changes no calendar, and nothing on the card says that it did.
    guard !mail.refused, !invitation.unclearStamp else { throw DeviceCalendarFailure.unknownPlace }
    guard mail.fromOrganizer else {
      return event.map { .update(.stranger($0, sender: mail.sender)) } ?? none
    }
    guard !known.live else { throw DeviceCalendarFailure.unknownPlace }
    // An interrupted cancellation had removed the event before this could be recorded.
    if invitation.cancelled {
      let interrupted = known.records.filter {
        $0.change($0.meeting(for: invitation))?.pending == true
      }
      guard !interrupted.isEmpty else { return .cancelled }
      for record in interrupted { finish(record, for: invitation, among: &saved) }
      try await settle(&saved, at: scope)
      return Self.removal(of: invitation, in: interrupted)
    }
    return await deletion(of: invitation, in: known.records)
  }

  /// A copy of the version that the calendar has keeps out what was written before that copy.
  private func renew(
    _ known: Known, by mail: Mail, among saved: inout [String: Saved], at scope: MailboxScope
  ) async throws {
    let invitation = mail.invitation
    guard known.age == .same, mail.counts,
      known.records.allSatisfy({ $0.agrees(with: invitation) })
    else { return }
    for record in known.records { Self.each(record.event, in: &saved) { $0.renew(invitation) } }
    try await settle(&saved, at: scope)
  }

  /// What became of a meeting that is in no calendar anymore.
  private func deletion(
    of invitation: Invitation, in records: [InvitationEvent]
  ) async -> Place {
    for record in records {
      let meeting = record.meeting(for: invitation)
      // The organizer cancelled this one earlier, so the person deleted nothing.
      if (record.change(meeting) ?? record.change(nil)).map({
        $0.event == nil && $0.unclear != true
      }) == true {
        return .nowhere
      }
      let was = record.current(meeting)
      // As far as is known, the series never had this meeting.
      if meeting != nil, was == nil { return .nowhere }
      if let calendar = record.calendar, await !device.has(record.event.calendar) {
        return .update(.calendarGone(calendar, was: was))
      }
      return .update(.deleted(was: was))
    }
    return .nowhere
  }

  private typealias Known = (records: [InvitationEvent], live: Bool, age: InvitationEvent.Age)

  /// What the mailboxes recorded of the meeting, those first that a calendar still has. Only the
  /// newest version counts, but every event that is still there must get it.
  private static func known(_ invitation: Invitation, in saved: [String: Saved])
    -> Known
  {
    let all = saved.sorted { $0.key < $1.key }.flatMap(\.value.records)
      .filter { $0.concerns(invitation) }
    // Meetings that were added alone have their own versions, also when the series is cancelled.
    let meetings = Set(all.map { invitation.recurrence ?? $0.recurrence })
    let known: [Known] = meetings.sorted { $0 ?? 0 < $1 ?? 0 }.map { meeting in
      let own = all.filter {
        invitation.recurrence != nil || $0.recurrence == nil || $0.recurrence == meeting
      }
      let live = own.filter { $0.has(invitation) }
      let records = live.isEmpty ? own : live
      let ages = records.map { $0.age(of: invitation) }
      let order: [InvitationEvent.Age] =
        live.isEmpty ? [.older, .same, .newer] : [.older, .newer, .same]
      let age = order.first(where: ages.contains) ?? .newer
      return (records.filter { $0.age(of: invitation) == age }, !live.isEmpty, age)
    }
    // What this version is to change comes first, then what it changed.
    let order: [(live: Bool, age: InvitationEvent.Age)] = [
      (true, .newer), (true, .same), (false, .same), (false, .newer), (true, .older),
      (false, .older),
    ]
    for (live, age) in order {
      let records = known.filter { $0.live == live && $0.age == age }.flatMap(\.records)
      if !records.isEmpty { return (records, live, age) }
    }
    return ([], false, .newer)
  }

  /// What waits in the calendars' stead is not made once another version contradicts it.
  @discardableResult
  private static func holdBack(_ mail: Mail, in saved: inout [String: Saved]) -> Bool {
    let invitation = mail.invitation
    let records = saved.values.flatMap(\.records).filter {
      $0.concerns(invitation) && $0.contradicts(invitation)
    }
    for record in records {
      each(record.event, in: &saved) { $0.holdBack(record.meeting(for: invitation)) }
    }
    return !records.isEmpty
  }

  /// Records that nothing tells which of these versions of a meeting is the last one, so that opening
  /// one of them does not make it either.
  private func holdBack(_ mails: [Mail], at scope: MailboxScope) async throws {
    guard let mail = mails.first(where: { !$0.invitation.cancelled }) ?? mails.first else { return }
    let invitation = mail.invitation
    var saved = try await read(scope)
    for record in saved.values.flatMap(\.records)
    where record.concerns(invitation) && record.has(invitation)
      && mails.contains(where: { record.age(of: $0.invitation) == .newer })
    {
      var change = Self.change(of: record, by: mail, held: true)
      guard !record.lacks(change) else { continue }
      change.unclear = true
      Self.each(record.event, in: &saved) { $0.record(change) }
    }
    try await settle(&saved, at: scope)
  }

  private static func removal(of invitation: Invitation, in records: [InvitationEvent]) -> Place {
    for record in records {
      guard let change = record.change(record.meeting(for: invitation)), change.event == nil,
        change.unclear != true, let calendar = record.calendar
      else { continue }
      return .update(.removed(calendar: calendar))
    }
    return .cancelled
  }

  private static func change(of record: InvitationEvent, by mail: Mail, held: Bool)
    -> InvitationChange
  {
    let invitation = mail.invitation, meeting = record.meeting(for: invitation)
    let event = invitation.cancelled ? nil : record.wanted(invitation)
    var earlier = record.change(meeting).flatMap { $0.pending == true ? $0 : nil }
    let wasHeld = earlier?.held == true
    if !held { earlier?.held = nil }
    // Also for a copy that was written before it.
    if let earlier, earlier.event == event, earlier.sequence == invitation.sequence,
      invitation.stamp ?? 0 <= earlier.stamp ?? 0
    {
      return earlier
    }
    var tried = earlier?.tried ?? []
    if !wasHeld, let event = earlier?.event, !tried.contains(event) { tried.append(event) }
    return InvitationChange(
      meeting: meeting, sequence: invitation.sequence, stamp: invitation.stamp, event: event,
      was: record.current(meeting), pending: true, tried: tried.isEmpty ? nil : tried,
      held: held ? true : nil, offline: mail.offline ? true : nil)
  }

  /// Makes a change that is recorded. Returns where the event is, or nil once it is cancelled.
  private func make(
    _ change: InvitationChange, to record: InvitationEvent, among saved: inout [String: Saved],
    at scope: MailboxScope
  ) async throws -> DeviceEvent.Found? {
    do { return try await save(change, to: record, among: &saved, at: scope) } catch let error
      as DeviceCalendarFailure
    {
      if [.calendarUnavailable, .accessOff, .notSaved].contains(error) {
        // Nothing was saved now, so the person can still delete meetings before the next try.
        var unmade = change
        // These calendars refused it before they saved anything. An earlier try can have saved it.
        if error != .notSaved, record.change(change.meeting) != change { unmade.held = true }
        Self.each(record.event, in: &saved) { $0.record(unmade) }
        try? await settle(&saved, at: scope)
      }
      throw error
    }
  }

  private func save(
    _ change: InvitationChange, to record: InvitationEvent, among saved: inout [String: Saved],
    at scope: MailboxScope
  ) async throws -> DeviceEvent.Found? {
    var found: DeviceEvent.Found?
    var alone: Set<Double> = []
    if let event = change.event {
      var lost = Set(record.lost ?? [])
      if change.meeting == nil, change.checked != true,
        change.was?.starts != nil || event.starts != nil
      {
        let now = try await device.lost(
          record.event, from: change.was, tried: change.tried ?? [], to: event)
        lost.formUnion(now)
        var checked = change
        checked.checked = true
        Self.each(record.event, in: &saved) {
          if !lost.isEmpty { $0.lost = lost.sorted() }
          $0.record(checked)
        }
        try await settle(&saved, at: scope)
      }
      if change.meeting == nil, let starts = event.starts {
        // A series that got longer can have meetings that were added on their own. One that the
        // person deleted does not come back, unless the series already had it.
        let had = Set([record.added, change.was].compactMap { $0?.starts }.joined())
        let others = saved.values.flatMap(\.records).filter {
          $0.uid == record.uid && $0.organizer.lowercased() == record.organizer.lowercased()
        }
        alone = Set(
          others.filter { other in
            other.gone != true
              || !had.isEmpty && other.recurrence.map { !had.contains($0) } == true
          }.compactMap(\.recurrence)
        ).union(lost.compactMap { event.start(after: $0, in: change.was ?? event) })
          .intersection(starts)
      }
      found = try await device.update(
        record.event, meeting: change.meeting, from: change.was, tried: change.tried ?? [],
        to: event.leavingOut(alone))
      // The person deleted it just now. The next read says so.
      guard found != nil else { throw DeviceCalendarFailure.unknownPlace }
    } else if try await !device.cancel(record.event, meeting: change.meeting),
      unverified.contains(record.event.local)
    {
      throw DeviceCalendarFailure.unknownPlace
    }
    var made = change
    (made.pending, made.tried, made.held, made.checked) = (nil, nil, nil, nil)
    Self.each(record.event, in: &saved) {
      $0.record(made)
      if let found {
        $0.event = found.event
        $0.calendar = found.calendar.title
        if !alone.isEmpty { $0.missing = alone.union($0.missing ?? []).sorted() }
      } else if let meeting = change.meeting {
        $0.missing = Set(($0.missing ?? []) + [meeting]).sorted()
      } else {
        $0.gone = true
      }
    }
    // The change is made. What cannot be recorded now stays pending.
    try? await settle(&saved, at: scope)
    return found
  }

  /// Records a change that a calendar is asked to save next.
  private func record(
    _ change: InvitationChange, of event: DeviceEvent.ID, among saved: inout [String: Saved],
    at scope: MailboxScope
  ) async throws {
    let before = saved
    Self.each(event, in: &saved) { $0.record(change) }
    do { try await settle(&saved, at: scope) } catch {
      // The calendar was not changed, so the record must not say later that it may have been.
      // Some mailboxes can have written it before another one failed.
      for (mailbox, now) in before {
        pending[mailbox] =
          now.records == saved[mailbox]?.written ? nil : (now.files, now.records)
      }
      throw error
    }
  }

  /// Changes the events as the organizer did. The change is recorded first, so that one that is
  /// interrupted is made once more and is not taken for something that the person did. Nil when the
  /// calendar accounts of all of them are turned off.
  private func apply(
    _ mail: Mail, to records: [InvitationEvent],
    in calendars: [DeviceEvent.ID: DeviceCalendar], among saved: inout [String: Saved],
    at scope: MailboxScope
  ) async throws -> Place? {
    var place: Place = .cancelled
    var unsaved: Place?
    var missed = false
    var changed: Set<DeviceEvent.ID> = []
    for record in records where changed.insert(record.event).inserted {
      let change = Self.change(of: record, by: mail, held: calendars[record.event] == nil)
      let (meeting, was) = (change.meeting, change.was)
      if calendars[record.event] == nil, record.lacks(change) {
        missed = true
        continue
      }
      try await self.record(change, of: record.event, among: &saved, at: scope)
      // The account of this one is turned off. Its change is made once it is back.
      guard let calendar = calendars[record.event] else {
        missed = true
        continue
      }
      let found: DeviceEvent.Found?
      do { found = try await make(change, to: record, among: &saved, at: scope) } catch let error
        as DeviceCalendarFailure
      {
        guard let was, [.calendarUnavailable, .notSaved].contains(error) else { throw error }
        unsaved = .update(
          .unsaved(.init(calendar: calendar, id: record.event, meeting: meeting), was: was))
        continue
      }
      guard let found else {
        place = record.calendar.map { .update(.removed(calendar: $0)) } ?? .cancelled
        continue
      }
      if let was, change.event?.sameTime(as: was) == false {
        place = .update(
          .moved(
            .init(calendar: found.calendar, id: found.event, meeting: meeting), was: was,
            offline: mail.offline))
      } else {
        place = .added(
          to: found.calendar, event: found.event, meeting: meeting,
          here: !Set(record.message).isDisjoint(with: mail.names))
      }
    }
    if let unsaved { return unsaved }
    return !missed || calendars.keys.contains(where: changed.contains) ? place : nil
  }

  private func finish(
    _ record: InvitationEvent, for invitation: Invitation, among saved: inout [String: Saved]
  ) {
    guard var change = record.change(record.meeting(for: invitation)) else { return }
    change.pending = nil
    Self.each(record.event, in: &saved) { $0.record(change) }
  }

  /// Every mailbox that recorded the event learns what became of it.
  private static func each(
    _ event: DeviceEvent.ID, in saved: inout [String: Saved],
    _ change: (inout InvitationEvent) -> Void
  ) {
    for (mailbox, records) in saved.mapValues(\.records) {
      for index in records.indices where records[index].event == event {
        if var record = saved[mailbox]?.records[index] {
          change(&record)
          saved[mailbox]?.records[index] = record
        }
      }
    }
  }

  /// Adds the invitation once, also when another window, mailbox or copy has added it since the
  /// person was asked. Adds nothing when `check` throws, which runs at least twice before the event is saved.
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
    let scope = context.scope
    let names = Self.names(reader, at: context)
    let (held, records, calendars, told) = try await self.held(invitation, named: names, at: scope)
    if let place = try held.get() { return place }
    // The organizer cancelled it, or the person deleted a newer version of it.
    let known = Self.known(invitation, in: records)
    guard known.records.isEmpty || known.age != .older else { return .cancelled }
    let target = await device.calendars().all.first { $0.id == calendar }?.title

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
    let own = records[mailbox] ?? Saved()
    let meeting = DeviceEvent(
      title: title, location: invitation.location, start: invitation.start, end: invitation.end,
      timeZone: invitation.timeZone, lastStart: invitation.weeklyStarts?.last)
    @Sendable func new(_ event: DeviceEvent.ID) -> InvitationEvent {
      InvitationEvent(
        uid: invitation.uid, organizer: invitation.organizer, sequence: invitation.sequence,
        recurrence: invitation.recurrence, message: names, event: event, stamp: invitation.stamp,
        added: meeting, calendar: target, searched: context.row.message.receivedAt)
    }
    // Until a calendar has the event, its record must not say later that one may have it.
    pending[mailbox] = (own.files, own.records)
    let earlier = Self.shared(records, by: invitation)
    let missed = unverified
    let event: DeviceEvent.ID
    let revision: Int
    do {
      (event, revision) = try await device.add(
        DeviceEvent(
          title: title, location: invitation.location, start: invitation.start,
          end: invitation.end, timeZone: invitation.timeZone,
          lastStart: invitation.weeklyStarts?.last, skipped: skipped),
        to: calendar,
        record: { event in
          let revision = try await put(
            own.records + [new(event)], of: mailbox, replacing: own, at: scope)
          // The mailbox can have been removed meanwhile, and the files that were missing can show
          // another meeting. The person can open another message during the checks.
          try await reader.requireCurrent()
          // Again for what changed during the first check, which can wait for a mail server. The read
          // after a check can wait too, and only tells by `mail` that an answer may be newer.
          var mail: [String]?
          for left in (0..<5).reversed() {
            try await check()
            // A mailbox that added the meeting can have joined the Mail Profile.
            let now = try await read(scope)
            guard Self.shared(now, by: invitation) == earlier else { throw Changed(found: [:]) }
            if let mail, mail == now[mailbox]?.mail { break }
            guard left > 0 else { throw DeviceCalendarFailure.notSaved }
            mail = now[mailbox]?.mail
          }
          try await reader.requireOpen()
          guard reader.keepsInvitation else { throw DeviceCalendarFailure.notSaved }
          return revision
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
      guard let changed = error as? Changed else {
        if var saved = try? await read(scope) { try? await settle(&saved, at: scope) }
        throw error
      }
      for case (let event, .found) in changed.found { unverified.remove(event.local) }
      // Also for a mailbox that leaves the Mail Profile before it can record this.
      var saved = records
      let (told, _) = Self.update(
        &saved, for: invitation, found: changed.found, open: mailbox)
      for (mailbox, now) in saved where now.records != records[mailbox]?.records {
        pending[mailbox] = (now.files, now.records)
      }
      // The meeting can be in a calendar after all.
      guard
        let place = try await self.held(
          invitation, named: names, at: scope, after: told
        ).place.get()
      else { throw DeviceCalendarFailure.notSaved }
      return place
    }
    var written = own
    written.revision = revision
    var added = new(event)
    unverified.insert(event.local)
    // Only what the calendar did leave out. It can have kept a meeting that it was told to remove.
    for start in skipped.sorted()
    where await follow(&added, for: invitation, meeting: start)?.has == false {
      added.missing = (added.missing ?? []) + [start]
    }
    do {
      written = try await write(
        own.records + [added], of: mailbox, replacing: written, at: scope)
    } catch {
      // The mailbox was removed with its records, so the next copy would add the meeting again.
      // `added` can name a copy by now, which is not this addition's to remove.
      if (try? await device.remove(event)) != nil {
        unverified.remove(event.local)
        pending[mailbox] = (own.files, own.records)
        if var saved = try? await read(scope) { try? await settle(&saved, at: scope) }
        throw error
      }
    }
    let recorded = added
    let found = await follow(&added, for: invitation)
    if added != recorded || pending[mailbox] != nil {
      _ = try? await write(
        own.records + [added], of: mailbox, replacing: written, at: scope)
    }
    guard let found else { throw Unverified() }
    return .added(to: found.calendar, event: found.event, meeting: nil, here: true)
  }

  private static func names(_ reader: MessageReader, at context: MessageReader.Context) -> [String]
  {
    [context.row.message.id, reader.messageID].compactMap(\.self)
  }

  /// What a mailbox is to record, and what it has written of that.
  private struct Saved {
    var files: UUID?
    var mail: [String] = []
    var revision = 0
    var records: [InvitationEvent] = []
    var written: [InvitationEvent] = []
  }

  /// What each mailbox recorded of the invitation.
  private static func shared(
    _ saved: [String: Saved], by invitation: Invitation
  ) -> [String: [InvitationEvent]] {
    saved.mapValues { $0.records.filter { $0.shares(invitation) } }.filter { !$0.value.isEmpty }
  }

  /// The records of the Mail Profile that has the message.
  private func read(_ scope: MailboxScope) async throws -> [String: Saved] {
    var saved = try await store.invitationEvents(beside: scope).mapValues { saved in
      let records = try saved.document.map {
        try decodeDraftValue([InvitationEvent].self, Data($0.utf8))
      }
      return Saved(
        files: saved.files, mail: saved.mail, revision: saved.revision, records: records ?? [],
        written: records ?? [])
    }
    let open = scope.connection.id.rawValue
    saved[open] = saved[open] ?? Saved()
    for (mailbox, now) in saved {
      // A mailbox that was removed and connected again starts over, maybe in another Mail Profile.
      guard let pending = pending[mailbox], pending.files == now.files else { continue }
      saved[mailbox]?.records = pending.records
    }
    return saved
  }

  /// Writes what the mailboxes are to record. What fails stays pending.
  private func settle(
    _ saved: inout [String: Saved], at scope: MailboxScope
  ) async throws {
    for (mailbox, now) in saved {
      pending[mailbox] = now.records == now.written ? nil : (now.files, now.records)
    }
    for (mailbox, now) in saved where now.records != now.written {
      saved[mailbox] = try await write(now.records, of: mailbox, replacing: now, at: scope)
    }
  }

  private func write(
    _ records: [InvitationEvent], of mailbox: String, replacing saved: Saved,
    at scope: MailboxScope
  ) async throws -> Saved {
    pending[mailbox] = (saved.files, records)
    let revision = try await put(records, of: mailbox, replacing: saved, at: scope)
    pending[mailbox] = nil
    var saved = saved
    (saved.revision, saved.records, saved.written) = (revision, records, records)
    return saved
  }

  private func put(
    _ records: [InvitationEvent], of mailbox: String, replacing saved: Saved,
    at scope: MailboxScope
  ) async throws -> Int {
    try await store.saveInvitationEvents(
      String(decoding: try JSONEncoder().encode(records), as: UTF8.self),
      of: mailbox, files: saved.files, beside: scope, expected: saved.revision)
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
  /// can be removed. Throws when that cannot be recorded, so that no card relies on it. `place` fails
  /// when nothing tells where the meeting is. One lookup
  /// of each event decides all of this, because the next one can tell something else. `calendars`
  /// has those with the invitation's meeting or one meeting of its series, and `told` what the
  /// lookups told, by the names that the events have now.
  private func held(
    _ invitation: Invitation, in recorded: [String: Saved]? = nil, named names: [String],
    at scope: MailboxScope, after earlier: Found = [:]
  ) async throws -> (
    place: Result<Place?, any Error>, records: [String: Saved],
    calendars: [DeviceEvent.ID: DeviceCalendar],
    told: Found
  ) {
    var saved: [String: Saved]
    if let recorded { saved = recorded } else { saved = try await read(scope) }
    let open = scope.connection.id.rawValue
    let found = await look(
      for: invitation, in: saved.values.flatMap(\.records).filter { $0.shares(invitation) },
      after: earlier)
    let (told, calendars) = Self.update(&saved, for: invitation, found: found, open: open)
    try await settle(&saved, at: scope)
    let place = Result {
      try self.place(of: invitation, named: names, in: open, among: saved, calendars)
    }
    return (place, saved, calendars, told)
  }

  /// The records with the events of this meeting as they were `found`, and copies of what the other
  /// mailboxes added in the `open` one. Returns what that tells by the names that the events have now,
  /// and where the events with this meeting are.
  private static func update(
    _ saved: inout [String: Saved], for invitation: Invitation, found: Found, open: String
  ) -> (told: Found, calendars: [DeviceEvent.ID: DeviceCalendar]) {
    func name(_ record: InvitationEvent) -> DeviceEvent.ID {
      if case .found(let place) = found[record.event] { place.event } else { record.event }
    }
    // Another mailbox can know the event by an older name that tells more.
    var told: Found = [:]
    for record in saved.values.flatMap(\.records) where record.shares(invitation) {
      switch (found[record.event] ?? .unknown, told[name(record)]) {
      case (.unknown, .some), (.gone, .found): break
      case (let lookup, _): told[name(record)] = lookup
      }
    }
    for (mailbox, records) in saved.mapValues(\.records) {
      for (index, record) in records.enumerated() where record.shares(invitation) {
        switch told[name(record)] {
        case .found(let place):
          saved[mailbox]?.records[index] = updated(record, for: invitation, found: place)
        case .gone: saved[mailbox]?.records[index] = updated(record, for: invitation, found: nil)
        case .unknown, nil: break
        }
      }
    }
    var calendars: [DeviceEvent.ID: DeviceCalendar] = [:]
    for records in saved.values.map(\.records) {
      for record in records where record.shares(invitation) {
        // The mailbox of another meeting learns nothing of this one.
        guard case .found(let place) = told[record.event], place.has,
          record.concerns(invitation)
            || record.recurrence.map({ invitation.weeklyStarts?.contains($0) == true }) == true
        else { continue }
        calendars[record.event] = place.calendar
        guard saved[open]?.records.contains(where: { $0.event == record.event }) != true
        else { continue }
        // The message is not in the open mailbox.
        var copy = record
        copy.message = []
        // Its changes can be in this mailbox, before those that the other one was searched for.
        copy.searched = nil
        saved[open]?.records.append(copy)
      }
    }
    return (told, calendars)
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
    // Another copy of a series can have the meetings that this one did not.
    if found.event.local != record.event.local { record.missing = nil }
    (record.event, record.gone, record.calendar) = (found.event, nil, found.calendar.title)
    if record.recurrence == nil, let meeting = invitation.recurrence {
      var missing = Set(record.missing ?? [])
      if found.has { missing.remove(meeting) } else { missing.insert(meeting) }
      record.missing = missing.isEmpty ? nil : missing.sorted()
    }
    return record
  }

  private func place(
    of invitation: Invitation, named names: [String], in open: String, among saved: [String: Saved],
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
