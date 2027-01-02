import Foundation
import MailContent
import MailDomain

// Same revision fields in the mailbox's responses and in an IMAP Outbox row.
public struct InvitationRecord: Codable, Equatable, Sendable {
  public let uid: String
  public let sequence: Int
  public let recurrence: Double?
  // The Expo and React Native apps saved this time as `recurrence` before `zoned` marked the
  // records whose times are right.
  var recurrenceWallClock: Double?
  var zoned: Bool?
  public let choice: InvitationChoice
  public let start, end: MeetingTime?
  public let message: String?
  public internal(set) var summary: String?
  var kind, boundary: String?
  /// When the provider confirmed it, a mail server accepted it or its copy was found in Sent.
  public internal(set) var at: Double?
  /// When the mail server accepted it, if that is known. Such a time ends in half a millisecond:
  /// other apps and older builds saved the time of either in `at`, and older Swift builds refuse a
  /// record with a field they do not know.
  public var acceptedAt: Double? {
    at.flatMap { $0.truncatingRemainder(dividingBy: 1) == 0.5 ? $0 : nil }
  }
  var sent: Bool { kind == "sent" }

  func matches(_ invitation: Invitation, in message: String) -> Bool {
    sameMeeting(as: invitation.answer(choice, in: message))
  }

  /// Whether both answer the same meeting, in any revision of it.
  func sameMeeting(as other: Self) -> Bool {
    guard uid == other.uid else { return false }
    if zoned == true, other.zoned == true { return recurrence == other.recurrence }
    // Swift builds without the mark saved the right time. Only the message tells their records
    // from misread ones.
    return message != nil && message == other.message
      || (recurrenceWallClock ?? recurrence) == (other.recurrenceWallClock ?? other.recurrence)
  }

  func confirmed(_ time: Double, accepted: Bool = false) -> Self {
    var copy = self
    copy.summary = nil
    copy.kind = "sent"
    copy.boundary = nil
    copy.at = accepted ? time.rounded(.down) + 0.5 : time
    return copy
  }
}

extension Invitation {
  func answer(_ choice: InvitationChoice, in message: String) -> InvitationRecord {
    InvitationRecord(
      uid: uid, sequence: sequence, recurrence: recurrence,
      recurrenceWallClock: recurrenceWallClock, zoned: true, choice: choice, start: start,
      end: end, message: message)
  }
}

public enum InvitationStatus: Sendable, Equatable {
  case unavailable, receiveOnly, unanswered, pending(OutboxEntry)
  case sent(InvitationRecord), unknown(InvitationRecord), older(InvitationRecord), updated(
    InvitationRecord)
  /// Unknown delivery of a response that may answer another meeting with the same UID. It can be
  /// checked, but not repeated from this invitation.
  case unknownElsewhere(InvitationRecord)
}

extension MailboxScope.Connection {
  /// The key of an answered message in `LiveRequests.organizers`.
  func answered(_ message: String) -> [String] { [id.rawValue, epoch ?? "legacy", message] }
}

extension MailboxStore {
  func invitationHistory(locally: Bool = false) async throws -> (
    MailboxDocument, [InvitationRecord]
  ) {
    let base = try await locally ? readLocally() : read()
    guard base.revision.scope == scope, let text = base.document,
      let fields = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      fields["version"] as? Int == 1
    else { throw MailboxFailure.invalidated }
    guard let values = fields["responses"] else { return (base, []) }
    guard values is [Any] else { throw MailboxFailure.unavailable }
    let records = try decodeDraftValue(
      [InvitationRecord].self, JSONSerialization.data(withJSONObject: values))
    guard
      records.allSatisfy({ record in
        record.summary == nil
          && (record.sent && record.at != nil && record.boundary == nil
            || record.kind == "unknown" && record.at == nil && record.boundary != nil)
      })
    else { throw MailboxFailure.unavailable }
    return (base, records)
  }

