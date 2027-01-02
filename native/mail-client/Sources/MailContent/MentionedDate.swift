import Foundation
import MailDomain

/// A date that the text of a message names.
package struct MentionedDate: Equatable, Sendable {
  /// Where the text names it, with its time, in UTF-16 units.
  package let range: Range<Int>
  /// The date on this device, or each date it can mean, in order.
  package let days: [CalendarDate]
  /// The instant on each date that its time in another time zone moved, where there is only one.
  package let moments: [CalendarDate: Date]

  /// Reads only fixed forms and marks nothing it does not know. Text quoted from older mail is left
  /// out, as its dates count from another day.
  ///
  /// - Parameters:
  ///   - sent: The message's `Date` header. Relative dates count from the sender's own day.
  ///   - languages: This device's languages. English is always read.
  package static func all(
    in text: String, sent: String?, received: Date, zone: TimeZone, languages: [Locale]
  ) -> [Self] {
    // Outlook ends its lines with two characters. The places stay the same.
    let text = String(text.prefix(100_000)).replacing("\r\n", with: " \n")
    let source = text as NSString
    let words = Words(languages)
    let anchors = anchors(sent: sent, received: received, zone: zone)
    var taken = quoted(in: text)
    var found = [Self]()
    for form in Form.allCases {
      for match in matches(of: words.pattern(form), in: text)
      where !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
        let mention = Mention(match: match, source: source, words: words, form: form)
        // A phrase that is not read as a whole must not have a part of it read.
        taken.append(match.range)
        let written = mention.days(from: anchors)
        guard !written.isEmpty else { continue }
        let zones = mention.zones
        let moments = Dictionary(
          grouping: zones.flatMap { zone in written.compactMap { mention.moment($0, in: zone) } },
          by: { Day($0, in: zone) })
        let days = moments.isEmpty ? written : Set(moments.keys)
        guard days.count <= 4 else { continue }
        found.append(
          Self(
            range: mention.range,
            days: days.sorted().map(\.date),
            moments: days == written
              ? [:]
              : Dictionary(
                uniqueKeysWithValues: moments.filter { $0.value.count == 1 }
                  .map { ($0.key.date, $0.value[0]) })))
        if found.count == 200 { return found.sorted { $0.range.lowerBound < $1.range.lowerBound } }
      }
    }
    return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
  }

  /// The sender's day. A server that writes the time in UTC does not say which day it was there.
  private static func anchors(sent: String?, received: Date, zone: TimeZone) -> Set<Day> {
    guard
      let match = sent?.firstMatch(
        of: #/(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{1,2}):(\d\d)(?::\d\d)?\s*([+-]\d{4})?/#),
      let month = Words.english.shortMonthSymbols.firstIndex(of: match.2.capitalized),
      let day = Int(match.1).flatMap({ Day(Int(match.3) ?? 0, month + 1, $0) })
    else { return [Day(received, in: zone)] }
    if let offset = match.6.flatMap({ Int($0) }), offset != 0 { return [day] }
    let time = TimeInterval((Int(match.4) ?? 0) * 3600 + (Int(match.5) ?? 0) * 60)
    return [day, Day(Date(timeIntervalSince1970: day.start + time), in: zone)]
  }

  private static func matches(of pattern: String, in text: String) -> [NSTextCheckingResult] {
    guard
      let expression = try? NSRegularExpression(
        pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
    else {
      assertionFailure(pattern)
      return []
    }
    return expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
  }

  /// The quoted lines with the line that introduces them, and all that follows an older message's
  /// own headers.
  private static func quoted(in text: String) -> [NSRange] {
    let from = "From|Von|De|Da|Van|Od|Från|Fra"
    let subject =
      "Subject|Betreff|Objet|Asunto|Oggetto|Assunto|Předmět|Onderwerp|Ämne|Emne|Temat"
    let end = [
      #"^[^\w\n]*(?:\#(from))\s?:.*\n(?:.*\n){1,5}?[^\w\n]*(?:\#(subject))\s?:"#,
      #"^[ \t]*-{3,}[ \t]*\p{L}[\p{L} ]+-{3,}[ \t]*$"#,
      #"^[ \t]*On\b.{5,200}\n?.{0,200}\bwrote:[ \t]*$(?!\s*>)"#,
    ].flatMap { matches(of: $0, in: text).prefix(1) }.map(\.range.location).min()
    let length = text.utf16.count
    return matches(of: #"^[ \t]*>.*$"#, in: text).map(\.range)
      + matches(of: #"(?:^.+\n)?^.*:[ \t]*\n\s*(?=>)"#, in: text).map(\.range)
      + (end.map { [NSRange(location: $0, length: length - $0)] } ?? [])
  }
}

/// A day as its distance from 1 January 1970.
private struct Day: Hashable, Comparable {
  private static let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()
  let number: Int
  var start: TimeInterval { TimeInterval(number) * 86400 }
  /// From 0 for Sunday.
  var weekday: Int { ((number + 4) % 7 + 7) % 7 }
  var date: CalendarDate { CalendarDate(Date(timeIntervalSince1970: start), in: .gmt) }

  init(number: Int) { self.number = number }

  init(_ date: Date, in zone: TimeZone) {
    let offset = TimeInterval(zone.secondsFromGMT(for: date))
    number = Int(((date.timeIntervalSince1970 + offset) / 86400).rounded(.down))
  }

  init?(_ year: Int, _ month: Int, _ day: Int) {
    let parts = DateComponents(year: year, month: month, day: day)
    guard parts.isValidDate(in: Self.calendar), let date = Self.calendar.date(from: parts)
    else { return nil }
    self.init(date, in: .gmt)
  }

  static func + (day: Self, distance: Int) -> Self { Self(number: day.number + distance) }
  static func < (left: Self, right: Self) -> Bool { left.number < right.number }
}

/// In the order in which they claim a text. `refused` names a weekday but no one date.
private enum Form: CaseIterable {
  case refused, yearFirst, dayMonth, monthDay, slashed, dotted, weekday, relative
}

private struct Words {
  static let english = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }()
  /// The places that use a time zone's abbreviation. Senders also write the winter one in summer.
  static let zones = [
    "UTC": ["GMT"], "GMT": ["GMT"], "Z": ["GMT"],
    "PT": ["America/Los_Angeles"], "PST": ["America/Los_Angeles"], "PDT": ["America/Los_Angeles"],
    "MT": ["America/Denver"], "MST": ["America/Denver"], "MDT": ["America/Denver"],
    "CT": ["America/Chicago"], "CST": ["America/Chicago", "Asia/Shanghai"],
    "CDT": ["America/Chicago"],
    "ET": ["America/New_York"], "EST": ["America/New_York"], "EDT": ["America/New_York"],
    "WET": ["Europe/Lisbon"], "WEST": ["Europe/Lisbon"],
    "BST": ["Europe/London"], "CET": ["Europe/Paris"], "CEST": ["Europe/Paris"],
    "EET": ["Europe/Athens"], "EEST": ["Europe/Athens"],
    "IST": ["Asia/Kolkata", "Asia/Jerusalem", "Europe/Dublin"],
    "JST": ["Asia/Tokyo"], "KST": ["Asia/Seoul"], "SGT": ["Asia/Singapore"],
    "AEST": ["Australia/Sydney"], "AEDT": ["Australia/Sydney"],
  ]

  private(set) var months = [String: Int]()
  /// Full and short names, which only a date beside them makes certain.
  private(set) var weekdays = [String: Int]()
  private(set) var relative = [
    "the day after tomorrow": 2, "day after tomorrow": 2, "tomorrow": 1, "today": 0, "tonight": 0,
    "yesterday": -1, "the day before yesterday": -2, "day before yesterday": -2,
  ]
  /// How a language writes a name, as its other spellings can be other words.
  private var spellings = [String: String]()
  /// Whether this device's region writes 12. 11. for a day and its month.
  private let dots: Bool

  init(_ languages: [Locale]) {
    dots = languages.contains {
      DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: $0)?.contains(".") == true
    }
    let english = Self.english
    add(english.monthSymbols + ["Sept"], to: \.months)
    months["sept"] = 8
    add(english.shortMonthSymbols, to: \.months)
    add(english.weekdaySymbols, to: \.weekdays)
    add(english.shortWeekdaySymbols, to: \.weekdays)
    for language in languages where language.language.languageCode != .english {
      var calendar = Calendar(identifier: .gregorian)
      calendar.locale = language
      // A short name can be another word, such as "pro" and "ne" in Czech.
      add(calendar.monthSymbols, to: \.months)
      add(calendar.standaloneMonthSymbols, to: \.months)
      add(calendar.weekdaySymbols, to: \.weekdays)
      add(calendar.standaloneWeekdaySymbols, to: \.weekdays)
      let formatter = RelativeDateTimeFormatter()
      formatter.locale = language
      formatter.dateTimeStyle = .named
      for distance in -2...2 {
        let word = formatter.localizedString(from: DateComponents(day: distance))
        guard word.rangeOfCharacter(from: .decimalDigits) == nil,
          relative[word.lowercased()] == nil
        else { continue }
        relative[word.lowercased()] = distance
        spellings[word.lowercased()] = word
      }
    }
  }

  private mutating func add(_ names: [String], to list: WritableKeyPath<Self, [String: Int]>) {
    for (index, name) in names.enumerated() {
      let name = name.trimmingCharacters(in: .punctuationCharacters)
      let key = name.lowercased()
      guard !key.isEmpty, self[keyPath: list][key] == nil else { continue }
      self[keyPath: list][key] = index
      spellings[key] = name
    }
  }

  /// Whether a name is written as its language does, at a sentence's start, or in capitals. A long
  /// one is no other word, however it is written.
  func accepts(_ word: String, startsSentence: Bool) -> Bool {
    guard let name = spellings[word.lowercased()] else { return true }
    return word == name || word == name.uppercased()
      || (word == word.lowercased() && word.count > 5)
      || (startsSentence && word == name.prefix(1).uppercased() + name.dropFirst())
  }

  func pattern(_ form: Form) -> String {
    func any(_ names: some Sequence<String>) -> String {
      names.sorted { ($0.count, $0) > ($1.count, $1) }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
    }
    func time(_ name: String) -> String {
      let end = #"\d{1,2}(?::\d\d)?\s?(?<\#(name)EndHalf>[ap]\.?m\b\.?)"#
      return #"(?<\#(name)Hour>\d{1,2})(?:[:.](?<\#(name)Minute>\d\d)(?::\d\d(?:\.\d+)?)?"#
        + #"(?:\s?(?<\#(name)Half>[ap]\.?m\b\.?))?|\s?(?<\#(name)OnlyHalf>[ap]\.?m\b\.?)"#
        + #"|(?=\s?[-–]\s?\#(end)))(?:(?<!:\d\d:\d\d|T\d\d:\d\d|:\d\d\.\d{1,9})\s?[-–]\s?(?<\#(name)End>\d{1,2})(?::\d\d)?"#
        + #"(?:\s?(?<\#(name)Last>[ap]\.?m\b\.?))?)?"#
        + #"(?:\s?\(?(?<\#(name)Zone>(?:UTC|GMT)\s?[+−-]\s?\d{1,2}(?::?\d\d)?"#
        + #"|[+-]\d\d:?\d\d|(?:\#(any(Self.zones.keys)))\b)\)?)?"#
    }
    let weekday = any(weekdays.keys), month = any(months.keys)
    let fullDays = any(Self.english.weekdaySymbols)
    let before = #"(?:\#(time("before")),?\s+(?:on\s+)?)?"#
    let named = #"(?:\b(?<weekday>\#(weekday))\b\.?,?\s+(?:the\s+)?)?"#
    let beside = #"(?:,?\s+\(?(?<beside>\#(any(weekdays.keys.filter { $0.count > 3 })))\b\)?)?"#
    let after = #"(?:(?:,?\s+(?:at\s+|from\s+|@\s*|\()?|T)\#(time("after")))?"#
    let day = #"(?<day>\d{1,2})(?:st|nd|rd|th|\.)?(?:\s?[-–]\s?\d{1,2}(?:st|nd|rd|th|\.)?)?"#
    let year = #"(?:,?\s+(?<year>(?:19|20)\d\d)(?![\d:]))?"#
    let part = #"(?:\s+(?:morning|afternoon|evening|night)\b)?"#
    let left = #"(?<![\p{L}\p{N}_/@#$€£=&+-]|\d[.,:])"#
    let right = #"(?![\p{L}\p{N}_/@%]|[-.,:]\d|-\p{L})"#
    let core =
      switch form {
      case .refused:
        #"(?:every|each|most|any|black|good|cyber|following|weeks? (?:on|from))\s+(?:\#(fullDays))"#
          + #"|(?:\#(fullDays))\s+(?:week|fortnight|after next|before last)"#
          + #"|(?:\#(fullDays))\s*(?:[-–—]|to|through|thru|until)\s*(?:\#(fullDays))"#
      case .yearFirst:
        before + named
          + #"(?<year>(?:19|20)\d\d)(?<mark>[-/.])(?<month>\d{1,2})\k<mark>(?<day>\d{1,2})"#
          + beside + after
      case .dayMonth:
        before + named + day + #"\s*(?:(?:of|de)\s+|d[’'])?\b(?<month>\#(month))\b\.?"# + year
          + beside + after
      case .monthDay:
        before + named + #"(?<month>\#(month))\b\.?\s+(?:the\s+)?"# + day + #"(?![\d:]|\.\d)"#
          + year + beside + after
      case .slashed:
        before + named
          + #"(?<day>\d{1,2})(?<mark>[/-])(?<month>\d{1,2})(?:\k<mark>(?<year>(?:19|20)?\d\d))?"#
          + beside + after
      case .dotted:
        before + named
          + #"(?<day>\d{1,2})\.\s?(?<month>\d{1,2})\.(?!\d{1,3}(?!\d))(?:\s?(?<year>(?:19|20)\d\d))?"#
          + beside + after
      case .weekday:
        before + #"(?:(?<week>this coming|this|next|coming|last|past)\s+)?(?<weekday>\#(fullDays))"#
          + #"\b(?:,?\s+(?:the\s+)?(?<day>\d{1,2})(?:st|nd|rd|th)\b)?"# + part
          + #"(?:\s+(?<later>next week)\b)?"# + after
      case .relative:
        before + #"(?<relative>\#(any(relative.keys)))\b"# + part + beside + after
      }
    // No phrase goes on after an empty line, or in the next cell of a table.
    return "\(left)(?:\(core))\(right)"
      .replacing(#"\s"#, with: #"(?:(?!\n[^\S\n]*\n)\s)"#)
  }

  /// Whether a day and a month without a year or a name stand for a date.
  func takesDots(year: Bool) -> Bool { dots || year }
}

/// One phrase that has the form of a date.
private struct Mention {
  let match: NSTextCheckingResult
  let source: NSString
  let words: Words
  let form: Form

  /// Without the full stop of its sentence.
  var range: Range<Int> {
    let end = match.range.upperBound
    let stops = form != .dotted && text("afterHour") == nil && source.character(at: end - 1) == 46
    return match.range.lowerBound..<(stops ? end - 1 : end)
  }

  private func text(_ name: String) -> String? {
    let range = match.range(withName: name)
    return range.location == NSNotFound ? nil : source.substring(with: range)
  }

  private func number(_ name: String) -> Int? { text(name).flatMap { Int($0) } }

  private func follows(_ pattern: String, at location: Int) -> Bool {
    let start = max(0, location - 20)
    let before = source.substring(with: NSRange(location: start, length: location - start))
    return before.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
      || (location == 0 && pattern.hasPrefix("^"))
  }

  private func index(_ name: String, in list: [String: Int]) -> Int? {
    guard let word = text(name), let index = list[word.lowercased()] else { return nil }
    let location = match.range(withName: name).location
    return words.accepts(
      word, startsSentence: location == 0 || follows(#"[.!?:\n]\s*$"#, at: location))
      ? index : nil
  }

  /// The dates it can mean, written by someone for whom it was one of `anchors`.
  func days(from anchors: Set<Day>) -> Set<Day> {
    if form == .refused { return [] }
    let weekday = index("weekday", in: words.weekdays) ?? index("beside", in: words.weekdays)
    var days = Set<Day>()
    for anchor in anchors {
      switch form {
      case .refused: break
      case .relative:
        guard let distance = index("relative", in: words.relative) else { return [] }
        days.insert(anchor + distance)
      case .weekday:
        guard let weekday else { return [] }
        days.formUnion(self.days(on: weekday, from: anchor))
      case .yearFirst, .dayMonth, .monthDay, .slashed, .dotted:
        let dates = pairs.flatMap { self.dates($0.day, $0.month, near: anchor) }
          .filter { weekday == nil || $0.weekday == weekday }
        let recent = dates.filter { text("year") != nil || $0 >= anchor + -90 }
        days.formUnion(recent.isEmpty && weekday != nil ? dates : recent)
      }
    }
    guard let weekday, form == .relative else { return days }
    return days.filter { $0.weekday == weekday }
  }

  /// The day and month, both ways round where a sender can mean either.
  private var pairs: [(day: Int, month: Int)] {
    guard let day = number("day") else { return [] }
    switch form {
    case .dayMonth, .monthDay:
      return index("month", in: words.months).map { [(day, $0 + 1)] } ?? []
    case .slashed:
      guard let month = number("month") else { return [] }
      if let year = text("year") {
        guard text("mark") == "/" || year.count == 4 else { return [] }
      } else {
        // Otherwise it can be a fraction or a score.
        let cue = #"\b(?:on|by|before|after|until|till|from|since|due|le|el|em|dia|del)\s+$"#
        guard text("mark") == "/", (day, month) != (24, 7),
          text("weekday") != nil || text("afterHour") != nil
            || follows(cue, at: match.range(withName: "day").location)
        else { return [] }
      }
      return [(day, month), (month, day)]
    case .dotted where !words.takesDots(year: text("year") != nil): return []
    default: return number("month").map { [(day, $0)] } ?? []
    }
  }

  /// Without a year, the date is at most nine months away.
  private func dates(_ day: Int, _ month: Int, near anchor: Day) -> [Day] {
    if let year = number("year") {
      return [Day(year < 100 ? 2000 + year : year, month, day)].compactMap(\.self)
    }
    return (-1...1).compactMap { Day(anchor.date.year + $0, month, day) }
      .filter { abs($0.number - anchor.number) <= 275 }
  }

  private func days(on weekday: Int, from anchor: Day) -> Set<Day> {
    let next = anchor + ((weekday - anchor.weekday + 6) % 7 + 1)
    let last = next + (weekday == anchor.weekday ? -14 : -7)
    if let day = number("day") {
      return Set(
        [last, last + 7, next, next + 7, next + 14, next + 21, next + 28]
          .filter { $0.date.day == day && $0 >= last }.prefix(1))
    }
    /// The weekday in a later or earlier week, which can start on Monday or Sunday.
    func week(_ distance: Int) -> Set<Day> {
      let monday = anchor + (-((anchor.weekday + 6) % 7) + (weekday + 6) % 7)
      let sunday = anchor + (weekday - anchor.weekday)
      return [monday + 7 * distance, sunday + 7 * distance]
    }
    if text("later") != nil { return week(1) }
    switch text("week")?.lowercased() {
    case "next": return week(1).union([next])
    case "last", "past": return week(-1).union([last])
    case "coming", "this coming": return [next]
    case "this":
      let days = week(0), ahead = days.filter { $0 >= anchor }
      return ahead.isEmpty ? days : ahead
    default: return weekday == anchor.weekday ? [anchor, next] : [next]
    }
  }

  private var side: String { text("afterZone") == nil ? "before" : "after" }

  /// The time zones its time can be in. Empty when it has no time or names no zone.
  var zones: [TimeZone] {
    guard let name = text(side + "Zone")?.uppercased(), time != nil else { return [] }
    if let places = Words.zones[name] { return places.compactMap(TimeZone.init(identifier:)) }
    guard
      let match = name.replacing("−", with: "-").firstMatch(of: #/([+-])\s?(\d{1,2}):?(\d\d)?$/#),
      let hours = Int(match.2), hours <= 14
    else { return [] }
    let seconds = hours * 3600 + (match.3.flatMap { Int($0) } ?? 0) * 60
    return TimeZone(secondsFromGMT: match.1 == "-" ? -seconds : seconds).map { [$0] } ?? []
  }

  /// When it starts.
  private var time: (hour: Int, minute: Int)? {
    guard var hour = number(side + "Hour") else { return nil }
    let minute = number(side + "Minute") ?? 0
    var afternoon = (text(side + "Half") ?? text(side + "OnlyHalf")).map { isAfternoon($0) }
    if afternoon == nil, let last = text(side + "Last"), let end = number(side + "End") {
      // 11–1 PM starts in the morning.
      afternoon = isAfternoon(last) != (hour % 12 > end % 12)
    }
    if let afternoon {
      guard (1...12).contains(hour) else { return nil }
      hour = hour % 12 + (afternoon ? 12 : 0)
    }
    return hour < 24 && minute < 60 ? (hour, minute) : nil
  }

  private func isAfternoon(_ half: String) -> Bool { half.lowercased().hasPrefix("p") }

  func moment(_ day: Day, in zone: TimeZone) -> Date? {
    guard let time else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let date = day.date
    return calendar.date(
      from: DateComponents(
        year: date.year, month: date.month, day: date.day, hour: time.hour, minute: time.minute))
  }
}
