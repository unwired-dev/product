import Foundation
import MailDomain

/// What the organizer sent after the sample invitation was added to the Work calendar, from the
/// launch argument `-InvitationUpdate`. These are the approved states U1 to U12, apart from U10: a
/// mailbox is removed only while its message is open. `arrives` has both messages and nothing in a
/// calendar yet, so that a person can add the first one and open the second.
public enum InvitationUpdateSample: String, CaseIterable, Sendable {
  case moved, cancelled, meeting, deleted, accessOff, calendarGone, older, offline, stranger
  case unsaved, unsavedCancellation, arrives

  public static var current: Self? {
    UserDefaults.standard.string(forKey: "InvitationUpdate").flatMap(Self.init)
  }

  static let event = DeviceEvent.ID(local: "added", calendar: "work", account: "", shared: nil)
  private static let organizer = "lena.fischer@northwind.example"

  var sender: String { self == .stranger ? "david.kral@example.net" : Self.organizer }
  private var cancels: Bool { [.cancelled, .unsavedCancellation].contains(self) }

  /// The lines of the calendar part that differ from the sample invitation's.
  var method: String { cancels ? "CANCEL" : "REQUEST" }
  var time: String {
    switch self {
    case .meeting: "20261120T140000"
    case .older, .cancelled, .unsavedCancellation: "20261106T130000"
    default: "20261107T090000"
    }
  }
  var fields: String {
    self == .older
      ? "\nSEQUENCE:0"
      : "\nSEQUENCE:1"
        + (self == .meeting ? "\nRECURRENCE-ID;TZID=Europe/Lisbon:20261120T130000" : "")
  }

  private static func time(_ text: String) -> MeetingTime {
    MeetingTime(
      at: ((try? Date(text, strategy: .iso8601)) ?? .distantPast).timeIntervalSince1970 * 1000,
      allDay: false)
  }

  private static func event(from start: String, to end: String, last: String? = nil) -> DeviceEvent
  {
    DeviceEvent(
      title: "Q4 roadmap review", location: "Room 3, Northwind Prague office",
      start: time(start), end: time(end), timeZone: "Europe/Lisbon",
      lastStart: last.map { time($0).at })
  }

  private var added: DeviceEvent {
    Self.event(
      from: "2026-11-06T13:00:00Z", to: "2026-11-06T14:00:00Z",
      last: self == .meeting ? "2026-12-18T13:00:00Z" : nil)
  }

  private static let new = event(from: "2026-11-07T09:00:00Z", to: "2026-11-07T10:00:00Z")

  /// Unwired applied the change before the message was opened.
  private var applied: Bool { [.older, .offline].contains(self) }

  /// What the calendar has when the message is opened. Nil once the person deleted it.
  var calendar: DeviceEvent? {
    [.deleted, .calendarGone, .arrives].contains(self) ? nil : applied ? Self.new : added
  }

  /// What the mailbox recorded when the person added the meeting.
  var record: String {
    get throws {
      struct Record: Encodable {
        struct Change: Encodable {
          let sequence: Int
          let event, was: DeviceEvent
          let offline: Bool
        }
        let uid, organizer: String
        let sequence: Int
        let message: [String]
        let event: DeviceEvent.ID
        let added: DeviceEvent
        let calendar: String
        let changes: [Change]?
      }
      let record = Record(
        uid: "roadmap@northwind.example", organizer: Self.organizer, sequence: 0,
        message: ["invitation"], event: Self.event, added: added, calendar: "Work",
        changes: applied
          ? [.init(sequence: 1, event: Self.new, was: added, offline: self == .offline)] : nil)
      return String(decoding: try JSONEncoder().encode([record]), as: UTF8.self)
    }
  }

  /// The answer to the first version, which Gmail confirmed.
  var answer: [String: Any]? {
    guard self == .moved else { return nil }
    func time(_ time: MeetingTime?) -> [String: Any] { ["at": time?.at ?? 0, "allDay": false] }
    return [
      "uid": "roadmap@northwind.example", "sequence": 0, "zoned": true, "choice": "accepted",
      "start": time(added.start), "end": time(added.end), "message": "invitation", "kind": "sent",
      "at": added.start.at - 3 * 86_400_000,
    ]
  }
}