  // A stale answer cannot replace a newer choice. Unrelated mailbox commits can be retried. The
  // answers in `others` stay beside this one.
  @discardableResult
  func saveResponse(
    _ next: InvitationRecord?, replacing previous: InvitationRecord?, revision: InvitationRecord,
    beside others: [InvitationRecord] = [], expected: Int? = nil
  ) async throws -> (base: Int, saved: Int) {
    for attempt in 0...2 {
      let (base, records) = try await invitationHistory()
      guard expected == nil || expected == base.revision.number else {
        throw MailboxFailure.invalidated
      }
      guard !base.cacheOnly, let text = base.document,
        var fields = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
      else { throw MailboxFailure.unavailable }
      let series = records.filter { $0.sameMeeting(as: revision) }
      let current = series.first { $0.sequence == revision.sequence && !others.contains($0) }
      guard current == previous,
        next?.kind != "unknown" || !series.contains(where: { $0.sequence > revision.sequence })
      else { throw DraftFailure.stale }
      var updated = records.filter { $0 != previous }
      if let next { updated.insert(next, at: 0) }
      fields["responses"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(updated))
      let value = String(
        decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
      do {
        let saved = try await commit(document: value, expectedRevision: base.revision)
        return (base.revision.number, saved.number)
      } catch MailboxFailure.conflict where attempt < 2 { continue }
    }
    throw MailboxFailure.conflict
  }
}

extension OutboxProcessor {
  func sender(for context: MessageReader.Context) throws -> DeliveryMailbox {
    let sender = try mailbox(of: context)
    guard sender.access != .authorizationRequired else { throw DeliveryFailure.authorization }
    return sender
  }

  private func mailbox(of context: MessageReader.Context) throws -> DeliveryMailbox {
    let scope = context.scope
    guard scope.account.id == vault.accountID,
      try vault.profile(scope.connection.id) == context.profile,
      let sender = try vault.sender(scope.connection.id),
      sender.epoch == (scope.connection.epoch ?? "legacy"),
      sender.generation == scope.generation
    else { throw DeliveryFailure.mailbox }
    return sender
  }

  public func deliveryProvider(_ reader: MessageReader) -> DeliveryProvider? {
    reader.context.flatMap { try? vault.sender($0.scope.connection.id) }?.provider
  }

  public func invitationStatus(_ reader: MessageReader) async throws -> InvitationStatus {
    guard let context = reader.context, let event = reader.invitation, !event.cancelled,
      !event.ambiguous
    else { return .unavailable }
    if try vault.sender(context.scope.connection.id) == nil {
      try await reader.requireCurrent()
      // Settings cannot help an address that was not invited.
      return event.invites(try vault.receivingAddress(context.scope)) ? .receiveOnly : .unavailable
    }
    let sender: DeliveryMailbox
    do { sender = try mailbox(of: context) } catch {
      try await reader.requireCurrent()
      throw error
    }
    let status = try await recordedStatus(event, in: context, from: sender)
    // What may have left stays true when the mailbox needs signing in or the message moved.
    switch status {
    case .unknown, .unknownElsewhere, .older: return status
    case .pending(let entry) where entry.state != .failed: return status
    case .sent, .pending: break
    default: try await reader.requireCurrent()
    }
    guard sender.access != .authorizationRequired || status == .unavailable else {
      throw DeliveryFailure.authorization
    }
    return status
  }

  /// Whether a newer version of the meeting was answered. Throws when that cannot be told now.
  public func answeredNewer(_ reader: MessageReader) async throws -> Bool {
    guard let context = reader.context, let event = reader.invitation else { return false }
    // A response is saved before it leaves the Outbox, so the Outbox is read first.
    if let sender = try vault.sender(context.scope.connection.id),
      newer(than: event, in: try await waiting(event, in: context, from: sender)) != nil
    {
      return true
    }
    return try await latestAnswer(
      to: event, in: context, after: event.sequence, forCalendar: true) != nil
  }

  /// The responses to the meeting that the Outbox keeps.
  private func waiting(
    _ event: Invitation, in context: MessageReader.Context, from sender: DeliveryMailbox
  ) async throws -> [OutboxEntry] {
    guard sender.provider == .imap else { return [] }
    return try await list(profile: context.profile).filter {
      $0.draft.connection == sender.connection && $0.epoch == sender.epoch
        && $0.invitation?.matches(event, in: context.row.message.id) == true
        && $0.answers(organizer: event.organizer)
    }
  }

  private func newer(than event: Invitation, in waiting: [OutboxEntry]) -> InvitationRecord? {
    waiting.filter { $0.state != .failed }.compactMap(\.invitation)
      .filter { $0.sequence > event.sequence }.max { $0.sequence < $1.sequence }
  }

