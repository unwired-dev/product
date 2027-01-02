import Foundation
import MailContent
import MailDomain
import Testing

/// Every message here was sent on Monday 9 November 2026 and is read in Prague.
@Suite struct MentionedDateTests {
  private static let prague = TimeZone(identifier: "Europe/Prague")!

  private func read(
    _ text: String, sent: String? = "Mon, 9 Nov 2026 09:12:00 +0100",
    received: String = "2026-11-09T08:12:00Z", zone: TimeZone = Self.prague,
    languages: [String] = ["en_US"]
  ) throws -> [MentionedDate] {
    MentionedDate.all(
      in: text, sent: sent, received: try Date(received, strategy: .iso8601), zone: zone,
      languages: languages.map(Locale.init(identifier:)))
  }

  /// Each marked phrase with its dates, as in `Thursday: 2026-11-12`.
  private func marks(_ text: String, _ dates: [MentionedDate]) -> [String] {
    dates.map { mention in
      let phrase = (text as NSString).substring(with: NSRange(mention.range))
      let days = mention.days.map { "\($0.year)-\($0.month)-\($0.day)" }
      return "\(phrase): \(days.joined(separator: " or "))"
    }
  }

  @Test(arguments: [
    ("Can you confirm Thursday at 17:00 for the keys?", "Thursday at 17:00: 2026-11-12"),
    ("It starts on 2026-11-12.", "2026-11-12: 2026-11-12"),
    ("See you 12 November 2026!", "12 November 2026: 2026-11-12"),
    ("Thursday, November 12th, 2026 at 5 p.m. works", nil),
    ("The 12th of November", "12th of November: 2026-11-12"),
    ("We arrive Nov 12–14.", "Nov 12–14: 2026-11-12"),
    ("Amount due 2 140 Kč by 21 Nov.", "21 Nov: 2026-11-21"),
    ("Happy new year, see you on 5 January", "5 January: 2027-1-5"),
    ("Your order of 20 October shipped", "20 October: 2026-10-20"),
    ("It was Thursday 12 March.", "Thursday 12 March: 2026-3-12"),
    ("due 25/12/2026", "25/12/2026: 2026-12-25"),
    ("on Thursday 11/12", "Thursday 11/12: 2026-11-12"),
    ("Dinner tomorrow?", "tomorrow: 2026-11-10"),
    ("the day after tomorrow", "the day after tomorrow: 2026-11-11"),
    ("Thursday next week", "Thursday next week: 2026-11-19"),
    ("last Friday", "last Friday: 2026-11-6"),
    ("this Friday", "this Friday: 2026-11-13"),
    ("Saturday the 21st", "Saturday the 21st: 2026-11-21"),
  ])
  func readsACertainDate(text: String, mark: String?) throws {
    let found = marks(text, try read(text))
    #expect(found == [mark ?? "Thursday, November 12th, 2026 at 5 p.m.: 2026-11-12"])
  }

  @Test(arguments: [
    ("Are you free on 11/12 for the keys?", "11/12: 2026-11-12 or 2026-12-11"),
    ("See you at 17:00 on 11/12.", "17:00 on 11/12: 2026-11-12 or 2026-12-11"),
    ("Paid 03/04/2026", "03/04/2026: 2026-3-4 or 2026-4-3"),
    ("Let's meet Monday.", "Monday: 2026-11-9 or 2026-11-16"),
    ("next Thursday", "next Thursday: 2026-11-12 or 2026-11-19"),
  ])
  func asksAboutAnAmbiguousDate(text: String, mark: String) throws {
    #expect(marks(text, try read(text)) == [mark])
  }

  @Test(arguments: [
    "Support is there 24/7 and 3/4 of you agree.", "Every Thursday, or on Thursdays",
    "Black Friday and Cyber Monday", "Open Monday to Friday 9–17", "Thursday 13 November",
    "31/11/2026 and 30 February", "Version 10.11.12 or 1.12.", "He may 12 times",
    "Call 2026-11-12-334 or https://example.com/2026/11/12/post", "It costs $12.11.",
    "next week, or in November", "a week on Thursday", "Tuesday–Friday, 9:00", "the Sun of 5 mar",
    "Room 12\n \nNovember report",
  ])
  func leavesOtherTextUnmarked(text: String) throws {
    #expect(marks(text, try read(text)) == [])
  }

