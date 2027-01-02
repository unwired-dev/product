import Foundation
import MailDomain
import Synchronization
import Testing

@testable import MailEngine
@testable import MailPresentation

/// Adds events through the page's own library to calendars that answer like Google.
@Suite(.serialized) @MainActor final class NewEventTests {
  private let google = SyntheticCalendars()
  private let own = "mara@example.invalid"
  private let now = Date(timeIntervalSince1970: 1_793_959_500)

  private let english = InterfaceCatalog(
    directory: URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL,
    preferred: { ["en"] })

  private func page(
    _ day: CalendarDate = CalendarDate(year: 2026, month: 11, day: 27),
    catalog: InterfaceCatalog = InterfaceCatalog(), window: String? = nil
  ) async throws -> CalendarPage {
    let calendars = Calendars(google)
    let id = try await calendars.connect(profile: "default", suggesting: nil)
    google.state.withLock {
      $0.lists[id] = [
        #"{"id":"family","summary":"Family","accessRole":"writerWithoutPrivateAccess"}"#,
        #"{"id":"mara@example.invalid","summary":"Mara","accessRole":"owner"}"#,
        #"{"id":"holidays","summary":"Team holidays","accessRole":"reader"}"#,
        #"{"id":"other","summary":"Not shown","accessRole":"owner"}"#,
      ]
    }
    try await google.select(["family", own, "holidays"], connection: id)
    let now = now
    let page = CalendarPage(
      calendars, profile: "default", name: { "Personal" }, suggesting: nil,
      catalog: catalog, window: window, present: { try await $0() }, now: { now })
    page.day = day
    await page.refresh()
    return page
  }

  private func setNeedsSignIn(_ needsSignIn: Bool) {
    google.state.withLock {
      $0.connections = $0.connections.map {
        CalendarConnection(
          id: $0.id, profile: $0.profile, address: $0.address, selected: $0.selected,
          needsSignIn: needsSignIn)
      }
    }
  }

  /// The next event finds that the account needs its permission again.
  private func revoke() {
    setNeedsSignIn(true)
    google.state.withLock { $0.failures["add"] = CalendarFailure.signInRequired }
  }

  private func sent() throws -> [[String: Any]] {
    try google.state.withLock { $0.added }.map {
      try #require(try JSONSerialization.jsonObject(with: $0.body) as? [String: Any])
    }
  }

  @Test func offersOnlyShownCalendarsThatTakeEvents() async throws {
    let page = try await page()
    page.compose()
    let event = try #require(page.newEvent)
    #expect(event.calendars.map(\.name) == ["Family", "Mara"])
    #expect(event.calendar?.calendar == own)
    #expect(page.readOnly.map(\.name) == ["Team holidays"])
    // Opening the form asks the provider for nothing.
    #expect(google.state.withLock { $0.added.isEmpty })
  }

