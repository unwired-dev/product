import Foundation
import MailDomain

/// The blocked changes of the approved Mac recovery frames (3608:62410), named by
/// `UNWIRED_MAC_DESIGN`. Each one starts as the queue a real worker saves when it stops.
public enum MacRecoveryFixture: String, Sendable {
  case archive = "recovery-archive"
  case several = "recovery-several"
  case transfer = "recovery-transfer"
  case larger = "recovery-larger"
  case imap = "recovery-imap"

  /// The message whose archive Gmail never confirms.
  static let lease = "studiolease"

  /// The iCloud Inbox holds a message whose move to Family lost its reply.
  public var interruptsICloud: Bool { self == .several || self == .imap }

  /// Adds the stopped Gmail changes and their messages, which are read, so the unread count stays.
  public func blocking(_ seed: (document: String, bodies: [String: String])) throws -> (
    document: String, bodies: [String: String]
  ) {
    guard
      var document = try JSONSerialization.jsonObject(with: Data(seed.document.utf8))
        as? [String: Any], var rows = document["messages"] as? [[String: Any]]
    else { throw MailboxFailure.unavailable }
    var bodies = seed.bodies
    let fixture = MacInboxFixture.personal

    func add(
      _ id: String, _ sender: String, _ address: String, _ subject: String, _ text: String,
      minute: Int
    ) throws -> [String: Any] {
      let date = Calendar.current.date(bySettingHour: 8, minute: minute, second: 0, of: .now)
      let row: [String: Any] = [
        "id": id, "threadId": id, "sender": sender, "address": address, "subject": subject,
        "recipients": ["Mara Novak"], "preview": text,
        "receivedAt": (date ?? .now).ISO8601Format(), "unread": false, "labels": ["INBOX"],
      ]
      rows.append(row)
      bodies[id] = try json([
        "version": 2, "id": id, "html": "<p>\(text)</p>", "text": text,
        "headers": ["from": address, "to": fixture.address], "attachments": [String](),
      ])
      return row
    }

    let owner = Self.owner(fixture.scope)
    if self == .archive || self == .several {
      let message = try add(
        Self.lease, "Studio Nord", "studio@example.test", "Studio lease renewal",
        "The renewed lease starts in January. Please check the dates.", minute: 40)
      let now = Int(Date.now.timeIntervalSince1970 * 1000)
      let attempts: [[String: Any]] = (1...5).map {
        ["id": UUID().uuidString, "at": now - (6 - $0) * 60_000]
      }
      let archive: [String: Any] = [
        "id": UUID().uuidString, "owner": owner, "message": message, "attempts": attempts,
        "action": ["kind": "archive", "add": [String](), "remove": ["INBOX"]],
      ]
      document["pending"] = [archive]
    }
    if self == .transfer || self == .larger || self == .several {
      let message = try add(
        "boilerreport", "Heating Service", "heating@example.test", "Boiler inspection report",
        "The boiler passed its yearly inspection.", minute: 30)
      // The mark says a copy may have been sent, and Family holds none.
      let destination = [
        "account": fixture.scope.account.id, "profile": fixture.rawValue, "folder": "Family",
        "connection": "icloud", "epoch": "1",
      ]
      let move: [String: Any] = [
        "id": UUID().uuidString, "owner": owner, "message": message, "attempts": 5,
        "mark": ["uidValidity": 1, "uidNext": 4], "destination": destination,
      ]
      document["transfers"] = [move]
    }
    document["messages"] = rows
    return (try json(document), bodies)
  }

  static func owner(_ scope: MailboxScope) -> [String: String] {
    let owner: [String: String?] = [
      "account": scope.account.id, "connection": scope.connection.id.rawValue,
      "epoch": scope.connection.epoch, "profile": scope.profile,
    ]
    return owner.compactMapValues { $0 }
  }
}
