import Foundation
import MailDomain

/// Mara's synthetic Google calendars, whose events repeat every week around the present day.
/// Answers have the shape of Google's own pages.
public actor ScenarioCalendars: CalendarOperations {
  public enum State: String, Sendable {
    /// `expired` and `offline` keep the events that were read before.
    case connected, unconnected, expired, offline
    /// The first new event is not saved, is saved without an answer, or needs another sign-in.
    case unsaved, unconfirmed, revoked
  }

  private let state: State
  private let profile: String
  private var grants: [CalendarConnection]
  private var document: StoredPreferences = (0, nil)
  private var renewed = false
  /// The events that were added, as Google's JSON, by calendar and ID.
  private var added: [PersonalCalendar.ID: [String: String]] = [:]
  private var adds = 0

  /// The state comes from the launch argument `-CalendarFixture`.
  public init(profile: String) {
    self.init(
      UserDefaults.standard.string(forKey: "CalendarFixture").flatMap(State.init) ?? .connected,
      profile: profile)
  }

  public init(_ state: State, profile: String) {
    self.state = state
    self.profile = profile
    grants =
      state == .unconnected
      ? [] : [Self.grant("google", profile, "mara.novak@gmail.com", ["mara", "family", "work"])]
  }

  private static func grant(
    _ id: String, _ profile: String, _ address: String, _ selected: Set<String>,
    needsSignIn: Bool = false
  ) -> CalendarConnection {
    CalendarConnection(
      id: id, profile: profile, address: address, selected: selected, needsSignIn: needsSignIn)
  }

  public func connections() -> [CalendarConnection] { grants }

  public func connect(profile: String, renewing: String?, suggesting address: String?) -> String {
    let id = renewing ?? "google-" + profile
    renewed = true
    let old = grants.first { $0.id == id }
    grants.removeAll { $0.id == id }
    grants.append(
      Self.grant(
        id, profile, old?.address ?? address ?? "mara.novak@gmail.com", old?.selected ?? ["mara"]))
    return id
  }

  public func disconnect(_ connection: String) {
    grants.removeAll { $0.id == connection }
    added = added.filter { $0.key.connection != connection }
  }

  public func select(_ calendars: Set<String>, connection: String) {
    grants = grants.map {
      $0.id == connection
        ? Self.grant($0.id, $0.profile, $0.address, calendars, needsSignIn: $0.needsSignIn) : $0
    }
  }

  public func calendars(_ connection: String, page: String?) throws -> Data {
    try answer()
    return Data(
      ##"""
      {"items":[{"id":"mara","summary":"Mara Novak","backgroundColor":"#007aff","accessRole":"owner"},
      {"id":"family","summary":"Family","backgroundColor":"#33bd59","accessRole":"writer"},
      {"id":"work","summary":"Work","backgroundColor":"#b052de","accessRole":"reader"}]}
      """##.utf8)
  }

  /// The first read succeeds, so that a failure has older events to show.
  private func answer() throws {
    guard document.document != nil else { return }
    switch state {
    case .offline: throw SessionFailure.offline
    case .expired where !renewed:
      grants = grants.map {
        Self.grant($0.id, $0.profile, $0.address, $0.selected, needsSignIn: true)
      }
      throw CalendarFailure.signInRequired
    default: break
    }
  }

  public func events(_ calendar: PersonalCalendar.ID, in span: DateInterval, page: String?) throws
    -> Data
  {
    try answer()
    var local = Calendar(identifier: .gregorian)
    local.timeZone = .current
    var items = [String]()
    var day = local.startOfDay(for: span.start)
    while day < span.end {
      for sample in Self.samples
      where sample.calendar == calendar.calendar
        && sample.weekdays.contains(local.component(.weekday, from: day))
      {
        items.append(sample.json(on: day, in: local))
      }
      day = local.date(byAdding: .day, value: 1, to: day) ?? span.end
    }
    items += (added[calendar] ?? [:]).values
    return Data(#"{"items":[\#(items.joined(separator: ","))]}"#.utf8)
  }

  public func add(_ body: Data, as event: CalendarEvent.ID, confirming: Bool) async throws -> Data {
    adds += 1
    // Long enough to see that it saves.
    try? await Task.sleep(for: .milliseconds(600))
    switch state {
    case .offline: throw SessionFailure.offline
    case .unsaved where adds == 1: throw SessionFailure.unavailable
    case .revoked where !renewed:
      grants = grants.map {
        Self.grant($0.id, $0.profile, $0.address, $0.selected, needsSignIn: true)
      }
      throw CalendarFailure.signInRequired
    default: break
    }
    added[event.calendar, default: [:]][event.event] = String(
      decoding: body, as: UTF8.self)
    if state == .unconfirmed, adds == 1 { throw CalendarFailure.unconfirmed }
    return body
  }

  public func cache() -> StoredPreferences { document }

  public func saveCache(_ text: String, expected: Int) throws -> Int {
    guard expected == document.revision else { throw SyncFailure.changed }
    document = (expected + 1, text)
    return document.revision
  }

  private struct Sample {
    let calendar, title: String
    /// Sunday is 1.
    let weekdays: Set<Int>
    /// Minutes from midnight. Nil for an all-day event.
    var start: Int?
    var length = 60
    /// How many days an all-day event covers.
    var days = 1
    var more = ""

    func json(on day: Date, in local: Calendar) -> String {
      let id = title.filter(\.isLetter) + String(Int(day.timeIntervalSince1970))
      func at(_ minutes: Int) -> String {
        let date = local.date(byAdding: .minute, value: minutes, to: day) ?? day
        return #"{"dateTime":"\#(date.ISO8601Format())"}"#
      }
      func date(_ offset: Int) -> String {
        let date = local.date(byAdding: .day, value: offset, to: day) ?? day
        let style = Date.ISO8601FormatStyle(timeZone: local.timeZone).year().month().day()
        return #"{"date":"\#(date.formatted(style))"}"#
      }
      let (from, to) = start.map { (at($0), at($0 + length)) } ?? (date(0), date(days))
      return #"{"id":"\#(id)","summary":"\#(title)","start":\#(from),"end":\#(to)\#(more)}"#
    }
  }

  private static let samples = [
    Sample(calendar: "family", title: "Martina’s birthday", weekdays: [3, 6]),
    Sample(calendar: "mara", title: "Weekend in Brno", weekdays: [7], days: 2),
    Sample(calendar: "work", title: "Standup", weekdays: [2, 3, 4, 5, 6], start: 540, length: 15),
    Sample(calendar: "work", title: "Spec review", weekdays: [2, 4, 6], start: 600, length: 90),
    Sample(calendar: "mara", title: "Dentist", weekdays: [2, 4, 6], start: 630),
    Sample(calendar: "mara", title: "Lunch with Petra", weekdays: [3, 5], start: 750),
    Sample(
      calendar: "work", title: "Q4 roadmap review", weekdays: Set(1...7), start: 840,
      more: #"""
        ,"location":"Room 3, Northwind Prague office","attendees":[
        {"displayName":"Lena Fischer","email":"lena@northwind.example","organizer":true},
        {"displayName":"Mara Novak","email":"mara.novak@gmail.com","self":true,"responseStatus":"accepted"}]
        """#),
    Sample(calendar: "mara", title: "Haircut", weekdays: [6], start: 900),
    Sample(calendar: "family", title: "Swimming", weekdays: [3, 7], start: 1020),
    Sample(calendar: "family", title: "Kids’ football", weekdays: [1, 7], start: 540, length: 90),
  ]
}
