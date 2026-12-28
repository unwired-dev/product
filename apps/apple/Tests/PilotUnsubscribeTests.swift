import XCTest

/// Undo an unsubscribe request after its time to undo, on iPhone and iPad.
final class PilotUnsubscribeTests: XCTestCase {
  @MainActor func testALateUndoSaysThatItFailed() async throws {
    continueAfterFailure = false
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    // An iPhone in landscape scrolls the menu, which hides Unsubscribe.
    for orientation in phone ? [.portrait] : [UIDeviceOrientation.landscapeLeft, .portrait] {
      XCUIDevice.shared.orientation = orientation
      let app = XCUIApplication()
      app.launchArguments = [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "unsubscribe",
      ]
      app.launch()
      defer { app.terminate() }

      let message = app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Issue 112: Quiet tools")
      ).firstMatch
      XCTAssertTrue(message.waitForExistence(timeout: 20))
      message.tap()
      XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
      app.buttons[phone ? "Reply" : "More"].firstMatch.tap()
      app.buttons["Unsubscribe…"].tap()
      app.buttons["Unsubscribe"].tap()
      let undo = app.alerts.buttons["Undo"]
      XCTAssertTrue(undo.waitForExistence(timeout: 10))
      // The Outbox takes an Undo for ten seconds. Nothing on screen changes after them.
      try await Task.sleep(for: .seconds(11))
      undo.tap()

      let failure = app.alerts["Couldn’t complete the action"]
      XCTAssertTrue(failure.waitForExistence(timeout: 5))
      XCTAssertFalse(undo.exists)
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = "Late Undo \(orientation == .portrait ? "portrait" : "landscape")"
      capture.lifetime = .keepAlways
      add(capture)
      failure.buttons["OK"].tap()
      XCTAssertTrue(failure.waitForNonExistence(timeout: 5))
    }
  }
}
