import Foundation
import MailDomain

extension Draft.Recipient {
  // Match drafts.ts entry boundaries, including commas in quoted display names.
  static func split(_ text: String) -> [String] { entries(text).map(\.text) }

  /// Each entry with the separator after it. A combining mark after a quote or comma makes one
  /// character with it, so this reads Unicode scalars.
  static func entries(_ text: String) -> [(text: String, end: Unicode.Scalar?)] {
    var entries = [(text: String, end: Unicode.Scalar?)]()
    var entry = ""
    var (quoted, escaped, angle) = (false, false, false)
    for ch in text.unicodeScalars {
      if escaped {
        escaped = false
      } else if quoted {
        if ch == "\\" { escaped = true }
        if ch == "\"" { quoted = false }
      } else if ch == "\"" {
        quoted = true
      } else if angle {
        if ch == ">" { angle = false }
      } else if ch == "<" {
        angle = true
      } else if ch == "," || ch == ";" || Character(ch).isNewline {
        entries.append((entry, ch))
        entry = ""
        continue
      }
      entry.unicodeScalars.append(ch)
    }
    return entries + [(entry, nil)]
  }

  static func parse(_ text: String) -> Self? {
    var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var name = ""
    if let match = address.wholeMatch(of: #/(?:"((?:\\.|[^"\\])*)"\s*|([^"<]*))<([^<>]*)>/#) {
      name = String(match.1 ?? match.2 ?? "").replacing(#/\\(.)/#) { String($0.1) }
        .trimmingCharacters(in: .whitespaces)
      address = match.3.trimmingCharacters(in: .whitespaces)
    }
    guard name.rangeOfCharacter(from: .controlCharacters) == nil,
      address.wholeMatch(of: #/[^\s@<>()\[\]\\,;:"]+@(?:[a-zA-Z0-9-]+\.)+[a-zA-Z0-9-]{2,}/#) != nil
    else { return nil }
    return Self(address, name: name.isEmpty ? nil : name)
  }

  package static func sendable(_ address: String) -> Bool {
    address.utf8.count <= 320
      && address.wholeMatch(
        of:
          #/[a-zA-Z0-9!#$%&'*+\-\/=?^_`{|}~]+(?:\.[a-zA-Z0-9!#$%&'*+\-\/=?^_`{|}~]+)*@(?:[a-zA-Z0-9-]+\.)+[a-zA-Z0-9-]{2,}/#
      ) != nil
  }
}

extension Draft {
  public enum EntryNotice { case duplicate, invalid }

  @discardableResult
  public mutating func enter(_ text: String, in field: Field, finish: Bool) -> EntryNotice? {
    var parts = Recipient.split(text)
    var rest = finish ? "" : parts.removeLast()
    if !parts.isEmpty { rest = String(rest.drop(while: \.isWhitespace)) }
    var seen = Set((to + cc + bcc).map { $0.address.lowercased() })
    var invalid = [String]()
    var duplicate = false
    for part in parts {
      let entry = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !entry.isEmpty else { continue }
      guard let recipient = Recipient.parse(entry) else { invalid.append(entry); continue }
      if seen.insert(recipient.address.lowercased()).inserted {
        self[keyPath: field.recipients].append(recipient)
      } else {
        duplicate = true
      }
    }
    self[entry: field] = (invalid + (rest.isEmpty ? [] : [rest])).joined(separator: ", ")
    if field != .to, !text.isEmpty { copies = true }
    if !invalid.isEmpty { return .invalid }
    return duplicate ? .duplicate : nil
  }

  package mutating func finishEntries() throws {
    for field in Field.allCases { enter(self[entry: field], in: field, finish: true) }
    guard entries == nil else {
      throw DraftFailure.invalid
    }
  }
}
