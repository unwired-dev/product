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
      app.buttons["Next Day"].firstMatch.tap()
      for _ in 0..<7 where !app.buttons["Sign In"].firstMatch.waitForExistence(timeout: 1) {
        app.buttons["Next Day"].firstMatch.tap()
      }
    } else {
      event(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
        forDuration: 0.05,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
    }
    let signIn = app.buttons["Sign In"].firstMatch
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    XCTAssertTrue(event(app).exists)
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
