import MailDomain
@testable import MailPresentation
import Testing

@Test func inboxDaysStartEachNewDayAndSeparateRowsWithinOne() {
  let days = ["Today", "Today", "Yesterday"]
  #expect(
    InboxDayMarks.marks(days, showDays: true, searching: false) == [
      .init(day: true, separator: true), .init(day: false, separator: false),
      .init(day: true, separator: false),
    ])
  // Results open without a day and end with a separator.
  #expect(
    InboxDayMarks.marks(days, showDays: true, searching: true) == [
      .init(day: false, separator: true), .init(day: false, separator: false),
      .init(day: true, separator: true),
    ])
  #expect(
    InboxDayMarks.marks(days, showDays: false, searching: true)
      == Array(repeating: .init(day: false, separator: true), count: 3))
}

@Test @MainActor func readerInitialsComeFromTheFirstTwoNames() {
  func message(from sender: String) -> InboxMessage {
    InboxMessage(
      id: "1", threadId: "1", sender: sender, address: "sender@example.org", subject: "",
      preview: "", receivedAt: "2026-10-10T12:00:00Z", labels: [], recipients: nil,
      attachment: nil, list: nil)
  }
  #expect(message(from: "Ada Lovelace Byron").initials == "AL")
  #expect(message(from: "Óliver").initials == "Ó")
  #expect(message(from: "").initials.isEmpty)
}
