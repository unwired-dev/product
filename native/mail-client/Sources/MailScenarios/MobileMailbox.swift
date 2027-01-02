import Foundation
import MailDomain

/// The review account has real scoped workers, but only a local provider transcript.
public enum MobileMailbox: String, Sendable {
  case gmail, icloud

  public enum Sample: String, Sendable {
    case inbox, search, reading, invitation, thread, unsubscribe
    // The approved S16, S17 and S18 states of the same meeting.
    case series, meeting, ambiguous
    // The same invitation in the iCloud mailbox, which sends its responses through the Outbox.
    case response
    // The approved D1, D2 and D3 messages of #1748, whose dates count from today.
    case dates

    var invites: Bool { [.invitation, .series, .meeting, .ambiguous].contains(self) }
  }

  private enum Sender: Int {
    case tomas, ana, booking, jonas, mum, apple, lukas, notes
    case klara, ben, invoice, petr, lena, marek

    var example: (String, String, String) {
      switch self {
      case .lena:
        (
          "Lena Fischer", "Invitation: Q4 roadmap review",
          "Fri 6 Nov 2026, 14:00–15:00 · Room 3, Northwind Prague office"
        )
      case .klara:
        (
          "Klára Nováková", "Venue for the 24 November offsite",
          "I’ve shortlisted two places in Karlín."
        )
      case .ben:
        (
          "Ben Ortiz", "Toolbar specs for the Mac build",
          "The pinned group is eight points from the edge."
        )
      case .invoice:
        (
          "Lindqvist Studio", "Invoice 2026-114",
          "Thanks for the quick turnaround on the brand review. The invoice for October is attached."
        )
      case .marek: ("Marek Dvořák", "Signed lease and floor plan", "")
      case .petr: ("Petr Dvořák", "Climbing on Saturday?", "I can bring the spare harness.")
      default: PilotTrace.examples[rawValue]
      }
    }
  }

  public var address: String { "mara.novak@\(rawValue).com" }

  public func provider(account: String, directory: URL, unread: Set<String>) throws
    -> any GmailTransport
  {
    let scope = MailboxScope(
      account: account, connection: .init(stringLiteral: rawValue), epoch: "1",
      generation: UUID().uuidString)
    return try ArchiveTranscript(
      scope: scope, target: "132", replies: [],
      file: directory.appending(path: rawValue + ".json"), unread: unread)
  }

