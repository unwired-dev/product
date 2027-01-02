import Foundation
import MailDomain
import Synchronization
import Testing

@testable import MailEngine

/// Answers like Google Calendar and keeps the connections and the cache of one device.
final class SyntheticCalendars: CalendarOperations {
  struct State {
    var connections: [CalendarConnection] = []
    var lists: [String: [String]] = [:]
    var events: [String: [String]] = [:]
    var failures: [String: any Error] = [:]
    var requested: [String] = []
    var document: String?
    var revision = 0
    /// Runs once, before the next events are answered.
    var beforeEvents: (@Sendable () async -> Void)?
    /// The same before the next list of calendars.
    var beforeList: (@Sendable () async -> Void)?
    /// Every request to add an event, and those that were added.
    var tries: [(id: CalendarEvent.ID, confirming: Bool)] = []
    var added: [(id: CalendarEvent.ID, body: Data)] = []
    /// Replaces the answer that an event was added.
    var answer: Data?
    /// Runs once, before the next event is added.
    var beforeAdd: (@Sendable () async -> Void)?
    /// Whether a window presents sign-in. Nil needs none.
    var presented: Bool?
  }
  let state = Mutex(State())

  func connections() async throws -> [CalendarConnection] {
    try state.withLock {
      if let failure = $0.failures["connections"] { throw failure }
      return $0.connections
    }
  }

  func connect(profile: String, renewing: String?, suggesting address: String?) async throws
    -> String
  {
    let address = address ?? "mara@example.invalid"
    return try state.withLock {
      if $0.presented == false { throw SessionFailure.unavailable }
      let id = renewing ?? "grant-\($0.connections.count)-\(profile)"
      let selected = $0.connections.first { $0.id == id }?.selected ?? [address]
      $0.connections.removeAll { $0.id == id }
      $0.connections.append(
        CalendarConnection(
          id: id, profile: profile, address: address, selected: selected, needsSignIn: false))
      return id
    }
  }

  func disconnect(_ connection: String) async throws {
    state.withLock { $0.connections.removeAll { $0.id == connection } }
  }

  func select(_ calendars: Set<String>, connection: String) async throws {
    try state.withLock {
      // Refuses one choice.
      if let failure = $0.failures.removeValue(forKey: "select") { throw failure }
      $0.connections = $0.connections.map {
        $0.id == connection
          ? CalendarConnection(
            id: $0.id, profile: $0.profile, address: $0.address, selected: calendars,
            needsSignIn: $0.needsSignIn) : $0
      }
    }
  }

  func calendars(_ connection: String, page: String?) async throws -> Data {
    let before = state.withLock { state in
      defer { state.beforeList = nil }
      return state.beforeList
    }
    await before?()
    return try state.withLock {
      if let failure = $0.failures[connection] { throw failure }
      return Self.page($0.lists[connection] ?? [], page)
    }
  }

  func events(_ calendar: PersonalCalendar.ID, in span: DateInterval, page: String?) async throws
    -> Data
  {
    let before = state.withLock { state in
      state.requested.append(calendar.calendar)
      defer { state.beforeEvents = nil }
      return state.beforeEvents
    }
    await before?()
    return try state.withLock {
      if let failure = $0.failures[calendar.calendar] { throw failure }
      return Self.page(
        ($0.events[calendar.calendar] ?? []).filter { Self.overlaps($0, span) }, page)
    }
  }

  func add(_ body: Data, as event: CalendarEvent.ID, confirming: Bool) async throws -> Data {
    let before = state.withLock { state in
      state.tries.append((event, confirming))
      defer { state.beforeAdd = nil }
      return state.beforeAdd
    }
    await before?()
    return try state.withLock {
      if let failure = $0.failures["add"] { throw failure }
      $0.added.append((event, body))
      return $0.answer ?? body
    }
  }

  func cache() async throws -> StoredPreferences {
    state.withLock { ($0.revision, $0.document) }
  }

  func saveCache(_ document: String, expected: Int) async throws -> Int {
    try state.withLock {
      if let failure = $0.failures["save"] { throw failure }
      guard expected == $0.revision else { throw CalendarFailure.conflict }
      $0.document = document
      $0.revision += 1
      return $0.revision
    }
  }

  /// Google returns a timed event only for a span that it overlaps.
  private static func overlaps(_ event: String, _ span: DateInterval) -> Bool {
    let item = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any]
    let times = ["start", "end"].compactMap { key in
      ((item?[key] as? [String: String])?["dateTime"]).flatMap { try? Date($0, strategy: .iso8601) }
    }
    return times.count < 2 || (times[0] < span.end && times[1] > span.start)
  }

  // One item a page, so every read has to follow the page tokens.
  private static func page(_ items: [String], _ page: String?) -> Data {
    let index = page.flatMap { Int($0) } ?? 0
    let next = index + 1 < items.count ? #","nextPageToken":"\#(index + 1)""# : ""
    let item = items.indices.contains(index) ? items[index] : ""
    return Data(#"{"items":[\#(item)]\#(next)}"#.utf8)
  }
}

