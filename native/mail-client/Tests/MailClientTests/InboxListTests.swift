import MailDomain
@testable import MailPresentation
import Testing

@Test func inboxDaysStartEachNewDayAndSeparateRowsWithinOne() {
  let days = ["Today", "Today", "Yesterday"]
  func marks(showDays: Bool, searching: Bool) -> [String] {
    days.indices.map { index in
      let mark = InboxDayMarks(
        day: days[index], previous: index == 0 ? nil : days[index - 1],
        next: index + 1 < days.count ? days[index + 1] : nil, showDays: showDays,
        searching: searching)
      return (mark.day ? "day" : "") + (mark.separator ? "|" : "")
    }
  }
  #expect(marks(showDays: true, searching: false) == ["day|", "", "day"])
  // Results open without a day and end with a separator.
  #expect(marks(showDays: true, searching: true) == ["|", "", "day|"])
  #expect(marks(showDays: false, searching: true) == ["|", "|", "|"])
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
