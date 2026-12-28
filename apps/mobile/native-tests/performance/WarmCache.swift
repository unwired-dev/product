// Appended to InboxTests.swift only for the signed, physical-device runner.
extension InboxTests {
  func testDeviceWarmCache() throws {
    continueAfterFailure = false
    executionTimeAllowance = 900
    let bundle = try XCTUnwrap(ProcessInfo.processInfo.environment["UNWIRED_BUNDLE_ID"])
    let pilot = bundle == "dev.unwired.mock.pilot.mobile"
    XCTAssertTrue(pilot || bundle == "dev.unwired.mock.performance")
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let app = XCUIApplication(bundleIdentifier: bundle)
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    app.launchArguments = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = "seed"
    app.launch()
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = "append"
    print(
      "DEVICE RAM \(ProcessInfo.processInfo.physicalMemory) OS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    )

    func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }
    func row(_ subject: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    let first = row("Outlook update 001")
    let second = row("Gmail update 001")
    if !pilot && app.buttons["Continue"].waitForExistence(timeout: 8) {
      app.buttons["Continue"].tap()
      app.buttons["Sign in with Apple"].tap()
      let microsoft = app.buttons["Microsoft 365 and Outlook"]
      XCTAssertTrue(microsoft.waitForExistence(timeout: 15))
      microsoft.tap()
      XCTAssertTrue(text("connected on this device", in: app).waitForExistence(timeout: 15))
      openSettings("Email Accounts", in: app)
      addMailbox("Gmail", in: app)
      XCTAssertTrue(text("other@example.invalid", in: app).waitForExistence(timeout: 15))
      openSettings("Account & Devices", in: app)
    }
    let key = app.staticTexts["recovery-key"]
    if !pilot && key.waitForExistence(timeout: 5) {
      // A third-party or hardware keyboard may not expose an XCTest Keyboard element.
      let field = app.textFields["Last four characters"]
      focus(field) { self.hasFocus(field) }
      type(String(key.label.suffix(4)), into: field)
      field.typeText("\n")
      app.buttons["Confirm Recovery Key"].tap()
    }

    // Poll immediately. A waitForExistence polling interval would swamp the 200 ms budget.
    func measure(_ name: String, _ action: () -> Void, until ready: () -> Bool) {
      measuringDeviceAction = true
      defer { measuringDeviceAction = false }
      let start = now()
      action()
      while !ready() {
        if now() - start > 30000 {
          XCTFail("Timed out waiting for \(name)")
          return
        }
      }
      print("WINDOW \(name) \(start) \(now())")
    }
    func unified() -> Bool { first.exists && second.exists }
    let addresses = ["casey@example.invalid", "other@example.invalid", "All Inboxes"]
    func show(_ index: Int, timed: Bool = false) {
      if phone {
        (pilot
          ? app.navigationBars.buttons["BackButton"].firstMatch : app.buttons["Back to Mailboxes"])
          .tap()
      } else if !app.buttons["All Inboxes"].firstMatch.exists {
        showSidebar(app)
      }
      let label = (index == 2 ? "" : "Inbox. In ") + addresses[index]
      let item = app.buttons[label].firstMatch
      XCTAssertTrue(item.exists || item.waitForExistence(timeout: 5), label)
      measure(timed ? "switch" : "select", { item.tap() }) {
        switch index {
        case 0: first.exists && !second.exists
        case 1: second.exists && !first.exists
        default: unified()
        }
      }
    }
    func body(_ subject: String) -> XCUIElement {
      (pilot ? app.webViews.staticTexts : app.staticTexts).matching(
        NSPredicate(format: "label CONTAINS %@", "\(subject) body.")
      ).firstMatch
    }
    func open(_ provider: String, _ index: Int, timed: Bool = false) {
      let subject = String(format: "\(provider) update %03d", index % 5 + 1)
      let body = body(subject)
      measure(timed ? provider : "prime", { row(subject).tap() }) { body.exists }
      if phone { app.navigationBars.buttons["BackButton"].firstMatch.tap() }
    }

    // A previous iPad run can reopen its last single mailbox.
    waitUntil({ first.exists || second.exists }, timeout: 60)
    if !unified() { show(2) }
    let providers = ["Outlook", "Gmail"]
    for (index, provider) in providers.enumerated() {
      show(index)
      for message in 0..<5 { open(provider, message) }
    }
    // iOS saves the app's view in the background, and drops it when the app is killed in the
    // foreground right after launching. The maintained iPad needs the pause too (#3406).
    func saveView() {
      guard pilot || !phone else { return }
      XCUIDevice.shared.press(.home)
      XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
      // A launch during the Home Screen animation can leave the app behind it.
      Thread.sleep(forTimeInterval: 1)
    }
    show(2)
    for _ in 0..<10 {
      saveView()
      app.terminate()
      measure("launch", { app.launch() }, until: unified)
    }
    for index in 0..<21 { show(index % 3, timed: true) }
    for (index, provider) in providers.enumerated() {
      show(index)
      for message in 0..<10 { open(provider, message, timed: true) }
    }
    for _ in 0..<10 { measure("query", {}, until: { second.exists }) }
    // Nothing queries the app for a second after these taps, so any stall is its own.
    for message in 1...5 {
      let subject = String(format: "Gmail update %03d", message)
      let item = row(subject)
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      measuringDeviceAction = true
      let start = now()
      item.tap()
      Thread.sleep(forTimeInterval: 1)
      print("ALONE \(start) \(now())")
      measuringDeviceAction = false
      XCTAssertTrue(body(subject).exists, subject)
      if phone { app.navigationBars.buttons["BackButton"].firstMatch.tap() }
    }
    show(2)
    saveView()
    app.terminate()
  }
}