extension CalendarSnapshot {
  fileprivate var missing: [String] {
    parts.filter { $0.value.contains { $0.read == nil } }.map(\.key.calendar)
  }
  fileprivate var hasFailed: Bool { parts.values.joined().contains(where: \.hasFailed) }
}

@Suite final class CalendarLibraryTests {
  private let google = SyntheticCalendars()
  private let clock = Mutex(Date(timeIntervalSince1970: 1_793_800_000))
  private let prague = TimeZone(identifier: "Europe/Prague")!
  private let friday = CalendarDate(year: 2026, month: 11, day: 6)
  private var days: DateInterval { friday.interval(in: prague)! }

  private func library() -> CalendarLibrary {
    let time = clock.withLock { $0 }
    return CalendarLibrary(google) { time }
  }

  private func event(_ id: String, _ start: String, _ end: String, _ more: String = "") -> String {
    let key = start.contains("T") ? "dateTime" : "date"
    return
      #"{"id":"\#(id)","summary":"\#(id)","start":{"\#(key)":"\#(start)"},"end":{"\#(key)":"\#(end)"}\#(more)}"#
  }

  private func connect(profile: String = "default", _ library: CalendarLibrary) async throws
    -> String
  {
    let id = try await library.connect(profile: profile, suggesting: nil)
    google.state.withLock {
      $0.lists[id] = [
        ##"{"id":"mara@example.invalid","summary":"Mara","backgroundColor":"#4986e7"}"##,
        #"{"id":"family","summary":"F","summaryOverride":"Family"}"#,
      ]
      $0.events = [
        "mara@example.invalid": [
          event("standup", "2026-11-06T09:00:00+01:00", "2026-11-06T09:15:00+01:00"),
          event(
            "review", "2026-11-06T14:00:00+01:00", "2026-11-06T15:00:00+01:00",
            #","attendees":[{"email":"mara@example.invalid","self":true,"responseStatus":"declined"},{"displayName":"Lena","organizer":true},{"email":"room","resource":true}]"#
          ),
          #"{"id":"gone","status":"cancelled"}"#,
        ],
        "family": [event("trip", "2026-11-06", "2026-11-08")],
      ]
    }
    return id
  }

  @Test func onlySelectedCalendarsAreReadAcrossPages() async throws {
    let library = library()
    let id = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    var snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.sources.first?.calendars.map(\.name) == ["Mara", "Family"])
    #expect(snapshot.events.events(on: friday, in: prague).map(\.title) == ["standup", "review"])
    let review = try #require(snapshot.events.first { $0.title == "review" })
    #expect(review.attendees == ["Lena", "mara@example.invalid"])
    #expect(review.organized && review.declined)
    #expect(google.state.withLock { !$0.requested.contains("family") })

