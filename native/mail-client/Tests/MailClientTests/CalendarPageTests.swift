import Foundation
import MailDomain
import Observation
import Synchronization
import Testing

@testable import MailEngine
@testable import MailPresentation

extension CalendarConnection {
  fileprivate func selecting(_ calendars: Set<String>) -> CalendarConnection {
    CalendarConnection(
      id: id, profile: profile, address: address, selected: calendars, needsSignIn: needsSignIn)
  }
}

/// Chooses English as Settings does, and saves nothing.
private final class EnglishDefaults: UserDefaults {
  override func string(forKey key: String) -> String? { "en" }
}

@Suite @MainActor final class CalendarPageTests {
  private let google = SyntheticCalendars()
  private nonisolated let clock = Mutex(Date(timeIntervalSince1970: 1_793_800_000))
  /// What setting the device's clock adds to it, without any time passing.
  private nonisolated let correction = Mutex<TimeInterval>(0)
  private nonisolated let start = ContinuousClock.now
  private nonisolated var now: Date { clock.withLock { $0 } + correction.withLock { $0 } }
  private nonisolated var instant: ContinuousClock.Instant {
    start + .seconds(clock.withLock { $0 }.timeIntervalSince1970 - 1_793_800_000)
  }
  private var today: CalendarDate { CalendarDate(now, in: .current) }

  private func event(_ id: String, _ hours: ClosedRange<Double>, _ more: String = "") -> String {
    let start = today.interval(in: .current)!.start
    func time(_ hour: Double) -> String { (start + hour * 3_600).formatted(.iso8601) }
    return #"{"id":"\#(id)","summary":"\#(id)"\#(more),"#
      + #""start":{"dateTime":"\#(time(hours.lowerBound))"},"#
      + #""end":{"dateTime":"\#(time(hours.upperBound))"}}"#
  }

