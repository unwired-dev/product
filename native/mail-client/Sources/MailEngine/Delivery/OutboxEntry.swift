import CryptoKit
import Foundation
import MailContent
import MailDomain

// Keep unsupported shapes opaque and intact on every CAS.
public struct OutboxEntry: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable {
    case waiting, queued, sending, filing, unknown, failed
  }
  enum Claim: String, Codable { case requested, held }
  public let id: Draft.ID
  public let draft: Draft
  let message: FrozenMessage
  public internal(set) var sendAt: Double
  let epoch: String?
  // Older queued messages could only use the primary address as From.
  var mailboxAddress: String?
  public internal(set) var state: State
  public internal(set) var invitation: InvitationRecord?
  public internal(set) var unsubscribe: ListRequest?
  public var editable: Bool { invitation == nil && unsubscribe == nil }
  var claim: Claim?
  /// Whether it can have another sender than its mailbox's own address.
  var canUseAlias: Bool {
    editable && message.segments.first?.text?.hasPrefix("From: " + draft.from + "\r\n") == true
  }
  public internal(set) var problem: DeliveryFailure?

  /// Whether it was sent from this mailbox, and not from one that the same connection held before.
  package func belongs(to scope: MailboxScope) -> Bool {
    draft.connection == scope.connection.id && epoch == (scope.connection.epoch ?? "legacy")
  }

  func matches(_ other: Self) -> Bool {
    // Either side of a retry chain can be confirmed while the other is in flight.
    var request = unsubscribe
    request?.answered = other.unsubscribe?.answered
    request?.predecessorSentAt = other.unsubscribe?.predecessorSentAt
    return invitation == other.invitation && request == other.unsubscribe && id == other.id
      && message == other.message && epoch == other.epoch && mailboxAddress == other.mailboxAddress
      && sendAt == other.sendAt && draft == other.draft
  }

  /// The same for entries that match, and tells nothing about the message.
  var fingerprint: Data {
    var same = moving(to: .sending)
    same.claim = nil
    same.unsubscribe?.answered = nil
    same.unsubscribe?.predecessorSentAt = nil
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return Data(SHA256.hash(data: (try? encoder.encode(same)) ?? Data()))
  }

  func moving(to state: State, _ problem: DeliveryFailure? = nil) -> Self {
    var next = self
    next.state = state
    next.problem = problem
    return next
  }

  private var headers: [String] {
    guard let first = message.segments.first?.text, let end = first.range(of: "\r\n\r\n") else {
      return []
    }
    return first[..<end.lowerBound].components(separatedBy: "\r\n")
  }

  /// Tells one Send of a Draft from another, which can have the same ID and time.
  var attempt: String { messageId ?? boundary ?? id.rawValue }

  var messageId: String? {
    let ids = headers.filter { $0.hasPrefix("Message-ID:") }
    guard ids.count == 1,
      let match = ids[0].wholeMatch(
        of: #/Message-ID: <([a-zA-Z0-9_.-]{1,200}@[a-zA-Z0-9_.-]{1,200})>/#)
    else { return nil }
    return String(match.1)
  }

  var boundary: String? {
    let lines = headers
    guard !lines.contains(where: { $0.hasPrefix("Message-ID:") }),
      let type = lines.first(where: { $0.hasPrefix("Content-Type: ") })
    else { return nil }
    return try? multipartBoundary(String(type.dropFirst("Content-Type: ".count)))
  }
}

struct SentReceipt: Codable {
  let id: Draft.ID
  let message: String?
  let sentAt: Double
}

struct DeliveryCleanup: Codable, Equatable {
  let id: Draft.ID
  let connection: MailboxScope.Connection.ID
  let address, messageId: String
}

extension DraftDocument {
  private var rows: [[String: Any]] {
    get throws {
      guard let value = delivery["outbox"] else { return [] }
      guard let rows = value as? [[String: Any]] else { throw DraftFailure.invalid }
      let ids = Set(rows.compactMap { $0["id"] as? String })
      guard ids.count == rows.count else { throw DraftFailure.invalid }
      return rows
    }
  }

  func hasDelivery(_ id: Draft.ID) throws -> Bool {
    try rows.contains { $0["id"] as? String == id.rawValue } || sent.contains { $0.id == id }
  }

