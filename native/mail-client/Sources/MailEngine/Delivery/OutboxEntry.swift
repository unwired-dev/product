import Foundation
import MailContent
import MailDomain

// The ordinary Gmail subset of draft-model.ts. Keep other providers, special
// requests and newer shapes opaque to this processor and intact on every CAS.
public struct OutboxEntry: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable { case waiting, queued, sending, unknown, failed }
  enum Claim: String, Codable { case requested, held }
  public let id: String
  public let draft: Draft
  let message: FrozenMessage
  public let sendAt: Double
  let epoch: String?
  public internal(set) var state: State
  var claim: Claim?
  public internal(set) var problem: DeliveryFailure?

  func matches(_ other: Self) -> Bool {
    id == other.id && message == other.message && epoch == other.epoch && sendAt == other.sendAt && draft == other.draft
  }

  func moving(to state: State, _ problem: DeliveryFailure? = nil) -> Self {
    var next = self
    next.state = state
    next.problem = problem
    return next
  }

  var boundary: String? {
    guard let first = message.segments.first?.text,
      let end = first.range(of: "\r\n\r\n"),
      // The maintained SMTP and Graph renderers always supply Message-ID.
      !first[..<end.lowerBound].contains("\r\nMessage-ID: "),
      let type = first[..<end.lowerBound].components(separatedBy: "\r\n").first(where: { $0.hasPrefix("Content-Type: ") })
    else { return nil }
    return try? multipartBoundary(String(type.dropFirst("Content-Type: ".count)))
  }
}

struct SentReceipt: Codable {
  let id: String
  let message: String?
  let sentAt: Double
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

  func hasDelivery(_ id: String) throws -> Bool {
    try rows.contains { $0["id"] as? String == id } || sent.contains { $0.id == id }
  }

  var entries: [OutboxEntry] {
    get throws {
      try rows.compactMap { row in
        let data = try JSONSerialization.data(withJSONObject: row)
        guard let entry = try? decodeDraftValue(OutboxEntry.self, data),
          entry.id == entry.draft.id, entry.sendAt.isFinite, entry.boundary != nil,
          entry.state != .waiting || entry.claim == nil,
          entry.state != .sending || entry.claim == .held else { return nil }
        try entry.draft.validate()
        return entry
      }
    }
  }

  private var sent: [SentReceipt] {
    get throws {
      guard let sent = delivery["sent"] else { return [] }
      return try decodeDraftValue([SentReceipt].self, JSONSerialization.data(withJSONObject: sent))
    }
  }

  mutating func replace(_ prior: OutboxEntry?, with next: OutboxEntry?, receipt: SentReceipt? = nil) throws {
    var values = try rows
    var position = values.count
    if let prior {
      guard try entries.contains(prior), let index = values.firstIndex(where: { $0["id"] as? String == prior.id })
      else { throw DraftFailure.stale }
      position = index
      values.remove(at: index)
    }
    if let next {
      guard let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(next)) as? [String: Any]
      else { throw DraftFailure.invalid }
      values.insert(value, at: position)
    }
    delivery["outbox"] = values.isEmpty ? nil : values
    if let receipt {
      var latest = try sent.filter { $0.id != receipt.id }
      latest.append(receipt)
      latest.sort { $0.sentAt < $1.sentAt }
      delivery["sent"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(latest.suffix(20)))
    }
  }
}