  public func seed(
    tablet: Bool, sample: Sample = .inbox, now: Date = .now,
    calendar: Calendar = .current
  )
    throws
    -> (document: String, bodies: [String: String], unread: Set<String>)
  {
    let search = sample == .search
    var rows = [[String: Any]]()
    var bodies = [String: String]()
    var unread = Set<String>()
    func add(
      _ id: String, _ example: Sender, _ daysAgo: Int, _ hour: Int, _ minute: Int,
      read: Bool = false, subject: String? = nil, preview: String? = nil
    ) throws {
      let (sender, title, snippet) = example.example
      let text = preview ?? snippet
      guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: now),
        let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
      else { throw MailboxFailure.unavailable }
      if !read { unread.insert(id) }
      let ana = id == "132"
      let from =
        switch example {
        case .lena: "lena.fischer@northwind.example"
        case .ana: "ana.kovac@gmail.com"
        default: "sender\(example.rawValue)@example.test"
        }
      let single = sample == .reading || example == .lena
      let mara = example == .lena && !tablet ? "Mara" : "Mara Novak"
      let to = "\(mara) <\(address)>" + (single ? "" : ", Jonas Weber <jonas@example.test>")
      rows.append([
        "id": id, "threadId": ana ? "original" : id, "sender": sender,
        "address": from,
        "subject": subject ?? title,
        "preview": text,
        "receivedAt": date.ISO8601Format(), "unread": !read,
        "labels": read ? ["INBOX"] : ["INBOX", "UNREAD"],
      ])
      // The iPad frames show attachments on these messages.
      if tablet, ["lease", "apartments", "roadmap"].contains(id) {
        rows[rows.count - 1]["attachment"] = true
      }
      var paragraphs = ana ? PilotTrace.paragraphs : [text]
      let newsletter = sample == .reading && example == .notes
      if newsletter {
        paragraphs = [
          "The best tools disappear. This week we look at five readers’ desks and the software they stopped noticing.",
          "Plus: a short history of the index card.",
        ]
      }
      if example == .invoice { paragraphs.append("Total 48 000 CZK, due 30 November.") }
      // The offline transcript cannot fetch missing correspondence or file metadata.
      var body: [String: Any] = [
        "version": 2, "id": id, "text": paragraphs.joined(separator: "\n\n"),
        "headers": ["from": from, "to": to, "messageId": "<\(id)@example.test>"], "attachments": [],
        "html":
          (newsletter
          ? "<p><img src='https://images.example.test/desk' width='600' height='\(tablet ? 207 : 180)'></p>"
          : "") + paragraphs.map { "<p>\($0)</p>" }.joined(),
      ]
      if sample == .unsubscribe, example == .notes {
        body["headers"] = [
          "from": from, "to": to, "messageId": "<\(id)@example.test>",
          "listId": "Five things <\(id).example.test>",
          "listUnsubscribe": "<mailto:leave@example.test>",
        ]
      }
      if example == .lena {
        let day = sample == .meeting ? "20261113" : "20261106"
        let repeats = [Sample.series, .ambiguous].contains(sample)
        let recurrence =
          (repeats ? "\nRRULE:FREQ=WEEKLY;COUNT=7" : "")
          + ([.meeting, .ambiguous].contains(sample)
            ? "\nRECURRENCE-ID;TZID=Europe/Lisbon:\(day)T130000" : "")
        body["calendar"] = """
          BEGIN:VCALENDAR
          VERSION:2.0
          METHOD:REQUEST
          BEGIN:VEVENT
          UID:roadmap@northwind.example
          DTSTART;TZID=Europe/Lisbon:\(day)T130000
          DURATION:PT1H\(recurrence)
          ORGANIZER;CN=Lena Fischer:mailto:\(from)
          ATTENDEE;RSVP=TRUE:mailto:\(address)
          SUMMARY:Q4 roadmap review
          LOCATION:Room 3\\, Northwind Prague office
          END:VEVENT
          END:VCALENDAR
          """
        body["text"] =
          "Hi Mara,\n\nLet’s go through the Q4 roadmap before planning week. I’ll share the agenda on Wednesday."
        body.removeValue(forKey: "html")
      }
      if sample == .dates, id == "either" {
        body["text"] = "Hi Mara,\n\n\(text)\n\nMarek"
        body.removeValue(forKey: "html")
      } else if sample == .dates, example == .marek {
        let quote = id == "zone" ? "<blockquote>See you on 12 November.</blockquote>" : ""
        body["html"] = "<p>Hi Mara,</p><p>\(text)</p><p>Marek</p>\(quote)"
      }
      bodies[id] = try json(body)
    }

