import XCTest

/// Choose the links of a message on iPhone and iPad.
final class PilotLinkTests: XCTestCase {
  @MainActor func testOnlyASuspiciousLinkAsks() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    app.launch()
    // The iPad frames are in landscape.
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .landscapeLeft
    }
    defer { app.terminate() }
    let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    defer { safari.terminate() }

    func capture(_ name: String) {
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = name
      capture.lifetime = .keepAlways
      add(capture)
    }

    func returnFromSafari() {
      XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10))
      app.activate()
      // Left running, it could still count as in front when the next link opens. Quit first, it would
      // leave the Home Screen, and a tap while the app opens from there is lost.
      safari.terminate()
    }

    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Issue 112: Quiet tools")
    ).firstMatch
    // The first query after a Simulator boots can take 20 seconds on a busy Mac.
    XCTAssertTrue(message.waitForExistence(timeout: 60))
    message.tap()
    let ordinary = app.webViews.links["Read the full issue on the web"]
    let suspicious = app.webViews.links["docs.example.com"]
    XCTAssertTrue(ordinary.waitForExistence(timeout: 10))

    ordinary.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Copy Link"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["https://fieldnotes.example/issues/112/quiet-tools"].exists)
    capture("Link menu")
    app.buttons["Open Link"].tap()
    returnFromSafari()

    ordinary.tap()
    returnFromSafari()

    suspicious.tap()
    let alert = app.alerts["This link may not be what it seems"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    let text = alert.staticTexts.matching(
      NSPredicate(format: "label CONTAINS %@", "https://docs-example.test/login"))
    XCTAssertTrue(text.firstMatch.exists)
    capture("Suspicious link")
    alert.buttons["Cancel"].tap()
    XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.state, .runningForeground)

    suspicious.tap()
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    alert.buttons["Proceed"].tap()
    XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10))
  }
}
