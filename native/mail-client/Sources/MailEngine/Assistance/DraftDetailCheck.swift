import Foundation
import MailDomain
import MessageDocument

extension AssistanceInput {
  @concurrent func checkRewrite(_ result: String) async throws -> DraftDetailCheck? {
    guard let rewriteBody, let range else { return nil }
    try Task.checkCancellation()
    let check = try DraftDetailCheck(rewriteBody, selection: range, result: result)
    try Task.checkCancellation()
    return check
  }
}

/// A mechanical comparison of the captured passage and the edit that would replace it.
package struct DraftDetailCheck: Equatable, Sendable {
  package enum Kind: String, Sendable { case link, email, quote, date, time, amount, number }
  package enum Status: String, Sendable { case changed, uncertain, removed, added }

  package struct Change: Equatable, Sendable, Identifiable {
    package enum ID: Hashable, Sendable { case original(Int), added(Int) }
    package let id: ID
    package let kind: Kind
    package let status: Status
    package let original, result, label: String?
  }

  package private(set) var changes = [Change]()
  package private(set) var kept = [String]()

  init(_ body: [Draft.Block], selection: Range<Int>, result: String) throws {
    let source = body.text
    guard let bounds = Range(NSRange(selection), in: source) else { throw DraftFailure.stale }
    let selected = source[bounds]
    let edited = try body.applying(result, at: selection, selected: selected)
    let before = try Self.details(in: String(selected)) + Self.hiddenLinks(body, selection)
    let after =
      try Self.details(in: result)
      + Self.hiddenLinks(edited.body, selection.lowerBound..<edited.caret)

    // Match equal occurrences first. Pair the leftovers of each kind in reading order.
    var matches = Dictionary(grouping: after.indices.reversed()) { after[$0].key }
    var used = Set<Int>()
    var seen = Set<[UInt8]>()
    var missing = [Int]()
    for (index, detail) in before.enumerated() {
      if let index = matches[detail.key]?.popLast() {
        used.insert(index)
        if seen.insert(Array(detail.value.utf8)).inserted { kept.append(detail.value) }
      } else {
        missing.append(index)
      }
    }
    var others = Dictionary(grouping: after.indices.reversed().filter { !used.contains($0) }) {
      after[$0].kind
    }
    for occurrence in missing {
      let detail = before[occurrence]
      var replacement: String?
      var status = Status.removed
      if let index = others[detail.kind]?.popLast() {
        used.insert(index)
        replacement = after[index].value
        status = detail.resembles(after[index]) ? .uncertain : .changed
      }
      changes.append(
        Change(
          id: .original(occurrence), kind: detail.kind, status: status, original: detail.value,
          result: replacement, label: detail.label))
    }
    for (index, detail) in after.enumerated() where !used.contains(index) {
      changes.append(
        Change(
          id: .added(index), kind: detail.kind, status: .added, original: nil,
          result: detail.value, label: nil))
    }
  }

  private static func hiddenLinks(_ body: [Draft.Block], _ selection: Range<Int>) throws -> [Detail]
  {
    guard body.contains(where: { $0.spans?.contains(where: { $0.link != nil }) == true }) else {
      return []
    }
    // Read whole tokens before splitting at link boundaries. Keep the original UTF-16
    // positions here because the comparison normalizes whitespace between details.
    let text = (body.text as NSString).substring(with: NSRange(selection))
    var matches = try Grammar.matches(in: text)[...]
    var offset = 0
    var found = [Detail]()
    for block in body {
      if offset >= selection.upperBound { break }
      var links = [(href: String, start: Int, label: String)]()
      var previous: String?
      for span in block.spans ?? [] {
        let start = offset
        offset += span.text.utf16.count
        let overlap = selection.clamped(to: start..<offset)
        guard !overlap.isEmpty else { continue }
        defer { previous = span.link }
        guard let href = span.link else { continue }
        let range = NSRange(location: overlap.lowerBound - start, length: overlap.count)
        let text = (span.text as NSString).substring(with: range)
        if let previous, previous.utf8.elementsEqual(href.utf8) {
          links[links.count - 1].label += text
        } else {
          links.append((href, overlap.lowerBound - selection.lowerBound, text))
        }
      }
      offset += block.spans == nil ? 2 : 1
      for (href, start, label) in links {
        let end = start + label.utf16.count
        matches = matches.drop(while: { NSMaxRange($0.range) <= start })
        let addresses = matches.prefix(while: { $0.range.location < end })
        if href.hasPrefix("mailto:"), !href.contains("?") {
          let email = Detail(.email, String(href.dropFirst(7)), label: label)
          let visible = addresses.contains { kind, range in
            kind == .email && range.location >= start && NSMaxRange(range) <= end
              && Detail(.email, (text as NSString).substring(with: range)).key == email.key
          }
          if !visible { found.append(email) }
        } else {
          let bare = href.replacing(#/(?i)^https?:[/][/]/#, with: "")
          var forms = [href, bare]
          if bare.wholeMatch(of: #/[^/?#]+[/]/#) != nil {
            forms += [String(href.dropLast()), String(bare.dropLast())]
          }
          // The scheme and root slash may sit outside the link. Both the entire
          // address and its linked portion must still describe the destination.
          func matchesForm(_ value: String) -> Bool {
            forms.contains { $0.utf8.elementsEqual(value.utf8) }
          }
          let visible = addresses.contains { kind, range in
            guard kind == .link else { return false }
            let token = trimmed((text as NSString).substring(with: range))
            let written = NSRange(location: range.location, length: token.utf16.count)
            let linked = NSIntersectionRange(written, NSRange(start..<end))
            return linked.length > 0 && matchesForm(token)
              && matchesForm((text as NSString).substring(with: linked))
          }
          if trimmed(href) != href || !visible {
            found.append(Detail(.link, href, label: label))
          }
        }
      }
    }
    return found
  }

  private static func trimmed(_ link: String) -> String {
    var value = link[...]
    var extra = link.count(where: { $0 == ")" }) - link.count(where: { $0 == "(" })
    while let last = value.last {
      if last == ")", extra > 0 { extra -= 1 } else if !".,;:'\"’”»".contains(last) { break }
      value.removeLast()
    }
    return String(value)
  }

  // A range retains its ordered endpoints. "9–5pm" is a time, but "9" is still a number.
  private struct Endpoint: Hashable {
    let kind: Kind
    let join, value: String

    // URL paths with canonically equivalent Unicode can refer to distinct resources.
    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.kind == rhs.kind && lhs.join == rhs.join && lhs.value.utf8.elementsEqual(rhs.value.utf8)
    }
  }

  private struct Detail {
    var kind: Kind
    var value: String
    let label: String?
    var key: [Endpoint]

    init(_ kind: Kind, _ value: String, label: String? = nil) {
      self.kind = kind
      self.value = value
      self.label = label
      key = [Endpoint(kind: kind, join: "", value: normalized(kind, value))]
    }

    func joins(_ next: Kind, with separator: String) -> Bool {
      let endpoints: Set<Kind> = [.date, .time, .amount, .number]
      guard endpoints.contains(kind), endpoints.contains(next),
        kind == next || ((kind == .number || next == .number) && !separator.contains(#/:\s/#))
      else { return false }
      return separator.wholeMatch(of: #/(?i)\.?\s*(?:[/–—−:-]|to|until|through|till)\s*/#) != nil
    }

    func resembles(_ other: Detail) -> Bool {
      guard key.count == other.key.count else { return false }
      return key.indices.allSatisfy { index in
        let left = key[index]
        let right = other.key[index]
        guard left.join == right.join, index == 0 || left.kind == right.kind else { return false }
        let a = left.value
        let b = right.value
        if a.utf8.elementsEqual(b.utf8) { return true }
        switch index == 0 ? kind : left.kind {
        case .date: return similarDate(a, b) || similarDate(b, a)
        case .amount, .number:
          let group = #/(\d)[., '’](?=\d{3}(?!\d))/#
          return a.replacing(group) { $0.1 } == b.replacing(group) { $0.1 }
        case .link:
          return a.replacing(#/[!?]+$/#, with: "").utf8.elementsEqual(
            b.replacing(#/[!?]+$/#, with: "").utf8)
        default: return false
        }
      }
    }
  }

  private static func normalized(_ kind: Kind, _ written: String) -> String {
    let value = written.replacing(#/\s+/#, with: " ")
    switch kind {
    case .email, .date: return value.lowercased()
    case .time:
      return value.lowercased().replacing(#/([ap])\.?m\.?/#) { $0.1 + "m" }
        .replacing(" ", with: "")
    case .number:
      return value.replacing(#/\s*([/–—−:%-])\s*/#) { $0.1 }
    case .amount:
      guard
        let match = Grammar.magnitude?.firstMatch(in: value, range: NSRange(0..<value.utf16.count)),
        let range = Range(match.range, in: value)
      else { return value }
      var unit = String(value[..<range.lowerBound] + value[range.upperBound...])
      var sign = ""
      if let index = unit.firstIndex(where: { "-−+".contains($0) }) {
        sign = String(unit.remove(at: index))
      }
      return unit.replacing(" ", with: "") + " " + sign + value[range]
    default: return value
    }
  }

  // A possible alternative spelling still needs review. Each day, month and year must
  // consume its own occurrence, even when two fields have the same number.
  private static func similarDate(_ named: String, _ other: String) -> Bool {
    if let range = named.range(of: other),
      named[..<range.lowerBound].last?.isNumber != true,
      named[range.upperBound...].first?.isNumber != true
    {
      return true
    }
    if named.suffix(4).wholeMatch(of: #/\d{4}/#) != nil,
      named.dropLast(4) + named.suffix(2) == other
    {
      return true
    }
    guard named.contains(where: \.isLetter), !other.contains(where: \.isLetter) else {
      return false
    }
    let months = [
      "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
    ]
    var fields = named.matches(of: #/\d+/#).compactMap { Int($0.output) }
    var numbers = other.matches(of: #/\d+/#).compactMap { Int($0.output) }
    if let year = numbers.first(where: { $0 >= 1000 }), fields.last == year % 100,
      named.contains(#/\d\D+\d{2}$/#)
    {
      fields[fields.count - 1] = year
    }
    if let year = fields.first(where: { $0 >= 1000 }), numbers.last == year % 100,
      other.wholeMatch(of: #/\d{1,2}[./]\d{1,2}[./]\d{2}/#) != nil
    {
      numbers[numbers.count - 1] = year
    }
    for word in named.split(whereSeparator: { !$0.isLetter }) {
      if let index = months.firstIndex(of: String(word.prefix(3))) {
        fields.append(index + 1)
        break
      }
    }
    for field in fields {
      guard let index = numbers.firstIndex(of: field) else { return false }
      numbers.remove(at: index)
    }
    return true
  }

  private static func details(in source: String) throws -> [Detail] {
    let text = source.replacing(#/\s{2,}|\n/#, with: " ")
    let content = text as NSString
    var found = [(start: Int, detail: Detail)]()
    var end = 0
    for (kind, token) in try Grammar.matches(in: text) {
      var range = token
      var written = content.substring(with: range)
      // A touching dash joins endpoints. A spaced sign is part of the second value.
      if let previous = found.last, end == range.location, let sign = written.first,
        "-−".contains(sign), previous.detail.joins(kind, with: String(sign))
      {
        range.location += 1
        range.length -= 1
        written.removeFirst()
      }
      let separator = content.substring(with: NSRange(end..<range.location))
      if let last = found.last, last.detail.joins(kind, with: separator) {
        let join = separator.trimmingCharacters(in: .whitespaces).lowercased()
        let current = found.count - 1
        if last.detail.kind == .number { found[current].detail.kind = kind }
        found[current].detail.value += separator + written
        found[current].detail.key.append(
          Endpoint(kind: kind, join: join, value: normalized(kind, written)))
      } else {
        found.append((range.location, Detail(kind, kind == .link ? trimmed(written) : written)))
      }
      end = NSMaxRange(range)
    }
    // Quoted passages count independently, including any details inside them.
    guard let quotes = Grammar.quotes else { throw AssistanceFailure.unavailable }
    for match in quotes.matches(in: text, range: NSRange(0..<content.length)) {
      let value = content.substring(with: match.range)
      found.append(
        (
          match.range.location,
          Detail(.quote, value.dropFirst().dropLast().trimmingCharacters(in: .whitespaces))
        ))
    }
    return found.sorted { $0.start < $1.start }.map(\.detail)
  }

  /// Matches the maintained mail-core draft-details grammar. Only the outer groups capture.
  private enum Grammar {
    static let quotes = try? NSRegularExpression(
      pattern: #"(?<![\p{L}\p{N}])"[^"]+"(?![\p{L}\p{N}])|“[^”]+”|„[^“”]+[“”]|«[^»]+»"#)
    static let unsigned =
      #"(?:(?:\d{1,3}(?:[\p{Zs}'’]\d{3})+|\d+)(?:[.,]\d+)*|[.,]\d+)(?:[eE][-+]?\d+)?"#
    static let magnitude = try? NSRegularExpression(pattern: unsigned)
    static let edge = #"(?![\p{L}\p{N}]|(?<=\p{N})[.,]\p{N})"#
    static let patterns: [(Kind, String)] = {
      let weekdayName = #"(?i:(?:mon|tues|wednes|thurs|fri|satur|sun)day)"#
      let weekday = #"(?i:\#(weekdayName)|mon|tues?|wed|thurs?|thu|fri|sat|sun)"#
      let fullMonth = #"(?i:january|february|april|june|july|september|october|november|december)"#
      let month =
        #"(?i:\#(fullMonth)|march|may|august|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec)(?:\.(?=,?\s?\d))?"#
      let gap = #"(?:,?\s|(?<=\.),?)"#
      let day = #"\d{1,2}(?i:st|nd|rd|th)?"#
      let calendar = [
        #"\d{4}[./-]\d{1,2}[./-]\d{1,2}(?:[tT]\d{2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:[zZ]|[-+]\d{2}(?::?\d{2})?)?)?"#,
        #"\d{1,2}[./]\d{1,2}[./]\d{2,4}|\d{1,2}/\d{1,2}"#,
        #"(?:\#(day)\s\#(month)|\#(month)\#(gap)\#(day))(?:\#(gap)(?:\d{4}|\d{2}))?"#,
        #"\#(month)\#(gap)\d{4}"#,
      ].joined(separator: "|")
      let date = [
        #"(?:\#(weekday)\.?\#(gap))?(?:\#(calendar))"#, weekdayName, fullMonth,
        #"(?=\p{Lu})(?:\#(weekday)|\#(month))"#, #"(?i:today|tomorrow|tonight|yesterday)"#,
      ].joined(separator: "|")
      let period = #"(?i:[ap](?:\.m\.?|m))"#
      let clock = #"\d{1,2}[:hH]\d{2}(?::\d{2}(?:[.,]\d+)?)?"#
      let dotted = #"\d{1,2}\.\d{2}(?:\.\d{2}(?:[.,]\d+)?)?"#
      let zone =
        #"(?i:UTC|GMT|CEST|CET|EST|EDT|CST|CDT|MST|MDT|PST|PDT|BST|IST|JST|AEST|AEDT|ACST|ACDT|AWST|NZST|NZDT)(?:[-+]\d{1,2}(?::?\d{2})?)?|[zZ]|[-+]\d{2}(?::?\d{2})?"#
      let time =
        #"(?:\#(clock)(?:\s?\#(period))?|(?:\#(dotted)|\d{1,2})\s?\#(period)|\#(dotted)(?=\.?\s?(?:\#(zone))\#(edge)))(?:\.?\s?(?:\#(zone)))?"#
      let figure = #"[-−+]?\#(unsigned)"#
      let codes =
        "AED|AFN|ALL|AMD|ANG|AOA|ARS|AUD|AWG|AZN|BAM|BBD|BDT|BGN|BHD|BIF|BMD|BND|BOB|BRL|BSD|BTN|BWP|BYN|BZD|CAD|CDF|CHF|CLP|CNY|COP|CRC|CUC|CUP|CVE|CZK|DJF|DKK|DOP|DZD|EGP|ERN|ETB|EUR|FJD|FKP|GBP|GEL|GHS|GIP|GMD|GNF|GTQ|GYD|HKD|HNL|HRK|HTG|HUF|IDR|ILS|INR|IQD|IRR|ISK|JMD|JOD|JPY|KES|KGS|KHR|KMF|KPW|KRW|KWD|KYD|KZT|LAK|LBP|LKR|LRD|LSL|LYD|MAD|MDL|MGA|MKD|MMK|MNT|MOP|MRU|MUR|MVR|MWK|MXN|MYR|MZN|NAD|NGN|NIO|NOK|NPR|NZD|OMR|PAB|PEN|PGK|PHP|PKR|PLN|PYG|QAR|RON|RSD|RUB|RWF|SAR|SBD|SCR|SDG|SEK|SGD|SHP|SLE|SLL|SOS|SRD|SSP|STN|SVC|SYP|SZL|THB|TJS|TMT|TND|TOP|TRY|TTD|TWD|TZS|UAH|UGX|USD|UYU|UZS|VES|VND|VUV|WST|XAF|XCD|XCG|XDR|XOF|XPF|XSU|YER|ZAR|ZMW|ZWG|ZWL"
      let unit = #"(?:[A-Za-z]{0,2}\p{Sc}|[A-Z]{3}|(?i:\#(codes)|Kč|S/|zł|Fr\.|kr))"#
      let amount =
        #"[-−+]?\#(unit)\s?(?:[-−+]?(?=\d)(?:\#(time)|\#(date))|\#(figure))(?:\s?\#(unit))?|\#(figure)\s?\#(unit)"#
      let number =
        #"\#(figure)(?:\s*[/–—−:-]\s*(?!(?:\#(time)|\#(date)|\#(amount))\#(edge))\#(figure))*(?:\s?%)?(?![.,]?\p{N})"#
      let host =
        #"(?:[\p{L}\p{N}-]+\.)+(?:\p{L}{2,}|(?i:xn)--[\p{L}\p{N}-]+)(?![@\p{L}\p{N}-])(?::\d+)?"#
      let path = #"[^\s<>"“”«»]"#
      let email =
        #"[\p{L}\p{N}._%+!#$&*/=?^\x60{|}~-][\p{L}\p{N}._%+!#$&'*/=?^\x60{|}~-]*@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+"#
      return [
        (
          .link, #"(?i:mailto):\#(path)+\?\#(path)*|(?i:https?)://\#(path)+|\#(host)[/?#]\#(path)*"#
        ),
        (.email, email), (.link, host), (.time, time), (.date, date), (.amount, amount),
        (.number, number),
      ]
    }()

    static func matches(in text: String) throws -> [(kind: Kind, range: NSRange)] {
      guard let tokens else { throw AssistanceFailure.unavailable }
      return try tokens.matches(in: text, range: NSRange(0..<text.utf16.count)).map { match in
        guard
          let index = patterns.indices.first(where: {
            match.range(at: $0 + 1).location != NSNotFound
          })
        else { throw AssistanceFailure.unavailable }
        return (patterns[index].0, match.range(at: index + 1))
      }
    }

    private static let tokens: NSRegularExpression? = {
      let alternatives = patterns.map { kind, pattern in
        let prefix = kind == .date || kind == .time ? "[.,]?" : ""
        return prefix + "(" + pattern + ")" + (kind == .number ? "" : edge)
      }.joined(separator: "|")
      return try? NSRegularExpression(
        pattern: #"(?:(?<![\p{L}\p{N}])|(?=[.,]\d))(?:\#(alternatives))"#)
    }()
  }
}