  private func recordedStatus(
    _ event: Invitation, in context: MessageReader.Context, from sender: DeliveryMailbox
  ) async throws -> InvitationStatus {
    guard event.invites(sender.address) else { return .unavailable }
    let latest = try await latestAnswer(to: event, in: context)
    if let latest, latest.sequence > event.sequence { return .older(latest) }
    let entries = try await waiting(event, in: context, from: sender)
    if let newer = newer(than: event, in: entries) { return .older(newer) }
    if let pending = entries.last(where: { $0.invitation?.sequence == event.sequence }) {
      return .pending(shown(pending))
    }
    guard let latest else { return .unanswered }
    if latest.sequence == event.sequence {
      if latest.sent { return .sent(latest) }
      return await answers(latest, event, in: context)
        ? .unknown(latest) : .unknownElsewhere(latest)
    }
    // An older build may have misread a time without the `zoned` mark; an all-day time names no zone.
    if latest.sent, let start = latest.start, latest.zoned == true || start.allDay,
      start != event.start || latest.end != event.end
    {
      return .updated(latest)
    }
    return .unanswered
  }

  /// The latest saved answer to the meeting. IMAP keeps one for each organizer with the same UID,
  /// and an answer whose organizer is not known counts only without one that is this meeting's.
  /// One to an earlier invitation does not count while nothing can tell its organizer.
  /// `forCalendar` also tells them apart where the mailbox keeps one answer for all of them. It asks
  /// the backend nothing, because every change of the device's calendars looks again.
  private func latestAnswer(
    to event: Invitation, in context: MessageReader.Context, after sequence: Int = -1,
    forCalendar: Bool = false
  ) async throws -> InvitationRecord? {
    let message = context.row.message.id, mailbox = context.worker.mailbox
    var left = try await mailbox.invitationHistory(locally: forCalendar).1.filter {
      $0.sequence > sequence && $0.matches(event, in: message)
    }
    while let sequence = left.map(\.sequence).max() {
      var unproven: InvitationRecord?
      for record in left where record.sequence == sequence {
        if record.message == message || !forCalendar && context.row.imap == nil { return record }
        let organizer: String?
        do { organizer = try await self.organizer(of: record, in: mailbox) } catch let failure
          as MailboxFailure
          where sequence < event.sequence && [.unavailable, .invalidated].contains(failure)
        { continue }
        if organizer?.lowercased() == event.organizer.lowercased() { return record }
        if organizer == nil, unproven == nil { unproven = record }
      }
      if let unproven { return unproven }
      left.removeAll { $0.sequence == sequence }
    }
    return nil
  }

  /// Whose meeting a saved answer is about. The record does not say, but the message it answered
  /// does. Nil once that message or its folder is gone. Throws when it cannot be told now.
  func organizer(
    of record: InvitationRecord, in mailbox: any MailboxStore
  ) async throws -> String? {
    guard let message = record.message else { return nil }
    let key = mailbox.scope.connection.answered(message)
    if let known = live.organizers[key] { return known }
    // A change of the calendars can ask again during the download, which then serves both.
    let live = live, reading = key + [mailbox.scope.generation]
    if let work = live.readingOrganizers[reading], work.join() { return try await work.value() }
    let work = SharedWork(
      Task { try await readOrganizer(of: message, in: mailbox, for: key) })
    live.readingOrganizers[reading] = work
    defer { if live.readingOrganizers[reading] === work { live.readingOrganizers[reading] = nil } }
    return try await work.value()
  }

  private func readOrganizer(
    of message: String, in mailbox: any MailboxStore, for key: [String]
  ) async throws -> String? {
    // Asks the backend nothing. Every change of the device's calendars can come here.
    var calendar = CachedBody.decode(
      try await (mailbox as? any MailExportSource)?.exportBody(id: message), id: message)?.calendar
    if calendar == nil {
      guard let store = mailbox as? any IMAPBodyStore,
        let id = IMAPMessageID(message, scope: mailbox.scope)
      else { return nil }
      let source = try await store.source()
      do {
        calendar = try await BodyReads.shared.load(mailbox.scope) {
          try await MessageReader.read(id, from: source).calendar()
        }
      } catch let failure as MailboxFailure {
        switch failure {
        case .invalidated: try await source.validate()
        case .unavailable:
          // The server refuses to open a folder that was renamed or deleted.
          let listing = try await IMAPReader(transport: store).session { try await $0.listing() }
          var budget = 1 << 24
          guard listing.folders.contains(where: { $0.name == "INBOX" }),
            !listing.retains(id.folder, budget: &budget)
          else { throw failure }
        default: throw failure
        }
        remember(organizer: nil, as: key, in: mailbox.scope)
        return nil
      }
    }
    guard let organizer = calendar.flatMap(Invitation.organizer) else {
      throw MailboxFailure.unavailable
    }
    remember(organizer: organizer, as: key, in: mailbox.scope)
    return organizer
  }