    try await library.select(["mara@example.invalid", "family"], connection: id)
    snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.missing == ["family"])
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.missing.isEmpty)
    #expect(
      snapshot.events.events(on: friday, in: prague).map(\.title) == ["trip", "standup", "review"])

    // An unselected calendar leaves the device at once.
    try await library.select(["family"], connection: id)
    #expect(google.state.withLock { $0.document?.contains("standup") } == false)
  }

  /// The provider's answer shows at once, in every kept block that has its days, and offline later.
  @Test func anAddedEventShowsBeforeTheNextRead() async throws {
    let library = library()
    let id = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let calendar = PersonalCalendar.ID(connection: id, calendar: "mara@example.invalid")
    func new(_ id: String) -> NewCalendarEvent {
      NewCalendarEvent(
        id: .init(calendar: calendar, event: id), title: id,
        time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)), zone: prague)
    }
    try await library.add(new("trip"), confirming: false)
    try await library.add(new("trip"), confirming: true)
    google.state.withLock { $0.failures["add"] = SessionFailure.offline }
    await #expect(throws: SessionFailure.offline) {
      try await library.add(new("unsent"), confirming: false)
    }
    for library in [library, self.library()] {
      let snapshot = try await library.cached(profile: "default", days: days)
      #expect(
        snapshot.events.events(on: friday, in: prague).map(\.title)
          == ["trip", "standup", "review"])
    }
    // Google is the authority: once a read lacks it, it was deleted there.
    clock.withLock { $0 += 60 }
    #expect(try await self.library().refresh(profile: "default", days: days).isEmpty)
    #expect(
      try await self.library().cached(profile: "default", days: days).events
        .events(on: friday, in: prague).map(\.title) == ["standup", "review"])
  }

  /// Its days can be far from those that were read, and the connection can end before they are.
  @Test func anAddedEventShowsInDaysThatWereNeverRead() async throws {
    let library = library()
    let id = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let day = CalendarDate(year: 2027, month: 6, day: 4)
    let days = try #require(day.interval(in: prague))
    try await library.add(
      NewCalendarEvent(
        id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
        title: "trip", time: .allDay(start: day, end: .init(year: 2027, month: 6, day: 5)),
        zone: prague), confirming: false)
    google.state.withLock { $0.failures[id] = SessionFailure.offline }
    #expect(try await library.refresh(profile: "default", days: days) == [id])
    for library in [library, self.library()] {
      let snapshot = try await library.cached(profile: "default", days: days)
      #expect(snapshot.events.map(\.title) == ["trip"])
      // The rest of the day is still unknown.
      #expect(snapshot.parts.values.allSatisfy { $0.allSatisfy { $0.read == nil } })
    }
  }

  /// Settings lists an account's calendars before any of their events were read.
  @Test func anEventAddedBeforeTheFirstReadIsKeptUntilOneCoversIt() async throws {
    let library = library()
    let id = try await connect(library)
    let event = NewCalendarEvent(
      id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
      title: "trip", time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)),
      zone: prague)
    func titles(_ library: CalendarLibrary) async throws -> [String?] {
      try await library.cached(profile: "default", days: days).events.events(on: friday, in: prague)
        .map(\.title)
    }
    try await library.add(event, confirming: false)
    for library in [library, self.library()] { #expect(try await titles(library) == ["trip"]) }
    // A read that Google answers from before the event was added does not take it away.
    google.state.withLock {
      $0.beforeEvents = { _ = try? await library.add(event, confirming: true) }
    }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    #expect(try await titles(library) == ["trip", "standup", "review"])
    // Nor does a later read of other days.
    clock.withLock { $0 += 60 }
    let later = DateInterval(start: days.start + 90 * 86_400, duration: 86_400)
    #expect(try await library.refresh(profile: "default", days: later).isEmpty)
    #expect(try await titles(library) == ["trip", "standup", "review"])
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    #expect(try await titles(library) == ["standup", "review"])
    try await library.add(event, confirming: true)
    try await library.select([], connection: id)
    #expect(google.state.withLock { $0.document?.contains("trip") } == false)
  }

  @Test func onlyAnEventThatGoogleStillHasCountsAsAdded() async throws {
    let library = library()
    let id = try await connect(library)
    let new = NewCalendarEvent(
      id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
      title: "trip", time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)),
      zone: prague)
    for (answer, failure) in [
      (#"{"id":"trip","status":"cancelled"}"#, CalendarFailure.deleted),
      (#"{"id":"other","status":"cancelled"}"#, .unconfirmed),
      (event("other", "2026-11-06", "2026-11-08"), .unconfirmed), ("{}", .unconfirmed),
    ] {
      google.state.withLock { $0.answer = Data(answer.utf8) }
      await #expect(throws: failure) { try await library.add(new, confirming: true) }
    }
    #expect(try await library.cached(profile: "default", days: days).events.isEmpty)
  }

  /// Another device moves the event before the lost answer is settled, and deletes it later.
  @Test func anEventThatWasMovedMeanwhileLeavesItsOldDay() async throws {
    let library = library()
    let id = try await connect(library)
    let new = NewCalendarEvent(
      id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
      title: "trip", time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)),
      zone: prague)
    let moved = try #require(CalendarDate(year: 2027, month: 6, day: 4).interval(in: prague))
    func isKept(_ library: CalendarLibrary, in days: DateInterval) async throws -> Bool {
      try await library.cached(profile: "default", days: days).events.contains { $0.id == new.id }
    }
    google.state.withLock {
      $0.events["mara@example.invalid"]?.append(event("trip", "2026-11-06", "2026-11-08"))
    }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    // Another process of the app has the old day too, and reads later.
    clock.withLock { $0 += 60 }
    let other = self.library()
    for library in [library, other] { #expect(try await isKept(library, in: days)) }
    google.state.withLock {
      $0.answer = Data(event("trip", "2027-06-04", "2027-06-05").utf8)
      $0.events["mara@example.invalid"]?.removeLast()
    }
    try await library.add(new, confirming: true)
    #expect(try await isKept(library, in: moved))
    #expect(try await !isKept(library, in: days))
    #expect(try await other.refresh(profile: "default", days: moved).isEmpty)
    #expect(try await library.refresh(profile: "default", days: moved).isEmpty)
    for library in [other, library, self.library()] {
      for days in [days, moved] { #expect(try await !isKept(library, in: days)) }
    }
  }

  /// Ordinary reads of another process see the move and then the deletion.
  @Test func anAddedEventThatAnotherProcessSettledDoesNotComeBack() async throws {
    let library = library()
    let id = try await connect(library)
    let new = NewCalendarEvent(
      id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
      title: "trip", time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)),
      zone: prague)
    let moved = try #require(CalendarDate(year: 2027, month: 6, day: 4).interval(in: prague))
    try await library.add(new, confirming: false)
    clock.withLock { $0 += 60 }
    let other = self.library()
    google.state.withLock {
      $0.events["mara@example.invalid"]?.append(
        event("trip", "2027-06-04T09:00:00+02:00", "2027-06-04T10:00:00+02:00"))
    }
    #expect(try await other.refresh(profile: "default", days: moved).isEmpty)
    google.state.withLock { _ = $0.events["mara@example.invalid"]?.removeLast() }
    #expect(try await other.refresh(profile: "default", days: moved).isEmpty)
    let unrelated = DateInterval(start: days.start + 90 * 86_400, duration: 86_400)
    #expect(try await library.refresh(profile: "default", days: unrelated).isEmpty)
    for library in [library, other, self.library()] {
      for days in [days, moved] {
        let events = try await library.cached(profile: "default", days: days).events
        #expect(!events.contains { $0.id == new.id })
      }
    }
  }

  /// One process reads only the old day, after another one read the new day.
  @Test func anAddedEventThatMovedStaysWhereAnotherProcessReadIt() async throws {
    let library = library()
    let id = try await connect(library)
    let new = NewCalendarEvent(
      id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
      title: "trip", time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)),
      zone: prague)
    let moved = try #require(CalendarDate(year: 2027, month: 6, day: 4).interval(in: prague))
    try await library.add(new, confirming: false)
    clock.withLock { $0 += 60 }
    let other = self.library()
    google.state.withLock {
      $0.events["mara@example.invalid"]?.append(
        event("trip", "2027-06-04T09:00:00+02:00", "2027-06-04T10:00:00+02:00"))
    }
    clock.withLock { $0 += 60 }
    let last = self.library()
    #expect(
      try await last.cached(profile: "default", days: days).events.contains { $0.id == new.id })
    #expect(try await other.refresh(profile: "default", days: moved).isEmpty)
    #expect(try await last.refresh(profile: "default", days: days).isEmpty)
    // The next launch reads other days, and checks what it kept against them.
    let relaunched = self.library()
    let unrelated = DateInterval(start: days.start + 90 * 86_400, duration: 86_400)
    #expect(try await relaunched.refresh(profile: "default", days: unrelated).isEmpty)
    for library in [last, relaunched, self.library()] {
      for (days, isKept) in [(days, false), (moved, true)] {
        let events = try await library.cached(profile: "default", days: days).events
        #expect(events.contains { $0.id == new.id } == isKept)
      }
    }
  }

  @Test(arguments: [false, true])
  func aCalendarLeavesNoEventThatAnotherProcessAdded(disconnecting: Bool) async throws {
    let settings = library()
    let id = try await connect(settings)
    #expect(try await settings.refresh(profile: "default", days: nil).isEmpty)
    let calendar = PersonalCalendar.ID(connection: id, calendar: "mara@example.invalid")
    try await library().add(
      NewCalendarEvent(
        id: .init(calendar: calendar, event: "trip"), title: "trip",
        time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)), zone: prague),
      confirming: false)
    #expect(google.state.withLock { $0.document?.contains("trip") } == true)
    if disconnecting {
      try await settings.disconnect(id)
    } else {
      try await settings.select([], connection: id)
    }
    #expect(google.state.withLock { $0.document?.contains("trip") } == false)
  }

  /// The event that replaces it has another ID, so both would show.
  @Test func anEventThatWasDeletedMeanwhileIsNotKept() async throws {
    let library = library()
    let id = try await connect(library)
    let new = NewCalendarEvent(
      id: .init(calendar: .init(connection: id, calendar: "mara@example.invalid"), event: "trip"),
      title: "trip", time: .allDay(start: friday, end: .init(year: 2026, month: 11, day: 8)),
      zone: prague)
    func isKept(_ library: CalendarLibrary) async throws -> Bool {
      try await library.cached(profile: "default", days: days).events.contains { $0.id == new.id }
    }
    let cancelled = Data(#"{"id":"trip","status":"cancelled"}"#.utf8)
    try await library.add(new, confirming: false)
    #expect(try await isKept(library))
    google.state.withLock { $0.answer = cancelled }
    await #expect(throws: CalendarFailure.deleted) { try await library.add(new, confirming: true) }
    for library in [library, self.library()] { #expect(try await !isKept(library)) }
    // The same for one that a read had, also in another process of the app that saves later.
    let trip = event("trip", "2026-11-06", "2026-11-08")
    google.state.withLock { $0.events["mara@example.invalid"]?.append(trip) }
    clock.withLock { $0 += 60 }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let other = self.library()
    for library in [library, other] { #expect(try await isKept(library)) }
    await #expect(throws: CalendarFailure.deleted) { try await library.add(new, confirming: true) }
    google.state.withLock { _ = $0.events["mara@example.invalid"]?.removeLast() }
    let later = DateInterval(start: days.start + 90 * 86_400, duration: 86_400)
    #expect(try await other.refresh(profile: "default", days: later).isEmpty)
    for library in [other, library, self.library()] { #expect(try await !isKept(library)) }
    // It was restored in Google Calendar.
    google.state.withLock { $0.events["mara@example.invalid"]?.append(trip) }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    #expect(try await isKept(library))
    // A read that Google answers from before the deletion does not bring it back, whichever process
    // it is in.
    for reading in [library, self.library()] {
      clock.withLock { $0 += 60 }
      let deleting = self.library()
      #expect(try await reading.refresh(profile: "default", days: days).isEmpty)
      #expect(try await isKept(reading))
      google.state.withLock {
        $0.beforeEvents = { _ = try? await deleting.add(new, confirming: true) }
      }
      #expect(try await reading.refresh(profile: "default", days: days).isEmpty)
      for library in [reading, deleting, self.library()] {
        #expect(try await !isKept(library))
      }
    }
  }

  // The clock can also be set back meanwhile.
  @Test(arguments: [3600, -120])
  func offlineShowsSavedEventsWithTheTimeTheyWereRead(after change: Double) async throws {
    let first = library()
    _ = try await connect(first)
    #expect(try await first.refresh(profile: "default", days: days).isEmpty)
    let read = clock.withLock { $0 }
    clock.withLock { $0 += change }
    google.state.withLock {
      for name in ["grant-0-default", "mara@example.invalid"] {
        $0.failures[name] = SessionFailure.offline
      }
    }
    // A new process, still offline.
    let second = library()
    #expect(try await second.refresh(profile: "default", days: days) == ["grant-0-default"])
    let snapshot = try await second.cached(profile: "default", days: days)
    #expect(snapshot.events.count == 2 && snapshot.missing.isEmpty)
    #expect(snapshot.parts.values.joined().allSatisfy { $0.read?.date == read && $0.hasFailed })
    // Days that were never read say so instead of looking free.
    let later = DateInterval(start: days.start + 90 * 86_400, duration: 86_400)
    let unread = try await second.cached(profile: "default", days: later)
    #expect(unread.events.isEmpty && unread.missing.count == 1)
  }

  @Test func oneCalendarsFailureLeavesTheOthersRead() async throws {
    let library = library()
    let id = try await connect(library)
    try await library.select(["mara@example.invalid", "family"], connection: id)
    google.state.withLock { $0.failures["family"] = SessionFailure.unavailable }
    #expect(try await library.refresh(profile: "default", days: days) == [id])
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.events.count == 2)
    #expect(snapshot.missing == ["family"])
  }

  @Test func aProfileSeesOnlyItsOwnConnections() async throws {
    let library = library()
    _ = try await connect(profile: "work", library)
    #expect(try await library.refresh(profile: "work", days: days).isEmpty)
    let other = try await library.cached(profile: "default", days: days)
    #expect(other.sources.isEmpty && other.events.isEmpty)
  }

  @Test func anAnswerAfterRemovalBringsNothingBack() async throws {
    let library = library()
    _ = try await connect(library)
    google.state.withLock {
      $0.beforeEvents = { [google] in google.state.withLock { $0.connections = [] } }
    }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.sources.isEmpty && snapshot.events.isEmpty)
    #expect(google.state.withLock { $0.document?.contains("standup") } != true)
  }

  @Test func disconnectingDeletesWhatWasSaved() async throws {
    let library = library()
    let id = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    #expect(google.state.withLock { $0.document?.contains("standup") } == true)
    try await library.disconnect(id)
    #expect(google.state.withLock { $0.document?.contains("standup") } == false)
  }

  @Test func aConnectionRemovedElsewhereLeavesTheDeviceAtTheNextLaunch() async throws {
    let first = library()
    _ = try await connect(first)
    #expect(try await first.refresh(profile: "default", days: days).isEmpty)
    google.state.withLock { $0.connections = [] }
    try await library().clean()
    #expect(google.state.withLock { $0.document?.contains("standup") } == false)
  }

  @Test func withoutDaysOnlyTheListsAreRead() async throws {
    let library = library()
    _ = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: nil).isEmpty)
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.sources.first?.calendars.count == 2 && snapshot.missing.count == 1)
    #expect(google.state.withLock { $0.requested.isEmpty })
  }

  @Test func anOlderAnswerDoesNotReplaceANewerOne() async throws {
    let library = library()
    _ = try await connect(library)
    let days = days
    let old = google.state.withLock { $0.events["mara@example.invalid"] ?? [] }
    let moved = event("moved", "2026-11-06T16:00:00+01:00", "2026-11-06T17:00:00+01:00")
    google.state.withLock {
      $0.beforeEvents = { [google] in
        // The next day is in the same block, and its read finishes first.
        google.state.withLock { $0.events["mara@example.invalid"] = [moved] }
        let next = DateInterval(start: days.end, duration: 86_400)
        _ = try? await library.refresh(profile: "default", days: next)
        google.state.withLock { $0.events["mara@example.invalid"] = old }
      }
    }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.events.map(\.title) == ["moved"])
  }

  @Test(arguments: [false, true])
  func aFailureFromBeforeACalendarWasChosenAgainIsNotItsOwn(elsewhere: Bool) async throws {
    let library = library(), other = elsewhere ? self.library() : library
    let id = try await connect(library)
    google.state.withLock {
      $0.beforeEvents = { [google, days] in
        try? await other.select([], connection: id)
        _ = try? await library.cached(profile: "default", days: days)
        try? await other.select(["mara@example.invalid"], connection: id)
        google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
      }
    }
    #expect(try await library.refresh(profile: "default", days: days) == [id])
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.missing.count == 1 && !snapshot.hasFailed)
  }

  @Test func aReadSettlesAFailureThoughAnotherCalendarWasUnselectedMeanwhile() async throws {
    let library = library()
    let id = try await connect(library)
    try await library.select(["mara@example.invalid", "team"], connection: id)
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    #expect(try await library.refresh(profile: "default", days: days) == [id])
    #expect(try await library.cached(profile: "default", days: days).hasFailed)
    google.state.withLock {
      $0.failures = [:]
      $0.beforeEvents = {
        try? await library.select(["mara@example.invalid"], connection: id)
      }
    }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    #expect(try await !library.cached(profile: "default", days: days).hasFailed)
  }

  @Test func aCancelledEventStaysGoneWhereTwoBlocksOverlap() async throws {
    let boundary = Date(
      timeIntervalSince1970: (days.start.timeIntervalSince1970 / CalendarLibrary.blockLength)
        .rounded(.up) * CalendarLibrary.blockLength)
    func hour(_ offset: Double) -> String { (boundary + offset * 3_600).formatted(.iso8601) }
    let library = library()
    _ = try await connect(library)
    let both = DateInterval(start: boundary - 3 * 86_400, duration: 6 * 86_400)
    let early = event("early", hour(-48), hour(-47)), last = event("last", hour(2), hour(3))
    google.state.withLock { $0.events["mara@example.invalid"] = [early, last] }
    #expect(try await library.refresh(profile: "default", days: both).isEmpty)
    #expect(try await library.cached(profile: "default", days: both).events.count == 2)

    // Only the later block is read after the event was cancelled.
    google.state.withLock { $0.events["mara@example.invalid"] = [] }
    clock.withLock { $0 += 60 }
    let after = DateInterval(start: boundary + 5 * 86_400, duration: 86_400)
    let relaunched = self.library()
    #expect(try await relaunched.refresh(profile: "default", days: after).isEmpty)
    let snapshot = try await relaunched.cached(profile: "default", days: both)
    #expect(snapshot.events.map(\.title) == ["early"])
    // Days that end before the later block starts know it as well.
    let before = DateInterval(start: boundary - 3 * 86_400, duration: 3 * 86_400 - 1)
    google.state.withLock {
      $0.events["mara@example.invalid"] = [event("long", hour(-30), hour(2))]
    }
    #expect(try await relaunched.refresh(profile: "default", days: both).isEmpty)
    google.state.withLock { $0.events["mara@example.invalid"] = [] }
    clock.withLock { $0 += 60 }
    let later = self.library()
    #expect(try await later.cached(profile: "default", days: before).events.count == 1)
    #expect(try await later.refresh(profile: "default", days: after).isEmpty)
    #expect(try await later.cached(profile: "default", days: before).events.isEmpty)
  }

  @Test func aLongEventInAWeekThatWasNeverReadSaysHowOldItIs() async throws {
    let boundary = Date(
      timeIntervalSince1970: (days.start.timeIntervalSince1970 / CalendarLibrary.blockLength)
        .rounded(.up) * CalendarLibrary.blockLength)
    func day(_ offset: Double) -> String { (boundary + offset * 86_400).formatted(.iso8601) }
    let library = library()
    let id = try await connect(library)
    google.state.withLock {
      $0.events["mara@example.invalid"] = [event("vacation", day(-3), day(9))]
    }
    let read = clock.withLock { $0 }
    let before = DateInterval(start: boundary - 7 * 86_400, duration: 7 * 86_400 - 1)
    #expect(try await library.refresh(profile: "default", days: before).isEmpty)
    clock.withLock { $0 += 3_600 }
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    let after = DateInterval(start: boundary + 86_400, duration: 7 * 86_400)
    #expect(try await library.refresh(profile: "default", days: after) == [id])
    let snapshot = try await library.cached(profile: "default", days: after)
    #expect(snapshot.events.map(\.title) == ["vacation"])
    #expect(snapshot.reads.values.map(\.date) == [read] && !snapshot.missing.isEmpty)
  }

  @Test func aMovedEventThatIsCancelledDoesNotComeBack() async throws {
    let far = DateInterval(start: days.start + 2 * CalendarLibrary.blockLength, duration: 86_400)
    func at(_ day: DateInterval) -> String {
      event(
        "review", (day.start + 36_000).formatted(.iso8601), (day.start + 39_600).formatted(.iso8601)
      )
    }
    _ = try await connect(library())
    for (events, read) in [([at(days)], days), ([at(far)], far), ([], far)] {
      google.state.withLock { $0.events["mara@example.invalid"] = events }
      clock.withLock { $0 += 60 }
      #expect(try await library().refresh(profile: "default", days: read).isEmpty)
      let shown = try await library().cached(profile: "default", days: days).events
      #expect(shown.count == (read == days ? 1 : 0))
    }
  }

  /// The event moved to days in another block and was cancelled there, while an answer from before
  /// both was on its way. The answer with the move comes before that one, or as the last of all.
  @Test(.hangLimit, arguments: [false, true])
  func anOlderAnswerDoesNotBringBackAnEventThatMovedAndWasCancelled(last: Bool) async throws {
    let far = DateInterval(start: days.start + 2 * CalendarLibrary.blockLength, duration: 86_400)
    let old = event("review", "2026-11-06T10:00:00+01:00", "2026-11-06T11:00:00+01:00")
    let moved = event(
      "review", (far.start + 36_000).formatted(.iso8601), (far.start + 39_600).formatted(.iso8601))
    let library = library()
    _ = try await connect(library)
    let (cancelled, sawCancelled) = AsyncStream<Void>.makeStream()
    let (kept, keptOld) = AsyncStream<Void>.makeStream()
    let move = Mutex<Task<Void, Never>?>(nil)
    let answer: @Sendable ([String]) -> Void = { [google] events in
      google.state.withLock { $0.events["mara@example.invalid"] = events }
    }
    defer { keptOld.finish() }
    @Sendable func read() async {
      do { #expect(try await library.refresh(profile: "default", days: far).isEmpty) } catch {
        Issue.record(error)
      }
    }
    google.state.withLock {
      $0.beforeEvents = { [google] in
        google.state.withLock {
          $0.beforeEvents = {
            answer([])
            if last {
              await read()
              sawCancelled.finish()
              for await _ in kept {}
            }
            answer([moved])
          }
        }
        let moving = Task {
          await read()
          // Also where the read ended before it was held.
          sawCancelled.finish()
        }
        move.withLock { $0 = moving }
        if last {
          for await _ in cancelled {}
        } else {
          await moving.value
          answer([])
          await read()
        }
        answer([old])
      }
    }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    keptOld.finish()
    await move.withLock { $0 }?.value
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.events.isEmpty && snapshot.missing.isEmpty)
  }

  @Test func aClockThatIsSetBackLosesNoEvents() async throws {
    let time = Mutex(clock.withLock { $0 })
    let library = CalendarLibrary(google) { time.withLock { $0 } }
    _ = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let count = try await library.cached(profile: "default", days: days).events.count
    time.withLock { $0 -= 120 }
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    let snapshot = try await library.cached(profile: "default", days: days)
    #expect(count > 0 && snapshot.events.count == count)
    // The time shown stays the clock's own.
    let read = time.withLock { $0 }
    #expect(snapshot.reads.values.allSatisfy { $0.date == read })
  }

  @Test func aCalendarChosenAgainStartsEmptyThoughNothingCouldBeLookedUp() async throws {
    let library = library()
    let id = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    try await library.select([], connection: id)
    google.state.withLock { $0.failures = [:] }
    try await library.select(["mara@example.invalid"], connection: id)
    for library in [library, self.library()] {
      let snapshot = try await library.cached(profile: "default", days: days)
      #expect(snapshot.events.isEmpty && snapshot.missing == ["mara@example.invalid"])
    }
  }

  @Test(arguments: [false, true])
  func aCalendarIsChosenAgainOnlyOnceItsEventsAreDeleted(relaunched: Bool) async throws {
    var library = library()
    let id = try await connect(library)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    google.state.withLock { $0.failures["save"] = SessionFailure.unavailable }
    try await library.select([], connection: id)
    if relaunched { library = self.library() }
    let last = library
    await #expect(throws: (any Error).self) {
      try await last.select(["mara@example.invalid"], connection: id)
    }
    #expect(google.state.withLock { $0.connections.first?.selected.isEmpty } == true)
    google.state.withLock { $0.failures = [:] }
    try await last.select(["mara@example.invalid"], connection: id)
    for library in [last, self.library()] {
      let snapshot = try await library.cached(profile: "default", days: days)
      #expect(snapshot.events.isEmpty && snapshot.missing == ["mara@example.invalid"])
    }
  }

  @Test func anOlderListDoesNotReplaceANewerOne() async throws {
    let library = library()
    let id = try await connect(library)
    let all = google.state.withLock { $0.lists[id] ?? [] }
    google.state.withLock {
      $0.lists[id] = Array(all.prefix(1))
      $0.beforeList = { [google] in
        // Another window lists them after a calendar was added, and is answered first.
        google.state.withLock { $0.lists[id] = all }
        _ = try? await library.refresh(profile: "default", days: nil)
        google.state.withLock { $0.lists[id] = Array(all.prefix(1)) }
      }
    }
    #expect(try await library.refresh(profile: "default", days: nil).isEmpty)
    let snapshot = try await library.cached(profile: "default", days: nil)
    #expect(snapshot.sources.first?.calendars.count == 2)
  }

  @Test func onlyTheNewestBlocksAreSaved() async throws {
    var library = library()
    _ = try await connect(library)
    let weeks = (0...CalendarLibrary.keptBlocks).map {
      DateInterval(start: days.start + Double($0) * CalendarLibrary.blockLength, duration: 86_400)
    }
    for week in weeks {
      clock.withLock { $0 += 1 }
      library = self.library()
      #expect(try await library.refresh(profile: "default", days: week).isEmpty)
    }
    // The process that read the last one still has the first.
    #expect(try await library.cached(profile: "default", days: weeks[0]).missing.isEmpty)
    library = self.library()
    #expect(try await library.cached(profile: "default", days: weeks[0]).missing.count == 1)
    #expect(try await library.cached(profile: "default", days: weeks[1]).missing.isEmpty)
  }

  @Test func aSelectedCalendarThatIsNoLongerListedCanBeUnselected() async throws {
    let library = library()
    let id = try await connect(library)
    try await library.select(["mara@example.invalid", "family"], connection: id)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    google.state.withLock {
      $0.lists[id]?.removeLast()
      $0.failures["family"] = SessionFailure.unavailable
    }
    #expect(try await library.refresh(profile: "default", days: days) == [id])
    var snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.sources.first?.calendars.map(\.name) == ["Mara", "Family"])
    #expect(snapshot.sources.first?.calendars.last?.isWritable == false)
    #expect(snapshot.events.count == 3)
    try await library.select(["mara@example.invalid"], connection: id)
    #expect(try await library.refresh(profile: "default", days: days).isEmpty)
    snapshot = try await library.cached(profile: "default", days: days)
    #expect(snapshot.sources.first?.calendars.map(\.name) == ["Mara"])
  }

  @Test func aSelectedCalendarCanBeUnselectedBeforeTheFirstList() async throws {
    let library = library()
    let id = try await connect(library)
    google.state.withLock { $0.failures[id] = SessionFailure.offline }
    #expect(try await library.refresh(profile: "default", days: days) == [id])
    var source = try await library.cached(profile: "default", days: days).sources.first
    #expect(source?.calendars.map(\.name) == ["mara@example.invalid"])
    #expect(source?.isUnlisted == true)
    try await library.select([], connection: id)
    source = try await library.cached(profile: "default", days: days).sources.first
    #expect(source?.calendars.isEmpty == true)
  }

  @Test func aSelectedCalendarThatCouldNotBeSavedCanBeUnselectedAfterARelaunch() async throws {
    let last = library(), id = try await connect(last)
    let all = google.state.withLock { $0.lists[id] ?? [] }
    google.state.withLock { $0.lists[id] = Array(all.prefix(1)) }
    #expect(try await last.refresh(profile: "default", days: nil).isEmpty)
    google.state.withLock {
      $0.lists[id] = all
      $0.failures["save"] = SessionFailure.unavailable
    }
    _ = try await last.refresh(profile: "default", days: nil)
    try await last.select(["mara@example.invalid", "family"], connection: id)
    let source = try await library().cached(profile: "default", days: nil).sources.first
    #expect(source?.calendars.map(\.name) == ["Mara", "family"])
  }

  @Test func twoLibrariesKeepWhatBothRead() async throws {
    let first = library(), second = library()
    _ = try await connect(first)
    _ = try await second.cached(profile: "default", days: days)
    #expect(try await first.refresh(profile: "default", days: days).isEmpty)
    let later = DateInterval(start: days.start + 90 * 86_400, duration: 86_400)
    #expect(try await second.refresh(profile: "default", days: later).isEmpty)
    // A later save of the same library works again as well.
    #expect(try await second.refresh(profile: "default", days: later).isEmpty)
    #expect(google.state.withLock { $0.revision } == 3)
    let relaunched = library()
    for days in [days, later] {
      #expect(try await relaunched.cached(profile: "default", days: days).missing.isEmpty)
    }
  }

  @Test func aFailureStaysWhenAnotherLibrarySavedTheSameDays() async throws {
    let first = library()
    let id = try await connect(first)
    clock.withLock { $0 -= 120 }
    let second = library()
    _ = try await second.cached(profile: "default", days: days)
    #expect(try await first.refresh(profile: "default", days: days).isEmpty)
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    #expect(try await second.refresh(profile: "default", days: days) == [id])
    let snapshot = try await second.cached(profile: "default", days: days)
    #expect(snapshot.missing.isEmpty && snapshot.hasFailed)
  }
}
