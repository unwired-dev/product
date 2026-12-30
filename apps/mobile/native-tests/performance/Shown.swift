extension InboxTests {
  // Run after testDeviceWarmCache, which leaves the ten bodies on disk.
  func testDeviceShown() throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let app = XCUIApplication(bundleIdentifier: "dev.unwired.mock.pilot.mobile")
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    app.launchEnvironment = ["UNWIRED_LIFECYCLE_PATH": "seed", "UNWIRED_RECORD_SHOWN": "1"]
    app.launch()
    func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }
    func row(_ subject: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    func back() { app.navigationBars.buttons["BackButton"].firstMatch.tap() }
    // Nothing queries the app for a second after the tap.
    func quietTap(_ name: String, _ item: XCUIElement, shows: () -> Bool) {
      XCTAssertTrue(item.waitForExistence(timeout: 5), name)
      measuringDeviceAction = true
      let start = now()
      item.tap()
      Thread.sleep(forTimeInterval: 1)
      print("SHOWN \(name) | \(start) \(now())")
      measuringDeviceAction = false
      XCTAssertTrue(shows(), name)
    }
    let addresses = ["casey@example.invalid", "other@example.invalid", "All Inboxes"]
    func show(_ index: Int, _ name: String) {
      if phone { back() } else if !app.buttons["All Inboxes"].firstMatch.exists { showSidebar(app) }
      quietTap(name, app.buttons[(index == 2 ? "" : "Inbox. In ") + addresses[index]].firstMatch) {
        let outlook = row("Outlook update 001").exists
        let gmail = row("Gmail update 001").exists
        return outlook == (index != 1) && gmail == (index != 0)
      }
    }
    // The app reopens the message that an interrupted run left open.
    if phone, app.buttons["Next Message"].waitForExistence(timeout: 3) { back() }
    XCTAssertTrue(
      row("Outlook update 001").waitForExistence(timeout: 30)
        || row("Gmail update 001").waitForExistence(timeout: 5))
    show(0, "setup")
    show(2, "setup")
    func saveView() {
      XCUIDevice.shared.press(.home)
      XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
      Thread.sleep(forTimeInterval: 1)
    }
    // Start again, so the first message is the first one this process opens.
    saveView()
    app.terminate()
    app.launch()
    XCTAssertTrue(row("Outlook update 001").waitForExistence(timeout: 30))
    for index in 0..<21 { show(index % 3, "switch \(index % 3)") }
    for (index, provider) in ["Outlook", "Gmail"].enumerated() {
      show(index, "setup")
      for message in 0..<10 {
        let subject = String(format: "\(provider) update %03d", message % 5 + 1)
        quietTap("body \(subject)", row(subject)) {
          app.webViews.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "\(subject) body.")
          ).firstMatch.waitForExistence(timeout: 10)
        }
        if phone { back() }
      }
    }
    // Leaves All Inboxes selected, as the warm-cache test does.
    show(2, "setup")
    saveView()
  }
}
