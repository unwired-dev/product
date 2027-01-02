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
  @MainActor private func openInvitation(with update: [String] = [])
    -> (app: XCUIApplication, offer: XCUIElement)
  {
    let app = XCUIApplication()
    app.resetAuthorizationStatus(for: .calendar)
    app.launchArguments =
      [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "invitation",
        "-DeviceCalendarFixture", "device",
      ] + update
    app.launchEnvironment["TZ"] = "Europe/Prague"
    app.launch()
    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Invitation: Q4 roadmap review")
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

  /// The alert grows when it has read the calendars, so the first tap can miss the answer.
  @MainActor private func answer(_ alert: XCUIElement, _ title: String) {
    alert.buttons[title].tap()
    if !alert.waitForNonExistence(timeout: 3) { alert.buttons[title].tap() }
    XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
  }

  /// A new simulator has one calendar, so nothing would show that the chosen one gets the event.
  @MainActor private func calendarApp(having title: String) -> XCUIApplication {
    let calendar = XCUIApplication(bundleIdentifier: "com.apple.mobilecal")
    calendar.launch()
    // The first launch says what is new.
    let news = calendar.buttons["Continue"].firstMatch
    if news.waitForExistence(timeout: 5) { news.tap() }
    calendar.buttons["calendars-button"].firstMatch.tap()
    let add = calendar.buttons.matching(NSPredicate(format: "label ENDSWITH 'Add Calendar'"))
    XCTAssertTrue(add.firstMatch.waitForExistence(timeout: 10))
    if !calendar.cells[title].exists {
      add.firstMatch.tap()
      calendar.buttons["Add Calendar"].firstMatch.tap()
      let name = calendar.textFields["Calendar Name"]
      XCTAssertTrue(name.waitForExistence(timeout: 10))
      name.typeText(title)
      calendar.buttons["Done"].firstMatch.tap()
      XCTAssertTrue(calendar.cells[title].waitForExistence(timeout: 10))
    }
    return calendar
  }

  /// #1280: adds to the simulator's own calendars, after the system asks for permission.
  @MainActor func testAddsAnInvitationToADeviceCalendar() throws {
    continueAfterFailure = false
    // It deletes an event that it finds by its title.
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
      "A device has the person's own calendars")
    let chosen = "Home"
    let calendar = calendarApp(having: chosen)
    calendar.terminate()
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
    answer(alert, "Allow Full Access")

    let cancel = app.buttons["Cancel"], confirm = app.buttons["Add"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    capture("Add to Calendar")
    cancel.tap()
    XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
    XCTAssertTrue(status("Not in your calendars").exists)
    offer.tap()
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    // iPad's sidebar has a Calendar too, without a value.
    let calendars = app.buttons.matching(
      NSPredicate(format: "label == 'Calendar' AND value LIKE '?*'")
    ).firstMatch
    XCTAssertNotEqual(calendars.value as? String, chosen)
    calendars.tap()
    app.buttons[chosen].firstMatch.tap()
    XCTAssertEqual(calendars.value as? String, chosen)
    confirm.tap()
    XCTAssertTrue(status("In your \(chosen) calendar").waitForExistence(timeout: 10))
    capture("Added")
    // Adding is no response.
    XCTAssertTrue(app.buttons["Accept"].exists)
    XCTAssertTrue(status("Not answered yet").exists)

    app.buttons["Show in Calendar"].tap()
    XCTAssertTrue(calendar.wait(for: .runningForeground, timeout: 15))
    let event = calendar.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "Q4 roadmap review")
    ).firstMatch
    XCTAssertTrue(event.waitForExistence(timeout: 15))
    event.tap()
    let delete = calendar.buttons["Delete Event"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    // The names the iPhone and iPad Calendar apps share.
    XCTAssertEqual(calendar.buttons["event-details-calendar-cell"].label, chosen)
    capture("Calendar")

    // Deleting it there leaves no claim here, and no event for the next run.
    delete.tap()
    let sure = calendar.buttons["delete-alert-button"].firstMatch
    XCTAssertTrue(sure.waitForExistence(timeout: 5))
    sure.tap()
    XCTAssertTrue(delete.waitForNonExistence(timeout: 10))
    app.activate()
    XCTAssertTrue(status("Not in your calendars").waitForExistence(timeout: 10))
  }

  /// #1281: the organizer's update moves the event in the simulator's own calendar.
  @MainActor func testAnUpdateMovesTheAddedEvent() throws {
    continueAfterFailure = false
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
      "A device has the person's own calendars")
    let (app, offer) = openInvitation(with: ["-InvitationUpdate", "arrives"])
    defer { app.terminate() }
    func status(_ words: String) -> XCUIElement {
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    offer.tap()
    let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    answer(alert, "Allow Full Access")
    let confirm = app.buttons["Add"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    confirm.tap()
    XCTAssertTrue(status("In your").waitForExistence(timeout: 10))

    let update = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Updated invitation")
    ).firstMatch
    if !update.exists || !update.isHittable { app.navigationBars.buttons.firstMatch.tap() }
    XCTAssertTrue(update.waitForExistence(timeout: 10))
    update.tap()
    XCTAssertTrue(status("Moved in your").waitForExistence(timeout: 10))
    // The bottom toolbar can cover the button's middle while its edge is still hittable.
    app.swipeUp()
    app.buttons["Show in Calendar"].tap()
    let calendar = XCUIApplication(bundleIdentifier: "com.apple.mobilecal")
    XCTAssertTrue(calendar.wait(for: .runningForeground, timeout: 15))
    let news = calendar.buttons["Continue"].firstMatch
    if news.waitForExistence(timeout: 5) { news.tap() }
    // iPad shows the title again in the details beside the day.
    let event = calendar.buttons.matching(identifier: "event-shown:Q4 roadmap review")
    XCTAssertTrue(event.firstMatch.waitForExistence(timeout: 15))
    XCTAssertEqual(event.count, 1)
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "Moved in Calendar"
    capture.lifetime = .keepAlways
    add(capture)
    // iPad has the details open, and another tap closes them.
    let delete = calendar.buttons["Delete Event"]
    if !delete.exists { event.firstMatch.tap() }
    let date = ".*(7 Nov|Nov(ember)? 7).*"
    let day = calendar.staticTexts.matching(
      NSPredicate(format: "value MATCHES %@ OR label MATCHES %@", date, date))
    XCTAssertTrue(day.firstMatch.waitForExistence(timeout: 10))

    // Deleted there, the event does not come back.
    delete.tap()
    let sure = calendar.buttons["delete-alert-button"].firstMatch
    XCTAssertTrue(sure.waitForExistence(timeout: 5))
    sure.tap()
    XCTAssertTrue(sure.waitForNonExistence(timeout: 10))
    app.activate()
    XCTAssertTrue(status("You deleted this event").waitForExistence(timeout: 10))
    XCTAssertTrue(offer.exists)
  }

  /// #1280: a refusal in the system's alert adds nothing and leaves the response as it was.
  @MainActor func testSaysWhenCalendarAccessIsRefused() throws {
    continueAfterFailure = false
    let (app, offer) = openInvitation()
    defer { app.terminate() }
    offer.tap()
    let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    answer(alert, "Don’t Allow")
    XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Add"].exists)
    XCTAssertTrue(app.buttons["Accept"].exists)
  }
}
