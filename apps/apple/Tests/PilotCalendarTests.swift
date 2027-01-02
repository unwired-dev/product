import XCTest

/// #1703: a personal day beside mail. The fixture answers like Google and contacts no server.
final class PilotCalendarTests: XCTestCase {
  /// When the app was launched.
  private var launched = Date.now

  @MainActor func testCalendarOpensBesideMailAndLeavesItAsItWas() throws {
    let app = launch("connected")
    defer { app.terminate() }
    openCalendar(app)
    let review = event(app)
    XCTAssertTrue(review.waitForExistence(timeout: 10))
    capture("calendar")
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.buttons["Show Calendars"].firstMatch.tap()
      XCTAssertTrue(app.staticTexts["Google · mara.novak@gmail.com"].waitForExistence(timeout: 5))
      capture("calendars")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
    } else {
      app.buttons["Calendars"].firstMatch.tap()
      XCTAssertTrue(app.staticTexts["Google · mara.novak@gmail.com"].waitForExistence(timeout: 5))
      capture("calendars")
      app.buttons["Close"].firstMatch.tap()
    }
    XCTAssertTrue(review.waitForExistence(timeout: 5))
    review.tap()
    XCTAssertTrue(app.staticTexts["Lena Fischer (organizer)"].waitForExistence(timeout: 5))
    capture("event")
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
    } else {
      app.buttons["Close"].firstMatch.tap()
      app.navigationBars.buttons.firstMatch.tap()
    }
    let inbox = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All Inboxes'"))
      .firstMatch
    XCTAssertTrue(inbox.waitForExistence(timeout: 10))
    inbox.tap()
    XCTAssertTrue(app.buttons["New Message"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertFalse(review.exists)
  }

  /// #1746: iPad's week, and the day that stays selected in it, in a day and in portrait.
  @MainActor func testTheIPadWeekKeepsTheSelectedDay() throws {
    guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
    let app = launch("connected")
    defer { app.terminate() }
    openCalendar(app)
    let week = app.buttons["Week"].firstMatch, day = app.buttons["Day"].firstMatch
    XCTAssertTrue(date(0, in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(week.isSelected)
    capture("week")
    swipe(app, toward: -1)
    XCTAssertTrue(date(7, in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(date(0, in: app).waitForNonExistence(timeout: 5))
    day.tap()
    XCTAssertTrue(date(6, in: app).waitForNonExistence(timeout: 5))
    XCTAssertTrue(date(7, in: app).exists && day.isSelected)
    capture("day")
    let attendee = app.staticTexts["Lena Fischer (organizer)"]
    event(app).tap()
    XCTAssertTrue(attendee.waitForExistence(timeout: 5))
    capture("day-event")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.12)).tap()
    XCTAssertTrue(attendee.waitForNonExistence(timeout: 5))
    swipe(app, toward: -1)
    XCTAssertTrue(date(8, in: app).waitForExistence(timeout: 5))
    swipe(app, toward: 1)
    XCTAssertTrue(date(7, in: app).waitForExistence(timeout: 5))
    week.tap()
    XCTAssertTrue(date(7, in: app).waitForExistence(timeout: 5))
    XCUIDevice.shared.orientation = .portrait
    XCTAssertTrue(date(7, in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(week.isSelected)
    // The week narrows with its pane.
    XCTAssertTrue(app.buttons["Show Calendars"].firstMatch.isHittable)
    XCTAssertTrue(app.buttons["Today"].firstMatch.isHittable)
    capture("week-portrait")
    assertSelected(7, in: app)
    XCUIDevice.shared.orientation = .landscapeLeft
    app.buttons["Today"].firstMatch.tap()
    XCTAssertTrue(date(0, in: app).waitForExistence(timeout: 5))
    assertSelected(0, in: app)
    let friday = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH 'Q4 roadmap review, Friday'")
    ).firstMatch
    XCTAssertTrue(friday.waitForExistence(timeout: 5))
    friday.tap()
    XCTAssertTrue(attendee.waitForExistence(timeout: 5))
    capture("week-event")
  }

  /// #1746: iPad's month, whose days list their events, and the day that stays selected.
  @MainActor func testTheIPadMonthListsADaysEvents() throws {
    guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
    let app = launch("connected")
    defer { app.terminate() }
    openCalendar(app)
    let month = app.buttons["Month"].firstMatch
    XCTAssertTrue(month.waitForExistence(timeout: 10))
    month.tap()
    let today = dayButton(launched, in: app)
    XCTAssertTrue(today.waitForExistence(timeout: 10))
    XCTAssertTrue(today.isSelected && month.isSelected)
    // The day is there before its events are read.
    expectation(
      for: NSPredicate(format: "value CONTAINS 'Q4 roadmap review'"), evaluatedWith: today)
    waitForExpectations(timeout: 10)
    capture("month")
    today.tap()
    let review = event(app), attendee = app.staticTexts["Lena Fischer (organizer)"]
    XCTAssertTrue(review.waitForExistence(timeout: 5))
    capture("month-day")
    review.tap()
    XCTAssertTrue(attendee.waitForExistence(timeout: 5))
    capture("month-event")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.08)).tap()
    XCTAssertTrue(attendee.waitForNonExistence(timeout: 5))
    swipe(app, toward: -1)
    let following = self.month(1, after: launched), next = dayButton(following, in: app)
    XCTAssertTrue(next.waitForExistence(timeout: 5))
    XCTAssertTrue(next.isSelected)
    swipe(app, toward: 1)
    let back = self.month(-1, after: following)
    XCTAssertTrue(
      dayButton(back, in: app).wait(for: \.isSelected, toEqual: true, timeout: 5))
    // A day of the month before or after brings its month, with the day's events.
    var neighbor = self.neighbor(of: back)
    if neighbor == nil {
      swipe(app, toward: -1)
      neighbor = self.neighbor(of: following)
    }
    let other = try XCTUnwrap(neighbor)
    dayButton(other, in: app).tap()
    XCTAssertTrue(review.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts[monthName(other)].exists)
    capture("month-neighbor")
    app.buttons["Show Day"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Day"].firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertTrue(heading(other, in: app).waitForExistence(timeout: 5))
    month.tap()
    XCUIDevice.shared.orientation = .portrait
    XCTAssertTrue(dayButton(other, in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(dayButton(other, in: app).isSelected)
    XCTAssertTrue(app.buttons["Today"].firstMatch.isHittable)
    capture("month-portrait")
  }

  /// #1746: iPhone's month, opened from its name, and a day chosen in it.
  @MainActor func testTheIPhoneMonthOpensInPlace() throws {
    guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone only") }
    let app = launch("connected")
    defer { app.terminate() }
    openCalendar(app)
    let now = app.buttons[monthName(launched)].firstMatch
    XCTAssertTrue(event(app).waitForExistence(timeout: 10))
    capture("week")
    XCTAssertEqual(now.value as? String, "Collapsed")
    now.tap()
    let today = dayButton(launched, in: app)
    XCTAssertTrue(today.waitForExistence(timeout: 5))
    XCTAssertEqual(now.value as? String, "Expanded")
    XCTAssertTrue(today.isSelected)
    XCTAssertFalse(app.buttons["Today"].exists)
    capture("month")
    drag(today, by: -250)
    let following = month(1, after: launched), next = dayButton(following, in: app)
    XCTAssertTrue(next.waitForExistence(timeout: 5))
    XCTAssertTrue(next.isSelected)
    // A swipe to the right shows the month before, and does not leave the calendar.
    drag(next, by: 250)
    let back = month(-1, after: following), before = dayButton(back, in: app)
    XCTAssertTrue(before.wait(for: \.isSelected, toEqual: true, timeout: 5))
    var neighbor = self.neighbor(of: back)
    if neighbor == nil {
      drag(before, by: -250)
      neighbor = self.neighbor(of: following)
    }
    let other = try XCTUnwrap(neighbor)
    dayButton(other, in: app).tap()
    XCTAssertTrue(app.buttons[monthName(other)].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(dayButton(other, in: app).isSelected)
    capture("month-neighbor")
    // The week below the name keeps the day.
    let name = app.buttons[monthName(other)].firstMatch
    name.tap()
    expectation(for: NSPredicate(format: "value == 'Collapsed'"), evaluatedWith: name)
    waitForExpectations(timeout: 5)
    XCTAssertTrue(dayButton(other, in: app).isSelected)
    // The month opens in view, also from the end of the list.
    app.swipeUp(velocity: .fast)
    name.tap()
    XCTAssertTrue(
      dayButton(other, in: app).wait(for: \.isHittable, toEqual: true, timeout: 5))
    capture("month-from-the-end")
    name.tap()
    app.buttons["Today"].firstMatch.tap()
    XCTAssertTrue(now.waitForExistence(timeout: 5))
    XCTAssertTrue(today.wait(for: \.isSelected, toEqual: true, timeout: 5))
  }

  /// #1746: a month that cannot be read is not shown as free.
  @MainActor func testAMonthThatCannotBeReadSaysSo() throws {
    let app = launch("offline")
    defer { app.terminate() }
    openCalendar(app)
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let month = pad ? app.buttons["Month"].firstMatch : app.buttons[monthName(launched)].firstMatch
    XCTAssertTrue(month.waitForExistence(timeout: 10))
    XCTAssertTrue(event(app).waitForExistence(timeout: 10))
    month.tap()
    XCTAssertTrue(dayButton(launched, in: app).waitForExistence(timeout: 5))
    var shown = launched
    for _ in 0...1 {
      if pad { swipe(app, toward: -1) } else { drag(dayButton(shown, in: app), by: -250) }
      shown = self.month(1, after: shown)
      XCTAssertTrue(dayButton(shown, in: app).wait(for: \.isSelected, toEqual: true, timeout: 5))
    }
    XCTAssertTrue(app.buttons["Try Again"].firstMatch.waitForExistence(timeout: 10))
    capture("month-not-loaded")
    XCTAssertEqual(
      dayButton(shown, in: app).value as? String, "Its events haven’t loaded yet.")
    if pad {
      let named = NSPredicate(format: "label BEGINSWITH 'mara.novak@gmail.com hasn’t loaded for'")
      XCTAssertTrue(app.staticTexts.matching(named).firstMatch.exists)
    }
  }

  /// A large iPhone in landscape is as wide as an iPad, and its week has no approved design.
  @MainActor func testIPhoneOffersNoWeekInLandscape() throws {
    guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone only") }
    let app = launch("connected")
    defer {
      XCUIDevice.shared.orientation = .portrait
      app.terminate()
    }
    openCalendar(app)
    XCTAssertTrue(event(app).waitForExistence(timeout: 10))
    let month = app.buttons[monthName(launched)].firstMatch
    month.tap()
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(event(app).waitForExistence(timeout: 5))
    capture("landscape")
    XCTAssertFalse(app.buttons["Week"].exists || app.buttons["Month"].exists)
    XCUIDevice.shared.orientation = .portrait
    XCTAssertTrue(month.waitForExistence(timeout: 5))
    XCTAssertEqual(month.value as? String, "Expanded")
  }

  @MainActor func testTheCalendarKeepsThePaletteAndNewMessage() throws {
    let app = launch("connected")
    defer { app.terminate() }
    openCalendar(app)
    XCTAssertTrue(event(app).waitForExistence(timeout: 10))
    // iPhone's bar, or iPad's month beside its buttons.
    let title =
      UIDevice.current.userInterfaceIdiom == .pad
      ? app.staticTexts.matching(NSPredicate(format: "label MATCHES '[A-Z][a-z]+ 20[0-9][0-9]'"))
        .firstMatch : app.navigationBars.staticTexts["Calendar"].firstMatch
    let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)),
      withVelocity: .slow, thenHoldForDuration: 0.2)
    let query = app.textFields["Type a command"].firstMatch
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    app.buttons[UIDevice.current.userInterfaceIdiom == .pad ? "Close" : "Cancel"].firstMatch.tap()
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    app.typeKey("n", modifierFlags: .command)
    XCTAssertTrue(app.textFields["To"].firstMatch.waitForExistence(timeout: 10))
  }

  @MainActor func testConnectingExplainsTheSeparatePermission() throws {
    let app = launch("unconnected")
    defer { app.terminate() }
    openCalendar(app)
    let connect = app.buttons["Connect Calendar"].firstMatch
    XCTAssertTrue(connect.waitForExistence(timeout: 10))
    capture("unconnected")
    connect.tap()
    let proceed = app.buttons["Continue with Google"].firstMatch
    XCTAssertTrue(proceed.waitForExistence(timeout: 5))
    capture("consent")
    proceed.tap()
    XCTAssertTrue(proceed.waitForNonExistence(timeout: 5))
    XCTAssertTrue(connect.waitForNonExistence(timeout: 10))
  }

  @MainActor func testAnExpiredAccountKeepsItsEventsUntilSignIn() throws {
    let app = launch("expired")
    defer { app.terminate() }
    openCalendar(app)
    XCTAssertTrue(event(app).waitForExistence(timeout: 10))
    // The fixture refuses the second read, as Google does for an expired grant.
    if UIDevice.current.userInterfaceIdiom == .pad {
      swipe(app, toward: -1)
    } else {
      event(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
        forDuration: 0.05,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
    }
    let signIn = app.buttons["Sign In"].firstMatch
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    if UIDevice.current.userInterfaceIdiom == .pad { swipe(app, toward: 1) }
    XCTAssertTrue(event(app).waitForExistence(timeout: 5))
    capture("expired")
    signIn.tap()
    XCTAssertTrue(signIn.waitForNonExistence(timeout: 10))
  }

  @MainActor func testANewEventShowsInItsDay() throws {
    let app = launch("connected")
    defer { app.terminate() }
    openCalendar(app)
    let title = openNewEvent(app)
    title.typeText("Trip to Brno")
    app.typeKey("\n", modifierFlags: [])
    capture("new-event")
    app.switches["All-day"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .tap()
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'in every time zone'"))
        .firstMatch.waitForExistence(timeout: 5))
    capture("new-event-all-day")
    app.buttons["Add"].firstMatch.tap()
    XCTAssertTrue(title.waitForNonExistence(timeout: 10))
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trip to Brno'")).firstMatch
        .waitForExistence(timeout: 10))
    capture("new-event-added")
  }

  @MainActor func testAFailedEventStaysAndCanBeAddedAgain() throws {
    for (calendars, next) in [
      ("unsaved", "Add"), ("unconfirmed", "Try Again"), ("revoked", "Sign In"),
    ] {
      let app = launch(calendars)
      defer { app.terminate() }
      openCalendar(app)
      let title = openNewEvent(app)
      title.typeText("Dinner with Petra")
      app.typeKey("\n", modifierFlags: [])
      app.buttons["Add"].firstMatch.tap()
      let message = app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH 'The event wasn’t' OR label BEGINSWITH 'Google '")
      ).firstMatch
      XCTAssertTrue(message.waitForExistence(timeout: 10), calendars)
      XCTAssertEqual(title.value as? String, "Dinner with Petra", calendars)
      XCTAssertEqual(title.isEnabled, calendars != "unconfirmed", calendars)
      XCTAssertEqual(app.buttons["Close"].firstMatch.exists, calendars == "unconfirmed", calendars)
      capture("new-event-" + calendars)
      app.buttons[next].firstMatch.tap()
      if calendars == "revoked" {
        XCTAssertTrue(message.waitForNonExistence(timeout: 10))
        app.buttons["Add"].firstMatch.tap()
      }
      XCTAssertTrue(title.waitForNonExistence(timeout: 10), calendars)
      let events = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dinner with Petra'"))
      XCTAssertTrue(events.firstMatch.waitForExistence(timeout: 10), calendars)
      XCTAssertEqual(events.count, 1, calendars)
    }
  }

  @MainActor func testSettingsChoosesAndDisconnectsCalendars() throws {
    let app = launch("connected")
    defer { app.terminate() }
    let settings = app.buttons["Settings"].firstMatch
    reveal(settings, in: app)
    settings.tap()
    let page = app.buttons["Calendar"].firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 10))
    page.tap()
    let family = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Family'")).firstMatch
    XCTAssertTrue(family.waitForExistence(timeout: 10))
    capture("settings")
    // The switch is at the row's end.
    family.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.buttons["Reading"].firstMatch.tap()
    } else {
      app.navigationBars.buttons.firstMatch.tap()
    }
    XCTAssertTrue(family.waitForNonExistence(timeout: 10))
    page.tap()
    XCTAssertTrue(family.waitForExistence(timeout: 10))
    XCTAssertEqual(family.value as? String, "0")
    app.buttons["Disconnect mara.novak@gmail.com…"].firstMatch.tap()
    app.alerts.buttons["Disconnect Google"].firstMatch.tap()
    XCTAssertTrue(family.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Connect Calendar"].firstMatch.exists)
  }

  /// The grant outlives the last mailbox, and Settings opens only with one.
  @MainActor func testCalendarCanBeDisconnectedWithoutAMailbox() throws {
    let app = launch("connected", over: "removed")
    defer { app.terminate() }
    let calendar = app.buttons["Calendar"].firstMatch
    XCTAssertTrue(calendar.waitForExistence(timeout: 60))
    capture("removed")
    calendar.tap()
    let disconnect = app.buttons["Disconnect mara.novak@gmail.com…"].firstMatch
    XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
    capture("removed-settings")
    disconnect.tap()
    app.alerts.buttons["Disconnect Google"].firstMatch.tap()
    XCTAssertTrue(disconnect.waitForNonExistence(timeout: 10))
    app.buttons["Back"].firstMatch.tap()
    XCTAssertTrue(calendar.waitForExistence(timeout: 5))
  }

  /// The heading or the hours of the day that many days from now.
  @MainActor private func date(_ days: Int, in app: XCUIApplication) -> XCUIElement {
    heading(Calendar.current.date(byAdding: .day, value: days, to: launched) ?? launched, in: app)
  }

  @MainActor private func heading(_ day: Date, in app: XCUIApplication) -> XCUIElement {
    // Today's heading begins with Today.
    app.descendants(matching: .any).matching(
      NSPredicate(format: "label ENDSWITH %@", name(day))
    ).firstMatch
  }

  /// The app's months, which are Gregorian whatever calendar the device uses.
  private var gregorian: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.firstWeekday = Calendar.current.firstWeekday
    return calendar
  }

  private var english: Date.FormatStyle {
    Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: gregorian)
  }

  private func name(_ day: Date) -> String {
    day.formatted(english.weekday(.wide).month(.wide).day().year())
  }

  private func monthName(_ day: Date) -> String {
    day.formatted(english.month(.wide).year())
  }

  /// A day of the month, or of iPhone's week.
  @MainActor private func dayButton(_ day: Date, in app: XCUIApplication) -> XCUIElement {
    app.buttons[name(day)].firstMatch
  }

  /// The day that a step brings. From the 31st, a step there and back ends on an earlier day.
  private func month(_ step: Int, after day: Date) -> Date {
    gregorian.date(byAdding: .month, value: step, to: day) ?? day
  }

  /// A day that the month shows from the one before or after it. A February of four whole weeks
  /// shows none.
  private func neighbor(of day: Date) -> Date? {
    let calendar = gregorian
    guard let month = calendar.dateInterval(of: .month, for: day),
      let first = calendar.dateInterval(of: .weekOfYear, for: month.start)?.start
    else { return nil }
    if first < month.start { return calendar.date(byAdding: .day, value: -1, to: month.start) }
    let last = calendar.dateInterval(of: .weekOfYear, for: month.end)?.start
    return last == month.end ? nil : month.end
  }

  /// Moves iPhone's month from where that day is.
  @MainActor private func drag(_ day: XCUIElement, by distance: CGFloat) {
    let app = day.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let middle = XCUIApplication().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
    let start = middle.withOffset(CGVector(dx: -distance / 2, dy: app.screenPoint.y))
    start.press(
      forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: distance, dy: 0)),
      withVelocity: .fast, thenHoldForDuration: 0)
  }

  /// Looks at the one day that iPad's Day shows, and returns to the week.
  @MainActor private func assertSelected(_ days: Int, in app: XCUIApplication) {
    app.buttons["Day"].firstMatch.tap()
    for beside in [days - 1, days + 1] {
      XCTAssertTrue(date(beside, in: app).waitForNonExistence(timeout: 5))
    }
    XCTAssertTrue(date(days, in: app).exists)
    app.buttons["Week"].firstMatch.tap()
    XCTAssertTrue(date(days, in: app).waitForExistence(timeout: 5))
  }

  /// Moves iPad's hours to the next week with -1, and to the one before with 1.
  @MainActor private func swipe(_ app: XCUIApplication, toward direction: CGFloat) {
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.8))
    start.press(
      forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: direction * 250, dy: 0)),
      withVelocity: .fast, thenHoldForDuration: 0)
  }

  @MainActor private func event(_ app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Q4 roadmap review'")).firstMatch
  }

  @MainActor private func openCalendar(_ app: XCUIApplication) {
    let row = app.buttons["Calendar"].firstMatch
    reveal(row, in: app)
    row.tap()
  }

  /// Returns the field of its title.
  @MainActor private func openNewEvent(_ app: XCUIApplication) -> XCUIElement {
    let add = app.buttons["New Event"].firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 10))
    capture("new-event-entry")
    add.tap()
    // The system's hint covers the keyboard once.
    let hint = app.buttons["Continue"].firstMatch
    if hint.waitForExistence(timeout: 2) { hint.tap() }
    let title = app.textFields["Title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    return title
  }

  /// Opens the list of mailboxes where the window does not show it.
  @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
    XCTAssertTrue(app.buttons["New Message"].firstMatch.waitForExistence(timeout: 60))
    for name in ["Mailboxes", "Show Sidebar"]
    where !element.exists && app.buttons[name].firstMatch.exists {
      app.buttons[name].firstMatch.tap()
    }
    XCTAssertTrue(element.waitForExistence(timeout: 10))
  }

  @MainActor private func launch(
    _ calendars: String, over fixture: String = "inbox"
  ) -> XCUIApplication {
    continueAfterFailure = false
    XCUIDevice.shared.orientation =
      UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", fixture,
      "-CalendarFixture", calendars, "-dev.unwired.preference.command-palette-hint", "seen",
    ]
    // Today is the same day for the app and for all of the journey: none begins just before midnight.
    let calendar = Calendar.current, soon = Date.now + 600
    if !calendar.isDateInToday(soon) {
      Thread.sleep(until: calendar.startOfDay(for: soon) + 1)
    }
    launched = .now
    app.launch()
    return app
  }

  /// For the comparison with the frames.
  @MainActor private func capture(_ name: String) {
    // Sheets and popovers settle.
    Thread.sleep(forTimeInterval: 1)
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
