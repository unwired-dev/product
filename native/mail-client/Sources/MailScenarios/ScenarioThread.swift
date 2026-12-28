import Foundation
import MailDomain

/// The approved Thread frames' Lisbon conversation: the five saved messages before Ana's final plan.
public enum ScenarioThread {
  private static let ana = ("Ana Kovač", "ana.kovac@gmail.com")
  private static let jonas = ("Jonas Weber", "jonas.weber@gmail.com")

  /// Adds them to a mailbox that holds the plan, outside its Inbox.
  public static func filling(_ seed: (document: String, bodies: [String: String]), address: String)
    throws -> (document: String, bodies: [String: String])
  {
    let mara = ("Mara Novak", address)
    let earlier: [(from: (String, String), hour: Int, minute: Int, daysBefore: Int, text: [String])]
    earlier = [
      (jonas, 21, 14, 2, ["The second one has a terrace. Vote for that."]),
      (
        ana, 16, 30, 2,
        [
          "Found two places in Alfama. Sending links tonight.",
          "Both are free for our two nights and a short walk from the tram. The first is cheaper, the second is bigger.",
        ]
      ),
      (mara, 12, 5, 3, ["The last weekend in October works for me. Shall we stay in Alfama?"]),
      (jonas, 9, 20, 3, ["I can take Friday off."]),
      (ana, 18, 45, 4, ["Who is in for Lisbon at the end of October?"]),
    ]
    guard
      var document = try JSONSerialization.jsonObject(with: Data(seed.document.utf8))
        as? [String: Any],
      let plan = (document["messages"] as? [[String: Any]])?
        .first(where: { $0["threadId"] as? String == "original" }),
      let subject = plan["subject"] as? String,
      let newest = (plan["receivedAt"] as? String).flatMap({ try? Date($0, strategy: .iso8601) }),
      var views = document["views"] as? [[String: Any]]
    else { throw MailboxFailure.unavailable }
    var bodies = seed.bodies
    var saved = ["ARCHIVED": [[String: Any]](), "SENT": []]
    for (index, message) in earlier.enumerated() {
      let day = Calendar.current.date(byAdding: .day, value: -message.daysBefore, to: newest)
      guard
        let date = day.flatMap({
          Calendar.current.date(
            bySettingHour: message.hour, minute: message.minute, second: 0, of: $0)
        })
      else { throw MailboxFailure.unavailable }
      let id = "lisbon\(index)", label = message.from == mara ? "SENT" : "ARCHIVED"
      let recipients = [ana, mara, jonas].filter { $0 != message.from }
      var row: [String: Any] = [
        "id": id, "threadId": "original", "sender": message.from.0, "address": message.from.1,
        "subject": "Re: " + subject, "preview": message.text[0],
        "receivedAt": date.ISO8601Format(), "unread": false,
        "labels": label == "SENT" ? ["SENT"] : [String](),
      ]
      if label == "SENT" { row["recipients"] = recipients.map(\.0) }
      saved[label]?.append(row)
      bodies[id] = try json([
        "version": 2, "id": id, "text": message.text.joined(separator: "\n\n"),
        "html": message.text.map { "<p>\($0)</p>" }.joined(), "attachments": [String](),
        "headers": [
          "from": "\(message.from.0) <\(message.from.1)>",
          "to": recipients.map { "\($0.0) <\($0.1)>" }.joined(separator: ", "),
        ],
      ])
    }
    views.removeAll { saved.keys.contains($0["label"] as? String ?? "") }
    document["views"] = views + saved.map { ["label": $0.key, "messages": $0.value] }
    return (try json(document), bodies)
  }
}
