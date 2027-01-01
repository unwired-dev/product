import XCTest

final class PilotInvitationTests: XCTestCase {
  /// #4884: under a short message, the card cut the organizer's time and the response address.
  @MainActor func testIPadCardShowsWholeLines() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
    continueAfterFailure = false
    defer { XCUIDevice.shared.orientation = .portrait }
    for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
      XCUIDevice.shared.orientation = orientation
      let app = XCUIApplication()
      app.launchArguments = [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "invitation",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
      ]
      app.launchEnvironment["TZ"] = "Europe/Prague"
      app.launch()
      defer { app.terminate() }
      let window = app.windows.firstMatch.frame
      try XCTSkipUnless(
        min(window.width, window.height) == 834, "Each line can fit whole in a wider card")

      let message = app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review")
      ).firstMatch
      XCTAssertTrue(message.waitForExistence(timeout: 60))
      message.tap()
      XCTAssertTrue(app.buttons["Accept"].waitForExistence(timeout: 10))
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = "Invitation \(orientation == .portrait ? "portrait" : "landscape")"
      capture.lifetime = .keepAlways
      add(capture)
      // Both need two lines of 16 points here. A clipped-text audit cannot tell: it also reports the
      // message list's previews, which are cut on purpose.
      for start in ["Your time (Prague)", "Your response goes to"] {
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start))
        XCTAssertGreaterThan(line.firstMatch.frame.height, 24, "\(start) in \(capture.name ?? "")")
      }
    }
  }

  /// #1279: a response from an IMAP mailbox waits in the Outbox, on iPhone and iPad.
  @MainActor func testAResponseWaitsInTheOutbox() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "response",
    ]
    app.launchEnvironment["TZ"] = "Europe/Prague"
    app.launch()
    defer { app.terminate() }
    func capture(_ name: String) {
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = name
      capture.lifetime = .keepAlways
      add(capture)
    }

    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review")
    ).firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 20))
    message.tap()
    let accept = app.buttons["Accept"], undo = app.buttons["Undo"]
    XCTAssertTrue(accept.waitForExistence(timeout: 10))
    capture("Not answered")
    accept.tap()
    XCTAssertTrue(undo.waitForExistence(timeout: 5))
    capture("Waiting")
    undo.tap()
    XCTAssertTrue(app.staticTexts["Not answered yet"].waitForExistence(timeout: 5))

    let view = app.buttons["View in Outbox"], open = app.buttons["Open Invitation"]
    func status(_ words: String) -> XCUIElement {
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    accept.tap()
    XCTAssertTrue(view.waitForExistence(timeout: 5))
    view.tap()
    XCTAssertTrue(open.waitForExistence(timeout: 5))
    capture("Outbox")
    // Only the time tells two responses to meetings with one title apart.
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@ AND value CONTAINS %@", "Q4 roadmap review", ":")
      ).firstMatch.exists)
    undo.tap()
    XCTAssertTrue(open.waitForNonExistence(timeout: 5))
    // The emptied Outbox gives way to the list, beside the message on iPad.
    if !accept.waitForExistence(timeout: 3) { message.tap() }

    // The mail server takes the response once the time to undo is over.
    accept.tap()
    XCTAssertTrue(view.waitForExistence(timeout: 5))
    view.tap()
    open.tap()
    XCTAssertTrue(status("Accepted").waitForExistence(timeout: 20))
    capture("Accepted")
    app.buttons["Decline"].tap()
    XCTAssertTrue(status("Not sent").waitForExistence(timeout: 20))
    app.buttons["Maybe"].tap()
    XCTAssertTrue(view.waitForExistence(timeout: 5))
    view.tap()
    let check = app.buttons["Check Again"]
    XCTAssertTrue(check.waitForExistence(timeout: 20))
    check.tap()
    XCTAssertTrue(status("did not confirm").waitForExistence(timeout: 5))
    open.tap()
    XCTAssertTrue(status("Delivery unknown").waitForExistence(timeout: 5))
  }

  /// Opens the invitation with the device's own calendars, before the system asked for permission.
  /// A launch can restore the message that was open.
  @MainActor private func openInvitation() -> (app: XCUIApplication, offer: XCUIElement) {
    let app = XCUIApplication()
    app.resetAuthorizationStatus(for: .calendar)
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "invitation",
      "-DeviceCalendarFixture", "device",
    ]
    app.launchEnvironment["TZ"] = "Europe/Prague"
    app.launch()
    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review")
    ).firstMatch
    let offer = app.buttons["Add to Calendar…"]
    if !offer.waitForExistence(timeout: 5) {
      XCTAssertTrue(message.waitForExistence(timeout: 20))
      message.tap()
      XCTAssertTrue(offer.waitForExistence(timeout: 10))
    }
    if !offer.isHittable { app.swipeUp() }
    return (app, offer)
  }

  /// #1280: adds to the simulator's own calendars, after the system asks for permission.
  @MainActor func testAddsAnInvitationToADeviceCalendar() throws {
    continueAfterFailure = false
    let (app, offer) = openInvitation()
    defer { app.terminate() }
    func capture(_ name: String) {
      let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      capture.name = name
      capture.lifetime = .keepAlways
      add(capture)
    }
    func status(_ words: String) -> XCUIElement {
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    capture("Not in a calendar")
    let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    XCTAssertFalse(alert.exists, "Only the action asks for permission")
    offer.tap()
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    capture("Permission")
    alert.buttons["Allow Full Access"].tap()

    let cancel = app.buttons["Cancel"], confirm = app.buttons["Add"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    capture("Add to Calendar")
    cancel.tap()
    XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
    XCTAssertTrue(status("Not in your calendars").exists)
    offer.tap()
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    confirm.tap()
    XCTAssertTrue(status("In your").waitForExistence(timeout: 10))
    capture("Added")
    // Adding is no response.
    XCTAssertTrue(app.buttons["Accept"].exists)
    XCTAssertTrue(status("Not answered yet").exists)

    app.buttons["Show in Calendar"].tap()
    let calendar = XCUIApplication(bundleIdentifier: "com.apple.mobilecal")
    XCTAssertTrue(calendar.wait(for: .runningForeground, timeout: 15))
    // The first launch of Calendar says what is new.
    let news = calendar.buttons["Continue"]
    if news.waitForExistence(timeout: 5) { news.tap() }
    let event = calendar.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review"))
    XCTAssertTrue(event.firstMatch.waitForExistence(timeout: 15))
    capture("Calendar")
  }

  /// #1280: a refusal in the system's alert adds nothing and leaves the response as it was.
  @MainActor func testSaysWhenCalendarAccessIsRefused() throws {
    continueAfterFailure = false
    let (app, offer) = openInvitation()
    defer { app.terminate() }
    offer.tap()
    let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    alert.buttons["Don’t Allow"].tap()
    XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Add"].exists)
    XCTAssertTrue(app.buttons["Accept"].exists)
  }
}
