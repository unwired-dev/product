import Foundation
import MailDomain

/// The review account has real scoped workers, but only a local provider transcript.
public enum MobileMailbox: String, Sendable {
  case gmail, icloud

  private enum Sender: Int { case tomas, ana, booking, jonas, mum, apple, lukas, notes }

  public var address: String { "mara.novak@\(rawValue).com" }

  public func provider(account: String, directory: URL, unread: Set<String>) throws
    -> any GmailTransport
  {
    let scope = MailboxScope(
      account: account, connection: rawValue, epoch: "1", generation: UUID().uuidString)
    return try ArchiveTranscript(
      scope: scope, target: "132", replies: [],
      file: directory.appending(path: rawValue + ".json"), unread: unread)
  }

  public func seed(tablet: Bool, search: Bool, now: Date = .now, calendar: Calendar = .current)
    throws
    -> (document: String, bodies: [String: String], unread: Set<String>)
  {
    var rows = [[String: Any]]()
    var bodies = [String: String]()
    var unread = Set<String>()
    func add(
      _ id: String, _ example: Sender, _ daysAgo: Int, _ hour: Int, _ minute: Int,
      read: Bool = false, subject: String? = nil, preview: String? = nil
    ) throws {
      let (sender, title, snippet) = PilotTrace.examples[example.rawValue]
      let text = preview ?? snippet
      guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: now),
        let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
      else { throw MailboxFailure.unavailable }
      if !read { unread.insert(id) }
      let ana = id == "132"
      let from = ana ? "ana.kovac@gmail.com" : "sender\(example.rawValue)@example.test"
      let to = "Mara Novak <\(address)>, Jonas Weber <jonas@example.test>"
      rows.append([
        "id": id, "threadId": ana ? "original" : id, "sender": sender,
        "address": from,
        "subject": subject ?? title, "recipients": ["Mara Novak", "Jonas Weber"], "preview": text,
        "receivedAt": date.ISO8601Format(), "unread": !read,
        "labels": read ? ["INBOX"] : ["INBOX", "UNREAD"],
      ])
      let paragraphs = ana ? PilotTrace.paragraphs : [text]
      // The offline transcript cannot fetch missing correspondence or file metadata.
      bodies[id] = try json([
        "version": 2, "id": id, "text": paragraphs.joined(separator: "\n\n"),
        "headers": ["from": from, "to": to, "messageId": "<\(id)@example.test>"], "attachments": [],
        "html": paragraphs.map { "<p>\($0)</p>" }.joined(),
      ])
    }

    if self == .icloud {
      try add("family", .mum, 1, 13, 30)
      try add("photos", .lukas, 3, 10, 30)
      try add(
        "travel", .jonas, 5, 15, 20, subject: "Lisbon train tickets",
        preview: "Our tickets are ready.")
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
        try add("lease", .tomas, 0, 9, 41)
        try add("climbing", .jonas, tablet ? 1 : 0, 7, 58)
        try add("wedding", .lukas, tablet ? 4 : 0, 10, 30)
        try add("notes", .notes, tablet ? 5 : 0, 9, 0, read: true)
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
    let document = try json([
      "version": 1, "messages": rows, "checkpoint": ["kind": "current", "historyId": "1"],
    ])
    return (document, bodies, unread)
  }
}
