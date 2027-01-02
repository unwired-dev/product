import XCTest

/// #1748: a date in a message opens its day, and leads back to the message. The fixture answers
/// like Google and contacts no server.
final class PilotDateTests: XCTestCase {
  @MainActor func testADateOpensItsDayAndReturnsToTheMessage() {
    let app = launch()
    defer { app.terminate() }
    open(0, in: app)
    let date = mark("at 17:00", in: app)
    XCTAssertTrue(date.waitForExistence(timeout: 15))
    capture("message")
    tap(date)
    let show = app.buttons["Show Day"].firstMatch
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    let review = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Q4 roadmap review'"))
      .firstMatch
    XCTAssertTrue(review.waitForExistence(timeout: 10))
    capture("D1")
    review.tap()
    XCTAssertTrue(app.staticTexts["Lena Fischer (organizer)"].waitForExistence(timeout: 5))
    capture("D1-event")
    close(app)
    XCTAssertTrue(date.waitForExistence(timeout: 5) && date.isHittable)
    tap(date)
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    show.tap()
    XCTAssertTrue(app.buttons["Today"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(review.waitForExistence(timeout: 10))
    capture("calendar")
    if UIDevice.current.userInterfaceIdiom == .pad {
      if app.buttons["Show Sidebar"].firstMatch.exists {
        app.buttons["Show Sidebar"].firstMatch.tap()
      }
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Inbox. In mara.novak@gmail.com'"))
        .firstMatch.tap()
    } else {
      app.navigationBars.buttons.firstMatch.tap()
    }
    XCTAssertTrue(date.waitForExistence(timeout: 10) && date.isHittable)
    capture("returned")
  }

  @MainActor func testAnUncertainDateAsksWhichDay() {
    let app = launch()
    defer { app.terminate() }
    open(1, in: app)
    let date = mark("/", in: app)
    XCTAssertTrue(date.waitForExistence(timeout: 15))
    tap(date)
    XCTAssertTrue(app.staticTexts["Which Date?"].waitForExistence(timeout: 5))
    let phrase = "“\(date.label)” can mean either day."
    XCTAssertTrue(app.staticTexts[phrase].exists)
    capture("D2")
    let days = app.buttons.matching(
      NSPredicate(format: "label MATCHES %@", "[A-Z][a-z]+day.* [A-Z][a-z]+.*"))
    XCTAssertEqual(days.count, 2)
    let day = days.element(boundBy: 1).label
    days.element(boundBy: 1).tap()
    XCTAssertTrue(app.staticTexts[day].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Show Day"].firstMatch.waitForExistence(timeout: 5))
    capture("D2-day")
  }

  @MainActor func testATimeInAnotherZoneSaysWhyTheDayMoved() {
    let app = launch()
    defer { app.terminate() }
    open(2, in: app)
    let date = mark("PST", in: app)
    XCTAssertTrue(date.waitForExistence(timeout: 15))
    // The quoted date stays text.
    XCTAssertFalse(mark("November", in: app).exists)
    tap(date)
    XCTAssertTrue(app.buttons["Show Day"].firstMatch.waitForExistence(timeout: 5))
    // 8 PM there is the next day only in zones east of it.
    let moves = TimeZone.current.secondsFromGMT() > -4 * 3_600
    let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' PST is '"))
    XCTAssertEqual(note.firstMatch.exists, moves)
    capture("D3")
  }

  @MainActor func testDatesAreTextWithoutACalendar() {
    let app = launch("unconnected")
    defer { app.terminate() }
    open(0, in: app)
    XCTAssertTrue(
      app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'at 17:00'"))
        .firstMatch.waitForExistence(timeout: 15))
    Thread.sleep(forTimeInterval: 2)
    XCTAssertFalse(mark("at 17:00", in: app).exists)
  }

  /// A date in the message.
  @MainActor private func mark(_ text: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label MATCHES '.{1,30}'", text))
      .firstMatch
  }

  /// A date that goes on to the next line has its first words at the top right of its box.
  @MainActor private func tap(_ date: XCUIElement) {
    date.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.25)).tap()
  }

  /// Opens the message of D1, D2 or D3, which only their text tells apart.
  @MainActor private func open(_ index: Int, in app: XCUIApplication) {
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Signed lease'"))
      .element(boundBy: index)
    // The first query after a Simulator boots can take 20 seconds on a busy Mac.
    XCTAssertTrue(row.waitForExistence(timeout: 60))
    row.tap()
  }

  @MainActor private func close(_ app: XCUIApplication) {
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
    } else {
      app.buttons["Close"].firstMatch.tap()
    }
  }

  @MainActor private func launch(_ calendars: String = "connected") -> XCUIApplication {
    continueAfterFailure = false
    XCUIDevice.shared.orientation =
      UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "dates",
      "-CalendarFixture", calendars, "-dev.unwired.preference.command-palette-hint", "seen",
    ]
    app.launch()
    return app
  }

  /// For the comparison with the frames.
  @MainActor private func capture(_ name: String) {
    for appearance in [XCUIDevice.Appearance.dark, .light] {
      XCUIDevice.shared.appearance = appearance
      // Sheets, popovers and colors settle.
      Thread.sleep(forTimeInterval: 1)
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "\(name) \(appearance == .dark ? "Dark" : "Light")"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }
}
