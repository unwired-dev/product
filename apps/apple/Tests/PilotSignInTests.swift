import XCTest

/// Sign in from the page that Welcome opens, on iPhone and iPad.
final class PilotSignInTests: XCTestCase {
  @MainActor func testSigningInOpensTheNextPage() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "signin",
    ]
    app.launch()
    defer { app.terminate() }

    let proceed = app.buttons["Continue"]
    let signIn = app.staticTexts["Sign in to Unwired"]
    XCTAssertTrue(proceed.waitForExistence(timeout: 20))
    proceed.tap()
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    (pad ? app.buttons["Back to Welcome"] : app.navigationBars.buttons.firstMatch).tap()
    XCTAssertTrue(signIn.waitForNonExistence(timeout: 10))

    proceed.tap()
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    app.buttons["Continue with Google"].tap()
    XCTAssertTrue(app.staticTexts["Add this device"].waitForExistence(timeout: 10))
    XCTAssertFalse(signIn.exists)
  }
}