  var entries: [OutboxEntry] {
    get throws {
      try rows.compactMap { row in
        let data = try JSONSerialization.data(withJSONObject: row)
        guard let entry = try? decodeDraftValue(OutboxEntry.self, data),
          entry.validPurpose, entry.id == entry.draft.id, entry.sendAt.isFinite,
          entry.message.size >= 0,
          entry.boundary != nil || entry.messageId != nil,
          entry.state != .filing || entry.messageId != nil,
          entry.state != .waiting || entry.claim == nil,
          ![.sending, .filing].contains(entry.state) || entry.claim == .held
        else { return nil }
        try entry.draft.validate()
        return entry
      }
    }
  }

  /// Every message that was not sent yet, in Drafts or the Outbox.
  var messages: [Draft] { get throws { try drafts + entries.map(\.draft) } }

  private var cleanup: [DeliveryCleanup] {
    get throws {
      guard let values = delivery["deliveryCleanup"] else { return [] }
      return try decodeDraftValue(
        [DeliveryCleanup].self, JSONSerialization.data(withJSONObject: values))
    }
  }

  // A queued retry replaces its own preparation. An opaque, in-flight or
  // uncertain send may still need its provider draft, even after relaunch.
  var abandoned: [DeliveryCleanup] {
    get throws {
      let intents = try cleanup
      guard !intents.isEmpty else { return [] }
      let outbox = try rows
      return intents.filter { intent in
        if let row = outbox.first(where: { $0["id"] as? String == intent.id.rawValue }) {
          return row["state"] as? String == "failed"
        }
        return true
      }
    }
  }

  mutating func setCleanup(_ intent: DeliveryCleanup?, for id: Draft.ID) throws {
    var values = try cleanup.filter { $0.id != id }
    if let intent { values.append(intent) }
    delivery["deliveryCleanup"] =
      values.isEmpty ? nil : try JSONSerialization.jsonObject(with: JSONEncoder().encode(values))
  }

  var removals: [ConfirmedRemoval] { get throws { try Self.removals(delivery) } }

  /// Reads them beside a Draft or message that this version cannot read. What is stored is intact,
  /// so a refusal is never `DraftFailure.invalid`: a later version may read it.
  static func removals(in text: String?) throws -> [ConfirmedRemoval] {
    guard let text else { return [] }
    guard let fields = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      fields["version"] as? Int == 1, let removals = try? removals(fields)
    else { throw DraftFailure.unavailable }
    return removals
  }

  private static func removals(_ fields: [String: Any]) throws -> [ConfirmedRemoval] {
    guard let values = fields["mailboxRemovals"] else { return [] }
    return try decodeDraftValue(
      [ConfirmedRemoval].self, JSONSerialization.data(withJSONObject: values))
  }

  mutating func setRemovals(_ values: [ConfirmedRemoval]) throws {
    delivery["mailboxRemovals"] =
      values.isEmpty ? nil : try JSONSerialization.jsonObject(with: JSONEncoder().encode(values))
  }

  private func isDelivery(_ row: [String: Any], of connection: MailboxScope.Connection.ID) -> Bool {
    (row["draft"] as? [String: Any])?["connection"] as? String == connection.rawValue
  }

  /// What `discardDeliveries` would discard, also the messages this version cannot read. `known`
  /// applies the answers that are not saved yet.
  func unsent(
    of connection: MailboxScope.Connection.ID, known: (OutboxEntry) -> OutboxEntry = { $0 }
  ) throws -> [UnsentMail.Message] {
    try unsentRows(of: connection, known: known).map(\.message)
  }

