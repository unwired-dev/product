import Foundation
import MailDomain

// Preserve the organizer and the invited mailbox's parameters for the iTIP reply.
public struct Invitation: Hashable, Sendable {
  public let uid, organizer: String
  public let summary, location: String?
  public let sequence: Int
  /// When the organizer wrote this version, which tells versions with one `sequence` apart.
  package let stamp: Double?
  /// It has a time stamp that cannot be read, or several.
  package let unclearStamp: Bool
  public let start: MeetingTime
  public let end: MeetingTime?
  public let recurrence: Double?
  /// The wall-clock time of a RECURRENCE-ID in a named time zone, as if it were UTC.
  package let recurrenceWallClock: Double?
  public let timeZone: String?
  public let weeklyStarts: [Double]?
  public let attendees: [String]
  public let cancelled: Bool
  public var ambiguous: Bool { weeklyStarts != nil && recurrence != nil }
  /// Whether a weekly rule of a calendar gives the same meetings. It does not when a clock change
  /// skips the hour of one.
  package let steady: Bool
  /// Whether a calendar can have the meeting as the organizer planned it.
  public var fitsCalendar: Bool { !cancelled && !ambiguous && steady }

  package var organizerName: String? {
    guard
      let name = organizerLine.parameters["CN"]?.trimmingCharacters(in: ["\""])
        .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
    else { return nil }
    return name
  }

  package func invites(_ address: String) -> Bool {
    !cancelled && !ambiguous
      && attendees.count(where: { $0.lowercased() == address.lowercased() }) == 1
  }

  private let organizerLine: Line
  private let title: Line?
  private let guests: [Line]

  private struct Line: Hashable {
    let name, value: String
    var parameters = [String: String]()

    init(_ raw: Substring) throws {
      var quoted = false
      var parts = [String]()
      var start = raw.startIndex
      for index in raw.indices {
        let ch = raw[index]
        if ch == "\"" { quoted.toggle() }
        if quoted || (ch != ";" && ch != ":") { continue }
        parts.append(String(raw[start..<index]))
        start = raw.index(after: index)
        if ch == ":" {
          guard parts[0].wholeMatch(of: #/[a-zA-Z0-9-]+/#) != nil else {
            throw MIMEFailure.malformed
          }
          name = parts[0].uppercased()
          value = String(raw[start...])
          for field in parts.dropFirst() {
            let pair = field.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0].wholeMatch(of: #/[a-zA-Z0-9-]+/#) != nil,
              parameters.updateValue(String(pair[1]), forKey: pair[0].uppercased()) == nil
            else { throw MIMEFailure.malformed }
          }
          return
        }
      }
      throw MIMEFailure.malformed
    }

    var written: String {
      name + parameters.keys.sorted().map { ";" + $0 + "=" + (parameters[$0] ?? "") }.joined() + ":"
        + value
    }

    var text: String {
      value.replacing(#/\\([\\;,nN])/#) { $0.1.lowercased() == "n" ? "\n" : String($0.1) }
    }

    var address: String? {
      guard value.prefix(7).lowercased() == "mailto:" else { return nil }
      // What follows "?" or "#" in the link is no address. One that belongs to it is encoded.
      guard !value.contains(where: { "?#".contains($0) }),
        let address = value.dropFirst(7).removingPercentEncoding, sendable(address)
      else { return nil }
      return address
    }

    var zone: String? {
      guard let id = parameters["TZID"]?.trimmingCharacters(in: ["\""]) else { return nil }
      return windowsZones[id] ?? id
    }

    func time() throws -> MeetingTime {
      let day = parameters["VALUE"]?.uppercased() == "DATE"
      let utc = value.hasSuffix("Z")
      guard parameters["RANGE"] == nil, !day || !utc, (day || utc) == (zone == nil),
        [nil, "DATE", "DATE-TIME"].contains(parameters["VALUE"]?.uppercased()),
        let tz = TimeZone(identifier: zone ?? "UTC")
      else { throw MIMEFailure.malformed }
      let format = Invitation.formatter(day)
      let input = String(value.dropLast(utc ? 1 : 0))
      guard let wall = format.date(from: input), format.string(from: wall) == input else {
        throw MIMEFailure.malformed
      }
      if zone == nil { return MeetingTime(wall, allDay: day) }
      var local = Calendar(identifier: .gregorian)
      local.timeZone = tz
      guard let date = local.date(from: Invitation.wallTime(wall)) else {
        throw MIMEFailure.malformed
      }
      return MeetingTime(date, allDay: day)
    }
  }

