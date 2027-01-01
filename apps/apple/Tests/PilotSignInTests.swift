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
    let back = app.buttons["Back to Welcome"]
    (back.exists ? back : app.navigationBars.buttons.firstMatch).tap()
    XCTAssertTrue(signIn.waitForNonExistence(timeout: 10))

    proceed.tap()
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    app.buttons["Continue with Google"].tap()
    XCTAssertTrue(app.staticTexts["Add this device"].waitForExistence(timeout: 10))
    XCTAssertFalse(signIn.exists)
  }
  /// A mail server that refuses the saved password asks for a new one in Email Accounts.
  @MainActor func testEnteringANewMailPassword() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "password",
    ]
    app.launch()
    defer { app.terminate() }

    let accounts = app.descendants(matching: .any)["Email Accounts"].firstMatch
    XCTAssertTrue(accounts.waitForExistence(timeout: 30))
    accounts.tap()
    let status = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS %@", "The mail server needs your password again"))
    XCTAssertTrue(status.firstMatch.waitForExistence(timeout: 10))
    let cached = app.staticTexts.matching(
      NSPredicate(
        format: "label CONTAINS %@", "Saved mail only until the mail server can be checked"))
    XCTAssertTrue(cached.firstMatch.exists)
    XCTAssertFalse(app.buttons["Enter the Password for mara@example.test Again"].exists)
    attach("row")
    app.buttons["Enter the Password for mara.novak@icloud.com Again"].tap()

    let password = app.secureTextFields["Password"]
    XCTAssertTrue(password.waitForExistence(timeout: 10))
    XCTAssertFalse(app.textFields["Email Address"].exists)
    XCTAssertFalse(app.secureTextFields["SMTP password, same as incoming if blank"].exists)
    let signIn = app.buttons["Sign In"]
    XCTAssertFalse(signIn.isEnabled)
    attach("form")
    password.tap()
    password.typeText("synthetic")
    signIn.tap()
    let refusal = app.staticTexts[
      "The mail server did not accept that user name and password. Nothing was changed."]
    attach("checking")
    XCTAssertTrue(refusal.waitForExistence(timeout: 10))
    XCTAssertFalse(signIn.isEnabled, "The refused password must leave the form")
    attach("refused")
    app.buttons["Back"].firstMatch.tap()
    XCTAssertTrue(password.waitForNonExistence(timeout: 10))

    app.buttons["Enter the Password for mara@novak.cz Again"].tap()
    XCTAssertTrue(
      app.secureTextFields["SMTP password, same as incoming if blank"].waitForExistence(
        timeout: 10))
    XCTAssertFalse(refusal.exists, "A refusal belongs to the mailbox it was for")
    attach("form-smtp")
  }

  /// Mailbox Settings… on a refused invitation opens at that mailbox's password entry (#2463).
  @MainActor func testEmailAccountsScrollsToTheRefusedMailbox() {
    let app = XCUIApplication()
    for mailbox in [nil, "imap"] {
      app.launchArguments = [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "password",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
      ]
      if let mailbox { app.launchArguments += ["-RefusedMailbox", mailbox] }
      app.launch()
      defer { app.terminate() }
      let accounts = app.descendants(matching: .any)["Email Accounts"].firstMatch
      XCTAssertTrue(accounts.waitForExistence(timeout: 30))
      // The middle of a wrapped row can fall beside its text at this size.
      accounts.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.2)).tap()
      let enter = app.buttons["Enter the Password for mara@novak.cz Again"]
      XCTAssertTrue(enter.waitForExistence(timeout: 10))
      // The page slides in on iPhone.
      Thread.sleep(forTimeInterval: 2)
      attach("refused-\(mailbox ?? "none")")
      let screen = app.windows.firstMatch.frame
      XCTAssertEqual(screen.contains(enter.frame), mailbox != nil)
    }
  }

  @MainActor private func attach(_ name: String) {
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = name
    capture.lifetime = .keepAlways
    add(capture)
  }
}