  private func page(catalog: InterfaceCatalog = InterfaceCatalog()) async -> CalendarPage {
    google.state.withLock {
      $0.connections = [
        CalendarConnection(
          id: "grant", profile: "personal", address: "mara@example.invalid",
          selected: ["mara@example.invalid"], needsSignIn: false)
      ]
      $0.lists["grant"] = [#"{"id":"mara@example.invalid","summary":"Mara"}"#]
      $0.events["mara@example.invalid"] = [
        event("Standup", 9...9.25),
        event("Party", 10...11, #","attendees":[{"self":true,"responseStatus":"declined"}]"#),
      ]
    }
    let page = another(
      Calendars(google, now: { self.now }, instant: { self.instant }), catalog: catalog)
    await page.refresh()
    return page
  }

  /// English text, dates and lists, whatever this Mac's language and region.
  private var english: InterfaceCatalog {
    let directory = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    return InterfaceCatalog(directory: directory, defaults: EnglishDefaults())
  }

  private func another(
    _ calendars: Calendars, showsEvents: Bool = true,
    catalog: InterfaceCatalog = InterfaceCatalog()
  ) -> CalendarPage {
    CalendarPage(
      calendars, profile: "personal", name: { "Personal" }, suggesting: nil,
      catalog: catalog, showsEvents: showsEvents, present: { try await $0() }, now: { self.now })
  }

  /// Observes the page as `calendarPage(_:)` does in a window, until it is cancelled.
  private func show(_ page: CalendarPage) -> Task<Void, Never> {
    Task {
      var shown: CalendarPage.Reading?
      var observing: Task<Void, Never>?
      while !Task.isCancelled {
        if shown != page.reading {
          observing?.cancel()
          shown = page.reading
          observing = Task { await page.observe() }
        }
        try? await Task.sleep(for: .milliseconds(5))
      }
      observing?.cancel()
    }
  }

  private func clock(_ time: Date, on page: CalendarPage) -> String {
    page.catalog.clock(time, zone: .current)
  }

  private func age(_ seconds: TimeInterval, on page: CalendarPage) -> String {
    page.catalog.updated(now - seconds, now: now)
  }

  private var requested: Int { google.state.withLock { $0.requested.count } }

  private func until(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
      try #require(ContinuousClock.now < deadline, "Waited too long")
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  /// Holds the next answer with events until the returned stream finishes.
  private func hold() -> AsyncStream<Void>.Continuation {
    let (released, release) = AsyncStream<Void>.makeStream()
    google.state.withLock {
      $0.requested = []
      $0.beforeEvents = { for await _ in released {} }
    }
    return release
  }

  @Test func signInRunsOverTheWindowThatAsked() async throws {
    google.state.withLock { $0.presented = false }
    let google = google
    let page = CalendarPage(
      Calendars(google), profile: "personal", name: { "Personal" }, suggesting: nil,
      catalog: InterfaceCatalog(),
      present: { signIn in
        google.state.withLock { $0.presented = true }
        defer { google.state.withLock { $0.presented = false } }
        try await signIn()
      })
    page.connect()
    #expect(await page.request?.ask() == true)
    await page.reload()
    await page.signIn(to: try #require(page.sources.first).connection)
    #expect(page.refusal == nil)
  }

  @Test func settingsHoldsNoEvents() async {
    let window = await page()
    google.state.withLock { $0.requested = [] }
    let settings = another(window.calendars, showsEvents: false)
    await settings.refresh()
    #expect(settings.sources.first?.calendars.count == 1)
    #expect(settings.snapshot?.events.isEmpty == true && window.snapshot?.events.isEmpty == false)
    #expect(google.state.withLock { $0.requested.isEmpty })
  }

  @Test func settingsOffersToListCalendarsAgain() async throws {
    let window = await page()
    let settings = another(window.calendars, showsEvents: false)
    google.state.withLock { $0.failures["grant"] = SessionFailure.offline }
    await settings.refresh()
    #expect(window.notices.isEmpty)
    let notice = try #require(settings.notices.first)
    #expect(!notice.signIn)
    // Another Settings window says so too, without asking again.
    let another = another(window.calendars, showsEvents: false)
    await another.reload()
    #expect(another.notices.count == 1)
    google.state.withLock { $0.failures = [:] }
    await settings.resolve(notice)
    #expect(settings.notices.isEmpty)
    // A window's read lists the calendars as well.
    google.state.withLock { $0.failures["grant"] = SessionFailure.offline }
    await settings.refresh()
    google.state.withLock { $0.failures = [:] }
    // Even where one of its events does not arrive.
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    await window.refresh()
    await settings.reload()
    #expect(settings.notices.isEmpty && window.notices.count == 1)
  }

  @Test func anEarlierListDoesNotSettleALaterFailure() async throws {
    let window = await page(), settings = another(window.calendars, showsEvents: false)
    let release = hold()
    defer { release.finish() }
    // It has listed the calendars and waits for their events.
    let earlier = Task { await window.refresh() }
    try await until { requested == 1 }
    google.state.withLock { $0.failures["grant"] = SessionFailure.offline }
    await settings.refresh()
    #expect(settings.notices.count == 1)
    release.finish()
    await earlier.value
    await settings.reload()
    #expect(settings.notices.count == 1)
  }

  @Test func aLaterFailureToOpenTheCalendarsIsSaid() async throws {
    let page = await page(), settings = another(page.calendars, showsEvents: false)
    await settings.reload()
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    for page in [page, settings] { await page.refresh() }
    #expect(page.events(on: today).count == 1 && settings.sources.count == 1)
    #expect(page.unreadable && settings.unreadable)
    let notice = try #require(page.notices.first)
    google.state.withLock { $0.failures = [:] }
    await page.resolve(notice)
    #expect(page.notices.isEmpty && !page.unreadable)
  }

  @Test func aReadThatCouldNotOpenTheConnectionsIsSaid() async throws {
    let page = await page()
    // Only the read fails: what this device holds can be shown right after it.
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    await page.calendars.refresh(profile: "personal", days: page.reading.days, force: true)
    google.state.withLock { $0.failures = [:] }
    await page.reload()
    #expect(page.events(on: today).count == 1)
    await page.resolve(try #require(page.notices.first))
    #expect(page.notices.isEmpty && !page.unreadable)
  }

  @Test func aFailedReadStaysSaidUntilItsOwnDaysAreRead() async throws {
    let page = await page(), settings = another(page.calendars, showsEvents: false)
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    await page.calendars.refresh(profile: "personal", days: page.reading.days, force: true)
    google.state.withLock { $0.failures = [:] }
    // Settings reads only the lists.
    await settings.refresh()
    await page.reload()
    #expect(page.unreadable && !settings.unreadable)
    await page.refresh()
    #expect(!page.unreadable)
  }

  @Test(arguments: [
    ("Europe/Prague", 3, 29, 7.0), ("Europe/Prague", 10, 25, 9.0), ("Europe/Prague", 11, 6, 8.0),
    // Clocks there change by half an hour.
    ("Australia/Lord_Howe", 10, 4, 7.5), ("Australia/Lord_Howe", 4, 5, 8.5),
  ])
  func aDayOpensAtEightWhenClocksChange(zone: String, month: Int, day: Int, line: Double) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let day = CalendarDate(year: 2026, month: month, day: day)
    #expect(CalendarPage.opening(day, [], in: calendar) == line)
    let start = try #require(day.interval(in: calendar.timeZone)).start
    let early = CalendarEvent(
      id: .init(calendar: .init(connection: "grant", calendar: "mara"), event: "early"),
      title: "early", location: nil,
      time: .timed(start: start + 6.5 * 3_600, end: start + 7 * 3_600))
    #expect(CalendarPage.opening(day, [early], in: calendar) == 6)
  }

  @Test func aCalendarFirstOpenedAnotherDayShowsThatDay() async {
    let page = await page()
    let first = page.day
    clock.withLock { $0 += 86_400 }
    #expect(page.day == today && page.day != first)
    // A day that the person chose stays.
    page.day = first
    clock.withLock { $0 += 86_400 }
    #expect(page.day == first)
  }

  @Test(arguments: [
    ("#33BD59", false), ("#FBE983", false), ("#0A7AFF", true), ("#B050DE", true),
    ("#7986CB", true), ("#FFFFFF", false), ("#000000", true),
  ])
  func theMarkOfAChosenCalendarKeepsItsContrast(color: String, white: Bool) {
    let calendar = PersonalCalendar(
      id: .init(connection: "grant", calendar: "family"), name: "Family", account: "", color: color)
    #expect(calendar.takesWhite == white)
    for colors in [MailColors(scheme: .light), MailColors(scheme: .dark)] {
      let time = colors.eventTime(calendar.tint)
      // The primary color lets the fill through.
      let fill = colors.eventFill(calendar.tint)
      let drawn = time == colors.primary ? fill.mix(with: .white, by: 0.85, in: .device) : time
      #expect(drawn.contrast(with: fill) >= 4.5)
    }
  }

  @Test func aDayOpensAtAnEarlierEventOnceItIsKnown() async {
    let page = await page()
    #expect(page.opening == 8)
    page.day = page.day(70, from: today)
    let start = page.date(page.day)
    func time(_ hour: Double) -> String { (start + hour * 3_600).formatted(.iso8601) }
    google.state.withLock {
      $0.events["mara@example.invalid"] = [
        #"{"id":"run","start":{"dateTime":"\#(time(6.5))"},"end":{"dateTime":"\#(time(7))"}}"#
      ]
    }
    #expect(page.opening == 8)
    await page.refresh()
    #expect(page.opening == 6)
  }

  @Test func aReadIsDueFiveMinutesAfterTheLast() async throws {
    let page = await page(), days = page.reading.days
    clock.withLock { $0 += 200 }
    #expect(page.calendars.remaining(profile: "personal", days: days) == .seconds(100))
    await page.refresh()
    #expect(page.calendars.remaining(profile: "personal", days: days) == .seconds(300))
  }

  @Test func aReadEndsWithTheLastWindowThatWaitsForIt() async throws {
    let first = await page(), second = another(first.calendars)
    let saved = google.state.withLock { $0.revision }
    let windows = [show(first), show(second)]
    let release = hold()
    defer { release.finish() }
    // Refresh and Retry start in tasks of their own. The other window only shows the same days.
    let asked = Task { await first.refresh() }
    try await until { requested == 1 }
    windows[0].cancel()
    try await Task.sleep(for: .milliseconds(50))
    #expect(first.isReading)
    // Another week ends it like a closed window.
    second.day = second.day(70, from: today)
    try await until { !first.isReading }
    windows[1].cancel()
    release.finish()
    await asked.value
    #expect(requested == 1)
    #expect(google.state.withLock { $0.revision } == saved)
  }

  @Test func aCalendarChosenDuringAReadIsReadAtOnce() async throws {
    let page = await page()
    let connection = try #require(page.sources.first).connection
    let window = show(page)
    defer { window.cancel() }
    let release = hold()
    defer { release.finish() }
    let earlier = Task { await page.refresh() }
    try await until { requested == 1 }
    page.select(.init(connection: connection.id, calendar: "family"), true, in: connection)
    try await until { google.state.withLock { $0.requested.contains("family") } }
    release.finish()
    await earlier.value
  }

  @Test func aWindowKeepsItsWeekWhileAnotherReadsManyOthers() async throws {
    let page = await page(), other = another(page.calendars)
    page.open = try #require(page.events(on: today).first).id
    for week in 1...5 {
      clock.withLock { $0 += 1 }
      other.day = other.day(70 * week, from: today)
      await other.refresh()
    }
    await page.reload()
    #expect(!page.isIncomplete && page.opened != nil)
  }

  @Test func aFailureStaysWithItsWeek() async throws {
    let first = await page(), second = another(first.calendars)
    first.day = first.day(70, from: today)
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    await first.refresh()
    google.state.withLock { $0.failures = [:] }
    await second.refresh()
    #expect(first.notices.count == 1 && second.notices.isEmpty)
  }

  /// Refreshes the days a second after the last read, without one account or any connection.
  private func fail(_ missing: String, _ days: DateInterval, on page: CalendarPage) async {
    clock.withLock { $0 += 1 }
    google.state.withLock { $0.failures[missing] = SessionFailure.offline }
    await page.calendars.refresh(profile: "personal", days: days, force: true)
    google.state.withLock { $0.failures = [:] }
    await page.reload()
  }

  @Test(arguments: ["mara@example.invalid", "connections"])
  func aMonthThatWasReadSettlesTheFailureOfItsWeek(missing: String) async throws {
    let page = await page()
    page.layout = .week
    let week = page.reading.days
    await fail(missing, week, on: page)
    #expect(page.notices.count == 1)
    // An account that waits for sign-in is not read, and says so itself.
    google.state.withLock {
      $0.connections.append(
        CalendarConnection(
          id: "other", profile: "personal", address: "work@example.invalid", selected: ["work"],
          needsSignIn: true))
    }
    page.layout = .month
    clock.withLock { $0 += 1 }
    await page.refresh()
    page.layout = .week
    #expect(page.reading.days == week && !page.unreadable)
    #expect(page.notices.map(\.signIn) == [true])
    await fail(missing, week, on: page)
    #expect(page.notices.count == 2)
  }

  @Test(arguments: ["mara@example.invalid", "connections"])
  func aMonthThatWasAskedForEarlierSettlesNothing(missing: String) async throws {
    let page = await page(), other = another(page.calendars)
    (page.layout, other.layout) = (.week, .month)
    clock.withLock { $0 += 1 }
    let release = hold()
    let month = Task { await other.refresh() }
    try await until { requested == 1 }
    await fail(missing, page.reading.days, on: page)
    release.finish()
    await month.value
    await page.reload()
    #expect(page.notices.count == 1)
  }

  @Test(arguments: ["mara@example.invalid", "connections"])
  func aWeekThatFailsAfterItsMonthWasReadIsSaid(missing: String) async throws {
    let page = await page(), other = another(page.calendars), google = google
    (page.layout, other.layout) = (.week, .month)
    // Each waits for its list of calendars, the month first.
    let (listed, month) = AsyncStream<Void>.makeStream()
    google.state.withLock { $0.beforeList = { for await _ in listed {} } }
    let first = Task { await other.refresh() }
    try await until { google.state.withLock { $0.beforeList == nil } }
    clock.withLock { $0 += 1 }
    let (asked, week) = AsyncStream<Void>.makeStream()
    google.state.withLock { $0.beforeList = { for await _ in asked {} } }
    let second = Task { await page.refresh() }
    try await until { google.state.withLock { $0.beforeList == nil } }
    clock.withLock { $0 += 1 }
    month.finish()
    await first.value
    clock.withLock { $0 += 1 }
    // This device's connections fail once the events arrived.
    google.state.withLock {
      $0.beforeEvents = {
        google.state.withLock { $0.failures[missing] = SessionFailure.offline }
      }
    }
    week.finish()
    await second.value
    google.state.withLock { $0.failures = [:] }
    await page.reload()
    #expect(page.notices.count == 1)
  }

  @Test func aMonthThatReachesAnAccountAfterANewerWeekSettlesNothing() async throws {
    let page = await page(), other = another(page.calendars), google = google
    google.state.withLock {
      $0.connections.append(
        CalendarConnection(
          id: "other", profile: "personal", address: "work@example.invalid", selected: ["work"],
          needsSignIn: false))
      $0.lists["other"] = [#"{"id":"work","summary":"Work"}"#]
    }
    (page.layout, other.layout) = (.week, .month)
    // The month waits for the first account.
    let (listed, release) = AsyncStream<Void>.makeStream()
    google.state.withLock { $0.beforeList = { for await _ in listed {} } }
    let month = Task { await other.refresh() }
    try await until { google.state.withLock { $0.beforeList == nil } }
    clock.withLock { $0 += 1 }
    await page.refresh()
    clock.withLock { $0 += 1 }
    google.state.withLock { $0.failures["other"] = SessionFailure.offline }
    release.finish()
    await month.value
    await page.reload()
    await other.reload()
    #expect(page.sources.count == 2 && page.notices.isEmpty && other.notices.count == 1)
  }

  @Test func aMonthThatFailsSettlesOnlyTheWeeksThatItRead() async throws {
    let page = await page(), google = google
    page.layout = .week
    await page.refresh()
    // No part of the month is read.
    await fail("connections", page.reading.days, on: page)
    page.layout = .month
    await fail("mara@example.invalid", page.reading.days, on: page)
    page.layout = .week
    await page.reload()
    #expect(page.events(on: today).count == 1 && page.notices.count == 1)
    // Its second block of 28 days fails. Each block asks once for its one event.
    page.layout = .month
    clock.withLock { $0 += 1 }
    let standup = event("Standup", 9...9.25)
    google.state.withLock {
      $0.events["mara@example.invalid"] = [standup]
      $0.beforeEvents = {
        google.state.withLock {
          $0.beforeEvents = {
            google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
          }
        }
      }
    }
    await page.refresh()
    google.state.withLock { $0.failures = [:] }
    #expect(page.notices.count == 1)
    page.layout = .week
    #expect(page.notices.isEmpty)
    // A week there settles the rest of the month.
    page.day = page.day(21, from: today)
    clock.withLock { $0 += 1 }
    await page.refresh()
    page.layout = .month
    await page.reload()
    #expect(page.notices.isEmpty)
  }

  @Test func aDeclinedEventStaysOut() async {
    let page = await page()
    #expect(page.events(on: today).map(page.title) == ["Standup"])
    #expect(page.notices.isEmpty && !page.isIncomplete)
  }

  @Test func aChoiceShowsAtOnceAndIsUndoneWhenItCannotBeSaved() async throws {
    let page = await page()
    let source = try #require(page.sources.first), calendar = try #require(source.calendars.first)
    google.state.withLock { $0.failures["select"] = SessionFailure.offline }
    page.select(calendar.id, false, in: source.connection)
    #expect(!page.isSelected(calendar.id) && page.events(on: today).isEmpty)
    try await until { page.refusal != nil }
    #expect(page.isSelected(calendar.id) && page.events(on: today).count == 1)
  }

  @Test func aRefusedChoiceLeavesTheNextOneAlone() async throws {
    let page = await page()
    let connection = try #require(page.sources.first).connection
    google.state.withLock { $0.failures["select"] = SessionFailure.offline }
    let family = PersonalCalendar.ID(connection: connection.id, calendar: "family")
    let work = PersonalCalendar.ID(connection: connection.id, calendar: "work")
    page.select(family, true, in: connection)
    page.select(work, true, in: connection)
    let choice = page.calendars.choice
    try await until { page.refusal != nil }
    #expect(!page.isSelected(family) && page.isSelected(work))
    try await until { page.calendars.choice != choice }
    #expect(
      google.state.withLock { $0.connections[0].selected } == ["mara@example.invalid", "work"])
    #expect(!page.isSelected(family) && page.isSelected(work))
  }

  @Test func anExpiredAccountKeepsItsEventsAndOffersSignIn() async throws {
    let page = await page()
    google.state.withLock {
      let known = $0.connections[0]
      $0.connections[0] = CalendarConnection(
        id: known.id, profile: known.profile, address: known.address, selected: known.selected,
        needsSignIn: true)
    }
    await page.refresh()
    let notice = try #require(page.notices.first)
    #expect(notice.signIn && !notice.detail.isEmpty)
    #expect(page.events(on: today).count == 1)
  }

  @Test func aWeekThatCannotBeReadIsNotShownAsFree() async {
    let page = await page()
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    page.day = page.day(70, from: today)
    await page.refresh()
    #expect(page.isIncomplete && page.notices.count == 1)
    #expect(page.emptyDay == page.catalog.text("calendar.notLoaded"))
    page.day = today
    await page.reload()
    #expect(page.emptyDay == page.catalog.text("calendar.noEvents"))
    // Not even this device's own copy of the next week was read yet, and then it cannot be.
    page.day = page.day(140, from: today)
    #expect(page.isLookingUp && page.isIncomplete)
    #expect(page.emptyDay == page.catalog.text("calendar.notLoaded"))
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    await page.reload()
    #expect(!page.isLookingUp && page.isIncomplete)
    #expect(page.emptyDay == page.catalog.text("calendar.notLoaded"))
  }

  @Test func aDayThatWasReadIsFreeInAWeekThatWasReadInPart() async {
    let page = await page()
    // Blocks of 28 days begin on a Thursday, in the middle of a week.
    let length = CalendarLibrary.blockLength
    let block = Date(
      timeIntervalSince1970: (now.timeIntervalSince1970 / length).rounded(.up) * length)
    let boundary = CalendarDate(block, in: .current)
    page.day = page.day(-8, from: boundary)
    await page.refresh()
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    page.day = page.day(-1, from: boundary)
    await page.refresh()
    #expect(!page.isIncomplete && page.notices.count == 1)
    #expect(page.emptyDay == page.catalog.text("calendar.noEvents"))
    #expect(page.freshness(on: [page.day]) != nil)
    let time = page.catalog.clock(now, zone: .current)
    #expect(
      page.notices.first?.detail == page.catalog.text("calendar.showing", values: ["time": time]))
    // A region can start its week on the day that was not read.
    let partly = page.agenda.contains(boundary)
    #expect(
      page.notices(on: page.agenda).first?.detail
        == page.catalog.text(
          partly ? "calendar.showingPartly" : "calendar.showing", values: ["time": time]))
    page.day = page.day(1, from: boundary)
    await page.refresh()
    #expect(page.notices.first?.detail == page.catalog.text("calendar.notLoaded"))
    // Another day of the week was read, and does not lend this one its age.
    #expect(page.freshness(on: [page.day]) == nil)
    #expect(page.isIncomplete && !page.isLookingUp)
    #expect(page.emptyDay == page.catalog.text("calendar.notLoaded"))
  }

  /// Set back by less than has passed, the read still looks a little old.
  @Test(arguments: [-240, -420]) func aClockThatIsSetBackStillRefreshes(by change: Double) async {
    let page = await page()
    let requests = requested
    clock.withLock { $0 += 300 }
    correction.withLock { $0 = change }
    #expect(page.freshness(on: [page.day]) == age(300, on: page))
    let days = page.reading.days
    #expect(page.calendars.remaining(profile: "personal", days: days) == .seconds(1))
    await page.calendars.refresh(profile: "personal", days: days)
    #expect(requested > requests)
    #expect(page.calendars.remaining(profile: "personal", days: days) == .seconds(300))
  }

  @Test func theOldestReadIsTheFirstOneThoughTheClockWasSetBack() async {
    let page = await page()
    google.state.withLock {
      $0.connections[0] = $0.connections[0].selecting(["mara@example.invalid", "family"])
    }
    await page.refresh()
    let read = now
    google.state.withLock { $0.failures["family"] = SessionFailure.offline }
    clock.withLock { $0 += 300 }
    correction.withLock { $0 = -420 }
    await page.refresh()
    #expect(page.freshness(on: [page.day]) == age(300, on: page))
    #expect(
      page.notices.first?.detail
        == page.catalog.text("calendar.showing", values: ["time": clock(read, on: page)]))
    // Nothing was read when the clock shows that time again.
    clock.withLock { $0 += 120 }
    await page.refresh()
    #expect(now == read && page.freshness(on: [page.day]) == age(420, on: page))
  }

  @Test func aReadOfAnEarlierLaunchFromLaterThanNowHasNoAge() async {
    let read = now
    _ = await page()
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    correction.withLock { $0 = -120 }
    let page = another(Calendars(google, now: { self.now }, instant: { self.instant }))
    await page.refresh()
    for _ in 0..<2 {
      #expect(
        page.freshness(on: [page.day])
          == page.catalog.text("calendar.updated", values: ["time": clock(read, on: page)]))
      clock.withLock { $0 += 300 }
    }
    google.state.withLock { $0.failures = [:] }
    await page.refresh()
    #expect(page.freshness(on: [page.day]) == age(0, on: page))
  }

