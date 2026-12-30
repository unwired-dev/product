import Foundation
import MailDomain

/// The Drafts and Outbox messages of the approved Mac frames (1329:90268 and 90:19561).
extension MacInboxFixture {
  private static func message(
    _ id: Draft.ID, to people: [(name: String, address: String)], _ subject: String, _ body: String,
    edited: Date = .now
  ) -> Draft {
    var draft = Draft(
      connection: personal.scope.connection.id, from: personal.address,
      updatedAt: edited.timeIntervalSince1970 * 1000)
    draft.id = id
    draft.to = people.map { .init($0.address, name: $0.name) }
    draft.subject = subject
    draft.body = Draft.paragraphs(body)
    return draft
  }

  private static func days(_ count: Int) -> Date { .now + Double(count) * 86_400 }

  public static func reminders(profile: String) -> [Draft.ID: DraftReminder] {
    guard profile == personal.rawValue, let zone = TimeZone(identifier: "Europe/Prague") else {
      return [:]
    }
    let local = Calendar.current
    var prague = local
    prague.timeZone = zone
    guard let nine = local.date(bySettingHour: 9, minute: 0, second: 0, of: .now),
      let tomorrow = prague.date(bySettingHour: 9, minute: 0, second: 0, of: days(1))
    else { return [:] }
    return [
      "studio-nord": DraftReminder(due: min(nine, .now), zone: zone),
      "keys": DraftReminder(due: tomorrow, zone: zone),
    ]
  }

  public static var drafts: [Draft] {
    [
      message(
        "studio-nord", to: [("Studio Nord", "studio@example.test")], "Re: Invoice 2026-114",
        "Thank you, the invoice looks right."),
      message(
        "keys", to: [("Tomáš Dvořák", "tomas.dvorak@example.test")], "Keys for the flat",
        """
        Hi Tomáš, I can drop the second set of keys at the flat on Tuesday evening. Does that work?

        Mara
        """, edited: days(-1)),
      message(
        "wedding", to: [("Lukas Brandt", "lukas.brandt@example.test")], "Photos from the wedding",
        "Thank you so much for sending these, they are beautiful.", edited: days(-3)),
    ]
  }

  /// The Outbox of the approved selection frames (3480:4492 and 3480:12887).
  public static var selectionOutbox: [Draft] {
    let messages: [(id: Draft.ID, name: String, domain: String, subject: String)] = [
      ("badge", "Jana Horáková", "too-large", "Re: Visitor badge for Monday"),
      ("studio", "Luis Ortega", "too-large", "Studio access on Friday"),
      ("schedule", "Tomáš Dvořák", "offline", "Re: Project schedule"),
      ("plan", "Ana Kovač", "unknown", "Revised floor plan"),
      ("workshop", "Jonas Weber", "unknown", "Equipment for the workshop"),
      ("lunch", "Mira Patel", "company", "Lunch with the team"),
      ("guests", "Eva Nováková", "sending", "Re: Guest list"),
    ]
    return messages.map {
      message($0.id, to: [($0.name, "\($0.id)@\($0.domain).example")], $0.subject, $0.subject)
    }
  }

  /// The recipients' domains choose the synthetic provider's answer (`MacPilotDrafts.submit`).
  @MainActor public static func outbox(_ storage: any DraftOperations) async throws -> [Draft] {
    let scan = Data("%PDF-1.4 synthetic scan".utf8)
    var file = DraftAsset(name: "Scan_signed.pdf", type: "application/pdf")
    file.digest = try await storage.store(id: file.id, bytes: scan)
    file.size = scan.count
    file.state = .complete
    var lease = message(
      "lease", to: [("Tomáš Dvořák", "tomas.dvorak@too-large.example")],
      "Re: Smlouva k bytu na Vinohradech",
      """
      Thank you for the revised lease. Thursday at 6 pm works for me. I have attached the signed scan.

      Best,
      Mara
      """)
    lease.attachments = [file]
    return [
      lease,
      message(
        "lisbon-plan",
        to: [("Ana Kovač", "ana.kovac@unknown.example"), ("Jonas Weber", "jonas@unknown.example")],
        "Re: Lisbon weekend — final plan", "The apartment is booked. See you on Friday."),
      message(
        "lisbon-photos", to: [("Mum", "mum@offline.example")], "Photos from Lisbon",
        "Here are the best ones from the weekend."),
    ]
  }
}
