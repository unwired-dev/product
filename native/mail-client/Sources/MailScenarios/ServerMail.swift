import Foundation
import MailDomain

/// Two Gmail messages that no fixture saves, so only searching the server for `timetable` or `ferry`
/// finds them, one on each page. Searching for `tram` or `ferry` fails at once in the second mailbox
/// while the first is still searched.
enum ServerMail {
  private static let mail = [
    "ferry": (
      time: "1792137600000", subject: "Ferry timetable",
      text: "The ferry to Cacilhas leaves Cais do Sodré every 20 minutes."
    ),
    "summer": (
      time: "1782864000000", subject: "Summer ferry timetable",
      text: "Until September the last ferry leaves at 01:30."
    ),
  ]

  /// Nil for a request about other mail.
  static func reply(to request: GmailRequest, scope: MailboxScope) async -> GmailReply? {
    switch request {
    case .search(let query, let token):
      func names(_ words: String...) -> Bool {
        words.contains(where: query.localizedCaseInsensitiveContains)
      }
      if scope.connection.id == "icloud", names("tram", "ferry") {
        return GmailReply(status: 500, body: "")
      }
      // Long enough to capture Searching before the answer.
      try? await Task.sleep(for: .seconds(6))
      guard scope.connection.id != "icloud", names("timetable", "ferry") else {
        return json(["messages": [Any]()])
      }
      return token == nil
        ? json(["messages": [["id": "ferry"]], "nextPageToken": "summer"])
        : json(["messages": [["id": "summer"]]])
    case .metadata(let message), .body(let message, part: nil):
      let id = message.id
      guard let (time, subject, text) = mail[id], message.scope == scope else { return nil }
      return json([
        "id": id, "threadId": id, "internalDate": time, "snippet": text,
        "labelIds": [String](),
        "payload": [
          "mimeType": "text/plain",
          "headers": [
            ["name": "From", "value": "Transtejo <info@ferry.example>"],
            ["name": "Subject", "value": subject],
          ],
          "body": ["size": text.utf8.count, "data": Data(text.utf8).base64EncodedString()],
        ],
      ])
    default: return nil
    }
  }

  private static func json(_ value: [String: Any]) -> GmailReply? {
    (try? JSONSerialization.data(withJSONObject: value)).map {
      GmailReply(status: 200, body: String(decoding: $0, as: UTF8.self))
    }
  }
}