  @Test func aCalendarThatIsUnselectedTakesItsAgeWithIt() async throws {
    let page = await page()
    let family = PersonalCalendar.ID(connection: "grant", calendar: "family")
    page.select(family, true, in: try #require(page.sources.first).connection)
    try await until { google.state.withLock { $0.connections[0].selected.count == 2 } }
    await page.refresh()
    let read = now
    clock.withLock { $0 += 7_200 }
    google.state.withLock { $0.failures["family"] = SessionFailure.offline }
    await page.refresh()
    #expect(page.freshness(on: [today]) == page.catalog.updated(read, now: now))
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    page.select(family, false, in: try #require(page.sources.first).connection)
    await page.reload()
    #expect(
      page.unreadable
        && page.freshness(on: [today]) == page.catalog.updated(now, now: now))
  }

  @Test func aCalendarChosenAgainShowsNothingFromBefore() async throws {
    let page = await page(), settings = another(page.calendars, showsEvents: false)
    await settings.reload()
    let connection = try #require(settings.sources.first).connection
    let calendar = try #require(settings.sources.first?.calendars.first).id
    for selected in [false, true] {
      let choice = page.calendars.choice
      settings.select(calendar, selected, in: connection)
      try await until { page.calendars.choice > choice }
    }
    // The page was not on screen meanwhile, and now this device cannot be read.
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    await page.reload()
    #expect(page.isSelected(calendar) && page.events(on: today).isEmpty && page.isIncomplete)
    google.state.withLock { $0.failures = [:] }
    await page.refresh()
    #expect(page.events(on: today).count == 1 && !page.isIncomplete)
  }

  /// A long event can be the only thing known of a day, and says when it was read.
  @Test(arguments: [false, true])
  func aLongEventBringsItsAgeUnlessItIsDeclined(declined: Bool) async throws {
    let page = await page()
    let length = CalendarLibrary.blockLength
    let block = Date(
      timeIntervalSince1970: (now.timeIntervalSince1970 / length).rounded(.up) * length)
    let boundary = CalendarDate(block, in: .current)
    func date(_ offset: Int) -> String {
      let day = page.day(offset, from: boundary)
      return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
    }
    google.state.withLock {
      $0.events["mara@example.invalid"] = [
        #"{"id":"trip","summary":"trip","start":{"date":"\#(date(-9))"},"#
          + #""end":{"date":"\#(date(9))"},"attendees":[{"self":true,"responseStatus":""#
          + (declined ? "declined" : "accepted") + #""}]}"#
      ]
    }
    page.day = page.day(-8, from: boundary)
    await page.refresh()
    let read = now
    clock.withLock { $0 += 3_600 }
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    page.day = page.day(8, from: boundary)
    await page.refresh()
    #expect(page.isIncomplete && page.events(on: page.day).count == (declined ? 0 : 1))
    let age = page.freshness(on: [page.day])
    #expect(age == (declined ? nil : page.catalog.updated(read, now: now)))
    // The day after its last holds none of it.
    #expect(page.freshness(on: [page.day(9, from: boundary)]) == nil)
  }

  @Test func detailsCloseOnceTheEventIsDeclined() async throws {
    let page = await page()
    page.open = try #require(page.events(on: today).first).id
    await page.refresh()
    #expect(page.opened != nil)
    google.state.withLock {
      $0.events["mara@example.invalid"] = [
        event("Standup", 9...9.25, #","attendees":[{"self":true,"responseStatus":"declined"}]"#)
      ]
    }
    await page.refresh()
    #expect(page.open == nil && page.opened == nil)
  }

  @Test func anEventShowsInAnotherWeekOnlyWithItsAge() async {
    let page = await page()
    google.state.withLock { $0.events["mara@example.invalid"] = [event("Trip", 9...240)] }
    await page.refresh()
    #expect(page.events(on: today).count == 1)
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    page.day = page.day(7, from: today)
    await page.reload()
    #expect(page.unreadable && page.events(on: page.day).isEmpty)
    google.state.withLock { $0.failures = [:] }
    await page.reload()
    #expect(page.events(on: page.day).count == 1)
    #expect(page.freshness(on: [page.day]) != nil)
  }

  @Test func aCalendarThatFailedDoesNotKeepAnotherFromBeingRead() async throws {
    let page = await page()
    let connection = try #require(page.sources.first).connection
    page.select(.init(connection: connection.id, calendar: "family"), true, in: connection)
    try await until { google.state.withLock { $0.connections[0].selected.count == 2 } }
    google.state.withLock { $0.failures["family"] = SessionFailure.offline }
    for week in 0...4 {
      clock.withLock { $0 += 1 }
      page.day = page.day(70 * week, from: today)
      await page.refresh()
    }
    google.state.withLock { $0.requested = [] }
    page.day = today
    let window = show(page)
    defer { window.cancel() }
    try await until { google.state.withLock { $0.requested.contains("mara@example.invalid") } }
  }

  @Test func aCalendarJustChosenIsNotShownAsFree() async throws {
    let page = await page()
    let source = try #require(page.sources.first), calendar = try #require(source.calendars.first)
    google.state.withLock { $0.connections[0] = source.connection.selecting([]) }
    await page.reload()
    #expect(page.content == .unselected)
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    page.select(calendar.id, true, in: try #require(page.sources.first).connection)
    #expect(page.content == .events)
    #expect(page.emptyDay == page.catalog.text("calendar.notLoaded"))
    await page.reload()
    #expect(page.emptyDay == page.catalog.text("calendar.notLoaded"))
  }

  @Test func aDisconnectedAccountLeavesEvenWhenTheDeviceCannotBeRead() async throws {
    let page = await page(), window = another(page.calendars)
    await window.reload()
    window.open = try #require(window.events(on: today).first).id
    #expect(window.opened != nil)
    google.state.withLock { $0.failures["connections"] = SessionFailure.unavailable }
    await page.disconnect(try #require(page.sources.first).connection)
    await window.reload()
    #expect(page.refusal == nil && page.content == .unconnected)
    #expect(window.events(on: today).isEmpty && window.opened == nil && window.sources.isEmpty)
  }

  @Test func aShortEventReachesTowardFreeSpace() {
    func box(_ y: CGFloat, _ height: CGFloat, x: CGFloat = 0) -> CGRect {
      CGRect(x: x, y: y, width: 50, height: height)
    }
    func reach(_ boxes: CGRect...) -> [ClosedRange<CGFloat>] {
      boxes.extended(to: 44, within: 1_000).map { $0.minY...$0.maxY }
    }
    let beside = box(90, 60, x: 60)
    #expect(reach(beside, box(100, 16)) == [90...150, 86...130])
    #expect(reach(beside, box(100, 16), box(117, 60)) == [90...150, 73...117, 117...177])
    #expect(reach(box(1, 16)) == [0...44])
    #expect(reach(box(40, 59), box(100, 16), box(117, 60)) == [40...99, 99...117, 117...177])
    // Two short events share the space between them once, and take the rest from their free sides.
    #expect(reach(box(100, 16), box(123, 16)) == [72...116, 116...160])
    #expect(reach(box(100, 16), box(123, 16), box(140, 60)) == [72...116, 116...140, 140...200])
    #expect(reach(box(40, 60), box(100, 16), box(130, 16)) == [40...100, 100...130, 130...174])
  }

  @Test func overlappingEventsShareTheWidth() {
    let day = today.interval(in: .current)!
    func event(_ id: String, _ from: Double, _ to: Double) -> CalendarEvent {
      CalendarEvent(
        id: .init(calendar: .init(connection: "grant", calendar: "work"), event: id), title: id,
        location: nil, time: .timed(start: day.start + from * 3_600, end: day.start + to * 3_600),
        attendees: [], organized: false, declined: false)
    }
    // A meets B, and C meets only B; D stands alone.
    let blocks = DayBlock.blocks(
      [event("D", 14, 15), event("C", 10.5, 12), event("B", 9.5, 11), event("A", 9, 10)], in: day)
    #expect(blocks.map(\.event.title) == ["A", "B", "C", "D"])
    #expect(blocks.map(\.column) == [0, 1, 0, 0])
    #expect(blocks.map(\.columns) == [2, 2, 2, 1])
  }

  #if os(macOS)
    @Test func theMonthReachesTheWeekBeforeIt() async {
      let page = await page()
      // One of them begins with a week, whichever day the region's weeks begin on.
      for month in 1...12 {
        page.day = CalendarDate(year: 2026, month: month, day: 1)
        #expect(page.month[0][0] < page.day && page.month[5][6].month != month)
      }
    }
  #endif

  // A week that begins on the day a block does, or the day after, misses none or one of its days.
  @Test(.enabled(if: !(4...6).contains(Calendar.current.firstWeekday)))
  func aWeekReadInPartNamesItsMissingDays() async throws {
    let page = await page(catalog: english)
    page.layout = .week
    // The next block of 28 days begins on a Thursday, in the middle of a week.
    let length = CalendarLibrary.blockLength
    let boundary = CalendarDate(
      Date(timeIntervalSince1970: (now.timeIntervalSince1970 / length).rounded(.up) * length),
      in: .current)
    let week = page.days(inWeekOf: page.day(-1, from: boundary))
    let missing = week.filter { $0 >= boundary }
    try #require(!missing.isEmpty && missing.count < 7)
    page.day = page.day(-8, from: boundary)
    await page.refresh()
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    page.day = week[0]
    await page.refresh()
    #expect(page.shownDays == week && page.gaps == [missing])
    #expect(page.summary(of: week[0]) == page.catalog.text("calendar.noEvents"))
    #expect(page.summary(of: boundary) == page.catalog.text("calendar.notLoaded"))
    func name(_ day: CalendarDate?) throws -> String {
      page.format(try #require(day)) { $0.weekday(.wide) }
    }
    let first = try name(missing.first), last = try name(missing.last)
    #expect(
      page.missing(on: missing)
        == "Google · mara@example.invalid hasn’t loaded for \(first) to \(last)."
    )
    #expect(
      page.notices.first?.detail
        == "Showing its events from \(clock(now, on: page)). \(first) to \(last) haven’t loaded yet."
    )
    // What couldn't refresh is not called up to date.
    #expect(page.freshnessLines(on: week) == [nil, "Google showing \(clock(now, on: page))"])
    google.state.withLock { $0.failures = [:] }
    await page.refresh()
    #expect(page.gaps.isEmpty && page.notices.isEmpty)
  }

  @Test(arguments: [
    // Clocks skip 2:00 to 3:00, and then repeat it.
    ("2027-03-27T23:00:00Z", 23.0), ("2027-10-30T22:00:00Z", 25.0),
  ])
  func aWeekKeepsItsHoursWhenClocksChange(midnight: String, hours: Double) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
    let start = try Date(midnight, strategy: .iso8601)
    let date = CalendarDate(start, in: calendar.timeZone)
    let interval = try #require(date.interval(in: calendar.timeZone))
    #expect(interval.duration == hours * 3_600)
    func event(_ id: String, _ from: Double, _ to: Double) -> CalendarEvent {
      // What the clock shows, in seconds after midnight, once it has changed.
      let change = (hours - 24) * 3_600
      return CalendarEvent(
        id: .init(calendar: .init(connection: "grant", calendar: "mara"), event: id), title: id,
        location: nil,
        time: .timed(
          start: start + from * 3_600 + change, end: start + to * 3_600 + change))
    }
    // 9:00 to 10:00, and the last hour of the day.
    let blocks = DayBlock.blocks(
      [event("Standup", 9, 10), event("Late", 23, 24)], in: interval, clock: calendar)
    #expect(blocks.map(\.start) == [9 * 3_600, 23 * 3_600])
    #expect(blocks.map(\.end) == [10 * 3_600, 24 * 3_600])
    // Across the change, the event ends where the clock says.
    let night = CalendarEvent(
      id: .init(calendar: .init(connection: "grant", calendar: "mara"), event: "Night"),
      title: "Night", location: nil, time: .timed(start: start + 3_600, end: start + 4 * 3_600))
    let block = DayBlock.blocks([night], in: interval, clock: calendar).first
    #expect(block?.start == 3_600 && block?.end == (28 - hours) * 3_600)
  }

  @Test func aMonthReadsAllOfItsWeeksAndKeepsTheDay() async {
    let page = await page()
    page.day = CalendarDate(year: 2027, month: 1, day: 31)
    page.layout = .month
    #expect(page.weeks.allSatisfy { $0.contains { $0.month == 1 } })
    #expect(page.shownDays.filter { $0.month == 1 }.count == 31)
    #expect(page.reading.days.start == page.date(page.shownDays[0]))
    #expect(page.reading.days.end == page.date(page.day(1, from: page.shownDays.last!)))
    page.step(1)
    #expect(page.day == CalendarDate(year: 2027, month: 2, day: 28))
    await page.refresh()
    #expect(page.gaps.isEmpty)
    // The week is part of what was read for its month.
    page.layout = .week
    #expect(!page.isLookingUp)
    #expect(page.day == CalendarDate(year: 2027, month: 2, day: 28))
    // The list of a narrow window keeps its own choice.
    page.layout = .month
    let month = page.reading.days
    page.isList = true
    #expect(page.reading.days.duration < month.duration)
    page.isMonthOpen = true
    #expect(page.reading.days == month)
    page.layout = .week
    page.isList = false
    #expect(page.reading.days.duration < month.duration)
  }

  @Test func aMonthShowsTheWeekThatItOpensFrom() async throws {
    let page = await page()
    let week = page.days(inWeekOf: today)
    page.layout = .month
    #expect(page.isLookingUp && page.events(on: [today])[0].map(\.title) == ["Standup"])
    #expect(!page.isIncomplete(on: today))
    let others = page.shownDays.filter { !week.contains($0) }
    #expect(others.allSatisfy(page.isIncomplete(on:)))
  }

  @Test func aMonthNamesEachAccountOnlyForTheDaysItMisses() async throws {
    let page = await page(catalog: english)
    google.state.withLock {
      $0.connections.append(
        CalendarConnection(
          id: "other", profile: "personal", address: "work@example.invalid", selected: ["work"],
          needsSignIn: false))
      $0.lists["other"] = [#"{"id":"work","summary":"Work"}"#]
      $0.failures["work"] = SessionFailure.offline
    }
    // A block of 28 days begins on May 2, whichever day the region's weeks begin on, and the first account has only that one.
    page.day = CalendarDate(year: 2030, month: 5, day: 15)
    await page.refresh()
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    page.layout = .month
    await page.refresh()
    #expect(page.gaps.count == 3 && page.gaps.flatMap(\.self) == page.shownDays)
    let read = try #require(page.gaps.first { $0.contains(page.day) })
    let ends = [read.first!, read.last!].map { page.format($0) { $0.month(.wide).day() } }
    let expected = "work@example.invalid hasn’t loaded for \(ends[0]) to \(ends[1])."
    #expect(page.missing(on: read)?.contains(expected) == true)
  }

  @Test func aDaySaysThatAnotherAccountsEventsAreMissing() async {
    let page = await page(catalog: english)
    #expect(page.summary(of: today, with: page.events(on: today)) == "Standup")
    google.state.withLock {
      $0.connections.append(
        CalendarConnection(
          id: "other", profile: "personal", address: "work@example.invalid", selected: ["work"],
          needsSignIn: false))
      $0.failures["work"] = SessionFailure.offline
    }
    await page.refresh()
    #expect(
      page.summary(of: today, with: page.events(on: today))
        == "Some events haven’t loaded yet. Shown: Standup")
  }

  @Test func aMonthNamesBothEndsThatStillLoad() async throws {
    let page = await page(catalog: english)
    page.isList = true
    page.day = CalendarDate(year: 2030, month: 5, day: 15)
    await page.refresh()
    page.isMonthOpen = true
    await page.reload()
    let release = hold()
    let read = Task { await page.refresh() }
    try await until { page.isReading && requested >= 1 }
    #expect(page.gaps.count == 2)
    let names = page.gaps.map { run in
      let ends = [run.first!, run.last!].map { page.format($0) { $0.month(.wide).day() } }
      return run.count == 1 ? ends[0] : "\(ends[0]) to \(ends[1])"
    }.joined(separator: " and ")
    // No other account is there to be shown.
    #expect(
      page.loading(on: page.shownDays) == "mara@example.invalid is still loading for \(names).")
    google.state.withLock { $0.failures["mara@example.invalid"] = SessionFailure.offline }
    release.finish()
    await read.value
    // A failed read names them too.
    #expect(page.loading(on: page.shownDays) == nil && page.gaps.count == 2)
    #expect(
      page.notices(on: page.shownDays).first?.detail
        == "Showing its events from \(clock(now, on: page)). \(names) haven’t loaded yet.")
    google.state.withLock { $0.failures = [:] }
    await page.refresh()
    #expect(page.gaps.isEmpty && page.notices.isEmpty)
  }

