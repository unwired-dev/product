import XCTest

/// Audit the composer for controls that VoiceOver cannot name.
final class PilotComposerAccessibilityTests: XCTestCase {
  @MainActor func testComposerNamesItsControls() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    app.launch()
    defer { app.terminate() }

    func audit() throws {
      try app.performAccessibilityAudit(for: .sufficientElementDescription) { issue in
        // Other findings, such as an address that is not a readable name, are not missing names.
        // The software keyboard's suggestions are the system's.
        // The first title can go on with ", looks like: Up Arrow".
        let title = issue.compactDescription
        return !(title.hasPrefix("Element has no description") || title == "Image has no label")
          || issue.detailedDescription.contains("TUIPrediction")
      }
    }

    let compose = app.buttons["New Message"].firstMatch
    XCTAssertTrue(compose.waitForExistence(timeout: 20))
    compose.tap()
    XCTAssertTrue(app.textViews["Message body"].waitForExistence(timeout: 10))
    // On iPhone, Send is an arrow. It waits for a recipient, then sends.
    try audit()
    XCTAssertTrue(app.buttons["Send"].exists)
    let recipients = app.textFields["To"]
    recipients.tap()
    recipients.typeText("ana@example.com\n")
    XCTAssertTrue(app.buttons["To: ana@example.com"].waitForExistence(timeout: 10))
    try audit()
    XCTAssertTrue(app.buttons["Send"].isEnabled)
  }
}
