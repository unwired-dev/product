import Foundation
import MailDomain
import Synchronization
import Testing

@testable import MailPresentation

@Suite @MainActor struct CalendarPageTests {
  private let google = SyntheticCalendars()
  private let now = Date(timeIntervalSince1970: 1_793_800_000)
  private var today: CalendarDate { CalendarDate(now, in: .current) }

  private func event(_ id: String, _ hours: ClosedRange<Double>, _ more: String = "") -> String {
    let start = today.interval(in: .current)!.start
    func time(_ hour: Double) -> String { (start + hour * 3_600).formatted(.iso8601) }
    return #"{"id":"\#(id)","summary":"\#(id)"\#(more),"#
      + #""start":{"dateTime":"\#(time(hours.lowerBound))"},"#
      + #""end":{"dateTime":"\#(time(hours.upperBound))"}}"#
  }

  private func page(needsSignIn: Bool = false) async -> CalendarPage {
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
    let now = now
    let page = CalendarPage(
      Calendars(google, now: { now }), profile: "personal", name: { "Personal" },
      suggesting: nil, catalog: InterfaceCatalog(), present: { try await $0() }, now: { now })
    await page.refresh()
    return page
  }

  /// Holds the next answer with events until `release` finishes.
  private func hold() -> (reached: AsyncStream<Void>, release: AsyncStream<Void>.Continuation) {
    let (reached, reach) = AsyncStream<Void>.makeStream()
    let (released, release) = AsyncStream<Void>.makeStream()
    google.state.withLock {
      $0.requested = []
      $0.beforeEvents = {
        reach.finish()
        for await _ in released {}
      }
    }
    return (reached, release)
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

  @Test func settingsReadsNoEvents() async {
    _ = await page()
    google.state.withLock { $0.requested = [] }
    let settings = CalendarPage(
      Calendars(google), profile: "personal", name: { "Personal" }, suggesting: nil,
      catalog: InterfaceCatalog(), showsEvents: false, present: { try await $0() })
    await settings.refresh()
    #expect(settings.sources.first?.calendars?.count == 1)
    #expect(google.state.withLock { $0.requested.isEmpty })
  }

  @Test func aReadEndsWithTheLastWindowThatWaitsForIt() async throws {
    let page = await page()
    google.state.withLock {
      let known = $0.connections[0]
      $0.connections[0] = CalendarConnection(
        id: known.id, profile: known.profile, address: known.address,
        selected: ["a", "b"], needsSignIn: false)
    }
    let saved = google.state.withLock { $0.revision }
    let (reached, release) = hold()
    let windows = (0..<2).map { _ in Task { await page.refresh() } }
    for await _ in reached {}
    windows[0].cancel()
    for _ in 0..<20 { await Task.yield() }
    #expect(page.calendars.isReading("personal"))
    windows[1].cancel()
    while page.calendars.isReading("personal") { await Task.yield() }
    release.finish()
    for window in windows { await window.value }
    #expect(google.state.withLock { $0.requested.count } == 1)
    #expect(google.state.withLock { $0.revision } == saved)
  }

  @Test func aCalendarChosenDuringAReadIsReadAtOnce() async throws {
    let page = await page()
    let connection = try #require(page.sources.first).connection
    let (reached, release) = hold()
    let earlier = Task { await page.refresh() }
    for await _ in reached {}
    let choice = page.calendars.choice
    page.select(.init(connection: connection.id, calendar: "family"), true, in: connection)
    while page.calendars.choice == choice { await Task.yield() }
    await page.calendars.refresh(profile: "personal", days: page.reading.week)
    #expect(google.state.withLock { $0.requested.contains("family") })
    release.finish()
    await earlier.value
  }

  @Test func aDeclinedEventStaysOut() async {
    let page = await page()
    #expect(page.events(on: today).map(page.title) == ["Standup"])
    #expect(page.notices.isEmpty && !page.isIncomplete)
  }

  @Test func aChoiceShowsAtOnceAndIsUndoneWhenItCannotBeSaved() async throws {
    let page = await page()
    let source = try #require(page.sources.first), calendar = try #require(source.calendars?.first)
    google.state.withLock { $0.failures["select"] = SessionFailure.offline }
    page.select(calendar.id, false, in: source.connection)
    #expect(!page.isSelected(calendar.id) && page.events(on: today).isEmpty)
    while page.refusal == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(page.isSelected(calendar.id) && page.events(on: today).count == 1)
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
}