  @Test func aMonthCountsTheEventsThatItHasNoLineFor() {
    let days = (1...7).map { CalendarDate(year: 2026, month: 11, day: $0 + 1) }
    let calendar = PersonalCalendar.ID(connection: "grant", calendar: "mara")
    func event(_ id: String, _ time: CalendarEvent.Time) -> CalendarEvent {
      CalendarEvent(
        id: .init(calendar: calendar, event: id), title: id, location: nil, time: time)
    }
    let trip = event("trip", .allDay(start: days[1], end: days[4]))
    let party = event("party", .allDay(start: days[2], end: days[3]))
    let timed = (0..<4).map {
      event("\($0)", .timed(start: Date(timeIntervalSince1970: Double($0)), end: .distantFuture))
    }
    func week(_ rows: Int, _ events: [Int: [CalendarEvent]]) -> MonthWeek {
      MonthWeek(days, events: days.indices.map { events[$0] ?? [] }, rows: rows)
    }
    func lines(_ week: MonthWeek, _ day: Int) -> [String] {
      week.lines.filter { $0.days.contains(day) }.sorted { $0.row < $1.row }.map(\.id.event.event)
    }
    let full = week(3, [1: [trip] + timed[..<2], 2: [trip, party] + timed[..<1], 3: [trip]])
    #expect(full.more == Array(repeating: 0, count: 7))
    #expect(lines(full, 1) == ["trip", "0", "1"])
    #expect(lines(full, 2) == ["trip", "party", "0"])
    #expect(full.used == [0, 3, 3, 1, 0, 0, 0])
    // A line that ended all-day events leave free is taken before those below it.
    let fair = event("fair", .allDay(start: days[0], end: days[2]))
    let between = week(3, [0: [fair], 1: [fair, trip], 2: [trip] + timed[..<2], 3: [trip]])
    #expect(lines(between, 2) == ["0", "trip", "1"])
    // One more needs the last line to say how many have none.
    let over = week(3, [0: timed, 1: [trip], 2: [trip], 3: [trip]])
    #expect(lines(over, 0) == ["0", "1"])
    #expect(over.more[0] == 2)
    // An event over days is drawn on all of them or counted on each.
    let hidden = week(2, [1: [trip], 2: [trip, party] + timed[..<1], 3: [trip]])
    #expect(lines(hidden, 2) == ["trip"])
    #expect(hidden.more == [0, 0, 2, 0, 0, 0, 0])
    let counted = week(1, [1: [trip], 2: [trip, party], 3: [trip]])
    #expect(counted.lines.isEmpty)
    #expect(counted.more == [0, 1, 2, 1, 0, 0, 0])
  }

