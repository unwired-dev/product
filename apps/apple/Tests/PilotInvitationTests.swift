import XCTest

final class PilotInvitationTests: XCTestCase {
  /// #4884: under a short message, the card cut the organizer's time and the response address.
  @MainActor func testIPadCardShowsWholeLines() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
    continueAfterFailure = false
    defer { XCUIDevice.shared.orientation = .portrait }
    for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
      XCUIDevice.shared.orientation = orientation
      let app = XCUIApplication()
      app.launchArguments = [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "invitation",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
      ]
      app.launchEnvironment["TZ"] = "Europe/Prague"
      app.launch()
      defer { app.terminate() }
      let window = app.windows.firstMatch.frame
      try XCTSkipUnless(
        min(window.width, window.height) == 834, "Each line can fit whole in a wider card")

      let message = app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review")
      ).firstMatch
      XCTAssertTrue(message.waitForExistence(timeout: 60))
      message.tap()
      XCTAssertTrue(app.buttons["Accept"].waitForExistence(timeout: 10))
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = "Invitation \(orientation == .portrait ? "portrait" : "landscape")"
      capture.lifetime = .keepAlways
      add(capture)
      // Both need two lines of 16 points here. A clipped-text audit cannot tell: it also reports the
      // message list's previews, which are cut on purpose.
      for start in ["Your time (Prague)", "Your response goes to"] {
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start))
        XCTAssertGreaterThan(line.firstMatch.frame.height, 24, "\(start) in \(capture.name ?? "")")
      }
    }
  }

  /// #1279: a response from an IMAP mailbox waits in the Outbox, on iPhone and iPad.
  @MainActor func testAResponseCanBeUndoneFromTheCardAndTheOutbox() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "response",
    ]
    app.launchEnvironment["TZ"] = "Europe/Prague"
    app.launch()
    defer { app.terminate() }
    func capture(_ name: String) {
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = name
      capture.lifetime = .keepAlways
      add(capture)
    }

    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review")
    ).firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 20))
    message.tap()
    let accept = app.buttons["Accept"], undo = app.buttons["Undo"]
    XCTAssertTrue(accept.waitForExistence(timeout: 10))
    capture("Not answered")
    accept.tap()
    XCTAssertTrue(undo.waitForExistence(timeout: 5))
    capture("Waiting")
    undo.tap()
    XCTAssertTrue(app.staticTexts["Not answered yet"].waitForExistence(timeout: 5))

    accept.tap()
    XCTAssertTrue(app.buttons["View in Outbox"].waitForExistence(timeout: 5))
    app.buttons["View in Outbox"].tap()
    let open = app.buttons["Open Invitation"]
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    XCTAssertTrue(undo.exists)
    capture("Outbox")
    open.tap()
    // The mail server takes the response once the time to undo is over.
    let accepted = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Accepted"))
    XCTAssertTrue(accepted.firstMatch.waitForExistence(timeout: 20))
    capture("Accepted")
  }
}
