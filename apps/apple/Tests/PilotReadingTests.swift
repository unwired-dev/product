import XCTest

/// Exercise the app's actual pilot connection. The design fixtures preserve their seeded dots.
final class PilotReadingTests: XCTestCase {
  @MainActor func testOpeningFollowsThePersonalReadingChoice() async throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    app.launch()
    defer { app.terminate() }

    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Lisbon weekend — final plan")
    ).firstMatch
    let back = app.navigationBars.buttons.firstMatch

    func choose(_ choice: String) {
      app.buttons["Mailboxes"].tap()
      app.buttons["Settings"].tap()
      app.buttons["Reading"].tap()
      let personal = app.buttons["Mark as Read for Personal"]
      personal.tap()
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", choice + ",")).firstMatch
        .tap()
      XCTAssertEqual(personal.value as? String, choice)
      back.tap()
      back.tap()
      app.buttons["All Inboxes"].tap()
    }

    XCTAssertTrue(message.waitForExistence(timeout: 20))
    XCTAssertTrue(message.label.hasPrefix("Unread,"))
    choose("Manually")
    message.tap()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
    // Even the delayed automatic choice would have marked this message by now.
    try await Task.sleep(for: .milliseconds(2500))
    back.tap()
    XCTAssertTrue(message.label.hasPrefix("Unread,"))

    choose("Immediately")
    message.tap()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
    back.tap()
    XCTAssertTrue(message.label.hasPrefix("Ana Kovač,"))
  }
}
