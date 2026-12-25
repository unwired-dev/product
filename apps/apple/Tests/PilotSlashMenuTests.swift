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

    func rotate(_ orientation: UIDeviceOrientation, fitsRow: Bool = true) {
      let height = menu.frame.height
      XCUIDevice.shared.orientation = orientation
      // The menu can resize more than once while the keyboard returns, so the result has to
      // last a second. The Simulator can draw a keyboard that XCUITest does not find.
      let deadline = Date.now + 20
      var start: Date?
      while start.map({ $0.timeIntervalSinceNow > -1 }) ?? true {
        guard Date.now < deadline else {
          return XCTFail("\(highlighted.frame) is outside the rotated menu at \(menu.frame)")
        }
        let frame = menu.frame
        let ready = frame.height != height && (!fitsRow || frame.contains(highlighted.frame))
        start = ready ? start ?? .now : nil
        RunLoop.current.run(until: .now + 0.1)
      }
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
    // In landscape the iPhone keyboard leaves the menu less than a row.
    rotate(.landscapeLeft, fitsRow: UIDevice.current.userInterfaceIdiom == .pad)
    rotate(.portrait)
    check("Attach File…")

    app.typeText("h")
    check("Heading 1, #")
    XCTAssertTrue(menu.frame.contains(menu.staticTexts[heading].frame))
    capture("Slash Command Menu filtered")
  }
}