  @Test func eventsInTheHourThatClocksRepeatShareTheWidth() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
    let day = try #require(
      CalendarDate(year: 2027, month: 10, day: 31).interval(in: calendar.timeZone))
    func event(_ id: String, _ from: Double, _ to: Double) -> CalendarEvent {
      CalendarEvent(
        id: .init(calendar: .init(connection: "grant", calendar: "mara"), event: id), title: id,
        location: nil,
        time: .timed(start: day.start + from * 3_600, end: day.start + to * 3_600))
    }
    // From the first 2:45 to the second 2:15, a call at the second 2:05, and breakfast at 3:00.
    let blocks = DayBlock.blocks(
      [event("Deploy", 2.75, 3.25), event("Call", 3 + 1 / 12, 3.5), event("Breakfast", 4, 5)],
      in: day, clock: calendar)
    #expect(blocks.map(\.event.title) == ["Deploy", "Call", "Breakfast"])
    #expect(blocks.map(\.start) == [7_200, 7_500, 10_800])
    #expect(blocks.map(\.end) == [10_800, 9_000, 14_400])
    #expect(blocks.map(\.columns) == [2, 2, 1])
    // Their times tell the passes apart.
    let catalog = english
    let times = [1.75, 2, 2.75, 3, 3.75, 4].map { day.start + $0 * 3_600 }
    let distinct = times.map { catalog.distinctClock($0, zone: calendar.timeZone) }
    let plain = times.map { catalog.clock($0, zone: calendar.timeZone) }
    #expect(plain[1...2] == plain[3...4] && Set(distinct).count == 6)
    #expect(zip(distinct, plain).map(==) == [true, false, false, false, false, true])
    #expect(catalog.zoneTitle(calendar.timeZone, at: times[0]).contains(" · "))
    #expect(!catalog.zoneTitle(.gmt, at: times[0]).contains(" · "))
    // One that ends as the clocks go back takes up the first pass, which a call at 2:30 is in.
    let first = DayBlock.blocks(
      [event("Deploy", 1.5, 3), event("Call", 2.5, 2.75)], in: day, clock: calendar)
    #expect(first.map(\.start) == [5_400, 9_000] && first.map(\.end) == [10_800, 9_900])
    #expect(first.map(\.columns) == [2, 2])
  }

  @Test func aViewThatShowsTodayLearnsOfANewDay() async {
    let page = await page(), before = today, told = Mutex(false)
    let shown = withObservationTracking {
      page.today
    } onChange: {
      told.withLock { $0 = true }
    }
    clock.withLock { $0 += 86_400 }
    page.beginDay()
    #expect(shown == before && told.withLock(\.self) && page.today == page.day(1, from: before))
  }

  @Test func aMissingAccountIsNamedBelowTheEventsOfOthers() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let days = (9...15).map { CalendarDate(year: 2026, month: 11, day: $0) }
    func event(_ id: String, _ day: Int, _ from: Double, _ to: Double) -> CalendarEvent {
      let midnight = days[day].interval(in: .gmt)!.start
      return CalendarEvent(
        id: .init(calendar: .init(connection: "grant", calendar: "mara"), event: id), title: id,
        location: nil,
        time: .timed(start: midnight + from * 3_600, end: midnight + to * 3_600))
    }
    let events = [
      0: [event("Workshop", 0, 8, 12)], 1: [event("Lunch", 1, 12.5, 13)],
      3: [event("Trip", 3, 8, 24)], 5: [event("Meeting", 5, 8.5, 8.75)],
      6: [event("Call", 6, 8, 10)],
    ]
    let week = CalendarWeek(days, calendar: calendar) { day in
      days.firstIndex(of: day).flatMap { events[$0] } ?? []
    }
    func free(_ run: ClosedRange<Int>, besideTitles: Bool = false, for hours: Double = 1)
      -> Double?
    {
      week.free(
        on: Array(days[run]), from: 8.25 * 3_600, for: hours * 3_600, besideTitles: besideTitles
      ).map { $0 / 3_600 }
    }
    #expect(free(0...0) == 12 && free(0...1) == 13 && free(1...2) == 8.25)
    #expect(free(3...3) == nil && free(3...5) == nil)
    // Over the trip, below its title and the whole short meeting.
    #expect(free(3...5, besideTitles: true) == 8.75)
    // And over no end of an event, where a selected one has its outline.
    #expect(free(3...6, besideTitles: true) == 8.75)
    #expect(free(3...6, besideTitles: true, for: 2) == 10)
  }

  @Test func aLoadingAccountIsNamedBeforeOneThatFailed() async throws {
    let page = await page(catalog: english)
    google.state.withLock {
      $0.connections = [
        CalendarConnection(
          id: "grant", profile: "personal", address: "mara@example.invalid",
          selected: ["mara@example.invalid"], needsSignIn: true),
        CalendarConnection(
          id: "other", profile: "personal", address: "work@example.invalid", selected: ["work"],
          needsSignIn: false),
      ]
      $0.lists["other"] = [#"{"id":"work","summary":"Work"}"#]
    }
    page.layout = .week
    page.day = page.day(70, from: today)
    let window = show(page), release = hold()
    defer {
      release.finish()
      window.cancel()
    }
    let read = Task { await page.refresh() }
    try await until { requested >= 1 && page.sources.count == 2 && page.isReading }
    #expect(requested == 1)
    let loading = try #require(page.missing(on: page.shownDays))
    #expect(loading.hasPrefix("Google · work@example.invalid is still loading for "))
    release.finish()
    await read.value
    try await until { !page.isReading }
    let missing = try #require(page.missing(on: page.shownDays))
    #expect(missing.hasPrefix("Google · mara@example.invalid hasn’t loaded for "))
  }

  @Test func arrowsReachEveryEventOfTheWeek() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let days = (9...15).map { CalendarDate(year: 2026, month: 11, day: $0) }
    func id(_ name: String) -> CalendarEvent.ID {
      .init(calendar: .init(connection: "grant", calendar: "mara"), event: name)
    }
    func timed(_ name: String, _ day: Int, _ from: Double, _ to: Double) -> CalendarEvent {
      let midnight = days[day].interval(in: .gmt)!.start
      return CalendarEvent(
        id: id(name), title: name, location: nil,
        time: .timed(start: midnight + from * 3_600, end: midnight + to * 3_600))
    }
    func allDay(_ name: String, _ first: Int, _ end: Int) -> CalendarEvent {
      CalendarEvent(
        id: id(name), title: name, location: nil,
        time: .allDay(
          start: CalendarDate(year: 2026, month: 11, day: first),
          end: CalendarDate(year: 2026, month: 11, day: end)))
    }
    let events = [
      timed("Review", 0, 10, 11.5), timed("Dentist", 0, 10.5, 11), timed("Night", 1, 23, 26),
      timed("Dinner", 4, 18, 19), allDay("Trip", 7, 11), allDay("Birthday", 10, 11),
      allDay("Brno", 14, 16),
    ]
    let week = CalendarWeek(days, calendar: calendar) { events.events(on: $0, in: .gmt) }
    // The trip began last week, and the birthday takes the lane below it.
    #expect(week.bars.map(\.id.event) == ["Trip", "Birthday", "Brno"])
    #expect(week.bars.map(\.days) == [0...1, 1...1, 5...6] && week.bars.map(\.lane) == [0, 1, 0])
    #expect(week.blocks[0].map(\.columns) == [2, 2])
    #expect(week.opening(in: calendar) == 8)

    func slot(_ name: String, _ day: Int) -> CalendarWeek.Slot {
      .init(event: id(name), day: days[day], isAllDay: week.bars.contains { $0.id == id(name) })
    }
    #expect(week.neighbor(of: slot("Trip", 0), .down) == slot("Review", 0))
    #expect(week.neighbor(of: slot("Review", 0), .down) == slot("Dentist", 0))
    #expect(week.neighbor(of: slot("Dentist", 0), .down) == nil)
    #expect(week.neighbor(of: slot("Trip", 0), .right) == slot("Birthday", 1))
    #expect(week.neighbor(of: slot("Dentist", 0), .right) == slot("Birthday", 1))
    // Past midnight, the event also stands on the next day.
    #expect(week.neighbor(of: slot("Night", 1), .right) == slot("Night", 2))
    // Days without events are passed over.
    #expect(week.neighbor(of: slot("Night", 2), .right) == slot("Dinner", 4))
    #expect(week.neighbor(of: slot("Dinner", 4), .right) == slot("Brno", 5))
    #expect(week.neighbor(of: slot("Brno", 5), .right) == nil)

    // A refresh can move an event to another day, make it last all day, or take it away.
    #expect(week.current(slot("Night", 2)) == slot("Night", 2))
    #expect(week.current(slot("Dinner", 3)) == slot("Dinner", 4))
    #expect(week.current(.init(event: id("Birthday"), day: days[1])) == slot("Birthday", 1))
    #expect(week.current(slot("Lunch", 1)) == nil)
    #expect(week.neighbor(of: slot("Dinner", 4), .left) == slot("Night", 2))
  }
}
