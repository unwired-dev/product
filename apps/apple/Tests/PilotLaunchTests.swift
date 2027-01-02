import Synchronization
import XCTest

final class PilotLaunchTests: XCTestCase {
  /// #4724: on a busy CPU, SwiftUI kept rebuilding the iPhone stack for seconds before it drew the
  /// Inbox.
  @MainActor func testTheInboxOpensOnABusyCPU() throws {
    // iPad and a wide iPhone in landscape show columns, not the stack.
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Lisbon weekend — final plan")
    ).firstMatch
    // The first launch also seeds the mailboxes.
    app.launch()
    XCTAssertTrue(message.waitForExistence(timeout: 60))
    app.terminate()
    defer { app.terminate() }

    let busy = Busy()
    busy.start()
    defer { busy.stop() }
    let start = ContinuousClock.now
    app.launch()
    XCTAssertTrue(message.waitForExistence(timeout: 60))
    let elapsed = ContinuousClock.now - start
    print("LAUNCH busy \(elapsed)")
    XCTAssertLessThan(elapsed, .seconds(6))
  }

  /// #4930: iOS saves scene storage only when the app leaves the screen, so a crash lost the place.
  @MainActor func testAKillOnScreenReopensTheMessage() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobilePlaces", "YES",
    ]
    defer { app.terminate() }
    let message = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Lisbon weekend — final plan")
    ).firstMatch
    let reader = app.webViews.firstMatch
    app.launch()
    // An earlier run that failed can have left the message open.
    if reader.waitForExistence(timeout: 20), !message.exists {
      app.navigationBars.buttons.firstMatch.tap()
    }
    XCTAssertTrue(message.waitForExistence(timeout: 60))
    message.tap()
    XCTAssertTrue(reader.waitForExistence(timeout: 10))
    // The save runs beside the animation that opens the message.
    Thread.sleep(forTimeInterval: 1)
    app.terminate()

    app.launch()
    XCTAssertTrue(reader.waitForExistence(timeout: 60))
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "Reopened message"
    capture.lifetime = .keepAlways
    add(capture)
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }

    // Closing the message is a place too.
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(message.waitForExistence(timeout: 10))
    Thread.sleep(forTimeInterval: 1)
    app.terminate()
    app.launch()
    XCTAssertTrue(message.waitForExistence(timeout: 60))
    XCTAssertFalse(reader.exists)
  }

  /// #4886: the close button of the iPhone command hint hung 8pt out of its card.
  @MainActor func testTheCommandHintKeepsItsCloseButtonInside() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    defer { app.terminate() }
    for size in ["L", "AccessibilityXXXL"] {
      app.launchArguments = [
        "-AppleLanguages", "(en)", "-interfaceLanguage", "en",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)",
        // An earlier run can have dismissed the hint.
        "-dev.unwired.preference.command-palette-hint", "",
      ]
      app.launch()
      let close = app.buttons["Dismiss hint"].firstMatch
      XCTAssertTrue(close.waitForExistence(timeout: 60), size)
      XCTAssertEqual(close.frame.width, 44, accuracy: 0.5, size)
      XCTAssertEqual(close.frame.height, 44, accuracy: 0.5, size)
      // The card ends 16pt from the screen's edge.
      let card = app.windows.firstMatch.frame.maxX - 16
      XCTAssertEqual(card - close.frame.maxX, 8, accuracy: 0.5, size)
      app.terminate()
    }
  }

  /// #4817: iPad adds the sidebar and search bar after the first pass. Flushing that pass closed the
  /// sidebar and kept it closed on later launches.
  @MainActor func testTheIPadSidebarAndSearchFollowTheList() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
    XCUIDevice.shared.orientation = .landscapeLeft
    defer { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
    ]
    defer { app.terminate() }
    for _ in 0..<2 {
      app.launch()
      // A narrower window opens without the sidebar.
      try XCTSkipIf(app.windows.firstMatch.frame.width < 1100)
      let message = app.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "Lisbon weekend — final plan")
      ).firstMatch
      XCTAssertTrue(message.waitForExistence(timeout: 60))
      // The only text field; a zero-size shortcut button is also labelled Search Mail.
      let search = app.textFields.firstMatch
      XCTAssertTrue(search.waitForExistence(timeout: 10))
      XCTAssertTrue(search.isHittable)
      let settings = app.buttons["Settings"].firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 10))
      XCTAssertTrue(settings.isHittable)
      app.terminate()
    }
  }

  /// #4961: a focus binding on each sidebar row made SwiftUI redraw the sidebar over and over in one
  /// layout pass, which froze the launch, sometimes for over 30 seconds.
  @MainActor func testTheIPadSidebarOpensOnABusyCPU() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
    // A failure ends the test without running its `defer` blocks.
    continueAfterFailure = false
    let app = XCUIApplication()
    let busy = Busy()
    addTeardownBlock { @MainActor in
      busy.stop()
      app.terminate()
      XCUIDevice.shared.orientation = .portrait
    }
    XCUIDevice.shared.orientation = .landscapeLeft
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
      "-MobileFixture", "inbox",
    ]
    let settings = app.buttons["Settings"].firstMatch
    // The first launch also seeds the mailboxes.
    app.launch()
    // A narrower window opens without the sidebar.
    try XCTSkipIf(app.windows.firstMatch.frame.width < 1100)
    XCTAssertTrue(settings.waitForExistence(timeout: 60))

    busy.start()
    for _ in 0..<5 {
      app.terminate()
      let start = ContinuousClock.now
      app.launch()
      XCTAssertTrue(settings.waitForExistence(timeout: 60))
      let elapsed = ContinuousClock.now - start
      print("LAUNCH busy sidebar \(elapsed)")
      XCTAssertLessThan(elapsed, .seconds(10))
    }
  }
}

/// Takes the CPU with 150 threads, as the measurements in #4724 did.
private final class Busy: Sendable {
  private let running = Atomic(true)

  func start() {
    for _ in 0..<150 {
      Thread.detachNewThread { while self.running.load(ordering: .relaxed) {} }
    }
  }

  func stop() { running.store(false, ordering: .relaxed) }
}