  @Test func relativeDatesCountFromTheSendersDay() throws {
    // 20:30 on Sunday in Los Angeles is Monday in Prague.
    let text = "See you tomorrow"
    let west = try read(
      text, sent: "Sun, 8 Nov 2026 20:30:00 -0800", received: "2026-11-09T04:30:00Z")
    #expect(marks(text, west) == ["tomorrow: 2026-11-9"])
    // UTC does not say where the sender was.
    let unknown = try read(
      text, sent: "Sun, 8 Nov 2026 23:30:00 +0000", received: "2026-11-08T23:30:00Z")
    #expect(marks(text, unknown) == ["tomorrow: 2026-11-9 or 2026-11-10"])
    let missing = try read(text, sent: nil, received: "2026-11-08T23:30:00Z")
    #expect(marks(text, missing) == ["tomorrow: 2026-11-10"])
  }

  @Test func aTimeInAnotherZoneMovesTheDate() throws {
    for text in [
      "Thursday at 8 PM PST", "Thursday, 7–8 PM PT", "8 PM PST on Thursday",
      "2026-11-12T20:00:00-08:00", "2026-11-12T20:00-08:00",
      "2026-11-12T20:00:00.000-08:00", "12 November 20:00 (UTC-8)",
    ] {
      let found = try read(text)
      let first = try #require(found.first, "\(text)")
      #expect(marks(text, found).first?.hasSuffix(": 2026-11-13") == true, "\(text)")
      let hour = text.contains("7–8") ? "04" : "05"
      #expect(first.range == 0..<text.utf16.count, "\(text)")
      #expect(
        first.moments == [
          CalendarDate(year: 2026, month: 11, day: 13):
            try Date("2026-11-13T\(hour):00:00+01:00", strategy: .iso8601)
        ], "\(text)")
    }
    let sameDay = try read("Thursday at 8 AM PST")
    #expect(sameDay.map(\.days) == [[CalendarDate(year: 2026, month: 11, day: 12)]])
    #expect(sameDay.map(\.moments) == [[:]])
    // Without a zone, the time is taken as written.
    #expect(
      marks("Thursday at 23:30", try read("Thursday at 23:30")) == [
        "Thursday at 23:30: 2026-11-12"
      ])
    // CST is Chicago or Shanghai.
    let text = "Thursday at 8 PM CST"
    #expect(marks(text, try read(text)) == ["\(text): 2026-11-12 or 2026-11-13"])
    // Each day that an unclear date can mean keeps its own instant.
    let unclear = try read("on 11/12 at 8 PM PST")
    #expect(
      unclear.map(\.moments) == [
        [
          CalendarDate(year: 2026, month: 11, day: 13):
            try Date("2026-11-13T05:00:00+01:00", strategy: .iso8601),
          CalendarDate(year: 2026, month: 12, day: 12):
            try Date("2026-12-12T05:00:00+01:00", strategy: .iso8601),
        ]
      ])
  }

  @Test func readsTheLanguagesOfThisDevice() throws {
    let czech = "Zítra ne, ale 12. listopadu nebo 13. 11. v 9:00. iPhone 12 Pro"
    #expect(
      marks(czech, try read(czech, languages: ["cs_CZ"])) == [
        "Zítra: 2026-11-10", "12. listopadu: 2026-11-12", "13. 11.: 2026-11-13",
      ])
    #expect(marks(czech, try read(czech)) == [])
    let german = "Guten Morgen, bis morgen oder Donnerstag, 12. November"
    #expect(
      marks(german, try read(german, languages: ["de_DE"])) == [
        "morgen: 2026-11-10", "Donnerstag, 12. November: 2026-11-12",
      ])
  }

  @Test(arguments: [
    "Yes.\n\nOn Tue, 3 Nov 2026 at 10:00, Mara wrote:\n> Thursday?\n> Or Friday\n",
    "Yes.\n\nOn Tue, 3 Nov 2026 at 10:00, Mara Novak\n<mara@example.com> wrote:\n\n> Thursday?",
    "Yes.\n\nOn Tue, 3 Nov 2026 at 10:00, Mara wrote:\n\nThursday?",
    "Yes.\n\n-----Original Message-----\nThursday?",
    "Yes.\n\nVon: Mara\nGesendet: Dienstag, 3. November 2026\nAn: Jan\nBetreff: Keys\n\nThursday?",
    "Yes.\n\nút 3. 11. 2026 v 10:00 odesílatel Mara napsal:\n> Thursday?",
  ])
  func quotedMailStaysUnmarked(quote: String) throws {
    let text = "Friday works.\n" + quote
    for text in [text, text.replacing("\n", with: "\r\n")] {
      #expect(
        marks(text, try read(text, languages: ["en_US", "cs_CZ", "de_DE"])) == [
          "Friday: 2026-11-13"
        ])
    }
  }

  @Test func answersBetweenQuotesAreRead() throws {
    let text = "> Thursday?\nNo, Friday.\n> At noon?\nYes, 13 November."
    #expect(
      marks(text, try read(text)) == ["Friday: 2026-11-13", "13 November: 2026-11-13"])
  }
}
