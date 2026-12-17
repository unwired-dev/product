import CryptoKit
import CoreFoundation
import UIKit
import XCTest

// Synthetic completion proxy: reject failed writes and unfinished saves/syncs at each action.
// Optimistic rows and the encrypted cache alone cannot prove that Gmail accepted a change.
private func assertGmailActionsSettled(_ app: XCUIApplication) {
  let unconfirmed = app.staticTexts.matching(
    NSPredicate(
      format: "label MATCHES %@",
      "(?s).*(Gmail could not|Gmail has not confirmed|Gmail needs your permission|"
        + "waits? for Gmail|Organizing mail waits).*"))
  XCTAssertFalse(unconfirmed.firstMatch.waitForExistence(timeout: 5))
  let unfinished = app.staticTexts.matching(
    NSPredicate(
      format: "label CONTAINS %@ OR label CONTAINS %@",
      "Saving the change on this device", "Checking Gmail"))
  XCTAssertTrue(unfinished.firstMatch.waitForNonExistence(timeout: 10))
  XCTAssertFalse(unconfirmed.firstMatch.exists)
}

// Keeps a screenshot named with the runner's appearance, for comparison with the Light and Dark
// frames.
private func attachScreen(
  _ name: String, of source: any XCUIScreenshotProviding, to test: XCTestCase
) {
  let appearance = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE", default: ""]
  let shot = XCTAttachment(screenshot: source.screenshot())
  shot.name = "\(name) (\(appearance))"
  shot.lifetime = .keepAlways
  test.add(shot)
}

// #1873: on iPad, XCTest's count of the app's running animations can stay above zero after a
// keyboard or text-selection change, so every later action waits a minute for animations to end.
// Once that wait runs out for an app process, later waits for the same process skip the animations
// and still wait for its main run loop to idle.
private var leakedAnimations = Set<Int32>()
private var measuringDeviceAction = false
private let waitPastLeakedAnimations: Void = {
  let selector = NSSelectorFromString(
    "waitForQuiescenceIncludingAnimationsIdle:usingActivity:isPreEvent:")
  guard let process = NSClassFromString("XCUIApplicationProcess"),
    let method = class_getInstanceMethod(process, selector)
  else { return }
  typealias Wait = @convention(c) (NSObject, Selector, Bool, Bool, Bool) -> Void
  let wait = unsafeBitCast(method_getImplementation(method), to: Wait.self)
  typealias Replacement = @convention(block) (NSObject, Bool, Bool, Bool) -> Void
  let replacement: Replacement = { process, animations, activity, preEvent in
    // During the device benchmark the rendered result ends the sample. Waiting for all
    // animations after the event adds about a second on launch, even for a ready list.
    if measuringDeviceAction && !preEvent { return }
    let pid = process.value(forKey: "processID") as? Int32 ?? 0
    wait(process, selector, animations && !leakedAnimations.contains(pid), activity, preEvent)
    if animations && process.value(forKey: "animationsHaveFinished") as? Bool == false {
      leakedAnimations.insert(pid)
    }
  }
  method_setImplementation(method, imp_implementationWithBlock(replacement))
}()

final class InboxTests: XCTestCase {
  override static func setUp() {
    super.setUp()
    _ = waitPastLeakedAnimations
  }

  // A new Product Account connects the synthetic Gmail mailbox and confirms its Recovery Key.
  private func connectGmail(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["Connect your mail"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.staticTexts["Gmail connected"].exists)
    // A new Product Account presents its Recovery Key until setup is confirmed.
    let recoveryKey = app.staticTexts["recovery-key"]
    XCTAssertTrue(recoveryKey.waitForExistence(timeout: 15))
    let presented = recoveryKey.label
    XCTAssertEqual(presented.count, 64)
    // #2070: the step's white Confirm stays disabled until a character is entered.
    XCTAssertFalse(app.buttons["Confirm Recovery Key"].isEnabled)
    // The key lies below the mailbox choices and Mail Assistance settings.
    for _ in 0..<5 where !recoveryKey.isHittable { app.swipeUp() }
    attachScreen("Recovery Key", of: app, to: self)
    app.terminate()
    app.launch()
    waitWithoutWelcome(for: app.staticTexts["Connect your mail"], in: app)
    // Relaunch keeps the device-held keys; nothing is regenerated.
    XCTAssertEqual(app.staticTexts["recovery-key"].label, presented)
    app.buttons["Choose Another Google Mailbox"].tap()
    // Pending setup opens Settings on Account & Devices.
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "other@example.invalid"))
        .firstMatch.exists)
    let entry = app.textFields["Last four characters"]
    enter(String(presented.suffix(4)), into: entry, in: app)
    app.buttons["Confirm Recovery Key"].tap()
  }

  // #1441: the Sync Status Capsule while the Gmail history downloads (Progress), after its next
  // page fails (Attention) and once Try Again downloads the rest (hidden). #1442: tapping it opens
  // the per-account details, a sheet on iPhone and a popover on iPad.
  private func syncStatusJourney(_ app: XCUIApplication) throws {
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 20))
    let progress = app.buttons
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Updating 1 account")).firstMatch
    XCTAssertTrue(progress.waitForExistence(timeout: 30))
    XCTAssertGreaterThanOrEqual(settledFrame(of: progress).height, 44)
    try audit(app, "Sync Status Progress")
    // #3263: once the audit's text sizes return, the Command Palette hint keeps its Dismiss on
    // screen.
    if UIDevice.current.userInterfaceIdiom == .phone {
      let dismiss = app.buttons["Dismiss hint"]
      XCTAssertTrue(dismiss.waitForExistence(timeout: 10))
      XCTAssertLessThanOrEqual(dismiss.frame.maxX, app.windows.firstMatch.frame.maxX)
    }
    progress.tap()
    let title = app.staticTexts["Sync Status"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    // The row's status and its bar are one element.
    XCTAssertTrue(
      app.otherElements.matching(
        NSPredicate(format: "label BEGINSWITH %@", "Downloading history ·")
      )
      .firstMatch.waitForExistence(timeout: 10))
    try audit(app, "Sync Status Details Progress")
    let done = app.buttons["Done"]
    if done.exists {
      // #3077: the sheet's own drag, released early from a system button, fires nothing.
      swipeReleasedEarly(from: done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
      XCTAssertFalse(
        title.waitForNonExistence(timeout: 3), "Done closed the details at a swipe released early")
      done.tap()
    } else {
      // The popover opens above its capsule.
      XCTAssertLessThanOrEqual(title.frame.maxY, progress.frame.minY)
      // The popover closes with a tap outside it. Under load the first tap after the audit is
      // sometimes lost, so one more follows if it stays open.
      app.otherElements["PopoverDismissRegion"].tap()
      if !title.waitForNonExistence(timeout: 5) { app.otherElements["PopoverDismissRegion"].tap() }
    }
    XCTAssertTrue(title.waitForNonExistence(timeout: 10))
    let attention = app.buttons["1 account needs attention"]
    XCTAssertTrue(attention.waitForExistence(timeout: 180))
    try audit(app, "Sync Status Attention")
    attention.tap()
    let tryAgain = app.buttons
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Try Again for Gmail")).firstMatch
    XCTAssertTrue(tryAgain.waitForExistence(timeout: 10))
    if !done.exists {
      XCTAssertLessThanOrEqual(tryAgain.frame.maxY, attention.frame.minY)
    }
    try audit(app, "Sync Status Details Attention")
    if done.exists {
      // A retry verifies the mailbox first, so wait as long as the tap below may take.
      swipeReleasedEarly(
        from: tryAgain.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
      XCTAssertFalse(
        attention.waitForNonExistence(timeout: 30), "Try Again fired at a swipe released early")
    }
    // The connection's own Try Again downloads the rest, and the details close with the capsule.
    tryAgain.tap()
    XCTAssertTrue(attention.waitForNonExistence(timeout: 30))
    XCTAssertTrue(progress.waitForNonExistence(timeout: 30))
    XCTAssertTrue(title.waitForNonExistence(timeout: 30))
  }

  // #2488: a timed Gmail usage limit keeps mail visible and disables early retry in Sync Status.
  private func pausedSyncStatusJourney(_ app: XCUIApplication) throws {
    // The mock's fixed retry time.
    let retryAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-07-02T12:20:00Z"))
    let zone = TimeZone.current
    XCTAssertNotEqual(zone.secondsFromGMT(for: retryAt), 0, "Use a non-UTC simulator time zone")
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.timeZone = zone
    formatter.timeStyle = .short
    // Foundation and Intl can use different spaces before AM or PM.
    func normalized(_ label: String) -> String {
      label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let retryTime = normalized(formatter.string(from: retryAt))

    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 20))
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    if !phone {
      rotate(app, to: .landscapeLeft)
      rowan.tap()
      XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    }
    let paused = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Gmail paused")
    ).firstMatch
    XCTAssertTrue(paused.waitForExistence(timeout: 30))
    let capsuleLabel = paused.label
    print("Expected retry time \(retryTime) in \(zone.identifier). Capsule shows \(capsuleLabel).")
    XCTAssertEqual(normalized(capsuleLabel), "Gmail paused, until \(retryTime)")
    XCTAssertTrue(paused.isHittable)
    let capsuleTop = paused.frame.minY
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let source: any XCUIScreenshotProviding = phone ? app : XCUIScreen.main
    attachScreen("Gmail paused", of: source, to: self)
    paused.tap()
    let title = app.staticTexts["Sync Status"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    let available = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Available at ")
    ).firstMatch
    XCTAssertTrue(available.exists)
    let availableLabel = available.label
    print("Sync Status shows \(availableLabel).")
    XCTAssertEqual(normalized(availableLabel), "Available at \(retryTime)")
    let tryAgain = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Try Again for Gmail")
    ).firstMatch
    XCTAssertTrue(tryAgain.exists)
    XCTAssertFalse(tryAgain.isEnabled)
    if !phone {
      XCTAssertLessThanOrEqual(title.frame.maxY, capsuleTop)
    }
    let presentation = phone ? "sheet" : "popover"
    attachScreen("Paused Sync Status \(presentation)", of: source, to: self)
  }

  private func registrationJourney(_ app: XCUIApplication) throws {
    connectGmail(app)
    // Confirmed setup opens the synchronized Gmail Inbox, listed over two Gmail pages.
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 20))
    XCTAssertTrue(
      app.buttons["test@example.invalid. Welcome to your synthetic Inbox"].waitForExistence(
        timeout: 15))
    XCTAssertFalse(app.staticTexts["recovery-key"].exists)
    rowan.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    blockSenderJourney(app)
    blockDomainJourney(app)
    blockedSendersJourney(app)
    blockingLargestTextJourney(app)
    pinJourney(app)
    // The opened body arrives from Gmail as text; its image is not loaded.
    XCTAssertTrue(
      text("Images in this message are not loaded.", in: app).waitForExistence(timeout: 15))
    // The sanitized HTML renders inside the isolated WebKit view.
    XCTAssertTrue(
      app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "seed order"))
        .firstMatch.waitForExistence(timeout: 15))
    let bodyLink = app.descendants(matching: .any)
      .matching(identifier: "message-link-control")
      .matching(NSPredicate(format: "label == %@", "garden plan")).firstMatch
    XCTAssertTrue(bodyLink.waitForExistence(timeout: 10))
    // #2155: a link asks in the system alert, which shows its full destination. One whose text
    // shows another address lists its warnings and offers Copy Link and Proceed instead.
    func ask(_ link: XCUIElement, title: String, destination: String, buttons: [String]) {
      link.tap()
      let alert = app.alerts[title]
      XCTAssertTrue(alert.waitForExistence(timeout: 10))
      XCTAssertTrue(
        alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", destination))
          .firstMatch.exists)
      XCTAssertEqual(Set(alert.buttons.allElementsBoundByIndex.map(\.label)), Set(buttons))
      alert.buttons["Cancel"].tap()
      XCTAssertTrue(alert.waitForNonExistence(timeout: 10))
    }
    ask(
      bodyLink, title: "Open this link in your browser?",
      destination: "https://example.invalid/garden", buttons: ["Open Link", "Cancel"])
    ask(
      app.descendants(matching: .any).matching(identifier: "message-link-control")
        .matching(NSPredicate(format: "label == %@", "https://garden.example.invalid/order"))
        .firstMatch,
      title: "This link may not be what it seems",
      destination: "https://seeds.example.invalid/order",
      buttons: ["Cancel", "Copy Link", "Proceed"])
    // #3161: a listed link is a system button read as a link. A long press opens its menu without
    // following it, and the menu's Open Link asks for the same confirmation.
    attachScreen("Link list", of: app, to: self)
    XCTAssertEqual(bodyLink.elementType, .link)
    bodyLink.press(forDuration: 1.2)
    let openLink = app.buttons["Open Link"]
    XCTAssertTrue(openLink.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Copy Link"].exists)
    XCTAssertFalse(app.alerts.firstMatch.exists, "A long press followed the link")
    attachScreen("Link menu", of: app, to: self)
    openLink.tap()
    let confirmation = app.alerts["Open this link in your browser?"]
    XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
    confirmation.buttons["Cancel"].tap()
    XCTAssertTrue(confirmation.waitForNonExistence(timeout: 10))
    verifyRichBodyCanvas(app)
    // #966: a tap on the body closes an open menu or sheet without following the link. iPhone's
    // More lists only Message Zoom… (#3105): its Reply sheet offers the actions and opens Gmail's
    // labels in a system sheet (#2781), whose dimmed top half the tap lands on, as the link can lie
    // under the sheet.
    let bodyText = app.webViews.links["garden plan"].firstMatch
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    // The labels sheet's title reaches XCTest as a text inside a text of the same label.
    let labels = app.staticTexts["Labels"].firstMatch
    // iPad's More is the system menu, titled as the row menu names its actions.
    let panelItem = phone ? labels : app.buttons["Mark as Unread"]
    if phone {
      XCTAssertTrue(app.buttons["More"].exists)
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
      app.buttons["Labels"].tap()
    } else {
      app.buttons["More"].tap()
    }
    XCTAssertTrue(panelItem.waitForExistence(timeout: 5))
    (phone ? app : bodyText as XCUIElement)
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: phone ? 0.2 : 0.5)).tap()
    XCTAssertTrue(panelItem.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.alerts["Open this link in your browser?"].waitForExistence(timeout: 5))
    // Organizing goes through the packaged native Gmail modify: a star from the Command Palette,
    // the only place that offers it (#2084), then an archive and Undo.
    let query = app.textFields["Type a command"]
    let subject = app.staticTexts["Garden plans for spring"].firstMatch
    openPalette(app, header: subject)
    waitForFocus(query)
    submit("Star", into: query, in: app)
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    assertGmailActionsSettled(app)
    // The palette then offers to remove it.
    openPalette(app, header: subject)
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Remove Star")).firstMatch
        .waitForExistence(timeout: 10))
    app.buttons["Cancel"].tap()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    // The row carries no star marker; opening it read it.
    let starred = app.buttons["Rowan Hale. Garden plans for spring"]
    if phone {
      // #972: labels a downward swipe closed leave no stale panel behind the Reply sheet.
      let spam = app.buttons.matching(NSPredicate(format: "label == %@", "Move to Spam"))
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
      app.buttons["Labels"].tap()
      XCTAssertTrue(labels.waitForExistence(timeout: 5))
      let header = labels.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      header.press(
        forDuration: 0.1, thenDragTo: header.withOffset(CGVector(dx: 0, dy: 400)),
        withVelocity: .fast, thenHoldForDuration: 0)
      XCTAssertTrue(labels.waitForNonExistence(timeout: 5))
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
      XCTAssertFalse(labels.exists)
      XCTAssertEqual(spam.count, 1)
      let sheet = XCTAttachment(screenshot: app.screenshot())
      sheet.name = "Reply sheet without More"
      sheet.lifetime = .keepAlways
      add(sheet)
      app.buttons["Close"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForNonExistence(timeout: 5))
      XCTAssertFalse(spam.firstMatch.exists)
      // #1118: the system sheet reopens, and a downward swipe closes it too.
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
      // An element swipe is too short to dismiss; drag most of the way down the screen.
      let grab = app.buttons["Reply All"].coordinate(
        withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      grab.press(
        forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: 400)),
        withVelocity: .fast, thenHoldForDuration: 0)
      XCTAssertTrue(app.buttons["Reply All"].waitForNonExistence(timeout: 5))
      // Swiping must also retire React's presented state so Reply can open it again.
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
      app.buttons["Close"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForNonExistence(timeout: 5))
    }
    // #2662: Move to Spam from the reader, then Undo. iPad's More lists it after the read state;
    // iPhone's Reply sheet lists it with the actions that move the message.
    if phone {
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
    } else {
      app.buttons["More"].tap()
    }
    let moveToSpam = app.buttons["Move to Spam"].firstMatch
    XCTAssertTrue(moveToSpam.waitForExistence(timeout: 5))
    let spamMenu = XCTAttachment(screenshot: app.screenshot())
    spamMenu.name = phone ? "Reply sheet with Move to Spam" : "More menu with Move to Spam"
    spamMenu.lifetime = .keepAlways
    add(spamMenu)
    moveToSpam.tap()
    XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
    XCTAssertTrue(text("Reported as spam", in: app).exists)
    assertGmailActionsSettled(app)
    // The message left the Inbox, which closes the reader. Its row may read as unread here.
    let row = app.buttons.matching(
      NSPredicate(format: "label ENDSWITH %@", "Rowan Hale. Garden plans for spring")
    ).firstMatch
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Reply"].waitForNonExistence(timeout: 10))
    app.buttons["Undo"].tap()
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    assertGmailActionsSettled(app)
    // Opening it again reads it.
    row.tap()
    XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 10))
    app.buttons["Archive"].tap()
    XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
    assertGmailActionsSettled(app)
    XCTAssertTrue(app.buttons["Undo"].exists)
    XCTAssertFalse(starred.exists)
    // #3141: the outcome and its Undo are the glass toast above the search bar.
    XCTAssertTrue(text("Archived", in: app).exists)
    attachScreen("Archive Undo toast", of: app, to: self)
    app.buttons["Undo"].tap()
    XCTAssertTrue(starred.waitForExistence(timeout: 15))
    assertGmailActionsSettled(app)
    XCTAssertTrue(starred.exists)
    let inbox = XCTAttachment(screenshot: app.screenshot())
    inbox.name = "Synchronized Gmail Inbox"
    inbox.lifetime = .keepAlways
    add(inbox)
    app.terminate()
    app.launch()
    // Relaunch reopens the encrypted cache, then setup stays reachable from the Inbox.
    waitWithoutWelcome(for: starred, in: app)
    openAccount(app)
    openSettings("Account & Devices", in: app)
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["Sync is on"].exists)
    // The mailbox descriptor is read back and decrypted from Product Sync after relaunch.
    XCTAssertTrue(
      app.staticTexts["Encrypted mailbox list: other@example.invalid."].waitForExistence(
        timeout: 15))
    XCTAssertFalse(app.staticTexts["recovery-key"].exists)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Resumed Gmail registration"
    shot.lifetime = .keepAlways
    add(shot)
    appearanceJourney(app)
  }

  // #2210: Settings › Appearance turns the app Light or Dark, and System follows the device; List
  // density's Compact wraps a subject that Comfortable cuts short. Both are kept across relaunch.
  private func appearanceJourney(_ app: XCUIApplication) {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let welcome = app.buttons
      .matching(NSPredicate(format: "label CONTAINS %@", "Welcome to your synthetic Inbox"))
      .firstMatch
    func attach(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    // Each cell of a capture scaled down to 8 by 8 pixels, so the sidebar, list and reader on iPad
    // each have to follow the appearance.
    func cells() -> [Bool] {
      guard let image = XCUIScreen.main.screenshot().image.cgImage else { return [] }
      var rgba = [UInt8](repeating: 0, count: 8 * 8 * 4)
      rgba.withUnsafeMutableBytes { bytes in
        CGContext(
          data: bytes.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
      }
      return stride(from: 0, to: rgba.count, by: 4).map {
        Int(rgba[$0]) + Int(rgba[$0 + 1]) + Int(rgba[$0 + 2]) < 3 * 128
      }
    }
    func expect(dark expected: Bool) {
      waitUntil(
        {
          let dark = cells()
          return !dark.isEmpty && !dark.contains(!expected)
        }, timeout: 10)
    }
    // Each row is a system button; the chosen one carries the selected trait (#3154).
    func row(_ name: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }
    func checked(_ name: String) {
      waitUntil({ row(name).isSelected }, timeout: 10)
    }
    func choose(_ name: String) {
      row(name).tap()
      checked(name)
    }
    // iPad opens Settings from its sidebar: after the Command Palette's software keyboard showed
    // with the device and the app in different appearances, XCUITest never saw the app idle again.
    func openAppearance() {
      if phone {
        openAccount(app)
      } else {
        showSidebar(app)
        app.buttons["Settings"].firstMatch.tap()
      }
      openSettings("Appearance", in: app)
    }
    func closeSettings() {
      let back = app.navigationBars.buttons["BackButton"]
      if phone && back.exists { back.tap() }
      let exit = app.buttons[settingsExit]
      XCTAssertTrue(exit.waitForExistence(timeout: 10))
      exit.tap()
      XCTAssertTrue(welcome.waitForExistence(timeout: 15))
    }
    let runner =
      ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE"] == "light"
      ? XCUIDevice.Appearance.light : .dark

    // System and Comfortable are the defaults.
    closeSettings()
    expect(dark: runner == .dark)
    let comfortable = settledFrame(of: welcome).height
    // System follows a later change of the device's appearance, in the Inbox and Settings.
    XCUIDevice.shared.appearance = .light
    expect(dark: false)
    attach("Inbox · System, device Light")
    XCUIDevice.shared.appearance = .dark
    expect(dark: true)
    attach("Inbox · System, device Dark")
    openAppearance()
    XCTAssertTrue(row("System").waitForExistence(timeout: 10))
    checked("System")
    checked("Comfortable")
    XCTAssertTrue(
      text(
        "System follows iOS. Increase Contrast and Reduce Transparency apply in every choice.",
        in: app
      ).exists)
    XCTAssertTrue(text("Compact shows one preview line. Rows grow with Text Size.", in: app).exists)
    attach("Settings › Appearance")
    XCUIDevice.shared.appearance = .light
    expect(dark: false)
    attach("Settings › Appearance · System, device Light")
    XCUIDevice.shared.appearance = .dark
    expect(dark: true)
    attach("Settings › Appearance · System, device Dark")
    // Light and Dark hold against the opposite device appearance, in Settings and the Inbox.
    choose("Light")
    expect(dark: false)
    attach("Settings › Appearance · Light")
    choose("Compact")
    closeSettings()
    expect(dark: false)
    // The fixture's subject fits one line on iPhone, where Compact's row keeps its height.
    let compact = settledFrame(of: welcome).height
    if phone {
      XCTAssertEqual(compact, comfortable, accuracy: 0.5)
    } else {
      XCTAssertGreaterThan(compact, comfortable, "Compact does not wrap the subject")
    }
    attach("Compact Inbox · Light")
    XCUIDevice.shared.appearance = .light
    openAppearance()
    choose("Dark")
    expect(dark: true)
    attach("Settings › Appearance · Dark")
    closeSettings()
    expect(dark: true)
    attach("Compact Inbox · Dark")

    app.terminate()
    app.launch()
    XCTAssertTrue(welcome.waitForExistence(timeout: 20))
    expect(dark: true)
    // iPad Portrait opens with Mailboxes hidden (#2376); beside them the list is as narrow as before
    // the relaunch.
    if !phone { showSidebar(app) }
    XCTAssertEqual(settledFrame(of: welcome).height, compact, accuracy: 0.5)
    attach("Compact Inbox after relaunch · Dark")
    openAppearance()
    checked("Dark")
    checked("Compact")
    attach("Settings › Appearance after relaunch")
    XCUIDevice.shared.appearance = runner
    choose("System")
    choose("Comfortable")
    expect(dark: runner == .dark)
    attach("Settings › Appearance · System and Comfortable")
    closeSettings()
    expect(dark: runner == .dark)
    XCTAssertEqual(settledFrame(of: welcome).height, comfortable, accuracy: 0.5)
    attach("Comfortable Inbox")
  }

  // #2166: a long press on the reader's sender opens its menu, whose Block Sender… asks in the
  // system alert. Block Sender blocks the exact address and leaves the open message in place.
  private func blockSenderJourney(_ app: XCUIApplication) {
    let sender = header("rowan@example.invalid", in: app)
    // The header's menu host is never hittable, so the press goes to its place.
    sender.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
    let item = app.buttons["Block Sender…"]
    XCTAssertTrue(item.waitForExistence(timeout: 10))
    item.tap()
    let alert = app.alerts["Block rowan@example.invalid?"]
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    XCTAssertEqual(
      Set(alert.buttons.allElementsBoundByIndex.map(\.label)), ["Cancel", "Block Sender"])
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Block Sender alert"
    shot.lifetime = .keepAlways
    add(shot)
    alert.buttons["Block Sender"].tap()
    XCTAssertTrue(alert.waitForNonExistence(timeout: 10))
    XCTAssertTrue(sender.exists)
  }

  // #2816: the sender's menu offers Block Domain… under Block Sender…; its sheet offers the exact
  // domain with its subdomains, and Block stores it and closes the sheet.
  private func blockDomainJourney(_ app: XCUIApplication) {
    let sender = header("rowan@example.invalid", in: app)
    sender.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
    let item = app.buttons["Block Domain…"]
    XCTAssertTrue(item.waitForExistence(timeout: 10))
    attachScreen("Sender menu with Block Domain", of: app, to: self)
    item.tap()
    let title = app.staticTexts["Block example.invalid"]
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    XCTAssertTrue(text("Blocks @example.invalid and every subdomain", in: app).exists)
    attachScreen("Block Domain sheet", of: app, to: self)
    // #3155: the choices are system buttons, the chosen one selected. A swipe released early from
    // one leaves the choice; a tap chooses it.
    let subdomains = app.buttons["example.invalid and its subdomains"]
    let only = app.buttons["example.invalid only"]
    XCTAssertTrue(subdomains.isSelected)
    XCTAssertFalse(only.isSelected)
    _ = settledFrame(of: only)
    swipeReleasedEarly(from: only.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    _ = settledFrame(of: only)
    XCTAssertTrue(title.exists, "A swipe released early closed the Block Domain sheet")
    XCTAssertFalse(only.isSelected, "A swipe released early chose example.invalid only")
    only.tap()
    XCTAssertTrue(text("Blocks @example.invalid only", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(only.isSelected)
    XCTAssertFalse(subdomains.isSelected)
    attachScreen("Block Domain sheet with the domain only", of: app, to: self)
    subdomains.tap()
    XCTAssertTrue(
      text("Blocks @example.invalid and every subdomain", in: app).waitForExistence(timeout: 5))
    app.buttons["Block example.invalid"].tap()
    XCTAssertTrue(title.waitForNonExistence(timeout: 10))
    XCTAssertTrue(sender.exists)
  }

  // #3301: at the largest text size, and on iPad in either orientation, every part of the Block
  // Domain sheet scrolls into view above Cancel and Block, which stay in the window, and Block
  // blocks the domain. Settings › Blocked Senders keeps the domain and the address in the window,
  // and a swipe's Delete unblocks each there. The journey then relaunches at the default size and
  // reopens the message.
  private func blockingLargestTextJourney(_ app: XCUIApplication) {
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let arguments = app.launchArguments
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    let window = app.windows.firstMatch
    // A frame wholly inside the window; isHittable alone misses an element beyond the sheet's edge.
    func inWindow(_ element: XCUIElement, _ name: String) {
      XCTAssertTrue(element.exists, "\(name) is missing")
      XCTAssertTrue(
        window.frame.insetBy(dx: -0.5, dy: -0.5).contains(element.frame),
        "\(name) at \(element.frame) leaves the window \(window.frame)")
    }
    let row = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Rowan Hale. Garden plans for spring")
    ).firstMatch
    let sender = header("rowan@example.invalid", in: app)
    func reopen() {
      app.terminate()
      app.launch()
      // The first relaunch comes seconds after the reader opened, which can beat saving its place
      // (#3406), and the last comes from Settings, so iPhone shows the restored reader or the list
      // (#3407).
      waitWithoutWelcome(for: row, sender, in: app)
      if sender.exists { leaveRestoredReader(sender, in: app) }
      waitWithoutWelcome(for: row, in: app)
      for _ in 0..<5 where !row.isHittable { app.swipeDown() }
      row.tap()
      XCTAssertTrue(sender.waitForExistence(timeout: 10))
    }
    func rotate(_ orientation: UIDeviceOrientation) {
      XCUIDevice.shared.orientation = orientation
      waitUntil { (window.frame.width > window.frame.height) == orientation.isLandscape }
    }
    reopen()
    let orientations: [(UIDeviceOrientation, String)] =
      pad ? [(.portrait, "Portrait"), (.landscapeLeft, "Landscape")] : [(.portrait, "")]
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let screen: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
    for (orientation, name) in orientations {
      rotate(orientation)
      XCTAssertTrue(sender.waitForExistence(timeout: 10))
      sender.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
      let item = app.buttons["Block Domain…"]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      let title = app.staticTexts["Block example.invalid"].firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 10))
      let cancel = app.buttons["Cancel"].firstMatch
      let block = app.buttons["Block example.invalid"].firstMatch
      _ = settledFrame(of: block)
      attachScreen("Block Domain sheet at the largest text size \(name)", of: screen, to: self)
      inWindow(title, "The title")
      inWindow(cancel, "Cancel")
      inWindow(block, "Block")
      XCTAssertTrue(cancel.isHittable, "Cancel cannot be tapped")
      XCTAssertTrue(block.isHittable, "Block cannot be tapped")
      // Each part's foot scrolls into the form's view, which ends above the buttons; the footer
      // alone is taller than the view. A held drag of a third of the form moves it without
      // momentum, so every line between the feet passes through the view.
      let form = app.scrollViews.containing(
        NSPredicate(format: "label CONTAINS %@", "Nothing is reported as spam.")
      ).firstMatch
      let parts = [
        (text("From “Rowan Hale” <rowan@example.invalid>", in: app), "The sender"),
        (app.buttons["example.invalid and its subdomains"], "The first choice"),
        (app.buttons["example.invalid only"], "The second choice"),
        (text("Blocks @example.invalid and every subdomain", in: app), "The rule"),
        (text("Nothing is reported as spam.", in: app), "The footer"),
      ]
      for (part, label) in parts {
        func shown() -> Bool {
          part.frame.maxY >= form.frame.minY
            && part.frame.maxY <= min(form.frame.maxY, cancel.frame.minY) + 0.5
        }
        for _ in 0..<20 where !shown() {
          form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(
            forDuration: 0.1,
            thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.37)),
            withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        _ = settledFrame(of: part)
        XCTAssertTrue(shown(), "\(label) at \(part.frame) cannot be scrolled above Cancel")
      }
      inWindow(block, "Block after scrolling")
      attachScreen(
        "Block Domain sheet's footer at the largest text size \(name)", of: screen, to: self)
      // Cancel closes the sheet; Block, in the last orientation, blocks the domain.
      (orientation == orientations.last!.0 ? block : cancel).tap()
      XCTAssertTrue(title.waitForNonExistence(timeout: 10))
    }
    blockSenderJourney(app)
    openAccount(app)
    openSettings("Blocked Senders", in: app)
    let domain = app.cells.containing(NSPredicate(format: "label == %@", "example.invalid"))
      .firstMatch
    let address = app.cells.containing(
      NSPredicate(format: "label == %@", "rowan@example.invalid")
    ).firstMatch
    for (orientation, name) in orientations {
      rotate(orientation)
      XCTAssertTrue(domain.waitForExistence(timeout: 15))
      _ = settledFrame(of: domain)
      inWindow(domain, "The domain row")
      inWindow(text("With subdomains", in: app), "The domain's choices")
      attachScreen("Blocked Senders at the largest text size \(name)", of: screen, to: self)
      for _ in 0..<5 where !address.isHittable { domain.swipeUp() }
      inWindow(address, "The address row")
    }
    for unblocked in [domain, address] {
      for _ in 0..<5 where !unblocked.isHittable { app.swipeDown() }
      unblocked.swipeLeft()
      let delete = app.buttons["Delete"].firstMatch
      XCTAssertTrue(delete.waitForExistence(timeout: 5))
      delete.tap()
      XCTAssertTrue(unblocked.waitForNonExistence(timeout: 10))
    }
    XCTAssertTrue(text("No Blocked Senders.", in: app).waitForExistence(timeout: 15))
    rotate(.portrait)
    app.launchArguments = arguments
    reopen()
  }

  // #2343: Pin pins the open message's Thread from the toolbar's last group on iPad and from the
  // Reply sheet on iPhone. The row keeps its marker after a relaunch, and the reopened reader's
  // Unpin removes it.
  private func pinJourney(_ app: XCUIApplication) {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let choose = { (name: String) -> XCUIElement in
      if phone {
        app.buttons["Reply"].tap()
        XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 5))
      }
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      return item
    }
    // The Reply sheet closes before its choice runs.
    let sheetClosed = {
      if phone { XCTAssertTrue(app.buttons["Reply All"].waitForNonExistence(timeout: 5)) }
    }
    let row = "Rowan Hale. Garden plans for spring"
    choose("Pin").tap()
    sheetClosed()
    _ = choose("Unpin")
    attachScreen("Pinned Thread", of: app, to: self)
    app.terminate()
    app.launch()
    let pinned = app.buttons["\(row). Pinned"]
    leaveRestoredReader(header("rowan@example.invalid", in: app), in: app)
    waitWithoutWelcome(for: pinned, in: app)
    attachScreen("Pinned row after relaunch", of: app, to: self)
    pinned.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    choose("Unpin").tap()
    sheetClosed()
    // iPad lists the row beside the reader; iPhone's Reply sheet offers Pin again.
    if phone {
      _ = choose("Pin")
      app.buttons["Close"].tap()
      sheetClosed()
    } else {
      XCTAssertTrue(app.buttons[row].waitForExistence(timeout: 10))
    }
  }

  // #2166 and #2816: Settings › Blocked Senders lists the domain, then the address; Edit switches
  // the list's edit mode, and a swipe's Delete unblocks each, then the journey reopens the message.
  private func blockedSendersJourney(_ app: XCUIApplication) {
    openAccount(app)
    openSettings("Blocked Senders", in: app)
    let row = app.cells.containing(NSPredicate(format: "label == %@", "rowan@example.invalid"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " · 0 since")).firstMatch
        .exists)
    let listed = XCTAttachment(screenshot: app.screenshot())
    listed.name = "Blocked Senders"
    listed.lifetime = .keepAlways
    add(listed)
    app.buttons["Edit"].firstMatch.tap()
    let done = app.buttons["Done"].firstMatch
    XCTAssertTrue(done.waitForExistence(timeout: 5))
    let editing = XCTAttachment(screenshot: app.screenshot())
    editing.name = "Blocked Senders editing"
    editing.lifetime = .keepAlways
    add(editing)
    done.tap()
    XCTAssertTrue(app.buttons["Edit"].firstMatch.waitForExistence(timeout: 5))
    // Domains come before Addresses; a swipe's Delete unblocks each.
    let domain = app.cells.containing(NSPredicate(format: "label == %@", "example.invalid"))
      .firstMatch
    XCTAssertTrue(domain.exists)
    XCTAssertTrue(text("With subdomains", in: app).exists)
    XCTAssertLessThan(domain.frame.minY, row.frame.minY)
    for unblocked in [domain, row] {
      unblocked.swipeLeft()
      let delete = app.buttons["Delete"].firstMatch
      XCTAssertTrue(delete.waitForExistence(timeout: 5))
      delete.tap()
      XCTAssertTrue(unblocked.waitForNonExistence(timeout: 10))
    }
    XCTAssertTrue(
      text("No Blocked Senders. Block one from the sender’s name in a message.", in: app)
        .waitForExistence(timeout: 15))
    // The list's bar offers Edit alone, so iPhone leaves from the list of destinations.
    let back = app.navigationBars.buttons["BackButton"]
    if UIDevice.current.userInterfaceIdiom == .phone && back.exists { back.tap() }
    let exit = app.buttons[settingsExit]
    XCTAssertTrue(exit.waitForExistence(timeout: 10))
    exit.tap()
    // iPad's Back to Mail returns to the open message; iPhone reopens it from the Inbox.
    let sender = header("rowan@example.invalid", in: app)
    if !sender.waitForExistence(timeout: 5) {
      app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Rowan Hale. Garden plans for spring")
      ).firstMatch.tap()
    }
    XCTAssertTrue(sender.waitForExistence(timeout: 10))
  }

  // Apple identifies the Product Account; each mailbox needs its own grant. Microsoft mail can be
  // the first one, without Gmail; Gmail is added beside it with a Google grant.
  private func appleRegistrationJourney(_ app: XCUIApplication) throws {
    // On iPhone, Welcome's Privacy page shows the system navigation bar, whose Back returns to
    // Welcome, also after reopening it.
    if UIDevice.current.userInterfaceIdiom == .phone {
      app.buttons["Privacy & Data"].tap()
      let privacy = app.navigationBars["Privacy & Data"]
      XCTAssertTrue(privacy.waitForExistence(timeout: 10))
      privacy.buttons["BackButton"].tap()
      XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
      app.buttons["Privacy & Data"].tap()
      XCTAssertTrue(privacy.waitForExistence(timeout: 10))
      privacy.buttons["BackButton"].tap()
      XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
    }
    app.buttons["Continue"].tap()
    verifyLanguagePreference(in: app)
    app.buttons["Sign in with Apple"].tap()
    XCTAssertTrue(app.staticTexts["Connect your mail"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.staticTexts["Gmail connected"].exists)
    let contact = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS %@", "relay@privaterelay.example.invalid")
    ).firstMatch
    XCTAssertTrue(contact.exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Connect your mail"].waitForExistence(timeout: 15))
    app.buttons["Microsoft 365 and Outlook"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(text("casey@example.invalid", in: app).exists)
    openSettings("Email Accounts", in: app)
    addMailbox("Gmail", in: app)
    XCTAssertTrue(text("other@example.invalid", in: app).waitForExistence(timeout: 15))
    if UIDevice.current.userInterfaceIdiom == .phone {
      openSettings("Privacy & Data", in: app)
      app.buttons["Error Reporting"].tap()
      let reporting = app.navigationBars["Error Reporting"]
      XCTAssertTrue(reporting.waitForExistence(timeout: 10))
      // Error Reporting pushes over Privacy in the same stack, whose system Back returns to it.
      reporting.buttons["BackButton"].tap()
      XCTAssertTrue(app.navigationBars["Privacy & Data"].waitForExistence(timeout: 10))
      XCTAssertFalse(reporting.exists)
    }
    openSettings("Account & Devices", in: app)
    // Confirmed setup opens the unified Inbox: the Microsoft message reads through packaged Graph
    // beside Gmail's.
    let entry = app.textFields["Last four characters"]
    enter(String(app.staticTexts["recovery-key"].label.suffix(4)), into: entry, in: app)
    app.buttons["Confirm Recovery Key"].tap()
    // The account page stays open until the person chooses the Inbox.
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 15))
    app.buttons[settingsExit].tap()
    // The unified Inbox names each message's mailbox.
    let jordan = app.buttons.matching(
      NSPredicate(
        format: "label CONTAINS %@", "Jordan Lee. Quarterly planning. In casey@example.invalid")
    ).firstMatch
    XCTAssertTrue(jordan.waitForExistence(timeout: 20))
    XCTAssertTrue(
      app.buttons.matching(
        NSPredicate(
          format: "label CONTAINS %@",
          "Rowan Hale. Garden plans for spring. In other@example.invalid")
      ).firstMatch.waitForExistence(timeout: 15))
    try profileSwitcherJourney(app)
    profileIsolationJourney(app)
    // iPhone's reader header summarizes the recipients where iPad shows the sender's address.
    let jordanHeader = header(
      UIDevice.current.userInterfaceIdiom == .pad
        ? "jordan@example.invalid" : "to casey@example.invalid", in: app)
    XCTAssertTrue(jordan.waitForExistence(timeout: 20))
    jordan.tap()
    XCTAssertTrue(jordanHeader.waitForExistence(timeout: 10))
    XCTAssertTrue(text("Agenda for Thursday.", in: app).waitForExistence(timeout: 15))
    verifyCompactReaderBack(app)
    if UIDevice.current.userInterfaceIdiom == .phone {
      // Landscape leaves little room above the keyboard; Search and its explanation stay reachable.
      XCUIDevice.shared.orientation = .landscapeLeft
      let landscape = NSPredicate { _, _ in
        app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
      }
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: landscape, object: app)], timeout: 5),
        .completed)
      app.buttons["Reply"].tap()
      let actions = app.scrollViews.containing(.button, identifier: "Reply All").firstMatch
      let move = actions.buttons["Move to…"]
      XCTAssertTrue(move.waitForExistence(timeout: 10))
      move.tap()
      XCTAssertTrue(
        app.staticTexts["Move this message to another folder."].waitForExistence(timeout: 10))
      let search = app.textFields["Search"]
      search.tap()
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
      for character in "missing folder" { search.typeText(String(character)) }
      let noMatch = text("No folders match your search.", in: app)
      XCTAssertTrue(noMatch.waitForExistence(timeout: 5))
      let folders = app.scrollViews.containing(
        .staticText, identifier: "No folders match your search."
      ).firstMatch
      XCTAssertGreaterThanOrEqual(folders.frame.height, 44)
      // Layout rounding can leave a flush note a fraction of a point past the list's edge.
      let shown = { folders.frame.insetBy(dx: 0, dy: -0.5).contains(noMatch.frame) }
      // A default swipe across a short viewport can become a tap-length gesture.
      for _ in 0..<5 where !shown() {
        folders.swipeUp(velocity: .slow)
        XCTAssertTrue(keyboard.exists)
      }
      XCTAssertTrue(shown())
      XCTAssertTrue(noMatch.isHittable)
      XCTAssertLessThanOrEqual(noMatch.frame.maxY, keyboard.frame.minY)
      XCTAssertLessThanOrEqual(search.frame.maxY, keyboard.frame.minY)
      let sheet = XCTAttachment(screenshot: app.screenshot())
      sheet.name = "Move sheet no-match search above the keyboard"
      sheet.lifetime = .keepAlways
      add(sheet)
      app.buttons["Close"].tap()
      XCTAssertTrue(
        app.staticTexts["Move this message to another folder."].waitForNonExistence(timeout: 5))
      XCUIDevice.shared.orientation = .portrait
      // #1074: Move is a system sheet; it reopens without the Reply sheet, a downward swipe closes
      // it, and it opens again afterwards.
      let caption = app.staticTexts["Move this message to another folder."].firstMatch
      app.buttons["Reply"].tap()
      XCTAssertTrue(move.waitForExistence(timeout: 10))
      move.tap()
      XCTAssertTrue(caption.waitForExistence(timeout: 10))
      XCTAssertFalse(app.buttons["Reply All"].exists)
      // An element swipe is too short to dismiss; drag most of the way down the screen.
      let grab = caption.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      grab.press(
        forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: 600)),
        withVelocity: .fast, thenHoldForDuration: 0)
      XCTAssertTrue(caption.waitForNonExistence(timeout: 5))
      app.buttons["Reply"].tap()
      XCTAssertTrue(move.waitForExistence(timeout: 10))
      move.tap()
      XCTAssertTrue(caption.waitForExistence(timeout: 10))
      let reopened = XCTAttachment(screenshot: app.screenshot())
      reopened.name = "Move sheet reopened after a downward swipe"
      reopened.lifetime = .keepAlways
      add(reopened)
      app.buttons["Close"].tap()
      XCTAssertTrue(caption.waitForNonExistence(timeout: 5))
    } else {
      // #1074: iPad's Move is a system popover on the toolbar's Folders. In landscape the system
      // keeps its search and the no-match explanation clear of the keyboard; a tap outside closes
      // it without moving the message, and More's Move to… opens it again.
      XCUIDevice.shared.orientation = .landscapeLeft
      let landscape = NSPredicate { _, _ in
        app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
      }
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: landscape, object: app)], timeout: 5),
        .completed)
      let folders = app.buttons["Folders"]
      XCTAssertTrue(folders.waitForExistence(timeout: 10))
      folders.tap()
      let search = app.textFields["Move to…"]
      XCTAssertTrue(search.waitForExistence(timeout: 10))
      search.tap()
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
      for character in "missing folder" { search.typeText(String(character)) }
      let noMatch = text("No folders match your search.", in: app)
      XCTAssertTrue(noMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(noMatch.isHittable)
      XCTAssertLessThanOrEqual(noMatch.frame.maxY, keyboard.frame.minY)
      XCTAssertLessThanOrEqual(search.frame.maxY, keyboard.frame.minY)
      let popover = XCTAttachment(screenshot: app.screenshot())
      popover.name = "Move popover no-match search above the keyboard"
      popover.lifetime = .keepAlways
      add(popover)
      app.otherElements["PopoverDismissRegion"].tap()
      XCTAssertTrue(search.waitForNonExistence(timeout: 5))
      XCTAssertTrue(jordanHeader.exists)
      XCUIDevice.shared.orientation = .portrait
      app.buttons["More"].tap()
      let moveTo = app.buttons["Move to…"]
      XCTAssertTrue(moveTo.waitForExistence(timeout: 10))
      moveTo.tap()
      XCTAssertTrue(search.waitForExistence(timeout: 10))
      let reopened = XCTAttachment(screenshot: app.screenshot())
      reopened.name = "Move popover opened from More"
      reopened.lifetime = .keepAlways
      add(reopened)
      app.otherElements["PopoverDismissRegion"].tap()
      XCTAssertTrue(search.waitForNonExistence(timeout: 5))
    }
    app.terminate()
    app.launch()
    // Setup is confirmed, so relaunch opens the unified Inbox from the encrypted Microsoft cache.
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(app.staticTexts["All Inboxes"].firstMatch.waitForExistence(timeout: 20))
    } else {
      // #3406: iPhone restores the reader the scene showed over the list (#3407).
      XCTAssertTrue(jordanHeader.waitForExistence(timeout: 20))
      app.navigationBars.buttons.matching(
        NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
      ).firstMatch.tap()
    }
    XCTAssertTrue(jordan.waitForExistence(timeout: 20))
    jordan.tap()
    XCTAssertTrue(jordanHeader.waitForExistence(timeout: 10))
    XCTAssertTrue(text("Agenda for Thursday.", in: app).waitForExistence(timeout: 15))
    verifyCompactReaderBack(app)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Apple registration with Microsoft mail and Gmail"
    shot.lifetime = .keepAlways
    add(shot)
    failedSaveBack(app)
    sendJourney(app)
  }

  // #778: the iPhone composer covers the split columns, so neither the reader's Back button, an
  // edge swipe nor a delivered link (#1523) leaves a Draft whose save failed. It stays open with
  // its edits until a retry saves.
  private func failedSaveBack(_ app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let identifier = ProcessInfo.processInfo.environment["UNWIRED_BUNDLE_ID"]!
    let post = { (name: String) in
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName((identifier + name) as CFString), nil, nil, true)
    }
    let back = app.navigationBars.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch
    XCTAssertTrue(back.isHittable)
    post(".draft-saves-fail")
    app.buttons["New Message"].tap()
    let composer = app.otherElements["composer-overlay"]
    let subject = app.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    subject.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("Unsaved plans", into: subject)
    // #1612: Close asks first; nothing is stored until Save Draft.
    app.buttons["Close"].tap()
    let save = app.buttons["Save Draft"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    let blocked = text("This Draft could not be saved, so it stays open.", in: app)
    XCTAssertTrue(blocked.waitForExistence(timeout: 10))
    XCTAssertFalse(back.isHittable)
    // A slow swipe, as people drag, and a fast one.
    for velocity in [XCUIGestureVelocity.slow, .fast] {
      edgeSwipe(app, completing: true, velocity: velocity)
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Back transition")], timeout: 2)
      XCTAssertTrue(composer.exists)
      XCTAssertEqual(subject.value as? String, "Unsaved plans")
      XCTAssertFalse(back.isHittable)
    }
    // #1523: a delivered link asks to leave first; a save that fails again keeps the composer and
    // the reader beneath it, and drops the link.
    let link = URL(string: "unwired-mail://")!
    let reader = header("to casey@example.invalid", in: app)
    app.open(link)
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    XCTAssertTrue(blocked.waitForExistence(timeout: 10))
    XCTAssertTrue(composer.exists)
    XCTAssertEqual(subject.value as? String, "Unsaved plans")
    let kept = XCTAttachment(screenshot: app.screenshot())
    kept.name = "Composer kept open after a failed save, Back swipes and a link"
    kept.lifetime = .keepAlways
    add(kept)
    post(".draft-saves-restore")
    // A system button: XCUITest finds it from the app, not from the composer's view (#3295).
    app.buttons["Try Again"].tap()
    waitUntil { !composer.exists }
    XCTAssertTrue(reader.waitForExistence(timeout: 10))
    waitUntil { back.isHittable }
    // An unfinished recipient keeps the composer open past a link too.
    app.buttons["New Message"].tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    to.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("unfinished", into: to)
    app.open(link)
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    let invalid = text("Correct or remove the invalid address to close this Draft.", in: app)
    XCTAssertTrue(invalid.waitForExistence(timeout: 10))
    XCTAssertTrue(composer.exists)
    let unfinished = XCTAttachment(screenshot: app.screenshot())
    unfinished.name = "Composer kept open with an unfinished recipient after a link"
    unfinished.lifetime = .keepAlways
    add(unfinished)
    app.buttons["Close"].tap()
    let delete = app.buttons["Delete Draft"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.tap()
    waitUntil { !composer.exists }
    XCTAssertTrue(reader.waitForExistence(timeout: 10))
    waitUntil { back.isHittable }
  }

  // #1821: a mailbox moved into Work takes its mail, search results and Drafts there. Neither
  // window lists the other Profile's mail, and moving the mailbox back restores it.
  private func profileIsolationJourney(_ app: XCUIApplication) {
    let primary = app.buttons["Profile, Primary Profile"]
    let row = { (name: String) in
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }
    let jordan = row("Jordan Lee")
    let rowan = row("Rowan Hale")
    moveMailbox("casey@example.invalid", from: "Primary Profile", to: "Work", primary, app)
    XCTAssertTrue(rowan.waitForExistence(timeout: 20))
    XCTAssertTrue(jordan.waitForNonExistence(timeout: 10))
    searchProfile(finding: rowan, not: jordan, gmail: true, app)
    switchProfile(to: "Work", from: primary, app)
    XCTAssertTrue(jordan.waitForExistence(timeout: 20))
    XCTAssertFalse(rowan.exists)
    searchProfile(finding: jordan, not: rowan, app)
    app.buttons["New Message"].tap()
    let subject = app.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    subject.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("Work agenda", into: subject)
    app.buttons["Close"].tap()
    let save = app.buttons["Save Draft"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    waitUntil { !app.otherElements["composer-overlay"].exists }
    showDrafts(app)
    let draft = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Draft.", "Work agenda")
    ).firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 15))
    let work = XCTAttachment(screenshot: app.screenshot())
    work.name = "Work Profile with its moved mailbox and Draft"
    work.lifetime = .keepAlways
    add(work)
    // #1912: a message Work sends waits in Work's Outbox, and the Primary Profile shows no Outbox
    // while it is still there.
    app.buttons["New Message"].tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    to.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("maya@example.invalid", into: to)
    subject.tap()
    type("Work report", into: subject)
    sendReminderJourney(app)
    let sentAt = Date()
    app.buttons["Send"].tap()
    let outbox = app.staticTexts["Outbox"].firstMatch
    let sending = app.descendants(matching: .any).matching(
      NSPredicate(
        format: "label BEGINSWITH %@ AND label CONTAINS %@", "Work report.", ". Sending")
    ).firstMatch
    waitUntil { !app.otherElements["composer-overlay"].exists }
    // #2589: on iPad one tap on Outbox, with Search's keyboard up, ends the search and opens it.
    let ipad = UIDevice.current.userInterfaceIdiom == .pad
    if ipad {
      let field = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Search senders and subjects")).firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      field.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    }
    openOutbox(app)
    if ipad {
      XCTAssertFalse(app.buttons["Close Search"].exists)
    }
    XCTAssertTrue(sending.waitForExistence(timeout: 10))
    let queued = XCTAttachment(screenshot: app.screenshot())
    queued.name = "Work Profile with its Outbox"
    queued.lifetime = .keepAlways
    add(queued)
    switchProfile(to: "Primary Profile", from: app.buttons["Profile, Work"], app)
    XCTAssertTrue(rowan.waitForExistence(timeout: 20))
    XCTAssertFalse(jordan.exists)
    XCTAssertFalse(draft.exists)
    XCTAssertFalse(outbox.exists)
    XCTAssertFalse(sending.exists)
    // The Primary Profile's Mailboxes offer no Outbox while Work's holds the message.
    revealSwitcher(app, app.buttons["All Inboxes"])
    XCTAssertFalse(app.buttons["Outbox"].exists)
    app.buttons["All Inboxes"].tap()
    XCTAssertTrue(rowan.waitForExistence(timeout: 10))
    // #3975: Primary's Drafts screen leaves out Work's Draft.
    showDrafts(app)
    XCTAssertFalse(draft.waitForExistence(timeout: 5))
    showAllInboxes(app)
    XCTAssertTrue(rowan.waitForExistence(timeout: 10))
    // Synthetic Graph holds the Work report a minute after the Undo Send Window.
    XCTAssertLessThan(
      Date().timeIntervalSince(sentAt), 70, "The Primary Profile was checked after Work's send")
    let kept = XCTAttachment(screenshot: app.screenshot())
    kept.name = "Primary Profile without Work's mail and Draft"
    kept.lifetime = .keepAlways
    add(kept)
    // #1905: a link to the moved mailbox's message reads as unavailable in the Primary Profile,
    // whether it names that Profile or, as an old-form link, none.
    let connection = SHA256.hash(
      data: Data("dev.unwired.mailbox-connection\nmicrosoft-graph:synthetic-microsoft-account".utf8)
    ).prefix(16).map { String(format: "%02x", $0) }.joined()
    let link = "unwired-mail://message/AAMkAGI2-synthetic-outlook%3D?mailbox=\(connection)"
    let unavailable = app.staticTexts["Message unavailable"].firstMatch
    let reading = text("Agenda for Thursday.", in: app)
    let back = app.navigationBars.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch
    for url in [link + "&profileId=default", link] {
      app.open(URL(string: url)!)
      XCTAssertTrue(unavailable.waitForExistence(timeout: 15))
      XCTAssertFalse(reading.waitForExistence(timeout: 5))
      let blocked = XCTAttachment(screenshot: app.screenshot())
      blocked.name = "Primary Profile reading a link to Work's message"
      blocked.lifetime = .keepAlways
      add(blocked)
      // iPhone returns to the Inbox; iPad's Inbox stays beside the reader.
      if UIDevice.current.userInterfaceIdiom == .phone { back.tap() } else { rowan.tap() }
      XCTAssertTrue(unavailable.waitForNonExistence(timeout: 10))
      XCTAssertTrue(rowan.waitForExistence(timeout: 10))
      XCTAssertFalse(jordan.exists)
    }
    // Moving the mailbox back waits until synthetic Graph accepts the Work report and Work's Outbox
    // leaves its Mailboxes with it.
    switchProfile(to: "Work", from: primary, app)
    revealSwitcher(app, app.buttons["All Inboxes"])
    XCTAssertTrue(app.buttons["Outbox"].waitForNonExistence(timeout: 120))
    switchProfile(to: "Primary Profile", from: app.buttons["Profile, Work"], app)
    // The Draft belongs to its mailbox's Profile, so it returns with the mailbox.
    moveMailbox("casey@example.invalid", from: "Work", to: "Primary Profile", primary, app)
    XCTAssertTrue(jordan.waitForExistence(timeout: 20))
    showDrafts(app)
    XCTAssertTrue(draft.waitForExistence(timeout: 10))
    showAllInboxes(app)
    XCTAssertTrue(jordan.waitForExistence(timeout: 10))
    // Delivery has taken Work's message, so no Outbox returns with the mailbox.
    XCTAssertTrue(outbox.waitForNonExistence(timeout: 90))
    XCTAssertFalse(sending.exists)
    app.open(URL(string: link)!)
    XCTAssertTrue(reading.waitForExistence(timeout: 15))
    if UIDevice.current.userInterfaceIdiom == .phone { back.tap() }
  }

  // Moves a mailbox from its Profile's Settings row through its system pop-up, then shows every
  // Inbox of the window's Profile.
  private func moveMailbox(
    _ address: String, from owner: String, to target: String, _ switcher: XCUIElement,
    _ app: XCUIApplication
  ) {
    revealSwitcher(app, switcher)
    switcher.tap()
    let manage = app.buttons["Manage Profiles…"]
    XCTAssertTrue(manage.waitForExistence(timeout: 10))
    manage.tap()
    let profile = app.buttons[owner].firstMatch
    XCTAssertTrue(profile.waitForExistence(timeout: 15))
    profile.tap()
    let targetRow = app.buttons[target].firstMatch.frame
    let popUp = app.buttons["Profile for " + address]
    XCTAssertTrue(popUp.waitForExistence(timeout: 10))
    popUp.tap()
    // The pop-up's system menu lists each Profile beside the row that names it.
    let named = app.buttons.matching(NSPredicate(format: "label == %@", target))
    waitUntil({ named.count > 1 }, timeout: 10)
    let item = (0..<named.count).map { named.element(boundBy: $0) }.first { $0.frame != targetRow }
    XCTAssertNotNil(item)
    item?.tap()
    // The moved mailbox leaves its former Profile's list once the move is stored.
    XCTAssertTrue(popUp.waitForNonExistence(timeout: 30))
    app.buttons[settingsExit].tap()
    if UIDevice.current.userInterfaceIdiom == .phone {
      let back = app.buttons["Back to Mailboxes"]
      waitUntil { back.isHittable && !switcher.isHittable }
      back.tap()
    }
    revealSwitcher(app, switcher)
    app.buttons["All Inboxes"].tap()
  }

  // Switches the window to another Profile and shows every Inbox of it.
  private func switchProfile(to name: String, from switcher: XCUIElement, _ app: XCUIApplication) {
    revealSwitcher(app, switcher)
    switcher.tap()
    let choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 10))
    choice.tap()
    // Switching remounts the shell on its Inbox column.
    revealSwitcher(app, app.buttons["Profile, " + name])
    app.buttons["All Inboxes"].tap()
  }

  // Search across the window's Profile finds its own message and not the other Profile's, whose
  // subjects both match the query.
  private func searchProfile(
    finding own: XCUIElement, not other: XCUIElement, gmail: Bool = false,
    _ app: XCUIApplication
  ) {
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("plan", into: search)
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Top Results"))
        .firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(own.waitForExistence(timeout: 10))
    XCTAssertFalse(other.exists)
    // #3432: once typing pauses the mail servers are asked unprompted; Gmail's first answer has
    // another page.
    if gmail {
      XCTAssertTrue(app.buttons["More from Mail Servers"].waitForExistence(timeout: 15))
    }
    closeSearch(app).tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
  }

  // #1037: the Mailboxes Profile Switcher opens its system menu, listing the Primary Profile with
  // its connections and New Mail Profile…, whose prompt asks for a name and cancels without
  // change. #1188: after this journey's relaunch, creating a Profile signs in with Apple again
  // first, and the window then switches to the new Profile and back.
  private func profileSwitcherJourney(_ app: XCUIApplication) throws {
    let switcher = app.buttons["Profile, Primary Profile"]
    revealSwitcher(app, switcher)
    switcher.tap()
    let create = app.buttons["New Profile…"]
    XCTAssertTrue(create.waitForExistence(timeout: 10))
    // A system menu row reads its subtitle after its title.
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Primary Profile"))
        .firstMatch.exists)
    let menu = XCTAttachment(screenshot: app.screenshot())
    menu.name = "Profile Menu with the Primary Profile"
    menu.lifetime = .keepAlways
    add(menu)
    create.tap()
    let prompt = app.alerts["New Profile"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 10))
    XCTAssertTrue(prompt.textFields.firstMatch.exists)
    let named = XCTAttachment(screenshot: app.screenshot())
    named.name = "New Mail Profile prompt"
    named.lifetime = .keepAlways
    add(named)
    prompt.buttons["Cancel"].tap()
    XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
    XCTAssertTrue(switcher.waitForExistence(timeout: 10))
    switcher.tap()
    XCTAssertTrue(create.waitForExistence(timeout: 10))
    create.tap()
    XCTAssertTrue(prompt.waitForExistence(timeout: 10))
    let name = prompt.textFields.firstMatch
    name.tap()
    type("Work", into: name)
    prompt.buttons["Create"].tap()
    XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
    XCTAssertFalse(app.alerts["New Profile"].waitForExistence(timeout: 5))
    // The new Profile owns no mailboxes; choosing it switches this window.
    switcher.tap()
    let work = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Work"))
      .firstMatch
    XCTAssertTrue(work.waitForExistence(timeout: 15))
    work.tap()
    let switched = app.buttons["Profile, Work"]
    // Switching remounts the shell on its Inbox column. Reveal Mailboxes before checking it.
    revealSwitcher(app, switched)
    let workWindow = XCTAttachment(screenshot: app.screenshot())
    workWindow.name = "Window switched to a Profile created after relaunch"
    workWindow.lifetime = .keepAlways
    add(workWindow)
    switched.tap()
    let primary = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Primary Profile")
    ).firstMatch
    XCTAssertTrue(primary.waitForExistence(timeout: 10))
    primary.tap()
    revealSwitcher(app, switcher)
    try mailProfilesSettingsJourney(app, switcher: switcher)
    // Choosing every Inbox returns to the list, closing iPad's portrait sidebar overlay.
    app.buttons["All Inboxes"].tap()
  }

  // #1800: the Primary Profile's Color and Icon read Graphite and First Letter without a pop-up.
  // Work's system pop-ups list the approved choices with its own checked; choosing Blue and
  // Airplane styles its monogram.
  private func profileStyleJourney(_ app: XCUIApplication) throws {
    let color = app.buttons["Color"]
    let icon = app.buttons["Icon"]
    XCTAssertFalse(color.exists)
    XCTAssertFalse(icon.exists)
    XCTAssertTrue(text("Graphite", in: app).exists)
    XCTAssertTrue(text("First Letter", in: app).exists)
    let work = app.buttons["Work"].firstMatch
    // XCUITest does not scroll a hosted SwiftUI button into view; the Mailboxes check left the
    // Profile list under the navigation bar.
    for _ in 0..<5 where !work.isHittable { app.swipeDown() }
    work.tap()
    XCTAssertTrue(color.waitForExistence(timeout: 10))
    // The selected trait moves with the choice (#3165).
    XCTAssertTrue(work.isSelected)
    XCTAssertFalse(app.buttons["Primary Profile"].isSelected)
    for (popUp, value) in [(color, "Graphite"), (icon, "First Letter")] {
      XCTAssertEqual(popUp.value as? String, value)
      XCTAssertGreaterThanOrEqual(popUp.frame.height, 44)
    }
    choose(
      "Blue", in: color, checked: "Graphite",
      of: ["Blue", "Indigo", "Purple", "Pink", "Teal", "Green", "Brown"], app)
    choose(
      "Airplane", in: icon, checked: "First Letter",
      of: ["Person", "People", "Laptop", "Book", "Airplane", "Cart", "Paintbrush", "Star"], app)
    try audit(app, "Mail Profiles")
    verifyBlueMonogram(app, in: work.frame, "Settings row of a styled Profile")
  }

  // Opens a system pop-up listing its checked value and the other choices, then picks one.
  private func choose(
    _ choice: String, in popUp: XCUIElement, checked: String, of others: [String],
    _ app: XCUIApplication
  ) {
    popUp.tap()
    let current = app.buttons[checked]
    XCTAssertTrue(current.waitForExistence(timeout: 10))
    XCTAssertTrue(current.isSelected, "\(checked) is not checked")
    for other in others {
      XCTAssertTrue(app.buttons[other].exists, "\(popUp.label) lists no \(other)")
    }
    // App captures clip iPad's landscape menus; retain the whole screen as the pixel check does.
    let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    menu.name = "\(popUp.label) pop-up menu"
    menu.lifetime = .keepAlways
    add(menu)
    app.buttons[choice].tap()
    waitUntil { popUp.value as? String == choice }
  }

  // A monogram on the frame's centre line fills its circle with the approved Blue of the journey's
  // appearance.
  private func verifyBlueMonogram(_ app: XCUIApplication, in frame: CGRect, _ place: String) {
    let light = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE"] == "light"
    let blue = light ? [10, 88, 202] : [59, 111, 214]
    let line = stride(from: frame.minX, to: frame.maxX, by: 2).map { CGPoint(x: $0, y: frame.midY) }
    XCTAssertTrue(
      pixels(app, at: line).contains { rgba in
        zip(rgba, blue).allSatisfy { abs(Int($0) - $1) <= 24 }
      }, "\(place) shows no Blue monogram")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = place
    shot.lifetime = .keepAlways
    add(shot)
  }

  // The switcher sits in the Mailboxes column; on iPhone that column is one Back away.
  private func revealSwitcher(_ app: XCUIApplication, _ switcher: XCUIElement) {
    if !switcher.waitForExistence(timeout: 5) || !switcher.isHittable {
      if UIDevice.current.userInterfaceIdiom == .phone {
        let back = app.buttons["Back to Mailboxes"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()
      } else if app.buttons["Show Sidebar"].exists {
        showSidebar(app)
      } else {
        app.navigationBars.buttons.firstMatch.tap()
      }
    }
    XCTAssertTrue(switcher.waitForExistence(timeout: 10))
  }

  // iPad Portrait hides Mailboxes until Show Sidebar brings it back (#2361); while Mailboxes
  // shows, the toggle reads Hide Sidebar.
  private func showSidebar(_ app: XCUIApplication) {
    // As Mailboxes hides, its outgoing toggle can briefly share the label with the list's own.
    func hittable(_ label: String) -> XCUIElement? {
      app.buttons.matching(identifier: label).allElementsBoundByIndex.first { $0.isHittable }
    }
    waitUntil { hittable("Show Sidebar") != nil || hittable("Hide Sidebar") != nil }
    if hittable("Hide Sidebar") == nil { hittable("Show Sidebar")?.tap() }
    waitUntil { hittable("Hide Sidebar") != nil }
  }

  // #1038: Manage Mail Profiles… opens Settings › Mail Profiles, which lists the Primary Profile as
  // the Startup Profile and offers Add Mail Profile…, the Startup Profile's system pop-up menu and
  // each mailbox's Mail Profile pop-up. Open Inbox shows the kept Inbox (#1069), whose Back returns
  // to the switcher's Mailboxes.
  private func mailProfilesSettingsJourney(_ app: XCUIApplication, switcher: XCUIElement) throws {
    switcher.tap()
    let manage = app.buttons["Manage Profiles…"]
    XCTAssertTrue(manage.waitForExistence(timeout: 10))
    manage.tap()
    let primary = app.buttons["Primary Profile"]
    XCTAssertTrue(primary.waitForExistence(timeout: 15))
    XCTAssertEqual(primary.value as? String, "Startup Profile")
    // Each Profile row is a system button; the chosen one carries the selected trait (#3165).
    XCTAssertTrue(primary.isSelected)
    let portraitWidth = primary.frame.width
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(app.navigationBars["Profiles"].exists)
    } else {
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil(
        {
          app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
            && primary.frame.width > portraitWidth
        }, timeout: 10)
    }
    XCTAssertTrue(app.buttons["Add Profile…"].exists)
    let startup = app.buttons["Startup Profile"]
    XCTAssertTrue(startup.exists)
    XCTAssertGreaterThanOrEqual(startup.frame.height, 44)
    let page = XCTAttachment(screenshot: app.screenshot())
    page.name = "Settings Mail Profiles"
    page.lifetime = .keepAlways
    add(page)
    let row = primary.frame
    startup.tap()
    // The pop-up's system menu lists each Profile beside the row that names it.
    let named = app.buttons.matching(NSPredicate(format: "label == %@", "Primary Profile"))
    waitUntil({ named.count > 1 }, timeout: 10)
    let popUp = XCTAttachment(screenshot: app.screenshot())
    popUp.name = "Startup Profile pop-up menu"
    popUp.lifetime = .keepAlways
    add(popUp)
    // Choosing the checked Startup Profile again changes nothing and closes the menu.
    let item = (0..<named.count).map { named.element(boundBy: $0) }.first { $0.frame != row }
    XCTAssertNotNil(item)
    item?.tap()
    waitUntil({ named.count == 1 }, timeout: 10)
    XCTAssertEqual(primary.value as? String, "Startup Profile")
    // Beneath the selected Primary Profile, each mailbox names its Profile in a system pop-up.
    // The Primary Profile cannot be removed.
    XCTAssertFalse(app.buttons["Remove Profile…"].exists)
    let move = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Profile for "))
      .firstMatch
    XCTAssertTrue(move.waitForExistence(timeout: 10))
    XCTAssertEqual(move.value as? String, "Primary Profile")
    XCTAssertGreaterThanOrEqual(move.frame.height, 44)
    move.tap()
    waitUntil({ named.count > 1 }, timeout: 10)
    let moveMenu = XCTAttachment(screenshot: app.screenshot())
    moveMenu.name = "Move mailbox pop-up menu"
    moveMenu.lifetime = .keepAlways
    add(moveMenu)
    // Choosing the mailbox's own Profile again moves nothing and closes the menu.
    let owner = (0..<named.count).map { named.element(boundBy: $0) }.first { $0.frame != row }
    XCTAssertNotNil(owner)
    owner?.tap()
    waitUntil({ named.count == 1 }, timeout: 10)
    XCTAssertEqual(move.value as? String, "Primary Profile")
    try profileStyleJourney(app)
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .portrait
      waitUntil(
        {
          app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height
            && primary.frame.width == portraitWidth
        }, timeout: 10)
    }
    app.buttons[settingsExit].tap()
    if UIDevice.current.userInterfaceIdiom == .phone {
      let back = app.buttons["Back to Mailboxes"]
      waitUntil { back.isHittable && !switcher.isHittable }
      back.tap()
    } else if !switcher.exists || !switcher.isHittable {
      if app.buttons["Show Sidebar"].exists {
        showSidebar(app)
      } else {
        app.navigationBars.buttons.firstMatch.tap()
      }
    }
    XCTAssertTrue(switcher.waitForExistence(timeout: 15))
    // #1800: the Profile Menu draws Work's monogram in full colour rather than tinted, and the
    // switcher shows it once the window switches to Work.
    switcher.tap()
    let styled = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Work")).firstMatch
    XCTAssertTrue(styled.waitForExistence(timeout: 10))
    verifyBlueMonogram(app, in: styled.frame, "Profile Menu with a styled Profile")
    try audit(app, "Profile Menu")
    styled.tap()
    let switched = app.buttons["Profile, Work"]
    revealSwitcher(app, switched)
    verifyBlueMonogram(app, in: switched.frame, "Switcher on a styled Profile")
    switched.tap()
    let unstyled = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Primary Profile")
    ).firstMatch
    XCTAssertTrue(unstyled.waitForExistence(timeout: 10))
    unstyled.tap()
    revealSwitcher(app, switcher)
    if UIDevice.current.userInterfaceIdiom == .phone {
      // #1246: the header's Account opens Settings over Mailboxes, and the list's Back returns to
      // Mailboxes, not the Inbox. New Message composes over Mailboxes, and Close returns there.
      app.buttons["Account"].tap()
      // Pending Gmail changes open Account & Devices, whose system Back returns to the list.
      let pushed = app.navigationBars["Account & Devices"]
      if pushed.waitForExistence(timeout: 10) {
        pushed.buttons["BackButton"].tap()
        XCTAssertTrue(pushed.waitForNonExistence(timeout: 10))
      }
      let back = app.buttons.matching(
        NSPredicate(format: "label == %@ AND identifier != %@", "Back", "BackButton")
      ).firstMatch
      XCTAssertTrue(back.waitForExistence(timeout: 15))
      XCTAssertTrue(app.buttons["Open Inbox"].exists)
      XCTAssertTrue(app.navigationBars["Settings"].exists)
      // The React title in the system bar retains the Command Palette's downward swipe.
      openPalette(app, header: app.staticTexts["Settings"].firstMatch)
      XCTAssertTrue(app.textFields["Type a command"].waitForExistence(timeout: 10))
      app.buttons["Cancel"].tap()
      XCTAssertTrue(app.textFields["Type a command"].waitForNonExistence(timeout: 10))
      let settings = XCTAttachment(screenshot: app.screenshot())
      settings.name = "Settings over Mailboxes with Back"
      settings.lifetime = .keepAlways
      add(settings)
      back.tap()
      waitUntil { switcher.isHittable && !back.exists }
      let mailboxes = XCTAttachment(screenshot: app.screenshot())
      mailboxes.name = "Mailboxes with Account and New Message"
      mailboxes.lifetime = .keepAlways
      add(mailboxes)
      app.buttons["New Message"].tap()
      let composer = app.otherElements["composer-overlay"]
      XCTAssertTrue(composer.waitForExistence(timeout: 15))
      // #1644: the floating controls stay above the software keyboard while the body is edited.
      // Without Mail Assistance or Translation, the composer has no Writing tools.
      let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
        .firstMatch
      XCTAssertTrue(body.waitForExistence(timeout: 15))
      body.tap()
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
      controlsOnKeyboard(app, writingTools: false)
      // Typing keeps the controls in place, and Format shows Undo and Redo in the keyboard's place.
      keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", "h")).firstMatch.tap()
      waitUntil { (body.value as? String ?? "").contains("H") }
      controlsOnKeyboard(app, writingTools: false)
      app.buttons["Format"].tap()
      XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
      let undo = app.buttons["Undo"]
      waitUntil { undo.isHittable && undo.isEnabled && app.buttons["Redo"].isHittable }
      let panel = XCTAttachment(screenshot: app.screenshot())
      panel.name = "Composer Format panel in place of the keyboard"
      panel.lifetime = .keepAlways
      add(panel)
      // Close Format resumes typing.
      app.buttons["Close Format"].tap()
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
      // Delete the letter so Close keeps no Draft for the later Outbox checks.
      keyboard.keys["delete"].tap()
      waitUntil { !(body.value as? String ?? "").contains("H") }
      controlsOnKeyboard(app, writingTools: false)
      let raised = XCTAttachment(screenshot: app.screenshot())
      raised.name = "Composer controls above the keyboard"
      raised.lifetime = .keepAlways
      add(raised)
      // Hiding and showing the keyboard, and rotating, keep the controls on the keyboard.
      // The body's scroll view dismisses the keyboard interactively when dragged down.
      for _ in 0..<3 where keyboard.exists {
        composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
          .press(
            forDuration: 0.1,
            thenDragTo: composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        _ = keyboard.waitForNonExistence(timeout: 3)
      }
      XCTAssertFalse(keyboard.exists)
      let hidden = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      hidden.name = "Composer controls with the keyboard hidden"
      hidden.lifetime = .keepAlways
      add(hidden)
      body.tap()
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
      controlsOnKeyboard(app, writingTools: false)
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil {
        let window = app.windows.firstMatch.frame
        return window.width > window.height
      }
      controlsOnKeyboard(app, writingTools: false)
      let landscape = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      landscape.name = "Composer controls above the keyboard in landscape"
      landscape.lifetime = .keepAlways
      add(landscape)
      XCUIDevice.shared.orientation = .portrait
      waitUntil {
        let window = app.windows.firstMatch.frame
        return window.height > window.width
      }
      controlsOnKeyboard(app, writingTools: false)
      app.buttons["Close"].tap()
      waitUntil { !composer.exists && switcher.isHittable }
    }
  }

  // #983: Send admits the message to the Outbox, and once the Undo Send Window ends the packaged
  // delivery claims it and hands it to the synthetic provider, which removes it from the Outbox.
  private func sendJourney(_ app: XCUIApplication) {
    app.buttons["New Message"].tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    // #1165: the expanded iPad composer keeps clear of the status bar with its own safe area.
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.buttons["Expand"].tap()
      let collapse = app.buttons["Collapse"]
      XCTAssertTrue(collapse.waitForExistence(timeout: 10))
      to.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
      waitUntil { app.buttons["Text style"].isHittable && collapse.frame.minY >= 24 }
      let expanded = XCTAttachment(screenshot: app.screenshot())
      expanded.name = "Expanded composer with the keyboard"
      expanded.lifetime = .keepAlways
      add(expanded)
      collapse.tap()
      XCTAssertTrue(app.buttons["Expand"].waitForExistence(timeout: 10))
    }
    systemComposerMenus(app)
    to.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("maya@example.invalid", into: to)
    app.buttons["Send"].tap()
    // #918: Send closes the composer itself, even when the admitted Draft leaves Drafts first. Wait
    // only until either outcome, so the Undo Send Window remains for the Outbox checks.
    let unavailable = app.staticTexts["This Draft is not available."].firstMatch
    let composer = app.otherElements["composer-overlay"]
    waitUntil({ !composer.exists || unavailable.exists }, timeout: 10)
    XCTAssertFalse(unavailable.exists, "Send left the composer on an unavailable Draft")
    XCTAssertFalse(composer.exists, "Send did not close the composer")
    let row = { (status: String) in
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label ENDSWITH %@", ". " + status)
      ).firstMatch
    }
    // iPhone returns from Send to the reader. The Inbox lists no Outbox: Mailboxes offers it after
    // Sent while it holds the message.
    if UIDevice.current.userInterfaceIdiom == .phone {
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Back")).firstMatch.tap()
    }
    openOutbox(app)
    XCTAssertTrue(row("Sending soon").waitForExistence(timeout: 10))
    let queued = XCTAttachment(screenshot: app.screenshot())
    queued.name = "Outbox during the Undo Send Window"
    queued.lifetime = .keepAlways
    add(queued)
    let outbox = app.staticTexts["Outbox"].firstMatch
    // #1260 lifecycle smoke check: switching apps during the Undo Send Window and returning still
    // delivers once. It cannot tell background completion from delivery on return; real-device
    // background timing and single submission stay release checks (docs/outbox.md).
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Undo Send Window")], timeout: 20)
    app.activate()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    let returned = XCTAttachment(screenshot: app.screenshot())
    returned.name = "Outbox on returning from the background"
    returned.lifetime = .keepAlways
    add(returned)
    if !outbox.waitForNonExistence(timeout: 40) {
      let stuck = XCTAttachment(screenshot: app.screenshot())
      stuck.name = "Outbox after the Undo Send Window"
      stuck.lifetime = .keepAlways
      add(stuck)
      XCTFail("The sent message stayed in the Outbox")
    }
    // The emptied Outbox returns the list to All Inboxes, which iPhone's navigation bar titles Inbox,
    // and leaves Mailboxes.
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(app.staticTexts["All Inboxes"].firstMatch.waitForExistence(timeout: 10))
    } else {
      XCTAssertTrue(
        app.navigationBars.staticTexts["Inbox"].firstMatch.waitForExistence(timeout: 10))
    }
    revealSwitcher(app, app.buttons["All Inboxes"])
    XCTAssertTrue(app.buttons["Outbox"].waitForNonExistence(timeout: 10))
  }

  // #2589: Mailboxes offers the Outbox after Sent while it holds a message, and choosing it lists
  // the Outbox under its own heading. Mailboxes is shown or one tap away, one Back on iPhone, so this
  // opens it at once, inside the Undo Send Window.
  private func openOutbox(_ app: XCUIApplication) {
    let row = app.buttons["Outbox"]
    let offered = { row.exists && row.isHittable }
    if UIDevice.current.userInterfaceIdiom == .phone {
      let back = app.buttons["Back to Mailboxes"]
      waitUntil { offered() || (back.exists && back.isHittable) }
      if !offered() { back.tap() }
    } else if !offered() {
      showSidebar(app)
    }
    waitUntil(offered, timeout: 10)
    row.tap()
    XCTAssertTrue(app.staticTexts["Outbox"].firstMatch.waitForExistence(timeout: 10))
  }

  // The Drafts screen returns to All Inboxes: on iPhone through Mailboxes, on iPad in its sidebar.
  private func showAllInboxes(_ app: XCUIApplication) {
    let all = app.buttons["All Inboxes"].firstMatch
    if UIDevice.current.userInterfaceIdiom == .pad {
      chooseInSidebar(all, app)
      return
    }
    // A relaunch can still be restoring its screen.
    let mailboxes = app.buttons["Back to Mailboxes"]
    waitUntil({ mailboxes.exists && mailboxes.isHittable }, timeout: 30)
    mailboxes.tap()
    XCTAssertTrue(all.waitForExistence(timeout: 10))
    all.tap()
  }

  // iPad Portrait hides the sidebar until Show Sidebar brings it back, and a compact window
  // collapses it behind the list's Back. The row then selects its view, which a compact window
  // shows in place of the sidebar.
  private func chooseInSidebar(_ row: XCUIElement, _ app: XCUIApplication) {
    let back = app.navigationBars.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch
    let hittable = { (element: XCUIElement) in element.exists && element.isHittable }
    // A reader in a compact window is two Backs from the sidebar.
    for _ in 0..<3 where !(row.waitForExistence(timeout: 5) && row.isHittable) {
      if hittable(back) { back.tap() } else { showSidebar(app) }
    }
    waitUntil { hittable(row) }
    row.tap()
    waitUntil { !row.exists || row.isSelected || !row.isHittable }
  }

  // #3957, #3975: Drafts are listed on the Drafts screen alone, which the last row of iPhone's
  // Mailboxes and the iPad sidebar's row above Settings open. This shows it from Mailboxes, the
  // Inbox or a reader over it.
  private func showDrafts(_ app: XCUIApplication) {
    let row = app.buttons.element(matching: NSPredicate(format: "identifier == %@", "drafts"))
    if UIDevice.current.userInterfaceIdiom == .pad {
      chooseInSidebar(row, app)
      return
    }
    let mailboxes = app.buttons["Back to Mailboxes"]
    let reader = app.navigationBars.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch
    let hittable = { (element: XCUIElement) in element.exists && element.isHittable }
    waitUntil({ hittable(row) || hittable(mailboxes) || hittable(reader) }, timeout: 30)
    if !hittable(row) && !hittable(mailboxes) && hittable(reader) {
      reader.tap()
      waitUntil { hittable(mailboxes) }
    }
    if hittable(mailboxes) { mailboxes.tap() }
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    // Drafts ends Mailboxes, below the first screen with many rows.
    for _ in 0..<4 where !row.isHittable { app.swipeUp() }
    row.tap()
    XCTAssertTrue(app.navigationBars.staticTexts["Drafts"].firstMatch.waitForExistence(timeout: 10))
  }

  // #2144: a long press on Send opens its menu, and Remind Me to Send… sets the Draft's Send
  // Reminder from the iPhone sheet or the iPad popover. The composer stays open with the Draft's
  // banner; Send then removes the reminder. It runs in the Work Profile's Draft, before the
  // journey's later steps.
  // #2160: From opens the system menu, which checks the Draft's sender, and on iPhone Compose
  // actions opens one whose Discard still asks first.
  private func systemComposerMenus(_ app: XCUIApplication) {
    let from = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send from "))
      .firstMatch
    XCTAssertTrue(from.waitForExistence(timeout: 10))
    let sender = from.label
    let button = from.frame
    from.tap()
    // The menu item carries the button's spoken name.
    let named = app.buttons.matching(NSPredicate(format: "label == %@", sender))
    waitUntil { named.count == 2 }
    let item = named.allElementsBoundByIndex.first { $0.frame != button }
    XCTAssertEqual(item?.isSelected, true, "From's menu does not check \(sender)")
    let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    menu.name = "From system menu"
    menu.lifetime = .keepAlways
    add(menu)
    item?.tap()
    waitUntil { named.count == 1 }
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    app.buttons["Compose actions"].tap()
    let discard = app.buttons["Discard"]
    XCTAssertTrue(discard.waitForExistence(timeout: 10))
    let actions = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    actions.name = "Compose actions system menu"
    actions.lifetime = .keepAlways
    add(actions)
    discard.tap()
    let keep = app.buttons["Keep Editing"]
    XCTAssertTrue(keep.waitForExistence(timeout: 10))
    keep.tap()
    waitUntil { !keep.exists }
  }

  private func sendReminderJourney(_ app: XCUIApplication) {
    let capture = { (name: String) in
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      self.add(shot)
    }
    let labelled = { (prefix: String) in
      app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
        .firstMatch
    }
    app.buttons["Send"].press(forDuration: 1.2)
    let remind = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Remind Me to Send")
    )
    .firstMatch
    XCTAssertTrue(remind.waitForExistence(timeout: 15))
    capture("Send menu")
    remind.tap()
    let tomorrow = labelled("Tomorrow Morning, ")
    XCTAssertTrue(tomorrow.waitForExistence(timeout: 15))
    XCTAssertTrue(labelled("Keeps this message in Drafts").exists)
    // #3001: the times every platform offers; This Evening depends on the clock, and This Weekend
    // is offered from Sunday to Thursday.
    XCTAssertTrue(labelled("Next Week, ").exists)
    XCTAssertEqual(
      labelled("This Weekend, ").exists,
      (1...5).contains(Calendar.current.component(.weekday, from: Date())))
    // #2147: the zone line names the zone in full, as the frames do, where Hermes formats it.
    // The line names the zone as it is at the selected Tomorrow Morning, 8:00.
    let zone = TimeZone.current
    let calendar = Calendar.current
    let morning =
      calendar.date(
        bySettingHour: 8, minute: 0, second: 0,
        of: calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
      ) ?? Date()
    let name =
      zone.localizedName(
        for: zone.isDaylightSavingTime(for: morning) ? .daylightSaving : .standard,
        locale: Locale(identifier: "en")
      ) ?? zone.identifier
    let city = String(zone.identifier.split(separator: "/").last ?? "").replacingOccurrences(
      of: "_", with: " ")
    let expected = "Times in \(name) (\(city))"
    XCTAssertTrue(
      labelled(expected).exists,
      "Expected \"\(expected)\", found \"\(labelled("Times in ").label)\"")
    if UIDevice.current.userInterfaceIdiom == .pad {
      // The popover selects Tomorrow Morning; Set Reminder sets it. #3157: the times are system
      // buttons, the chosen one selected.
      XCTAssertTrue(app.buttons["Cancel"].exists)
      XCTAssertTrue(
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tomorrow Morning, "))
          .firstMatch
          .isSelected)
      capture("Remind Me to Send popover")
      app.buttons["Set Reminder"].tap()
    } else {
      capture("Remind Me to Send sheet")
      // #3135, #3077: the times are system buttons; a swipe released early from one sets nothing.
      XCTAssertTrue(
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tomorrow Morning, "))
          .firstMatch
          .exists)
      let rest = settledFrame(of: tomorrow)
      swipeReleasedEarly(
        from: tomorrow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
      XCTAssertEqual(
        settledFrame(of: tomorrow), rest, "Remind Me to Send moved after a swipe released early")
      XCTAssertFalse(labelled("Reminder for ").exists, "A swipe released early set a reminder")
      tomorrow.tap()
    }
    let banner = labelled("Reminder for tomorrow, ")
    XCTAssertTrue(banner.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Change"].exists)
    XCTAssertTrue(app.buttons["Remove Reminder"].exists)
    XCTAssertTrue(
      app.otherElements["composer-overlay"].exists, "Setting a reminder closed the composer")
    capture("Draft with a Send Reminder")
    if UIDevice.current.userInterfaceIdiom == .phone {
      // #3202, #3077: Change is a system button in the composer sheet; a swipe released early from
      // it opens nothing.
      // The drag may scroll the composer's content; the sheet stays where it was.
      let sheet = app.otherElements["composer-overlay"]
      let rest = settledFrame(of: sheet)
      swipeReleasedEarly(
        from: app.buttons["Change"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
      XCTAssertEqual(
        settledFrame(of: sheet), rest, "The composer sheet moved after a swipe released early")
      XCTAssertFalse(
        app.buttons["Choose Date and Time…"].exists,
        "A swipe released early from Change opened the times")
    }

    // #2979: Change, then Choose Date and Time…, shows the system calendar from the stored
    // reminder. Today at 8:00 has passed later in the day, so Set Reminder waits; tomorrow sets it.
    app.buttons["Change"].tap()
    let choose = app.buttons["Choose Date and Time…"]
    XCTAssertTrue(choose.waitForExistence(timeout: 15))
    choose.tap()
    let picker = app.datePickers.firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Back"].exists)
    capture("Choose Date and Time")
    // Day labels follow the device's date order: "Thursday 26 November" or "Thursday, November 26".
    let day = { (date: Date) in
      let format = Date.FormatStyle().month(.wide).day()
      return picker.descendants(matching: .any).matching(
        NSPredicate(
          format: "label ENDSWITH %@ OR label ENDSWITH %@",
          date.formatted(format.locale(Locale(identifier: "en_US"))),
          " " + date.formatted(format.locale(Locale(identifier: "en_GB")))
        )
      ).firstMatch
    }
    let set = app.buttons["Set Reminder"]
    // The calendar shows tomorrow's month, so today is in it except on a month's last day.
    if calendar.component(.hour, from: Date()) >= 8,
      calendar.isDate(Date(), equalTo: morning, toGranularity: .month)
    {
      day(Date()).tap()
      XCTAssertTrue(labelled("That time has passed.").waitForExistence(timeout: 10))
      XCTAssertFalse(set.isEnabled)
      capture("Choose Date and Time, time has passed")
    }
    // The day after the stored reminder, so setting it changes the banner; Return sets it.
    let later = calendar.date(byAdding: .day, value: 1, to: morning) ?? morning
    if !calendar.isDate(later, equalTo: morning, toGranularity: .month) {
      picker.buttons["Next Month"].tap()
    }
    day(later).tap()
    XCTAssertTrue(set.waitForExistence(timeout: 10))
    waitUntil { set.isEnabled }
    // The simulator delivers "\n" as a Return press; XCUIKeyboardKey.return ("\r") never arrives.
    app.typeKey("\n", modifierFlags: [])
    XCTAssertTrue(
      labelled(
        "Reminder for \(later.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "en"))))"
      ).waitForExistence(timeout: 15))
    XCTAssertFalse(picker.exists)
    if UIDevice.current.userInterfaceIdiom == .phone {
      // #3202: a push button's tap leaves the keyboard up. The drag uncovers the button first; a
      // scroll by the tap itself could lower the keyboard.
      let subject = app.textFields["Subject"]
      let remove = app.buttons["Remove Reminder"]
      let typing = { self.hasFocus(subject) && app.keyboards.firstMatch.exists }
      focus(subject, until: typing)
      for _ in 0..<3 where !remove.isHittable {
        let start = app.otherElements["composer-overlay"].coordinate(
          withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(
          forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 100)),
          withVelocity: .slow, thenHoldForDuration: 0.5)
      }
      XCTAssertTrue(remove.isHittable, "The composer still covers Remove Reminder")
      XCTAssertTrue(typing(), "Uncovering Remove Reminder lowered the keyboard")
      remove.tap()
      XCTAssertTrue(remove.waitForNonExistence(timeout: 15))
      XCTAssertTrue(typing(), "Remove Reminder lowered the keyboard")
    }
  }

  // Linking verifies both identities; the Gmail grant never becomes a sign-in method.
  private func linkJourney(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Apple"].tap()
    // Sign-in connects no mailbox; Gmail is chosen explicitly.
    XCTAssertTrue(app.buttons["Gmail"].waitForExistence(timeout: 15))
    app.buttons["Gmail"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(
      app.staticTexts.matching(
        NSPredicate(format: "label CONTAINS %@", "Only Apple opens this Unwired account")
      ).firstMatch.exists)
    app.buttons["Link Google Sign-In"].tap()
    let linked = app.staticTexts["Sign in with Apple or Google to open this Unwired account."]
    XCTAssertTrue(linked.waitForExistence(timeout: 15))
    XCTAssertFalse(app.buttons["Link Google Sign-In"].exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(linked.waitForExistence(timeout: 15))
    XCTAssertTrue(text("connected on this device", in: app).exists)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Linked Apple and Google sign-in"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // A new device of an existing account waits until a trusted device approves it; signing in alone
  // admits nothing, so Gmail authorization appears only afterwards.
  private func enrollmentJourney(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["Approve this device"].waitForExistence(timeout: 15))
    let code = app.staticTexts["enrollment-code"]
    XCTAssertTrue(code.exists)
    XCTAssertEqual(code.label.count, 69)
    XCTAssertFalse(app.staticTexts["recovery-key"].exists)
    XCTAssertFalse(app.buttons["Gmail"].exists)
    XCTAssertFalse(app.buttons["Choose Another Google Mailbox"].exists)
    let mailboxes = app.staticTexts["Encrypted mailbox list: alex@example.invalid."]
    XCTAssertFalse(mailboxes.exists)
    // The synthetic trusted device approves with the code shown on this device. iPhone's step
    // collects the approval at its own next check; iPad's waits for the person's.
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(app.staticTexts["Waiting for approval…"].exists)
      XCTAssertFalse(app.buttons["Check for Approval"].exists)
      let waiting = XCTAttachment(screenshot: app.screenshot())
      waiting.name = "Waiting for approval"
      waiting.lifetime = .keepAlways
      add(waiting)
    } else {
      app.buttons["Check for Approval"].tap()
    }
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 30))
    XCTAssertTrue(mailboxes.exists)
    XCTAssertFalse(code.exists)
    // Gmail on this device still needs its own authorization.
    XCTAssertTrue(app.staticTexts["Connect your mail"].exists)
    XCTAssertTrue(app.buttons["Gmail"].exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 15))
    XCTAssertTrue(mailboxes.waitForExistence(timeout: 15))
    XCTAssertFalse(app.staticTexts["enrollment-code"].exists)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Approved new device"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // Without a trusted device, the Recovery Key admits this device and unlocks the account's keys.
  private func recoveryJourney(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["enrollment-code"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.buttons["Gmail"].exists)
    let mailboxes = app.staticTexts["Encrypted mailbox list: alex@example.invalid."]
    XCTAssertFalse(mailboxes.exists)
    // iPhone shows the Recovery Key as its own step, with a way back to the code; iPad shows both.
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertFalse(app.staticTexts["Use your Recovery Key"].exists)
      app.buttons["Use Recovery Key Instead"].tap()
      XCTAssertTrue(app.staticTexts["Use your Recovery Key"].waitForExistence(timeout: 5))
      XCTAssertFalse(app.staticTexts["enrollment-code"].exists)
      attachScreen("Recovery Key step", of: app, to: self)
      app.buttons["Wait for Approval Instead"].tap()
      XCTAssertTrue(app.staticTexts["enrollment-code"].waitForExistence(timeout: 5))
      app.buttons["Use Recovery Key Instead"].tap()
    }
    XCTAssertTrue(app.staticTexts["Use your Recovery Key"].waitForExistence(timeout: 5))
    let entry = app.textFields["Recovery Key"]
    if UIDevice.current.userInterfaceIdiom == .pad {
      // Focusing the field scrolls it and Unlock above the software keyboard, with or without a
      // rejected key's alert between them (#2743).
      let unlock = app.buttons["Unlock with Recovery Key"]
      let aboveKeyboard = { (name: String) in
        self.focus(entry) { self.hasFocus(entry) }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        let clear = NSPredicate { _, _ in unlock.frame.maxY <= self.keyboardTop(app) }
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: clear, object: nil)], timeout: 5)
        XCTAssertLessThanOrEqual(entry.frame.maxY, self.keyboardTop(app))
        XCTAssertLessThanOrEqual(unlock.frame.maxY, self.keyboardTop(app))
        XCTAssertTrue(unlock.isHittable)
        attachScreen(name, of: app, to: self)
      }
      aboveKeyboard("Recovery Key step above the keyboard")
      // A key with one changed character unlocks nothing.
      type("100G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG", into: entry)
      entry.typeText("\n")
      unlock.tap()
      XCTAssertTrue(
        text("does not unlock this Unwired account", in: app).waitForExistence(timeout: 15))
      aboveKeyboard("Rejected Recovery Key above the keyboard")
      // The tap can leave the cursor inside the rejected key.
      app.typeKey("a", modifierFlags: .command)
      entry.typeText(XCUIKeyboardKey.delete.rawValue)
      waitUntil {
        let value = entry.value as? String ?? ""
        return value.isEmpty || value == entry.placeholderValue
      }
    }
    // The synthetic account's written Recovery Key, typed as the person would.
    enter("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG", into: entry, in: app)
    app.buttons["Unlock with Recovery Key"].tap()
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 15))
    XCTAssertTrue(mailboxes.exists)
    XCTAssertFalse(app.staticTexts["enrollment-code"].exists)
    // Gmail on this device still needs its own authorization.
    XCTAssertTrue(app.buttons["Gmail"].exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 15))
    XCTAssertTrue(mailboxes.waitForExistence(timeout: 15))
    XCTAssertFalse(app.textFields["Recovery Key"].exists)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Recovered with the Recovery Key"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // Registers with the synthetic Gmail mailbox another device already connected, confirming its
  // Recovery Key.
  private func connectAlternateMailbox(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    let recoveryKey = app.staticTexts["recovery-key"]
    XCTAssertTrue(recoveryKey.waitForExistence(timeout: 15))
    let presented = recoveryKey.label
    app.buttons["Choose Another Google Mailbox"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    enter(String(presented.suffix(4)), into: app.textFields["Last four characters"], in: app)
    app.buttons["Confirm Recovery Key"].tap()
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 20))
  }

  // The registration-invitation mailbox's Gmail invitation: its card offers Accept, Maybe and
  // Decline, and Accept reports Gmail's confirmation.
  private func invitationJourney(_ app: XCUIApplication) {
    connectAlternateMailbox(app)
    let row = app.buttons.matching(
      NSPredicate(
        format: "label BEGINSWITH %@", "Unread. Lena Fischer. Invitation: Q4 roadmap review")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    row.tap()
    let accept = app.buttons["Accept"].firstMatch
    XCTAssertTrue(accept.waitForExistence(timeout: 20))
    XCTAssertTrue(app.buttons["Maybe"].firstMatch.exists)
    XCTAssertTrue(app.buttons["Decline"].firstMatch.exists)
    let card = XCTAttachment(screenshot: app.screenshot())
    card.name = "Invitation card"
    card.lifetime = .keepAlways
    add(card)
    accept.tap()
    let confirmed = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "Accepted. Gmail confirmed")
    ).firstMatch
    XCTAssertTrue(confirmed.waitForExistence(timeout: 20))
    XCTAssertTrue(app.buttons["Accepted"].firstMatch.isSelected)
    let accepted = XCTAttachment(screenshot: app.screenshot())
    accepted.name = "Invitation accepted"
    accepted.lifetime = .keepAlways
    add(accepted)
    // The last response chosen keeps its title on one line too (#1883).
    app.buttons["Decline"].firstMatch.tap()
    let declinedButton = app.buttons["Declined"].firstMatch
    XCTAssertTrue(declinedButton.waitForExistence(timeout: 20))
    XCTAssertTrue(declinedButton.isSelected)
    let declined = XCTAttachment(screenshot: app.screenshot())
    declined.name = "Invitation declined"
    declined.lifetime = .keepAlways
    add(declined)
  }

  // The registration-invitation mailbox's other invitations (#1888): each card states why it can't
  // be answered, or which meetings of a series a response answers.
  private func invitationStatesJourney(_ app: XCUIApplication) {
    for (subject, status, answerable, name) in [
      ("Invitation: Hiring sync", "You can’t respond from here", false, "not your address"),
      ("Cancelled: Budget check-in", "This meeting was cancelled", false, "cancelled"),
      ("Invitation: Weekly design review", "applies to every meeting", true, "whole series"),
      (
        "Updated invitation: Weekly design review on 20 Nov", "applies only to", true, "one meeting"
      ),
      ("Updated series: Weekly design review", "can’t tell which meeting", false, "ambiguous"),
      ("Invitation: Daily launch check", "can’t read this invitation", false, "unreadable"),
    ] {
      openInvitation(app, subject)
      XCTAssertTrue(labelled(app, status).waitForExistence(timeout: 20), subject)
      XCTAssertEqual(app.buttons["Accept"].firstMatch.exists, answerable, subject)
      captureInvitation(app, name)
    }
  }

  // The Q4 roadmap review moved after the declined answer (#1892): the revision names the earlier
  // answer, and answering it makes the original an older version whose Show Latest opens it.
  private func invitationRevisionJourney(_ app: XCUIApplication) {
    openInvitation(app, "Updated invitation: Q4 roadmap review")
    XCTAssertTrue(labelled(app, "Lena Fischer changed the time").waitForExistence(timeout: 20))
    XCTAssertTrue(labelled(app, "You declined the earlier time").exists)
    captureInvitation(app, "updated time")
    app.buttons["Accept"].firstMatch.tap()
    XCTAssertTrue(labelled(app, "Accepted. Gmail confirmed").waitForExistence(timeout: 20))
    openInvitation(app, "Invitation: Q4 roadmap review")
    XCTAssertTrue(
      labelled(app, "There’s a newer version of this invitation").waitForExistence(timeout: 20))
    XCTAssertFalse(app.buttons["Accept"].firstMatch.exists)
    captureInvitation(app, "older version")
    app.buttons["Show Latest"].firstMatch.tap()
    XCTAssertTrue(labelled(app, "Accepted. Gmail confirmed").waitForExistence(timeout: 20))
    XCTAssertTrue(app.buttons["Accepted"].firstMatch.isSelected)
  }

  // Gmail fails each response to the supplier walkthrough in turn (#1907): offline, refused, then
  // delivery unknown, whose Check Again finds nothing in Sent, and after Respond Again a sign-in.
  private func invitationFailuresJourney(_ app: XCUIApplication) {
    openInvitation(app, "Invitation: Supplier walkthrough")
    for (status, name) in [("You’re offline", "offline"), ("Not sent", "not sent")] {
      app.buttons["Accept"].firstMatch.tap()
      XCTAssertTrue(labelled(app, status).waitForExistence(timeout: 20), name)
      captureInvitation(app, name)
    }
    app.buttons["Accept"].firstMatch.tap()
    XCTAssertTrue(labelled(app, "Delivery unknown").waitForExistence(timeout: 20))
    captureInvitation(app, "delivery unknown")
    app.buttons["Check Again"].firstMatch.tap()
    XCTAssertTrue(labelled(app, "Checking with Gmail").waitForExistence(timeout: 5))
    captureInvitation(app, "checking sent")
    XCTAssertTrue(labelled(app, "Delivery unknown").waitForExistence(timeout: 20))
    app.buttons["Respond Again…"].firstMatch.tap()
    let confirm = app.alerts.buttons["Respond Again"].firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    confirm.tap()
    XCTAssertTrue(labelled(app, "Gmail needs you to sign in again").waitForExistence(timeout: 20))
    XCTAssertTrue(app.buttons["Sign In…"].firstMatch.exists)
    captureInvitation(app, "sign-in needed")
  }

  // Opens Lena Fischer's invitation with `subject` from the Inbox list.
  private func openInvitation(_ app: XCUIApplication, _ subject: String) {
    if UIDevice.current.userInterfaceIdiom == .phone {
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Back")).firstMatch.tap()
    }
    // The row starts with Unread. until the message is read.
    let row = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Lena Fischer. " + subject)
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 20), subject)
    // On iPhone the last rows sit under the bottom toolbar, which would take the tap.
    let toolbar = app.buttons["New Message"].firstMatch
    for _ in 0..<3 where row.frame.maxY > toolbar.frame.minY {
      app.swipeUp(velocity: .slow)
    }
    row.tap()
  }

  // #2985: each newsletter's banner offers Unsubscribe…, the system alert confirms it, and the
  // banner then shows the mock request's outcome: sent, failed and uncertain.
  private func unsubscribeJourney(_ app: XCUIApplication) {
    connectAlternateMailbox(app)
    // The iPad frames are drawn in landscape.
    if UIDevice.current.userInterfaceIdiom == .pad { rotate(app, to: .landscapeLeft) }
    let appearance = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE", default: ""]
    // The screen's capture, as app captures in Landscape come out turned.
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "Unsubscribe \(name) (\(appearance))"
      shot.lifetime = .keepAlways
      add(shot)
    }
    func open(_ list: String) -> XCUIElement {
      let row = app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "\(list). This week in \(list)")
      ).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 20), list)
      let toolbar = app.buttons["New Message"].firstMatch
      for _ in 0..<3 where row.frame.maxY > toolbar.frame.minY { app.swipeUp(velocity: .slow) }
      row.tap()
      let offer = app.buttons["Unsubscribe…"].firstMatch
      XCTAssertTrue(offer.waitForExistence(timeout: 20), list)
      // The button stays disabled until the saved-request lookup answers.
      waitUntil { offer.isEnabled && offer.isHittable }
      // #3555, #3581: each list's one newsletter arrived a day before the session started.
      XCTAssertTrue(labelled(app, "1 message in this Inbox in the last 30 days.").exists, list)
      return offer
    }
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    // #3581: the synthetic Microsoft mailbox's Field Notes newsletter is counted too.
    if !phone { showSidebar(app) }
    let account = app.buttons["Account"]
    if phone && (!account.waitForExistence(timeout: 5) || !account.isHittable) {
      app.buttons["Back to Mailboxes"].tap()
    }
    app.buttons[phone ? "Account" : "Settings"].tap()
    openSettings("Email Accounts", in: app)
    addMailbox("Microsoft 365 and Outlook", in: app)
    XCTAssertTrue(text("casey@example.invalid", in: app).waitForExistence(timeout: 15))
    let back = app.navigationBars.buttons["BackButton"]
    if phone && back.exists { back.tap() }
    app.buttons[settingsExit].tap()
    _ = open("Field Notes")
    capture("Microsoft banner")
    if phone {
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Back")).firstMatch.tap()
    }
    for (list, outcome, name) in [
      ("Trail Notes", "Unsubscribe request sent", "sent"),
      ("Market Weekly", "Couldn’t send the request", "failed"),
      ("City Bulletin", "No clear answer to the request", "uncertain"),
    ] {
      // After the first message, iPhone goes back from the reader to the Inbox.
      if phone && name != "sent" {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Back")).firstMatch.tap()
      }
      let offer = open(list)
      if name == "sent" { capture("banner") }
      offer.tap()
      let alert = app.alerts["Unsubscribe from \(list)?"]
      XCTAssertTrue(alert.waitForExistence(timeout: 10), list)
      if name == "sent" { capture("confirmation") }
      alert.buttons["Unsubscribe"].tap()
      XCTAssertTrue(labelled(app, outcome).waitForExistence(timeout: 20), list)
      capture(name)
    }
  }

  private func labelled(_ app: XCUIApplication, _ text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
      .firstMatch
  }

  private func captureInvitation(_ app: XCUIApplication, _ name: String) {
    let capture = XCTAttachment(screenshot: app.screenshot())
    capture.name = "Invitation " + name
    capture.lifetime = .keepAlways
    add(capture)
  }

  // #2408: a force quit mid-typing keeps the New Message's unsaved edits, which Restore recovers
  // after the relaunch; Discard removes them, so the next launch offers nothing.
  private func composerRecoveryJourney(_ app: XCUIApplication) {
    app.buttons["New Message"].tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    to.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("jordan@example.invalid", into: to)
    // Leaving To adds the address as a recipient.
    let subject = app.textFields["Subject"]
    subject.tap()
    type("Recovered after a force quit", into: subject)
    let recipient = app.descendants(matching: .any)["To: jordan@example.invalid"]
    XCTAssertTrue(recipient.waitForExistence(timeout: 10))
    // XCUITest cannot type into the multiline body; hardware key presses reach it. iPad can wait
    // two minutes for the app to settle after each, so the body stays one short word. A key the
    // field drops while it re-renders is pressed once more (#1510).
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    focus(body) { !self.hasFocus(subject) }
    var typed = ""
    for key in "Kept" {
      typed += String(key)
      let entered = NSPredicate(format: "value == %@", typed)
      for _ in 0..<2 where body.value as? String != typed {
        press(String(key), in: app)
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: entered, object: body)], timeout: 5)
      }
    }
    XCTAssertEqual(body.value as? String, "Kept")
    // iPad's format bar keeps Attach Photo or folds it into More Files and Templates.
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    menuControl("Attach Photo", from: phone ? "Add files" : "More Files and Templates", in: app)
      .tap()
    let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 30))
    photo.tap()
    let addPhoto = app.buttons["Add"]
    if addPhoto.waitForExistence(timeout: 5) {
      addPhoto.tap()
    }
    let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Remove "))
      .firstMatch
    XCTAssertTrue(remove.waitForExistence(timeout: 30))
    let name = String(remove.label.dropFirst("Remove ".count))
    let added = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), ")).firstMatch
    XCTAssertTrue(added.waitForExistence(timeout: 10))
    waitUntil({ !added.label.hasSuffix("…") }, timeout: 30)
    // A stored photo's row names only its size; a failed, damaged or missing one says so.
    let row = added.label
    XCTAssertFalse(row.contains("Not added") || row.contains(" · "), row)
    let attachment = app.descendants(matching: .any)[row]
    // The composer journals 2 s after the last edit; nothing on screen shows the write. The row
    // keeps its label once its bytes are checked.
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Recovery journal")], timeout: 5)
    XCTAssertTrue(attachment.exists, added.label)

    // Restore opens the composer on the recovered edits.
    let offer = app.alerts["Recover unsaved message?"]
    app.terminate()
    app.launch()
    XCTAssertTrue(offer.waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    attachScreen("Recover unsaved message", of: app, to: self)
    offer.buttons["Restore"].tap()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertEqual(subject.value as? String, "Recovered after a force quit")
    XCTAssertTrue(recipient.waitForExistence(timeout: 10))
    XCTAssertEqual(body.value as? String, "Kept")
    XCTAssertTrue(attachment.waitForExistence(timeout: 10))
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Restored asset check")], timeout: 5)
    XCTAssertTrue(attachment.exists, added.label)
    attachScreen("Restored composer", of: app, to: self)

    // The restored composer leaves the record until a Save, Send or Discard; Discard removes it.
    app.terminate()
    app.launch()
    XCTAssertTrue(offer.waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    offer.buttons["Discard"].tap()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertFalse(subject.exists)
    // The alert closes before storage removes the record.
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Record removal")], timeout: 3)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["New Message"].waitForExistence(timeout: 45))
    XCTAssertFalse(offer.waitForExistence(timeout: 10))
  }

  // The offer names no message details and offers only Restore and Discard.
  private func assertRecoveryOffer(_ offer: XCUIElement) {
    XCTAssertTrue(offer.staticTexts["Your unsaved changes were kept on this device."].exists)
    XCTAssertEqual(offer.staticTexts.count, 2)
    XCTAssertEqual(Set(offer.buttons.allElementsBoundByIndex.map(\.label)), ["Restore", "Discard"])
  }

  // A long Thread cold-opened from its deep link at an older message: it scrolls to that message,
  // keeps it in place while the taller newer bodies above it load, and mounts a body only while it
  // is within one screen of the visible range.
  private func threadJourney(_ app: XCUIApplication) {
    // The connection's opaque ID, as native code derives it from the synthetic Gmail subject.
    let connection = SHA256.hash(
      data: Data("dev.unwired.mailbox-connection\nsynthetic-alternate-mailbox".utf8)
    ).prefix(16).map { String(format: "%02x", $0) }.joined()
    app.terminate()
    app.open(URL(string: "unwired-mail://thread/19a0c0ffee000013?mailbox=\(connection)")!)
    let opened = header("crew3@example.invalid", in: app)
    XCTAssertTrue(opened.waitForExistence(timeout: 20))
    XCTAssertTrue(app.staticTexts["6 Messages"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Crew 3, note 2."].waitForExistence(timeout: 20))
    // The iPad Portrait captures need the window's Portrait frame (#2361).
    XCUIDevice.shared.orientation = .portrait
    waitUntil { app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height }
    let window = app.windows.firstMatch.frame
    // On screen by frame: the header's text sits inside its context-menu host, so it is never
    // reported hittable.
    let onScreen = { (element: XCUIElement) in
      element.exists && window.contains(CGPoint(x: element.frame.midX, y: element.frame.midY))
    }
    waitUntil { onScreen(opened) }
    let anchored = opened.frame.minY
    XCTAssertLessThan(anchored, window.midY)
    // Drag into Crew 3 while Crew 4's full-body reply is held outside native registration custody.
    XCTAssertFalse(app.staticTexts["Crew 4, note 40."].exists)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
      .press(
        forDuration: 0.1,
        thenDragTo:
          app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    let visibleText = (2...35).map { app.staticTexts["Crew 3, note \($0)."].firstMatch }
      .first { onScreen($0) && $0.frame.midY > window.midY }
    XCTAssertNotNil(visibleText)
    guard let visibleText else { return }
    let textOffset = visibleText.frame.minY
    let identifier = ProcessInfo.processInfo.environment["UNWIRED_BUNDLE_ID"]!
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName((identifier + ".thread-body-release") as CFString), nil, nil, true)
    XCTAssertTrue(app.staticTexts["Crew 4, note 40."].waitForExistence(timeout: 20))
    waitUntil { abs(visibleText.frame.minY - textOffset) <= 2 }
    XCTAssertEqual(visibleText.frame.minY, textOffset, accuracy: 2)
    // Crew 6 lies more than a screen above once Crew 4 and 5 have loaded, so its body unmounts.
    waitUntil { !app.staticTexts["Crew 6, note 40."].exists }
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Thread opened at an older message"
    shot.lifetime = .keepAlways
    add(shot)
    // Scrolling back to the newest message mounts its body again.
    let newest = header("crew6@example.invalid", in: app)
    for _ in 0..<30 where !onScreen(newest) {
      app.swipeDown(velocity: .fast)
    }
    XCTAssertTrue(onScreen(newest))
    XCTAssertTrue(app.staticTexts["Crew 6, note 2."].waitForExistence(timeout: 20))
    let top = XCTAttachment(screenshot: app.screenshot())
    top.name = "Thread scrolled to its newest message"
    top.lifetime = .keepAlways
    add(top)
    guard UIDevice.current.userInterfaceIdiom == .phone else {
      portraitJourney(app, onScreen: onScreen)
      return
    }
    // The cold-opened Thread view has no Inbox beneath it to swipe back to; its Back shows one. The
    // Inbox opens the Thread's newest message in the reader, then the field guide's HTML.
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Back")).firstMatch.tap()
    let thread = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Trail maintenance"))
      .firstMatch
    XCTAssertTrue(thread.waitForExistence(timeout: 10))
    thread.tap()
    verifyScrolledSwipeBack(app, row: thread, text: app.staticTexts["Crew 6, note 20."].firstMatch)
    thread.tap()
    verifyCompactReaderBottom(app, row: thread, end: app.staticTexts["Crew 6, note 40."].firstMatch)
    let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Trail field guide"))
      .firstMatch
    guide.tap()
    verifyScrolledSwipeBack(
      app, row: guide, text: app.staticTexts["Field guide, section 20."].firstMatch)
    guide.tap()
    verifyCompactReaderBottom(
      app, row: guide, end: app.staticTexts["Field guide, section 40."].firstMatch)
    let back = app.buttons["Back to Mailboxes"]
    // Settings covers the mail on iPhone. From a destination, a swipe released early keeps it, a
    // completed one returns to the list of destinations, and another to the Mailboxes beneath.
    back.tap()
    let account = app.buttons["Account"]
    XCTAssertTrue(account.waitForExistence(timeout: 10))
    account.tap()
    let settings = app.buttons["Account & Devices"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.tap()
    // The pushed destination shows the system navigation bar, which owns its Back.
    let destination = app.navigationBars["Account & Devices"]
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    edgeSwipe(app, completing: false)
    waitUntil { destination.isHittable }
    edgeSwipe(app, completing: true)
    waitUntil { settings.isHittable && !destination.exists }
    edgeSwipe(app, completing: true)
    waitUntil { account.isHittable && !settings.exists }
    let mailboxes = XCTAttachment(screenshot: app.screenshot())
    mailboxes.name = "Mailboxes after swiping back from Settings"
    mailboxes.lifetime = .keepAlways
    add(mailboxes)
    // #1069: Open Inbox from a pushed destination shows the kept list rather than Mailboxes, and
    // Settings reopens on its list of destinations, not the one left open.
    account.tap()
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.tap()
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    destination.buttons["Open Inbox"].tap()
    waitUntil { back.isHittable && !account.isHittable && !destination.exists }
    XCTAssertTrue(thread.exists)
    let inbox = XCTAttachment(screenshot: app.screenshot())
    inbox.name = "Kept Inbox after Open Inbox from Settings"
    inbox.lifetime = .keepAlways
    add(inbox)
    back.tap()
    XCTAssertTrue(account.waitForExistence(timeout: 10))
    account.tap()
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertFalse(destination.exists)
    edgeSwipe(app, completing: true)
    waitUntil { account.isHittable && !settings.exists }
  }

  // #2361: the iPad Portrait frames hide Mailboxes and tile the 391pt list beside the 442pt reader;
  // Show Sidebar brings Mailboxes and its Settings back.
  private func portraitJourney(_ app: XCUIApplication, onScreen: (XCUIElement) -> Bool) {
    waitUntil { app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height }
    // The Thread lies flat on the reader's inset, an earlier message beneath the newest.
    let earlier = header("crew5@example.invalid", in: app)
    for _ in 0..<30 where !onScreen(earlier) { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(onScreen(earlier))
    attachScreen("Portrait Thread", of: app, to: self)
    // #2414: rotating keeps the Thread open at the message it was scrolled to, its body mounted.
    readAcrossRotation(app.staticTexts["Crew 5, note 1."].firstMatch, in: app)
    XCTAssertTrue(app.staticTexts["6 Messages"].exists)
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Trail field guide"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    // Rows span the 391pt list but for their 7pt insets.
    XCTAssertLessThan(row.frame.minX, 20)
    XCTAssertEqual(row.frame.maxX, 384, accuracy: 2)
    XCTAssertGreaterThanOrEqual(header("crew6@example.invalid", in: app).frame.minX, 392)
    XCTAssertFalse(app.buttons["Settings"].firstMatch.isHittable)
    // The list opens a message of the Thread in the reader, under its toolbar.
    let selected = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Crew 6."))
      .firstMatch
    selected.tap()
    let replyAll = app.buttons["Reply All"].firstMatch
    XCTAssertTrue(replyAll.waitForExistence(timeout: 20))
    XCTAssertGreaterThanOrEqual(replyAll.frame.minX, 392)
    // The subject spans the 442pt reader, 23pt in, beside the 391pt list and its 1pt separator.
    let subject = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Re: Trail maintenance")).firstMatch
    XCTAssertEqual(subject.frame.minX, 415, accuracy: 1)
    XCTAssertEqual(subject.frame.width, 396, accuracy: 1)
    attachScreen("Portrait Reader", of: app, to: self)
    // #2414: rotating keeps the list's selection and the reader's place, and an open reply keeps
    // its text and focus: typing after each rotation continues it.
    XCTAssertTrue(selected.isSelected)
    readAcrossRotation(app.staticTexts["Crew 6, note 20."].firstMatch, in: app, keeping: selected)
    // #2411: the reply docks 442×720 across the reader's lower part, as Compose Inline draws it.
    waitUntil { replyAll.isEnabled && replyAll.isHittable }
    replyAll.tap()
    let composer = app.otherElements["composer-overlay"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    let body = composer.textViews
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Message body")).firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The reply's body takes focus as it opens (#3748); its Hide Keyboard key, at the keyboard's
    // bottom right, lowers the software keyboard so the reply docks as the frame draws it.
    waitForFocus(body)
    let keyboard = app.keyboards.firstMatch
    if keyboard.waitForExistence(timeout: 5) {
      keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.89)).tap()
      XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
    }
    XCTAssertEqual(composer.frame.minX, 392, accuracy: 1)
    XCTAssertEqual(composer.frame.width, 442, accuracy: 1)
    XCTAssertEqual(composer.frame.height, 720, accuracy: 1)
    XCTAssertEqual(composer.frame.maxY, app.windows.firstMatch.frame.maxY, accuracy: 1)
    attachScreen("Portrait Docked Reply", of: app, to: self)
    body.tap()
    // Few keys, each confirmed and pressed again only if it dropped: once the reply holds text,
    // XCUITest on iPad often waits a minute per key for the app to idle, and a key can drop.
    var typed = ""
    func append(_ key: String) {
      XCTAssertEqual(body.value as? String, typed)
      let next = typed + key
      let shown = NSPredicate { _, _ in body.value as? String == next }
      for _ in 0..<2 where body.value as? String == typed {
        press(key, in: app)
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 5)
      }
      XCTAssertEqual(body.value as? String, next)
      typed = next
    }
    // Digits: the body capitalizes its first letter, and a synthesized Shift can stay down.
    append("1")
    for (orientation, key) in [(UIDeviceOrientation.landscapeLeft, "2"), (.portrait, "3")] {
      rotate(app, to: orientation)
      append(key)
    }
    // Back in Portrait, Mailboxes hides again and the list returns to the window's edge.
    waitUntil { selected.frame.minX < 20 && abs(selected.frame.maxX - 384) <= 2 }
    XCTAssertTrue(selected.isSelected)
    attachScreen("Portrait Reply after rotation", of: app, to: self)
    composer.buttons["Discard"].tap()
    let discard = composer.buttons["Discard Draft"]
    XCTAssertTrue(discard.waitForExistence(timeout: 10))
    discard.tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.tap()
    type("Trail", into: search)
    press("\n", in: app)
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
    // #2372: the newest match sits directly under Top Results, above the rest's date section.
    let results = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Top Results")
    )
    .firstMatch
    XCTAssertTrue(results.waitForExistence(timeout: 10))
    let divider = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "October 2025")).firstMatch
    let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Crew 5."))
      .firstMatch
    func topMatchPlaced() {
      waitUntil {
        selected.frame.minY >= results.frame.maxY && divider.frame.minY >= selected.frame.maxY
          && second.frame.minY >= divider.frame.maxY
      }
    }
    topMatchPlaced()
    attachScreen("Portrait Search Results", of: app, to: self)
    rotate(app, to: .landscapeLeft)
    topMatchPlaced()
    attachScreen("Landscape Search Results", of: XCUIScreen.main, to: self)
    rotate(app, to: .portrait)
    closeSearch(app).tap()
    showSidebar(app)
    let settings = app.buttons["Settings"].firstMatch
    waitUntil { settings.isHittable }
    settings.tap()
    XCTAssertTrue(app.buttons[settingsExit].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["Account & Devices"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Check for a New Device"].waitForExistence(timeout: 10))
    attachScreen("Portrait Settings", of: app, to: self)
  }

  private func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
    XCUIDevice.shared.orientation = orientation
    let window = app.windows.firstMatch
    waitUntil { (window.frame.width > window.frame.height) == orientation.isLandscape }
    // Landscape shows Mailboxes beside the list; Portrait hides them again. After a rotation
    // isHittable misreports the sidebar's Settings, so its frame decides.
    let settings = app.buttons.matching(NSPredicate(format: "label == %@", "Settings"))
    waitUntil {
      settings.allElementsBoundByIndex.contains {
        window.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
      } == orientation.isLandscape
    }
  }

  // Brings `text` into the reader's upper half, then rotates to Landscape and back to Portrait;
  // the text stays on screen, and `selection` selected, after each rotation, and back in
  // Portrait the text returns to its place.
  private func readAcrossRotation(
    _ text: XCUIElement, in app: XCUIApplication, keeping selection: XCUIElement? = nil
  ) {
    let window = app.windows.firstMatch
    // The innermost scroll view holding the text: its visible frame, below any header.
    let scrolls = app.scrollViews.containing(NSPredicate(format: "label == %@", text.label))
    let shown = {
      let viewport = scrolls.element(boundBy: max(scrolls.count - 1, 0))
      return text.exists
        && viewport.frame.contains(CGPoint(x: text.frame.midX, y: text.frame.midY))
    }
    for _ in 0..<30 where !shown() || text.frame.midY > window.frame.midY {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.7))
      start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -300)))
    }
    XCTAssertTrue(shown())
    let place = text.frame.midY
    XCTAssertLessThan(place, window.frame.midY)
    for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
      rotate(app, to: orientation)
      waitUntil(shown)
      if let selection { XCTAssertTrue(selection.isSelected) }
      if !orientation.isLandscape { XCTAssertEqual(text.frame.midY, place, accuracy: 80) }
      if orientation.isLandscape {
        // In Landscape an app screenshot draws the Portrait buffer; the screen's is upright.
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        let appearance = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE", default: ""]
        shot.name = "\(text.label) rotated to Landscape (\(appearance))"
        shot.lifetime = .keepAlways
        add(shot)
      } else {
        attachScreen("\(text.label) rotated to Portrait", of: app, to: self)
      }
    }
  }

  // Settings' way back to the Inbox: iPhone's bar offers Open Inbox, iPad's sidebar Back to Mail.
  private var settingsExit: String {
    UIDevice.current.userInterfaceIdiom == .pad ? "Back to Mail" : "Open Inbox"
  }

  private func text(_ value: String, in app: XCUIApplication) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
  }

  // A reader's sender header, which reads its name, address and recipients as one element (#2484).
  private func header(_ value: String, in app: XCUIApplication) -> XCUIElement {
    app.otherElements.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
  }

  private func enter(_ value: String, into field: XCUIElement, in app: XCUIApplication) {
    focus(field) { self.hasFocus(field) }
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type(value, into: field)
    field.typeText("\n")
  }

  // Types one character at a time, confirming each reached the field before the next: the software
  // keyboard drops characters typed in a burst while the field re-renders or, on CI's Xcode 27.0,
  // just after the keyboard first appears (#970). A character still missing after 5 seconds is
  // typed once more (#1510).
  private func type(_ value: String, into field: XCUIElement) {
    var confirmation = ""
    for character in value {
      confirmation += String(character)
      let entered = NSPredicate(format: "value == %@", confirmation)
      for _ in 0..<2 where field.value as? String != confirmation {
        field.typeText(String(character))
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: entered, object: field)], timeout: 5)
      }
      XCTAssertEqual(field.value as? String, confirmation)
    }
  }

  // Opens a Settings destination: iPad selects it in the sidebar; iPhone returns through the
  // pushed destination's system Back to the list of destinations, then pushes it.
  // #3185: Email Accounts' Add Account… opens Add a Mailbox, pushed on iPhone, whose rows act at
  // once, and on iPad a sheet whose row Continue connects. `shown` runs once its rows are listed.
  private func addMailbox(
    _ provider: String, in app: XCUIApplication, shown: () -> Void = {}
  ) {
    let add = app.buttons["Add Account…"]
    XCTAssertTrue(add.waitForExistence(timeout: 15))
    add.tap()
    let row = app.buttons[provider]
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    shown()
    row.tap()
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.buttons["Continue"].tap()
    }
  }

  private func openSettings(_ destination: String, in app: XCUIApplication) {
    let back = app.navigationBars.buttons["BackButton"]
    if UIDevice.current.userInterfaceIdiom == .phone && back.exists {
      back.tap()
    }
    let item = app.buttons[destination]
    XCTAssertTrue(item.waitForExistence(timeout: 15))
    item.tap()
    // iPad's sidebar items are system buttons; the shown destination carries the selected trait
    // (#3166).
    if UIDevice.current.userInterfaceIdiom == .pad {
      waitUntil({ item.isSelected }, timeout: 10)
    }
  }

  // Assistance in the editor needs Mail Assistance Enablement; this build's model is synthetic.
  // iPad's sidebar opens Settings; iPhone's account page is one Back away, in the Mailboxes column.
  private func enableAssistance(_ app: XCUIApplication) {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let account = app.buttons[phone ? "Account" : "Settings"]
    if !phone { showSidebar(app) }
    if phone && (!account.waitForExistence(timeout: 5) || !account.isHittable) {
      app.buttons["Back to Mailboxes"].tap()
    }
    XCTAssertTrue(account.waitForExistence(timeout: 10))
    account.tap()
    openSettings("Privacy & Data", in: app)
    let assistance = app.switches["Mail Assistance"]
    XCTAssertTrue(assistance.waitForExistence(timeout: 15))
    assistance.tap()
    XCTAssertTrue(app.staticTexts["On-device assistance is on."].waitForExistence(timeout: 15))
    app.buttons[settingsExit].tap()
  }

  // This device created the keys; removing the account's iPad first proposes a replacement
  // Recovery Key, and only its confirmation removes the device and rotates the keys.
  private func revocationJourney(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["recovery-key"].waitForExistence(timeout: 15))
    let first = app.staticTexts["recovery-key"].label
    let initialEntry = app.textFields["Last four characters"]
    enter(String(first.suffix(4)), into: initialEntry, in: app)
    app.buttons["Confirm Recovery Key"].tap()
    // The device in hand is listed with its kind and Current Device as one element; the iPad has
    // not reported its kind, so it shows when it was added.
    let kind = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    let rows = app.descendants(matching: .any)
    XCTAssertTrue(
      rows.matching(
        NSPredicate(
          format: "label BEGINSWITH %@ AND label ENDSWITH %@", "\(kind), ",
          ", Current Device, This \(kind)")
      ).firstMatch.waitForExistence(timeout: 15))
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "iPad, Added "))
      .firstMatch
    XCTAssertTrue(row.exists)
    XCTAssertFalse(app.buttons["Remove iPad"].exists)
    keep("Trusted Devices rows", in: app)
    // The device in hand has a detail too, which offers no Remove.
    let inHand = app.buttons.matching(
      NSPredicate(
        format: "label BEGINSWITH %@ AND label ENDSWITH %@", "\(kind), ",
        ", Current Device, This \(kind)")
    ).firstMatch
    inHand.tap()
    XCTAssertTrue(fact("Status, Current Device", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(fact("To remove this \(kind), sign out on it.", in: app).exists)
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Remove "))
        .firstMatch.exists)
    keep("Trusted Device detail, device in hand", in: app)
    leaveDetail(app)
    waitUntil({ inHand.isSelected }, timeout: 10)
    row.tap()
    XCTAssertTrue(app.buttons["Remove iPad"].waitForExistence(timeout: 15))
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label BEGINSWITH %@", "Added, ")
      ).firstMatch.exists)
    XCTAssertTrue(
      fact("Its kind and when it was last active appear after it next syncs.", in: app).exists)
    keep("Trusted Device detail", in: app)
    let proposed = app.staticTexts["revocation-recovery-key"]
    // The system alert explains removal; its Cancel keeps the device without preparing anything.
    func confirm(_ choice: String) {
      XCTAssertTrue(app.buttons["Remove iPad"].waitForExistence(timeout: 15))
      app.buttons["Remove iPad"].tap()
      let dialog = app.alerts["Remove “iPad”?"]
      XCTAssertTrue(dialog.waitForExistence(timeout: 15))
      XCTAssertTrue(
        dialog.staticTexts.containing(
          NSPredicate(format: "label CONTAINS %@", "can’t be erased remotely")
        ).firstMatch.exists)
      keep("Trusted Device removal alert", in: app)
      dialog.buttons[choice].tap()
      XCTAssertTrue(dialog.waitForNonExistence(timeout: 15))
    }
    func prepare() {
      confirm("Remove iPad")
      XCTAssertTrue(proposed.waitForExistence(timeout: 15))
    }
    confirm("Cancel")
    XCTAssertFalse(proposed.exists)
    prepare()
    // Cancelling the prepared removal keeps the device and its detail.
    app.buttons["Cancel"].tap()
    XCTAssertTrue(proposed.waitForNonExistence(timeout: 15))
    prepare()
    // VoiceOver reads the key as 13 groups of four characters.
    let replaced = proposed.label.components(separatedBy: ", ")
    XCTAssertEqual(replaced.map(\.count), Array(repeating: 4, count: 13))
    XCTAssertNotEqual(replaced.joined(), first.filter { $0.isLetter || $0.isNumber })
    keep("Trusted Device prepared removal", in: app)
    let entry = app.textFields["Last four characters of the new Recovery Key"]
    XCTAssertFalse(app.buttons["Remove iPad"].isEnabled)
    enter(replaced.last ?? "", into: entry, in: app)
    app.buttons["Remove iPad"].tap()
    // The removed device's detail closes over the list, which says what happened.
    XCTAssertTrue(text("The device was removed.", in: app).waitForExistence(timeout: 15))
    XCTAssertFalse(row.exists)
    XCTAssertFalse(app.staticTexts["recovery-key"].exists)
    XCTAssertTrue(app.staticTexts["Sync is on"].exists)
    // The relaunch clears the notice.
    keep("Removed another trusted device", in: app)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 15))
    XCTAssertFalse(row.exists)
  }

  // A detail's row or footer, whichever element type reads it.
  private func fact(_ label: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  // Leaves a Settings detail: iPhone's system Back, iPad's Back beside the title.
  private func leaveDetail(_ app: XCUIApplication) {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let back = phone ? app.navigationBars.buttons["BackButton"] : app.buttons["Back"]
    back.tap()
    XCTAssertTrue(back.waitForNonExistence(timeout: 15))
  }

  private func keep(_ name: String, in app: XCUIApplication) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  // Another device removed this one: the relaunch purges the account and explains it.
  private func revokedJourney(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["Connect your mail"].waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["This device was removed"].waitForExistence(timeout: 20))
    XCTAssertTrue(text("cannot be erased remotely", in: app).exists)
    XCTAssertFalse(app.staticTexts["recovery-key"].exists)
    let removed = XCTAttachment(screenshot: app.screenshot())
    removed.name = "Removed by another trusted device"
    removed.lifetime = .keepAlways
    add(removed)
    // A fresh sign-in mints a new device identifier, which waits for a trusted device or the
    // Recovery Key like any new device; it gets no mailbox access meanwhile.
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["Approve this device"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["enrollment-code"].exists)
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertTrue(app.staticTexts["Waiting for approval…"].exists)
      XCTAssertTrue(app.buttons["Use Recovery Key Instead"].exists)
    } else {
      XCTAssertTrue(app.staticTexts["Use your Recovery Key"].exists)
      XCTAssertTrue(app.buttons["Check for Approval"].exists)
    }
    XCTAssertFalse(app.buttons["Gmail"].exists)
    XCTAssertFalse(text("This device cannot join", in: app).exists)
    let gate = XCTAttachment(screenshot: app.screenshot())
    gate.name = "New device waiting for approval after a removal"
    gate.lifetime = .keepAlways
    add(gate)
    // Signing out of the gate leaves nothing of the account on this device.
    app.buttons["Sign Out of This Device"].tap()
    XCTAssertTrue(text("Your other devices", in: app).waitForExistence(timeout: 15))
    app.buttons["Sign Out of This Device"].tap()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 15))
  }

  // Sign-out keeps nothing of the account on this device; deletion ends the account everywhere.
  private func removalJourney(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["recovery-key"].waitForExistence(timeout: 15))
    let key = app.staticTexts["recovery-key"].label
    let entry = app.textFields["Last four characters"]
    enter(String(key.suffix(4)), into: entry, in: app)
    app.buttons["Confirm Recovery Key"].tap()
    XCTAssertTrue(app.staticTexts["Sync is on"].waitForExistence(timeout: 15))
    app.buttons["Sign Out of This Device"].tap()
    XCTAssertTrue(text("Your other devices", in: app).waitForExistence(timeout: 15))
    app.buttons["Sign Out of This Device"].tap()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 20))
    // The keys left with the sign-out, so the account must approve this device again.
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["Approve this device"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.staticTexts["recovery-key"].exists)
    app.buttons["Delete Unwired Account"].tap()
    XCTAssertTrue(text("cannot be undone", in: app).waitForExistence(timeout: 15))
    app.buttons["Delete Permanently"].tap()
    // The deletion's reply is lost (#1173). After relaunch, retrying it confirms the deletion and
    // leaves its confirmation for Welcome.
    XCTAssertTrue(text("Deletion could not be confirmed", in: app).waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Confirm account deletion"].waitForExistence(timeout: 20))
    app.buttons["Delete Permanently"].tap()
    XCTAssertTrue(app.staticTexts["Unwired account deleted"].waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 20))
    // The deleted account cannot be reopened, and this device keeps nothing of it.
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    XCTAssertTrue(app.staticTexts["Unwired account deleted"].waitForExistence(timeout: 15))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Deleted Product Account"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // A `registration-draft-editor` build's new Product Account connects the synthetic Gmail mailbox.
  private func signInToDraftEditor(_ app: XCUIApplication) {
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Google"].tap()
    let recoveryKey = app.staticTexts["recovery-key"]
    XCTAssertTrue(recoveryKey.waitForExistence(timeout: 15))
    let presented = recoveryKey.label
    app.buttons["Choose Another Google Mailbox"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    let entry = app.textFields["Last four characters"]
    enter(String(presented.suffix(4)), into: entry, in: app)
    app.buttons["Confirm Recovery Key"].tap()
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 20))
  }

  // The Tiptap evaluation editor (#818, #819, #820): a new Draft is typed into the packaged page,
  // formatted and edited with assistance, saved with Save Draft through the encrypted Draft store,
  // and reopened after relaunch. Focus, resize and teardown are recorded.
  private func draftEditorJourney(_ app: XCUIApplication) {
    signInToDraftEditor(app)
    enableAssistance(app)
    // The disposable Draft belongs to this run's synthetic Product Account only.
    app.buttons["New Message"].tap()
    let body = app.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    // The controls appear once the page is ready and can move the page; focus it after that.
    waitUntil({ self.pageReady(app) }, timeout: 30)
    // Focus: typing reaches the page only once its editable body holds keyboard focus.
    // The empty editor fills the page; focus its first paragraph rather than the blank center.
    // A tap can land before the page's editor takes focus on a loaded host; tap again then.
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    for _ in 0..<3 where !app.keyboards.firstMatch.exists {
      firstParagraph.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
    }
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    body.typeText("Evaluation paragraph")
    let typed = app.webViews.staticTexts["Evaluation paragraph"]
    XCTAssertTrue(typed.waitForExistence(timeout: 20))
    if UIDevice.current.userInterfaceIdiom == .phone {
      controlsOnKeyboard(app)
      let raised = XCTAttachment(screenshot: app.screenshot())
      raised.name = "Evaluation controls above the keyboard"
      raised.lifetime = .keepAlways
      add(raised)
    }
    // On iPad, open Settings through the composer's palette without finishing this Draft. The
    // iPhone composer is a system sheet, which offers no palette (#2610).
    if UIDevice.current.userInterfaceIdiom == .pad {
      // The Inbox beneath the composer keeps its own Open Command Palette button.
      app.otherElements["composer-overlay"].buttons["Open Command Palette"].tap()
      XCTAssertTrue(app.textFields["Type a command"].waitForExistence(timeout: 10))
      app.buttons["Account"].tap()
      XCTAssertTrue(app.buttons[settingsExit].waitForExistence(timeout: 15))
      XCTAssertFalse(app.buttons["Save Draft"].exists)
      XCTAssertFalse(typed.exists)
      app.buttons[settingsExit].tap()
      XCTAssertTrue(typed.waitForExistence(timeout: 15))
      XCTAssertFalse(app.buttons[settingsExit].exists)
    }
    let focused = XCTAttachment(screenshot: app.screenshot())
    focused.name = "Evaluation editor typed"
    focused.lifetime = .keepAlways
    add(focused)
    // Resize: the page follows a rotation without reloading or losing its text.
    let portrait = app.webViews.firstMatch.frame
    XCUIDevice.shared.orientation = .landscapeLeft
    let rotated = NSPredicate { _, _ in app.webViews.firstMatch.frame.width != portrait.width }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: rotated, object: nil)], timeout: 10),
      .completed)
    XCTAssertTrue(typed.exists)
    let landscape = XCTAttachment(screenshot: app.screenshot())
    landscape.name = "Evaluation editor rotated"
    landscape.lifetime = .keepAlways
    add(landscape)
    // A floating menu can cover the header in landscape; its actions must receive those taps.
    menuControl("Rewrite the message body", from: "Writing tools", in: app).tap()
    XCTAssertTrue(app.buttons["Replace your text with this rewrite"].waitForExistence(timeout: 20))
    XCTAssertFalse(app.staticTexts["Add a recipient before sending."].exists)
    app.buttons["Keep your text and close this suggestion"].tap()
    // On iPad the text tool's review expanded the composer over the window (#2052), and it stays
    // expanded until Collapse.
    if UIDevice.current.userInterfaceIdiom == .pad {
      app.buttons["Collapse"].tap()
      XCTAssertTrue(app.buttons["Expand"].waitForExistence(timeout: 10))
    }
    XCUIDevice.shared.orientation = .portrait
    let restored = NSPredicate { _, _ in app.webViews.firstMatch.frame.width == portrait.width }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 10),
      .completed)
    formattingJourney(app, typed: typed)
    evaluationLinkJourney(app)
    // Teardown: the last round trip reopened the Draft unchanged, so Close removes the page's web
    // view without asking.
    app.buttons["Close"].tap()
    waitUntil { app.webViews.count == 0 }
    XCTAssertFalse(app.buttons["Save Draft"].exists)
    app.terminate()
    app.launch()
    showDrafts(app)
    let draft = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.tap()
    XCTAssertTrue(app.webViews.textViews["Message body"].waitForExistence(timeout: 30))
    // The formatted, rewritten and translated body reopens as it was saved.
    XCTAssertTrue(
      webText("Synthetic translation of local mail.", in: app).waitForExistence(timeout: 15))
    let reopened = XCTAttachment(screenshot: app.screenshot())
    reopened.name = "Evaluation Draft after relaunch"
    reopened.lifetime = .keepAlways
    add(reopened)
    // An unchanged Draft closes without asking.
    app.buttons["Close"].tap()
    waitUntil { app.webViews.count == 0 }
    showAllInboxes(app)
    replyJourney(app)
    inlineImageJourney(app)
  }

  private func webText(_ value: String, in app: XCUIApplication) -> XCUIElement {
    app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
  }

  // #1166: iPhone's floating controls stay above the software keyboard. Its suggestion strip lies
  // outside the keyboard element's frame, so only a hittable control proves it clears the strip.
  private func controlsOnKeyboard(_ app: XCUIApplication, writingTools: Bool = true) {
    let keyboard = app.keyboards.firstMatch
    for name in ["Format", "Add files"] + (writingTools ? ["Writing tools"] : []) {
      let control = app.buttons[name]
      waitUntil {
        keyboard.exists && control.isHittable && control.frame.maxY <= keyboard.frame.minY
      }
    }
  }

  // iPhone shows its Format and writing tools controls, and iPad its format bar, once the page is ready.
  private func pageReady(_ app: XCUIApplication) -> Bool {
    app.buttons["Format"].exists || app.buttons["Undo"].exists
      || app.buttons["More Lists and Links"].exists
  }

  // A formatting or history control: iPad keeps it on the format bar, or in More Lists and Links when
  // the bar is too narrow for it (#2357); iPhone opens the Format panel.
  private func formatControl(_ name: String, in app: XCUIApplication) -> XCUIElement {
    // iPad's keyboard shortcut bar repeats Undo and Redo under `assistant` identifiers.
    let control = app.buttons.matching(
      NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'assistant')", name)
    ).firstMatch
    // The system menu's rows hold the item as a labelled button.
    let item = app.collectionViews.buttons[name]
    let more = app.buttons["More Lists and Links"]
    if !control.isHittable, item.exists || more.isHittable,
      ["Numbered List", "Outdent", "Indent", "Add Link", "Edit Link", "Undo", "Redo"].contains(name)
    {
      if !item.exists {
        more.tap()
        _ = item.waitForExistence(timeout: 10)
      }
      return item
    }
    if !control.exists, app.buttons["Format"].exists {
      app.buttons["Format"].tap()
      _ = control.waitForExistence(timeout: 10)
    }
    return control
  }

  // Whether a format control is on, closing the overflow menu again when a folded bar keeps it there.
  private func formatSelected(_ name: String, in app: XCUIApplication) -> Bool {
    let control = formatControl(name, in: app)
    let selected = control.isSelected
    let item = app.collectionViews.buttons[name]
    if item.exists {
      // A tap outside the system menu, above it, closes it.
      item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(
        CGVector(dx: 0, dy: -60)
      )
      .tap()
      XCTAssertTrue(item.waitForNonExistence(timeout: 5))
    }
    return selected
  }

  // A control in a menu that `menu` opens, such as Writing tools or iPhone's Add files. On iPhone
  // the Format panel takes the menus' place, so it closes first.
  private func menuControl(_ name: String, from menu: String, in app: XCUIApplication)
    -> XCUIElement
  {
    let control = app.buttons[name]
    if !control.exists {
      let closeFormat = app.buttons["Close Format"]
      if closeFormat.exists {
        closeFormat.tap()
        _ = app.buttons[menu].waitForExistence(timeout: 10)
      }
      app.buttons[menu].tap()
      _ = control.waitForExistence(timeout: 10)
    }
    return control
  }

  // Close asks before keeping changes; Save Draft stores the Draft and removes the page.
  private func saveOnClose(_ app: XCUIApplication) {
    app.buttons["Close"].tap()
    let save = app.buttons["Save Draft"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    let asked = XCTAttachment(screenshot: app.screenshot())
    asked.name = "Evaluation editor Close"
    asked.lifetime = .keepAlways
    add(asked)
    save.tap()
    waitUntil { app.webViews.count == 0 }
  }

  // Double-taps a word in the page until the page reports a selection: a double tap on an already
  // selected word can collapse it instead.
  private func selectWord(_ app: XCUIApplication, selected: @escaping () -> Bool) {
    for _ in 0..<3 where !selected() {
      app.webViews.staticTexts.firstMatch.doubleTap()
      _ = XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in selected() }, object: nil)
        ],
        timeout: 10)
    }
    XCTAssertTrue(selected())
  }

  // #970: editing the query never trades search for the Inbox. Clearing it, then replacing it in
  // bursts of keystrokes, keeps the focused field above the keyboard with Close Search beside it,
  // and the list follows the latest query.
  private func verifyStableSearchEdits(
    _ app: XCUIApplication, search: XCUIElement, maya: XCUIElement
  ) {
    let keyboard = app.keyboards.firstMatch
    let oliver = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Oliver Park"))
      .firstMatch
    let topResults = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Top Results")
    ).firstMatch
    let edit = { (keys: String, query: String) in
      search.typeText(keys)
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [
            XCTNSPredicateExpectation(
              predicate: NSPredicate(format: "value == %@", query.isEmpty ? "Search" : query),
              object: search)
          ], timeout: 10),
        .completed)
    }
    let searching = {
      XCTAssertTrue(self.closeSearch(app).exists)
      XCTAssertTrue(keyboard.exists)
      XCTAssertEqual(search.value(forKey: "hasKeyboardFocus") as? Bool, true)
      XCTAssertLessThanOrEqual(search.frame.maxY, keyboard.frame.minY)
    }
    let delete = { (count: Int) in String(repeating: XCUIKeyboardKey.delete.rawValue, count: count)
    }
    // A cleared query leaves a blank list rather than the Inbox's rows.
    edit(delete(4), "")
    waitUntil { !topResults.exists }
    XCTAssertFalse(maya.exists)
    XCTAssertFalse(oliver.exists)
    searching()
    edit("Oliver", "Oliver")
    waitUntil { topResults.exists && oliver.exists }
    XCTAssertFalse(maya.exists)
    searching()
    edit(delete(6) + "zzqx", "zzqx")
    // #2435: both idioms show No Results with the query; iPhone keeps the saved-search line, and
    // iPad, as the Mac, names the scope and suggests fewer words.
    XCTAssertTrue(text("No Results", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(
      text(
        UIDevice.current.userInterfaceIdiom == .phone
          ? "No mail saved on this device matches “zzqx”"
          : "matches “zzqx”. Check the spelling or search for fewer words.",
        in: app
      ).exists)
    XCTAssertFalse(topResults.exists)
    XCTAssertFalse(oliver.exists)
    searching()
    edit(delete(4) + "Maya", "Maya")
    waitUntil { topResults.exists && maya.exists }
    XCTAssertFalse(oliver.exists)
    searching()
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Search results after replacing the query"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // #1070: a launch with a saved account shows no Welcome before `settled`. Queries run back to
  // back, since an expectation's 1-second polling would miss a brief flash.
  private func waitWithoutWelcome(for settled: XCUIElement..., in app: XCUIApplication) {
    let welcome = app.staticTexts["Your mail,\non your devices."]
    let deadline = Date().addingTimeInterval(20)
    let shown = { settled.contains { $0.exists } }
    while !shown() && Date() < deadline {
      XCTAssertFalse(welcome.exists, "Welcome showed before the saved account's page")
    }
    XCTAssertTrue(shown())
  }

  // #3407: on iPhone a relaunch shows the reader of the message the scene last saved as selected
  // over the list (#3406), and Back returns to the list. iPad lists the rows beside the reader.
  private func leaveRestoredReader(_ header: XCUIElement, in app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    waitWithoutWelcome(for: header, in: app)
    app.navigationBars.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch.tap()
  }

  // #2363: on iPad the sidebar toggle, the Command Input and the reader toolbar share the top row's
  // centre line.
  private func verifyTopRowCentreLine(_ app: XCUIApplication) {
    let toggle = app.buttons.matching(
      NSPredicate(format: "label IN %@", ["Hide Sidebar", "Show Sidebar"])
    ).firstMatch
    let input = app.buttons["Open Command Palette"].firstMatch
    // The preview reader's toolbar holds only its read state.
    let read = app.buttons.matching(
      NSPredicate(format: "label IN %@", ["Mark as Read", "Mark as Unread"])
    ).firstMatch
    for element in [toggle, input, read] {
      XCTAssertTrue(element.waitForExistence(timeout: 10))
    }
    for element in [toggle, input] {
      XCTAssertEqual(element.frame.midY, read.frame.midY, accuracy: 0.5, element.debugDescription)
    }
  }

  private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 20) {
    let met = NSPredicate { _, _ in condition() }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: met, object: nil)], timeout: timeout),
      .completed)
  }

  // #819: formatting, Undo and Redo, and reviewed assistance results act on the page's selection;
  // each accepted result is one edit that one Undo reverts and Redo restores.
  private func formattingJourney(_ app: XCUIApplication, typed: XCUIElement) {
    // Select the whole paragraph, so every word of it is bold when the Draft reopens. A triple tap
    // can leave only a caret on a loaded host; the edit menu appears once text is selected.
    let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Copy"))
      .firstMatch
    for _ in 0..<3 where !copy.exists {
      typed.tap(withNumberOfTaps: 3, numberOfTouches: 1)
      _ = copy.waitForExistence(timeout: 5)
    }
    XCTAssertTrue(copy.exists)
    let bold = formatControl("Bold", in: app)
    bold.tap()
    waitUntil { bold.isSelected }
    formatControl("Numbered List", in: app).tap()
    waitUntil { self.formatSelected("Numbered List", in: app) }
    formatControl("Undo", in: app).tap()
    waitUntil { !self.formatSelected("Numbered List", in: app) }
    formatControl("Redo", in: app).tap()
    waitUntil { self.formatSelected("Numbered List", in: app) }
    let formatted = XCTAttachment(screenshot: app.screenshot())
    formatted.name = "Evaluation editor formatted"
    formatted.lifetime = .keepAlways
    add(formatted)

    // Reopen an existing formatted Draft before transformations, then check its selected marks.
    reopenDraft(app)
    webText("Evaluation paragraph", in: app).doubleTap()
    waitUntil {
      self.formatControl("Bold", in: app).isSelected
        && self.formatSelected("Numbered List", in: app)
    }
    assistanceRoundTrips(
      app, result: "Synthetic rewrite of local mail.", apply: "Replace your text with this rewrite",
      boldAfterApply: true
    ) {
      selectWord(app) {
        self.menuControl("Rewrite the selected text", from: "Writing tools", in: app).exists
      }
      app.buttons["Rewrite the selected text"].tap()
    }
    assistanceRoundTrips(
      app, result: "Synthetic rewrite of local mail.", apply: "Replace your text with this rewrite",
      boldAfterApply: false
    ) {
      app.webViews.textViews["Message body"].tap()
      let rewrite = menuControl("Rewrite the message body", from: "Writing tools", in: app)
      XCTAssertTrue(rewrite.waitForExistence(timeout: 15))
      rewrite.tap()
    }
    assistanceRoundTrips(
      app, result: "Synthetic translation of local mail.",
      apply: "Replace the selected text with this translation", boldAfterApply: false
    ) {
      selectWord(app) {
        self.menuControl("Translate the selected text", from: "Writing tools", in: app).isEnabled
      }
      app.buttons["Translate the selected text"].tap()
      // On a loaded iPad the first tap on a language can be lost; choose it again until it applies.
      for _ in 0..<3 where !app.staticTexts["Synthetic translation of local mail."].exists {
        menuControl("German", from: "Translate into", in: app).tap()
        _ = app.staticTexts["Synthetic translation of local mail."].waitForExistence(timeout: 10)
      }
      let translated = XCTAttachment(screenshot: app.screenshot())
      translated.name = "Evaluation translation ready"
      translated.lifetime = .keepAlways
      add(translated)
    }
    let accepted = XCTAttachment(screenshot: app.screenshot())
    accepted.name = "Evaluation editor after rewrite and translation"
    accepted.lifetime = .keepAlways
    add(accepted)
  }

  // #2866: the Link Editor links the translated paragraph as one edit that one Undo reverts and
  // Redo restores, and the link survives saving, relaunch and reopening.
  private func evaluationLinkJourney(_ app: XCUIApplication) {
    // The translation replaced one word of the paragraph, so the page names the whole paragraph.
    let paragraph = webText("Synthetic translation of local mail.", in: app).label
    let link = app.webViews.links[paragraph]
    let pageText = { app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label } }
    let unlinked = pageText()
    let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Copy"))
      .firstMatch
    let destination = app.textFields["Link"]
    let text = app.textFields["Text"]
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    // A triple tap on a loaded host can select only a word; close the editor and select again.
    for _ in 0..<3 where !(destination.exists && text.value as? String == paragraph) {
      if destination.exists { dismissLinkEditor(app, field: destination, pad: pad) }
      for attempt in 0..<3 where attempt == 0 || !copy.exists {
        webText(paragraph, in: app).tap(withNumberOfTaps: 3, numberOfTouches: 1)
        _ = copy.waitForExistence(timeout: 5)
      }
      let addLink = formatControl("Add Link", in: app)
      waitUntil { addLink.isEnabled }
      addLink.tap()
      XCTAssertTrue(destination.waitForExistence(timeout: 10))
    }
    waitForFocus(destination)
    XCTAssertEqual(text.value as? String, paragraph)
    let empty = destination.value as? String
    XCTAssertTrue(empty == nil || empty == "" || empty == destination.placeholderValue)
    XCTAssertFalse(app.buttons["Remove Link"].exists)
    submit("https://example.com", into: destination, in: app)
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    XCTAssertTrue(link.waitForExistence(timeout: 10))
    // Edit Link offers Remove Link and the saved destination; closing it changes nothing.
    let editLink = { (shot: String) in
      let edit = self.formatControl("Edit Link", in: app)
      self.waitUntil { edit.isEnabled }
      edit.tap()
      XCTAssertTrue(app.buttons["Remove Link"].waitForExistence(timeout: 10))
      XCTAssertEqual(destination.value as? String, "https://example.com")
      let linked = XCTAttachment(screenshot: app.screenshot())
      linked.name = shot
      linked.lifetime = .keepAlways
      self.add(linked)
      self.dismissLinkEditor(app, field: destination, pad: pad)
    }
    editLink("Evaluation Edit Link")

    formatControl("Undo", in: app).tap()
    waitUntil { !link.exists && pageText() == unlinked }
    XCTAssertTrue(formatControl("Add Link", in: app).waitForExistence(timeout: 10))
    formatControl("Redo", in: app).tap()
    XCTAssertTrue(link.waitForExistence(timeout: 10))
    reopenDraft(app)
    XCTAssertTrue(link.waitForExistence(timeout: 15))
    // A tap puts the caret in the reopened link, which the page never opens.
    link.tap()
    editLink("Evaluation Edit Link after relaunch")
  }

  // Close, relaunch and reopen through the native encrypted Draft store, not mounted history.
  private func reopenDraft(_ app: XCUIApplication, titled title: String = "") {
    saveOnClose(app)
    app.terminate()
    app.launch()
    showDrafts(app)
    // A Draft row names its subject; without a title, the only Draft so far.
    // CONTAINS never matches an empty string, so an untitled reopen matches the prefix alone.
    let draft = app.buttons.matching(
      title.isEmpty
        ? NSPredicate(format: "label BEGINSWITH %@", "Draft.")
        : NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Draft.", title)
    ).firstMatch
    // Restoring the session after a launch can take a while on a loaded host.
    XCTAssertTrue(draft.waitForExistence(timeout: 45))
    // Rows can still move while the restored list settles; tap the row once it stays in place.
    var placed = draft.frame
    for _ in 0..<10 {
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      if draft.frame == placed { break }
      placed = draft.frame
    }
    // Right after launch the Inbox can redraw its rows under a tap on a loaded host; tap again then.
    // iPad can restore another open Draft at launch, so the requested row is always tapped first.
    let ready = NSPredicate { _, _ in self.pageReady(app) }
    draft.tap()
    for _ in 0..<2
    where XCTWaiter.wait(
      for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 20) != .completed
    {
      if app.webViews.count == 0 {
        draft.tap()
      }
    }
    XCTAssertTrue(pageReady(app))
  }

  // Each operation saves/reopens its undone state, then repeats and saves/reopens its redone state.
  // Comparing all page text also checks surrounding authored content, not only the result substring.
  private func assistanceRoundTrips(
    _ app: XCUIApplication, result: String, apply: String, draft title: String = "",
    numbered: Bool = true, boldAfterApply: Bool, start: () -> Void
  ) {
    for leaveUndone in [true, false] {
      let original = app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label }
      let originalBold = formatControl("Bold", in: app).isSelected
      start()
      XCTAssertTrue(app.staticTexts[result].waitForExistence(timeout: 15))
      let accept = app.buttons[apply]
      XCTAssertTrue(accept.waitForExistence(timeout: 15))
      accept.tap()
      waitUntil { app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label } != original }
      waitUntil {
        app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " ")
          .contains(result)
      }
      let accepted = app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label }
      waitUntil {
        self.formatSelected("Numbered List", in: app) == numbered
          && self.formatControl("Bold", in: app).isSelected == boldAfterApply
      }
      waitUntil { self.formatControl("Undo", in: app).isEnabled }
      formatControl("Undo", in: app).tap()
      waitUntil { app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label } == original }
      waitUntil {
        self.formatSelected("Numbered List", in: app) == numbered
          && self.formatControl("Bold", in: app).isSelected == originalBold
      }
      if !leaveUndone {
        waitUntil { self.formatControl("Redo", in: app).isEnabled }
        formatControl("Redo", in: app).tap()
        waitUntil { app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label } == accepted }
        waitUntil {
          self.formatSelected("Numbered List", in: app) == numbered
            && self.formatControl("Bold", in: app).isSelected == boldAfterApply
        }
      }
      reopenDraft(app, titled: title)
      // The reopened page replaces any editor shown at launch once it has loaded.
      let expected = leaveUndone ? original : accepted
      waitUntil { app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label } == expected }
      let expectedBold = leaveUndone ? originalBold : boldAfterApply
      waitUntil {
        self.formatSelected("Numbered List", in: app) == numbered
          && self.formatControl("Bold", in: app).isSelected == expectedBold
      }
    }
  }

  // A reply suggestion replaces the whole authored body of a Reply Draft in the page.
  private func replyJourney(_ app: XCUIApplication) {
    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Garden plans for spring")
    ).firstMatch
    // On iPhone the closed composer leaves the reader route; go back to the Inbox.
    let back = app.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch
    if !message.waitForExistence(timeout: 5), back.exists {
      back.tap()
    }
    XCTAssertTrue(message.waitForExistence(timeout: 15))
    message.tap()
    // iPhone drops a Reply tap that lands while the reader is still being pushed; its rendered
    // body shows the push has settled.
    XCTAssertTrue(webText("seed order", in: app).waitForExistence(timeout: 15))
    app.buttons["Reply"].tap()
    if app.buttons["Reply All"].waitForExistence(timeout: 2) {
      // iPhone's Reply sheet names the sender beside its Close button.
      XCTAssertTrue(app.buttons["Close"].exists)
      let sheet = XCTAttachment(screenshot: app.screenshot())
      sheet.name = "Reply sheet"
      sheet.lifetime = .keepAlways
      add(sheet)
      app.scrollViews.containing(.button, identifier: "Reply All").firstMatch.buttons["Reply"].tap()
    }
    // The controls appear once the page has loaded and can take the accepted reply.
    waitUntil({ self.pageReady(app) }, timeout: 30)
    let suggest = menuControl(
      "Suggest a reply to the quoted message", from: "Writing tools", in: app)
    XCTAssertTrue(suggest.waitForExistence(timeout: 30))
    // Writing tools stay closed until a round trip opens them again.
    app.buttons["Writing tools"].tap()
    assistanceRoundTrips(
      app, result: "Synthetic reply to local mail.",
      apply: "Replace your reply with this suggestion",
      draft: "Garden plans for spring", numbered: false, boldAfterApply: false
    ) {
      self.menuControl("Suggest a reply to the quoted message", from: "Writing tools", in: app)
        .tap()
    }
    let reply = XCTAttachment(screenshot: app.screenshot())
    reply.name = "Evaluation editor reply suggestion"
    reply.lifetime = .keepAlways
    add(reply)
    app.buttons["Close"].tap()
    waitUntil { app.webViews.count == 0 }
  }

  // #820: a photo from the system picker goes inline through native import. Typing around it, turning it
  // into an Attachment from its context menu and back with Undo and Redo, and reopening after
  // relaunch keep its Draft Asset; the page shows the native thumbnail once its bytes verify.
  private func inlineImageJourney(_ app: XCUIApplication) {
    let newMessage = app.buttons["New Message"]
    let back = app.buttons.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    ).firstMatch
    if !newMessage.waitForExistence(timeout: 5), back.exists {
      back.tap()
    }
    XCTAssertTrue(newMessage.waitForExistence(timeout: 15))
    newMessage.tap()
    waitUntil({ self.pageReady(app) }, timeout: 30)
    let body = app.webViews.textViews["Message body"]
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    for _ in 0..<3 where !app.keyboards.firstMatch.exists {
      firstParagraph.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
    }
    body.typeText("Before ")
    XCTAssertTrue(webText("Before", in: app).waitForExistence(timeout: 20))
    // The runner adds a 600 × 400 photo to the Simulator's library; any library photo is wider
    // than the page's placeholder once its 256-point thumbnail shows. Insert Image places it at
    // the page's selection.
    menuControl("Insert Image", from: "Add files", in: app).tap()
    let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 30))
    photo.tap()
    let addPhoto = app.buttons["Add"]
    if addPhoto.waitForExistence(timeout: 5) {
      addPhoto.tap()
    }
    let image = app.webViews.images.firstMatch
    XCTAssertTrue(image.waitForExistence(timeout: 30))
    waitUntil { image.frame.width > 60 }
    body.typeText(" after")
    XCTAssertTrue(webText("after", in: app).waitForExistence(timeout: 20))
    let inserted = XCTAttachment(screenshot: app.screenshot())
    inserted.name = "Evaluation editor inline image"
    inserted.lifetime = .keepAlways
    add(inserted)
    // The Inline Image becomes an Attachment from its chip's context menu, and back, each one edit
    // Undo and Redo step through.
    let thumbnail = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Inline image "))
      .firstMatch
    XCTAssertTrue(thumbnail.waitForExistence(timeout: 30))
    let name = String(thumbnail.label.dropFirst("Inline image ".count))
    let chip = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), ")).firstMatch
    thumbnail.press(forDuration: 1.2)
    let toAttachment = app.buttons["Attach Instead"]
    XCTAssertTrue(toAttachment.waitForExistence(timeout: 15))
    let menu = XCTAttachment(screenshot: app.screenshot())
    menu.name = "Evaluation editor image context menu"
    menu.lifetime = .keepAlways
    add(menu)
    toAttachment.tap()
    waitUntil { app.webViews.images.count == 0 }
    XCTAssertTrue(chip.waitForExistence(timeout: 15))
    chip.press(forDuration: 1.2)
    let toInline = app.buttons["Show Inline"]
    XCTAssertTrue(toInline.waitForExistence(timeout: 15))
    let attached = XCTAttachment(screenshot: app.screenshot())
    attached.name = "Evaluation editor image as Attachment"
    attached.lifetime = .keepAlways
    add(attached)
    toInline.tap()
    waitUntil { app.webViews.images.count == 1 }
    formatControl("Undo", in: app).tap()
    waitUntil { app.webViews.images.count == 0 }
    formatControl("Redo", in: app).tap()
    waitUntil { app.webViews.images.count == 1 }
    let typed = app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label }
    // Reopened from encrypted storage, the image keeps its place and shows its thumbnail again.
    reopenDraft(app)
    waitUntil { app.webViews.staticTexts.allElementsBoundByIndex.map { $0.label } == typed }
    let reopened = app.webViews.images.firstMatch
    XCTAssertTrue(reopened.waitForExistence(timeout: 30))
    waitUntil { reopened.frame.width > 60 }
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Evaluation Draft with inline image after relaunch"
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["Close"].tap()
    waitUntil { app.webViews.count == 0 }
  }

  // #626: the core mail loop by hardware keyboard wherever the app offers a keyboard path, over the
  // registration-performance build's Microsoft mailbox, with XCTest's accessibility audit of each
  // screen in the runner's appearance. Opening the Command Palette, opening a row and placing the
  // caret in a new reply still need touch (#849). Every audit issue is printed, and one outside
  // knownAccessibilityGap fails the journey.
  // #1928: an IMAP server that marks no Spam or Trash folder leaves its connection out of All Mail
  // until the person chooses both, from the All Mail notice or Settings › Email Accounts. The
  // runner's appearance names each capture for comparison with the Light and Dark frames.
  private func imapFoldersJourney(_ app: XCUIApplication) throws {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let address = "pat@example.invalid"
    let appearance = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE", default: ""]
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "\(name) (\(appearance))"
      shot.lifetime = .keepAlways
      add(shot)
    }
    func row(_ label: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }
    // iPad's sidebar opens Settings and lists All Mail; on iPhone, Account and All Mail are in the
    // Mailboxes column, one Back away.
    func showMailboxes() {
      if !phone { showSidebar(app) }
      let account = app.buttons["Account"]
      if phone && (!account.waitForExistence(timeout: 5) || !account.isHittable) {
        app.buttons["Back to Mailboxes"].tap()
      }
    }
    func openEmailAccounts() {
      showMailboxes()
      let settings = app.buttons[phone ? "Account" : "Settings"]
      XCTAssertTrue(settings.waitForExistence(timeout: 10))
      settings.tap()
      openSettings("Email Accounts", in: app)
    }
    // iPhone rows name the connection and carry the folders as their value; iPad rows end in a
    // push button beside the visible summary. The row is scrolled into view for its capture.
    func settingsRow(_ action: String, _ summary: String) -> XCUIElement {
      let row = phone ? app.buttons[address] : app.buttons["\(action) \(address)"]
      XCTAssertTrue(row.waitForExistence(timeout: 20))
      for _ in 0..<5 where !row.isHittable { app.swipeUp() }
      if phone {
        XCTAssertEqual(row.value as? String, summary)
      } else {
        XCTAssertTrue(text(summary, in: app).exists)
      }
      return row
    }
    // #3090: a focused field, or what is scrolled to beside it, stays above the software keyboard.
    func clearOfKeyboard(_ element: XCUIElement) {
      XCTAssertTrue(app.keyboards.firstMatch.exists)
      let clear = NSPredicate { _, _ in element.frame.maxY <= self.keyboardTop(app) }
      XCTAssertEqual(
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: clear, object: nil)], timeout: 5),
        .completed, "\(element) is behind the software keyboard")
    }
    func choose(_ role: String, _ folder: String) {
      app.buttons[role].tap()
      let item = app.buttons[folder].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.tap()
      waitUntil { app.buttons[role].value as? String == folder }
    }
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Apple"].tap()
    XCTAssertTrue(app.buttons["Gmail"].waitForExistence(timeout: 15))
    // #3139: each provider row is a system button.
    capture("Mailbox providers")
    app.buttons["Gmail"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    enter(
      String(app.staticTexts["recovery-key"].label.suffix(4)),
      into: app.textFields["Last four characters"], in: app)
    app.buttons["Confirm Recovery Key"].tap()
    XCTAssertTrue(row("Garden plans for spring").waitForExistence(timeout: 20))

    openEmailAccounts()
    addMailbox("Other IMAP Account", in: app) { capture("Add a Mailbox") }
    // #2189: an address at a catalogued provider fills in its servers and says so; clearing it
    // empties them again for manual entry.
    let email = app.textFields["Email address"]
    let catalogued = "pat@seznam.cz"
    focus(email) { self.hasFocus(email) }
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    clearOfKeyboard(email)
    enter(catalogued, into: email, in: app)
    // Return ends editing, so no field is left behind the keyboard.
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
    let found = text("Found server settings for seznam.cz.", in: app)
    XCTAssertTrue(found.waitForExistence(timeout: 15))
    XCTAssertEqual(app.textFields["IMAP server"].value as? String, "imap.seznam.cz")
    XCTAssertEqual(app.textFields["SMTP server"].value as? String, "smtp.seznam.cz")
    if app.keyboards.firstMatch.exists { press("\n", in: app) }
    for _ in 0..<5 where !found.isHittable { app.swipeUp() }
    capture("Catalogued provider found")
    // Tapping the field scrolls it back into view (a swipe down would dismiss Settings); tapping
    // its trailing end then leaves the caret after the address.
    focus(email) { self.hasFocus(email) }
    email.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    // An empty field's value is its placeholder.
    for _ in 0..<catalogued.count + 3
    where !["", "Email address"].contains(email.value as? String ?? "") {
      email.typeText(XCUIKeyboardKey.delete.rawValue)
    }
    XCTAssertTrue(found.waitForNonExistence(timeout: 15))
    XCTAssertNotEqual(app.textFields["IMAP server"].value as? String, "imap.seznam.cz")
    for (field, value) in [
      ("Email address", address), ("User name", "pat"), ("IMAP server", "imap.example.invalid"),
      ("SMTP server", "smtp.example.invalid"),
    ] {
      enter(value, into: app.textFields[field], in: app)
    }
    // #3162: SMTP security is a system pop-up; choosing from its menu changes the row's value.
    if app.keyboards.firstMatch.exists { press("\n", in: app) }
    let tls = app.buttons["SMTP security: SSL/TLS"]
    let starttls = app.buttons["SMTP security: STARTTLS"]
    for _ in 0..<5 where !tls.isHittable { app.swipeUp() }
    capture("SMTP security pop-up")
    tls.tap()
    XCTAssertTrue(app.buttons["STARTTLS"].firstMatch.waitForExistence(timeout: 10))
    capture("SMTP security menu")
    app.buttons["STARTTLS"].firstMatch.tap()
    XCTAssertTrue(starttls.waitForExistence(timeout: 10))
    starttls.tap()
    XCTAssertTrue(app.buttons["SSL/TLS"].firstMatch.waitForExistence(timeout: 10))
    app.buttons["SSL/TLS"].firstMatch.tap()
    XCTAssertTrue(tls.waitForExistence(timeout: 10))
    let password = app.secureTextFields["Password"]
    focus(password) { self.hasFocus(password) }
    password.typeText("synthetic")
    clearOfKeyboard(password)
    // Connect, below the form, scrolls into reach while the keyboard stays open.
    let connect = app.buttons["Connect"]
    for _ in 0..<5 where connect.frame.maxY > keyboardTop(app) { app.swipeUp() }
    clearOfKeyboard(connect)
    capture("IMAP form Connect above the keyboard")
    connect.tap()
    if phone {
      // #1929: the connection's actions are full-width rows below its address, which keeps the
      // row's width. Rows at large text sizes meet at fractional points.
      let enterPassword = app.buttons["Enter the Password for \(address) Again"]
      let remove = app.buttons["Remove \(address)"]
      XCTAssertTrue(enterPassword.waitForExistence(timeout: 15))
      let connection = app.staticTexts[address].firstMatch.frame
      XCTAssertGreaterThanOrEqual(enterPassword.frame.minY, connection.maxY - 0.5)
      XCTAssertGreaterThanOrEqual(remove.frame.minY, enterPassword.frame.maxY - 0.5)
      XCTAssertGreaterThan(connection.width, app.windows.firstMatch.frame.width / 2)
      XCTAssertGreaterThan(remove.frame.width, app.windows.firstMatch.frame.width * 0.8)
      capture("Settings IMAP connection")
      try audit(app, "Email Accounts")
    }
    let needed = "Spam and Trash not chosen · not in All Mail"
    _ = settingsRow("Choose Folders…", needed)
    capture("Settings folders not chosen")
    app.buttons[settingsExit].tap()

    showMailboxes()
    let allMail = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All Mail'"))
      .firstMatch
    XCTAssertTrue(allMail.waitForExistence(timeout: 10))
    allMail.tap()
    XCTAssertTrue(text("\(address) isn’t included", in: app).waitForExistence(timeout: 20))
    XCTAssertFalse(row("Welcome to IMAP").exists)
    capture("All Mail notice")
    let chooseFolders = app.buttons["Choose Folders…"]
    chooseFolders.tap()
    let save = app.buttons["Save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    // Nothing is chosen for the person, and Save waits for both folders.
    XCTAssertEqual(app.buttons["Spam"].value as? String, "Choose a Folder")
    XCTAssertEqual(app.buttons["Trash"].value as? String, "Choose a Folder")
    XCTAssertFalse(save.isEnabled)
    capture("Folder sheet empty")
    try audit(app, "Choose Spam and Trash Folders")
    app.buttons["Close"].tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    XCTAssertTrue(chooseFolders.exists)

    chooseFolders.tap()
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    choose("Spam", "Bulk Mail")
    choose("Trash", "Deleted Messages")
    XCTAssertTrue(save.isEnabled)
    capture("Folder sheet chosen")
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 15))
    // The connection joins All Mail without its Spam's or Trash's messages.
    XCTAssertTrue(row("Welcome to IMAP").waitForExistence(timeout: 20))
    XCTAssertFalse(text("\(address) isn’t included", in: app).exists)
    XCTAssertFalse(row("Unwanted offer").exists)
    XCTAssertFalse(row("Old receipt").exists)
    capture("All Mail with the connection")

    // #2902: the IMAP message's Folders lists the connection's folders, in the system popover on
    // iPad, which one tap outside and Escape (Command-period, #1396) close, and in the system Move
    // sheet on iPhone, which Close and a downward swipe close. It then asks to move it to Spam.
    row("Welcome to IMAP").tap()
    let folders = app.buttons["Folders"]
    let spam = app.buttons["Move to Bulk Mail"]
    XCTAssertTrue(folders.waitForExistence(timeout: 10))
    for close in phone ? ["Close", "swipe"] : ["tap", "Escape"] {
      folders.tap()
      XCTAssertTrue(spam.waitForExistence(timeout: 10))
      _ = settledFrame(of: spam)
      XCTAssertTrue(app.buttons["Move to Sent Messages"].exists)
      XCTAssertTrue(app.buttons["Move to Deleted Messages"].exists)
      // The message's own folder is listed, selected and unavailable.
      let current = app.buttons.matching(
        NSPredicate(format: "label == %@ AND selected == YES", "Inbox")
      ).firstMatch
      XCTAssertTrue(current.exists)
      XCTAssertFalse(current.isEnabled)
      if close == "Close" || close == "tap" {
        let name = phone ? "Move sheet" : "Folders popover"
        capture(name)
        // #2931: the picker stays shown, its folders and Close in reach, through a turn to
        // Landscape and back. An app screenshot draws the landscape window turned and clipped.
        let window = app.windows.firstMatch
        let reach =
          [spam, app.buttons["Move to Deleted Messages"]] + (phone ? [app.buttons["Close"]] : [])
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
          XCUIDevice.shared.orientation = orientation
          waitUntil { (window.frame.width > window.frame.height) == orientation.isLandscape }
          _ = settledFrame(of: spam)
          for control in reach { waitUntil { control.exists && control.isHittable } }
          if orientation.isLandscape {
            attachScreen("\(name) in Landscape", of: XCUIScreen.main, to: self)
          }
        }
      }
      switch close {
      case "Close": app.buttons["Close"].tap()
      case "swipe":
        let start = text("Move this message to another folder.", in: app)
          .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 500)))
      case "tap":
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
      default: app.typeKey(".", modifierFlags: .command)
      }
      XCTAssertTrue(spam.waitForNonExistence(timeout: 5), "Folders stayed open after \(close)")
    }
    folders.tap()
    XCTAssertTrue(spam.waitForExistence(timeout: 10))
    if phone {
      // #2943: the Move sheet's search, at its foot, rises above the software keyboard, and the
      // folders it finds stay in reach above it.
      let search = app.textFields["Search"]
      focus(search) { self.hasFocus(search) }
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
      type("bulk", into: search)
      // Bulk Mail is the only folder left, so it is the only row to keep above the keyboard.
      waitUntil {
        !app.buttons["Move to Sent Messages"].exists
          && !app.buttons["Move to Deleted Messages"].exists
          && !app.buttons.matching(
            NSPredicate(format: "label == %@ AND selected == YES", "Inbox")
          ).firstMatch.exists
      }
      _ = settledFrame(of: search)
      XCTAssertLessThanOrEqual(search.frame.maxY, keyboardTop(app))
      XCTAssertTrue(spam.isHittable)
      XCTAssertLessThanOrEqual(spam.frame.maxY, keyboardTop(app))
      capture("Move sheet search")
    }
    spam.tap()
    // The reader closes and the list reports the move at once, before the server answers. The
    // synthetic server discards moves; mail-core's imap-organize tests cover the server's side.
    XCTAssertTrue(text("Moved: “Welcome to IMAP”.", in: app).waitForExistence(timeout: 15))
    XCTAssertFalse(folders.exists)
    capture("Moved to Spam")

    // #2942: a message larger than a message read allows opens without its body, so the iPhone
    // reader offers no Reply sheet and keeps More, which opens the system menu (#2158).
    if phone {
      row("Conference recording").tap()
      let tooLarge = text("This message is too large to open on this device.", in: app)
      XCTAssertTrue(tooLarge.waitForExistence(timeout: 15))
      XCTAssertFalse(app.buttons["Reply"].exists)
      let more = app.buttons["More"]
      XCTAssertTrue(more.exists)
      let unread = app.buttons["Mark as Unread"]
      // The menu opens upward from the toolbar, so its first item, Pin, is nearest the button and
      // Delete, in its own section, is farthest. It offers nothing else this message lacks.
      let items = ["Pin", "Mark as Unread", "Move to Spam", "Move to…", "Delete"]
      func checkMenu() {
        XCTAssertTrue(unread.waitForExistence(timeout: 10))
        let rows = items.map { app.buttons[$0].firstMatch }
        for (item, row) in zip(items, rows) { XCTAssertTrue(row.exists, "More lacks \(item)") }
        for (lower, upper) in zip(rows, rows.dropFirst()) {
          XCTAssertGreaterThan(lower.frame.midY, upper.frame.midY, upper.label)
        }
        for absent in ["Unpin", "Mark as Read", "Not Spam", "Move to Inbox", "Labels"] {
          XCTAssertFalse(app.buttons[absent].exists, "More offers \(absent)")
        }
      }
      more.tap()
      checkMenu()
      capture("More menu")
      // A tap beside the menu closes it and runs nothing: the same message stays open, read and
      // unpinned.
      app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
      XCTAssertTrue(unread.waitForNonExistence(timeout: 5), "More stayed open after a tap beside")
      XCTAssertTrue(text("Conference recording", in: app).exists)
      more.tap()
      checkMenu()
      unread.tap()
      more.tap()
      let read = app.buttons["Mark as Read"]
      XCTAssertTrue(read.waitForExistence(timeout: 10))
      capture("More menu after Mark as Unread")
      read.tap()
      XCTAssertTrue(read.waitForNonExistence(timeout: 5))
      app.navigationBars.buttons["BackButton"].tap()
      // The Inbox has its own More since #3533, so the reader's notice shows that it closed.
      XCTAssertTrue(tooLarge.waitForNonExistence(timeout: 10))
    }

    openEmailAccounts()
    let change = settingsRow("Change…", "Spam: Bulk Mail · Trash: Deleted Messages · chosen by you")
    capture("Settings folders chosen")
    change.tap()
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    XCTAssertEqual(app.buttons["Spam"].value as? String, "Bulk Mail")
    XCTAssertEqual(app.buttons["Trash"].value as? String, "Deleted Messages")
    capture("Folder sheet from Settings")
    try audit(app, "Spam and Trash Folders")
    app.buttons["Close"].tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))

    // #2059: Settings › Signatures lists both Sending Identities. The IMAP one's signature is
    // typed, made bold and stored when the editor is left, then deleted.
    openSettings("Signatures", in: app)
    let identity = app.buttons[address]
    XCTAssertTrue(identity.waitForExistence(timeout: 15))
    XCTAssertEqual(identity.value as? String, "None")
    identity.tap()
    // Each address row is a system button; the chosen one carries the selected trait (#3165).
    waitUntil({ identity.isSelected }, timeout: 10)
    let signature = app.textViews.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Signature for \(address)")
    ).firstMatch
    XCTAssertTrue(signature.waitForExistence(timeout: 10))
    capture("Signatures none")
    // XCUITest never reports the multiline field as focused, so typing goes to the app.
    signature.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    press("Pat Example", in: app)
    waitUntil { signature.value as? String == "Pat Example" }
    app.typeKey("a", modifierFlags: .command)
    app.buttons["Bold"].tap()
    capture("Signature editing")
    // Tapping outside the field leaves the editor, which stores the signature.
    text("Edit “\(address)”", in: app).tap()
    waitUntil { identity.value as? String == "Pat Example" }
    capture("Signature stored")
    try audit(app, "Signatures")
    app.buttons["Delete"].tap()
    waitUntil { identity.value as? String == "None" }

    // #2243, #2099: a connection whose password the server refuses shows the problem beside its
    // sidebar header, not on its Inbox row. On iPad the list subtitle names it after the count; on
    // iPhone a banner above its folders offers Enter the Password….
    let expired = "lee@example.invalid"
    openSettings("Email Accounts", in: app)
    addMailbox("Other IMAP Account", in: app)
    for (field, value) in [
      ("Email address", expired), ("User name", "lee"), ("IMAP server", "imap.example.invalid"),
      ("SMTP server", "smtp.example.invalid"),
    ] {
      enter(value, into: app.textFields[field], in: app)
    }
    let refused = app.secureTextFields["Password"]
    focus(refused) { self.hasFocus(refused) }
    refused.typeText("expired")
    press("\n", in: app)
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
    app.buttons["Connect"].tap()
    XCTAssertTrue(app.buttons["Remove \(expired)"].waitForExistence(timeout: 20))
    app.buttons[settingsExit].tap()
    showMailboxes()
    let problem = "The mail server needs your password again"
    // A connection refused before its first folder listing has no folder rows yet (#2422).
    let expiredInbox = app.buttons["Inbox. In \(expired)"]
    let header = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "IMAP · \(expired), \(problem)")
    ).firstMatch
    XCTAssertTrue(header.waitForExistence(timeout: 20))
    XCTAssertFalse(
      expiredInbox.exists && (expiredInbox.value as? String)?.hasPrefix(problem) == true)
    if phone {
      let repair = app.buttons["Enter the Password for \(expired)…"]
      XCTAssertTrue(repair.waitForExistence(timeout: 20))
      for _ in 0..<5 where !repair.isHittable { app.swipeUp() }
      XCTAssertTrue(repair.isHittable)
      capture("Mailboxes connection needs its password")
      // #3147: a short drag that starts on the banner's system button and comes to rest scrolls
      // Mailboxes and fires nothing; a tap opens Email Accounts, where the password is entered.
      let emailAccounts = app.buttons["Add Account…"]
      let start = repair.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      start.press(
        forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 30)),
        withVelocity: .slow, thenHoldForDuration: 0.5)
      XCTAssertFalse(emailAccounts.waitForExistence(timeout: 3), "A drag fired the banner's button")
      repair.tap()
      XCTAssertTrue(emailAccounts.waitForExistence(timeout: 15))
      // At the largest text size the button's label wraps within the window.
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
      ]
      app.terminate()
      app.launch()
      waitUntil(
        { app.buttons["Account"].exists || app.buttons["Back to Mailboxes"].exists },
        timeout: 30)
      showMailboxes()
      XCTAssertTrue(repair.waitForExistence(timeout: 20))
      for _ in 0..<10 where !repair.isHittable { app.swipeUp() }
      XCTAssertTrue(repair.isHittable)
      XCTAssertLessThanOrEqual(repair.frame.maxX, app.windows.firstMatch.frame.maxX)
      capture("Mailboxes connection needs its password at the largest text size")
    } else {
      showSidebar(app)
      app.buttons["All Inboxes"].tap()
      XCTAssertTrue(text("IMAP needs sign-in", in: app).waitForExistence(timeout: 20))
      for _ in 0..<5 where !header.isHittable { app.buttons["All Inboxes"].swipeUp() }
      capture("Sidebar connection needs sign-in")
    }
  }

  private func keyboardAndAccessibilityJourney(_ app: XCUIApplication) throws {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Apple"].tap()
    XCTAssertTrue(app.buttons["Microsoft 365 and Outlook"].waitForExistence(timeout: 15))
    app.buttons["Microsoft 365 and Outlook"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    enter(
      String(app.staticTexts["recovery-key"].label.suffix(4)),
      into: app.textFields["Last four characters"], in: app)
    app.buttons["Confirm Recovery Key"].tap()
    func row(_ label: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }
    let outlook = row("Colleague 003. Outlook update 003")
    XCTAssertTrue(row("Colleague 001. Outlook update 001").waitForExistence(timeout: 20))
    verifyCompactInboxScroll(app, first: row("Colleague 001. Outlook update 001"))
    try audit(app, "Inbox")
    if phone {
      app.buttons["Back to Mailboxes"].tap()
    } else if app.buttons["Show Sidebar"].exists || app.buttons["Hide Sidebar"].exists {
      showSidebar(app)
    } else {
      app.navigationBars.buttons.firstMatch.tap()
    }
    XCTAssertTrue(app.buttons["All Inboxes"].waitForExistence(timeout: 10))
    try audit(app, "Mailboxes")
    if !phone { verifyMailboxesEditLargestText(app) }
    app.buttons["All Inboxes"].tap()
    let inbox = app.staticTexts[phone ? "Inbox" : "All Inboxes"].firstMatch
    XCTAssertTrue(inbox.waitForExistence(timeout: 10))

    // Return runs the command the query narrows to: Account opens Settings, Inbox leaves it.
    let query = app.textFields["Type a command"]
    openPalette(app, header: inbox)
    waitForFocus(query)
    try audit(app, "Command Palette")
    submit("Account", into: query, in: app)
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    let settings = app.buttons[settingsExit]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    try audit(app, "Settings")
    // #3484: Command-K opens Settings' own palette, not the Inbox's beneath it.
    app.typeKey("k", modifierFlags: .command)
    waitForFocus(query)
    submit("Inbox", into: query, in: app)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    // Portrait iPad shows the empty reader with the list behind Show Sidebar; Search Mail brings it
    // forward.
    XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))

    // Search Mail focuses search, which takes typing, Select All, Cut and Paste; Return submits
    // the query and puts the keyboard away.
    openPalette(app, header: inbox)
    waitForFocus(query)
    submit("Search Mail", into: query, in: app)
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    let search = app.searchFields.firstMatch
    waitForFocus(search)
    press("Outlook update 003", in: app)
    XCTAssertTrue(outlook.waitForExistence(timeout: 15))
    waitUntil { !row("Colleague 004.").exists }
    app.typeKey("a", modifierFlags: .command)
    app.typeKey("x", modifierFlags: .command)
    waitUntil { search.value as? String == "Search" }
    app.typeKey("v", modifierFlags: .command)
    waitUntil { search.value as? String == "Outlook update 003" }
    XCTAssertTrue(outlook.waitForExistence(timeout: 15))
    press("\n", in: app)
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
    outlook.tap()
    XCTAssertTrue(text("Outlook update 003 body.", in: app).waitForExistence(timeout: 15))
    try audit(app, "Reader", monograms: 1)

    // #3149: Move to… opens the folder picker, whose Back to commands, a system button, returns to
    // the commands; Cancel, on iPad the esc key cap (#3198), closes the palette. #3209: the command
    // rows are system buttons too: a scroll of the list that starts on one runs nothing, and a tap
    // on Move to… opens the picker. #3484: Command-K opens the palette with no field focused.
    app.typeKey("k", modifierFlags: .command)
    waitForFocus(query)
    let palette = app.descendants(matching: .any).matching(identifier: "command-palette").firstMatch
    let move = palette.buttons["Move to…"]
    XCTAssertTrue(move.waitForExistence(timeout: 10))
    let top = settledFrame(of: move).minY
    let start = move.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(
      forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -100)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertTrue(query.exists, "A scroll from Move to… ran it")
    XCTAssertLessThan(settledFrame(of: move).minY, top, "The command list did not scroll")
    pressText("Move to", into: query, in: app)
    move.tap()
    waitForFocus(app.textFields["Choose a folder"])
    // #3698: the picker lists its folders in a virtualized list, whose rows still draw and take taps.
    let projects = palette.buttons["Projects"]
    XCTAssertTrue(projects.waitForExistence(timeout: 10))
    XCTAssertTrue(projects.isHittable, "The palette's folder rows are not hittable")
    attachScreen("Command Palette folder choice", of: app, to: self)
    app.buttons["Back to commands"].tap()
    waitForFocus(query)
    app.buttons["Cancel"].tap()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    // #3755: Down moves the highlight that Return runs. "file" lists Archive first and Move to…
    // second: Down reaches Move to…, and Return opens its picker, where Return alone would have
    // archived the message.
    // #3726: a hardware Escape leaves the picker, then closes the palette. The simulator delivers
    // no Escape key to the app, so Command-period, which UIKit sends as Escape, stands in for it.
    app.typeKey("k", modifierFlags: .command)
    waitForFocus(query)
    pressText("file", into: query, in: app)
    app.typeKey(.downArrow, modifierFlags: [])
    attachScreen("Command Palette highlight moved by the arrow keys", of: app, to: self)
    press("\n", in: app)
    waitForFocus(app.textFields["Choose a folder"])
    app.typeKey(".", modifierFlags: .command)
    waitForFocus(query)
    // Return on a query nothing matches keeps the field focused, so Escape still reaches it.
    app.typeKey("a", modifierFlags: .command)
    pressText("No such command", into: query, in: app)
    XCTAssertTrue(text("No matching commands", in: app).waitForExistence(timeout: 10))
    press("\n", in: app)
    waitForFocus(query)
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))

    // Reply from the palette opens a Draft with its body focused (#3748). Typing in Subject extends
    // it, Tab moves on to the recipients, and the body takes typing once touched.
    openPalette(app, header: app.staticTexts["Outlook update 003"].firstMatch)
    waitForFocus(query)
    submit("Reply", into: query, in: app)
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    let subject = app.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    // iPad's floating composer leaves the message in view behind it as a backdrop hidden from
    // accessibility and touch, so the audit runs with the composer expanded over it.
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    if pad {
      app.buttons["Expand"].tap()
      XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 10))
    }
    try audit(app, "Composer")
    if pad {
      app.buttons["Collapse"].tap()
      XCTAssertTrue(app.buttons["Expand"].waitForExistence(timeout: 10))
    }
    focus(subject) { self.hasFocus(subject) }
    // #3484: Command-K opens the palette from the focused Subject too, iPhone's over its sheet;
    // #3726: Command-period closes it.
    app.typeKey("k", modifierFlags: .command)
    waitForFocus(query)
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    focus(subject) { self.hasFocus(subject) }
    app.typeKey(.rightArrow, modifierFlags: .command)
    press(" by keyboard", in: app)
    waitUntil { subject.value as? String == "Re: Outlook update 003 by keyboard" }
    press("\t", in: app)
    let to = app.textFields["To"]
    waitForFocus(to)
    // XCUITest never reports the multiline body as focused, so typing goes to the app once To has
    // given up focus.
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    focus(body) { !self.hasFocus(to) }
    press("Keyboard reply", in: app)
    waitUntil { body.value as? String == "Keyboard reply" }
    try linkEditorJourney(app, body: body, pad: pad)

    // #1612: edits are stored only on Save Draft; Close asks first.
    app.buttons["Close"].tap()
    let save = app.buttons["Save Draft"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))

    // Relaunch lists the saved Draft, which reopens with both edits.
    app.terminate()
    app.launch()
    let draft = row("Draft. Re: Outlook update 003 by keyboard")
    leaveRestoredReader(text("Outlook update 003 body.", in: app), in: app)
    showDrafts(app)
    XCTAssertTrue(draft.waitForExistence(timeout: 30))
    draft.tap()
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    XCTAssertEqual(subject.value as? String, "Re: Outlook update 003 by keyboard")
    XCTAssertEqual(body.value as? String, "Keyboard reply")
    // The reopened Draft keeps the link and its destination. #1801: a touch after the linked word
    // puts the caret where the body opened with it, which the field reports no selection for; Edit
    // Link still opens that link.
    body.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.14)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    let edit = formatControl("Edit Link", in: app)
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    waitUntil { edit.isEnabled }
    edit.tap()
    let destination = app.textFields["Link"]
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Text"].value as? String, "reply")
    XCTAssertEqual(destination.value as? String, "https://example.com")
    // Both steps relaunch at the largest text size.
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    try verifySettingsLargestText(app)
    try verifyComposerLargestText(app, draft: draft, pad: pad)
  }

  // #2769: the iPad Mailboxes sidebar's SwiftUI Edit button grows with the text size, though the
  // Dynamic Type audit reports it, so the journey measures it at the largest size instead. The
  // message list's search field, which the audit sometimes reports as well, is measured the same
  // way (#3519), as is the list's Select button (#3727). Mailboxes is showing; it shows again, at
  // the system's text size, when this returns.
  private func verifyMailboxesEditLargestText(_ app: XCUIApplication) {
    let edit = app.buttons["mailboxes-edit"]
    let search = app.searchFields["Search senders and subjects"]
    let select = app.buttons["select-messages"]
    let height = edit.frame.height
    let searchHeight = search.frame.height
    let selectHeight = select.frame.height
    XCTAssertGreaterThan(height, 0)
    XCTAssertGreaterThan(searchHeight, 0)
    XCTAssertGreaterThan(selectHeight, 0)
    let arguments = app.launchArguments
    // The app opens on the Inbox, before Mailboxes, which at the largest size covers the list.
    func relaunch(inbox: () -> Void = {}) {
      app.terminate()
      app.launch()
      inbox()
      showSidebar(app)
      XCTAssertTrue(edit.waitForExistence(timeout: 20))
    }
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    relaunch {
      XCTAssertTrue(select.waitForExistence(timeout: 20))
      XCTAssertGreaterThan(select.frame.height, selectHeight * 1.5)
      XCTAssertTrue(select.isHittable)
    }
    XCTAssertGreaterThan(edit.frame.height, height * 2.5)
    XCTAssertTrue(edit.isHittable)
    // The field replaces its placeholder once the mailbox is readable.
    XCTAssertTrue(search.waitForExistence(timeout: 20))
    XCTAssertGreaterThan(search.frame.height, searchHeight * 1.5)
    app.launchArguments = arguments
    relaunch()
  }

  // #2230: at the largest accessibility text size the reopened Draft's composer, whose body holds a
  // link, clips no text and keeps its fields in reach.
  private func verifyComposerLargestText(_ app: XCUIApplication, draft: XCUIElement, pad: Bool)
    throws
  {
    // An audit leaves the app at the system's text size, with its inputs still at the largest
    // (#2231), so each audited screen starts from a fresh launch.
    func reopen(docked: (() -> Void)? = nil) {
      app.terminate()
      app.launch()
      showDrafts(app)
      XCTAssertTrue(draft.waitForExistence(timeout: 30))
      for _ in 0..<5 where !draft.isHittable {
        app.swipeDown()
      }
      draft.tap()
      if pad {
        XCTAssertTrue(app.buttons["Expand"].waitForExistence(timeout: 15))
        docked?()
        app.buttons["Expand"].tap()
        XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 10))
      } else {
        XCTAssertTrue(app.textFields["Subject"].waitForExistence(timeout: 15))
      }
    }
    // #2882: the docked reply's From takes a row of its own, its address not broken into a column
    // of letters running off the screen, and the body, Subject and To scroll into reach in the reply.
    reopen {
      let from = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send from"))
        .firstMatch
      XCTAssertTrue(from.waitForExistence(timeout: 10))
      XCTAssertGreaterThan(from.frame.width, from.frame.height)
      XCTAssertLessThanOrEqual(from.frame.maxY, app.frame.maxY)
      let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
        .firstMatch
      XCTAssertTrue(body.isHittable)
      attachScreen("Docked reply at the largest text size", of: app, to: self)
      let subject = app.textFields["Subject"]
      let to = app.textFields["To"]
      // Fixed where the body first shows, so the drag stays in the reply as the body scrolls away.
      let start = app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: body.frame.midX, dy: body.frame.midY))
      // At this size the reply cannot show both at once: each comes into reach as the fields pass.
      var subjectReached = subject.isHittable
      var toReached = to.isHittable
      for _ in 0..<6 where !(subjectReached && toReached) {
        start.press(
          forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)),
          withVelocity: .slow, thenHoldForDuration: 0.3)
        subjectReached = subjectReached || subject.isHittable
        toReached = toReached || to.isHittable
      }
      XCTAssertTrue(subjectReached)
      XCTAssertTrue(toReached)
    }
    try audit(app, "Composer at the largest text size", for: [.textClipped, .dynamicType])
    // The fields beneath the body scroll into view, with Cc/Bcc beside the recipients.
    reopen()
    let copies = app.buttons["Show Cc and Bcc"]
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    for _ in 0..<6 where !copies.isHittable {
      // Held at the end, the drag leaves no momentum to carry the fields past the screen.
      start.press(
        forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -250)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTAssertTrue(copies.isHittable)
    try audit(app, "Composer fields at the largest text size", for: [.textClipped, .dynamicType])
  }

  // #2730: at the largest accessibility text size Settings and each destination it lists clip no
  // text, and no title is squeezed beside its value, a letter to a line, which the audit does not
  // flag. As for the composer, each audited screen starts from a fresh launch.
  private func verifySettingsLargestText(_ app: XCUIApplication) throws {
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let query = app.textFields["Type a command"]
    func verifyUnsqueezed(_ screen: String) throws {
      var pending = [try app.snapshot()]
      while let element = pending.popLast() {
        pending += element.children
        guard element.elementType == .staticText, element.label.count > 3 else { continue }
        XCTAssertGreaterThanOrEqual(
          element.frame.width, 60, "\(element.label) is squeezed in \(screen)")
      }
    }
    // Opens Settings, then the destination, on a fresh launch at the largest size.
    func open(_ destination: String?) {
      app.terminate()
      app.launch()
      // The journey left the Drafts screen, which a relaunch keeps; Settings opens from All Inboxes.
      if destination == nil { showAllInboxes(app) }
      // A tap before the Inbox lists its messages can reach the palette's button before its handler.
      XCTAssertTrue(
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Outlook update 001"))
          .firstMatch.waitForExistence(timeout: 30))
      openPalette(app, header: app.staticTexts[phone ? "Inbox" : "All Inboxes"].firstMatch)
      waitForFocus(query)
      submit("Account", into: query, in: app)
      XCTAssertTrue(app.buttons[settingsExit].waitForExistence(timeout: 10))
      guard let destination else { return }
      openSettings(destination, in: app)
      if phone {
        XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 10))
      }
    }
    for destination in [
      nil, "Account & Devices", "Email Accounts", "Profiles", "Reading", "Signatures",
      "Notifications", "Blocked Senders", "Appearance", "Language", "Privacy & Data",
    ] {
      open(destination)
      let screen = destination ?? "Settings"
      try verifyUnsqueezed(screen)
      try audit(app, "\(screen) at the largest text size", for: [.textClipped, .dynamicType])
      if destination == nil && !phone { continue }
      // Each control scrolls into reach, checked on a fresh launch because the audit leaves the app
      // at the system's text size. On iPad the swipe scrolls the detail, so the check skips the
      // 256pt sidebar (8pt inset and 248pt panel), whose list scrolls apart. #3524: the query lists
      // hosted SwiftUI controls before the page's own rows, so the check goes top to bottom, where
      // swiping up reaches each control without leaving an earlier one above the screen.
      open(destination)
      let controls = (app.buttons.allElementsBoundByIndex + app.switches.allElementsBoundByIndex)
        .map { ($0, $0.frame) }
        .filter { phone || $0.1.minX >= 256 }
        .sorted { $0.1.minY < $1.1.minY }
        .map(\.0)
      for control in controls {
        for _ in 0..<8 where !control.isHittable {
          app.swipeUp()
        }
        XCTAssertTrue(control.isHittable, "\(control.label) is out of reach in \(screen)")
      }
    }
  }

  // #1795: the Link Editor links the selected word of the reply. It opens as Add Link with Text
  // from the selection and Link empty and focused, explains an invalid destination after Return,
  // keeps the selection when dismissed, and applies a valid one as one edit that Undo and Redo
  // step through. iPad shows it in a popover from the format bar, iPhone in a sheet from the
  // Format panel.
  private func linkEditorJourney(_ app: XCUIApplication, body: XCUIElement, pad: Bool) throws {
    // As for the composer's audit, iPad's floating composer would leave the message behind it as
    // a backdrop the audit cannot locate.
    if pad {
      app.buttons["Expand"].tap()
      XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 10))
    }
    app.typeKey(.leftArrow, modifierFlags: [.shift, .option])
    // The composer learns the selection after the key press.
    let addLink = formatControl("Add Link", in: app)
    XCTAssertTrue(addLink.waitForExistence(timeout: 20))
    addLink.tap()
    let text = app.textFields["Text"]
    let destination = app.textFields["Link"]
    let apply = app.buttons["Apply"]
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    waitForFocus(destination)
    XCTAssertEqual(text.value as? String, "reply")
    let initialDestination = try XCTUnwrap(destination.value as? String)
    XCTAssertTrue(initialDestination.isEmpty || initialDestination == destination.placeholderValue)
    XCTAssertFalse(app.buttons["Remove Link"].exists)
    XCTAssertFalse(apply.isEnabled)
    if !pad {
      XCTAssertTrue(app.staticTexts["Add Link"].exists)
    }
    try audit(app, "Link Editor")

    submit("not a link", into: destination, in: app)
    XCTAssertTrue(
      self.text("Enter a valid web, email or phone link.", in: app).waitForExistence(timeout: 10))
    XCTAssertFalse(apply.isEnabled)
    let invalid = XCTAttachment(screenshot: app.screenshot())
    invalid.name = "Link Editor with an invalid link"
    invalid.lifetime = .keepAlways
    add(invalid)

    dismissLinkEditor(app, field: destination, pad: pad)
    XCTAssertEqual(body.value as? String, "Keyboard reply")
    XCTAssertTrue(formatControl("Add Link", in: app).waitForExistence(timeout: 10))

    formatControl("Add Link", in: app).tap()
    waitForFocus(destination)
    XCTAssertEqual(text.value as? String, "reply")
    XCTAssertEqual(destination.value as? String, initialDestination)
    submit("https://example.com", into: destination, in: app)
    // A loaded host can drop the Return (#1510).
    if !destination.waitForNonExistence(timeout: 10), hasFocus(destination) { press("\n", in: app) }
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    XCTAssertEqual(body.value as? String, "Keyboard reply")
    let edit = formatControl("Edit Link", in: app)
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    edit.tap()
    XCTAssertTrue(app.buttons["Remove Link"].waitForExistence(timeout: 10))
    XCTAssertEqual(destination.value as? String, "https://example.com")
    dismissLinkEditor(app, field: destination, pad: pad)

    // One Undo removes the link and keeps its text; Redo restores it. #3699: Apply left the caret
    // after the link, where Undo keeps it (#3492), so once no link touches it Edit Link is
    // unavailable, as on the Mac.
    formatControl("Undo", in: app).tap()
    let unlinked = formatControl("Edit Link", in: app)
    XCTAssertTrue(unlinked.waitForExistence(timeout: 10))
    waitUntil { !unlinked.isEnabled }
    XCTAssertEqual(body.value as? String, "Keyboard reply")
    formatControl("Redo", in: app).tap()
    let relinked = formatControl("Edit Link", in: app)
    XCTAssertTrue(relinked.waitForExistence(timeout: 10))
    waitUntil { relinked.isEnabled }
    XCTAssertEqual(body.value as? String, "Keyboard reply")
    if pad {
      app.buttons["Collapse"].tap()
      XCTAssertTrue(app.buttons["Expand"].waitForExistence(timeout: 10))
    } else {
      app.buttons["Close Format"].tap()
      XCTAssertTrue(app.buttons["Format"].waitForExistence(timeout: 10))
    }
  }

  // Leaves the Link Editor without applying: iPad taps the expanded composer's title row beside
  // Collapse, outside the popover and away from the body, again when a loaded host drops the tap
  // (#1510); beside the evaluation composer's card, which is not expanded, it taps the window's
  // top-left corner (#2923). iPhone closes the sheet, whose Close sits below the composer's own.
  private func dismissLinkEditor(_ app: XCUIApplication, field: XCUIElement, pad: Bool) {
    if pad {
      let collapse = app.buttons["Collapse"]
      let title =
        collapse.exists
        ? collapse.coordinate(withNormalizedOffset: CGVector(dx: -2, dy: 0.5))
        : app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.15))
      for _ in 0..<3 where field.exists {
        title.tap()
        _ = field.waitForNonExistence(timeout: 5)
      }
    } else {
      app.buttons.matching(NSPredicate(format: "label == %@", "Close")).allElementsBoundByIndex
        .max { $0.frame.minY < $1.frame.minY }?.tap()
    }
    XCTAssertTrue(field.waitForNonExistence(timeout: 10))
  }

  // Types with hardware key presses, one key per character; "\n" is Return and "\t" Tab.
  private func press(_ keys: String, in app: XCUIApplication) {
    for key in keys { app.typeKey(String(key), modifierFlags: []) }
  }

  // Presses Return only once `field` shows `text`, so Return never runs before a loaded host has
  // delivered the keys before it (#1510). On iPad the simulator can drop a key, or carry a Shift to
  // the next key as the software keyboard rises, so a field still without `text` is retyped once
  // (#1873).
  private func submit(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
    pressText(text, into: field, in: app)
    press("\n", in: app)
  }

  private func pressText(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
    press(text, in: app)
    let typed = NSPredicate { _, _ in field.value as? String == text }
    let wait = XCTNSPredicateExpectation(predicate: typed, object: nil)
    if XCTWaiter.wait(for: [wait], timeout: 20) != .completed {
      app.typeKey("a", modifierFlags: .command)
      press(text, in: app)
    }
    waitUntil { field.value as? String == text }
  }

  private func hasFocus(_ element: XCUIElement) -> Bool {
    element.value(forKey: "hasKeyboardFocus") as? Bool == true
  }

  // The software keyboard's top edge: its typing predictions and shortcuts bar sits above the
  // `Keyboard` element's frame (#2891).
  private func keyboardTop(_ app: XCUIApplication) -> CGFloat {
    let assistant = app.otherElements["SystemInputAssistantView"]
    let keys = app.keyboards.firstMatch.frame.minY
    return assistant.exists ? min(assistant.frame.minY, keys) : keys
  }

  // Taps `element` until `taken` holds: on a loaded host a tap can land while the screen is still
  // settling and leave focus where it was (#1510).
  private func focus(_ element: XCUIElement, until taken: @escaping () -> Bool) {
    for _ in 0..<3 where !taken() {
      element.tap()
      _ = XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in taken() }, object: nil)],
        timeout: 5)
    }
    XCTAssertTrue(taken(), "\(element) never took keyboard focus")
  }

  private func waitForFocus(
    _ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    let focused = NSPredicate(format: "hasKeyboardFocus == true")
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: focused, object: element)], timeout: 10),
      .completed, "\(element) never took keyboard focus", file: file, line: line)
  }

  // iPhone's account page is in the Mailboxes column, through Back; iPad's reader hides the
  // sidebar, so the Command Palette's Account opens Settings.
  private func openAccount(_ app: XCUIApplication) {
    if UIDevice.current.userInterfaceIdiom == .pad {
      let query = app.textFields["Type a command"]
      openPalette(app, header: query)
      waitForFocus(query)
      submit("Account", into: query, in: app)
    } else {
      let account = app.buttons["Account"]
      for _ in 0..<3 where !(account.exists && account.isHittable) {
        let mailboxes = app.buttons["Back to Mailboxes"]
        if mailboxes.exists { mailboxes.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
        _ = account.waitForExistence(timeout: 5)
      }
      account.tap()
    }
  }

  // iPad taps the command input; iPhone swipes down on the screen's header. On iPad a tap soon after
  // launch can reach the command input before its handler, so it taps again (#1873).
  private func openPalette(_ app: XCUIApplication, header: XCUIElement) {
    if UIDevice.current.userInterfaceIdiom == .pad {
      let query = app.textFields["Type a command"]
      for _ in 0..<3 where !query.exists {
        app.buttons["Open Command Palette"].firstMatch.tap()
        _ = query.waitForExistence(timeout: 5)
      }
    } else {
      XCTAssertTrue(header.waitForExistence(timeout: 10))
      let start = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 80)))
    }
  }

  // Runs every XCTest accessibility audit on the app as shown, prints each issue as an
  // ACCESSIBILITY line and fails on one that no known gap explains. The screenshot locates issues
  // the audit reports without an element. Each of the `monograms` in view hides initials that repeat
  // the sender name beside it, which the audit reports once as text it locates no element for.
  private func audit(
    _ app: XCUIApplication, _ screen: String, monograms: Int = 0,
    for types: XCUIAccessibilityAuditType = .all
  ) throws {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Audited \(screen)"
    shot.lifetime = .keepAlways
    add(shot)
    var unlocatedText = 0
    func handle(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
      var gap = self.knownAccessibilityGap(issue, on: screen)
      if gap == nil && issue.auditType == .elementDetection && issue.element == nil
        && issue.compactDescription == "Potentially inaccessible text"
      {
        unlocatedText += 1
        if unlocatedText <= monograms { gap = "sender monogram" }
      }
      let line: [String: Any] = [
        "screen": screen, "audit": issue.compactDescription,
        "auditType": issue.auditType.rawValue,
        "elementType": issue.element?.elementType.rawValue ?? -1,
        "label": issue.element?.label ?? "", "knownGap": gap ?? "",
      ]
      // The line holds only strings and numbers.
      // swiftlint:disable:next force_try
      let data = try! JSONSerialization.data(withJSONObject: line, options: .sortedKeys)
      print("ACCESSIBILITY " + String(decoding: data, as: UTF8.self))
      return gap != nil
    }
    // A requested description audit runs first, on its own: run with every type, it reported views
    // it could not locate on iPad Mailboxes in each of ten runs, and alone in none of ten (#2843).
    let description = types.intersection(.sufficientElementDescription)
    for pass in [description, types.subtracting(description)] where !pass.isEmpty {
      try app.performAccessibilityAudit(for: pass, handle)
    }
  }

  // The owner of each known gap, or why it is not the app's to fix.
  private func knownAccessibilityGap(_ issue: XCUIAccessibilityAuditIssue, on screen: String)
    -> String?
  {
    let label = issue.element?.label ?? ""
    switch issue.auditType {
    // The software keyboard's suggestion cells.
    case .sufficientElementDescription where issue.detailedDescription.contains("TUIPrediction"):
      return "system keyboard"
    // An address is the readable name of a sender or, in Settings, of the signed-in account, a
    // mailbox or a Sending Identity's signature row.
    case .sufficientElementDescription
    where [.staticText, .button].contains(issue.element?.elementType)
      && label.hasSuffix("example.invalid"):
      return "email address"
    // React Native's multiline text input, such as the signature field and the composer's and a
    // template's body, fails the audit once it holds text, plain or formatted: on a size change its
    // UITextView takes the new font only for typing, and its text follows with the next Fabric
    // commit. A size change made in Settings reaches the text (#2231).
    case .dynamicType
    where issue.element?.elementType == .textView
      && [
        "Signatures", "Signatures at the largest text size", "Composer at the largest text size",
        "Composer fields at the largest text size", "Templates",
      ].contains(screen):
      return "React Native multiline text input (#2231)"
    // The iPad Mailboxes sidebar's SwiftUI Edit button, which grows with the text size all the
    // same: verifyMailboxesEditLargestText measures it (#2769).
    case .dynamicType
    where UIDevice.current.userInterfaceIdiom == .pad
      && issue.element?.identifier == "mailboxes-edit":
      return "Mailboxes Edit button, which grows with the text size (#2769)"
    // The iPad message list's search field, React Native's single-line TextInput in SearchField,
    // which grows with the text size all the same: verifyMailboxesEditLargestText measures it (#3519).
    case .dynamicType
    where UIDevice.current.userInterfaceIdiom == .pad && screen == "Mailboxes"
      && issue.element?.elementType == .searchField && label == "Search senders and subjects":
      return "React Native search field, which grows with the text size (#3519)"
    // Settings › Accounts' Use Standard Order, a SwiftUI button, which grows with the text size all
    // the same: testConnectionOrder measures it (#3864).
    case .dynamicType
    where screen == "Accounts" && issue.element?.elementType == .button
      && label == "Use Standard Order":
      return "Use Standard Order, which grows with the text size (#3864)"
    // The iPad message list's Select, a SwiftUI glass button, which grows with the text size all
    // the same: verifyMailboxesEditLargestText measures it (#3727).
    case .dynamicType
    where UIDevice.current.userInterfaceIdiom == .pad
      && issue.element?.identifier == "select-messages" && label == "Select":
      return "Select button, which grows with the text size (#3727)"
    // The same Select fails the contrast audit in Light and Dark, though its drawn label measures
    // 12.4:1 against its capsule in Light and 6.9:1 in Dark (#3604).
    case .contrast
    where UIDevice.current.userInterfaceIdiom == .pad
      && issue.element?.identifier == "select-messages" && label == "Select":
      return "Select glass button, whose drawn label passes contrast (#3604)"
    // iPhone's Accounts and Color page footers, which grow with the text size all the same:
    // testConnectionOrder and testConnectionColors measure them (#3997).
    case .dynamicType
    where UIDevice.current.userInterfaceIdiom == .phone
      && issue.compactDescription == "Dynamic Type font sizes are partially unsupported"
      && issue.element?.elementType == .staticText
      && (screen == "Accounts"
        && label
          == "Tap Edit, then drag to reorder within a Profile. Order and colors sync to your other devices."
        || screen.hasPrefix("Color")
          && label
            == "The dot appears with the connection’s name and tints its unread dots. VoiceOver reads the color."):
      return "Accounts or Color page footer, which grows with the text size (#3997)"
    // On iPad, with the failure toast showing, the audit can report any of the Color page's header,
    // Color names and footer, and Try Again, as partly growing, several in one run or none. Each
    // passes the audit on "Color" and at the largest text size, where testConnectionColors measures
    // the header and footer growing, and Try Again's width with the toast showing (#3997).
    case .dynamicType
    where UIDevice.current.userInterfaceIdiom == .pad && screen == "Color, save failed"
      && issue.compactDescription == "Dynamic Type font sizes are partially unsupported"
      && (issue.element?.elementType == .staticText
        && [
          "Gmail · other@example.invalid", "No color", "Blue", "Indigo", "Purple", "Teal", "Green",
          "The dot appears with the connection’s name and tints its unread dots. VoiceOver reads the color.",
        ].contains(label)
        || issue.element?.elementType == .button && label == "Try Again"):
      return "Color page under the failure toast, which grows with the text size (#3997)"
    // The iPad toast's Try Again, a SwiftUI button on glass, fails the contrast audit in Light,
    // though its drawn label measures 10.2:1 against the toast (#3997).
    case .contrast
    where UIDevice.current.userInterfaceIdiom == .pad && screen == "Color, save failed"
      && ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE"] == "light"
      && issue.element?.elementType == .button && label == "Try Again":
      return "toast's glass Try Again, whose drawn label passes contrast (#3997)"
    // WCAG sets no contrast for an inactive control, such as the Link Editor's Apply before a link.
    case .contrast where issue.element?.elementType == .button && issue.element?.isEnabled == false:
      return "inactive control"
    // iPad's expanded composer is modal over the window, yet the audit still finds the Mailboxes
    // sidebar's Edit button under it and measures that button against the composer drawn above.
    case .contrast
    where UIDevice.current.userInterfaceIdiom == .pad && screen == "Composer"
      && issue.element?.identifier == "mailboxes-edit":
      return "Mailboxes Edit button under the expanded composer"
    // An open iPad popover or form sheet hides the window behind it from accessibility, as a modal
    // should, and the audit reports the text it can still see there, such as the Mailboxes
    // sidebar's rows, as text it locates no element for. A plain UIKit split view behind a SwiftUI
    // popover does the same (#1403).
    case .elementDetection
    where UIDevice.current.userInterfaceIdiom == .pad
      && [
        "Filters", "Link Editor", "Sync Status Details Progress", "Sync Status Details Attention",
        "Choose Spam and Trash Folders", "Spam and Trash Folders",
      ].contains(screen)
      && issue.element == nil
      && issue.compactDescription == "Potentially inaccessible text":
      return "system popover"
    // The iPhone Spam and Trash Folders sheet opens from Settings at half height, so the same
    // happens to the Email Accounts rows it leaves in view above it.
    case .elementDetection
    where UIDevice.current.userInterfaceIdiom == .phone && screen == "Spam and Trash Folders"
      && issue.element == nil
      && issue.compactDescription == "Potentially inaccessible text":
      return "system sheet"
    default:
      return nil
    }
  }

  func testSelectAndReplaceMessage() throws {
    continueAfterFailure = false
    let identifier = try XCTUnwrap(ProcessInfo.processInfo.environment["UNWIRED_BUNDLE_ID"])
    let app = XCUIApplication(bundleIdentifier: identifier)
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    if ProcessInfo.processInfo.environment["UNWIRED_TEST_SCENARIO"]?.hasPrefix("registration-")
      == true
    {
      XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 20))
      switch ProcessInfo.processInfo.environment["UNWIRED_TEST_SCENARIO"] {
      case "registration-apple": try appleRegistrationJourney(app)
      case "registration-link": linkJourney(app)
      case "registration-enrollment": enrollmentJourney(app)
      case "registration-recovery": recoveryJourney(app)
      case "registration-revocation": revocationJourney(app)
      case "registration-revoked": revokedJourney(app)
      case "registration-removal": removalJourney(app)
      case "registration-draft-editor": draftEditorJourney(app)
      case "registration-thread":
        connectAlternateMailbox(app)
        composerRecoveryJourney(app)
        threadJourney(app)
      case "registration-performance": try keyboardAndAccessibilityJourney(app)
      case "registration-sync-status": try syncStatusJourney(app)
      case "registration-sync-status-paused": try pausedSyncStatusJourney(app)
      case "registration-imap-folders": try imapFoldersJourney(app)
      case "registration-unsubscribe": unsubscribeJourney(app)
      case "registration-invitation":
        invitationJourney(app)
        invitationStatesJourney(app)
        invitationRevisionJourney(app)
        invitationFailuresJourney(app)
      default:
        try registrationJourney(app)
      }
      return
    }
    try inboxJourney(app)
  }

  // #2415: with the German test catalog, the iPhone screens in #2096's frames lay out as drawn.
  func testGermanStrings() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    // Sign-in runs in English. A second mailbox makes the Inbox All Inboxes, as drawn.
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Apple"].tap()
    XCTAssertTrue(app.buttons["Microsoft 365 and Outlook"].waitForExistence(timeout: 15))
    app.buttons["Microsoft 365 and Outlook"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    openSettings("Email Accounts", in: app)
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    addMailbox("Gmail", in: app)
    XCTAssertTrue(text("other@example.invalid", in: app).waitForExistence(timeout: 15))
    // iPad draws the reader with its on-device summary, which needs Mail Assistance.
    if pad {
      openSettings("Privacy & Data", in: app)
      let assistance = app.switches["Mail Assistance"]
      XCTAssertTrue(assistance.waitForExistence(timeout: 15))
      assistance.tap()
      XCTAssertTrue(app.staticTexts["On-device assistance is on."].waitForExistence(timeout: 15))
    }
    openSettings("Account & Devices", in: app)
    enter(
      String(app.staticTexts["recovery-key"].label.suffix(4)),
      into: app.textFields["Last four characters"], in: app)
    app.buttons["Confirm Recovery Key"].tap()
    let jordan = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Quarterly planning")
    )
    .firstMatch
    XCTAssertTrue(jordan.waitForExistence(timeout: 30))
    // Each element lies inside the window, and no two overlap.
    func assertLaidOut(_ elements: [XCUIElement], line: UInt = #line) {
      let window = app.windows.firstMatch.frame
      // React Native repeats a text inside its container; the first is the one drawn.
      let frames = elements.map { element in
        XCTAssertTrue(element.waitForExistence(timeout: 15), "\(element)", line: line)
        return element.firstMatch.frame
      }
      for (index, frame) in frames.enumerated() {
        XCTAssertTrue(
          window.insetBy(dx: -1, dy: -1).contains(frame), "\(elements[index])", line: line)
        for (other, next) in frames.enumerated().dropFirst(index + 1) {
          XCTAssertFalse(
            frame.insetBy(dx: 1, dy: 1).intersects(next),
            "\(elements[index]) overlaps \(elements[other])", line: line)
        }
      }
    }
    func launchInGerman() {
      app.terminate()
      app.launchArguments = ["-interfaceLanguage", "de"]
      app.launch()
      // #3509: on iPhone a relaunch reopens the Thread the window showed (#3406); Back returns
      // to the Inbox.
      let reply = app.buttons["Antworten"]
      waitUntil({ jordan.exists || reply.exists }, timeout: 60)
      if !jordan.exists {
        app.buttons["BackButton"].firstMatch.tap()
      }
      XCTAssertTrue(jordan.waitForExistence(timeout: 30))
    }
    // #2784: Search's Searching and No Results, as #2090's frames draw them, clear of the field
    // and the keyboard. The Mock Mail Session holds the mail server search, asked once typing
    // pauses, for 30 seconds, then finds nothing.
    // iPad's frames draw Search after editing ends, with the keyboard hidden and the field at the
    // bottom; above the keyboard the field covers No Results (#3516), which this does not check.
    func search() {
      let field = app.searchFields.firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 15))
      field.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
      type("zzqx", into: field)
      let keyboard = app.keyboards.firstMatch
      let noResults = app.staticTexts["Keine Ergebnisse"].firstMatch
      // On iPad, the keyboard hidden and the field at the bottom with the query, as drawn.
      func assertDrawnBar() {
        guard pad else { return }
        waitUntil { !keyboard.exists }
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(settledFrame(of: field).maxY, window.maxY - 80)
        XCTAssertEqual(field.value as? String, "zzqx")
      }
      if pad {
        // The search key ends editing and keeps the query.
        keyboard.buttons["search"].tap()
      }
      assertDrawnBar()
      func clearOfKeyboard(_ element: XCUIElement) {
        if !pad {
          XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY + 1, "\(element)")
        }
      }
      // In landscape, an app screenshot draws the portrait buffer; the screen's is upright.
      let screen: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
      // Searching is one progress element that reads its text.
      let searching = header(
        "\(pad ? "Alle Postfächer" : "Alle Posteingänge") wird durchsucht …", in: app)
      XCTAssertTrue(searching.waitForExistence(timeout: 15))
      assertDrawnBar()
      assertLaidOut([searching, field])
      clearOfKeyboard(searching)
      attachScreen("Search Searching", of: screen, to: self)
      XCTAssertTrue(noResults.waitForExistence(timeout: 45))
      let detail = text(
        pad
          ? "Prüfe die Schreibweise oder suche nach weniger Wörtern."
          : "Keine auf diesem Gerät gespeicherte E-Mail passt zu „zzqx“.", in: app)
      assertLaidOut([noResults, detail, field])
      [noResults, detail, field].forEach(clearOfKeyboard)
      attachScreen("Search No Results", of: screen, to: self)
    }

    // iPad (#2424): the Inbox with a Thread and its summary open, in landscape as drawn.
    if pad {
      // #3515: launched in landscape, Mailboxes shows beside the list.
      XCUIDevice.shared.orientation = .landscapeLeft
      launchInGerman()
      waitUntil { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
      // Search first, beside the empty reader its frames draw.
      search()
      app.buttons["Suche schließen"].tap()
      waitUntil { jordan.isHittable }
      jordan.tap()
      let summarize = app.buttons["Diese Nachricht zusammenfassen"]
      XCTAssertTrue(summarize.waitForExistence(timeout: 15))
      summarize.tap()
      XCTAssertTrue(
        app.staticTexts["Synthetic summary of local mail."].waitForExistence(timeout: 15))
      // The heading names All Inboxes, so its subtitle carries the status alone, as drawn; the
      // update's age depends on when the mailboxes last synchronized.
      let status = app.staticTexts.matching(
        NSPredicate(format: "label MATCHES %@", "1 ungelesen · [^·]*aktualisiert")
      ).firstMatch
      XCTAssertTrue(status.waitForExistence(timeout: 15))
      // The sidebar row repeats the heading's text; the heading is the one above the subtitle.
      let heading = try XCTUnwrap(
        app.staticTexts.matching(identifier: "Alle Posteingänge").allElementsBoundByIndex.first {
          abs($0.frame.minX - status.frame.minX) < 2 && $0.frame.maxY <= status.frame.minY + 1
        })
      func row(_ subject: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
      }
      assertLaidOut([
        app.buttons["Seitenleiste ausblenden"], app.buttons["Alle Posteingänge"],
        app.buttons["Einstellungen"],
        app.buttons["Befehlspalette öffnen"], heading, status,
        row("Quarterly planning"), row("Garden plans for spring"),
        app.buttons["Archivieren"], app.buttons["Antworten"], app.buttons["Mehr"],
        header("jordan@example.invalid", in: app),
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1. Oktober 2025"))
          .firstMatch,
        app.otherElements["Zusammenfassung · Auf dem Gerät"],
        app.buttons["Zusammenfassung ausblenden"], app.buttons["Diese Nachricht übersetzen"],
      ])
      XCTAssertLessThan(status.frame.height, heading.frame.height)
      // In landscape, an app screenshot draws the portrait buffer; the screen's is upright.
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "Thread (\(environment["UNWIRED_APPEARANCE", default: ""]))"
      shot.lifetime = .keepAlways
      add(shot)
      return
    }

    // Inbox: the subtitle keeps one line beside the Back button; the hint fits its card.
    launchInGerman()
    let title = app.staticTexts["Posteingang"].firstMatch
    let subtitle = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Alle Posteingänge · ")
    ).firstMatch
    // The hint's title and detail are one element.
    let hint = app.otherElements.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Zum Öffnen der Befehle in der Kopfzeile")
    ).firstMatch
    assertLaidOut([
      app.navigationBars.buttons["BackButton"], title, subtitle, hint,
      app.buttons["Hinweis ausblenden"],
    ])
    XCTAssertLessThan(subtitle.frame.height, title.frame.height)
    attachScreen("Inbox", of: app, to: self)
    // #3190: the hint's Dismiss, a system button, retires the hint.
    app.buttons["Hinweis ausblenden"].tap()
    XCTAssertTrue(hint.waitForNonExistence(timeout: 10))

    // Thread: the summary and the toolbar hold.
    jordan.tap()
    XCTAssertTrue(header("an casey@example.invalid", in: app).waitForExistence(timeout: 15))
    assertLaidOut([
      app.buttons["Archivieren"], app.buttons["Ordner"], app.buttons["Antworten"],
      app.buttons["Neue Nachricht"].firstMatch,
    ])
    attachScreen("Thread", of: app, to: self)

    // Compose with the keyboard up: the recipient entry ends before Cc/Bcc and the format pill.
    app.buttons["Neue Nachricht"].firstMatch.tap()
    let to = app.textFields["An"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    focus(to) { self.hasFocus(to) }
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(to.placeholderValue, "Empfänger hinzufügen")
    assertLaidOut([
      app.textFields["Betreff"], to, app.buttons["Kopie und Blindkopie anzeigen"],
      app.buttons["Format"], app.buttons["Dateien hinzufügen"], app.buttons["Senden"],
    ])
    attachScreen("Compose", of: app, to: self)

    // Settings: the header, the account card (its subtitle has one line) and the destinations.
    launchInGerman()
    app.navigationBars.buttons["BackButton"].tap()
    XCTAssertTrue(app.buttons["Account"].waitForExistence(timeout: 15))
    app.buttons["Account"].tap()
    assertLaidOut([
      app.buttons["Zurück"], app.staticTexts["Einstellungen"], app.buttons["Account & Geräte"],
      app.buttons["E-Mail-Accounts"], app.buttons["Datenschutz & Daten"],
    ])
    attachScreen("Settings", of: app, to: self)

    launchInGerman()
    search()
  }

  // #2441: New Label… after a Gmail reader's labels opens Labels, the iPhone sheet or the iPad
  // labels' popover, captured empty and with a nested name for comparison with the I1 and P1 frames.
  // #1061: the populated preview Inbox in Light and Dark for the visual report
  // (docs/visual-report.md), with content, clock, locale, text size and time zone fixed. The
  // runner fixes the status bar. Each capture waits until two screenshots a second apart match.
  func testInboxVisual() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "open-read-relaunch")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
      "-UnwiredNow", "2026-09-28T10:30:00Z",
    ]
    app.launchEnvironment["TZ"] = "UTC"
    // #1062: iPad captures the landscape window the frames draw.
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    XCUIDevice.shared.orientation = pad ? .landscapeLeft : .portrait
    var shot = XCUIScreen.main.screenshot()
    for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
      XCUIDevice.shared.appearance = appearance
      app.launch()
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Maya Chen"))
      XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 30))
      var previous = Data()
      let deadline = Date().addingTimeInterval(20)
      repeat {
        previous = shot.pngRepresentation
        Thread.sleep(forTimeInterval: 1)
        shot = XCUIScreen.main.screenshot()
      } while shot.pngRepresentation != previous && Date() < deadline
      XCTAssertEqual(shot.pngRepresentation, previous, "The \(name) Inbox kept changing")
      // A landscape screenshot keeps portrait pixels with an orientation flag; draw it upright.
      let image = shot.image
      let format = UIGraphicsImageRendererFormat()
      format.scale = image.scale
      format.preferredRange = .standard
      let capture =
        image.imageOrientation == .up
        ? XCTAttachment(screenshot: shot)
        : XCTAttachment(
          data: UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in
            image.draw(at: .zero)
          }, uniformTypeIdentifier: "public.png")
      capture.name = "Visual Inbox (\(name))"
      capture.lifetime = .keepAlways
      add(capture)
    }
    let record: [String: Any] = [
      "device": environment["SIMULATOR_MODEL_IDENTIFIER", default: ""],
      "os": UIDevice.current.systemVersion,
      "osBuild": environment["SIMULATOR_RUNTIME_BUILD_VERSION", default: ""],
      "points": [shot.image.size.width, shot.image.size.height],
      "scale": shot.image.scale,
      "launchArguments": app.launchArguments,
      "timeZone": "UTC",
      "orientation": pad ? "landscapeLeft" : "portrait",
    ]
    let json = XCTAttachment(
      data: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
      uniformTypeIdentifier: "public.json")
    json.name = "Visual environment"
    json.lifetime = .keepAlways
    add(json)
  }

  func testNewLabel() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rowan.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    // iPhone opens the labels from the Reply sheet; iPad from the toolbar's Labels.
    if UIDevice.current.userInterfaceIdiom == .phone {
      app.buttons["Reply"].tap()
      XCTAssertTrue(app.buttons["Reply All"].waitForExistence(timeout: 10))
    }
    app.buttons["Labels"].tap()
    let newLabel = app.buttons["New Label…"]
    XCTAssertTrue(newLabel.waitForExistence(timeout: 10))
    // #3195: a label is a system button, selected while the message has it; a tap applies it and
    // the next removes it.
    let travel = app.buttons["Travel"]
    XCTAssertTrue(travel.waitForExistence(timeout: 10))
    XCTAssertFalse(travel.isSelected)
    travel.tap()
    waitUntil({ travel.isSelected }, timeout: 10)
    attachScreen("Labels with Travel applied", of: app, to: self)
    travel.tap()
    waitUntil({ !travel.isSelected }, timeout: 10)
    // #3578: iPad checks the form in both orientations; landscape leaves it the least room.
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let orientations: [(UIDeviceOrientation, String)] =
      pad ? [(.portrait, ""), (.landscapeLeft, " in landscape")] : [(.portrait, "")]
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let screen: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
    for (orientation, suffix) in orientations {
      if orientation.isLandscape {
        rotate(app, to: orientation)
        app.buttons["Labels"].tap()
        XCTAssertTrue(newLabel.waitForExistence(timeout: 10))
      }
      newLabel.tap()
      let name = app.textFields["Label name"]
      XCTAssertTrue(name.waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["Travel"].firstMatch.waitForExistence(timeout: 10))
      XCTAssertFalse(app.buttons["Apply"].isEnabled)
      attachScreen("Labels\(suffix)", of: screen, to: self)
      type("Travel/Spain", into: name)
      // #2891: the software keyboard's own keys type the name, which stays in view above it with
      // Cancel and Apply.
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
      keyboard.keys["delete"].tap()
      waitUntil { name.value as? String == "Travel/Spai" }
      keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", "n")).firstMatch.tap()
      waitUntil { name.value as? String == "Travel/Spain" }
      for control in [name, app.buttons["Cancel"], app.buttons["Apply"]] {
        _ = settledFrame(of: control)
        XCTAssertTrue(control.isHittable, "\(control) is out of reach")
        XCTAssertLessThanOrEqual(control.frame.maxY, keyboardTop(app))
      }
      XCTAssertTrue(
        app.buttons["Create “Spain” inside “Travel”, Created in Gmail, then applied"]
          .waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["Apply"].isEnabled)
      attachScreen("Labels with a nested name\(suffix)", of: screen, to: self)
      app.buttons["Cancel"].tap()
      XCTAssertTrue(name.waitForNonExistence(timeout: 10))
    }
    if pad { rotate(app, to: .portrait) }
  }

  // #3790: Settings › Templates first says No templates. New Template names three templates; the
  // Pilot follow-up gets a subject and body, Insert Variable adds My Name at the caret and Save
  // Template stores it, so the template opens again with its subject. iPad shows Settings in
  // landscape, as its P1 frame does. The captures are named after the #1714 frames.
  func testTemplateSettings() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let frame = pad ? "P1" : "I1"
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let screen: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
    if pad {
      rotate(app, to: .landscapeLeft)
      app.buttons["Settings"].firstMatch.tap()
    } else {
      app.buttons["Back to Mailboxes"].tap()
      app.buttons["Account"].tap()
    }
    openSettings("Templates", in: app)
    XCTAssertTrue(text("No templates", in: app).waitForExistence(timeout: 15))
    attachScreen("No templates", of: screen, to: self)
    for name in ["Lease follow-up", "Pilot follow-up", pad ? "Out of office" : "Out of Office"] {
      app.buttons["New Template"].firstMatch.tap()
      let alert = app.alerts.firstMatch
      XCTAssertTrue(alert.waitForExistence(timeout: 10))
      if name == "Lease follow-up" { attachScreen("New Template", of: screen, to: self) }
      alert.textFields.firstMatch.typeText(name)
      alert.buttons["Save Template"].tap()
      XCTAssertTrue(text("Edit “\(name)”", in: app).waitForExistence(timeout: 15))
    }
    app.buttons["Pilot follow-up"].tap()
    let heading = text("Edit “Pilot follow-up”", in: app)
    XCTAssertTrue(heading.waitForExistence(timeout: 15))
    let subject = app.textFields["Subject"]
    focus(subject) { self.hasFocus(subject) }
    type("Next steps for the Northwind pilot", into: subject)
    // XCUITest never reports the multiline field as focused, so hardware keys type the body once
    // Subject gives up focus. On iPhone its element tap misses the empty field, which a touch at
    // its first line focuses; on iPad the element tap lands.
    let body = app.textViews["Body of Pilot follow-up"]
    if pad {
      body.tap()
    } else {
      body.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.15)).tap()
    }
    waitUntil({ !self.hasFocus(subject) }, timeout: 10)
    press(
      "Hi {First Name},\nThanks for your time. We can start the Northwind pilot on {Start date}"
        + " with 20 seats.\nBest, ", in: app)
    waitUntil { (body.value as? String)?.hasSuffix("Best, ") == true }
    // Leaving the field keeps the caret where Insert Variable adds its variable. A tap while the
    // software keyboard is still sliding in can leave it up, so the heading is tapped again.
    let keyboard = app.keyboards.firstMatch
    heading.tap()
    for _ in 0..<2 where !keyboard.waitForNonExistence(timeout: 5) { heading.tap() }
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    app.buttons["Insert Variable"].tap()
    let myName = app.buttons["My Name"]
    XCTAssertTrue(myName.waitForExistence(timeout: 10))
    attachScreen("\(frame) Insert Variable", of: screen, to: self)
    myName.tap()
    waitUntil { (body.value as? String)?.hasSuffix("Best, {My Name}") == true }
    app.buttons["Save Template"].firstMatch.tap()
    // Another template opens without asking, so the changes were stored.
    app.buttons["Lease follow-up"].tap()
    XCTAssertTrue(text("Edit “Lease follow-up”", in: app).waitForExistence(timeout: 15))
    XCTAssertFalse(app.alerts.firstMatch.exists)
    app.buttons["Pilot follow-up"].tap()
    XCTAssertTrue(heading.waitForExistence(timeout: 15))
    XCTAssertEqual(subject.value as? String, "Next steps for the Northwind pilot")
    attachScreen("\(frame) Templates", of: screen, to: self)
    try audit(app, "Templates")
    guard pad else { return }
    // At the largest text size Add Link starts its row and stays inside the editor, so its title
    // wraps rather than clips. Portrait keeps the frames in the window's own axes.
    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    let templates = app.buttons["Templates"]
    waitWithoutWelcome(
      for: templates, app.buttons["Unread. Rowan Hale. Garden plans for spring"], in: app)
    rotate(app, to: .portrait)
    // At this size the list hides the sidebar that holds Settings.
    if !templates.exists {
      let sidebar = app.buttons["Show Sidebar"]
      if sidebar.exists { sidebar.tap() }
      app.buttons["Settings"].firstMatch.tap()
    }
    openSettings("Templates", in: app)
    let addLink = app.buttons["Add Link"]
    XCTAssertTrue(addLink.waitForExistence(timeout: 15))
    for _ in 0..<8 where !addLink.isHittable { app.swipeUp() }
    attachScreen("P1 Templates at the largest text size", of: app, to: self)
    let newTemplate = app.buttons["New Template"].firstMatch
    XCTAssertEqual(addLink.frame.minX, newTemplate.frame.minX, accuracy: 1)
    let editor = app.textViews["Body of Lease follow-up"]
    XCTAssertLessThanOrEqual(addLink.frame.maxX, editor.frame.maxX + 2)
  }

  // #3864: Settings › Accounts lists the Primary Profile's Gmail and Microsoft connections in the
  // order they were added; in edit mode a drag moves Microsoft first, and Use Standard Order
  // returns Gmail to the top.
  func testConnectionOrder() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let screen: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
    if pad {
      rotate(app, to: .landscapeLeft)
      app.buttons["Settings"].firstMatch.tap()
    } else {
      app.buttons["Back to Mailboxes"].tap()
      app.buttons["Account"].tap()
    }
    openSettings("Email Accounts", in: app)
    addMailbox("Microsoft 365 and Outlook", in: app)
    XCTAssertTrue(text("casey@example.invalid", in: app).waitForExistence(timeout: 15))
    openSettings("Accounts", in: app)
    // Each row reads its provider, address and Color as one element, a button outside Edit.
    let row = { (name: String) in
      app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name))
        .firstMatch
    }
    let gmail = row("Gmail, other@example.invalid")
    let microsoft = row("Microsoft, casey@example.invalid")
    XCTAssertTrue(gmail.waitForExistence(timeout: 15))
    XCTAssertLessThan(gmail.frame.minY, microsoft.frame.minY)
    attachScreen(pad ? "P1 Connections" : "I1 Connections", of: screen, to: self)
    app.buttons["Edit"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10))
    attachScreen(pad ? "P3 Editing order" : "I3 Editing", of: screen, to: self)
    // The system list's reorder handle sits at the row's trailing edge.
    let handle = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reorder"))
    XCTAssertEqual(handle.count, 2)
    // A slow drag that holds above the first handle lets the list settle on the new position.
    handle.element(boundBy: 1).press(
      forDuration: 0.1, thenDragTo: handle.element(boundBy: 0), withVelocity: .slow,
      thenHoldForDuration: 0.5)
    waitUntil { microsoft.frame.minY < gmail.frame.minY }
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Edit"].firstMatch.waitForExistence(timeout: 10))
    // The stored order keeps Microsoft first once the save lets Use Standard Order act again.
    let standard = app.buttons["Use Standard Order"]
    waitUntil { standard.isEnabled }
    XCTAssertLessThan(microsoft.frame.minY, gmail.frame.minY)
    standard.tap()
    waitUntil { gmail.frame.minY < microsoft.frame.minY }
    try audit(app, "Accounts")
    // Use Standard Order and the footer grow with the text size, which the audit misses at times.
    let height = standard.frame.height
    XCTAssertGreaterThan(height, 0)
    let footer = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Tap Edit, then drag")
    ).firstMatch
    let footerHeight = footer.frame.height
    XCTAssertGreaterThan(footerHeight, 0)
    openAccountsAtLargestText(app, pad: pad)
    // At this size the list builds the button's row only once it scrolls into view.
    XCTAssertTrue(gmail.waitForExistence(timeout: 15))
    for _ in 0..<10 where !(standard.exists && standard.isHittable) { app.swipeUp() }
    XCTAssertTrue(standard.isHittable)
    XCTAssertGreaterThan(standard.frame.height, height * 1.5)
    XCTAssertGreaterThan(footer.frame.height, footerHeight * 1.5)
    attachScreen("Accounts at the largest text size", of: screen, to: self)
  }

  // #3997: Settings › Accounts names each account's Color, and its row opens the Color page, where
  // a choice saves it. The synthetic Convex refuses the second Color save once, which keeps the last
  // Color and offers Try Again.
  func testConnectionColors() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Apple"].tap()
    XCTAssertTrue(app.buttons["Microsoft 365 and Outlook"].waitForExistence(timeout: 15))
    app.buttons["Microsoft 365 and Outlook"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    openSettings("Email Accounts", in: app)
    addMailbox("Gmail", in: app)
    XCTAssertTrue(text("other@example.invalid", in: app).waitForExistence(timeout: 15))
    openSettings("Account & Devices", in: app)
    enter(
      String(app.staticTexts["recovery-key"].label.suffix(4)),
      into: app.textFields["Last four characters"], in: app)
    app.buttons["Confirm Recovery Key"].tap()
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Quarterly planning"))
        .firstMatch.waitForExistence(timeout: 30))
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let screen: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
    if pad {
      rotate(app, to: .landscapeLeft)
      app.buttons["Settings"].firstMatch.tap()
    } else {
      app.buttons["Back to Mailboxes"].tap()
      app.buttons["Account"].tap()
    }
    openSettings("Accounts", in: app)
    let row = app.buttons["Gmail, other@example.invalid, No color"]
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Microsoft, casey@example.invalid, No color"].exists)
    // Taps land in the blank middle of each row, which the whole row answers.
    let middle = CGVector(dx: 0.62, dy: 0.5)
    row.coordinate(withNormalizedOffset: middle).tap()
    let blue = app.buttons["Blue"]
    XCTAssertTrue(blue.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["No color"].isSelected)
    try audit(app, "Color")
    blue.coordinate(withNormalizedOffset: middle).tap()
    waitUntil { blue.isSelected }
    app.buttons["Teal"].tap()
    let failed = app.staticTexts.matching(
      NSPredicate(format: "label == %@", "Couldn’t save Teal. other@example.invalid stays Blue."))
    XCTAssertTrue(failed.firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(blue.isSelected)
    attachScreen(pad ? "P2 Color, save failed" : "I2 Color, save failed", of: screen, to: self)
    try audit(app, "Color, save failed")
    // The header and footer grow with the text size, which the audit at times misses for them.
    let header = app.staticTexts["Gmail · other@example.invalid"]
    let footer = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "The dot appears")
    ).firstMatch
    XCTAssertTrue(header.waitForExistence(timeout: 15))
    let heights = (header: header.frame.height, footer: footer.frame.height)
    XCTAssertGreaterThan(heights.header, 0)
    XCTAssertGreaterThan(heights.footer, 0)
    let retry = app.buttons["Try Again"]
    // Its width, as its height starts at the 44pt touch target's minimum.
    let retryWidth = retry.frame.width
    XCTAssertGreaterThan(retryWidth, 0)
    retry.tap()
    let teal = app.buttons["Teal"]
    waitUntil { teal.isSelected }
    if pad {
      app.buttons["Back"].firstMatch.tap()
    } else {
      app.navigationBars.buttons["BackButton"].tap()
    }
    XCTAssertTrue(
      app.buttons["Gmail, other@example.invalid, Teal"].waitForExistence(timeout: 15))
    attachScreen(pad ? "P1 Accounts, colored" : "I1 Accounts, colored", of: screen, to: self)
    // The Inbox's unread dots of the Gmail mailbox take Teal.
    if !pad {
      app.navigationBars.buttons["BackButton"].tap()
    }
    app.buttons[settingsExit].firstMatch.tap()
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Quarterly planning"))
        .firstMatch.waitForExistence(timeout: 30))
    attachScreen("Inbox, Gmail colored Teal", of: screen, to: self)
    openAccountsAtLargestText(app, pad: pad)
    let gmail = app.buttons["Gmail, other@example.invalid, Teal"]
    XCTAssertTrue(gmail.waitForExistence(timeout: 15))
    gmail.tap()
    XCTAssertTrue(header.waitForExistence(timeout: 15))
    XCTAssertGreaterThan(header.frame.height, heights.header * 1.5)
    // Audited before scrolling to the footer, which tucks the top rows under the navigation bar.
    try audit(app, "Color at the largest text size")
    // A relaunch starts the synthetic Convex again, which refuses this second Color save too, so the
    // toast's Try Again shows at this size.
    blue.tap()
    waitUntil { blue.isSelected }
    app.buttons["Purple"].tap()
    XCTAssertTrue(retry.waitForExistence(timeout: 15))
    XCTAssertGreaterThan(retry.frame.width, retryWidth * 1.5)
    for _ in 0..<10 where !(footer.exists && footer.isHittable) { app.swipeUp() }
    XCTAssertTrue(footer.isHittable)
    XCTAssertGreaterThan(footer.frame.height, heights.footer * 1.5)
    attachScreen("Color at the largest text size", of: screen, to: self)
  }

  // Relaunches the app at the largest text size and opens Settings › Accounts.
  private func openAccountsAtLargestText(_ app: XCUIApplication, pad: Bool) {
    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    let accounts = app.buttons["Accounts"]
    if pad {
      waitWithoutWelcome(
        for: accounts, app.buttons["Show Sidebar"], app.buttons["Hide Sidebar"], in: app)
      if !accounts.exists {
        showSidebar(app)
        app.buttons["Settings"].firstMatch.tap()
      }
    } else {
      let back = app.buttons["Back to Mailboxes"]
      waitWithoutWelcome(for: accounts, back, in: app)
      if !accounts.exists {
        back.tap()
        app.buttons["Account"].tap()
      }
    }
    openSettings("Accounts", in: app)
  }

  // #2898: on iPhone a Gmail reader's Reply, Labels, New Label and Move sheets each stay in place
  // at a downward swipe released early, and close at a completed one, after which they open again.
  func testSheetSwipes() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "The sheets are iPhone's")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    let replyAll = app.buttons["Reply All"]
    // The Labels and New Label sheets share the Labels heading.
    let heading = app.staticTexts["Labels"].firstMatch
    let newLabel = app.buttons["New Label…"]
    let name = app.textFields["Label name"]
    func openReply() {
      // A closing sheet can still cover Reply.
      let reply = app.buttons["Reply"]
      waitUntil { reply.isHittable }
      reply.tap()
      XCTAssertTrue(replyAll.waitForExistence(timeout: 10))
    }
    func openLabels() {
      if !replyAll.exists { openReply() }
      app.buttons["Labels"].tap()
      XCTAssertTrue(newLabel.waitForExistence(timeout: 10))
    }
    let keyboard = app.keyboards.firstMatch
    func swipes(
      _ sheet: String, from grab: XCUIElement, shown: XCUIElement, typing: Bool = false,
      open: () -> Void
    ) {
      open()
      XCTAssertTrue(shown.waitForExistence(timeout: 10))
      if typing {
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "\(sheet) has no keyboard")
      }
      let rest = settledFrame(of: grab)
      swipeReleasedEarly(from: grab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
      XCTAssertEqual(settledFrame(of: grab), rest, "\(sheet) moved after a swipe released early")
      XCTAssertTrue(shown.exists, "\(sheet) closed at a swipe released early")
      XCTAssertEqual(
        keyboard.exists, typing, "\(sheet) changed the keyboard at a swipe released early")
      attachScreen("\(sheet) after a swipe released early", of: app, to: self)
      // An element swipe is too short to dismiss; drag most of the way down the screen.
      let complete = {
        let start = grab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
          forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 400)),
          withVelocity: .fast, thenHoldForDuration: 0)
      }
      // With the software keyboard up, as New Label's focused name brings it, the system sheet
      // lowers the keyboard at the first swipe and closes at the next.
      if typing {
        complete()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "\(sheet) kept the keyboard")
        XCTAssertTrue(shown.exists, "\(sheet) closed with the keyboard up")
        _ = settledFrame(of: grab)
        attachScreen("\(sheet) after a swipe lowered the keyboard", of: app, to: self)
      }
      complete()
      XCTAssertTrue(
        shown.waitForNonExistence(timeout: 5), "\(sheet) stayed after a completed swipe")
      open()
      XCTAssertTrue(shown.waitForExistence(timeout: 10), "\(sheet) did not open again")
    }
    // #3127: a swipe released early from the Filters sheet's Apply, a system button, neither
    // applies the edit nor closes the sheet; a tap on Apply applies it. #3194: one released early
    // from Unread, a system button too, leaves it checked; a tap clears it.
    let filter = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Filter")).firstMatch
    filter.tap()
    let summary = app.buttons["Filtered by Unread"]
    XCTAssertTrue(summary.waitForExistence(timeout: 10))
    let apply = app.buttons["Apply Filters"]
    let unread = app.buttons["Unread"]
    let openFilters = {
      if apply.exists { return }
      summary.tap()
      XCTAssertTrue(unread.waitForExistence(timeout: 10))
      XCTAssertTrue(unread.isSelected)
      _ = self.settledFrame(of: unread)
      self.swipeReleasedEarly(
        from: unread.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
      _ = self.settledFrame(of: unread)
      XCTAssertTrue(apply.exists, "A swipe released early from Unread closed the Filters sheet")
      XCTAssertTrue(unread.isSelected, "A swipe released early from Unread cleared it")
      // Clearing Unread turns the filter off once applied.
      unread.tap()
      self.waitUntil { !unread.isSelected }
    }
    swipes("Filters sheet from Apply", from: apply, shown: apply, open: openFilters)
    _ = settledFrame(of: apply)
    apply.tap()
    XCTAssertTrue(apply.waitForNonExistence(timeout: 5), "Apply did not close the Filters sheet")
    XCTAssertTrue(summary.waitForNonExistence(timeout: 5), "Apply did not apply the edit")
    rowan.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    swipes("Reply sheet", from: replyAll, shown: replyAll, open: openReply)
    // #3077, #3074: a swipe released early fires none of the SwiftUI buttons, Close, the tiles,
    // the rows or New Label…; a tap on Close still closes.
    // A row sits too low for the completed swipe's drag, so it takes only the early release.
    let spam = app.buttons["Move to Spam"]
    let rest = settledFrame(of: spam)
    swipeReleasedEarly(from: spam.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertEqual(settledFrame(of: spam), rest, "Reply sheet moved after a swipe released early")
    XCTAssertTrue(replyAll.exists, "Move to Spam closed the Reply sheet at a swipe released early")
    attachScreen("Reply sheet from Move to Spam after a swipe released early", of: app, to: self)
    let close = app.buttons["Close"]
    swipes("Reply sheet from Close", from: close, shown: replyAll) {
      if !replyAll.exists { openReply() }
    }
    _ = settledFrame(of: close)
    close.tap()
    XCTAssertTrue(replyAll.waitForNonExistence(timeout: 5), "Close did not close the Reply sheet")
    swipes("Labels sheet", from: heading, shown: newLabel, open: openLabels)
    // New Label… would open New Label, which brings the keyboard.
    swipes("Labels sheet from New Label…", from: newLabel, shown: newLabel) {
      if !newLabel.exists { openLabels() }
    }
    // #3195: a label row is a system button too; a swipe released early from it neither applies
    // its label nor moves the sheet.
    if !newLabel.exists { openLabels() }
    let travelLabel = app.buttons["Travel"]
    XCTAssertTrue(travelLabel.waitForExistence(timeout: 10))
    XCTAssertFalse(travelLabel.isSelected)
    let labelsRest = settledFrame(of: newLabel)
    swipeReleasedEarly(
      from: travelLabel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertEqual(
      settledFrame(of: newLabel), labelsRest, "Labels sheet moved after a swipe released early")
    XCTAssertFalse(travelLabel.isSelected, "A swipe released early applied Travel")
    attachScreen("Labels sheet from a label after a swipe released early", of: app, to: self)
    swipes("New Label sheet", from: heading, shown: name, typing: true) {
      if !newLabel.exists { openLabels() }
      newLabel.tap()
    }
    // The reopened sheet may still be rising.
    let cancel = app.buttons["Cancel"]
    _ = settledFrame(of: cancel)
    cancel.tap()
    XCTAssertTrue(name.waitForNonExistence(timeout: 10))
    // #3073, #3125: Back, Close, Cancel and the folder rows are system buttons; no swipe presses
    // one.
    let caption = app.staticTexts["Move this message to another folder."].firstMatch
    let openMove = {
      if caption.exists { return }
      if !replyAll.exists { openReply() }
      app.buttons["Move to…"].tap()
    }
    // The reader's own Back stays in the tree behind the sheet.
    let moveSheet = app.otherElements["move-sheet"]
    swipes("Move sheet from Close", from: app.buttons["Close"], shown: caption, open: openMove)
    swipes("Move sheet from Back", from: moveSheet.buttons["Back"], shown: caption, open: openMove)
    swipes(
      "Move sheet from a folder", from: app.buttons["Move to Travel"], shown: caption,
      open: openMove)
    let accounts = app.staticTexts["Accounts"].firstMatch
    swipes("Move sheet from Cancel", from: moveSheet.buttons["Cancel"], shown: accounts) {
      if accounts.exists { return }
      openMove()
      moveSheet.buttons["Back"].tap()
    }
    moveSheet.buttons["Cancel"].tap()
    XCTAssertTrue(accounts.waitForNonExistence(timeout: 5))
    let moved = "A Move sheet swipe moved the message"
    XCTAssertTrue(header("rowan@example.invalid", in: app).exists, moved)
    XCTAssertFalse(app.buttons["Undo"].exists, moved)
    // #3125: the folder row the swipe left alone still moves the message at a tap.
    openMove()
    let travel = app.buttons["Move to Travel"]
    XCTAssertTrue(travel.waitForExistence(timeout: 10))
    _ = settledFrame(of: travel)
    travel.tap()
    XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 15), "Move to Travel moved nothing")
  }

  // A downward swipe on a sheet, held short and released at rest, which leaves the sheet in place.
  private func swipeReleasedEarly(from start: XCUICoordinate) {
    start.press(
      forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 100)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
  }

  // #2879: on iPad one tap outside closes the Inbox's Filters popover, the reader toolbar's
  // Labels popover, More's system menu without choosing an action, and the Labels popover More's
  // Move to… opens; Escape closes both Labels popovers. Each close waits for the popover to
  // settle, then taps once.
  func testPopoverDismissal() throws {
    continueAfterFailure = false
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "The popovers are iPad's")
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    // Three taps outside, then Command-period, which UIKit delivers as Escape (#1396).
    func closes(
      _ name: String, outside: CGVector, escape: Bool = true, open: () -> Void,
      shown: XCUIElement
    ) {
      for (index, close) in (["tap", "tap", "tap"] + (escape ? ["Escape"] : [])).enumerated() {
        open()
        XCTAssertTrue(shown.waitForExistence(timeout: 10))
        _ = settledFrame(of: shown)
        if index == 0 { attachScreen(name, of: app, to: self) }
        XCTAssertTrue(shown.exists, "\(name) closed before the \(close)")
        if close == "Escape" {
          app.typeKey(".", modifierFlags: .command)
        } else {
          app.windows.firstMatch.coordinate(withNormalizedOffset: outside).tap()
        }
        XCTAssertTrue(
          shown.waitForNonExistence(timeout: 5), "\(name) stayed open after one \(close)")
      }
    }
    // The Filters popover sits on the bar at the bottom of the window; the Inbox journey covers
    // its Escape.
    let filter = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Filter")).firstMatch
    XCTAssertTrue(filter.waitForExistence(timeout: 10))
    filter.tap()
    let summary = app.buttons["Filtered by Unread"]
    XCTAssertTrue(summary.waitForExistence(timeout: 10))
    closes(
      "Filters popover", outside: CGVector(dx: 0.5, dy: 0.15), escape: false,
      open: { summary.tap() }, shown: app.buttons["Apply Filters"])
    // #3132: opened in landscape beside the sidebar, the popover hugs its rows 13pt above the
    // control and holds still, and Apply takes a tap.
    rotate(app, to: .landscapeLeft)
    summary.tap()
    let apply = app.buttons["Apply Filters"]
    XCTAssertTrue(apply.waitForExistence(timeout: 10))
    let popover = settledFrame(of: app.popovers.firstMatch)
    let rows = app.descendants(matching: .any).matching(identifier: "filters").firstMatch.frame
    let placed = settledFrame(of: apply)
    print("#3132 popover \(popover) rows \(rows) control \(filter.frame) apply \(placed)")
    XCTAssertEqual(popover.height, rows.height, accuracy: 1)
    XCTAssertEqual(filter.frame.minY - popover.maxY, 13, accuracy: 2)
    XCTAssertEqual(placed.height, 44, accuracy: 1)
    attachScreen("Filters popover in Landscape", of: XCUIScreen.main, to: self)
    Thread.sleep(forTimeInterval: 1)
    XCTAssertEqual(app.popovers.firstMatch.frame, popover)
    XCTAssertEqual(apply.frame, placed)
    // Applying a cleared Unread turns the filter off, which a tap outside the popover would not.
    let unread = app.buttons["Unread"]
    XCTAssertTrue(unread.isSelected)
    unread.tap()
    waitUntil { !unread.isSelected }
    apply.tap()
    XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
    XCTAssertTrue(summary.waitForNonExistence(timeout: 10))
    rotate(app, to: .portrait)
    rowan.tap()
    let reader = header("rowan@example.invalid", in: app)
    XCTAssertTrue(reader.waitForExistence(timeout: 10))
    // The reader's toolbar is at the top; the taps land low in the window, beside the message.
    let low = CGVector(dx: 0.5, dy: 0.9)
    let newLabel = app.buttons["New Label…"]
    closes("Labels popover", outside: low, open: { app.buttons["Labels"].tap() }, shown: newLabel)
    let more = app.buttons["More"]
    // The system menu closed at Command-period in only three of five runs; its Escape waits for a
    // hardware keyboard (#2873).
    closes(
      "More menu", outside: low, escape: false, open: { more.tap() },
      shown: app.buttons["Mark as Unread"])
    closes(
      "Labels popover from Move to…", outside: low,
      open: {
        more.tap()
        let moveTo = app.buttons["Move to…"]
        XCTAssertTrue(moveTo.waitForExistence(timeout: 10))
        moveTo.tap()
      }, shown: newLabel)
    // No tap reached the window behind: the message is still open and still read.
    XCTAssertTrue(reader.exists)
    XCTAssertTrue(app.buttons["Rowan Hale. Garden plans for spring"].exists)
  }

  // #3535: iPad's More leads with Print…, which opens the system print panel with the open
  // message; closing the panel without printing says nothing.
  func testMessagePrint() throws {
    continueAfterFailure = false
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPhone's frames have no Print…")
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    // Landscape, as the approved P1 frame draws the menu.
    rotate(app, to: .landscapeLeft)
    rowan.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    // Print… waits for the body.
    XCTAssertTrue(
      app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "seed order"))
        .firstMatch.waitForExistence(timeout: 15))
    app.buttons["More"].tap()
    let print = app.buttons["Print…"]
    XCTAssertTrue(print.waitForExistence(timeout: 10))
    XCTAssertTrue(print.isEnabled)
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    attachScreen("More menu with Print", of: XCUIScreen.main, to: self)
    print.tap()
    // The system print panel, in the app's own process, offers its Print button.
    let panel = app.buttons.matching(NSPredicate(format: "label == %@", "Print")).firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 30))
    _ = settledFrame(of: panel)
    attachScreen("Print panel", of: XCUIScreen.main, to: self)
    let cancel = app.buttons["Cancel"]
    if cancel.exists {
      cancel.tap()
    } else {
      app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.95)).tap()
    }
    XCTAssertTrue(panel.waitForNonExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["This message couldn’t be printed"].waitForExistence(timeout: 3))
  }

  // #3553: iPad's More offers Export as PDF… after Print…, which opens Save to Files with the open
  // message's PDF named after its subject; saving it says nothing, and Files then lists it.
  func testMessageExportPDF() throws {
    continueAfterFailure = false
    try XCTSkipUnless(
      UIDevice.current.userInterfaceIdiom == .pad, "iPhone's frames have no Export as PDF…")
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
      if files.state != .notRunning { files.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    // Landscape, as the approved P1 frame draws the menu.
    rotate(app, to: .landscapeLeft)
    rowan.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    // Export as PDF… waits for the body.
    XCTAssertTrue(
      app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "seed order"))
        .firstMatch.waitForExistence(timeout: 15))
    app.buttons["More"].tap()
    let export = app.buttons["Export as PDF…"]
    XCTAssertTrue(export.waitForExistence(timeout: 10))
    XCTAssertTrue(export.isEnabled)
    XCTAssertLessThan(app.buttons["Print…"].frame.minY, export.frame.minY)
    attachScreen("More menu with Export as PDF", of: XCUIScreen.main, to: self)
    export.tap()
    // Save to Files, in the app's own process, names the PDF after the subject.
    let named = app.descendants(matching: .any)
      .matching(
        NSPredicate(
          format: "label CONTAINS %@ OR value CONTAINS %@",
          "Garden plans for spring", "Garden plans for spring"))
    let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Move"]))
      .firstMatch
    guard save.waitForExistence(timeout: 30) else {
      print(app.debugDescription)
      return XCTFail("Save to Files did not open")
    }
    _ = settledFrame(of: save)
    attachScreen("Save to Files", of: XCUIScreen.main, to: self)
    XCTAssertTrue(named.firstMatch.exists, app.debugDescription)
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 15))
    XCTAssertFalse(
      app.staticTexts["This message couldn’t be exported"].waitForExistence(timeout: 3))
    // Files lists the saved PDF.
    files.launch()
    let saved = files.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Garden plans for spring")).firstMatch
    let onMyIPad = files.cells["On My iPad"]
    XCTAssertTrue(onMyIPad.waitForExistence(timeout: 20))
    onMyIPad.tap()
    XCTAssertTrue(saved.waitForExistence(timeout: 10), files.debugDescription)
    attachScreen("Files with the PDF", of: XCUIScreen.main, to: self)
  }

  // #3999: iPad's More leads with Thank and Reply for Ondřej Beneš's introduction of Lena Fischer
  // (P1). The Reply All opens with Review these changes (P2); Apply Changes moves Ondřej to Bcc and
  // Lena to To with the Recipients changed toast (P3), whose Undo puts them back.
  func testIPadThankAndReply() throws {
    continueAfterFailure = false
    try XCTSkipUnless(
      UIDevice.current.userInterfaceIdiom == .pad, "iPhone's Reply sheet has no Thank and Reply")
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    app.buttons["Continue"].tap()
    app.buttons["Sign in with Apple"].tap()
    XCTAssertTrue(app.buttons["Microsoft 365 and Outlook"].waitForExistence(timeout: 15))
    app.buttons["Microsoft 365 and Outlook"].tap()
    XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
    // The introduction came to the Gmail mailbox.
    openSettings("Email Accounts", in: app)
    addMailbox("Gmail", in: app)
    XCTAssertTrue(text("other@example.invalid", in: app).waitForExistence(timeout: 15))
    openSettings("Account & Devices", in: app)
    enter(
      String(app.staticTexts["recovery-key"].label.suffix(4)),
      into: app.textFields["Last four characters"], in: app)
    app.buttons["Confirm Recovery Key"].tap()
    let row = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Intro: Mara, meet Lena")
    )
    .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    // Landscape, as the approved frames draw it.
    rotate(app, to: .landscapeLeft)
    row.tap()
    // Reply All is enabled once the reader has read the message's headers.
    let replyAll = app.buttons["Reply All"]
    XCTAssertTrue(replyAll.waitForExistence(timeout: 15))
    waitUntil({ replyAll.isEnabled }, timeout: 15)
    // Thank and Reply joins More once the message's headers load; a menu opened before then lacks
    // it, so close it and open More again.
    // The system menu reads the subtitle with the title.
    let item = app.buttons["Thank Ondřej and Reply to Lena, Moves Ondřej to Bcc"]
    for _ in 0..<5 {
      app.buttons["More"].tap()
      if item.waitForExistence(timeout: 3) { break }
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.9)).tap()
    }
    XCTAssertTrue(item.isEnabled)
    _ = settledFrame(of: item)
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    attachScreen("P1 More with Thank and Reply", of: XCUIScreen.main, to: self)
    item.tap()

    let ondrej = app.buttons["To: Ondřej Beneš <ondrej@example.invalid>"]
    let bcc = app.buttons["Bcc: Ondřej Beneš <ondrej@example.invalid>"]
    let apply = app.buttons["Apply Changes"]
    XCTAssertTrue(apply.waitForExistence(timeout: 30))
    XCTAssertTrue(ondrej.exists)
    _ = settledFrame(of: apply)
    attachScreen("P2 Review these changes", of: XCUIScreen.main, to: self)
    apply.tap()
    let changed = app.staticTexts["Recipients changed"].firstMatch
    XCTAssertTrue(changed.waitForExistence(timeout: 10))
    XCTAssertTrue(bcc.exists)
    XCTAssertTrue(app.buttons["To: Lena Fischer <lena.fischer@example.invalid>"].exists)
    _ = settledFrame(of: changed)
    attachScreen("P3 Recipients changed", of: XCUIScreen.main, to: self)
    // The toast's Undo, nearest its message, puts every change back.
    let undo = app.buttons.matching(NSPredicate(format: "label == %@", "Undo"))
      .allElementsBoundByIndex.min {
        abs($0.frame.midY - changed.frame.midY) < abs($1.frame.midY - changed.frame.midY)
      }
    try XCTUnwrap(undo).tap()
    XCTAssertTrue(ondrej.waitForExistence(timeout: 10))
    XCTAssertFalse(bcc.exists)
    XCTAssertTrue(app.buttons["Cc: Lena Fischer <lena.fischer@example.invalid>"].exists)
  }

  // #2907: each presenter stays shown, its controls in reach, while the device turns to Landscape
  // and back, the link confirmation too (#2909); iPad's More menu closes as the system closes
  // menus at a turn. CI covers the iPad Filters popover and `testComposerSheet` the iPhone composer.
  func testPresenterRotation() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let window = app.windows.firstMatch
    func turn(to orientation: UIDeviceOrientation) {
      XCUIDevice.shared.orientation = orientation
      waitUntil { (window.frame.width > window.frame.height) == orientation.isLandscape }
    }
    func turns(_ name: String, _ controls: [XCUIElement]) {
      attachScreen(name, of: app, to: self)
      for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
        turn(to: orientation)
        _ = settledFrame(of: controls[0])
        for control in controls {
          waitUntil { control.exists && control.isHittable }
        }
        // An app screenshot draws the landscape window turned and clipped to portrait bounds.
        if orientation.isLandscape {
          attachScreen("\(name) in Landscape", of: XCUIScreen.main, to: self)
        }
      }
    }
    if phone {
      let filter = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Filter")).firstMatch
      XCTAssertTrue(filter.waitForExistence(timeout: 10))
      filter.tap()
      let summary = app.buttons["Filtered by Unread"]
      XCTAssertTrue(summary.waitForExistence(timeout: 10))
      summary.tap()
      let apply = app.buttons["Apply Filters"]
      XCTAssertTrue(apply.waitForExistence(timeout: 10))
      turns("Filters sheet", [apply])
      apply.tap()
      XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
      filter.tap()
      XCTAssertTrue(summary.waitForNonExistence(timeout: 10))
    } else {
      app.buttons["New Message"].tap()
      let subject = app.textFields["Subject"]
      XCTAssertTrue(subject.waitForExistence(timeout: 15))
      turns("Composer card", [subject, app.buttons["Close"]])
      app.buttons["Close"].tap()
      XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    }
    rowan.tap()
    XCTAssertTrue(header("rowan@example.invalid", in: app).waitForExistence(timeout: 10))
    // iPhone drops a tap that lands while the reader is still being pushed; its rendered body shows
    // the push has settled.
    XCTAssertTrue(webText("seed order", in: app).waitForExistence(timeout: 15))
    app.descendants(matching: .any).matching(identifier: "message-link-control")
      .matching(NSPredicate(format: "label == %@", "garden plan")).firstMatch.tap()
    let alert = app.alerts["Open this link in your browser?"]
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    turns("Link confirmation", [alert.buttons["Open Link"], alert.buttons["Cancel"]])
    alert.buttons["Cancel"].tap()
    XCTAssertTrue(alert.waitForNonExistence(timeout: 10))
    let newLabel = app.buttons["New Label…"]
    if phone {
      app.buttons["Reply"].tap()
      let replyAll = app.buttons["Reply All"]
      XCTAssertTrue(replyAll.waitForExistence(timeout: 10))
      turns("Reply sheet", [replyAll, app.buttons["Labels"]])
    } else {
      let more = app.buttons["More"]
      more.tap()
      let unread = app.buttons["Mark as Unread"]
      XCTAssertTrue(unread.waitForExistence(timeout: 10))
      attachScreen("More menu", of: app, to: self)
      turn(to: .landscapeLeft)
      XCTAssertTrue(unread.waitForNonExistence(timeout: 10))
      more.tap()
      XCTAssertTrue(unread.waitForExistence(timeout: 10))
      attachScreen("More menu in Landscape", of: XCUIScreen.main, to: self)
      turn(to: .portrait)
      XCTAssertTrue(unread.waitForNonExistence(timeout: 10))
    }
    app.buttons["Labels"].tap()
    XCTAssertTrue(newLabel.waitForExistence(timeout: 10))
    turns("Labels", [newLabel])
    newLabel.tap()
    let name = app.textFields["Label name"]
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    turns("New Label", [name, app.buttons["Cancel"]])
    app.buttons["Cancel"].tap()
    XCTAssertTrue(name.waitForNonExistence(timeout: 10))
    if !phone {
      app.buttons["Reply"].tap()
      let composer = app.otherElements["composer-overlay"]
      XCTAssertTrue(composer.waitForExistence(timeout: 15))
      turns("Docked reply", [app.buttons["Close"]])
      app.buttons["Close"].tap()
      XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    }
  }

  // #2457: Send's menu offers Send Now, "No Undo", which sends without the Undo Send Window: the
  // composer closes and no Outbox row waits to send with Undo.
  func testSendNow() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    app.buttons["New Message"].tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    to.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("maya@example.invalid", into: to)
    let subject = app.textFields["Subject"]
    subject.tap()
    type("Venue for the offsite", into: subject)
    app.buttons["Send"].press(forDuration: 1.2)
    let sendNow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send Now"))
      .firstMatch
    XCTAssertTrue(sendNow.waitForExistence(timeout: 15))
    XCTAssertTrue(
      sendNow.label.contains("No Undo") || app.staticTexts["No Undo"].exists, sendNow.label)
    attachScreen("Send menu with Send Now", of: app, to: self)
    sendNow.tap()
    XCTAssertTrue(app.otherElements["composer-overlay"].waitForNonExistence(timeout: 15))
    // The provider takes the message, and the Outbox leaves Mailboxes. Jest proves the handoff skips
    // the Undo Send Window; synthetic Gmail keeps no Sent copy to check here.
    revealSwitcher(app, app.buttons["All Inboxes"])
    XCTAssertTrue(app.buttons["Outbox"].waitForNonExistence(timeout: 30))
    attachScreen("After Send Now", of: app, to: self)
  }

  // #3620: a long press on an Inbox row opens its menu. Pin, Unpin and Archive close the menu while
  // the list redraws the row, or removes it, and the app keeps running; Undo returns the row.
  func testRowMenu() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let garden = NSPredicate(format: "label CONTAINS %@", "Rowan Hale. Garden plans for spring")
    let row = app.buttons.matching(garden).firstMatch
    let pinned = app.buttons.matching(
      NSCompoundPredicate(andPredicateWithSubpredicates: [
        garden, NSPredicate(format: "label ENDSWITH %@", ". Pinned"),
      ])
    ).firstMatch
    let choose = { (name: String) in
      XCTAssertTrue(row.waitForExistence(timeout: 30))
      row.press(forDuration: 1.2)
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), "The row menu lacks \(name)")
      item.tap()
      XCTAssertTrue(item.waitForNonExistence(timeout: 10))
      XCTAssertEqual(app.state, .runningForeground, "\(name) ended the app")
    }
    // The menu's dismissal races the list's redraw, so the journey pins and unpins three times.
    for round in 0..<3 {
      choose("Pin")
      XCTAssertTrue(pinned.waitForExistence(timeout: 15))
      if round == 0 { attachScreen("Row menu Pin", of: app, to: self) }
      choose("Unpin")
      XCTAssertTrue(pinned.waitForNonExistence(timeout: 15))
    }
    choose("Archive")
    XCTAssertTrue(row.waitForNonExistence(timeout: 15))
    XCTAssertEqual(app.state, .runningForeground)
    app.buttons["Undo"].firstMatch.tap()
    XCTAssertTrue(row.waitForExistence(timeout: 15))
  }

  // #3528: iPhone's Inbox More (…) offers Select Messages; Select All, the count and Done take the
  // bar, a tap selects a row, and Archive in the toolbar archives both with one toast and one Undo.
  func testSelectMessages() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "Selecting is iPhone's here")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    let ada = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Notes from Tuesday"))
      .firstMatch
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    let more = app.navigationBars.buttons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    more.tap()
    let select = app.buttons["Select Messages"]
    XCTAssertTrue(select.waitForExistence(timeout: 10))
    attachScreen("Inbox More menu", of: app, to: self)
    select.tap()
    XCTAssertTrue(app.navigationBars.buttons["Done"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars.buttons["Select All"].exists)
    XCTAssertTrue(text("0 Selected", in: app).waitForExistence(timeout: 10))
    XCTAssertFalse(app.toolbars.buttons["Archive"].isEnabled)
    rowan.tap()
    ada.tap()
    XCTAssertTrue(text("2 Selected", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(rowan.isSelected)
    let archive = app.toolbars.buttons["Archive"]
    XCTAssertTrue(archive.isEnabled)
    attachScreen("Select Messages", of: app, to: self)
    archive.tap()
    XCTAssertTrue(text("Archived 2 Messages", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(rowan.waitForNonExistence(timeout: 15))
    XCTAssertTrue(more.waitForExistence(timeout: 10))
    attachScreen("Bulk Undo", of: app, to: self)
    app.buttons["Undo"].firstMatch.tap()
    XCTAssertTrue(rowan.waitForExistence(timeout: 15))
    XCTAssertTrue(ada.exists)
  }

  // #3547: beside iPad's reader, Select beside Commands starts selecting: Done, Select All and
  // "N of M selected" take the list's heading, a tap selects a row, and the reader's place shows
  // the selection, whose toolbar Archive archives both with one toast and one Undo.
  func testIPadSelectMessages() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone selects from More")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    let ada = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Notes from Tuesday"))
      .firstMatch
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    // An app screenshot clips the landscape iPad window to its portrait bounds.
    let screen = XCUIScreen.main
    let select = app.buttons["select-messages"]
    XCTAssertTrue(select.waitForExistence(timeout: 15))
    XCTAssertEqual(select.label, "Select")
    attachScreen("iPad Inbox with Select", of: screen, to: self)
    select.tap()
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["select-all"].exists)
    XCTAssertTrue(text("Tap a row to add or remove it", in: app).waitForExistence(timeout: 10))
    let archive = app.buttons["Archive"].firstMatch
    XCTAssertFalse(archive.isEnabled)
    rowan.tap()
    ada.tap()
    XCTAssertTrue(text("2 Messages Selected", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(text("2 of ", in: app).exists)
    XCTAssertTrue(rowan.isSelected)
    XCTAssertTrue(archive.isEnabled)
    attachScreen("iPad Bulk Selection", of: screen, to: self)
    archive.tap()
    XCTAssertTrue(text("Archived 2 Messages", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(rowan.waitForNonExistence(timeout: 15))
    XCTAssertTrue(select.waitForExistence(timeout: 10))
    attachScreen("iPad Bulk Undo", of: screen, to: self)
    app.buttons["Undo"].firstMatch.tap()
    XCTAssertTrue(rowan.waitForExistence(timeout: 15))
    XCTAssertTrue(ada.exists)
    // #3565: the pane's Pin pins both Threads and ends selecting; with both pinned it offers Unpin.
    let pinnedRowan = app.buttons["Unread. Rowan Hale. Garden plans for spring. Pinned"]
    let pinnedAda = app.buttons.matching(
      NSPredicate(
        format: "label CONTAINS %@ AND label ENDSWITH %@", "Notes from Tuesday", ". Pinned")
    ).firstMatch
    select.tap()
    rowan.tap()
    ada.tap()
    let pin = app.buttons["selection-pin"]
    XCTAssertTrue(pin.waitForExistence(timeout: 10))
    XCTAssertTrue(pin.isEnabled)
    pin.tap()
    XCTAssertTrue(pinnedRowan.waitForExistence(timeout: 15))
    XCTAssertTrue(pinnedAda.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 10))
    select.tap()
    pinnedRowan.tap()
    pinnedAda.tap()
    let unpin = app.buttons["selection-unpin"]
    XCTAssertTrue(unpin.waitForExistence(timeout: 10))
    attachScreen("iPad Bulk Selection Unpin", of: screen, to: self)
    unpin.tap()
    XCTAssertTrue(rowan.waitForExistence(timeout: 15))
    XCTAssertTrue(pinnedAda.waitForNonExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 10))
    // #3861: while selecting, a hardware keyboard's Command-A selects every message, as Select All
    // does, and Escape ends selecting, as Done does. The Simulator delivers Escape as Command-period.
    select.tap()
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
    rowan.tap()
    app.typeKey("a", modifierFlags: .command)
    let deselectAll = app.buttons.matching(identifier: "select-all")
      .matching(NSPredicate(format: "label == %@", "Deselect All")).firstMatch
    XCTAssertTrue(deselectAll.waitForExistence(timeout: 10))
    XCTAssertTrue(rowan.isSelected)
    XCTAssertTrue(ada.isSelected)
    attachScreen("iPad Command-A Select All", of: screen, to: self)
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(select.waitForExistence(timeout: 10))
    XCTAssertFalse(rowan.isSelected)
    // #3877: while selecting, Shift-Down selects the row below the one last tapped. With none
    // tapped, Shift-Up selects the last row, and again the row above it.
    select.tap()
    rowan.tap()
    XCTAssertTrue(text("1 Message Selected", in: app).waitForExistence(timeout: 10))
    app.typeKey(.downArrow, modifierFlags: .shift)
    XCTAssertTrue(text("2 Messages Selected", in: app).waitForExistence(timeout: 10))
    XCTAssertTrue(rowan.isSelected)
    attachScreen("iPad Shift-Down Extend Selection", of: screen, to: self)
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 10))
    select.tap()
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
    app.typeKey(.upArrow, modifierFlags: .shift)
    XCTAssertTrue(text("1 Message Selected", in: app).waitForExistence(timeout: 10))
    app.typeKey(.upArrow, modifierFlags: .shift)
    XCTAssertTrue(text("2 Messages Selected", in: app).waitForExistence(timeout: 10))
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 10))
    // #3869: while selecting, a hardware keyboard's Shift-L presses the pane's Pin and E its
    // toolbar's Archive.
    select.tap()
    rowan.tap()
    ada.tap()
    XCTAssertTrue(text("2 Messages Selected", in: app).waitForExistence(timeout: 10))
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(pinnedRowan.waitForExistence(timeout: 15))
    XCTAssertTrue(pinnedAda.waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 10))
    select.tap()
    pinnedRowan.tap()
    XCTAssertTrue(text("1 Message Selected", in: app).waitForExistence(timeout: 10))
    app.typeKey("e", modifierFlags: [])
    XCTAssertTrue(text("Archived 1 Message", in: app).waitForExistence(timeout: 15))
    XCTAssertTrue(pinnedRowan.waitForNonExistence(timeout: 15))
    attachScreen("iPad Bulk Archive (E)", of: screen, to: self)
  }

  // #3742: beside iPad's reader, a hardware keyboard's J and K open the message row below or above
  // the open one, as tapping it does, while the search field still takes j and k as typing, and
  // its Down and Up Arrow do as J and K (#3858).
  func testIPadNextPreviousMessage() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone's reader covers the list")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    let screen = XCUIScreen.main
    // The message rows the list shows, top to bottom, and the one open in the reader.
    let list = app.descendants(matching: .any)["Inbox messages"].firstMatch
    XCTAssertTrue(list.waitForExistence(timeout: 10))
    let rows = list.buttons.matching(NSPredicate(format: "label CONTAINS %@", ". "))
    // Opening a row reads its message, which drops the label's leading "Unread. ".
    func read(_ label: String) -> String { label.replacingOccurrences(of: "Unread. ", with: "") }
    func opened() -> String? {
      rows.matching(NSPredicate(format: "selected == true")).allElementsBoundByIndex.first
        .map { read($0.label) }
    }
    let first = read(rows.element(boundBy: 0).label)
    let second = read(rows.element(boundBy: 1).label)
    XCTAssertNil(opened())
    // K with no message open does nothing; J opens the first message, then the one below.
    press("k", in: app)
    press("j", in: app)
    waitUntil { opened() == first }
    press("j", in: app)
    waitUntil { opened() == second }
    attachScreen("iPad Next Message (J)", of: screen, to: self)
    press("k", in: app)
    waitUntil { opened() == first }
    attachScreen("iPad Previous Message (K)", of: screen, to: self)
    // The search field takes j and k as typing, and the open message stays.
    let search = app.searchFields["Search senders and subjects"]
    focus(search) { self.hasFocus(search) }
    press("jk", in: app)
    waitUntil { search.value as? String == "jk" }
    attachScreen("iPad search typing j and k", of: screen, to: self)
    // #3858: in the search field, Down and Up Arrow open the next and previous result, as J and K
    // do, and the field keeps its focus and text: the next character lands after it.
    // The field's clear button empties it and leaves it focused.
    search.buttons.firstMatch.tap()
    waitUntil { !(search.value as? String ?? "").contains("jk") }
    XCTAssertTrue(hasFocus(search))
    // Every Inbox message's sender address matches, the open newest one first.
    press("example", in: app)
    waitUntil { search.value as? String == "example" }
    waitUntil { rows.count >= 3 && opened() != nil }
    let start = opened()
    app.typeKey(.downArrow, modifierFlags: [])
    waitUntil { opened() != nil && opened() != start }
    let held = opened()
    app.typeKey(.downArrow, modifierFlags: [])
    waitUntil { opened() != nil && opened() != held }
    attachScreen("iPad search Down Arrow", of: screen, to: self)
    app.typeKey(.upArrow, modifierFlags: [])
    waitUntil { opened() == held }
    attachScreen("iPad search Up Arrow", of: screen, to: self)
    XCTAssertTrue(hasFocus(search))
    XCTAssertEqual(search.value as? String, "example")
    press("s", in: app)
    waitUntil { search.value as? String == "examples" }
  }

  // #3824: beside iPad's reader, a hardware keyboard's V opens the Command Palette at Move to…'s
  // folder choice for the open message, as on the Mac (#3446), and types in a focused field.
  func testIPadMoveKey() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone's reader covers the list")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    let screen = XCUIScreen.main
    let choice = app.staticTexts["Move 1 message"]
    // V with no message open opens nothing.
    press("v", in: app)
    XCTAssertFalse(choice.waitForExistence(timeout: 3))
    rowan.tap()
    XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 20))
    press("v", in: app)
    XCTAssertTrue(choice.waitForExistence(timeout: 10))
    func field(_ placeholder: String) -> XCUIElement {
      app.textFields.matching(NSPredicate(format: "placeholderValue == %@", placeholder)).firstMatch
    }
    let folders = field("Choose a folder")
    let commands = field("Type a command")
    XCTAssertTrue(folders.waitForExistence(timeout: 10))
    attachScreen("iPad Move to… (V)", of: screen, to: self)
    // Command-period leaves the choice for the commands, then closes the palette; each field
    // takes focus as it appears, so the next key waits for it.
    waitUntil { self.hasFocus(folders) }
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(choice.waitForNonExistence(timeout: 10))
    waitUntil { self.hasFocus(commands) }
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(commands.waitForNonExistence(timeout: 10))
    // The search field takes v as typing, and the palette stays closed.
    let search = app.searchFields["Search senders and subjects"]
    focus(search) { self.hasFocus(search) }
    press("v", in: app)
    waitUntil { search.value as? String == "v" }
    XCTAssertFalse(choice.exists)
    attachScreen("iPad search typing v", of: screen, to: self)
  }

  // #3765: on iPad a hardware keyboard's Command-1 shows All Inboxes, as its sidebar row does, also
  // with a text field focused, and Command-F focuses the search field, as Search Mail does.
  func testIPadSearchAndAllInboxesKeys() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Journeyed on iPad")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    let screen = XCUIScreen.main
    let allInboxes = app.buttons["All Inboxes"]
    let sent = app.buttons["Sent. In All Mailboxes"]
    XCTAssertTrue(allInboxes.waitForExistence(timeout: 10))
    sent.tap()
    waitUntil({ sent.isSelected && !allInboxes.isSelected }, timeout: 10)
    // Command-1 with no field focused.
    app.typeKey("1", modifierFlags: .command)
    waitUntil({ allInboxes.isSelected && !sent.isSelected }, timeout: 10)
    attachScreen("iPad All Inboxes (Command-1)", of: screen, to: self)
    // Command-F focuses the search field, and with it focused Command-1 still reaches the window.
    sent.tap()
    waitUntil({ sent.isSelected }, timeout: 10)
    app.typeKey("f", modifierFlags: .command)
    let search = app.searchFields["Search senders and subjects"]
    waitForFocus(search)
    attachScreen("iPad Search (Command-F)", of: screen, to: self)
    app.typeKey("1", modifierFlags: .command)
    waitUntil({ allInboxes.isSelected && !sent.isSelected }, timeout: 10)
  }

  // #3852: on iPad a hardware keyboard's Command-Z runs the Undo toast's Undo after Archive, while a
  // focused search field keeps the key.
  func testIPadUndoKey() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Journeyed on iPad")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    let screen = XCUIScreen.main
    // Opening the message reads it, which drops its row label's leading "Unread. ".
    let row = app.buttons.matching(
      NSPredicate(format: "label ENDSWITH %@", "Rowan Hale. Garden plans for spring")
    ).firstMatch
    row.tap()
    let archive = app.buttons["Archive"].firstMatch
    XCTAssertTrue(archive.waitForExistence(timeout: 10))
    archive.tap()
    let undo = app.buttons["Undo"].firstMatch
    XCTAssertTrue(undo.waitForExistence(timeout: 10))
    assertGmailActionsSettled(app)
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    // The focused search field keeps Command-Z: the message stays archived.
    let search = app.searchFields["Search senders and subjects"]
    focus(search) { self.hasFocus(search) }
    app.typeKey("z", modifierFlags: .command)
    let close = app.buttons["Close Search"]
    XCTAssertTrue(close.waitForExistence(timeout: 10))
    close.tap()
    XCTAssertTrue(undo.waitForExistence(timeout: 10))
    XCTAssertFalse(row.exists)
    // With no field focused, Command-Z brings the message back, as Undo does.
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    assertGmailActionsSettled(app)
    attachScreen("iPad Undo (Command-Z)", of: screen, to: self)
  }

  // #3765: on iPhone, where the reader covers the list, Command-1 leaves the reader for All Inboxes
  // and Command-F leaves it for search, as the Command Palette's Search Mail does.
  func testIPhoneSearchAndAllInboxesKeys() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Journeyed on iPhone")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let row = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Rowan Hale. Garden plans for spring")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    // The Inbox's Back to Mailboxes, which the reader covers.
    let back = app.buttons["Back to Mailboxes"]
    XCTAssertTrue(back.waitForExistence(timeout: 10))
    // The New Message sheet takes neither key.
    app.buttons["New Message"].tap()
    let subject = app.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    app.typeKey("f", modifierFlags: .command)
    app.typeKey("1", modifierFlags: .command)
    XCTAssertFalse(subject.waitForNonExistence(timeout: 2))
    app.buttons["Close"].tap()
    let discard = app.buttons["Delete Draft"]
    if discard.waitForExistence(timeout: 2) { discard.tap() }
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    row.tap()
    XCTAssertTrue(back.waitForNonExistence(timeout: 10))
    // The Command Palette over the reader takes neither key, and closing it keeps both.
    app.typeKey("k", modifierFlags: .command)
    let query = app.textFields["Type a command"]
    XCTAssertTrue(query.waitForExistence(timeout: 10))
    app.typeKey("1", modifierFlags: .command)
    XCTAssertFalse(back.waitForExistence(timeout: 2))
    XCTAssertTrue(query.exists)
    app.buttons["Cancel"].tap()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    XCTAssertFalse(back.exists)
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(back.waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars.staticTexts["Inbox"].firstMatch.exists)
    attachScreen("iPhone All Inboxes (Command-1)", of: app, to: self)
    row.tap()
    XCTAssertTrue(back.waitForNonExistence(timeout: 10))
    app.typeKey("f", modifierFlags: .command)
    waitForFocus(app.searchFields.firstMatch)
    attachScreen("iPhone Search (Command-F)", of: app, to: self)
  }

  // #3764: on iPad a hardware keyboard's R, Shift-R and F start a Reply, Reply All and Forward to
  // the open message, as the reader toolbar's buttons do, while the search field still takes them
  // as typing.
  func testIPadResponseKeys() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone's reader has one Reply")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    rowan.tap()
    let replyAll = app.buttons["Reply All"].firstMatch
    XCTAssertTrue(replyAll.waitForExistence(timeout: 20))
    let screen = XCUIScreen.main
    let composer = app.otherElements["composer-overlay"]
    let subject = app.textFields["Subject"]
    for (key, flags, expected, name) in [
      ("r", XCUIElement.KeyModifierFlags(), "Re: Garden plans for spring", "Reply (R)"),
      ("r", .shift, "Re: Garden plans for spring", "Reply All (Shift-R)"),
      ("f", [], "Fwd: Garden plans for spring", "Forward (F)"),
    ] {
      // The keys wait for the toolbar's buttons, as a tap does.
      waitUntil { replyAll.isEnabled && replyAll.isHittable }
      app.typeKey(key, modifierFlags: flags)
      XCTAssertTrue(composer.waitForExistence(timeout: 15), "\(name) opened no composer")
      waitUntil { subject.value as? String == expected }
      attachScreen("iPad \(name)", of: screen, to: self)
      app.buttons["Close"].tap()
      let delete = app.buttons["Delete Draft"]
      if delete.waitForExistence(timeout: 3) { delete.tap() }
      waitUntil { !composer.exists }
    }
    // The search field takes r, R and f as typing, and no composer opens.
    let search = app.searchFields["Search senders and subjects"]
    focus(search) { self.hasFocus(search) }
    press("r", in: app)
    app.typeKey("r", modifierFlags: .shift)
    press("f", in: app)
    waitUntil { search.value as? String == "rRf" }
    XCTAssertFalse(composer.exists)
    attachScreen("iPad search typing r, R and f", of: screen, to: self)
  }

  // #3822: beside iPad's reader, a hardware keyboard's E, Delete and Shift-L archive, delete and
  // pin the open message, as the toolbar's Archive, Delete and Pin do, and type in a focused field.
  // Delete is left to Jest: XCUITest's typeKey delivers no Delete on the iOS 27 Simulator, not
  // even into a focused field.
  func testIPadOrganizeKeys() throws {
    try XCTSkipIf(
      UIDevice.current.userInterfaceIdiom != .pad, "iPhone's toolbar has no Delete or Pin")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock {
      XCUIDevice.shared.orientation = .portrait
      if app.state != .notRunning { app.terminate() }
    }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rotate(app, to: .landscapeLeft)
    rowan.tap()
    let screen = XCUIScreen.main
    func toast(_ text: String) -> XCUIElement {
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    // Shift-L pins the open message's Thread, and unpins it when pressed again.
    XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 20))
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(app.buttons["Unpin"].waitForExistence(timeout: 10))
    attachScreen("iPad Pin (Shift-L)", of: screen, to: self)
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 10))
    app.typeKey("e", modifierFlags: [])
    XCTAssertTrue(toast("Archived: “Garden plans for spring”").waitForExistence(timeout: 15))
    attachScreen("iPad Archive (E)", of: screen, to: self)
    XCTAssertTrue(
      app.buttons["Rowan Hale. Garden plans for spring"].waitForNonExistence(timeout: 10))

    // The search field takes e and L as typing, and the open message stays.
    let welcome = app.buttons["test@example.invalid. Welcome to your synthetic Inbox"]
    XCTAssertTrue(welcome.waitForExistence(timeout: 10))
    welcome.tap()
    XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 20))
    let search = app.searchFields["Search senders and subjects"]
    focus(search) { self.hasFocus(search) }
    press("ee", in: app)
    app.typeKey("l", modifierFlags: .shift)
    waitUntil { search.value as? String == "eeL" }
    XCTAssertTrue(app.buttons["Pin"].exists)
    XCTAssertFalse(toast("Welcome to your synthetic Inbox”").exists)
    attachScreen("iPad search typing e and L", of: screen, to: self)
  }

  // #3827: on iPhone and iPad a hardware keyboard's Command-N starts a New Message, as its button
  // does, from the Inbox and with a reader open.
  func testNewMessageKey() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let row = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Rowan Hale. Garden plans for spring")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    let subject = app.textFields["Subject"]
    // The key waits for New Message, as a tap does.
    let newMessage = app.buttons["New Message"].firstMatch
    waitUntil { newMessage.isEnabled }
    func startWithKey(_ name: String) {
      app.typeKey("n", modifierFlags: .command)
      XCTAssertTrue(subject.waitForExistence(timeout: 15), "\(name): no composer")
      attachScreen("\(idiom) \(name) (Command-N)", of: app, to: self)
      app.buttons["Close"].tap()
      let delete = app.buttons["Delete Draft"]
      if delete.waitForExistence(timeout: 3) { delete.tap() }
      XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    }
    startWithKey("New Message")
    row.tap()
    XCTAssertTrue(app.buttons["Reply"].firstMatch.waitForExistence(timeout: 20))
    startWithKey("New Message from a reader")
  }

  // #2783: iPhone Settings and the composer in the iOS text styles #2088 lists. Captures Settings,
  // Account & Devices, Notifications (switch rows and a push-button row) and New Message in the
  // runner's appearance, for comparison with the Light and Dark frames.
  func testTextStyles() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "The text styles are iPhone's")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    openAccount(app)
    // A one-line Settings Row is 52pt.
    let notifications = app.buttons["Notifications"]
    XCTAssertTrue(notifications.waitForExistence(timeout: 15))
    XCTAssertEqual(settledFrame(of: notifications).height, 52, accuracy: 1)
    attachScreen("Settings", of: app, to: self)
    openSettings("Account & Devices", in: app)
    XCTAssertTrue(app.navigationBars["Account & Devices"].waitForExistence(timeout: 15))
    // The page's own content stops moving once the push has finished.
    let signOut = app.buttons["Sign Out of This Device"]
    XCTAssertTrue(signOut.waitForExistence(timeout: 15))
    _ = settledFrame(of: signOut)
    attachScreen("Account & Devices", of: app, to: self)
    // Notifications not yet asked for: Authorization's Allow… and the mailbox's switch. The 36pt
    // push button's frame includes its clear slop, the 44pt target.
    openSettings("Notifications", in: app)
    let allow = app.buttons["Allow…"]
    XCTAssertTrue(allow.waitForExistence(timeout: 15))
    XCTAssertEqual(settledFrame(of: allow).height, 44, accuracy: 1)
    XCTAssertTrue(app.switches.firstMatch.exists)
    attachScreen("Notifications", of: app, to: self)
    app.navigationBars.buttons["BackButton"].tap()
    app.buttons[settingsExit].tap()
    // New Message with a recipient and a subject, the keyboard up, as the frames draw it.
    let newMessage = app.buttons["New Message"].firstMatch
    XCTAssertTrue(newMessage.waitForExistence(timeout: 15))
    newMessage.tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    focus(to) { self.hasFocus(to) }
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    type("maya@example.invalid", into: to)
    let subject = app.textFields["Subject"]
    focus(subject) { self.hasFocus(subject) }
    type("Venue for the offsite", into: subject)
    // Compose Fields are 44pt rows: the field beneath its 1pt rule.
    XCTAssertEqual(settledFrame(of: subject).height, 43, accuracy: 1)
    attachScreen("New Message", of: app, to: self)
  }

  // #3493: a mailto: link, while the app runs and when it launches the app, opens a New Message
  // holding the link's recipients, subject and body; the link's from is ignored.
  func testMailLink() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let labelled = { (value: String) in
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", value))
        .firstMatch
    }
    let subject = app.textFields["Subject"]
    app.open(
      URL(
        string:
          "mailto:maya@example.invalid?cc=ana@example.invalid&subject=Garden%20plan&body=See%20you%20soon&from=boss@example.invalid"
      )!)
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertEqual(subject.value as? String, "Garden plan")
    XCTAssertTrue(labelled("maya@example.invalid").exists)
    XCTAssertTrue(labelled("ana@example.invalid").exists)
    XCTAssertFalse(labelled("boss@example.invalid").exists)
    attachScreen("Mail link New Message", of: app, to: self)
    // Close keeps the link's Draft, so the next launch offers no recovery.
    app.buttons["Close"].tap()
    let save = app.buttons["Save Draft"]
    if save.waitForExistence(timeout: 5) { save.tap() }
    XCTAssertTrue(subject.waitForNonExistence(timeout: 15))
    app.terminate()
    app.open(URL(string: "mailto:sam@example.invalid?subject=River%20plan")!)
    XCTAssertTrue(subject.waitForExistence(timeout: 60))
    XCTAssertEqual(subject.value as? String, "River plan")
    XCTAssertTrue(labelled("sam@example.invalid").exists)
    attachScreen("Mail link New Message after a cold launch", of: app, to: self)
  }

  // #2611: Edit hides a Favorites row and reorders two, hides and shows the Gmail mailbox, drags its
  // Trash folder above its Inbox and hides its Spam folder; Mailboxes keeps them after a relaunch.
  // Hiding the selected folder selects All Inboxes.
  func testEditFavorites() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let ipad = UIDevice.current.userInterfaceIdiom == .pad
    // The Favorites rows from top to bottom.
    func favorites() -> [String] {
      let names = ["All Inboxes", "Sent", "Archive", "All Mail", "Spam", "Trash"]
      return app.buttons.allElementsBoundByIndex
        .map { ($0.label.replacingOccurrences(of: ". In All Mailboxes", with: ""), $0.frame.minY) }
        .filter { names.contains($0.0) }
        .sorted { $0.1 < $1.1 }
        .map(\.0)
    }
    // Mailboxes' Edit, beside Account on iPhone and the sidebar toggle on iPad: the leftmost one.
    func edit() -> XCUIElement? {
      app.buttons.matching(identifier: "Edit").allElementsBoundByIndex
        .filter { $0.isHittable }
        .min { $0.frame.minX < $1.frame.minX }
    }
    revealSwitcher(app, app.buttons["All Inboxes"])
    waitUntil { edit() != nil }
    edit()?.tap()
    let done = app.buttons["Done"].firstMatch
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    let spam = app.buttons["Spam"]
    XCTAssertEqual(spam.value as? String, "Shown")
    attachScreen("Edit Favorites", of: app, to: self)
    spam.tap()
    waitUntil { spam.value as? String == "Hidden" }
    // Trash's handle, at the row's trailing end, drags it two rows up, above Spam and All Mail.
    let trash = app.buttons["Trash"]
    let allMail = app.buttons["All Mail"]
    let handle = trash.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
      .withOffset(CGVector(dx: ipad ? -18 : -31, dy: 0))
    handle.press(
      forDuration: 0.5, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: -2 * trash.frame.height)))
    waitUntil { trash.frame.minY < allMail.frame.minY }
    attachScreen("Spam hidden, Trash above All Mail", of: app, to: self)
    // The Gmail mailbox's header and its own folders beneath it.
    func folder(_ name: String) -> XCUIElement {
      app.buttons.matching(
        NSPredicate(
          format: "label BEGINSWITH %@ AND NOT label CONTAINS %@", "\(name). In ", "All Mailboxes")
      ).firstMatch
    }
    let header = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Gmail · "))
      .firstMatch
    let folderSpam = folder("Spam")
    let folderInbox = folder("Inbox")
    let folderTrash = folder("Trash")
    // Hidden, the mailbox lists no folders; shown again, it lists them as before.
    XCTAssertEqual(header.value as? String, "Shown")
    header.tap()
    waitUntil { header.value as? String == "Hidden" }
    XCTAssertTrue(folderInbox.waitForNonExistence(timeout: 10))
    attachScreen("Edit Mailboxes, Gmail hidden", of: app, to: self)
    header.tap()
    waitUntil { header.value as? String == "Shown" }
    XCTAssertTrue(folderInbox.waitForExistence(timeout: 10))
    XCTAssertEqual(folderSpam.value as? String, "Shown")
    folderSpam.tap()
    waitUntil { folderSpam.value as? String == "Hidden" }
    // Mailboxes scrolls the folders up from under the Compose button.
    let favoritesTitle = try XCTUnwrap(
      app.staticTexts.matching(identifier: "Favorites").allElementsBoundByIndex
        .first { $0.isHittable }
    ).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    favoritesTitle.press(
      forDuration: 0.05, thenDragTo: favoritesTitle.withOffset(CGVector(dx: 0, dy: -250)))
    let compose = app.buttons["New Message"].firstMatch
    waitUntil { !compose.exists || folderTrash.frame.maxY < compose.frame.minY }
    // Trash's handle drags it above the Inbox, which cannot be hidden but moves.
    let trashHandle = folderTrash.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
      .withOffset(CGVector(dx: ipad ? -18 : -31, dy: 0))
    trashHandle.press(
      forDuration: 0.5,
      thenDragTo: trashHandle.withOffset(
        CGVector(dx: 0, dy: folderInbox.frame.minY - folderTrash.frame.midY - 4)))
    waitUntil { folderTrash.frame.minY < folderInbox.frame.minY }
    attachScreen("Edit Mailboxes, Spam folder hidden, Trash above Inbox", of: app, to: self)
    done.tap()
    XCTAssertTrue(app.buttons["Spam"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(folderSpam.waitForNonExistence(timeout: 10))
    let edited = ["All Inboxes", "Sent", "Archive", "Trash", "All Mail"]
    waitUntil { favorites() == edited }
    attachScreen("Edited Favorites", of: app, to: self)

    app.terminate()
    app.launch()
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    revealSwitcher(app, app.buttons["All Inboxes"])
    waitUntil { favorites() == edited }
    XCTAssertFalse(folderSpam.exists)
    XCTAssertLessThan(folderTrash.frame.minY, folderInbox.frame.minY)
    attachScreen("Edited Favorites after a relaunch", of: app, to: self)
    // Hiding the selected Trash folder selects All Inboxes.
    folderTrash.tap()
    revealSwitcher(app, app.buttons["All Inboxes"])
    waitUntil { folderTrash.isSelected }
    waitUntil { edit() != nil }
    edit()?.tap()
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    folderTrash.tap()
    waitUntil { folderTrash.value as? String == "Hidden" }
    done.tap()
    XCTAssertTrue(folderTrash.waitForNonExistence(timeout: 10))
    waitUntil { app.buttons["All Inboxes"].isSelected }
    // The iPad frames draw Edit mode in Landscape, whose sidebar is wider than Portrait's.
    if ipad {
      rotate(app, to: .landscapeLeft)
      waitUntil { edit() != nil }
      edit()?.tap()
      XCTAssertTrue(done.waitForExistence(timeout: 10))
      attachScreen("Edit Favorites in Landscape", of: app, to: self)
      done.tap()
      rotate(app, to: .portrait)
    }
  }

  // #3957, #3975: the Inbox lists no Drafts. Drafts with their count, the last row of iPhone's
  // Mailboxes and the iPad sidebar's row above Settings, opens the Drafts screen, which lists them
  // and opens one in the composer. A relaunch keeps the Drafts screen. Captures Mailboxes, or the
  // iPad sidebar, and the Drafts screen for the design judge.
  func testDraftsScreen() throws {
    continueAfterFailure = false
    let ipad = UIDevice.current.userInterfaceIdiom == .pad
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let subject = app.textFields["Subject"]
    for (recipient, title) in [
      ("ana@example.invalid", "Lisbon weekend final plan"),
      ("tomas@example.invalid", "Signing the lease on Thursday"),
    ] {
      app.buttons["New Message"].tap()
      let to = app.textFields["To"]
      XCTAssertTrue(to.waitForExistence(timeout: 15))
      to.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
      type(recipient, into: to)
      subject.tap()
      type(title, into: subject)
      app.buttons["Close"].tap()
      let save = app.buttons["Save Draft"]
      XCTAssertTrue(save.waitForExistence(timeout: 10))
      save.tap()
      XCTAssertTrue(subject.waitForNonExistence(timeout: 15))
    }
    let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
    XCTAssertEqual(rows.count, 0, "The Inbox listed a Draft")
    let row = app.buttons.matching(
      NSPredicate(format: "label == %@ AND value == %@", "Drafts", "2 Drafts")
    ).firstMatch
    // The iPad frames draw the sidebar in Landscape; the app's own screenshot draws it turned.
    let screen: any XCUIScreenshotProviding = ipad ? XCUIScreen.main : app
    if ipad {
      rotate(app, to: .landscapeLeft)
      XCTAssertTrue(row.waitForExistence(timeout: 10))
      attachScreen("Drafts in the sidebar", of: screen, to: self)
      chooseInSidebar(row, app)
    } else {
      app.buttons["Back to Mailboxes"].tap()
      XCTAssertTrue(row.waitForExistence(timeout: 10))
      for _ in 0..<4 where !row.isHittable { app.swipeUp() }
      attachScreen("Drafts in Mailboxes", of: app, to: self)
      row.tap()
      XCTAssertTrue(
        app.navigationBars.staticTexts["Drafts"].firstMatch.waitForExistence(timeout: 10))
    }
    waitUntil { rows.count == 2 }
    attachScreen("Drafts screen", of: screen, to: self)
    rows.matching(NSPredicate(format: "label CONTAINS %@", "Signing the lease")).firstMatch.tap()
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    XCTAssertEqual(subject.value as? String, "Signing the lease on Thursday")
    app.buttons["Close"].tap()
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    app.terminate()
    app.launch()
    if ipad {
      XCTAssertTrue(row.waitForExistence(timeout: 45))
      waitUntil { row.isSelected }
      rotate(app, to: .portrait)
    } else {
      XCTAssertTrue(
        app.navigationBars.staticTexts["Drafts"].firstMatch.waitForExistence(timeout: 45))
    }
    waitUntil { rows.count == 2 }
  }

  // #3907: Mailboxes lists the synthetic Profile's Saved Searches after the Mailbox Connections.
  // Choosing Contracts 2026 searches its view, headed with its name and result count, and shows its
  // row selected on iPad. Its context menu offers Rename… and Delete Search, which rename it, the
  // heading following, and remove it.
  func testSavedSearches() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let welcome = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Welcome to your synthetic Inbox")
    ).firstMatch
    XCTAssertTrue(welcome.waitForExistence(timeout: 30))
    let ipad = UIDevice.current.userInterfaceIdiom == .pad
    // The app's own screenshot draws landscape iPad turned and cropped.
    let screen: any XCUIScreenshotProviding = ipad ? XCUIScreen.main : app
    // The iPad frames draw the sidebar in Landscape.
    if ipad { rotate(app, to: .landscapeLeft) }
    revealSwitcher(app, app.buttons["All Inboxes"])
    let contracts = app.buttons["Contracts 2026"]
    XCTAssertTrue(contracts.waitForExistence(timeout: 20))
    // The section follows the Mailbox Connections, below the first screen.
    let top = app.buttons["All Inboxes"].coordinate(
      withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    for _ in 0..<3 where !contracts.isHittable {
      top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: -300)))
    }
    XCTAssertTrue(app.buttons["Flights"].isHittable)
    XCTAssertTrue(app.buttons["From Mum"].isHittable)
    attachScreen("Saved Searches in Mailboxes", of: screen, to: self)

    contracts.tap()
    func heading(_ name: String) -> XCUIElement {
      app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH %@", "\(name) · Saved search · ")
      ).firstMatch
    }
    func field(showing value: String) -> XCUIElement {
      app.searchFields.matching(NSPredicate(format: "value == %@", value)).firstMatch
    }
    // The Saved Search's query leaves out mail it does not match.
    let garden = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    waitUntil({ garden.exists && !welcome.exists }, timeout: 20)
    if ipad {
      // Beside the sidebar, whose row stays selected, the results show without a heading or field.
      waitUntil { contracts.isSelected }
      XCTAssertFalse(heading("Contracts 2026").exists)
      let search = app.searchFields["Search senders and subjects"]
      XCTAssertFalse(search.exists && search.isHittable)
    } else {
      XCTAssertTrue(heading("Contracts 2026").waitForExistence(timeout: 20))
      XCTAssertFalse(heading("Contracts 2026").label.hasSuffix("No results"))
      // The field shows the Saved Search's name, with the keyboard down.
      XCTAssertTrue(field(showing: "Contracts 2026").waitForExistence(timeout: 10))
    }
    XCTAssertEqual(app.keyboards.count, 0)
    attachScreen("Saved Search results", of: screen, to: self)

    if ipad {
      // The sidebar row's menu opens over the quiet results, as the frame shows it.
      contracts.press(forDuration: 1.2)
      XCTAssertTrue(app.buttons["Rename…"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["Delete Search"].exists)
      attachScreen("Saved Search context menu", of: screen, to: self)
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).tap()
      XCTAssertTrue(app.buttons["Rename…"].waitForNonExistence(timeout: 10))
      // The Command Palette's Search Mail focuses the field of an open Saved Search, with its
      // query, and keeps the Saved Search. The iPad simulator can drop Command-F here;
      // testIPadSearchAndAllInboxesKeys covers Command-F from an ordinary mailbox.
      openPalette(app, header: app.buttons["Open Command Palette"])
      let command = app.textFields["Type a command"]
      waitForFocus(command)
      submit("Search Mail", into: command, in: app)
      waitForFocus(field(showing: "garden"))
      XCTAssertTrue(heading("Contracts 2026").waitForExistence(timeout: 10))
      XCTAssertTrue(contracts.isSelected)
      // The software keyboard covers the sidebar's lower rows.
      app.keyboards.buttons["Hide keyboard"].tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
    } else {
      // Editing starts from the query; focusing alone keeps the Saved Search.
      field(showing: "Contracts 2026").tap()
      XCTAssertTrue(field(showing: "garden").waitForExistence(timeout: 10))
      XCTAssertTrue(heading("Contracts 2026").exists)
      // iPhone's open search hides Back; closing it makes the search ordinary.
      closeSearch(app).tap()
      XCTAssertTrue(heading("Contracts 2026").waitForNonExistence(timeout: 10))
    }
    revealSwitcher(app, contracts)
    contracts.press(forDuration: 1.2)
    let rename = app.buttons["Rename…"]
    XCTAssertTrue(rename.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Delete Search"].exists)
    if !ipad { attachScreen("Saved Search context menu", of: screen, to: self) }
    rename.tap()
    let prompt = app.alerts["Rename Search"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 10))
    // The prompt's field starts with the name, the cursor after it.
    prompt.textFields.firstMatch.typeText(
      String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Contracts 2026".count) + "Leases")
    prompt.buttons["Rename"].tap()
    let leases = app.buttons["Leases"]
    XCTAssertTrue(leases.waitForExistence(timeout: 10))
    XCTAssertFalse(contracts.exists)
    if ipad { XCTAssertTrue(heading("Leases").waitForExistence(timeout: 10)) }

    leases.press(forDuration: 1.2)
    let delete = app.buttons["Delete Search"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.tap()
    XCTAssertTrue(leases.waitForNonExistence(timeout: 10))
    // Deleting the open Saved Search leaves an ordinary search.
    if ipad { XCTAssertTrue(heading("Leases").waitForNonExistence(timeout: 10)) }
    XCTAssertTrue(app.buttons["Flights"].exists)
    if ipad { rotate(app, to: .portrait) }
  }

  // #2944: the Draft editor page journals a New Message's unsaved edits, so Restore reopens them in
  // the page after the app was terminated; Discard removes them, so the next launch offers nothing.
  func testDraftEditorRecovery() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    app.buttons["New Message"].tap()
    let body = app.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    // The empty editor fills the page; focus its first paragraph, again if a loaded host's first
    // tap lands before the page's editor takes focus.
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    for _ in 0..<3 where !app.keyboards.firstMatch.exists {
      firstParagraph.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
    }
    body.typeText("Typed before the end")
    let typed = webText("Typed before the end", in: app)
    XCTAssertTrue(typed.waitForExistence(timeout: 20))
    let subject = app.textFields["Subject"]
    subject.tap()
    type("Kept by the page", into: subject)
    // The editor journals 2 s after the last edit; nothing on screen shows the write.
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Recovery journal")], timeout: 5)

    // Terminating runs no Close or save; Restore reopens the page on the recovered edits.
    let offer = app.alerts["Recover unsaved message?"]
    app.terminate()
    app.launch()
    XCTAssertTrue(offer.waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    attachScreen("Recover unsaved message", of: app, to: self)
    offer.buttons["Restore"].tap()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.webViews.textViews["Message body"].waitForExistence(timeout: 30))
    XCTAssertTrue(typed.waitForExistence(timeout: 20))
    XCTAssertEqual(subject.value as? String, "Kept by the page")
    attachScreen("Restored Draft editor page", of: app, to: self)

    // The restored page leaves the record until a Save Draft, Send or Discard; Discard removes it.
    app.terminate()
    app.launch()
    XCTAssertTrue(offer.waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    offer.buttons["Discard"].tap()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertFalse(app.webViews.textViews["Message body"].exists)
    // The alert closes before storage removes the record.
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Record removal")], timeout: 3)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["New Message"].waitForExistence(timeout: 45))
    XCTAssertFalse(offer.waitForExistence(timeout: 10))
  }

  // #2610: on iPhone the composer is the system sheet over the Inbox, which stays out of reach.
  // Its downward swipe is Close: an untouched Draft closes, and changed content asks first while
  // the sheet stays. Save Draft then closes it, and Send sends from it.
  func testComposerSheet() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "The sheet is iPhone's")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let row = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    let composer = app.otherElements["composer-overlay"]
    let subject = app.textFields["Subject"]
    // From the header's title, which shows the Subject once one is typed.
    let swipeDown = {
      let start = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        .withOffset(CGVector(dx: 0, dy: 30))
      start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 500)))
    }
    app.buttons["New Message"].tap()
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    XCTAssertGreaterThan(composer.frame.minY, 0)
    XCTAssertFalse(row.isHittable)
    attachScreen("Composer sheet", of: app, to: self)
    // The sheet turns with the device.
    XCUIDevice.shared.orientation = .landscapeLeft
    waitUntil { composer.frame.width > composer.frame.height }
    XCUIDevice.shared.orientation = .portrait
    waitUntil { composer.frame.width < composer.frame.height }
    swipeDown()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    XCTAssertTrue(row.isHittable)
    app.buttons["New Message"].tap()
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    focus(subject) { self.hasFocus(subject) }
    // Taps the keyboard's keys, as a person types: `typeText` lowers and raises the keyboard around
    // each character, which the recording showed.
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    for letter in "venue for the offsite" {
      let key = letter == " " ? "space" : String(letter)
      keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", key)).firstMatch.tap()
    }
    waitUntil { subject.value as? String == "Venue for the offsite" }
    // #2898: a swipe released early keeps the sheet and its Draft, and asks nothing.
    let rest = settledFrame(of: composer)
    swipeReleasedEarly(
      from: composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        .withOffset(CGVector(dx: 0, dy: 30)))
    XCTAssertEqual(settledFrame(of: composer), rest)
    XCTAssertFalse(app.buttons["Save Draft"].exists)
    XCTAssertEqual(subject.value as? String, "Venue for the offsite")
    attachScreen("Composer sheet after a swipe released early", of: app, to: self)
    // Read before the question opens: it is modal to accessibility, which hides the composer.
    let closeFrame = app.buttons["Close"].frame
    swipeDown()
    let save = app.buttons["Save Draft"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    // The question opens over Close, as a system menu opens over its button.
    XCTAssertTrue(app.buttons["Delete Draft"].frame.intersects(closeFrame))
    XCTAssertFalse(app.textFields["Type a command"].exists)
    attachScreen("Composer sheet asks before closing", of: app, to: self)
    // #3270: a swipe released early from an answer presses nothing and keeps the question.
    let answer = settledFrame(of: save)
    swipeReleasedEarly(
      from: save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertEqual(settledFrame(of: save), answer)
    XCTAssertTrue(app.buttons["Delete Draft"].isHittable)
    // Keep Editing, outside the question, keeps the sheet and its text.
    app.buttons["Keep Editing"].tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    XCTAssertTrue(composer.exists)
    XCTAssertEqual(subject.value as? String, "Venue for the offsite")
    swipeDown()
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    // #2119: the body fills the sheet, and Subject, To and Cc follow it below the fold.
    let to = app.textFields["To"]
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    // The editor ends above the keyboard's typing predictions, which `keyboard` leaves out.
    let editor = app.scrollViews.containing(NSPredicate(format: "label == %@", "Subject"))
      .firstMatch
    let writeBody = {
      app.buttons["New Message"].tap()
      XCTAssertTrue(to.waitForExistence(timeout: 15))
      self.focus(body) { keyboard.exists }
      for letter in "seats" {
        keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch
          .tap()
      }
      self.waitUntil { (body.value as? String)?.lowercased().hasPrefix("seats") == true }
      XCTAssertGreaterThanOrEqual(subject.frame.minY, editor.frame.maxY)
    }
    writeBody()
    attachScreen("Composer body fills the sheet", of: app, to: self)
    // Send without a recipient scrolls to To and focuses it, with its reason, above the keyboard.
    app.buttons["Send"].tap()
    waitForFocus(to)
    XCTAssertGreaterThanOrEqual(to.frame.minY, editor.frame.minY)
    XCTAssertLessThanOrEqual(to.frame.maxY, editor.frame.maxY)
    let reason = app.staticTexts["Add a recipient to send."].firstMatch
    XCTAssertTrue(reason.exists)
    XCTAssertLessThanOrEqual(reason.frame.maxY, editor.frame.maxY)
    attachScreen("Composer Send asks for a recipient", of: app, to: self)
    swipeDown()
    let delete = app.buttons["Delete Draft"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    // Scrolling past the body reaches the fields, which the message is then addressed in.
    writeBody()
    body.swipeUp()
    waitUntil { subject.frame.maxY <= editor.frame.maxY }
    focus(to) { self.hasFocus(to) }
    type("maya@example.invalid", into: to)
    focus(subject) { self.hasFocus(subject) }
    type("Seats for the offsite", into: subject)
    // The fields stay clear of the keyboard inside the sheet.
    XCTAssertLessThanOrEqual(subject.frame.maxY, keyboard.frame.minY)
    attachScreen("Composer sheet with keyboard", of: app, to: self)
    // #3269: the system text action keeps the keyboard up.
    app.buttons["Show Cc and Bcc"].tap()
    XCTAssertTrue(app.textFields["Cc"].waitForExistence(timeout: 10))
    XCTAssertTrue(keyboard.exists)
    app.buttons["Send"].tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 15))
    // Send admitted the message: the Outbox offers its Undo inside the Undo Send Window.
    openOutbox(app)
    XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 15))
  }

  // #2961: the Draft editor page's composer is the same system sheet, and its downward swipe is
  // Close too: an untouched Draft closes, and typed text asks first while the sheet stays.
  func testDraftEditorSheet() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    // A compact iPad window presents the composer as the same sheet (#3797). The app's own
    // screenshot crops the screen from its origin, so iPad captures the screen around the window.
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let capture: any XCUIScreenshotProviding = pad ? XCUIScreen.main : app
    if pad {
      // iPadOS opens the app in a resizable window: dragging its bottom-right grabber narrows it.
      let window = app.windows.firstMatch
      let grabber = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        .withOffset(CGVector(dx: -16, dy: -18))
      let narrower = CGVector(dx: 420 - window.frame.width, dy: 0)
      grabber.press(forDuration: 0.3, thenDragTo: grabber.withOffset(narrower))
      waitUntil { window.frame.width < 600 }
      attachScreen("Draft editor sheet compact window", of: capture, to: self)
    }
    let row = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    let composer = app.otherElements["composer-overlay"]
    let body = app.webViews.textViews["Message body"]
    let swipeDown = {
      let start = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        .withOffset(CGVector(dx: 0, dy: 30))
      start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 500)))
    }
    app.buttons["New Message"].tap()
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    // The sheet covers the Inbox, so no Back or edge swipe reaches it.
    XCTAssertFalse(row.isHittable)
    swipeDown()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    XCTAssertTrue(row.isHittable)
    app.buttons["New Message"].tap()
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    // The empty editor fills the page; focus its first paragraph, again if a loaded host's first
    // tap lands before the page's editor takes focus.
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    for _ in 0..<3 where !app.keyboards.firstMatch.exists {
      firstParagraph.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
    }
    body.typeText("Kept by the sheet\n\nShown under the question")
    let typed = webText("Kept by the sheet", in: app)
    let shown = webText("Shown under the question", in: app)
    XCTAssertTrue(typed.waitForExistence(timeout: 20))
    XCTAssertTrue(shown.waitForExistence(timeout: 20))
    // The swipe asks in a system alert while the sheet stays.
    swipeDown()
    let question = app.alerts["Do you want to save this message as a draft?"]
    XCTAssertTrue(question.waitForExistence(timeout: 10))
    XCTAssertTrue(question.buttons["Delete Draft"].exists)
    XCTAssertTrue(composer.exists)
    attachScreen("Draft editor sheet asks before closing", of: capture, to: self)
    // Cancel keeps the sheet and the page's text.
    question.buttons["Cancel"].tap()
    XCTAssertTrue(question.waitForNonExistence(timeout: 10))
    XCTAssertTrue(typed.exists && shown.exists)
    swipeDown()
    XCTAssertTrue(question.waitForExistence(timeout: 10))
    question.buttons["Save Draft"].tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 15))
    showDrafts(app)
    let draft = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.tap()
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    XCTAssertTrue(typed.waitForExistence(timeout: 20))
    XCTAssertTrue(shown.exists)
    waitUntil({ self.pageReady(app) }, timeout: 30)
    attachScreen("Draft editor sheet reopened", of: capture, to: self)
    // #3954: on iPhone, Send without a recipient focuses To and keeps it, with its reason, in
    // view above the keyboard; iPad keeps it unavailable.
    let send = app.buttons["Send"]
    if pad {
      XCTAssertFalse(send.isEnabled)
    } else {
      let to = app.textFields["To"]
      send.tap()
      waitForFocus(to)
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
      let reason = app.staticTexts["Add a recipient to send."].firstMatch
      XCTAssertTrue(reason.exists)
      XCTAssertGreaterThanOrEqual(to.frame.minY, 0)
      XCTAssertLessThanOrEqual(max(to.frame.maxY, reason.frame.maxY), keyboard.frame.minY)
      attachScreen("Draft editor Send asks for a recipient", of: capture, to: self)
    }
    // The reopened Draft is unchanged, so the swipe closes it without asking.
    swipeDown()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    XCTAssertFalse(question.exists)
    XCTAssertTrue(draft.exists)
  }

  // #3758: a hardware keyboard's Command-Return in a composer field presses Send. Without a
  // recipient it sends nothing and types no line break; iPhone's Send then focuses To, as a tap
  // does. Once the Draft has a recipient it sends from the focused body.
  func testComposerCommandReturn() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    app.buttons["New Message"].tap()
    let composer = app.otherElements["composer-overlay"]
    let to = app.textFields["To"]
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    focus(body) { self.hasFocus(body) }
    press("seats", in: app)
    waitUntil { (body.value as? String)?.lowercased().hasPrefix("seats") == true }
    let typed = body.value as? String
    app.typeKey("\n", modifierFlags: .command)
    if UIDevice.current.userInterfaceIdiom == .phone {
      waitForFocus(to)
      XCTAssertTrue(app.staticTexts["Add a recipient to send."].firstMatch.exists)
    } else {
      sleep(2)
    }
    XCTAssertTrue(composer.exists, "Command-Return sent a Draft without a recipient")
    XCTAssertEqual(body.value as? String, typed, "Command-Return typed into the body")
    attachScreen("Command-Return without a recipient", of: app, to: self)
    focus(to) { self.hasFocus(to) }
    type("maya@example.invalid", into: to)
    focus(body) { self.hasFocus(body) }
    app.typeKey("\n", modifierFlags: .command)
    XCTAssertTrue(composer.waitForNonExistence(timeout: 15), "Command-Return did not send")
    openOutbox(app)
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label ENDSWITH %@", ". Sending soon")
      ).firstMatch.waitForExistence(timeout: 10))
    attachScreen("Outbox after Command-Return", of: app, to: self)
  }

  // #2891: in a regular-width iPad window New Message's card rises above the software keyboard, with
  // the field being typed in view. Expand takes the same Draft over the whole window, and Collapse
  // returns the card.
  func testComposerCard() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "The card is iPad's")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    let window = app.windows.firstMatch.frame
    app.buttons["New Message"].tap()
    let composer = app.otherElements["composer-overlay"]
    let subject = app.textFields["Subject"]
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    XCTAssertLessThan(composer.frame.width, window.width)
    let keyboard = app.keyboards.firstMatch
    let typeKeys = { (letters: String) in
      for letter in letters {
        keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch
          .tap()
      }
    }
    focus(subject) { self.hasFocus(subject) }
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    typeKeys("venue")
    waitUntil { (subject.value as? String)?.lowercased() == "venue" }
    waitUntil { composer.frame.maxY <= self.keyboardTop(app) }
    XCTAssertTrue(subject.isHittable)
    XCTAssertLessThanOrEqual(subject.frame.maxY, keyboardTop(app))
    attachScreen("Composer card above the keyboard", of: app, to: self)
    focus(body) { self.hasFocus(body) }
    typeKeys("seats")
    waitUntil { (body.value as? String)?.lowercased().hasPrefix("seats") == true }
    XCTAssertLessThanOrEqual(composer.frame.maxY, keyboardTop(app))
    XCTAssertTrue(body.isHittable)
    XCTAssertGreaterThanOrEqual(body.frame.minY, composer.frame.minY)
    attachScreen("Composer card body above the keyboard", of: app, to: self)
    let typed = (subject.value as? String, body.value as? String)
    let keeps = {
      XCTAssertEqual(subject.value as? String, typed.0)
      XCTAssertEqual(body.value as? String, typed.1)
    }
    app.buttons["Expand"].tap()
    let collapse = app.buttons["Collapse"]
    XCTAssertTrue(collapse.waitForExistence(timeout: 10))
    waitUntil { composer.frame == window }
    keeps()
    attachScreen("Expanded composer keeps the Draft", of: app, to: self)
    collapse.tap()
    XCTAssertTrue(app.buttons["Expand"].waitForExistence(timeout: 10))
    waitUntil { composer.frame.width < window.width }
    keeps()
    attachScreen("Collapsed card keeps the Draft", of: app, to: self)
    app.buttons["Close"].tap()
    let delete = app.buttons["Delete Draft"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
  }

  // #3748: an opened Draft takes keyboard focus in its body, which comes first on iPhone and iPad,
  // so New Message, a reply and a reopened saved reply are typed at once, with no tap.
  func testComposerOpeningFocus() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    let row = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    if !phone {
      // The iPad Compose Editing frames are Landscape.
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
    }
    // The app's own screenshot draws a Landscape iPad sideways.
    let screen: any XCUIScreenshotProviding = phone ? app : XCUIScreen.main
    let composer = app.otherElements["composer-overlay"]
    // iPhone's sheet does not list the body under the overlay.
    let body = app.textViews
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Message body")).firstMatch
    let keyboard = app.keyboards.firstMatch
    app.buttons["New Message"].tap()
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    waitForFocus(body)
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    attachScreen("New Message with its body focused", of: screen, to: self)
    // The empty Draft closes without asking.
    app.buttons["Close"].tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    row.tap()
    // iPhone drops a Reply tap that lands while the reader is still being pushed.
    XCTAssertTrue(webText("seed order", in: app).waitForExistence(timeout: 15))
    app.buttons["Reply"].tap()
    if phone {
      let sheet = app.scrollViews.containing(.button, identifier: "Reply All").firstMatch
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      sheet.buttons["Reply"].tap()
    }
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    waitForFocus(body)
    attachScreen("Reply with its body focused", of: screen, to: self)
    // Hardware keys type into the reply; a key the field drops while it re-renders is pressed once
    // more (#1510). Digits, since the body capitalizes its first letter.
    for typed in ["1", "12"] {
      let shown = NSPredicate(format: "value == %@", typed)
      for _ in 0..<2 where body.value as? String != typed {
        press(String(typed.last!), in: app)
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: shown, object: body)], timeout: 5)
      }
      XCTAssertEqual(body.value as? String, typed)
    }
    app.buttons["Close"].tap()
    let save = app.buttons["Save Draft"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 15))
    // The saved Draft is listed on the Drafts screen.
    showDrafts(app)
    let draft = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.tap()
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertEqual(body.value as? String, "12")
    waitForFocus(body)
    app.buttons["Close"].tap()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    if !phone { XCUIDevice.shared.orientation = .portrait }
  }

  // #2885: the expanded iPad composer keeps its body and fields laid out while the software
  // keyboard comes and goes: its Hide Keyboard key hides it and a tap in the body or the Link
  // Editor's Link field raises it, pinches land on it, and the Link Editor's popover takes focus and
  // gives it back to the body. Before the keyboard-controller patch, the composer's padding could
  // grow without bound and take the body out of the layout.
  func testExpandedComposerKeyboard() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Expand is iPad's")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    app.buttons["New Message"].tap()
    let subject = app.textFields["Subject"]
    let to = app.textFields["To"]
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    app.buttons["Expand"].tap()
    XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 10))
    let keyboard = app.keyboards.firstMatch
    // The fields and the body stay on screen above whatever keyboard shows, once it settles.
    let laidOut = { (step: String) in
      sleep(2)
      let window = app.windows.firstMatch.frame
      for field in [to, subject, body] {
        XCTAssertTrue(field.exists, "\(step): \(field) left the composer")
        XCTAssertTrue(window.contains(field.frame), "\(step): \(field) at \(field.frame)")
        XCTAssertGreaterThanOrEqual(field.frame.height, 20, "\(step): \(field) at \(field.frame)")
      }
      if keyboard.exists && keyboard.frame.width == window.width {
        XCTAssertLessThanOrEqual(body.frame.minY, self.keyboardTop(app), step)
      }
    }
    focus(body) { keyboard.exists }
    laidOut("Body with the software keyboard")
    // XCUITest finds no key in the iPad keyboard, so its Hide Keyboard key, at the bottom right, is
    // tapped where it lies; the keyboard leaves, and a tap in `field` raises it again.
    let toggleKeyboard = { (field: XCUIElement, step: String) in
      keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.89)).tap()
      XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10), "\(step): the keyboard stayed")
      laidOut("\(step): the keyboard hidden")
      field.tap()
      XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "\(step): no keyboard came back")
      laidOut("\(step): the keyboard raised")
    }
    // Before the keyboard-controller patch the collapse came in some runs only, never in the first
    // round; five rounds give it room.
    for round in 1...5 {
      toggleKeyboard(body, "Round \(round), body")
      keyboard.pinch(withScale: 0.5, velocity: -1)
      laidOut("Round \(round): a pinch on the keyboard")
      press("w", in: app)
      app.typeKey(.leftArrow, modifierFlags: [.shift, .option])
      let addLink = formatControl("Add Link", in: app)
      XCTAssertTrue(addLink.waitForExistence(timeout: 20))
      addLink.tap()
      let destination = app.textFields["Link"]
      waitForFocus(destination)
      press("example", in: app)
      toggleKeyboard(destination, "Round \(round), Link Editor")
      XCTAssertTrue(destination.exists, "Round \(round): the Link Editor closed")
      keyboard.pinch(withScale: 2, velocity: 1)
      laidOut("Round \(round): a pinch on the keyboard in the Link Editor")
      dismissLinkEditor(app, field: destination, pad: true)
      laidOut("Round \(round): the Link Editor closed")
    }
    attachScreen("Expanded composer after keyboard transitions", of: app, to: self)
  }

  // #2465: in a list, Tab and Shift-Tab nest its items up to three levels, and Outdent and Indent,
  // iPhone's in the Format panel and iPad's on the format bar, do the same; each is one Undo step.
  func testListIndent() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    app.buttons["New Message"].tap()
    let subject = app.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    focus(subject) { self.hasFocus(subject) }
    // XCUITest cannot type into the multiline body; hardware key presses reach it. A key the field
    // drops while it re-renders is pressed once more (#1510).
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    focus(body) { !self.hasFocus(subject) }
    for key in "- Pilot\n\tStart\n\tSeats" {
      let before = body.value as? String
      let changed = NSPredicate { _, _ in body.value as? String != before }
      for _ in 0..<2 where body.value as? String == before {
        press(String(key), in: app)
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 5)
      }
    }
    // Each level shows its marker one em and one en space further in. Under host load the app can
    // take 20 seconds to idle after a key press.
    let level = "\u{2003}\u{2002}"
    let nested = "• Pilot\n\(level)• Start\n\(level)\(level)• Seats"
    waitUntil({ body.value as? String == nested }, timeout: 60)
    // At the third level Tab does nothing, and Shift-Tab moves the item out one level.
    press("\t", in: app)
    app.typeKey("\t", modifierFlags: .shift)
    waitUntil({ body.value as? String == "• Pilot\n\(level)• Start\n\(level)• Seats" }, timeout: 60)
    press("\t", in: app)
    waitUntil({ body.value as? String == nested }, timeout: 60)
    // At the third level Indent is off and Outdent is on.
    let indent = formatControl("Indent", in: app)
    XCTAssertTrue(indent.waitForExistence(timeout: 10))
    XCTAssertFalse(indent.isEnabled)
    let outdent = formatControl("Outdent", in: app)
    XCTAssertTrue(outdent.isEnabled)
    attachScreen("Nested list", of: app, to: self)
    // #2782: the approved iPad frames show the nested list in landscape.
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil(
        { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }, timeout: 10)
      XCTAssertTrue(indent.waitForExistence(timeout: 10))
      XCTAssertFalse(indent.isEnabled)
      // The app's screenshot clips a landscape screen; the screen's keeps it whole, turned sideways.
      attachScreen("Nested list landscape", of: XCUIScreen.main, to: self)
      XCUIDevice.shared.orientation = .portrait
      waitUntil(
        { app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height }, timeout: 10)
    }
    verifyFormatPanelBottom(app)
    outdent.tap()
    waitUntil({ body.value as? String == "• Pilot\n\(level)• Start\n\(level)• Seats" }, timeout: 60)
    formatControl("Undo", in: app).tap()
    waitUntil({ body.value as? String == nested }, timeout: 60)
  }

  // #3282: the Recipient Suggestions rows are system buttons. A drag that starts on a row adds
  // nobody, and in iPhone's sheet keeps the sheet; a tap adds the person and keeps To focused with
  // the keyboard up. In the body, a tap on the @ menu's row writes the name. #3311: the recipient
  // tokens are system buttons with 44pt targets; a drag that starts on one keeps the recipient, and
  // a tap removes it.
  func testRecipientSuggestions() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    app.buttons["New Message"].tap()
    let composer = app.otherElements["composer-overlay"]
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    focus(to) { self.hasFocus(to) }
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    type("ro", into: to)
    let rowan = app.buttons["Rowan Hale, rowan@example.invalid"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    attachScreen("Recipient Suggestions", of: app, to: self)
    let added = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "To: Rowan Hale"))
      .firstMatch
    let rest = settledFrame(of: composer)
    swipeReleasedEarly(from: rowan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertEqual(settledFrame(of: composer), rest)
    XCTAssertFalse(added.exists)
    XCTAssertFalse(app.buttons["Save Draft"].exists)
    XCTAssertEqual(to.value as? String, "ro")
    XCTAssertTrue(rowan.waitForExistence(timeout: 10))
    rowan.tap()
    XCTAssertTrue(added.waitForExistence(timeout: 10))
    XCTAssertFalse(rowan.exists)
    XCTAssertTrue(keyboard.exists)
    XCTAssertTrue(hasFocus(to))
    attachScreen("Recipient Suggestion added", of: app, to: self)
    // The token: a drag that starts on it keeps Rowan; a tap removes him.
    XCTAssertGreaterThanOrEqual(added.frame.height, 44)
    attachScreen("Recipient token", of: app, to: self)
    swipeReleasedEarly(from: added.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertTrue(added.exists)
    XCTAssertFalse(app.buttons["Save Draft"].exists)
    added.tap()
    XCTAssertTrue(added.waitForNonExistence(timeout: 10))
    to.tap()
    type("ro", into: to)
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rowan.tap()
    XCTAssertTrue(added.waitForExistence(timeout: 10))
    // XCUITest cannot type into the multiline body; hardware key presses reach it. A key the field
    // drops while it re-renders is pressed once more (#1510).
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    focus(body) { !self.hasFocus(to) }
    for key in "Hi @ro" {
      let before = body.value as? String
      let changed = NSPredicate { _, _ in body.value as? String != before }
      for _ in 0..<2 where body.value as? String == before {
        press(String(key), in: app)
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 5)
      }
    }
    let mention = app.buttons["Rowan Hale, rowan@example.invalid, in To"]
    XCTAssertTrue(mention.waitForExistence(timeout: 30))
    attachScreen("Body Recipient Suggestions", of: app, to: self)
    mention.tap()
    waitUntil({ !mention.exists && body.value as? String == "Hi Rowan Hale" }, timeout: 30)
  }

  // #3774: touching and holding a Recent suggestion opens the system context menu with Don't
  // Suggest This Address and Copy Address; the first hides it from the Profile's suggestions and
  // keeps the typed text.
  func testDontSuggestAddress() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    app.buttons["New Message"].tap()
    let to = app.textFields["To"]
    XCTAssertTrue(to.waitForExistence(timeout: 15))
    focus(to) { self.hasFocus(to) }
    type("ro", into: to)
    let rowan = app.buttons["Rowan Hale, rowan@example.invalid"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rowan.press(forDuration: 1.2)
    let hide = app.buttons["Don’t Suggest This Address"]
    XCTAssertTrue(hide.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Copy Address"].exists)
    attachScreen("Don’t Suggest This Address menu", of: app, to: self)
    hide.tap()
    XCTAssertTrue(rowan.waitForNonExistence(timeout: 10))
    // The row went because it was hidden, not because the field lost focus.
    XCTAssertTrue(hasFocus(to))
    XCTAssertEqual(to.value as? String, "ro")
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "To: Rowan Hale")).firstMatch
        .exists)
    attachScreen("Don’t Suggest This Address hidden", of: app, to: self)
  }

  // #2656: a / first in a body block opens the Slash Command Menu's Basic Blocks; Escape closes it,
  // typing filters them, Down and Return apply a heading and one Undo restores the typed text.
  func testSlashMenu() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    connectGmail(app)
    XCTAssertTrue(
      app.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 30))
    // The Writing tools rows need Mail Assistance (#2687).
    enableAssistance(app)
    app.buttons["New Message"].tap()
    let subject = app.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    focus(subject) { self.hasFocus(subject) }
    // XCUITest cannot type into the multiline body; hardware key presses reach it. A key the field
    // drops while it re-renders is pressed once more (#1510).
    let body = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Message body"))
      .firstMatch
    focus(body) { !self.hasFocus(subject) }
    let type = { (keys: String) in
      for key in keys {
        let before = body.value as? String
        let changed = NSPredicate { _, _ in body.value as? String != before }
        for _ in 0..<2 where body.value as? String == before {
          self.press(String(key), in: app)
          _ = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 5)
        }
      }
    }
    let menu = app.descendants(matching: .any)["Slash commands"]
    let row = { (name: String) in menu.buttons[name] }
    type("Hi\n/")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    for name in ["Text", "Heading 1", "Heading 2", "Heading 3", "Bulleted List"] {
      XCTAssertTrue(row(name).exists, name)
    }
    attachScreen("Slash Command Menu", of: app, to: self)
    // #3286: the rows are system buttons. A drag that starts on one and is released early chooses
    // nothing, and in iPhone's sheet keeps the sheet.
    let composer = app.otherElements["composer-overlay"]
    let rest = settledFrame(of: composer)
    swipeReleasedEarly(
      from: row("Heading 1").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertEqual(settledFrame(of: composer), rest)
    XCTAssertTrue(menu.exists)
    XCTAssertEqual(body.value as? String, "Hi\n/")
    // Command-period reaches key commands as Escape on the simulator (#1396); it closes the menu
    // and keeps the /, and a / first on the next line opens it again. A synthesized Delete does not
    // edit the body, so deleting the / is left to Jest.
    app.typeKey(".", modifierFlags: .command)
    waitUntil({ !menu.exists && body.value as? String == "Hi\n/" }, timeout: 60)
    type("\n/he")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    waitUntil({ !row("Text").exists && row("Heading 3").exists }, timeout: 60)
    XCTAssertTrue(row("Heading 1").isSelected)
    attachScreen("Slash Command Menu filtered", of: app, to: self)
    app.typeKey(.downArrow, modifierFlags: [])
    waitUntil({ row("Heading 2").isSelected }, timeout: 60)
    // A tap takes the row and leaves the body focused with the keyboard up (#3286).
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.exists)
    row("Heading 2").tap()
    waitUntil({ !menu.exists && body.value as? String == "Hi\n/\n" }, timeout: 60)
    XCTAssertTrue(hasFocus(body))
    XCTAssertTrue(keyboard.exists)
    attachScreen("Heading 2 from the Slash Command Menu", of: app, to: self)
    formatControl("Undo", in: app).tap()
    waitUntil({ body.value as? String == "Hi\n/\n/he" }, timeout: 60)
    // Close Format resumes typing on iPhone.
    if app.buttons["Close Format"].exists {
      app.buttons["Close Format"].tap()
      XCTAssertTrue(app.buttons["Format"].waitForExistence(timeout: 10))
    }
    // The Insert commands follow the Basic Blocks: Down reaches Insert Image…, scrolling both Insert
    // rows into view, and typing filters to it. Choosing one opens a system picker, left to Jest.
    app.typeKey(.downArrow, modifierFlags: .command)
    type("\n/")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    for _ in 0..<9 { app.typeKey(.downArrow, modifierFlags: []) }
    waitUntil(
      {
        row("Insert Image…").isSelected && row("Insert Image…").isHittable
          && row("Attach File…").isHittable
      }, timeout: 60)
    attachScreen("Slash Command Menu Insert", of: app, to: self)
    type("im")
    waitUntil({ !row("Text").exists && !row("Attach File…").exists }, timeout: 60)
    XCTAssertTrue(row("Insert Image…").isSelected)
    attachScreen("Slash Command Menu Insert filtered", of: app, to: self)
    // The Writing tools follow Insert (#2687): Down reaches Make More Neutral, the last row, and
    // typing filters to Shorten Text, which Return runs on the body through the synthetic model.
    app.typeKey(".", modifierFlags: .command)
    waitUntil({ !menu.exists }, timeout: 60)
    type("\n/")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    for _ in 0..<18 { app.typeKey(.downArrow, modifierFlags: []) }
    waitUntil(
      {
        row("Make More Neutral").isSelected && row("Make More Neutral").isHittable
          && row("Shorten Text").isHittable
      }, timeout: 60)
    attachScreen("Slash Command Menu Writing tools", of: app, to: self)
    type("sho")
    waitUntil({ !row("Text").exists && row("Shorten Text").isSelected }, timeout: 60)
    attachScreen("Slash Command Menu Writing tools filtered", of: app, to: self)
    press("\n", in: app)
    let keep = app.buttons["Keep your text and close this suggestion"]
    XCTAssertTrue(keep.waitForExistence(timeout: 60))
    XCTAssertFalse(menu.exists)
    attachScreen("Shorten Text from the Slash Command Menu", of: app, to: self)
    keep.tap()
    // Translate to… (#3217) has its own group between the text tools. Return opens the language
    // picker on the whole body, and the accepted result replaces it as one Undo step.
    waitUntil({ !keep.exists }, timeout: 60)
    // Shorten Text expanded iPad's composer, which can lose its body while keys arrive (#2885).
    if app.buttons["Collapse"].exists { app.buttons["Collapse"].tap() }
    focus(body) { self.hasFocus(body) }
    app.typeKey(.downArrow, modifierFlags: .command)
    type("\n/")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    for _ in 0..<14 { app.typeKey(.downArrow, modifierFlags: []) }
    waitUntil(
      { row("Translate to…").isSelected && row("Translate to…").isHittable }, timeout: 60)
    attachScreen("Translate to… in the Slash Command Menu", of: app, to: self)
    type("tra")
    waitUntil({ !row("Text").exists && row("Translate to…").isSelected }, timeout: 60)
    attachScreen("Translate to… filtered", of: app, to: self)
    press("\n", in: app)
    let language = app.buttons["Translate into"]
    XCTAssertTrue(language.waitForExistence(timeout: 60))
    XCTAssertFalse(menu.exists)
    let original = body.value as? String
    XCTAssertTrue(menuControl("German", from: "Translate into", in: app).exists)
    attachScreen("Language picker from Translate to…", of: app, to: self)
    let translation = "Synthetic translation of local mail."
    XCTAssertFalse(app.staticTexts[translation].exists)
    // On a loaded iPad the first tap on a language can be lost; choose it again until it applies.
    for _ in 0..<3 where !app.staticTexts[translation].exists {
      menuControl("German", from: "Translate into", in: app).tap()
      _ = app.staticTexts[translation].waitForExistence(timeout: 10)
    }
    XCTAssertEqual(body.value as? String, original)
    attachScreen("Translation from Translate to…", of: app, to: self)
    app.buttons["Replace your text with this translation"].tap()
    waitUntil(
      { (body.value as? String)?.trimmingCharacters(in: .newlines) == translation }, timeout: 60)
    formatControl("Undo", in: app).tap()
    waitUntil({ body.value as? String == original }, timeout: 60)
  }

  // #2952: the Draft editor page opens the current composer's Slash Command Menu: a / first in a
  // body block opens it, typing filters it, Return and a tap choose a block, one Undo restores the
  // typed text, and a Writing tool runs on the body.
  func testDraftEditorSlashMenu() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    // The Writing tools rows need Mail Assistance.
    enableAssistance(app)
    app.buttons["New Message"].tap()
    let body = app.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    // The empty editor fills the page; focus its first paragraph, again if a loaded host's first
    // tap lands before the page's editor takes focus.
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    for _ in 0..<3 where !app.keyboards.firstMatch.exists {
      firstParagraph.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
    }
    let menu = app.descendants(matching: .any)["Slash commands"]
    let row = { (name: String) in menu.buttons[name] }
    body.typeText("Plan\n/")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    for name in ["Text", "Heading 1", "Heading 2", "Heading 3", "Bulleted List"] {
      XCTAssertTrue(row(name).exists, name)
    }
    attachScreen("Draft editor page Slash Command Menu", of: app, to: self)
    body.typeText("heading 2")
    waitUntil({ !row("Heading 1").exists && row("Heading 2").exists }, timeout: 60)
    XCTAssertTrue(row("Heading 2").isSelected)
    attachScreen("Draft editor page Slash Command Menu filtered", of: app, to: self)
    // Return from the software keyboard takes the highlighted Heading 2 and removes the query.
    body.typeText("\n")
    waitUntil({ !menu.exists && !self.webText("/heading 2", in: app).exists }, timeout: 60)
    attachScreen("Heading 2 from the Draft editor page Slash Command Menu", of: app, to: self)
    // A tap takes a row; one Undo restores the typed text.
    body.typeText("Agenda\n/he")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    waitUntil({ !row("Text").exists && row("Heading 2").exists }, timeout: 60)
    row("Heading 2").tap()
    waitUntil({ !menu.exists && !self.webText("/he", in: app).exists }, timeout: 60)
    // The body keeps focus and the keyboard after the tap (#3286).
    XCTAssertTrue(hasFocus(body))
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    formatControl("Undo", in: app).tap()
    XCTAssertTrue(webText("/he", in: app).waitForExistence(timeout: 60))
    XCTAssertFalse(menu.exists)
    // Close Format resumes typing on iPhone.
    if app.buttons["Close Format"].exists {
      app.buttons["Close Format"].tap()
      XCTAssertTrue(app.buttons["Format"].waitForExistence(timeout: 10))
    }
    // A text tool removes the query and runs on the body through the synthetic model.
    body.typeText("\n/sho")
    XCTAssertTrue(menu.waitForExistence(timeout: 60))
    waitUntil({ !row("Text").exists && row("Shorten Text").exists }, timeout: 60)
    attachScreen("Draft editor page Slash Command Menu Writing tools filtered", of: app, to: self)
    row("Shorten Text").tap()
    let keep = app.buttons["Keep your text and close this suggestion"]
    XCTAssertTrue(keep.waitForExistence(timeout: 60))
    XCTAssertFalse(menu.exists)
    XCTAssertFalse(webText("/sho", in: app).exists)
    attachScreen("Shorten Text from the Draft editor page Slash Command Menu", of: app, to: self)
    keep.tap()
  }

  // #3807: in the Draft editor page, a hardware keyboard's Command-Return presses Send, as in the
  // current composer (#3758). Without a recipient the Outbox refuses and the body keeps its text;
  // with one it sends from the focused page body.
  func testDraftEditorCommandReturn() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    app.buttons["New Message"].tap()
    let body = app.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    // Again if a loaded host's first tap lands before the page's editor takes focus.
    let focusBody = {
      let focused = NSPredicate { _, _ in self.hasFocus(body) }
      for _ in 0..<3 where !self.hasFocus(body) {
        firstParagraph.tap()
        _ = XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 10)
      }
      XCTAssertTrue(self.hasFocus(body), "The page body never took keyboard focus")
    }
    focusBody()
    press("seats", in: app)
    waitUntil({ (body.value as? String)?.lowercased().contains("seats") == true }, timeout: 30)
    let typed = try XCTUnwrap(body.value as? String)
    app.typeKey("\n", modifierFlags: .command)
    XCTAssertTrue(app.staticTexts["Add a recipient before sending."].waitForExistence(timeout: 30))
    XCTAssertTrue(body.exists, "Command-Return sent a Draft without a recipient")
    XCTAssertEqual(body.value as? String, typed, "Command-Return typed into the body")
    attachScreen("Draft editor page Command-Return without a recipient", of: app, to: self)
    let to = app.textFields["To"]
    focus(to) { self.hasFocus(to) }
    type("maya@example.invalid", into: to)
    focusBody()
    app.typeKey("\n", modifierFlags: .command)
    XCTAssertTrue(body.waitForNonExistence(timeout: 30), "Command-Return did not send")
    openOutbox(app)
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label ENDSWITH %@", ". Sending soon")
      ).firstMatch.waitForExistence(timeout: 10))
    attachScreen("Outbox after Draft editor page Command-Return", of: app, to: self)
  }

  // #3871: as the current composer does since #3748, a Draft the Draft editor page opens (New
  // Message, a reopened saved Draft, Reply) takes keyboard focus in its page body once the page is
  // ready, so hardware keys type into it without a tap.
  func testDraftEditorOpeningFocus() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    if !phone {
      // The iPad Compose Editing frames are Landscape.
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
    }
    // The app's own screenshot draws a Landscape iPad sideways.
    let screen: any XCUIScreenshotProviding = phone ? app : XCUIScreen.main
    let body = app.webViews.textViews["Message body"]
    let opensFocused = { (name: String) in
      XCTAssertTrue(body.waitForExistence(timeout: 30))
      self.waitUntil({ self.pageReady(app) }, timeout: 30)
      self.waitUntil({ self.hasFocus(body) }, timeout: 15)
      // iPhone's frames draw the software keyboard up with the caret in the body.
      if phone { XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10)) }
      attachScreen(name, of: screen, to: self)
    }
    // Digits, since the body capitalizes its first letter.
    let types = { (typed: String) in
      self.press(typed, in: app)
      self.waitUntil({ (body.value as? String)?.contains(typed) == true }, timeout: 30)
    }
    app.buttons["New Message"].tap()
    opensFocused("Draft editor page New Message with its body focused")
    types("71")
    saveOnClose(app)
    showDrafts(app)
    let draft = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.tap()
    opensFocused("Draft editor page saved Draft with its body focused")
    XCTAssertEqual((body.value as? String)?.contains("71"), true)
    // The unchanged Draft closes without asking.
    app.buttons["Close"].tap()
    waitUntil { app.webViews.count == 0 }
    showAllInboxes(app)
    let row = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    row.tap()
    // iPhone drops a Reply tap that lands while the reader is still being pushed.
    XCTAssertTrue(webText("seed order", in: app).waitForExistence(timeout: 15))
    app.buttons["Reply"].firstMatch.tap()
    if phone {
      let sheet = app.scrollViews.containing(.button, identifier: "Reply All").firstMatch
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      sheet.buttons["Reply"].tap()
    }
    opensFocused("Draft editor page Reply with its body focused")
    types("12")
    if !phone { XCUIDevice.shared.orientation = .portrait }
  }

  // #3902: as the current composer does since #3422, the Draft editor page starts a New Message
  // with its From identity's signature, which shows after the page body under its caption.
  func testDraftEditorSignature() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    // Settings › Signatures gives the sending identity a signature, as the Settings journey does.
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let account = app.buttons[phone ? "Account" : "Settings"]
    if !phone { showSidebar(app) }
    if phone && (!account.waitForExistence(timeout: 5) || !account.isHittable) {
      app.buttons["Back to Mailboxes"].tap()
    }
    XCTAssertTrue(account.waitForExistence(timeout: 10))
    account.tap()
    openSettings("Signatures", in: app)
    let unsigned = app.buttons.matching(
      NSPredicate(format: "label ENDSWITH %@ AND value == %@", "@example.invalid", "None")
    ).firstMatch
    XCTAssertTrue(unsigned.waitForExistence(timeout: 15))
    let address = unsigned.label
    let identity = app.buttons[address]
    identity.tap()
    let editor = app.textViews.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Signature for \(address)")
    ).firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    press("Pat Example", in: app)
    waitUntil { editor.value as? String == "Pat Example" }
    // Tapping outside the field leaves the editor, which stores the signature.
    text("Edit “\(address)”", in: app).tap()
    waitUntil { identity.value as? String == "Pat Example" }
    app.buttons[settingsExit].tap()

    app.buttons["New Message"].tap()
    let body = app.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    let signature = app.textViews["Signature for \(address)"]
    XCTAssertTrue(signature.waitForExistence(timeout: 10))
    XCTAssertEqual(signature.value as? String, "Pat Example")
    XCTAssertGreaterThanOrEqual(signature.frame.minY, body.frame.maxY - 1)
    attachScreen("Draft editor page New Message with its signature", of: app, to: self)
    // A page body edit keeps the signature, which Save Draft stores with the Draft.
    waitUntil({ self.hasFocus(body) }, timeout: 15)
    pressText("71", into: body, in: app)
    // The caption follows the page body's last line as the approved S1 frames draw it: 12pt below
    // on iPhone and 16pt on iPad, with the space after the signature growing instead.
    let line = body.staticTexts["71"].firstMatch
    // The caption's text and its container share one frame.
    let caption = app.staticTexts["Signature for \(address)"].firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 10))
    let gap = { caption.frame.minY - line.frame.maxY }
    let placed = NSPredicate { _, _ in abs(gap() - (phone ? 12 : 16)) <= 3 }
    _ = XCTWaiter.wait(
      for: [XCTNSPredicateExpectation(predicate: placed, object: nil)], timeout: 15)
    XCTAssertEqual(gap(), phone ? 12 : 16, accuracy: 3)
    attachScreen("Draft editor page signature after the last line", of: app, to: self)
    // A last line in a list keeps the same gap: the list's bottom margin does not add to it.
    body.typeText("\n- 72")
    let item = webText("72", in: app)
    XCTAssertTrue(item.waitForExistence(timeout: 30))
    let listGap = { caption.frame.minY - item.frame.maxY }
    let listPlaced = NSPredicate { _, _ in abs(listGap() - (phone ? 12 : 16)) <= 3 }
    _ = XCTWaiter.wait(
      for: [XCTNSPredicateExpectation(predicate: listPlaced, object: nil)], timeout: 15)
    XCTAssertEqual(listGap(), phone ? 12 : 16, accuracy: 3)
    saveOnClose(app)
    showDrafts(app)
    let draft = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.tap()
    XCTAssertTrue(signature.waitForExistence(timeout: 30))
    XCTAssertEqual(signature.value as? String, "Pat Example")
    attachScreen("Draft editor page saved Draft with its signature", of: app, to: self)
  }

  // #2892: in the 442pt portrait docked reply, a list's longer Text style title truncates and the
  // folded format bar's file menu stays on the bar, in both composers.
  func testDockedFormatBar() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone has no docked reply")
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    let page = environment["UNWIRED_TEST_SCENARIO"] == "registration-draft-editor"
    if !page { XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-declined") }
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    if page { signInToDraftEditor(app) } else { connectGmail(app) }
    let rowan = app.buttons["Unread. Rowan Hale. Garden plans for spring"]
    XCTAssertTrue(rowan.waitForExistence(timeout: 30))
    rowan.tap()
    let reply = app.buttons["Reply"].firstMatch
    waitUntil { reply.isEnabled && reply.isHittable }
    reply.tap()
    let composer = app.otherElements["composer-overlay"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    XCTAssertEqual(composer.frame.width, 442, accuracy: 1)
    attachScreen("Docked reply", of: app, to: self)
    formatControl("Numbered List", in: app).tap()
    waitUntil { self.formatSelected("Numbered List", in: app) }
    // The bar's last control lies whole within the format rail and the docked reply, in reach.
    let files = app.buttons["More Files and Templates"].firstMatch
    let rails = app.scrollViews.containing(
      NSPredicate(format: "label == %@", "More Files and Templates"))
    waitUntil {
      files.isHittable && composer.frame.contains(files.frame)
        && rails.allElementsBoundByIndex.allSatisfy { $0.frame.contains(files.frame) }
    }
    attachScreen("Docked reply with Numbered List", of: app, to: self)
  }

  // #3261: in the Draft editor page, Outdent and Indent, iPhone's in the Format panel and iPad's on
  // the format bar, nest list items as the current composer does, one Undo step each.
  func testDraftEditorListIndent() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(bundleIdentifier: try XCTUnwrap(environment["UNWIRED_BUNDLE_ID"]))
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launch()
    XCTAssertTrue(app.staticTexts["Your mail,\non your devices."].waitForExistence(timeout: 60))
    signInToDraftEditor(app)
    app.buttons["New Message"].tap()
    let body = app.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    waitUntil({ self.pageReady(app) }, timeout: 30)
    let firstParagraph = body.coordinate(withNormalizedOffset: CGVector.zero)
      .withOffset(CGVector(dx: 24, dy: 24))
    for _ in 0..<3 where !app.keyboards.firstMatch.exists {
      firstParagraph.tap()
      _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
    }
    // The page's Markdown shortcut starts the list.
    body.typeText("- Seats")
    XCTAssertTrue(webText("Seats", in: app).waitForExistence(timeout: 30))
    // A tap on a row of iPad's overflow menu closes it: resolve each control when it is used.
    func control(_ name: String) -> XCUIElement { formatControl(name, in: app) }
    func level(_ outdents: Bool, _ indents: Bool) {
      waitUntil(
        {
          control("Outdent").isEnabled == outdents && control("Indent").isEnabled == indents
        }, timeout: 60)
    }
    func left() -> CGFloat { webText("Seats", in: app).frame.minX }
    level(false, true)
    let first = left()
    control("Indent").tap()
    level(true, true)
    waitUntil({ left() > first }, timeout: 60)
    attachScreen("Draft editor page List Indent", of: app, to: self)
    verifyFormatPanelBottom(app)
    control("Indent").tap()
    level(true, false)
    attachScreen("Draft editor page List Indent third level", of: app, to: self)
    formatControl("Undo", in: app).tap()
    level(true, true)
    formatControl("Redo", in: app).tap()
    level(true, false)
    control("Outdent").tap()
    level(true, true)
    control("Outdent").tap()
    level(false, true)
    waitUntil({ abs(left() - first) <= 1 }, timeout: 60)
  }

  private func inboxJourney(_ app: XCUIApplication) throws {
    let title = UIDevice.current.userInterfaceIdiom == .pad ? "All Inboxes" : "Inbox"
    XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 20))
    verifyPullToRefresh(app)
    verifyCompactInboxHeader(app)
    let heading = verifyCompactBackHold(app)
    verifyCompactInboxSwipeBack(app, heading: heading)
    verifyCompactInboxBottom(app, scrollToEnd: true)
    try verifyFilters(app)
    let maya = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Maya Chen"))
      .firstMatch
    XCTAssertTrue(maya.waitForExistence(timeout: 10))
    XCTAssertTrue(maya.label.hasPrefix("Unread."))
    // The remaining #970 typing race reproduced with the regular-width landscape layout.
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
    }
    // The floating search field rises above the software keyboard while it is in use.
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.tap()
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    let aboveKeyboard = NSPredicate { _, _ in search.frame.maxY <= keyboard.frame.minY }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: aboveKeyboard, object: nil)], timeout: 10),
      .completed)
    verifyCompactIndicator(app, bar: search)
    // Search lists matches under Top Results until Close returns to the Inbox.
    type("Maya", into: search)
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Top Results"))
        .firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(maya.waitForExistence(timeout: 10))
    // #1243: search hides iPhone's navigation bar, as the Search Results frame shows.
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertFalse(app.navigationBars.firstMatch.exists)
    }
    let results = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    results.name = "Search results"
    results.lifetime = .keepAlways
    add(results)
    verifyStableSearchEdits(app, search: search, maya: maya)
    // #2549: while the field has focus, one tap on a result opens it, and the keyboard leaves.
    maya.tap()
    let opened = header("maya@example.com", in: app)
    XCTAssertTrue(opened.waitForExistence(timeout: 10))
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
    verifyCompactSwipeBackToResults(app, search: search, row: maya, reader: opened)
    closeSearch(app).tap()
    XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10))
    // React Native resets the indicator inset as the keyboard leaves.
    verifyCompactIndicator(app, bar: search)
    verifyCompactInboxHeader(app)
    // Close also empties the field, which is not controlled by the query (#970).
    XCTAssertEqual(search.value as? String, "Search")
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .portrait
      waitUntil { app.windows.firstMatch.frame.height > app.windows.firstMatch.frame.width }
    }
    maya.tap()
    let sender = header("maya@example.com", in: app)
    XCTAssertTrue(sender.waitForExistence(timeout: 10))
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertGreaterThan(sender.frame.minX, maya.frame.maxX)
      verifyTopRowCentreLine(app)
    }
    // A summary runs only when asked, through the packaged assistance bridge, whose synthetic
    // model answers in this build.
    // #3269: Summarize is a system button; a swipe released early from it runs nothing.
    let summarize = app.buttons["Summarize this message"]
    swipeReleasedEarly(
      from: summarize.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    XCTAssertFalse(
      app.staticTexts["Synthetic summary of local mail."].waitForExistence(timeout: 3),
      "Summarize fired at a swipe released early")
    summarize.tap()
    XCTAssertTrue(app.staticTexts["Synthetic summary of local mail."].waitForExistence(timeout: 10))
    app.buttons["Dismiss summary"].tap()
    XCTAssertTrue(app.buttons["Summarize this message"].waitForExistence(timeout: 10))
    // Translate translates into the app language in one tap (#2232).
    app.buttons["Translate this message"].tap()
    XCTAssertTrue(
      app.staticTexts["Synthetic translation of local mail."].waitForExistence(timeout: 10))
    let translated = XCTAttachment(screenshot: app.screenshot())
    translated.name = "Translated message"
    translated.lifetime = .keepAlways
    add(translated)
    // The arrow's system menu translates into another language and names it.
    menuControl("German", from: "Translate into", in: app).tap()
    let arrow = app.buttons["Translate into"]
    waitUntil { arrow.value as? String == "German" }
    XCTAssertEqual(arrow.value as? String, "German", arrow.debugDescription)
    // The marker shows only once the German result is ready.
    XCTAssertTrue(
      app.descendants(matching: .any)["Translation into German · On device"].firstMatch
        .waitForExistence(timeout: 10))
    let chosen = XCTAttachment(screenshot: app.screenshot())
    chosen.name = "Translated message into German"
    chosen.lifetime = .keepAlways
    add(chosen)
    app.buttons["Dismiss translation"].tap()
    XCTAssertTrue(
      app.staticTexts["Synthetic translation of local mail."].waitForNonExistence(timeout: 10))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Selected message"
    shot.lifetime = .keepAlways
    add(shot)
    verifyCompactReaderBack(app)
    verifyCompactSwipeBack(app, reader: sender, row: maya)
    let oliver = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Oliver Park"))
      .firstMatch
    if !oliver.exists || !oliver.isHittable {
      let back = app.buttons.matching(
        NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
      ).firstMatch
      XCTAssertTrue(back.exists)
      back.tap()
      verifyCompactInboxHeader(app)
      verifyCompactInboxBottom(app, scrollToEnd: false)
    }
    XCTAssertTrue(oliver.isHittable)
    XCTAssertTrue(oliver.label.hasPrefix("Unread."))
    oliver.tap()
    XCTAssertTrue(header("oliver@example.com", in: app).waitForExistence(timeout: 10))
    XCTAssertFalse(header("maya@example.com", in: app).exists)
    // Opening it read it.
    XCTAssertTrue(app.buttons["Mark as Unread"].waitForExistence(timeout: 10))
    let committed = XCTAttachment(screenshot: app.screenshot())
    committed.name = "Committed read state"
    committed.lifetime = .keepAlways
    add(committed)
    verifyReadStateAfterRelaunch(app)
    try verifyLargestText(app)
  }

  // #2191: at the largest accessibility text size the Inbox and the reader clip no text, and the
  // plain body grows with the system text size.
  private func verifyLargestText(_ app: XCUIApplication) throws {
    var bodies: [CGFloat] = []
    for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
      let largest = size.hasSuffix("AccessibilityXXXL")
      app.terminate()
      app.launchArguments = ["-UIPreferredContentSizeCategoryName", size]
      app.launch()
      let maya = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Maya Chen"))
        .firstMatch
      XCTAssertTrue(maya.waitForExistence(timeout: 20))
      if largest {
        try audit(app, "Inbox at the largest text size", for: [.textClipped, .dynamicType])
        if UIDevice.current.userInterfaceIdiom == .pad {
          verifyLargestTextMailboxes(app, list: maya)
        }
      }
      for _ in 0..<5 where !maya.isHittable {
        app.swipeDown()
      }
      maya.tap()
      let body = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Hi Alex,"))
        .firstMatch
      XCTAssertTrue(body.waitForExistence(timeout: 10))
      if largest {
        try audit(app, "Reader at the largest text size", for: [.textClipped, .dynamicType])
      }
      bodies.append(body.frame.height)
    }
    XCTAssertGreaterThan(bodies[1], bodies[0] * 1.5)
  }

  // #2193: at the largest text size the iPad hides Mailboxes in either orientation, and Show
  // Sidebar shows it in the list's place beside the reader, where labels break only between
  // words; choosing a Mailbox, or searching from the bar, shows the list again.
  private func verifyLargestTextMailboxes(_ app: XCUIApplication, list: XCUIElement) {
    func hittable(_ label: String) -> XCUIElement? {
      app.buttons.matching(identifier: label).allElementsBoundByIndex.first { $0.isHittable }
    }
    for (orientation, name) in [
      (UIDeviceOrientation.landscapeLeft, "Landscape"), (.portrait, "Portrait"),
    ] {
      XCUIDevice.shared.orientation = orientation
      waitUntil {
        let window = app.windows.firstMatch.frame
        return (window.width > window.height) == (orientation == .landscapeLeft)
          && hittable("Show Sidebar") != nil
      }
      XCTAssertNil(hittable("Hide Sidebar"))
      XCTAssertNil(hittable("All Inboxes"))
      attachScreen("Mailboxes hidden at the largest text size, \(name)", of: app, to: self)
      hittable("Show Sidebar")?.tap()
      waitUntil { hittable("Hide Sidebar") != nil }
      let inboxes = hittable("All Inboxes")
      XCTAssertNotNil(inboxes)
      XCTAssertFalse(list.exists)
      attachScreen(
        "Mailboxes in the list's place at the largest text size, \(name)", of: app, to: self)
      if orientation == .portrait {
        // Searching from the window's bar shows the list again.
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("Maya\n")
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        closeSearch(app).tap()
      } else {
        inboxes?.tap()
      }
      waitUntil { list.exists && hittable("Show Sidebar") != nil }
    }
  }

  private func verifyReadStateAfterRelaunch(_ app: XCUIApplication) {
    app.terminate()
    // Larger text from here on: the preview message's few commands otherwise fit above the
    // keyboard, and the palette check below needs a list that reaches beneath it (#982).
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
    app.launch()
    let restored = app.buttons["Oliver Park. Saturday, by the river?"]
    XCTAssertTrue(restored.waitForExistence(timeout: 20))
    verifyCompactSwipeBackKeepsScroll(app)
    verifyCompactBarPalette(app)
    for _ in 0..<5 where !restored.isHittable {
      app.swipeDown()
    }
    XCTAssertFalse(restored.label.hasPrefix("Unread."))
    restored.tap()
    XCTAssertTrue(app.buttons["Mark as Unread"].waitForExistence(timeout: 10))
    let recovered = XCTAttachment(screenshot: app.screenshot())
    recovered.name = "Read state after relaunch"
    recovered.lifetime = .keepAlways
    add(recovered)
    verifyPaletteAboveKeyboard(app, header: app.staticTexts["Saturday, by the river?"].firstMatch)
  }

  // #982: with the software keyboard up and larger text, the Command Palette's final command
  // scrolls fully above the keyboard, and tapping it runs the command and closes the palette.
  private func verifyPaletteAboveKeyboard(_ app: XCUIApplication, header: XCUIElement) {
    openPalette(app, header: header)
    let query = app.textFields["Type a command"]
    XCTAssertTrue(query.waitForExistence(timeout: 10))
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    let palette = app.descendants(matching: .any).matching(identifier: "command-palette").firstMatch
    let account = palette.buttons["Account"]
    let last = account.exists ? account : palette.buttons["Inbox"]
    XCTAssertTrue(last.exists)
    // Scroll to the list's end, dragging in its top part, which the keyboard never covers.
    let list = palette.scrollViews.firstMatch
    let from = list.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: list.frame.width / 2, dy: 150))
    for _ in 0..<3 {
      // Holding before release leaves no momentum to settle.
      from.press(
        forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -130)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    XCTAssertTrue(query.isHittable)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Command Palette scrolled above the keyboard"
    shot.lifetime = .keepAlways
    add(shot)
    // The keyboard element starts below its suggestion bar, so its frame cannot show the overlap.
    // Tap low on the row instead: a row the keyboard still covers there leaves the palette open.
    last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
  }

  // #979: a pull on the list, unlike the iPhone heading's swipe, leaves the Command Palette closed,
  // and the system refresh control settles back to the first row instead of staying open. The
  // component test covers what the refresh synchronizes; this preview mailbox has no provider.
  private func verifyPullToRefresh(_ app: XCUIApplication) {
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Maya Chen"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    let top = row.frame.minY
    let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(
      forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 300)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Inbox after pulling to refresh"
    shot.lifetime = .keepAlways
    add(shot)
    waitUntil { abs(row.frame.minY - top) <= 1 }
    XCTAssertEqual(row.frame.minY, top, accuracy: 1)
    XCTAssertTrue(row.isHittable)
    XCTAssertFalse(app.textFields["Type a command"].exists)
  }

  // #1243: on iPhone the Inbox's title and status line sit centered in the system navigation bar,
  // whose Back is the only one returning to Mailboxes.
  private func verifyCompactInboxHeader(_ app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let bar = app.navigationBars.firstMatch
    XCTAssertTrue(bar.buttons["Back to Mailboxes"].waitForExistence(timeout: 10))
    XCTAssertEqual(
      app.buttons.matching(NSPredicate(format: "label == %@", "Back to Mailboxes")).count, 1)
    let title = bar.staticTexts["Inbox"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    let subtitle = bar.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Preview mailbox")
    ).firstMatch
    XCTAssertTrue(subtitle.exists)
    let window = app.windows.firstMatch.frame
    for text in [title, subtitle] {
      XCTAssertEqual(text.frame.midX, window.midX, accuracy: 1)
    }
  }

  // #1481: a long Inbox follows the finger and scrolls under the floating bar, while the title and
  // the floating bar stay where the frames place them. The list returns to its top afterwards.
  private func verifyCompactInboxScroll(_ app: XCUIApplication, first: XCUIElement) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let title = app.navigationBars.firstMatch.staticTexts["Inbox"].firstMatch
    let filter = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Filter")
    ).firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    let top = settledFrame(of: first).minY
    let chrome = [title.frame, filter.frame]
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
    // Held at the end, the drag leaves no momentum, so the list stops where the finger did.
    start.press(
      forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTContext.runActivity(named: "Dragged 200pt: first row moved \(top - first.frame.minY)pt") {
      _ in
    }
    XCTAssertEqual(top - first.frame.minY, 200, accuracy: 24)
    XCTAssertEqual([title.frame, filter.frame], chrome)
    let held = XCTAttachment(screenshot: app.screenshot())
    held.name = "Inbox dragged 200pt"
    held.lifetime = .keepAlways
    add(held)
    for _ in 0..<3 {
      app.swipeUp()
    }
    XCTAssertEqual([title.frame, filter.frame], chrome)
    let scrolled = XCTAttachment(screenshot: app.screenshot())
    scrolled.name = "Inbox scrolled under the floating bar"
    scrolled.lifetime = .keepAlways
    add(scrolled)
    for _ in 0..<6 {
      if settledFrame(of: first).minY == top { break }
      app.swipeDown()
    }
    XCTAssertEqual(settledFrame(of: first).minY, top)
  }

  // #1243: the Inbox's leading-edge swipe returns to Mailboxes as its Back does; one released early
  // keeps the Inbox, and the Inbox reopens with its bar.
  private func verifyCompactInboxSwipeBack(_ app: XCUIApplication, heading: CGFloat?) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let inboxes = app.buttons["All Inboxes"]
    let back = app.buttons["Back to Mailboxes"]
    edgeSwipe(app, completing: false)
    waitUntil { back.isHittable && !inboxes.isHittable }
    edgeSwipe(app, completing: true)
    XCTAssertTrue(inboxes.waitForExistence(timeout: 10))
    waitUntil { inboxes.isHittable && !back.exists }
    XCTAssertEqual(verifyCompactMailboxesHeading(app), heading ?? 0, accuracy: 1)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Mailboxes after swiping back from the Inbox"
    shot.lifetime = .keepAlways
    add(shot)
    inboxes.tap()
    verifyCompactInboxHeader(app)
  }

  // #1243: the iPhone Inbox's title in the bar keeps the heading's downward swipe for the Command
  // Palette. Opening it retires the one-time hint, which earlier checks rely on for list height.
  private func verifyCompactBarPalette(_ app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    openPalette(app, header: app.navigationBars.staticTexts["Inbox"].firstMatch)
    let query = app.textFields["Type a command"]
    XCTAssertTrue(query.waitForExistence(timeout: 10))
    app.buttons["Cancel"].tap()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    // #1534: Search Mail focuses the toolbar's native search field. Search hides the title, so a
    // downward swipe on the field opens the palette instead.
    let search = app.searchFields.firstMatch
    openPalette(app, header: app.navigationBars.staticTexts["Inbox"].firstMatch)
    waitForFocus(query)
    app.typeText("Search Mail\n")
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    waitForFocus(search)
    let start = search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(
      forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 80)), withVelocity: .fast,
      thenHoldForDuration: 0)
    waitForFocus(query)
    app.typeText("Search Mail\n")
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    waitForFocus(search)
    closeSearch(app).tap()
    XCTAssertTrue(app.navigationBars.staticTexts["Inbox"].waitForExistence(timeout: 10))
  }

  // #968: releasing a held Back returns to usable Mailboxes every time, and the Inbox reopens with
  // its usual header. The checks run after release, so what shows during the hold is unverified.
  // Returns the Mailboxes heading's top, which each later return must keep.
  private func verifyCompactBackHold(_ app: XCUIApplication) -> CGFloat? {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
    let inboxes = app.buttons["All Inboxes"]
    var heading: CGFloat?
    for hold in 1...2 {
      app.buttons["Back to Mailboxes"].press(forDuration: 1.5)
      XCTAssertTrue(inboxes.waitForExistence(timeout: 10))
      XCTAssertTrue(inboxes.isHittable)
      let top = verifyCompactMailboxesHeading(app)
      XCTAssertEqual(top, heading ?? top, accuracy: 1)
      heading = top
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "Mailboxes after holding Back, \(hold)"
      shot.lifetime = .keepAlways
      add(shot)
      if hold == 1 {
        verifyCompactMailboxesFillScreen(app, row: inboxes)
      }
      inboxes.tap()
      verifyCompactInboxHeader(app)
    }
    return heading
  }

  // #1247: Mailboxes shows no navigation bar after returning from the Inbox, so its heading sits
  // directly below the status bar. Returns the heading's top.
  private func verifyCompactMailboxesHeading(_ app: XCUIApplication) -> CGFloat {
    XCTAssertEqual(app.navigationBars.count, 0)
    return settledFrame(of: app.staticTexts["Mailboxes"].firstMatch).minY
  }

  // #1067: iPhone Mailboxes fills the screen. Its surface reaches the top and bottom edges behind
  // the status bar and home indicator (Dark only shows a surface that stops short), and in either
  // landscape orientation its rows keep clear of the Dynamic Island.
  private func verifyCompactMailboxesFillScreen(_ app: XCUIApplication, row: XCUIElement) {
    func rotate(to orientation: UIDeviceOrientation) -> CGRect {
      XCUIDevice.shared.orientation = orientation
      let portrait = orientation == .portrait
      waitUntil {
        let window = app.windows.firstMatch.frame
        return portrait ? window.height > window.width : window.width > window.height
      }
      let window = app.windows.firstMatch.frame
      // Observe the row too, including the portrait between opposite landscape rotations.
      waitUntil {
        row.isHittable && (portrait ? row.frame.maxX <= window.maxX : row.frame.maxX > window.midX)
      }
      return window
    }
    let window = rotate(to: .portrait)
    let colors = pixels(
      app,
      at: [
        CGPoint(x: 8, y: window.midY),
        CGPoint(x: 8, y: window.minY + 8),
        CGPoint(x: 8, y: window.maxY - 8),
      ])
    for (edge, color) in zip(["Top", "Bottom"], colors.dropFirst()) {
      XCTAssertTrue(
        zip(colors[0], color).allSatisfy { abs(Int($0) - Int($1)) <= 8 },
        "\(edge) edge \(color) differs from the Mailboxes surface \(colors[0])")
    }
    for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
      let landscape = rotate(to: orientation)
      XCTAssertGreaterThan(row.frame.minX, landscape.minX + 44)
      XCTAssertLessThan(row.frame.maxX, landscape.maxX - 44)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name =
        "Mailboxes in \(orientation == .landscapeLeft ? "landscape left" : "landscape right")"
      shot.lifetime = .keepAlways
      add(shot)
      // Establish portrait row geometry before the next rotation or the caller's tap.
      _ = rotate(to: .portrait)
    }
  }

  // #976: after a vertical drag, an iPhone edge swipe returns to the Inbox with no selection and
  // reopens the message; releasing early keeps it open. This short fixture does not prove scrolling.
  private func verifyCompactSwipeBack(
    _ app: XCUIApplication, reader: XCUIElement, row: XCUIElement
  ) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let back = app.buttons["Back to Mailboxes"]
    app.swipeUp(velocity: .slow)
    edgeSwipe(app, completing: false)
    XCTAssertTrue(reader.waitForExistence(timeout: 10))
    waitUntil { reader.isHittable && !back.exists }
    // #1222: a slow swipe, as people drag, and a fast one.
    for round in 1...2 {
      edgeSwipe(app, completing: true, velocity: round == 1 ? .slow : .fast)
      XCTAssertTrue(back.waitForExistence(timeout: 10))
      // The swipe leaves the message's route as Back does, so the Inbox no longer selects it.
      waitUntil { row.isHittable && !row.isSelected && !reader.exists }
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "Inbox after swiping back from the reader, \(round)"
      shot.lifetime = .keepAlways
      add(shot)
      verifyCompactInboxHeader(app)
      row.tap()
      XCTAssertTrue(reader.waitForExistence(timeout: 10))
      waitUntil { reader.isHittable }
      verifyCompactReaderBack(app)
    }
  }

  // #1051: the compact reader's only Back is the navigation bar's system Back, which UIKit's edge
  // swipe needs; no custom Back pill is drawn beside it, and the reader's surface fills the bar.
  private func verifyCompactReaderBack(_ app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let back = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Back", "Back,")
    XCTAssertEqual(app.buttons.matching(back).count, 1)
    XCTAssertEqual(app.navigationBars.buttons.matching(back).count, 1)
    let bar = app.navigationBars.firstMatch.frame
    let x = app.windows.firstMatch.frame.maxX - 8
    let colors = pixels(app, at: [CGPoint(x: x, y: bar.midY), CGPoint(x: x, y: bar.maxY + 150)])
    XCTAssertTrue(
      zip(colors[0], colors[1]).allSatisfy { abs(Int($0) - Int($1)) <= 8 },
      "The bar \(colors[0]) differs from the reader surface \(colors[1])")
  }

  // A leading-edge swipe across the iPhone window. A held release leaves the position to decide, so
  // an early swipe holds. A completed swipe is released while moving: on CI's Xcode 27.0 a pop held
  // at 0.9 snapped back, unlike on 27.1.
  private func edgeSwipe(
    _ app: XCUIApplication, completing: Bool, velocity: XCUIGestureVelocity = .fast
  ) {
    let window = app.windows.firstMatch
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(
      forDuration: 0.05,
      thenDragTo: window.coordinate(
        withNormalizedOffset: CGVector(dx: completing ? 0.9 : 0.25, dy: 0.5)),
      withVelocity: completing ? velocity : .slow, thenHoldForDuration: completing ? 0 : 0.3)
  }

  // #976: after scrolling a body taller than the screen until `text` shows, an iPhone edge swipe
  // released early keeps the reading position, and a completed one returns to an Inbox that no
  // longer selects `row`.
  private func verifyScrolledSwipeBack(
    _ app: XCUIApplication, row: XCUIElement, text: XCUIElement
  ) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let window = app.windows.firstMatch.frame
    let onScreen = {
      text.exists && window.contains(CGPoint(x: text.frame.midX, y: text.frame.midY))
    }
    XCTAssertTrue(text.waitForExistence(timeout: 20))
    XCTAssertFalse(onScreen(), "The body fits on the screen")
    for _ in 0..<10 where !onScreen() {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(onScreen())
    let reading = settledFrame(of: text)
    let back = app.buttons["Back to Mailboxes"]
    edgeSwipe(app, completing: false)
    waitUntil { onScreen() && !back.exists }
    XCTAssertEqual(settledFrame(of: text).minY, reading.minY, accuracy: 2)
    edgeSwipe(app, completing: true)
    XCTAssertTrue(back.waitForExistence(timeout: 10))
    waitUntil { row.isHittable && !row.isSelected && !text.exists }
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Inbox after swiping back from a scrolled body"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // #1365: a reopened iPhone reader scrolls to the screen's bottom edge beneath its floating
  // toolbar, which sits 2pt above the 34pt bottom safe area as the frames place it, and the body's
  // end scrolls clear of the toolbar.
  private func verifyCompactReaderBottom(_ app: XCUIApplication, row: XCUIElement, end: XCUIElement)
  {
    let window = app.windows.firstMatch.frame
    let reply = app.buttons["Reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 20))
    // Reply's 48pt button sits 2pt inside the 52pt glass, as the frames draw it.
    XCTAssertEqual(window.maxY - settledFrame(of: reply).maxY, 38, accuracy: 1)
    let compose = app.buttons.matching(identifier: "New Message").allElementsBoundByIndex
      .filter { $0.isHittable }
    XCTAssertEqual(compose.count, 1)
    if let compose = compose.first {
      // New Message's 44pt button sits 4pt inside its own 52pt glass.
      XCTAssertEqual(window.maxY - compose.frame.maxY, 40, accuracy: 1)
    }
    // A reopened HTML body is still opening when the toolbar appears.
    XCTAssertTrue(end.waitForExistence(timeout: 20))
    let reader = app.scrollViews.containing(NSPredicate(format: "label == %@", end.label))
      .firstMatch
    XCTAssertEqual(reader.frame.maxY, window.maxY, accuracy: 1)
    let onScreen = { end.exists && window.contains(CGPoint(x: end.frame.midX, y: end.frame.midY)) }
    // Swipe until the body's end stops moving: the reader has scrolled to its end.
    var placed = CGRect.null
    for _ in 0..<20 {
      app.swipeUp(velocity: .fast)
      guard onScreen() else { continue }
      let frame = settledFrame(of: end)
      if frame == placed { break }
      placed = frame
    }
    XCTAssertTrue(onScreen())
    XCTAssertLessThanOrEqual(settledFrame(of: end).maxY, reply.frame.minY - 4)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Reader scrolled to the end of its body"
    shot.lifetime = .keepAlways
    add(shot)
    edgeSwipe(app, completing: true)
    waitUntil { row.isHittable && !end.exists }
  }

  // The element's frame once two separate polls see it unchanged, after scrolling momentum or a
  // transition has settled.
  // #3264: iPhone's Format panel ends 8pt above the screen's bottom edge, as the I1 frame draws it,
  // so its last row, Quote and Code Block, shows in full 16pt above the panel's edge.
  private func verifyFormatPanelBottom(_ app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let screen = app.windows.firstMatch.frame
    for name in ["Quote", "Code Block"] {
      let control = app.buttons[name]
      XCTAssertTrue(control.waitForExistence(timeout: 10))
      XCTAssertEqual(settledFrame(of: control).maxY, screen.maxY - 24, accuracy: 1, name)
    }
  }

  private func settledFrame(of element: XCUIElement) -> CGRect {
    var previous = CGRect.null
    waitUntil {
      let frame = element.frame
      defer { previous = frame }
      return frame == previous
    }
    return previous
  }

  // #1066: an iPhone edge swipe from a reader opened in search results returns to those results
  // with the query intact. What shows beneath the page during the drag needs a recording.
  private func verifyCompactSwipeBackToResults(
    _ app: XCUIApplication, search: XCUIElement, row: XCUIElement, reader: XCUIElement
  ) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    edgeSwipe(app, completing: true)
    waitUntil { row.isHittable && !reader.exists }
    XCTAssertEqual(search.value as? String, "Maya")
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Top Results"))
        .firstMatch.exists)
  }

  // #1066: a completed iPhone edge swipe returns to the same Inbox, scrolled where it was. Larger
  // text makes the preview list taller than the screen.
  private func verifyCompactSwipeBackKeepsScroll(_ app: XCUIApplication) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let footer = app.staticTexts["Sample messages · Encrypted on this device"].firstMatch
    XCTAssertTrue(footer.waitForExistence(timeout: 10))
    let top = footer.frame
    var placed = top
    for _ in 0..<5 {
      app.swipeUp()
      if footer.frame == placed { break }
      placed = footer.frame
    }
    XCTAssertLessThan(placed.minY, top.minY - 20, "The list did not scroll")
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "North House"))
      .firstMatch
    XCTAssertTrue(row.isHittable)
    row.tap()
    let reader = header("hello@example.com", in: app)
    XCTAssertTrue(reader.waitForExistence(timeout: 10))
    edgeSwipe(app, completing: true)
    waitUntil { row.isHittable && !reader.exists }
    waitUntil { abs(footer.frame.minY - placed.minY) <= 2 }
  }

  // #1506: the list's scroll indicator track stops at the bar the rows run under, at rest and above
  // the keyboard. #1534: on iPhone that is the system toolbar: the track ends at its top, 20pt above
  // the search field at rest, and 12pt above the field over the keyboard.
  private func verifyCompactIndicator(_ app: XCUIApplication, bar: XCUIElement) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let track = app.otherElements["Inbox messages"].firstMatch.otherElements
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Vertical scroll bar")).firstMatch
    XCTAssertTrue(track.waitForExistence(timeout: 10))
    waitUntil { (11...21).contains(bar.frame.minY - track.frame.maxY) }
  }

  // iPhone's native search closes with the system's close button; the floating bar labels its own.
  private func closeSearch(_ app: XCUIApplication) -> XCUIElement {
    UIDevice.current.userInterfaceIdiom == .phone
      ? app.toolbars.buttons["close"].firstMatch : app.buttons["Close Search"]
  }

  // #964: on iPhone the Inbox surface reaches the bottom edge behind the home indicator, and at
  // entry the end of the list scrolls clear of the floating bar. The runner starts the simulator in
  // Dark unless UNWIRED_APPEARANCE is light; Dark shows a surface that stops short against the
  // black window, Light hides it.
  private func verifyCompactInboxBottom(_ app: XCUIApplication, scrollToEnd: Bool) {
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let window = app.windows.firstMatch.frame
    // The list's leading padding shows the surface; the edge sample sits beside the home indicator.
    let surface = CGPoint(x: 8, y: window.midY)
    let edge = CGPoint(x: 8, y: window.maxY - 8)
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    if scrollToEnd {
      let footer = app.staticTexts["Sample messages · Encrypted on this device"].firstMatch
      XCTAssertTrue(footer.waitForExistence(timeout: 10))
      var placed = footer.frame
      for _ in 0..<5 {
        app.swipeUp()
        if footer.frame == placed { break }
        placed = footer.frame
      }
      waitUntil { footer.frame.maxY <= search.frame.minY }
      verifyCompactIndicator(app, bar: search)
    }
    // #1534: iPhone's Filter, search and New Message are the system toolbar's items, which UIKit
    // places above the home indicator.
    XCTAssertTrue(app.toolbars.switches["Filter"].exists)
    XCTAssertTrue(app.toolbars.searchFields.firstMatch.exists)
    XCTAssertTrue(app.toolbars.buttons["New Message"].exists)
    // #1506: the rows run under the floating bar and the home indicator to the screen's bottom edge.
    // React Native 0.88 lays the list out to a fraction of a point short of the edge.
    XCTAssertEqual(
      app.otherElements["Inbox messages"].firstMatch.frame.maxY, window.maxY, accuracy: 0.5)
    let colors = pixels(app, at: [surface, edge])
    let brightness = colors[0].prefix(3).reduce(0) { $0 + Int($1) }
    let appearance = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE", default: ""]
    XCTAssertEqual(brightness < 384, appearance == "dark", "The journey runs in \(appearance)")
    XCTAssertTrue(
      zip(colors[0], colors[1]).allSatisfy { abs(Int($0) - Int($1)) <= 8 },
      "Bottom edge \(colors[1]) differs from the Inbox surface \(colors[0])")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Inbox bottom edge, \(scrollToEnd ? "scrolled to the end" : "after the reader")"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // #977: the rich body's canvas, above its first paragraph, matches the reader surface beside it
  // in the journey's appearance rather than showing a white canvas in Dark.
  private func verifyRichBodyCanvas(_ app: XCUIApplication) {
    let body = app.webViews.firstMatch.frame
    XCTAssertGreaterThanOrEqual(body.minX, 8, "The reader has no surface beside the body")
    let colors = pixels(
      app,
      at: [
        CGPoint(x: body.maxX - 4, y: body.minY + 4),
        CGPoint(x: body.minX - 4, y: body.minY + 4),
      ])
    let brightness = colors[0].prefix(3).reduce(0) { $0 + Int($1) }
    let appearance = ProcessInfo.processInfo.environment["UNWIRED_APPEARANCE", default: ""]
    XCTAssertEqual(brightness < 384, appearance == "dark", "The journey runs in \(appearance)")
    XCTAssertTrue(
      zip(colors[0], colors[1]).allSatisfy { abs(Int($0) - Int($1)) <= 8 },
      "Body canvas \(colors[0]) differs from the reader surface \(colors[1])")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Rich body in \(appearance)"
    shot.lifetime = .keepAlways
    add(shot)
  }

  // RGBA bytes of one app screenshot at points in window coordinates.
  private func pixels(_ app: XCUIApplication, at points: [CGPoint]) -> [[UInt8]] {
    // XCTest's app capture clips landscape; drawing the screen capture applies its orientation.
    let screenshot = XCUIScreen.main.screenshot().image
    let size = app.windows.firstMatch.frame.size
    let image = UIGraphicsImageRenderer(size: size).image { _ in
      screenshot.draw(in: CGRect(origin: .zero, size: size))
    }
    guard let source = image.cgImage else {
      XCTFail("Screenshot has no bitmap")
      return points.map { _ in [] }
    }
    let scale = CGFloat(source.width) / size.width
    return points.map { point in
      var rgba = [UInt8](repeating: 0, count: 4)
      let area = CGRect(
        x: (point.x * scale).rounded(.down), y: (point.y * scale).rounded(.down),
        width: 1, height: 1)
      if let pixel = source.cropping(to: area) {
        rgba.withUnsafeMutableBytes { bytes in
          CGContext(
            data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )?.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
      }
      return rgba
    }
  }

  // Sign In's Language menu keeps a chosen language across relaunch, then returns to System
  // Default. iPhone's pop-up gives its choice as the value; iPad's SwiftUI picker announces its
  // label and choice together. iPhone's native pop-up button inside the menu also reports the
  // identifier, without the value, so the outer element is the one checked.
  private func verifyLanguagePreference(in app: XCUIApplication) {
    let language = app.buttons["language"].firstMatch
    func shows(_ name: String) {
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [
            XCTNSPredicateExpectation(
              predicate: NSPredicate(
                format: "label == %@ OR (label == %@ AND value == %@)", "Language, \(name)",
                "Language", name),
              object: language)
          ], timeout: 10),
        .completed)
    }
    func choose(_ name: String) {
      language.tap()
      let option = app.buttons[name]
      XCTAssertTrue(option.waitForExistence(timeout: 10))
      option.tap()
      shows(name)
    }
    XCTAssertTrue(language.waitForExistence(timeout: 10))
    shows("System Default")
    choose("English")
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 20))
    app.buttons["Continue"].tap()
    XCTAssertTrue(language.waitForExistence(timeout: 10))
    shows("English")
    choose("System Default")
  }

  // #1119: Filters open in the system sheet on iPhone and, in iPad's regular-width window, in a
  // system popover on the Filter control. Leaving without Apply discards the edits; the popover
  // stays presented while the iPad rotates.
  private func verifyFilters(_ app: XCUIApplication) throws {
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let toggle = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Filter")
    )
    .firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 10))
    toggle.tap()
    let unreadSummary = app.buttons["Filtered by Unread"]
    XCTAssertTrue(unreadSummary.waitForExistence(timeout: 10))
    let apply = app.buttons["Apply Filters"]
    let unread = app.buttons["Unread"]
    let today = app.switches["Only Mail from Today"]
    func open() {
      unreadSummary.tap()
      XCTAssertTrue(apply.waitForExistence(timeout: 10))
      XCTAssertTrue(unread.waitForExistence(timeout: 5))
    }
    // Confirms the edit landed, so a later discard is not passing on an unchanged filter.
    func clearUnread() {
      XCTAssertTrue(unread.isSelected)
      unread.tap()
      waitUntil { !unread.isSelected }
    }
    func dismiss() {
      if pad {
        // Outside the popover, which sits on the bar at the bottom of the window.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
      } else {
        let grab = app.staticTexts["Filters"].firstMatch
          .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(
          forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: 400)),
          withVelocity: .fast, thenHoldForDuration: 0)
      }
      XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
    }
    open()
    if pad {
      XCTAssertGreaterThan(apply.frame.minX, 0)
      XCTAssertLessThan(apply.frame.width, app.windows.firstMatch.frame.width / 2)
    }
    try audit(app, "Filters")
    attachScreen("Filters with Unread checked", of: app, to: self)
    // Clearing Unread alone would turn filtering off once applied, so the summary proves the
    // dismissal discarded it.
    clearUnread()
    dismiss()
    XCTAssertTrue(unreadSummary.waitForExistence(timeout: 5))
    if pad {
      // Escape discards the same way, through SwiftUI's own popover key command. XCUITest's
      // Escape never reaches the simulator, but UIKit delivers Command-period as Escape.
      open()
      clearUnread()
      app.typeKey(".", modifierFlags: .command)
      XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
      XCTAssertTrue(unreadSummary.waitForExistence(timeout: 5))
    }
    open()
    if pad {
      XCUIDevice.shared.orientation = .landscapeLeft
      waitUntil { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
      XCTAssertTrue(apply.waitForExistence(timeout: 5))
      // #2086: beside the shown sidebar, the control and the search field center together in the
      // window, the control starting no further left than the list's content, and the popover's
      // leading edge lines up with the control's. The field's glass ends 8pt after its text.
      let window = app.windows.firstMatch.frame
      let control = toggle.frame
      let field = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Search senders and subjects")).firstMatch
        .frame
      let list = app.staticTexts["All Inboxes"].firstMatch.frame
      let popover = app.staticTexts["Filters"].firstMatch.frame
      print(
        "#2086 window \(window) control \(control) field \(field) list \(list) popover title \(popover)"
      )
      XCTAssertGreaterThanOrEqual(control.minX, list.minX - 0.5)
      XCTAssertEqual((control.minX + field.maxX + 8) / 2, window.midX, accuracy: 2)
      XCTAssertEqual(popover.midX - 210, control.minX, accuracy: 1)
      let rotated = XCTAttachment(screenshot: app.screenshot())
      rotated.name = "Filters popover after rotation"
      rotated.lifetime = .keepAlways
      add(rotated)
      dismiss()
      let filtered = XCTAttachment(screenshot: app.screenshot())
      filtered.name = "Filtered by beside the sidebar"
      filtered.lifetime = .keepAlways
      add(filtered)
      open()
      XCUIDevice.shared.orientation = .portrait
      waitUntil { app.windows.firstMatch.frame.height > app.windows.firstMatch.frame.width }
      XCTAssertTrue(apply.waitForExistence(timeout: 5))
      // With the sidebar hidden the popover centers on the control, as before #2086.
      let portrait = app.staticTexts["Filters"].firstMatch.frame
      print("#2086 portrait control \(toggle.frame) popover title \(portrait)")
      XCTAssertNotEqual(portrait.midX - 210, toggle.frame.minX, accuracy: 8)
    }
    unread.tap()
    today.tap()
    apply.tap()
    XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Filtered by Today"].waitForExistence(timeout: 10))
    // Reopening after Apply presents again; turning the filter off restores the whole Inbox.
    app.buttons["Filtered by Today"].tap()
    XCTAssertTrue(apply.waitForExistence(timeout: 10))
    dismiss()
    toggle.tap()
    XCTAssertTrue(app.buttons["Filtered by Today"].waitForNonExistence(timeout: 10))
  }

}
