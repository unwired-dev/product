import Foundation
import MailContent
import MailDomain

/// Match mailbox-matching.ts. A malformed field remains a literal search word.
struct SavedQuery: Sendable {
  private var fields = [@Sendable (InboxMessage) -> Bool]()
  private var words = [String]()
  private(set) var unreadOnly = false
  private let text: String
  var openResult: MailboxProjection.ID?

  private static func fold(_ text: String) -> String {
    text.decomposedStringWithCompatibilityMapping.folding(
      options: [.diacriticInsensitive], locale: nil
    )
    .lowercased().uppercased()
  }

  init(_ text: String, timeZone: TimeZone = .current) {
    self.text = text
    for token in Self.fold(text).split(whereSeparator: \.isWhitespace) {
      let pair = token.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      let value = String(pair.last ?? "")
      if pair.count == 2 && !value.isEmpty {
        switch pair[0] {
        case "FROM":
          fields.append {
            Self.fold($0.sender).contains(value) || Self.fold($0.address).contains(value)
          }
          continue
        case "SUBJECT": fields.append { Self.fold($0.subject).contains(value) }; continue
        case "IS" where value == "UNREAD": unreadOnly = true; continue
        case "HAS" where value == "ATTACHMENT": fields.append { $0.attachment == true }; continue
        case "AFTER", "BEFORE":
          if let day = Self.day(value, zone: timeZone) {
            let since = pair[0] == "AFTER"
            fields.append { message in
              guard let date = try? Date.ISO8601FormatStyle().parse(message.receivedAt) else {
                return false
              }
              return (date >= day) == since
            }
            continue
          }
        default: break
        }
      }
      words.append(String(token))
    }
  }

  /// Whether a mail server's answer holds only unread mail. Servers also read alternatives and
  /// quotes, which are plain words here. Only Gmail reads `groups`: others look for their text.
  func requiresUnread(groups: Bool) -> Bool { Self.requiresUnread(text, groups: groups) }

  // Gmail's syntax: a term is required unless it is beside OR or in braces. Parentheses require
  // what stands in them.
  private static func requiresUnread(_ text: String, groups: Bool) -> Bool {
    var text = text.replacing(#/"[^"]*"/#, with: "x").replacing("|", with: " OR ")
    while let group = text.firstMatch(of: #/\([^(){}]*\)|\{[^(){}]*\}/#) {
      let required =
        groups && group.output.first == "("
        && requiresUnread(String(group.output.dropFirst().dropLast()), groups: true)
      text.replaceSubrange(group.range, with: required ? "is:unread" : "x")
    }
    let terms = text.split(whereSeparator: \.isWhitespace)
    return !text.contains { "\"(){}".contains($0) }
      && terms.indices.contains { index in
        fold(String(terms[index])) == "IS:UNREAD"
          && !terms[max(0, index - 1)..<min(terms.count, index + 2)].contains("OR")
      }
  }

  private static func day(_ value: String, zone: TimeZone) -> Date? {
    guard let parts = value.wholeMatch(of: #/([0-9]{4})([-\/])([0-9]{1,2})\2([0-9]{1,2})/#),
      let year = Int(parts.1), let month = Int(parts.3), let day = Int(parts.4)
    else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let components = DateComponents(year: year, month: month, day: day)
    return components.isValidDate(in: calendar) ? calendar.date(from: components) : nil
  }

  func selects(_ row: MailboxProjection.Row) -> Bool {
    // Reading the open result relaxes only is:unread, and only for that exact result.
    (!unreadOnly || row.message.unread || row.id == openResult)
      && fields.allSatisfy { $0(row.message) }
  }

  func matches(_ message: InboxMessage, body: String?) -> Bool {
    let metadata = Self.fold(
      [message.sender, message.address, message.subject].joined(separator: "\n"))
    if words.allSatisfy(metadata.contains) { return true }
    guard let body else { return false }
    let text = Self.fold(body)
    return words.allSatisfy(text.contains)
  }
}

extension CachedBody {
  var searchable: String? {
    let plain = readerBody(html: nil, text: text).plainText
    let rich = readerBody(html: html, text: nil).plainText
    return plain.isEmpty && rich.isEmpty ? nil : plain + "\n" + rich
  }
}
