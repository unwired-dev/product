import XCTest

/// Audit the actions on the iPad's Signatures and Templates pages for touch and contrast.
final class PilotEditorAccessibilityTests: XCTestCase {
  @MainActor func testActionsAreEasyToTapAndRead() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPhone uses full rows")
    XCUIDevice.shared.orientation = .landscapeLeft
    for appearance in [XCUIDevice.Appearance.light, .dark] {
      XCUIDevice.shared.appearance = appearance
      let app = XCUIApplication()
      app.launchArguments = [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "settings",
        "-UnwiredAppearance", "system",
      ]
      app.launch()
      defer { app.terminate() }

      for (page, action) in [("Signatures", "Delete"), ("Templates", "New Template")] {
        let row = app.buttons[page].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let button = app.buttons[action].firstMatch
        // A tap while Settings still opens can be lost.
        if !button.waitForExistence(timeout: 5) { row.tap() }
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        let capture = XCTAttachment(screenshot: app.screenshot())
        let mode = appearance == .dark ? "Dark" : "Light"
        capture.name = "\(page) \(mode), \(action) \(button.frame)"
        capture.lifetime = .keepAlways
        add(capture)
        XCTAssertGreaterThanOrEqual(button.frame.height, page == "Templates" ? 44 : 32)
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion]) { issue in
          // Ignore only what surely belongs to another element.
          guard let label = issue.element?.label, !label.isEmpty else { return false }
          return label != action
        }
      }
    }
  }
}
