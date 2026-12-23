import Foundation
import MailDomain

/// One Gmail message that no fixture saves, so only searching the server for `timetable` finds it.
/// Searching for `tram` fails at once in the second mailbox while the first is still searched.
enum ServerMail {
  private static let id = "ferry"

  /// Nil for a request about other mail.
  static func reply(to request: GmailRequest, scope: MailboxScope) async -> GmailReply? {
    switch request {
    case .search(let query):
      if ["icloud", "work"].contains(scope.connection.id),
        query.localizedCaseInsensitiveContains("tram")
      {
        return GmailReply(status: 500, body: "")
      }
      // Long enough to capture Searching before the answer.
      try? await Task.sleep(for: .seconds(6))
      let found =
        scope.connection.id != "icloud" && query.localizedCaseInsensitiveContains("timetable")
      return json(["messages": found ? [["id": id]] : []])
    case .metadata(let message), .body(let message, part: nil):
      guard message.id == id, message.scope == scope else { return nil }
      let text = "The ferry to Cacilhas leaves Cais do Sodré every 20 minutes."
      return json([
        "id": id, "threadId": id, "internalDate": "1792137600000", "snippet": text,
        "labelIds": [String](),
        "payload": [
          "mimeType": "text/plain",
          "headers": [
            ["name": "From", "value": "Transtejo <info@ferry.example>"],
            ["name": "Subject", "value": "Ferry timetable"],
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