  /// An answer can arrive after its mailbox was removed.
  func remember(organizer: String?, as key: [String], in scope: MailboxScope) {
    guard (try? vault.sender(scope.connection.id)) != nil else { return }
    live.organizers[key] = .some(organizer)
  }

  // The record names no organizer, but the message it answered does while this device keeps its
  // body. Without that proof the meeting may be another one.
  private func answers(
    _ record: InvitationRecord, _ event: Invitation, in context: MessageReader.Context
  ) async -> Bool {
    guard let message = record.message else { return false }
    if message == context.row.message.id { return true }
    // Its times are read again, because an older build may have misread those in the record.
    guard let calendar = try? await context.worker.cachedBody(message, readOnly: true)?.calendar,
      let answered = try? Invitation(calendar), answered.recurrence == event.recurrence,
      answered.start == event.start, answered.end == event.end
    else { return false }
    // An answer to one meeting does not cover a series that starts with it.
    return answered.organizer.lowercased() == event.organizer.lowercased()
      && answered.weeklyStarts == event.weeklyStarts
  }

  private func key(_ event: Invitation, in context: MessageReader.Context) -> [String] {
    // On IMAP, two organizers can use one UID.
    [
      context.scope.connection.id.rawValue, event.uid, String(describing: event.recurrence),
      context.row.imap == nil ? "" : event.organizer.lowercased(),
    ]
  }

  /// Whether VoiceOver still has to hear this about the meeting. Every window shows each change,
  /// and the first one to find it says it. Actions that end alike are each heard.
  package func claim(
    announcement text: [String], about reader: MessageReader, acted: Bool
  ) -> Bool {
    guard let context = reader.context, let event = reader.invitation else { return true }
    let key = key(event, in: context)
    let last = live.spoken[key]
    guard acted || last?.text != text else { return false }
    live.spoken[key] = (text, acted)
    return last?.text != text || last?.acted == true
  }

  /// The person acts on the meeting, so they hear how that ends, also when it changes nothing.
  package func renewAnnouncement(about reader: MessageReader) {
    guard let context = reader.context, let event = reader.invitation else { return }
    live.spoken[key(event, in: context)] = nil
  }

