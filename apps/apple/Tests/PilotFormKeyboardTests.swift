import XCTest

/// The mail server forms stay usable above the on-screen keyboard of an iPad in landscape.
final class PilotFormKeyboardTests: XCTestCase {
  @MainActor func testOtherIMAPAccount() throws {
    let app = try open("settings")
    defer { app.terminate() }
    app.buttons["Add Account…"].firstMatch.tap()
    let provider = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Other IMAP Account")
    ).firstMatch
    XCTAssertTrue(provider.waitForExistence(timeout: 10))
    provider.tap()
    app.buttons["Continue"].firstMatch.tap()

    check(
      app,
      fields: [
        app.textFields["SMTP server"], app.textFields["SMTP port"], app.textFields["IMAP server"],
        app.secureTextFields["Password"], app.textFields["Email Address"],
      ])
  }

  @MainActor func testNewPassword() throws {
    let app = try open("password")
    defer { app.terminate() }
    app.buttons["Enter the Password for mara@novak.cz Again"].tap()
    check(
      app,
      fields: [
        app.secureTextFields["SMTP password, same as incoming if blank"],
        app.secureTextFields["Password"],
      ])
  }

  @MainActor private func open(_ fixture: String) throws -> XCUIApplication {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPhone forms fill the screen")
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .landscapeLeft
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", fixture,
    ]
    app.launch()
    let row = app.buttons["Email Accounts"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    row.tap()
    // A tap while Settings still opens can be lost.
    if !app.buttons["Add Account…"].waitForExistence(timeout: 5) { row.tap() }
    return app
  }

  /// The first field is low in the form and takes focus while the keyboard is closed.
  @MainActor private func check(_ app: XCUIApplication, fields: [XCUIElement]) {
    XCTAssertTrue(fields[0].waitForExistence(timeout: 10))
    attach("closed")
    for field in fields {
      if app.keyboards.firstMatch.exists { reach(field, in: app) }
      field.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
      // The keyboard and the form move together after the tap.
      let visible = expectation(
        for: NSPredicate { _, _ in self.isVisible(field, in: app) }, evaluatedWith: nil)
      let result = XCTWaiter().wait(for: [visible], timeout: 5)
      attach(field.label)
      XCTAssertEqual(result, .completed, "\(field.label) is behind the keyboard")
    }
    for button in ["Back", "Cancel", "Sign In"] {
      reach(app.buttons[button].firstMatch, in: app)
    }
    attach("buttons")
  }

  /// Scroll the form until the element is above the keyboard, which must stay open.
  @MainActor private func reach(_ element: XCUIElement, in app: XCUIApplication) {
    let edge = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: app.frame.midX - 285, dy: 330))
    for up in [true, true, true, false, false, false] where !isVisible(element, in: app) {
      edge.press(
        forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: up ? -200 : 60)))
      XCTAssertTrue(app.keyboards.firstMatch.exists, "Scrolling hid the keyboard")
    }
    XCTAssertTrue(isVisible(element, in: app), "\(element.label) cannot be reached")
  }

  @MainActor private func isVisible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
    // The keyboard's own frame leaves out the bar above its keys.
    let bar = app.otherElements["SystemInputAssistantView"].firstMatch
    let top = bar.exists ? bar.frame.minY : app.keyboards.firstMatch.frame.minY
    return element.frame.minY >= 32 && element.frame.maxY <= top
  }

  @MainActor private func attach(_ name: String) {
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = name
    capture.lifetime = .keepAlways
    add(capture)
  }
}
