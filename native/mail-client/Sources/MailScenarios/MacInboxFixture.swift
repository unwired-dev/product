import Foundation
import MailDomain

/// Two independently mutable inboxes for the Mac window and Profile journeys.
public enum MacInboxFixture: String, CaseIterable {
  case personal, work

  public var address: String { self == .personal ? "mara.novak@gmail.com" : "mara@example.test" }

  public var scope: MailboxScope {
    MailboxScope(account: "mac-design", connection: rawValue, epoch: "1", generation: "1", profile: rawValue)
  }

  /// The empty Work fixture removes the provider, not the owner of existing local edits.
  public static func draftScopes(for active: [MailboxScope]) -> [MailboxScope] {
    guard active.first?.account == personal.scope.account else { return active }
    return allCases.map(\.scope)
  }

  public func provider(trace: PilotTrace, directory: URL) throws -> any GmailTransport {
    try ArchiveTranscript(scope: scope, target: trace.target, replies: [],
      file: directory.appending(path: rawValue + ".json"), unread: self == .personal ? ["m0", trace.target] : ["work0"])
  }

  public func seed(trace: PilotTrace) throws -> (document: String, bodies: [String: String]) {
    if self == .personal { return try trace.seed() }
    let examples = [
      ("Eva Nová", "Design review", "Can we move the review to Thursday morning?"),
      ("Noah Ellis", "Quarterly planning", "The updated timeline is ready for comments."),
      ("Mina Chen", "Team lunch", "I booked a table for six at noon."),
    ]
    var rows = [[String: Any]]()
    var bodies = [String: String]()
    for (index, item) in examples.enumerated() {
      let id = "work\(index)"
      let date = Date(timeIntervalSince1970: Double(trace.start) / 1000 - Double(index * 3600))
      rows.append([
        "id": id, "threadId": id, "sender": item.0, "address": "\(id)@example.test",
        "subject": item.1, "preview": item.2, "receivedAt": date.ISO8601Format(),
        "unread": index == 0, "labels": index == 0 ? ["INBOX", "UNREAD"] : ["INBOX"],
      ])
      bodies[id] = try json(["version": 2, "id": id, "html": "<p>\(item.2)</p>", "text": item.2])
    }
    return (try json(["version": 1, "messages": rows, "checkpoint": ["kind": "current", "historyId": "1"]]), bodies)
  }

  private func json(_ value: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
  }
}
