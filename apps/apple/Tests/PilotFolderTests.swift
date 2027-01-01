import XCTest

final class PilotFolderTests: XCTestCase {
  /// #4906: an IMAP folder's mail is only in saved history, which its empty list never loaded.
  @MainActor func testAnIMAPFolderListsItsSavedMail() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "folder",
      // The iPhone hint is a row of its own, and the list had to have none.
      "-dev.unwired.preference.command-palette-hint", "seen",
    ]
    app.launch()
    defer { app.terminate() }

    XCTAssertTrue(app.buttons["New Message"].firstMatch.waitForExistence(timeout: 60))
    for name in ["Mailboxes", "Show Sidebar"] where app.buttons[name].firstMatch.exists {
      app.buttons[name].firstMatch.tap()
    }
    let family = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Family. In ")
    ).firstMatch
    XCTAssertTrue(family.waitForExistence(timeout: 10))
    if !family.isHittable { app.swipeUp() }
    family.tap()
    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Photos from the garden")
    ).firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 10))
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "IMAP folder"
    capture.lifetime = .keepAlways
    add(capture)
  }
}