  /// The dates stay the same whatever zone the device or the calendar is in, and the last one is
  /// part of the event.
  @Test func anEventOfSeveralDaysKeepsItsDates() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    event.title = " Weekend in Brno "
    event.allDay = true
    event.end = try #require(page.calendar.date(byAdding: .day, value: 2, to: event.start))
    #expect(await event.add())
    let body = try #require(try sent().first)
    #expect(body["summary"] as? String == "Weekend in Brno")
    #expect(body["start"] as? [String: String] == ["date": "2026-11-27"])
    #expect(body["end"] as? [String: String] == ["date": "2026-11-30"])
    #expect(body["attendees"] == nil)
    await page.reload()
    let days = (26...30).map { CalendarDate(year: 2026, month: 11, day: $0) }
    #expect(
      days.map { page.events(on: $0).map(\.title) }
        == [[], ["Weekend in Brno"], ["Weekend in Brno"], ["Weekend in Brno"], []])
  }

  /// A mailbox that is added or removed, also on another device, replaces what every window shows.
  @Test func anOpenEventOutlivesTheAccountsMailboxes() async throws {
    let first = try await page(window: "one")
    let now = now
    func replaced(_ profile: String = "default", window: String = "one") -> CalendarPage {
      CalendarPage(
        first.calendars, profile: profile, name: { "Personal" }, suggesting: nil,
        catalog: InterfaceCatalog(), window: window, present: { try await $0() }, now: { now })
    }
    first.compose()
    let event = try #require(first.newEvent)
    event.title = "Dentist"
    google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
    #expect(await !event.add())
    google.state.withLock { $0.failures["add"] = nil }
    #expect(replaced("work").newEvent == nil && replaced(window: "two").newEvent == nil)
    let page = replaced()
    #expect(page.newEvent === event && event.isUnconfirmed && event.isValid)
    #expect(page.day == first.day)
    // The view of the page before can still close its form.
    first.newEvent = nil
    #expect(await event.add())
    #expect(page.newEvent == nil && replaced().newEvent == nil)
    let tries = google.state.withLock { $0.tries }
    #expect(tries.map(\.confirming) == [false, true] && tries[0].id == tries[1].id)
    // A form that the person closed stays closed.
    page.compose()
    page.newEvent = nil
    #expect(replaced().newEvent == nil)
  }

  /// A notification can show another Mail Profile while Google may have the event.
  @Test func anOpenEventOutlivesAnotherProfilesEvent() async throws {
    let first = try await page(window: "one")
    let now = now
    func shown(_ profile: String) -> CalendarPage {
      CalendarPage(
        first.calendars, profile: profile, name: { "" }, suggesting: nil,
        catalog: InterfaceCatalog(), window: "one", present: { try await $0() }, now: { now })
    }
    first.compose()
    let event = try #require(first.newEvent)
    let work = shown("work")
    work.compose()
    #expect(shown("default").newEvent === event)
    #expect(await event.add())
    #expect(shown("default").newEvent == nil && shown("work").newEvent === work.newEvent)
  }

  /// The form can go away with its window or its account, without being closed.
  @Test func anAbandonedEventIsReleased() async throws {
    for release: (Calendars) -> Void in [
      { $0.forgetEntering(in: "one") }, { $0.forgetEntering() }, { $0.clean(profiles: ["work"]) },
    ] {
      weak var event: NewEvent?
      weak var calendars: Calendars?
      do {
        let page = try await page(window: "one")
        page.compose()
        event = page.newEvent
        calendars = page.calendars
        page.calendars.forgetEntering(in: "two")
        page.calendars.clean(profiles: ["default"])
        page.calendars.clean(profiles: nil)
        #expect(page.newEvent != nil)
        release(page.calendars)
      }
      #expect(event == nil && calendars == nil)
    }
  }

  @Test func aTimedEventNamesTheZoneOfItsHours() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    event.title = "Dentist"
    #expect(await event.add())
    let start = try #require(try sent().first?["start"] as? [String: String])
    #expect(start["timeZone"] == TimeZone.current.identifier)
    #expect(try Date(#require(start["dateTime"]), strategy: .iso8601) == event.start)
    #expect(page.calendar.component(.hour, from: event.start) == 9)
    // Google takes RFC 3339, whose offset has a colon.
    let sent = try GoogleCalendarPages.body(
      NewCalendarEvent(
        id: .init(calendar: .init(connection: "c", calendar: own), event: "e"), title: "",
        time: .timed(start: now, end: now), zone: #require(TimeZone(identifier: "Asia/Kolkata"))))
    #expect(String(decoding: sent, as: UTF8.self).contains(#""2026-11-06T15:35:00+05:30""#))
  }

  @Test func movingTheStartKeepsTheLength() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    let length = event.end.timeIntervalSince(event.start)
    event.start += 86_400 + 1_800
    #expect(event.end.timeIntervalSince(event.start) == length)
    event.end = event.start - 60
    #expect(!event.isValid)
    #expect(!(await event.add()))
    #expect(try sent().isEmpty)
    // An hour before midnight is one day, not two.
    event.start = try #require(
      page.calendar.date(bySettingHour: 23, minute: 0, second: 0, of: event.start))
    event.end = event.start + 3_600
    event.allDay = true
    #expect(page.calendar.isDate(event.start, inSameDayAs: event.end) && event.isValid)
    event.allDay = false
    #expect(event.end == event.start + 3_600)
    event.end = event.start
    #expect(!event.isValid)
  }

  @Test func aFailureKeepsWhatWasEnteredAndCanBeTriedAgain() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    event.title = "Dentist"
    for (error, failure) in [
      (SessionFailure.offline as any Error, NewEvent.Failure.offline),
      (SessionFailure.unavailable, .unsaved),
    ] {
      google.state.withLock { $0.failures["add"] = error }
      #expect(!(await event.add()))
      #expect(event.failure == failure && !event.isLocked && event.title == "Dentist")
    }
    google.state.withLock { $0.failures["add"] = nil }
    #expect(await event.add())
    #expect(try sent().count == 1)
  }

  @Test func aLostAnswerLocksTheEventAndSendsTheSameOne() async throws {
    let page = try await page(catalog: english)
    let event = NewEvent(page, now: now)
    event.title = "Dentist"
    google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
    #expect(!(await event.add()))
    #expect(event.failure == .unconfirmed && event.isLocked)
    // Signing in again does not settle whether it was added.
    revoke()
    #expect(!(await event.add()))
    #expect(event.needsSignIn && event.isLocked)
    for key in ["unconfirmed", "signIn"] {
      #expect(event.message?.contains(page.catalog.text("calendar.newEvent." + key)) == true)
    }
    await event.signIn()
    #expect(event.failure == .unconfirmed && event.isLocked)
    google.state.withLock { $0.failures["add"] = nil }
    #expect(await event.add())
    let tries = google.state.withLock { $0.tries }
    #expect(Set(tries.map(\.id)).count == 1)
    #expect(tries.map(\.confirming) == [false, true, true])
  }

  /// The answer is lost, and another device moves the event before this one looks for it.
  @Test func anEventThatWasMovedMeanwhileShowsWhereItIsNow() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    event.allDay = true
    google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
    #expect(!(await event.add()))
    let id = try #require(google.state.withLock { $0.tries.first?.id.event })
    google.state.withLock {
      $0.failures["add"] = nil
      $0.answer = Data(
        #"{"id":"\#(id)","start":{"date":"2026-11-30"},"end":{"date":"2026-12-01"}}"#.utf8)
    }
    #expect(await event.add())
    #expect(page.day == CalendarDate(year: 2026, month: 11, day: 30))
  }

  /// Google keeps a cancelled copy also where an event was moved from, so a new one could be a second.
  @Test func anEventThatWasDeletedOrMovedMeanwhileIsNotAddedAgain() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
    #expect(!(await event.add()))
    google.state.withLock { $0.failures["add"] = CalendarFailure.deleted }
    #expect(!(await event.add()))
    #expect(event.message == page.catalog.text("calendar.newEvent.deleted"))
    google.state.withLock { $0.failures["add"] = nil }
    #expect(event.isLocked && !event.isValid)
    #expect(!(await event.add()))
    #expect(google.state.withLock { $0.tries.count } == 2)
  }

  /// What helps depends on the chosen calendar, also when another read found the problem.
  @Test func theChosenCalendarTellsWhatHelps() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    google.state.withLock { $0.failures["add"] = CalendarFailure.refused }
    #expect(!(await event.add()))
    #expect(event.message != nil)
    event.calendar = page.writable.first?.id
    #expect(event.message == nil && event.isValid)
    func change(_ needsSignIn: Bool, _ calendars: [String]) async {
      setNeedsSignIn(needsSignIn)
      google.state.withLock { for id in $0.lists.keys { $0.lists[id] = calendars } }
      await page.refresh()
    }
    await change(true, [])
    #expect(event.needsSignIn && event.message != nil)
    await change(false, [])
    #expect(!event.needsSignIn && event.message == page.catalog.text("calendar.newEvent.refused"))
    #expect(!event.isValid)
  }

  /// The refusal is known in every window, also while the account's calendars cannot be listed.
  @Test func aCalendarThatRefusedIsNotOfferedAgainUntilItIsListed() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    let refused = try #require(event.calendar)
    google.state.withLock {
      $0.failures["add"] = CalendarFailure.refused
      $0.failures[refused.connection] = SessionFailure.offline
    }
    #expect(!(await event.add()))
    for _ in 1...2 {
      #expect(!event.isValid && event.message == page.catalog.text("calendar.newEvent.refused"))
      #expect(!(await event.add()))
      await page.refresh()
    }
    #expect(google.state.withLock { $0.tries.count } == 1)
    let other = NewEvent(page, now: now)
    #expect(other.isValid && other.calendars.map(\.name) == ["Family"])
    google.state.withLock { $0.failures = [:] }
    await page.refresh()
    #expect(page.writable.map(\.name) == ["Family", "Mara"])
    #expect(event.isValid && event.message == nil)
  }

  /// Another window can disconnect the account while the form asks to sign in to it.
  @Test(arguments: [false, true])
  func aDisconnectedAccountOffersNoSignIn(unconfirmed: Bool) async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    if unconfirmed {
      google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
      #expect(!(await event.add()))
    }
    revoke()
    #expect(!(await event.add()))
    #expect(event.needsSignIn)
    // Another window can also give the permission again.
    setNeedsSignIn(false)
    await page.refresh()
    #expect(!event.needsSignIn && event.isValid && event.isLocked == unconfirmed)
    #expect(
      event.message
        == page.catalog.text("calendar.newEvent." + (unconfirmed ? "unconfirmed" : "unsaved")))
    // The account can also stop listing the calendar, or be disconnected.
    google.state.withLock { state in
      state.lists = state.lists.mapValues { _ in [] }
      state.connections = state.connections.map {
        CalendarConnection(
          id: $0.id, profile: $0.profile, address: $0.address, selected: [], needsSignIn: false)
      }
    }
    await page.refresh()
    #expect(event.calendars.first { $0.id == event.calendar }?.name == "Mara" && !event.isValid)
    google.state.withLock { $0.connections = [] }
    await page.refresh()
    // Nothing can look for the event any more, also not an account that is connected again.
    #expect(!event.needsSignIn && event.isLocked == unconfirmed && !event.isValid)
    #expect(event.calendars.first { $0.id == event.calendar }?.name == "Mara")
    let key = unconfirmed ? "unreachable" : "refused"
    #expect(event.message == page.catalog.text("calendar.newEvent." + key))
  }

  /// Signing in would not tell whether the event is there.
  @Test func anUnselectedCalendarAsksForNoSignIn() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
    #expect(!(await event.add()))
    setNeedsSignIn(true)
    await page.refresh()
    #expect(event.needsSignIn)
    let id = try #require(event.calendar?.connection)
    try await google.select(["family"], connection: id)
    await page.refresh()
    #expect(!event.needsSignIn && !event.isValid)
    #expect(event.message == page.catalog.text("calendar.newEvent.unreachable"))
  }

  private func clock(_ zone: String) throws -> Calendar {
    var clock = Calendar(identifier: .gregorian)
    clock.timeZone = try #require(TimeZone(identifier: zone))
    return clock
  }

  /// In Prague clocks show 2:00 twice on this night.
  @Test func theNoteNamesBothZonesWhenClocksChange() async throws {
    let event = NewEvent(
      try await page(catalog: english), now: now, clock: try clock("Europe/Prague"))
    event.start = try Date("2027-10-31T02:00:00+02:00", strategy: .iso8601)
    #expect(event.end == (try Date("2027-10-31T02:00:00+01:00", strategy: .iso8601)))
    #expect(event.note.hasPrefix("Times are in Prague · CEST–CET."))
    event.start += 86_400
    #expect(event.note.hasPrefix("Times are in Prague · CET."))
  }

  /// In Santiago this day begins at 1:00.
  @Test func aDayThatBeginsLateChangesNoDateAndNoHour() async throws {
    let clock = try clock("America/Santiago")
    let event = NewEvent(
      try await page(CalendarDate(year: 2027, month: 9, day: 5)), now: now, clock: clock)
    event.start = try #require(
      clock.date(bySettingHour: 23, minute: 0, second: 0, of: event.start))
    let end = event.end
    #expect(end == clock.startOfDay(for: end))
    event.allDay = true
    event.allDay = false
    #expect(event.end == end)
    event.allDay = true
    event.start = clock.startOfDay(for: event.start)
    event.end = try #require(clock.date(byAdding: .day, value: 2, to: event.start))
    event.start = try #require(clock.date(byAdding: .day, value: 1, to: event.start))
    #expect(await event.add())
    let body = try #require(try sent().first)
    #expect(body["start"] as? [String: String] == ["date": "2027-09-06"])
    #expect(body["end"] as? [String: String] == ["date": "2027-09-09"])
  }

  /// Samoa skipped 30 December 2011.
  @Test func aSingleDayEndsOnTheNextDate() async throws {
    let day = CalendarDate(year: 2011, month: 12, day: 29)
    let event = NewEvent(try await page(day), now: now, clock: try clock("Pacific/Apia"))
    event.allDay = true
    #expect(await event.add())
    #expect(try sent().first?["end"] as? [String: String] == ["date": "2011-12-30"])
  }

  @Test func theNoteNamesTheCalendarsThatTakeNoEventsNow() async throws {
    let page = try await page(catalog: english)
    let event = NewEvent(page, now: now)
    #expect(event.note.contains("Team holidays") && !event.note.contains("Family"))
    google.state.withLock {
      for id in $0.lists.keys {
        $0.lists[id] = [
          #"{"id":"family","summary":"Family","accessRole":"reader"}"#,
          #"{"id":"mara@example.invalid","summary":"Mara","accessRole":"owner"}"#,
          #"{"id":"holidays","summary":"Team holidays","accessRole":"writer"}"#,
        ]
      }
    }
    await page.refresh()
    #expect(!event.note.contains("Team holidays") && event.note.contains("Family"))
    #expect(event.calendars.map(\.name) == ["Mara", "Team holidays"])
  }

  /// A menu on iPhone and iPad shows rows with the same title as one.
  @Test func calendarsWithTheSameNameAreToldApart() async throws {
    let page = try await page(catalog: english)
    google.state.withLock {
      for id in $0.lists.keys {
        $0.lists[id] = [
          #"{"id":"family","summary":"Home","accessRole":"writer"}"#,
          #"{"id":"mara@example.invalid","summary":"Mara","accessRole":"owner"}"#,
          #"{"id":"holidays","summary":"Home","accessRole":"reader"}"#,
        ]
      }
    }
    await page.refresh()
    let event = NewEvent(page, now: now)
    #expect(event.calendars.map(event.title) == ["Home · family", "Mara"])
    #expect(event.note.contains("Home · holidays is read only"))
    // Another account has one too.
    let id = try await page.calendars.connect(
      profile: "default", suggesting: "petra@example.invalid")
    google.state.withLock {
      $0.lists[id] = [#"{"id":"petra@example.invalid","summary":"Mara","accessRole":"reader"}"#]
    }
    await page.refresh()
    #expect(event.note.contains("and Mara · petra@example.invalid"))
    // Neither of two can be chosen.
    google.state.withLock {
      $0.lists[id] = [#"{"id":"petra@example.invalid","summary":"Home","accessRole":"reader"}"#]
      for other in $0.lists.keys where other != id {
        $0.lists[other] = [
          #"{"id":"mara@example.invalid","summary":"Home","accessRole":"reader"}"#,
          #"{"id":"family","summary":"Family","accessRole":"writer"}"#,
        ]
      }
    }
    await page.refresh()
    #expect(
      event.note.contains(
        "Home · mara@example.invalid, Home · holidays, and Home · petra@example.invalid are read"))
  }

  /// Two accounts can have a shared calendar of the same name and of the other one's address.
  @Test(arguments: ["mara@example.invalid", "petra@example.invalid"])
  func everyCalendarHasItsOwnLabel(account: String) async throws {
    let page = try await page(catalog: english)
    let mara = try #require(google.state.withLock { $0.lists.keys.first })
    let petra = try await page.calendars.connect(
      profile: "default", suggesting: "petra@example.invalid")
    try await google.select([own, "petra@example.invalid"], connection: mara)
    google.state.withLock {
      $0.lists[mara] = [
        #"{"id":"mara@example.invalid","summary":"Home","accessRole":"owner"}"#,
        #"{"id":"petra@example.invalid","summary":"Home","accessRole":"reader"}"#,
      ]
      $0.lists[petra] = [#"{"id":"petra@example.invalid","summary":"Home","accessRole":"owner"}"#]
    }
    await page.refresh()
    let event = NewEvent(page, now: now)
    let labels = page.sources.flatMap(\.calendars).map(event.label)
    #expect(labels.count == 3 && Set(labels).count == 3)
    #expect(event.note.contains("Home · petra@example.invalid · mara@example.invalid is read"))
    // A locked event still says where to look.
    let chosen = try #require(
      event.calendars.first { $0.account == account && $0.id.calendar == account })
    event.calendar = chosen.id
    let label = event.label(of: chosen)
    google.state.withLock { $0.failures["add"] = CalendarFailure.unconfirmed }
    #expect(!(await event.add()))
    try await page.calendars.disconnect(
      try #require(page.sources.first { $0.id == chosen.id.connection }).connection)
    await page.refresh()
    #expect(event.label(of: chosen) == label)
    let left = page.sources.flatMap(\.calendars).map(event.label)
    #expect(!left.isEmpty && !left.contains(label))
  }

  @Test func aSecondPressSendsNothing() async throws {
    let page = try await page()
    let event = NewEvent(page, now: now)
    google.state.withLock { $0.beforeAdd = { _ = await event.add() } }
    #expect(await event.add())
    #expect(google.state.withLock { $0.tries.count } == 1)
  }
}
