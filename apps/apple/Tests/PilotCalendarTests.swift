import XCTest

/// #1703: a personal day beside mail. The fixture answers like Google and contacts no server.
final class PilotCalendarTests: XCTestCase {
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
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(event(app).waitForExistence(timeout: 5))
    capture("landscape")
    XCTAssertFalse(app.buttons["Week"].exists)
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
    let day = Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now
    let name = day.formatted(
      .dateTime.weekday(.wide).month(.wide).day().year().locale(Locale(identifier: "en_US")))
    // Today's heading begins with Today.
    return app.descendants(matching: .any).matching(
      NSPredicate(format: "label ENDSWITH %@", name)
    ).firstMatch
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
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .landscapeLeft
    }
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", fixture,
      "-CalendarFixture", calendars, "-dev.unwired.preference.command-palette-hint", "seen",
    ]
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
