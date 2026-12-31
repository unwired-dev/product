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
      event(app).swipeDown(velocity: .fast)
    }
    let signIn = app.buttons["Sign In"].firstMatch
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    XCTAssertTrue(event(app).exists)
    capture("expired")
    signIn.tap()
    XCTAssertTrue(signIn.waitForNonExistence(timeout: 10))
  }

  @MainActor private func event(_ app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Q4 roadmap review'")).firstMatch
  }

  @MainActor private func openCalendar(_ app: XCUIApplication) {
    XCTAssertTrue(app.buttons["New Message"].firstMatch.waitForExistence(timeout: 60))
    let row = app.buttons["Calendar"].firstMatch
    for name in ["Mailboxes", "Show Sidebar"]
    where !row.exists && app.buttons[name].firstMatch.exists {
      app.buttons[name].firstMatch.tap()
    }
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
  }

  @MainActor private func launch(_ calendars: String) -> XCUIApplication {
    continueAfterFailure = false
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .landscapeLeft
    }
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "inbox",
      "-CalendarFixture", calendars, "-dev.unwired.preference.command-palette-hint", "seen",
    ]
    app.launch()
    return app
  }

  /// Light and Dark, for the comparison with the frames.
  @MainActor private func capture(_ name: String) {
    for (appearance, suffix) in [(XCUIDevice.Appearance.dark, "dark"), (.light, "light")] {
      XCUIDevice.shared.appearance = appearance
      // Sheets, popovers and the new colors settle.
      Thread.sleep(forTimeInterval: 1)
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "\(name)-\(suffix)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }
}
