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
}