    if self == .icloud {
      if sample == .response { try add("roadmap", .lena, 0, 9, 41) }
      try add("family", .mum, 1, 13, 30)
      try add("photos", .lukas, 3, 10, 30)
      try add(
        "travel", .jonas, 5, 15, 20, subject: "Lisbon train tickets",
        preview: "Our tickets are ready.")
    } else if sample == .dates {
      let ahead = calendar.date(byAdding: .day, value: 2, to: now) ?? now
      let weekday = ahead.formatted(
        .dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))
      let month = calendar.component(.month, from: now) % 12 + 1
      try add(
        "lease", .marek, 0, 9, 12,
        preview: "Both are attached. Can you confirm \(weekday) at 17:00 for the keys?")
      try add(
        "either", .marek, 0, 9, 11,
        preview: "Both are attached. Are you free on \(month % 12 + 1)/\(month) for the keys?")
      try add(
        "zone", .marek, 0, 9, 10,
        preview: "Both are attached. Can we talk on \(weekday) at 8 PM PST?")
    } else if sample == .reading {
      try add("offsite", .klara, 0, 9, 41)
      try add("toolbar", .ben, 0, 9, 12)
      try add("invoice", .invoice, 0, 8, 30, read: true)
      try add("climbing", .petr, 0, 7, 58)
      try add("newsletter", .notes, 2, 7, 0, read: true)
    } else {
      try add(
        "132", .ana, 0, tablet || search ? 8 : 10, 12,
        preview: search && !tablet ? PilotTrace.paragraphs[1] : nil)
      try add("booking", .booking, 1, 14, 30, read: true)
      if search && tablet {
        try add(
          "apartments", .tomas, 0, 9, 41, subject: "Lisbon apartments — two options",
          preview: "Found two places in Alfama. The second one has a terrace.")
        try add(
          "october", .jonas, 3, 12, 0, subject: "Lisbon at the end of October?",
          preview: "Who is in for Lisbon at the end of October? Flights are still available.")
      } else {
        if sample.invites {
          try add("roadmap", .lena, 0, 9, 41, read: true)
        } else {
          try add("lease", .tomas, 0, 9, 41)
        }
        try add("climbing", .jonas, tablet ? 1 : 0, 7, 58)
        try add("wedding", .lukas, tablet ? 4 : 0, 10, 30)
        try add("notes", .notes, tablet ? 5 : 0, 9, 0, read: !sample.invites)
        try add("lunch", .mum, tablet ? 4 : 1, 17, 0, read: true)
        try add("receipt", .apple, 4, 11, 0, read: true)
        try add(
          "reply", .jonas, 3, 12, 0, read: true, subject: "Re: Lisbon weekend — final plan",
          preview: "The second one has a terrace. I vote for that.")
        try add(
          "tram", .lukas, 39, 13, 0, read: true, subject: "Photos from Lisbon",
          preview: "The ones from the tram are my favourite.")
        try add(
          "keys", .tomas, 6, 9, 0, subject: "Keys for Thursday",
          preview: "I will bring two sets of keys.")
        try add(
          "camera", .jonas, 7, 12, 0, subject: "Camera", preview: "I packed the spare batteries.")
        try add("prints", .lukas, 8, 10, 0, subject: "Prints", preview: "The prints arrived today.")
        try add(
          "weekly", .notes, 9, 8, 0, subject: "Issue 111: On paper",
          preview: "This week: notebooks.")
        try add("party", .mum, 10, 9, 0, subject: "Birthday party", preview: "See you on Saturday.")
      }
    }
    // The frames' folders. The transcript lists none, so their saved views stand in.
    let labels =
      self == .gmail
      ? [["id": "Label_2", "name": "Receipts"], ["id": "Label_1", "name": "Travel"]]
      : [["id": "Label_3", "name": "Family"]]
    let inbox = rows.count
    if self == .gmail {
      try add(
        "deleted", .booking, 12, 9, 0, read: true, subject: "Check in for your flight",
        preview: "Online check-in is open.")
    }
    var views: [[String: Any]] = ["ARCHIVED", "SPAM", "TRASH"].map { label in
      var deleted = Array(rows[inbox...])
      for index in deleted.indices { deleted[index]["labels"] = [label] }
      return ["label": label, "messages": label == "TRASH" ? deleted : []]
    }
    rows.removeSubrange(inbox...)
    for index in rows.indices
    where ["132", "keys"].contains(rows[index]["id"] as? String) {
      rows[index]["labels"] = (rows[index]["labels"] as? [String] ?? []) + ["Label_1"]
    }
    let travel = rows.filter { ($0["labels"] as? [String])?.contains("Label_1") == true }
    if !travel.isEmpty { views.append(["label": "Label_1", "messages": travel]) }
    let document = try json([
      "version": 1, "messages": rows, "labels": labels, "views": views,
      "checkpoint": ["kind": "current", "historyId": "1"],
      "synchronizedAt": now.ISO8601Format(.init(includingFractionalSeconds: true)),
    ])
    guard sample == .thread, self == .gmail else { return (document, bodies, unread) }
    let thread = try ScenarioThread.filling((document, bodies), address: address)
    return (thread.document, thread.bodies, unread)
  }
}
