import XCTest

final class PilotSearchTests: XCTestCase {
  /// #4836: in iPad portrait, Search rests beside New Message and opens the centered field in place
  /// of Mailboxes.
  @MainActor func testIPadPortraitSearchOpensFromItsIcon() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
    let app = launch(.portrait, textSize: "UICTContentSizeCategoryL")
    defer { app.terminate() }
    let window = app.windows.firstMatch.frame
    try XCTSkipIf(window.width >= 1100, "This window shows three columns")

    let search = app.buttons["Search"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 60))
    let icon = search.frame
    let newMessage = app.buttons["New Message"].firstMatch.frame
    XCTAssertEqual(icon.width, 46, accuracy: 0.5)
    XCTAssertEqual(icon.height, 46, accuracy: 0.5)
    XCTAssertEqual(newMessage.minX - icon.maxX, 8, accuracy: 0.5)
    XCTAssertEqual(window.maxX - newMessage.maxX, 16, accuracy: 0.5)
    let filter = app.buttons["Filter"].firstMatch
    XCTAssertEqual(filter.frame.minX, 16, accuracy: 0.5)

    app.buttons["Show Sidebar"].firstMatch.tap()
    let hide = app.buttons["Hide Sidebar"].firstMatch
    XCTAssertTrue(hide.waitForExistence(timeout: 10))
    XCTAssertTrue(filter.waitForNonExistence(timeout: 5), "Filter belongs to the covered list")
    XCTAssertEqual(search.frame, icon)

    search.tap()
    let field = app.textFields["Search"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertTrue(search.waitForNonExistence(timeout: 5), "The field replaces the button")
    XCTAssertTrue(hide.waitForNonExistence(timeout: 5), "Search closes Mailboxes")
    // The field has focus, so the first letters reach it without another tap.
    app.typeText("Lisbon")
    XCTAssertEqual(field.value as? String, "Lisbon")
    let close = app.buttons["Close Search"].firstMatch
    XCTAssertEqual(close.frame.minX, newMessage.minX, accuracy: 0.5)
    // The symbol and its gap start the 460pt field, 16pt inside each end.
    XCTAssertEqual(field.frame.maxX, window.midX + 230 - 16, accuracy: 0.5)

    close.tap()
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    XCTAssertTrue(filter.waitForExistence(timeout: 5))
    XCTAssertFalse(hide.exists, "Closing Search does not bring Mailboxes back")
    XCTAssertFalse(field.exists)
  }

  /// #4836: the landscape field is 46pt high at every text size, so its text may not outgrow it.
  @MainActor func testIPadLandscapeSearchKeepsItsHeight() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
    let app = launch(.landscapeLeft, textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    defer {
      app.terminate()
      XCUIDevice.shared.orientation = .portrait
    }
    try XCTSkipIf(app.windows.firstMatch.frame.width < 1100, "Search rests as an icon")
    let field = app.textFields["Search"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 60))
    XCTAssertLessThanOrEqual(field.frame.height, 46)
    XCTAssertFalse(app.buttons["Search"].exists, "VoiceOver finds the field alone")
  }

  @MainActor private func launch(
    _ orientation: UIDeviceOrientation, textSize: String
  ) -> XCUIApplication {
    XCUIDevice.shared.orientation = orientation
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en",
      "-UIPreferredContentSizeCategoryName", textSize,
    ]
    app.launch()
    return app
  }
}