  private static let units: Set<Calendar.Component> = [
    .year, .month, .day, .hour, .minute, .second,
  ]

  private static func wallTime(_ date: Date) -> DateComponents {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    return utc.dateComponents(units, from: date)
  }

  private static func formatter(_ day: Bool) -> DateFormatter {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = day ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss"
    format.timeZone = .gmt
    return format
  }

  /// Whether it is a guest's response, such as the copy in Sent of one sent here.
  package static func isReply(_ calendar: String) -> Bool {
    // A damaged calendar can name another method on a line that is not understood.
    let methods = unfold(calendar).split(separator: "\n").filter {
      $0.trimmingCharacters(in: .whitespaces).uppercased().starts(with: #/METHOD[:;]/#)
    }
    guard methods.count == 1, let lines = outline(calendar),
      let method = lines.first(where: { $0.line.name == "METHOD" })
    else { return false }
    return method.parents == ["VCALENDAR"] && lines.count(where: { $0.parents.isEmpty }) == 1
      && method.line.value.trimmingCharacters(in: .whitespaces).uppercased() == "REPLY"
  }

  /// Who organizes the calendar's one event, also when the rest of it is not understood.
  package static func organizer(_ calendar: String) -> String? {
    guard let lines = outline(calendar) else { return nil }
    let events = lines.count { $0.line.name == "BEGIN" && $0.line.value.uppercased() == "VEVENT" }
    let organizers = lines.filter {
      $0.line.name == "ORGANIZER" && $0.parents == ["VCALENDAR", "VEVENT"]
    }
    return events == 1 && organizers.count == 1 ? organizers[0].line.address : nil
  }

  /// The lines that are understood, each with the components around it. Nil when those do not nest
  /// or nest too deep.
  private static func outline(_ calendar: String) -> [(line: Line, parents: [String])]? {
    var stack = [String](), lines = [(line: Line, parents: [String])]()
    for raw in unfold(calendar).split(separator: "\n") {
      guard let line = try? Line(raw) else { continue }
      let value = line.value.uppercased()
      if line.name == "END" {
        guard stack.popLast() == value else { return nil }
        continue
      }
      lines.append((line, stack))
      if line.name == "BEGIN" {
        guard stack.count <= 16 else { return nil }
        stack.append(value)
      }
    }
    return stack.isEmpty ? lines : nil
  }

  private static func unfold(_ calendar: String) -> String {
    calendar.replacing("\r\n", with: "\n").replacing(#/\n[ \t]/#, with: "")
  }

  package init(_ calendar: String) throws {
    guard calendar.utf8.count <= 256 * 1024, !calendar.contains("\u{fffd}") else {
      throw MIMEFailure.limit
    }
    let unfolded = Self.unfold(calendar)
    var stack = [String](), fields = [String: [Line]](), method: String?
    var opened = false, event = false, version = false
    for raw in unfolded.split(separator: "\n") {
      guard raw.utf8.count <= 8192, !raw.contains(where: \.isNewline), !raw.contains("\0") else {
        throw MIMEFailure.malformed
      }
      let line = try Line(raw)
      let value = line.value.uppercased()
      switch line.name {
      case "BEGIN":
        if stack.isEmpty {
          guard !opened, value == "VCALENDAR" else { throw MIMEFailure.malformed }
          opened = true
        } else if value == "VEVENT" {
          guard !event, stack == ["VCALENDAR"] else { throw MIMEFailure.malformed }
          event = true
        } else if value == "VCALENDAR" || stack.count > 16 {
          throw MIMEFailure.malformed
        }
        stack.append(value)
      case "END":
        guard stack.popLast() == value else { throw MIMEFailure.malformed }
      case "VERSION" where stack == ["VCALENDAR"]:
        guard !version, value == "2.0" else { throw MIMEFailure.malformed }
        version = true
      case "METHOD":
        guard method == nil, stack == ["VCALENDAR"] else { throw MIMEFailure.malformed }
        method = value
      default:
        guard !stack.isEmpty else { throw MIMEFailure.malformed }
        if stack.last == "VEVENT" { fields[line.name, default: []].append(line) }
      }
    }
    func one(_ key: String) throws -> Line? {
      guard (fields[key]?.count ?? 0) <= 1 else { throw MIMEFailure.malformed }
      return fields[key]?.first
    }
    let status = try one("STATUS")?.value.uppercased()
    let sequenceText = try one("SEQUENCE")?.value ?? "0"
    guard stack.isEmpty, event, version, method == "REQUEST" || method == "CANCEL",
      method == "CANCEL" ? status == nil || status == "CANCELLED" : status != "CANCELLED",
      let uid = try one("UID")?.value, !uid.trimmingCharacters(in: .whitespaces).isEmpty,
      sequenceText.wholeMatch(of: #/[0-9]+/#) != nil, let sequence = Int(sequenceText),
      sequence <= 9_007_199_254_740_991,
      let organizer = try one("ORGANIZER"), let address = organizer.address,
      let startLine = try one("DTSTART"), fields["RDATE"] == nil, fields["EXDATE"] == nil,
      fields["EXRULE"] == nil
    else { throw MIMEFailure.malformed }
    self.uid = uid
    self.sequence = sequence
    let stamps = fields["DTSTAMP"] ?? []
    let stamp = stamps.count == 1 && stamps[0].value.hasSuffix("Z") ? try? stamps[0].time().at : nil
    self.stamp = stamp
    unclearStamp = stamp == nil && !stamps.isEmpty
    self.organizer = address
    organizerLine = organizer
    cancelled = method == "CANCEL"
    title = try one("SUMMARY")
    summary = title?.text
    location = try one("LOCATION")?.text
    guests = fields["ATTENDEE"] ?? []
    attendees = guests.compactMap(\.address)
    let start = try startLine.time()
    self.start = start
    timeZone = startLine.zone
    let recurrenceLine = try one("RECURRENCE-ID")
    let occurrence = try recurrenceLine?.time()
    guard occurrence == nil || occurrence?.allDay == start.allDay else {
      throw MIMEFailure.malformed
    }
    recurrence = occurrence?.at
    recurrenceWallClock =
      recurrenceLine?.zone == nil
      ? nil : try recurrenceLine.map { try Line("RECURRENCE-ID:" + $0.value + "Z").time().at }
    let finish = try one("DTEND")?.time()
    if let duration = try one("DURATION") {
      guard finish == nil else { throw MIMEFailure.malformed }
      let seconds = try Self.seconds(duration.value, day: start.allDay)
      end = MeetingTime(
        Date(timeIntervalSince1970: start.at / 1000 + seconds), allDay: start.allDay)
    } else {
      guard finish == nil || (finish?.allDay == start.allDay && (finish?.at ?? 0) > start.at) else {
        throw MIMEFailure.malformed
      }
      end = finish
    }
    let weekly = try one("RRULE").map {
      try Self.weekly($0.value, start: start, line: startLine)
    }
    (weeklyStarts, steady) = (weekly?.starts, weekly?.steady ?? true)
  }

  private static func seconds(_ duration: String, day: Bool) throws -> Double {
    if day, let days = duration.wholeMatch(of: #/\+?P([0-9]{1,6})([DW])/#),
      let count = Double(days.1), count > 0
    {
      return count * (days.2 == "W" ? 7 : 1) * 86400
    }
    guard !day,
      let time = duration.wholeMatch(
        of: #/\+?PT(?:([0-9]{1,6})H)?(?:([0-9]{1,6})M)?(?:([0-9]{1,6})S)?/#)
    else { throw MIMEFailure.malformed }
    let seconds =
      (Double(time.1 ?? "") ?? 0) * 3600 + (Double(time.2 ?? "") ?? 0) * 60
      + (Double(time.3 ?? "") ?? 0)
    guard seconds > 0 else { throw MIMEFailure.malformed }
    return seconds
  }

  private static func weekly(_ raw: String, start: MeetingTime, line: Line) throws
    -> (starts: [Double], steady: Bool)
  {
    var rule = [String: String]()
    for item in raw.uppercased().split(separator: ";", omittingEmptySubsequences: false) {
      let pair = item.split(separator: "=", maxSplits: 1)
      guard pair.count == 2, rule.updateValue(String(pair[1]), forKey: String(pair[0])) == nil
      else { throw MIMEFailure.malformed }
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = line.zone.flatMap(TimeZone.init(identifier:)) ?? .gmt
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    let wall = String(line.value.prefix(15))
    guard let first = formatter(false).date(from: wall) else { throw MIMEFailure.malformed }
    let days = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
    let weekday = days[utc.component(.weekday, from: first) - 1]
    guard !start.allDay, rule.removeValue(forKey: "FREQ") == "WEEKLY",
      rule.removeValue(forKey: "INTERVAL") ?? "1" == "1",
      rule.removeValue(forKey: "BYDAY") ?? weekday == weekday,
      days.contains(rule.removeValue(forKey: "WKST") ?? "MO"), rule.count == 1
    else { throw MIMEFailure.malformed }
    let count = rule["COUNT"].flatMap { $0.wholeMatch(of: #/[1-9][0-9]{0,3}/#) }.flatMap {
      Int($0.output)
    }
    let until = try rule["UNTIL"].map { try Line(Substring("UNTIL:" + $0)).time().at }
    guard count != nil || (until ?? -.infinity) >= start.at else { throw MIMEFailure.malformed }
    // Step through the declared wall time, so a gap skips one week without
    // shifting the hour (or the weekday) of all subsequent occurrences.
    var starts = [start.at], candidate = first, steady = true
    var skips =
      calendar.dateComponents(units, from: Date(timeIntervalSince1970: start.at / 1000))
      != wallTime(first)
    while starts.count != count {
      candidate.addTimeInterval(7 * 86400)
      let components = wallTime(candidate)
      guard let date = calendar.date(from: components) else { throw MIMEFailure.malformed }
      if calendar.dateComponents(units, from: date) != components {
        skips = true
        continue
      }
      let at = (date.timeIntervalSince1970 * 1000).rounded()
      if let until, at > until { break }
      guard starts.count < 9999 else { throw MIMEFailure.malformed }
      starts.append(at)
      if skips { steady = false }
    }
    return (starts, steady)
  }

  package func reply(_ choice: InvitationChoice, from address: String, at date: Date) throws
    -> String
  {
    let matches = guests.filter { $0.address?.lowercased() == address.lowercased() }
    guard !cancelled, !ambiguous, matches.count == 1, var guest = matches.first else {
      throw MIMEFailure.malformed
    }
    guest.parameters["RSVP"] = nil
    guest.parameters["PARTSTAT"] = choice.rawValue.uppercased()
    func stamp(_ date: Date, day: Bool = false) -> String {
      Self.formatter(day).string(from: date) + (day ? "" : "Z")
    }
    func time(_ name: String, _ at: Double) -> String {
      name + (start.allDay ? ";VALUE=DATE:" : ":")
        + stamp(Date(timeIntervalSince1970: at / 1000), day: start.allDay)
    }
    var lines = [
      "BEGIN:VCALENDAR", "PRODID:-//Unwired//Unwired Mail//EN", "VERSION:2.0", "METHOD:REPLY",
      "BEGIN:VEVENT", "UID:" + uid, "SEQUENCE:\(sequence)", "DTSTAMP:" + stamp(date),
      time("DTSTART", start.at),
    ]
    if let recurrence { lines.append(time("RECURRENCE-ID", recurrence)) }
    if let end { lines.append(time("DTEND", end.at)) }
    lines += [organizerLine.written, guest.written]
    if let title { lines.append(title.written) }
    lines += ["END:VEVENT", "END:VCALENDAR"]
    var output = ""
    for line in lines {
      var length = 0
      for scalar in line.unicodeScalars {
        if length + scalar.utf8.count > 75 { output += "\r\n "; length = 1 }
        output.unicodeScalars.append(scalar)
        length += scalar.utf8.count
      }
      output += "\r\n"
    }
    return output
  }
}