  private func unsentRows(
    of connection: MailboxScope.Connection.ID, known: (OutboxEntry) -> OutboxEntry
  ) throws -> [(id: String, message: UnsentMail.Message)] {
    let readable = Dictionary(
      try entries.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
    return try rows.filter { isDelivery($0, of: connection) }.map { row in
      let id = row["id"] as? String ?? ""
      let message = readable[id].map { UnsentMail.Message(known($0)) }
      return (id, message ?? .init(id: id, subject: "", outcome: .unreadable))
    }
  }

  /// Forgets the `reviewed` messages of a mailbox that is being removed, and keeps those that are
  /// new or changed since. The provider draft of one that was certainly not sent becomes
  /// `abandoned`. Another's may be the message itself, so it is left alone.
  mutating func discardDeliveries(
    of connection: MailboxScope.Connection.ID, _ reviewed: [UnsentMail.Message],
    known: (OutboxEntry) -> OutboxEntry = { $0 }
  ) throws {
    let unsent = try unsentRows(of: connection, known: known)
    let discarded = Set(unsent.filter { reviewed.contains($0.message) }.map(\.id))
    let kept = try rows.filter { !discarded.contains($0["id"] as? String ?? "") }
    delivery["outbox"] = kept.isEmpty ? nil : kept
    let times = accepted.filter { !discarded.contains($0.key) }
    delivery["accepted"] = times.isEmpty ? nil : times
    let uncertain = Set(unsent.filter { !$0.message.outcome.isCertainlyUnsent }.map(\.id))
    for intent in try cleanup
    where discarded.intersection(uncertain).contains(intent.id.rawValue) {
      try setCleanup(nil, for: intent.id)
    }
  }

  func confirmedRetrySource(_ entry: OutboxEntry) throws -> Bool {
    if entry.unsubscribe?.predecessorSentAt != nil { return true }
    guard let ids = entry.unsubscribe?.retries else { return false }
    if try sent.contains(where: { ids.contains($0.id) }) { return true }
    return try entries.contains { ids.contains($0.id) && $0.unsubscribe?.sentAt != nil }
  }

  var sent: [SentReceipt] {
    get throws {
      guard let sent = delivery["sent"] else { return [] }
      return try decodeDraftValue([SentReceipt].self, JSONSerialization.data(withJSONObject: sent))
    }
  }

  /// Refuses a message from a mailbox whose removal is confirmed.
  mutating func admit(_ entry: OutboxEntry, from mailbox: DeliveryMailbox) throws {
    let removal = ConfirmedRemoval(connection: mailbox.connection, epoch: mailbox.firstEpoch)
    guard try !removals.contains(removal) else { throw DraftFailure.stale }
    try replace(nil, with: entry)
  }

  /// When the mail server accepted each response that still waits for its copy in Sent. Older
  /// builds refuse a row with a field they do not know, but keep this one beside the rows.
  var accepted: [String: Double] { delivery["accepted"] as? [String: Double] ?? [:] }

  mutating func accept(_ id: Draft.ID, at: Double) throws {
    // An older build can have completed a response without removing its time.
    let ids = Set(try rows.compactMap { $0["id"] as? String })
    var times = accepted.filter { ids.contains($0.key) }
    times[id.rawValue] = at
    delivery["accepted"] = times
  }

  mutating func replace(_ prior: OutboxEntry?, with next: OutboxEntry?, receipt: SentReceipt? = nil)
    throws
  {
    var values = try rows
    var position = values.count
    if let prior {
      guard try entries.contains(prior),
        let index = values.firstIndex(where: { $0["id"] as? String == prior.id.rawValue })
      else { throw DraftFailure.stale }
      position = index
      values.remove(at: index)
    }
    if let next {
      guard
        let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(next))
          as? [String: Any]
      else { throw DraftFailure.invalid }
      values.insert(value, at: position)
    }
    delivery["outbox"] = values.isEmpty ? nil : values
    if let prior, next == nil {
      let times = accepted.filter { $0.key != prior.id.rawValue }
      delivery["accepted"] = times.isEmpty ? nil : times
    }
    if let prior, next == nil, prior.messageId != nil, receipt != nil || prior.state == .unknown {
      try setCleanup(nil, for: prior.id)
    }
    if let receipt {
      var latest = try sent.filter { $0.id != receipt.id }
      latest.append(receipt)
      latest.sort { $0.sentAt < $1.sentAt }
      delivery["sent"] = try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(latest.suffix(20)))
    }
  }
}

extension OutboxEntry {
  // The writer puts the whole header block before the first asset. Strip
  // Bcc including folded continuations only from the SMTP projection.
  func envelope() throws -> (message: FrozenMessage, recipients: [String]) {
    guard let first = message.segments.first?.text, let end = first.range(of: "\r\n\r\n"),
      messageId != nil
    else { throw DraftFailure.invalid }
    var hide = false
    let visible = headers.filter { line in
      if !line.hasPrefix(" ") && !line.hasPrefix("\t") {
        hide = line.lowercased().hasPrefix("bcc:")
      }
      return !hide
    }
    let text = visible.joined(separator: "\r\n") + first[end.lowerBound...]
    let size = message.size - (first.utf8.count - text.utf8.count)
    let recipients = (draft.to + draft.cc + draft.bcc).map(\.address)
    guard size > 0, (1...1000).contains(recipients.count) else { throw DraftFailure.invalid }
    return (
      FrozenMessage(
        segments: [.init(text)] + message.segments.dropFirst(), size: size, threadId: nil),
      recipients
    )
  }
}
