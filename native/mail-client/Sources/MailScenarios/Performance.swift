import Foundation
import MailDomain

// Match registration-performance's two Thread counts, interleaved dates and sampled subjects.
// Use a rich body for every open so the clock always includes isolated WebKit rendering.
public enum PerformanceInbox: String, CaseIterable {
  case outlook = "Outlook"
  case gmail = "Gmail"

  public var address: String { self == .outlook ? "casey@example.invalid" : "other@example.invalid" }

  public var messageIDs: [String] {
    (1...(self == .outlook ? 126 : 128)).map { rawValue + String(format: "%03d", $0) }
  }

  public func seed() throws -> (document: String, bodies: [String: String]) {
    var rows = [[String: Any]]()
    var bodies = [String: String]()
    for (index, id) in messageIDs.enumerated() {
      let number = id.suffix(3)
      let subject = "\(rawValue) update \(number)"
      let text = "\(subject) body. Nothing here came from a real mailbox."
      let date = Date(timeIntervalSince1970: 1_758_000_000 - Double(index * 7200 + (self == .outlook ? 3600 : 0)))
      rows.append([
        "id": id, "threadId": id, "sender": "Sender \(number)", "address": "sender\(number)@example.invalid",
        "subject": subject, "preview": "\(subject) preview.", "receivedAt": date.ISO8601Format(),
        "unread": false, "labels": ["INBOX"],
      ])
      bodies[id] = try json(["version": 2, "id": id, "html": "<p>\(text)</p>"])
    }
    return (try Self.document(rows), bodies)
  }

  fileprivate static func document(_ rows: [[String: Any]]) throws -> String {
    try json(["version": 1, "messages": rows, "checkpoint": ["kind": "current", "historyId": "1"]])
  }
}

private func json(_ value: [String: Any]) throws -> String {
  String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}

/// An immutable comparison fixture. Aggregate both encrypted snapshots on each switch.
public struct PerformanceUnion: CachedBodyStore, GmailTransport {
  private let stores: [any CachedBodyStore]
  public let scope = MailboxScope(account: "performance", connection: "all", epoch: nil, generation: "1")

  public init(_ stores: [any CachedBodyStore]) { self.stores = stores }

  public func read() async throws(MailboxFailure) -> MailboxDocument {
    do {
      var rows = [[String: Any]]()
      for store in stores {
        guard let text = try await store.read().document,
          let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let messages = value["messages"] as? [[String: Any]]
        else { throw MailboxFailure.unavailable }
        rows += messages
      }
      guard rows.count == 254 else { throw MailboxFailure.unavailable }
      return MailboxDocument(
        revision: MailboxRevision(scope: scope, number: 1),
        document: try PerformanceInbox.document(rows), cacheOnly: true)
    } catch { throw .unavailable }
  }

  public func body(id: String) async throws -> String? {
    for store in stores where id.hasPrefix(store.scope.connection.id) {
      return try await store.body(id: id)
    }
    return nil
  }

  public func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  { throw .unavailable }

  public func request(_ request: GmailRequest) throws(MailboxFailure) -> GmailReply { throw .unavailable }
}

extension PerformanceInbox: GmailTransport {
  public var scope: MailboxScope {
    MailboxScope(account: "performance", connection: rawValue, epoch: "1", generation: "1")
  }

  public func request(_ request: GmailRequest) throws(MailboxFailure) -> GmailReply { throw .unavailable }
}