  /// `again` is the unknown response that the person agreed to repeat. The consent covers no other.
  public func respond(
    _ choice: InvitationChoice, to reader: MessageReader, again: InvitationRecord? = nil
  ) async throws -> InvitationStatus {
    guard let context = reader.context, let event = reader.invitation else { return .unavailable }
    let key = key(event, in: context)
    while let other = live.responding[key] {
      // The consent is for another response than the one on its way.
      if again != nil { return try await invitationStatus(reader) }
      let outcome = await other.task.result
      // Two windows that answer at once send one response, and both show how it stands.
      guard other.sequence == event.sequence else { continue }
      let status = try? await invitationStatus(reader)
      // The other window may not know that its receipt was saved, and this choice may be the
      // answer that stood before.
      if case .sent(let answer) = status, [choice, other.choice].contains(answer.choice) {
        return .sent(answer)
      }
      do {
        let ended = try outcome.get()
        return status ?? ended
      } catch DeliveryFailure.refused where choice != other.choice {
        // The provider never got this choice.
        throw DraftFailure.busy
      }
    }
    let task = Task {
      defer { live.responding[key] = nil }
      return try await send(choice, to: reader, event: event, in: context, again: again)
    }
    live.responding[key] = (event.sequence, choice, task)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func send(
    _ choice: InvitationChoice, to reader: MessageReader, event: Invitation,
    in context: MessageReader.Context, again: InvitationRecord?
  ) async throws -> InvitationStatus {
    let status = try await invitationStatus(reader)
    if let again, status != .unknown(again) || again.choice != choice { return status }
    var previous: InvitationRecord?
    switch status {
    case .unavailable, .receiveOnly, .older, .unknownElsewhere: return status
    case .pending(let entry) where entry.state != .failed: return status
    case .pending(let failed):
      if let confirmed = try await latestAnswer(to: event, in: context),
        confirmed.sequence == event.sequence, confirmed.sent, confirmed.choice == choice
      {
        try await reader.requireCurrent()
        _ = try await repository.update { document in
          guard try self.sender(for: context).epoch == failed.epoch else {
            throw DraftFailure.stale
          }
          try document.replace(failed, with: nil)
        }
        return .sent(confirmed)
      }
    case .sent(let answer):
      guard answer.choice != choice else { return status }
      previous = answer
    case .unknown(let answer):
      guard again != nil else { return status }
      previous = answer
    default: break
    }
    let mailbox = try sender(for: context)
    let source = context.row.message
    let at = now().rounded(.down), date = Date(timeIntervalSince1970: at / 1000)
    let calendar = try event.reply(choice, from: mailbox.address, at: date)
    var draft = Draft(connection: mailbox.connection, from: mailbox.address, updatedAt: at)
    draft.to = [.init(event.organizer, name: nil)]
    draft.subject =
      source.subject.prefixMatch(of: #/(?i:^\s*re:)/#) == nil
      ? "Re: " + source.subject : source.subject
    draft.body = Draft.paragraphs(choice.rawValue.capitalized)
    draft.response = .init(
      .reply, message: source.id, connection: mailbox.connection,
      thread: mailbox.provider == .gmail ? source.thread : nil, inReplyTo: reader.messageID,
      references: [reader.messageID].compactMap(\.self))
    let token = UUID().uuidString.lowercased().replacing("-", with: "")
    let frozen = try await freezeMessage(
      draft, at: date, provider: mailbox.provider, calendar: calendar, token: token)
    var answer = event.answer(choice, in: source.id)
    try await reader.requireCurrent()
    guard reader.keepsInvitation, try sender(for: context) == mailbox else {
      throw DraftFailure.stale
    }
    if mailbox.provider == .imap {
      answer.summary = event.summary
      let entry = OutboxEntry(
        id: draft.id, draft: draft, message: frozen, sendAt: at,
        epoch: mailbox.epoch, state: .waiting, invitation: answer)
      guard
        let admitted = try await admitRequest(
          entry, reader: reader, mailbox: mailbox, status: status)
      else { throw DraftFailure.invalid }
      return .pending(admitted)
    }
    guard mailbox.access == .verified else { throw DeliveryFailure.offline }
    answer.kind = "unknown"
    answer.boundary = "=_" + token + "_a"
    try await reader.saveResponse(answer, replacing: previous, revision: answer)
    let permitted = { @MainActor [self] in
      !Task.isCancelled && reader.keepsInvitation && (try? sender(for: context)) == mailbox
    }
    let result: Submission
    do {
      try await reader.requireCurrent()
      guard permitted() else { throw DraftFailure.stale }
      result = await vault.submit(frozen, prepared: nil, from: mailbox, permitted: permitted)
    } catch {
      try await reader.saveResponse(previous, replacing: answer, revision: answer)
      throw error
    }
    switch DeliveryAnswer(result, provider: mailbox.provider) {
    case .sent:
      let receipt = answer.confirmed(now().rounded(.down))
      try await reader.saveResponse(receipt, replacing: answer, revision: answer)
      return .sent(receipt)
    case .unknown: return .unknown(answer)
    case .queued(let reason), .failed(let reason):
      try await reader.saveResponse(previous, replacing: answer, revision: answer)
      throw reason
    case .accepted: throw DraftFailure.invalid
    }
  }

  public func checkResponse(_ reader: MessageReader) async throws -> InvitationStatus {
    let status = try await invitationStatus(reader)
    let answer: InvitationRecord
    switch status {
    case .unknown(let record), .unknownElsewhere(let record): answer = record
    default: return status
    }
    guard let context = reader.context,
      let boundary = answer.boundary, let match = boundary.wholeMatch(of: #/=_([a-z0-9]+)_[a-z]/#)
    else { return status }
    let mailbox = try mailbox(of: context)
    guard mailbox.provider != .imap, mailbox.access == .verified,
      let domain = mailbox.address.split(separator: "@").last
    else { return status }
    let id = String(match.1) + "@" + String(domain)
    let found: String?
    do {
      found = try await DeliveryReconciler(vault: vault).find(
        boundary: boundary, messageId: id,
        from: mailbox, permitted: { [self] in (try? sender(for: context)) == mailbox })
    } catch is DeliveryReconciler.MalformedReply { found = nil }
    guard found != nil else { return status }
    let receipt = answer.confirmed(now().rounded(.down))
    try await reader.saveResponse(receipt, replacing: answer, revision: answer)
    return .sent(receipt)
  }
}
