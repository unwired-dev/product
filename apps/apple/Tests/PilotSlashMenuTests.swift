import XCTest

/// Drive the composer's Slash Command Menu with hardware key events.
final class PilotSlashMenuTests: XCTestCase {
  @MainActor func testArrowKeysKeepTheHighlightedCommandInView() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    XCUIDevice.shared.orientation = .portrait
    app.launch()
    defer {
      app.terminate()
      XCUIDevice.shared.orientation = .portrait
    }

    let compose = app.buttons["New Message"].firstMatch
    XCTAssertTrue(compose.waitForExistence(timeout: 20))
    compose.tap()
    XCTAssertTrue(app.textViews["Message body"].waitForExistence(timeout: 10))
    // The composer opens with the body focused.
    app.typeText("/")

    let heading = "Basic Blocks"
    let menu = app.scrollViews.containing(.staticText, identifier: heading).firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    let highlighted = menu.buttons.matching(NSPredicate(format: "selected == true")).firstMatch

    func check(_ label: String) {
      XCTAssertEqual(highlighted.label, label)
      XCTAssertTrue(
        menu.frame.contains(highlighted.frame),
        "\(label) at \(highlighted.frame) is outside the menu at \(menu.frame)")
    }

    func capture(_ name: String) {
      let capture = XCTAttachment(screenshot: app.screenshot())
      capture.name = name
      capture.lifetime = .keepAlways
      add(capture)
    }

    func rotate(_ orientation: UIDeviceOrientation) {
      let height = menu.frame.height
      let keyboard = app.keyboards.firstMatch
      // The keyboard returns after the rotation, and the menu ends above it.
      func settled() -> Bool {
        keyboard.exists && menu.frame.height != height
          && menu.frame.maxY <= keyboard.frame.minY
      }
      XCUIDevice.shared.orientation = orientation
      let deadline = Date.now + 20
      while !settled(), Date.now < deadline { RunLoop.current.run(until: .now + 0.1) }
      XCTAssertTrue(settled(), "The menu at \(menu.frame) did not resize for the rotation")
    }

    let labels = [
      "Text", "Heading 1, #", "Heading 2, ##", "Heading 3, ###", "Bulleted List, -",
      "Numbered List, 1.", "Quote, >", "Code Block, ```", "Attach File…",
    ]
    capture("Slash Command Menu")
    for label in labels.dropFirst() {
      app.typeKey(.downArrow, modifierFlags: [])
      check(label)
    }
    capture("Slash Command Menu last command")
    for label in labels.dropLast().reversed() {
      app.typeKey(.upArrow, modifierFlags: [])
      check(label)
    }
    XCTAssertTrue(menu.frame.contains(menu.staticTexts[heading].frame))
    capture("Slash Command Menu first command")

    for _ in labels.dropFirst() { app.typeKey(.downArrow, modifierFlags: []) }
    check("Attach File…")
    rotate(.landscapeLeft)
    // On iPhone the keyboard leaves the menu less than a row here.
    if UIDevice.current.userInterfaceIdiom == .pad { check("Attach File…") }
    rotate(.portrait)
    check("Attach File…")

    app.typeText("h")
    check("Heading 1, #")
    XCTAssertTrue(menu.frame.contains(menu.staticTexts[heading].frame))
    capture("Slash Command Menu filtered")
  }
}
