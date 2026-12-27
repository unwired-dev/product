import AppKit
import PDFKit
import XCTest

// The process macOS holds responsible for `pid`, as Activity Monitor groups an app's helpers.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(_ pid: pid_t) -> pid_t

// Synthetic completion proxy: reject failed writes and unfinished saves/syncs at each action.
// Optimistic rows and the encrypted cache alone cannot prove that a provider accepted a change.
private func assertProviderActionsSettled(_ window: XCUIElement, provider: String = "Gmail") {
  let unconfirmed = window.descendants(matching: .any).matching(
    NSPredicate(
      format: "label MATCHES %@",
      "(?s).*(\(provider) could not|\(provider) has not confirmed|\(provider) needs your permission|"
        + "waits? for \(provider)|could not be saved|Organizing mail waits).*"))
  XCTAssertFalse(unconfirmed.firstMatch.waitForExistence(timeout: 5))
  let unfinished = window.descendants(matching: .any).matching(
    NSPredicate(
      format: "label CONTAINS %@ OR label CONTAINS %@",
      "Saving the change on this device", "Checking \(provider)"))
  XCTAssertTrue(unfinished.firstMatch.waitForNonExistence(timeout: 10))
  XCTAssertFalse(unconfirmed.firstMatch.exists)
}

final class WindowTests: XCTestCase {
  func testSearchMailReceivesClicksOverComposer() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    window.buttons["New Message"].click()
    XCTAssertTrue(window.textFields["Subject"].waitForExistence(timeout: 10))
    runCommand("Search Mail", in: app)
    let search = window.textFields["Search senders and subjects"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
    app.typeText("Outlook update 003")
    XCTAssertEqual(search.value as? String, "Outlook update 003")
    XCTAssertTrue(window.textFields["Subject"].exists)
  }

  // #3444: Edit's hidden Pin (Shift-L), Archive (E) and Delete act on the open message, and E and
  // Delete still edit a focused text field.
  func testArchiveDeleteAndPinKeys() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }

    row("Gmail update 001").click()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 15))
    // Shift-L pins the open message's Thread, and unpins it when pressed again.
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(window.buttons["Unpin"].waitForExistence(timeout: 10))
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 10))
    app.typeKey("e", modifierFlags: [])
    XCTAssertTrue(text("Archived: “Gmail update 001”", in: window).waitForExistence(timeout: 15))
    XCTAssertTrue(row("Gmail update 001").waitForNonExistence(timeout: 10))
    row("Gmail update 002").click()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 15))
    app.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(
      text("Moved to Trash: “Gmail update 002”", in: window).waitForExistence(timeout: 15))
    XCTAssertTrue(row("Gmail update 002").waitForNonExistence(timeout: 10))

    // In the search field, E types and Delete deletes, and the open message stays.
    row("Gmail update 003").click()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 15))
    let search = window.textFields["Search senders and subjects"]
    search.click()
    waitForFocus(search)
    app.typeText("ee")
    app.typeKey(.delete, modifierFlags: [])
    XCTAssertEqual(search.value as? String, "e")
    XCTAssertTrue(window.buttons["Pin"].exists)
    XCTAssertFalse(text("Gmail update 003”", in: window).exists)
  }

  // #3986: a row's menu and the open message's header menu show the keys the app answers, as the
  // Context — Row frames (132:83812, 132:84326) draw them, and E still archives the open message,
  // not the row whose menu showed it. The captures are named with the appearance.
  func testMenuShortcuts() throws {
    try menuShortcuts(appearance: "Light")
  }

  func testMenuShortcutsDark() throws {
    try menuShortcuts(appearance: "Dark")
  }

  private func menuShortcuts(appearance: String) throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    // Hidden Edit and File items share the titles; only the open menu's are hittable.
    func item(_ title: String) -> XCUIElement? {
      app.menuItems.matching(NSPredicate(format: "title == %@", title)).allElementsBoundByIndex
        .first { $0.isHittable }
    }
    func capture(_ name: String) {
      // The menu is its own window, so the screen holds it.
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "\(name) (\(appearance))"
      shot.lifetime = .keepAlways
      add(shot)
    }

    row("Gmail update 001").click()
    let reply = window.buttons["Reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 30))
    waitUntil { reply.isEnabled }
    // As in the frames, the menu is another row's than the open message's.
    row("Quarterly planning").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .rightClick()
    waitUntil { item("Archive") != nil }
    for title in ["Pin", "Delete"] {
      XCTAssertNotNil(item(title), title)
    }
    capture("Row menu shortcuts")
    // The shown key is only a hint: E with the menu open archives neither message.
    app.typeKey("e", modifierFlags: [])
    XCTAssertFalse(text("Archived:", in: window).waitForExistence(timeout: 3))
    XCTAssertNotNil(item("Archive"))
    app.typeKey(.escape, modifierFlags: [])
    waitUntil { item("Archive") == nil }

    let mailbox = window.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "In "))
      .firstMatch
    XCTAssertTrue(mailbox.waitForExistence(timeout: 10))
    mailbox.rightClick()
    waitUntil { item("Reply All") != nil }
    for title in ["Reply", "Forward", "Pin", "Delete"] {
      XCTAssertNotNil(item(title), title)
    }
    capture("Header menu shortcuts")
    app.typeKey(.escape, modifierFlags: [])
    waitUntil { item("Reply All") == nil }

    // The app's own key handling still answers E, for the open message.
    app.typeKey("e", modifierFlags: [])
    XCTAssertTrue(text("Archived: “Gmail update 001”", in: window).waitForExistence(timeout: 15))
    XCTAssertTrue(row("Gmail update 001").waitForNonExistence(timeout: 10))
    XCTAssertTrue(row("Quarterly planning").exists)
  }

  // #3527: Select starts selecting, Shift-click selects the rows between, Edit › Select All
  // (Command-A) selects every listed message, and Archive moves the selection with one Undo.
  // The captures "Bulk Selection" and "Bulk Undo" are named with the appearance.
  func testBulkSelection() throws {
    try bulkSelection(appearance: "Light")
  }

  func testBulkSelectionDark() throws {
    try bulkSelection(appearance: "Dark")
  }

  private func bulkSelection(appearance: String) throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    window.buttons["All Inboxes"].click()
    XCTAssertTrue(row("Outlook update 001").waitForExistence(timeout: 15))
    // The frames' 1280×800 window.
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)
    window.buttons["Select"].click()
    XCTAssertTrue(window.buttons["Done"].waitForExistence(timeout: 10))
    // All Inboxes alternates the two mailboxes, so Outlook update 001 lies between these two.
    row("Gmail update 001").click()
    XCTAssertTrue(text("1 Message Selected", in: window).waitForExistence(timeout: 10))
    XCUIElement.perform(withKeyModifiers: .shift) { row("Gmail update 002").click() }
    XCTAssertTrue(text("3 Messages Selected", in: window).waitForExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Select All"].exists)
    attach("Bulk Selection")
    app.typeKey("a", modifierFlags: .command)
    XCTAssertTrue(window.buttons["Select All"].waitForNonExistence(timeout: 10))
    window.buttons["Done"].click()
    XCTAssertTrue(window.buttons["Select"].waitForExistence(timeout: 10))

    // Archive asks the Gmail and Microsoft mailboxes for their parts, and Command-Z undoes both.
    window.buttons["Select"].click()
    row("Gmail update 001").click()
    XCUIElement.perform(withKeyModifiers: .shift) { row("Gmail update 002").click() }
    XCTAssertTrue(text("3 Messages Selected", in: window).waitForExistence(timeout: 10))
    window.buttons["Archive"].click()
    XCTAssertTrue(text("Archived 3 Messages", in: window).waitForExistence(timeout: 15))
    XCTAssertTrue(row("Outlook update 001").waitForNonExistence(timeout: 10))
    XCTAssertFalse(row("Gmail update 001").exists)
    XCTAssertFalse(row("Gmail update 002").exists)
    // Gmail reports no refusal or unfinished save, the proxy sibling journeys use; this scenario's
    // Microsoft mailbox is offline, so its part waits.
    assertProviderActionsSettled(window)
    attach("Bulk Undo")
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(row("Gmail update 001").waitForExistence(timeout: 15))
    XCTAssertTrue(row("Outlook update 001").waitForExistence(timeout: 15))
    XCTAssertTrue(row("Gmail update 002").waitForExistence(timeout: 15))
    assertProviderActionsSettled(window)

    // #3746: while selecting, Shift-L, E and Delete press the pane's Pin, Archive and Delete.
    func selectThree() {
      window.buttons["Select"].click()
      row("Gmail update 001").click()
      XCUIElement.perform(withKeyModifiers: .shift) { row("Gmail update 002").click() }
      XCTAssertTrue(text("3 Messages Selected", in: window).waitForExistence(timeout: 10))
    }
    selectThree()
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(window.buttons["Select"].waitForExistence(timeout: 10))
    selectThree()
    XCTAssertTrue(window.buttons["Unpin"].waitForExistence(timeout: 10))
    app.typeKey("l", modifierFlags: .shift)
    XCTAssertTrue(window.buttons["Select"].waitForExistence(timeout: 10))
    selectThree()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 10))
    app.typeKey("e", modifierFlags: [])
    XCTAssertTrue(text("Archived 3 Messages", in: window).waitForExistence(timeout: 15))
    XCTAssertTrue(row("Gmail update 001").waitForNonExistence(timeout: 10))
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(row("Gmail update 002").waitForExistence(timeout: 15))
    selectThree()
    app.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(text("Moved 3 Messages to Trash", in: window).waitForExistence(timeout: 15))
    XCTAssertTrue(row("Gmail update 001").waitForNonExistence(timeout: 10))
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(row("Gmail update 001").waitForExistence(timeout: 15))
    XCTAssertTrue(row("Outlook update 001").waitForExistence(timeout: 15))
    assertProviderActionsSettled(window)
  }

  // #3446: V opens the Command Palette at Move to…'s folder choice for the open message, Escape
  // goes back to the commands as it does there, and v still types into a focused text field.
  func testMoveShortcut() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let subject = "Gmail update 001"
    window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch.click()
    XCTAssertTrue(window.descendants(matching: .any)["Folders"].waitForExistence(timeout: 30))
    app.typeKey("v", modifierFlags: [])
    let choice = window.textFields["Choose a folder"]
    XCTAssertTrue(choice.waitForExistence(timeout: 10))
    waitForFocus(choice)
    // #3687: the folder rows draw in a scroll view that mounts only the rows near its visible part.
    let travel = window.scrollViews.buttons["Travel"]
    XCTAssertTrue(travel.waitForExistence(timeout: 10))
    XCTAssertTrue(travel.isHittable)
    let shot = XCTAttachment(screenshot: window.screenshot())
    shot.name = "Folder choice"
    shot.lifetime = .keepAlways
    add(shot)
    app.typeKey(.escape, modifierFlags: [])
    let commands = window.textFields["Type a command"]
    XCTAssertTrue(commands.waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(commands.waitForNonExistence(timeout: 10))
    // In the search field, v types and opens no folder choice.
    runCommand("Search Mail", in: app)
    let search = window.textFields["Search senders and subjects"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
    waitForFocus(search)
    app.typeKey("v", modifierFlags: [])
    waitUntil { search.value as? String == "v" }
    XCTAssertFalse(choice.exists)
  }

  // #3442: R starts a Reply to the open message, as the reader's Reply button does, and R,
  // Shift-R and F still type into a focused text field, where none responds.
  func testResponseShortcuts() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001"))
      .firstMatch.click()
    let reply = window.buttons["Reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 30))
    waitUntil { reply.isEnabled }
    app.typeKey("r", modifierFlags: [])
    let subject = window.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertTrue((subject.value as? String ?? "").hasPrefix("Re: "))
    // In the search field, R and F type and start no other response.
    runCommand("Search Mail", in: app)
    let search = window.textFields["Search senders and subjects"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
    waitForFocus(search)
    // Single key presses, as a person types them, including Shift-R.
    app.typeKey("r", modifierFlags: [])
    app.typeKey("r", modifierFlags: .shift)
    app.typeKey("f", modifierFlags: [])
    waitUntil { search.value as? String == "rRf" }
    XCTAssertTrue((subject.value as? String ?? "").hasPrefix("Re: "))
  }

  // #3984: the row of the message open in the reader offers the reader's Reply, Reply All and
  // Forward next to Archive, Move to…, Pin and Delete, and its Reply All opens a Reply. The
  // capture is judged against the Context — Row frames, 132:83812 and 132:84326.
  func testOpenRowMenu() throws {
    try openRowMenu(appearance: "Light")
  }

  func testOpenRowMenuDark() throws {
    try openRowMenu(appearance: "Dark")
  }

  private func openRowMenu(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let row = window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001"))
      .firstMatch
    row.click()
    let reply = window.buttons["Reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 30))
    waitUntil { reply.isEnabled }
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    // File's hidden Reply, Reply All and Forward share the titles; only the row menu's are hittable.
    func item(_ title: String) -> XCUIElement? {
      app.menuItems.matching(NSPredicate(format: "title == %@", title)).allElementsBoundByIndex
        .first { $0.isHittable }
    }
    waitUntil { item("Reply All") != nil }
    for title in ["Reply", "Forward", "Archive", "Move to…", "Pin", "Delete"] {
      XCTAssertNotNil(item(title), title)
    }
    // The menu is its own window, so the screen holds it.
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Open row menu (\(appearance))"
    shot.lifetime = .keepAlways
    add(shot)
    try XCTUnwrap(item("Reply All")).click()
    let subject = window.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertTrue((subject.value as? String ?? "").hasPrefix("Re: "))
  }

  // #3734: an opened Draft takes keyboard focus, To until it has a recipient and then the body, so
  // J, R, typing and Command-Return answer a message without the pointer.
  func testComposerOpeningFocus() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let subject = window.textFields["Subject"]
    let to = window.textFields["To"]
    // New Message has no recipient, so To takes focus; closing the empty Draft asks nothing.
    window.buttons["New Message"].click()
    waitForFocus(to)
    window.buttons["Close"].click()
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    // A reply has its recipient, so J, R, typing and Command-Return answer the message without the
    // pointer.
    app.typeKey("j", modifierFlags: [])
    let reply = window.buttons["Reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 30))
    waitUntil { reply.isEnabled }
    app.typeKey("r", modifierFlags: [])
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertTrue((subject.value as? String ?? "").hasPrefix("Re: "))
    let focusedBody = window.textViews.matching(
      NSPredicate(format: "hasKeyboardFocus == true AND label CONTAINS %@", "Message")
    ).firstMatch
    XCTAssertTrue(focusedBody.waitForExistence(timeout: 15))
    app.typeText("Keyboard reply")
    XCTAssertTrue(
      window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Keyboard reply"))
        .firstMatch.waitForExistence(timeout: 10))
    app.typeKey(.return, modifierFlags: .command)
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    // The message waits out its Undo Send Window in the Outbox.
    XCTAssertTrue(window.buttons["Outbox"].waitForExistence(timeout: 5))
    // Forward has no recipient, so To takes focus.
    waitUntil { reply.isEnabled }
    app.typeKey("f", modifierFlags: [])
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertTrue((subject.value as? String ?? "").hasPrefix("Fwd: "))
    waitForFocus(to)
    let dontSave = window.sheets.firstMatch.buttons["Don’t Save"]
    func closeUnsaved() {
      window.buttons["Close"].click()
      if dontSave.waitForExistence(timeout: 5) { dontSave.click() }
      XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    }
    closeUnsaved()
    // A reply the Command Palette starts takes focus in its body too, and so does the saved reply
    // when it reopens.
    waitUntil { reply.isEnabled }
    runCommand("Reply", in: app)
    XCTAssertTrue(focusedBody.waitForExistence(timeout: 15))
    app.typeText("Saved reply")
    let typed = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Saved reply"))
      .firstMatch
    XCTAssertTrue(typed.waitForExistence(timeout: 10))
    window.buttons["Close"].click()
    let save = window.sheets.firstMatch.buttons["Save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.click()
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    showDrafts(window)
    let draft = window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Draft. Re: "))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 10))
    draft.click()
    XCTAssertTrue(typed.waitForExistence(timeout: 30))
    waitForFocus(typed)
  }

  // #3436: View › Next Message (J) and Previous Message (K) step through the list's messages, and
  // J and K still type into a focused text field, where both items are unavailable.
  func testNextAndPreviousMessage() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let view = app.menuBars.menuBarItems["View"]
    func nextAvailable() -> Bool {
      view.click()
      let next = view.menuItems["Next Message"]
      XCTAssertTrue(next.waitForExistence(timeout: 5))
      XCTAssertEqual(
        view.menuItems["Previous Message"].isEnabled, next.isEnabled)
      let enabled = next.isEnabled
      app.typeKey(.escape, modifierFlags: [])
      return enabled
    }
    // A message row's label ends with its mailbox; the selected sidebar item, All Inboxes, has none.
    let selected = window.buttons.matching(
      NSPredicate(format: "selected == YES AND label CONTAINS %@", ". In "))
    func selectedLabel() -> String? {
      waitUntil { selected.count == 1 }
      return selected.firstMatch.label
    }
    XCTAssertEqual(selected.count, 0)
    XCTAssertTrue(nextAvailable())
    // Previous Message opens nothing without a selection; Next Message opens the first message.
    app.typeKey("k", modifierFlags: [])
    XCTAssertEqual(selected.count, 0)
    app.typeKey("j", modifierFlags: [])
    let first = try XCTUnwrap(selectedLabel())
    app.typeKey("j", modifierFlags: [])
    waitUntil { selected.firstMatch.label != first }
    let second = try XCTUnwrap(selectedLabel())
    XCTAssertNotEqual(second, first)
    app.typeKey("k", modifierFlags: [])
    waitUntil { selected.firstMatch.label == first }
    view.click()
    view.menuItems["Next Message"].click()
    waitUntil { selected.firstMatch.label == second }
    // Stepping down scrolls each message above the floating search bar.
    let search = window.textFields["Search senders and subjects"]
    for _ in 0..<12 {
      let before = selected.firstMatch.label
      app.typeKey("j", modifierFlags: [])
      waitUntil { selected.firstMatch.label != before }
      waitUntil { selected.firstMatch.frame.maxY <= search.frame.minY + 1 }
    }
    // In the search field, J and K type and both items are unavailable.
    search.click()
    waitForFocus(search)
    app.typeText("jk")
    XCTAssertEqual(search.value as? String, "jk")
    XCTAssertFalse(nextAvailable())
    // #3745: Down and Up in the search field open the next and previous result, and the field keeps
    // its focus, text and caret: the next character lands after the text.
    app.typeKey("a", modifierFlags: .command)
    app.typeText("update")
    waitUntil { search.value as? String == "update" }
    waitUntil {
      selected.count <= 1
        && window.buttons.matching(
          NSPredicate(format: "label CONTAINS %@", "update")
        ).count > 2
    }
    // The earlier selection shows only if the new results list it.
    let opened = selected.count == 1 ? selected.firstMatch.label : nil
    app.typeKey(.downArrow, modifierFlags: [])
    waitUntil { selected.count == 1 && selected.firstMatch.label != opened }
    let held = try XCTUnwrap(selectedLabel())
    app.typeKey(.downArrow, modifierFlags: [])
    waitUntil { selected.count == 1 && selected.firstMatch.label != held }
    let below = try XCTUnwrap(selectedLabel())
    app.typeKey(.upArrow, modifierFlags: [])
    waitUntil { selected.count == 1 && selected.firstMatch.label == held }
    XCTAssertNotEqual(below, held)
    XCTAssertEqual(search.value as? String, "update")
    app.typeText("s")
    waitUntil { search.value as? String == "updates" }
  }

  // #3576: Shift-Down and Shift-Up (Extend Selection) start selecting from the open message and add
  // the rows below and above, Escape (Clear Selection) ends selecting as Done does, and a focused
  // text field keeps Shift-Down.
  func testExtendAndClearSelection() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let selected = window.buttons.matching(
      NSPredicate(format: "selected == YES AND label CONTAINS %@", ". In "))
    // J twice opens the second message row.
    app.typeKey("j", modifierFlags: [])
    waitUntil { selected.count == 1 }
    let first = selected.firstMatch.label
    app.typeKey("j", modifierFlags: [])
    waitUntil { selected.count == 1 && selected.firstMatch.label != first }
    app.typeKey(.downArrow, modifierFlags: .shift)
    XCTAssertTrue(text("2 Messages Selected", in: window).waitForExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Done"].exists)
    // Shift-Up extends from the row below, so the open message adds nothing and the first row joins.
    app.typeKey(.upArrow, modifierFlags: .shift)
    XCTAssertTrue(text("2 Messages Selected", in: window).exists)
    app.typeKey(.upArrow, modifierFlags: .shift)
    XCTAssertTrue(text("3 Messages Selected", in: window).waitForExistence(timeout: 10))
    // The open Command Palette takes Escape first, and selecting goes on.
    app.typeKey("k", modifierFlags: .command)
    let query = window.textFields["Type a command"]
    XCTAssertTrue(query.waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Done"].exists)
    XCTAssertTrue(text("3 Messages Selected", in: window).exists)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(window.buttons["Select"].waitForExistence(timeout: 10))
    XCTAssertFalse(text("3 Messages Selected", in: window).exists)
    // In the search field, Shift-Down stays with the text and starts no selection of the results.
    let search = window.textFields["Search senders and subjects"]
    search.click()
    waitForFocus(search)
    app.typeText("003")
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    XCTAssertTrue(row("Gmail update 001").waitForNonExistence(timeout: 15))
    XCTAssertTrue(row("update 003").waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Select"].exists)
    waitForFocus(search)
    app.typeKey(.downArrow, modifierFlags: .shift)
    XCTAssertEqual(search.value as? String, "003")
    XCTAssertTrue(window.buttons["Select"].exists)
    XCTAssertFalse(window.buttons["Done"].exists)
  }

  // #2271: @ in an empty body opens Recipient Suggestions under it without a Contacts prompt;
  // Return adds the first to To with a greeting, and one Undo restores the @. #2976: in written
  // text Return inserts the name alone, and a person already in To shows their role.
  func testBodyRecipientShortcut() throws {
    try bodyRecipientShortcut(appearance: "Light")
  }

  func testBodyRecipientShortcutDark() throws {
    try bodyRecipientShortcut(appearance: "Dark")
  }

  private func bodyRecipientShortcut(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    // The body is the window's only text view; it reads its placeholder as a label while empty.
    let body = window.textViews.firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    body.click()
    body.typeText("@")
    // The menu's rows are its accessible elements; the newest correspondent comes first.
    let menu = window.buttons["Jordan Lee, jordan@example.invalid"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(menu.frame.minY, body.frame.minY)
    attach("Body Recipient Shortcut")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(menu.waitForNonExistence(timeout: 10))
    waitUntil { (body.value as? String ?? "").hasPrefix("Hi") }
    let token = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "To: "))
    XCTAssertEqual(token.count, 1)
    attach("Body Recipient Shortcut greeting")
    // The typed caret follows the greeting's empty paragraph.
    app.typeText("Thanks")
    waitUntil { (body.value as? String ?? "").hasSuffix("\n\nThanks") }
    // Undo takes back the typing, then the greeting and the recipient together.
    app.typeKey("z", modifierFlags: .command)
    waitUntil { !(body.value as? String ?? "").hasSuffix("Thanks") }
    app.typeKey("z", modifierFlags: .command)
    waitUntil { body.value as? String == "@" }
    XCTAssertEqual(token.count, 0)
    // #2976: in written text the query becomes the name alone and the person joins To; a person
    // already on the Draft shows their role and is not added again.
    app.typeKey(.delete, modifierFlags: [])
    waitUntil { body.value as? String != "@" }
    app.typeText("Hi team, I will ask @")
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    attach("Body Recipient Shortcut in written text")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(menu.waitForNonExistence(timeout: 10))
    waitUntil { body.value as? String == "Hi team, I will ask Jordan Lee" }
    XCTAssertEqual(token.count, 1)
    attach("Body Recipient Shortcut name in written text")
    app.typeText(" and @")
    let present = window.buttons["Jordan Lee, jordan@example.invalid, in To"]
    XCTAssertTrue(present.waitForExistence(timeout: 10))
    attach("Body Recipient Shortcut role")
    // The role keeps its secondary colour on a row that is not highlighted.
    app.typeKey(.downArrow, modifierFlags: [])
    attach("Body Recipient Shortcut role unhighlighted")
    app.typeKey(.upArrow, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    waitUntil { body.value as? String == "Hi team, I will ask Jordan Lee and Jordan Lee" }
    XCTAssertEqual(token.count, 1)
  }

  // #2800: Account & Devices lists the Mac in hand with Current Device and the account's iPad. In
  // `registration-revocation` the iPad has not reported its kind and shows when it was added; in
  // `registration-enrollment` it approves this Mac and shows when it was last active. Each row reads
  // as one element.
  func testTrustedDevices() throws {
    try trustedDevices(appearance: "Light")
  }

  func testTrustedDevicesDark() throws {
    try trustedDevices(appearance: "Dark")
  }

  private func trustedDevices(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    let reported = environment["UNWIRED_TEST_SCENARIO"] == "registration-enrollment"
    XCTAssertTrue(reported || environment["UNWIRED_TEST_SCENARIO"] == "registration-revocation")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let first = app.windows["Inbox 1"]
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 30))
    first.buttons["Continue"].click()
    first.buttons["Sign in with Google"].click()
    if reported {
      XCTAssertTrue(text("Approve this device", in: first).waitForExistence(timeout: 15))
      first.buttons["Check for Approval"].click()
      XCTAssertTrue(text("Sync is on", in: first).waitForExistence(timeout: 15))
      // Settings opens from a mailbox connected on this Mac.
      first.buttons["Choose Another Google Mailbox"].click()
    } else {
      XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
      let presented = recoveryKey(in: first).value as? String ?? ""
      first.buttons["Choose Another Google Mailbox"].click()
      XCTAssertTrue(text("connected on this device", in: first).waitForExistence(timeout: 15))
      let entry = first.textFields["Last four characters"]
      entry.click()
      entry.typeText(String(presented.suffix(4)))
      first.buttons["Confirm Recovery Key"].click()
    }
    // Settings opens on Account & Devices, the screen the approved frames draw.
    XCTAssertTrue(first.buttons["Settings"].waitForExistence(timeout: 20))
    first.buttons["Settings"].click()
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    let rows = settings.descendants(matching: .any)
    let current = rows.matching(
      NSPredicate(format: "label == %@", "Mac, This device, Current Device, This Mac")
    ).firstMatch
    XCTAssertTrue(current.waitForExistence(timeout: 15))
    // A reported iPad reads its kind before its name.
    let detail = reported ? "Last active " : "Added "
    let other = (reported ? "iPad, iPad, " : "iPad, ") + detail
    XCTAssertTrue(
      rows.matching(NSPredicate(format: "label BEGINSWITH %@", other)).firstMatch
        .waitForExistence(timeout: 15))
    XCTAssertFalse(settings.buttons["Remove iPad"].exists)
    XCTAssertTrue(text("Your devices hold the keys for sync.", in: settings).exists)
    // The rows' parts are read only within each row's own element, and no symbol is an image.
    XCTAssertEqual(settings.images.count, 0)
    for part in ["This device", "This Mac", "Current Device", "iPad"] {
      XCTAssertEqual(rows.matching(NSPredicate(format: "label == %@", part)).count, 0, part)
    }
    XCTAssertEqual(rows.matching(NSPredicate(format: "label BEGINSWITH %@", detail)).count, 0)
    func attach(_ name: String) {
      let capture = XCTAttachment(screenshot: settings.screenshot())
      capture.name = "\(name) (\(appearance))"
      capture.lifetime = .keepAlways
      add(capture)
    }
    attach("Trusted Devices rows")
    // A row opens its device's detail; the Mac in hand offers no Remove there.
    let back = settings.buttons["Back"]
    let title = text("Trusted Devices", in: settings)
    current.click()
    XCTAssertTrue(back.waitForExistence(timeout: 15))
    XCTAssertTrue(title.waitForNonExistence(timeout: 15))
    XCTAssertTrue(text("To remove this Mac, sign out on it.", in: settings).exists)
    XCTAssertFalse(settings.buttons["Remove iPad"].exists)
    attach("Trusted Device detail, Current Device")
    // Command-[ returns to the row that opened it, whose Down Arrow and Space open the next one.
    app.typeKey("[", modifierFlags: .command)
    XCTAssertTrue(title.waitForExistence(timeout: 15))
    app.typeKey(.downArrow, modifierFlags: [])
    attach("Trusted Devices rows, focused")
    app.typeKey(.space, modifierFlags: [])
    XCTAssertTrue(settings.buttons["Remove iPad"].waitForExistence(timeout: 15))
    XCTAssertTrue(
      rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Added, ")).firstMatch.exists)
    if reported {
      XCTAssertTrue(
        rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Last active, ")).firstMatch
          .exists)
    } else {
      XCTAssertTrue(text("appear after it next syncs.", in: settings).exists)
    }
    attach("Trusted Device detail")
    settings.buttons["Remove iPad"].click()
    XCTAssertTrue(settings.sheets.firstMatch.waitForExistence(timeout: 15))
    attach("Trusted Device removal confirmation")
    settings.sheets.firstMatch.buttons["Cancel"].click()
    XCTAssertTrue(settings.sheets.firstMatch.waitForNonExistence(timeout: 15))
    back.click()
    XCTAssertTrue(title.waitForExistence(timeout: 15))
    XCTAssertTrue(back.waitForNonExistence(timeout: 15))
    if reported { return }
    // The detail proposes the replacement Recovery Key, refuses another entry and, once the key
    // is confirmed, closes to Account & Devices without the device. The fixture then lists none.
    let row = settings.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "iPad, "))
      .firstMatch
    row.click()
    XCTAssertTrue(settings.buttons["Remove iPad"].waitForExistence(timeout: 15))
    settings.buttons["Remove iPad"].click()
    XCTAssertTrue(settings.sheets.firstMatch.waitForExistence(timeout: 15))
    settings.sheets.firstMatch.buttons["Remove iPad"].click()
    XCTAssertTrue(recoveryKey(in: settings).waitForExistence(timeout: 15))
    let replaced = recoveryKey(in: settings).value as? String ?? ""
    XCTAssertTrue(back.exists)
    XCTAssertFalse(settings.buttons["Remove iPad"].isEnabled)
    let entry = settings.textFields["Last four characters of the new Recovery Key"]
    entry.click()
    entry.typeText(String(replaced.prefix(4)))
    settings.buttons["Remove iPad"].click()
    XCTAssertTrue(
      text("That does not match the end", in: settings).waitForExistence(timeout: 15))
    attach("Trusted Device new Recovery Key")
    entry.click()
    app.typeKey("a", modifierFlags: .command)
    entry.typeText(String(replaced.suffix(4)))
    settings.buttons["Remove iPad"].click()
    XCTAssertTrue(text("The device was removed.", in: settings).waitForExistence(timeout: 15))
    XCTAssertTrue(back.waitForNonExistence(timeout: 15))
    XCTAssertTrue(text("Account & Devices", in: settings).exists)
    XCTAssertFalse(row.exists)
    attach("Trusted Devices after removal")
  }

  // #2807: Copy and Print… under the Recovery Key; neither confirms it.
  func testRecoveryKeyActions() throws {
    try recoveryKeyActions(appearance: "Light")
  }

  func testRecoveryKeyActionsDark() throws {
    try recoveryKeyActions(appearance: "Dark")
  }

  private func recoveryKeyActions(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-revocation")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let first = app.windows["Inbox 1"]
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: first.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 30))
    first.buttons["Continue"].click()
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    let key = try XCTUnwrap(recoveryKey(in: first).value as? String)
    let pasteboard = NSPasteboard.general
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    first.buttons["Copy"].click()
    XCTAssertTrue(text("Recovery Key copied.", in: first).waitForExistence(timeout: 10))
    // Give the person their pasteboard back before the app quits and clears the key.
    let written = pasteboard.changeCount
    addTeardownBlock {
      guard pasteboard.changeCount == written else { return }
      pasteboard.prepareForNewContents(with: .currentHostOnly)
      pasteboard.writeObjects(saved)
    }
    XCTAssertEqual(pasteboard.string(forType: .string), key)
    XCTAssertEqual(
      pasteboard.types?.contains(.init("org.nspasteboard.ConcealedType")), true)
    attach("Recovery Key copied")
    first.buttons["Print…"].click()
    let panel = first.sheets.firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 20))
    // The panel looks for printers, so the system asks for the local network; decline this run's
    // prompt, which outlives the app.
    let prompt = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter").dialogs
      .containing(
        NSPredicate(
          format: "label CONTAINS %@ OR value CONTAINS %@",
          "“Mock” to find devices on local networks", "“Mock” to find devices on local networks")
      ).firstMatch
    if prompt.waitForExistence(timeout: 10) {
      prompt.buttons.matching(NSPredicate(format: "title BEGINSWITH %@", "Don")).firstMatch.click()
      XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
    }
    attach("Recovery Key print panel")
    panel.buttons["Cancel"].click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 10))
    attach("Recovery Key actions")
    first.buttons["Confirm Recovery Key"].click()
    XCTAssertTrue(
      text("does not match the end of your Recovery Key", in: first).waitForExistence(timeout: 10))
    XCTAssertEqual(recoveryKey(in: first).value as? String, key)
  }

  // #2789: / first in a body block opens the Slash Command Menu's Basic Blocks under it; typing
  // filters them, Down and Return set the block, and one Undo restores the typed query.
  // #2791: Insert and the writing tools follow; Shorten Text runs from the menu.
  // #2999: Translate to… opens the languages, and one translates the whole body.
  func testSlashCommandMenu() throws {
    try slashCommandMenu(appearance: "Light")
  }

  func testSlashCommandMenuDark() throws {
    try slashCommandMenu(appearance: "Dark")
  }

  private func slashCommandMenu(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    turnOnMailAssistance(app)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    let body = window.textViews.firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let style = window.popUpButtons["Text style"]
    body.click()
    body.typeText("Hi")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("/")
    // The menu's rows are its accessible elements, each read with its Markdown marker.
    let text = window.buttons["Text"]
    XCTAssertTrue(text.waitForExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Code Block, ```"].exists)
    XCTAssertGreaterThan(text.frame.minY, body.frame.minY)
    attach("Slash Command Menu")
    app.typeText("he")
    let second = window.buttons["Heading 2, ##"]
    XCTAssertTrue(text.waitForNonExistence(timeout: 10))
    XCTAssertTrue(second.exists)
    attach("Slash Command Menu filtered")
    // Down then Return sets Heading 2 and removes the query, keeping focus in the body.
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(second.waitForNonExistence(timeout: 10))
    waitUntil { body.value as? String == "Hi\n" }
    waitUntil { (style.value as? String) == "Heading 2" }
    app.typeText("Plan")
    waitUntil { body.value as? String == "Hi\nPlan" }
    // Undo takes back the typing, then restores the query as typed, as a paragraph.
    app.typeKey("z", modifierFlags: .command)
    waitUntil { body.value as? String == "Hi\n" }
    app.typeKey("z", modifierFlags: .command)
    waitUntil { body.value as? String == "Hi\n/he" }
    waitUntil { (style.value as? String) == "Body" }
    XCTAssertFalse(window.buttons["Heading 1, #"].exists)
    // Down reaches the Insert rows and the last writing tool, and typing filters them.
    let menu = slashRows(in: app)
    let image = menu["Insert Image…"]
    slashRow(9, image, in: app)
    attach("Slash Command Menu Insert")
    app.typeKey(.downArrow, modifierFlags: [])
    waitUntil { menu["Generate a Draft…"].isSelected }
    attach("Slash Command Menu Insert and Writing tools")
    app.typeText("im")
    XCTAssertTrue(menu["Attach File…"].waitForNonExistence(timeout: 10))
    waitUntil { image.isSelected }
    attach("Slash Command Menu Insert filtered")
    for _ in 0..<3 { app.typeKey(.delete, modifierFlags: []) }
    XCTAssertTrue(image.waitForNonExistence(timeout: 10))
    app.typeKey(.delete, modifierFlags: [])
    slashRow(18, window.buttons["Make More Neutral"], in: app)
    attach("Slash Command Menu Writing tools")
    let shorten = window.buttons["Shorten Text"]
    app.typeText("sho")
    XCTAssertTrue(window.buttons["Make More Neutral"].waitForNonExistence(timeout: 10))
    waitUntil { shorten.isSelected }
    attach("Slash Command Menu Writing tools filtered")
    // Return removes the query and runs the tool as the format bar does.
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(
      self.text("Rewrite · Shorter · On device", in: window).waitForExistence(timeout: 30))
    XCTAssertTrue(rewriteResult(in: window).waitForExistence(timeout: 30))
    // The panel's text views come before the body.
    let kept = NSPredicate(format: "value == %@", "Hi\n/he\n")
    XCTAssertTrue(window.textViews.matching(kept).firstMatch.waitForExistence(timeout: 10))
    attach("Shorten Text from the Slash Command Menu")
    // One Undo restores the query as typed.
    window.buttons["Keep your text and close this suggestion"].click()
    window.buttons["Undo"].click()
    waitUntil { body.value as? String == "Hi\n/he\n/sho" }
    // Translate to… has its own group between the text tools. Return removes the query and opens
    // the languages; Escape there keeps the body.
    body.click()
    app.typeKey(.downArrow, modifierFlags: .command)
    let translate = window.buttons["Translate to…"]
    slashRow(14, translate, in: app)
    attach("Translate to… in the Slash Command Menu")
    app.typeText("tra")
    XCTAssertTrue(shorten.waitForNonExistence(timeout: 10))
    waitUntil { translate.isSelected }
    attach("Translate to… filtered")
    app.typeKey(.return, modifierFlags: [])
    let german = app.menuItems["Translate into German"]
    XCTAssertTrue(german.waitForExistence(timeout: 10))
    // The query and its menu are gone behind the open languages.
    let original = "Hi\n/he\n/sho\n"
    waitUntil { body.value as? String == original }
    XCTAssertFalse(translate.exists)
    attach("Languages from Translate to…")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(german.waitForNonExistence(timeout: 10))
    waitUntil { body.value as? String == original }
    let translation = "Synthetic translation of local mail."
    let replace = window.buttons["Replace your text with this translation"]
    XCTAssertFalse(replace.exists)
    // A language translates the whole body, which the result replaces as one Undo step.
    app.typeText("/tra")
    waitUntil { translate.isSelected }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(german.waitForExistence(timeout: 10))
    german.click()
    XCTAssertTrue(replace.waitForExistence(timeout: 30))
    attach("Translation from Translate to…")
    replace.click()
    waitUntil { body.value as? String == "\(translation)\n" }
    window.buttons["Undo"].click()
    waitUntil { body.value as? String == original }
  }

  // The menu's rows; the format bar's Attach File… and Insert Image… share their labels.
  private func slashRows(in app: XCUIApplication) -> XCUIElementQuery {
    app.windows["Inbox 1"].scrollViews.scrollViews.buttons
  }

  // The selectable result is a native text view holding it as its value.
  private func rewriteResult(in window: XCUIElement) -> XCUIElement {
    window.textViews.matching(
      NSPredicate(format: "value == %@", "Synthetic rewrite of local mail.")
    )
    .firstMatch
  }

  // Types / on a new line and presses Down to the menu's row `index`, which becomes selected.
  private func slashRow(_ index: Int, _ row: XCUIElement, in app: XCUIApplication) {
    app.typeKey(.return, modifierFlags: [])
    app.typeText("/")
    XCTAssertTrue(slashRows(in: app)["Attach File…"].waitForExistence(timeout: 10))
    for _ in 0..<index { app.typeKey(.downArrow, modifierFlags: []) }
    waitUntil { row.isSelected }
  }

  // Writing tools need Mail Assistance Enablement; the mock builds' model is synthetic.
  private func turnOnMailAssistance(_ app: XCUIApplication) {
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertTrue(settings.buttons["Privacy & Data"].waitForExistence(timeout: 15))
    settings.buttons["Privacy & Data"].click()
    settings.switches["Mail Assistance"].click()
    XCTAssertTrue(text("On-device assistance is on.", in: settings).waitForExistence(timeout: 15))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
  }

  // #3424: the Draft editor page's Send is the current composer's Send menu. Remind Me to Send…
  // saves the Draft and keeps the editor open with the reminder's banner, and Remove Reminder
  // removes it.
  func testDraftEditorSendReminder() throws {
    try draftEditorSendReminder(appearance: "Light")
  }

  func testDraftEditorSendReminderDark() throws {
    try draftEditorSendReminder(appearance: "Dark")
  }

  private func draftEditorSendReminder(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    func attach(_ screenshot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(window.webViews.textViews["Message body"].waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Keys for the flat")
    let send = window.buttons["Send"].firstMatch
    send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    // AppKit names the item by its title and subtitle.
    XCTAssertTrue(app.menuItems["Send Now, No Undo"].waitForExistence(timeout: 5))
    attach(XCUIScreen.main.screenshot(), "Page Send menu")
    app.menuItems["Remind Me to Send…"].click()
    let tomorrow = app.menuItems.matching(
      NSPredicate(
        format: "label BEGINSWITH %@ OR title BEGINSWITH %@", "Tomorrow Morning", "Tomorrow Morning"
      )
    ).firstMatch
    XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
    attach(XCUIScreen.main.screenshot(), "Page reminder menu")
    tomorrow.click()
    let banner = text("Reminder for tomorrow,", in: window)
    XCTAssertTrue(banner.waitForExistence(timeout: 15))
    // The reminder saved the Draft and left the editor open.
    XCTAssertTrue(window.webViews.textViews["Message body"].exists)
    attach(window.screenshot(), "Page reminder banner")
    window.buttons["Remove Reminder"].click()
    XCTAssertTrue(banner.waitForNonExistence(timeout: 15))
    attach(window.screenshot(), "Page reminder removed")
  }

  // #3899: in the Draft editor page, Expand moves the Draft into a New Message window, whose
  // Command-W asks Save this Draft?; Save Draft returns the Draft, page body included, to the
  // Inbox window's overlay, after saving the Draft open there.
  func testDraftEditorNewMessageReturn() throws {
    try draftEditorNewMessageReturn(appearance: "Light")
  }

  func testDraftEditorNewMessageReturnDark() throws {
    try draftEditorNewMessageReturn(appearance: "Dark")
  }

  private func draftEditorNewMessageReturn(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    func attach(_ element: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: element.screenshot())
      attachment.name = "#3899 \(appearance) \(name)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Back to the Inbox")
    body.click()
    body.typeText("Returned from its own window")
    waitUntil { body.value as? String == "Returned from its own window" }
    window.buttons["Expand"].click()
    let composer = app.windows["composer-window-1"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    let windowBody = composer.webViews.textViews["Message body"]
    XCTAssertTrue(windowBody.waitForExistence(timeout: 15))
    waitUntil { windowBody.value as? String == "Returned from its own window" }
    XCTAssertTrue(body.waitForNonExistence(timeout: 10))
    // Cancel keeps the window open with its Draft.
    let question = composer.sheets.firstMatch
    composer.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(question.buttons["Save Draft"].waitForExistence(timeout: 10))
    XCTAssertTrue(question.buttons["Discard Draft"].exists)
    attach(composer, "Close the New Message window")
    question.buttons["Cancel"].click()
    XCTAssertTrue(question.waitForNonExistence(timeout: 10))
    XCTAssertTrue(windowBody.exists)
    // Another Draft open in the Inbox window is saved first, page body included, then the
    // returning Draft takes its place. The Window menu brings each window forward, as the larger
    // Inbox window covers the New Message window.
    let windowMenu = app.menuBars.menuBarItems["Window"]
    windowMenu.click()
    windowMenu.menuItems["Inbox 1"].click()
    window.buttons["New Message"].click()
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    subject.click()
    subject.typeText("Kept Draft")
    body.click()
    body.typeText("Kept in Drafts")
    waitUntil { body.value as? String == "Kept in Drafts" }
    // The caret goes to the end of the window's body, where typing resumes after Cancel.
    windowMenu.click()
    windowMenu.menuItems["New Message"].click()
    windowBody.click()
    windowBody.typeKey(.downArrow, modifierFlags: .command)
    composer.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(question.buttons["Save Draft"].waitForExistence(timeout: 10))
    question.buttons["Save Draft"].click()
    let busy = window.sheets.firstMatch
    XCTAssertTrue(busy.buttons["Save Other Draft and Return"].waitForExistence(timeout: 10))
    attach(window, "Inbox window has a Draft open")
    // Cancel there leaves both Drafts in place, and typing goes back to the window's body.
    busy.buttons["Cancel"].click()
    XCTAssertTrue(busy.waitForNonExistence(timeout: 10))
    XCTAssertEqual(body.value as? String, "Kept in Drafts")
    waitForFocus(windowBody)
    app.typeText("!")
    waitUntil { windowBody.value as? String == "Returned from its own window!" }
    composer.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(question.buttons["Save Draft"].waitForExistence(timeout: 10))
    question.buttons["Save Draft"].click()
    XCTAssertTrue(busy.buttons["Save Other Draft and Return"].waitForExistence(timeout: 10))
    busy.buttons["Save Other Draft and Return"].click()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 15))
    waitUntil { body.value as? String == "Returned from its own window!" }
    XCTAssertEqual(window.textFields["Subject"].value as? String, "Back to the Inbox")
    attach(window, "Back in its Inbox window")
    // The other Draft kept its page body: it reopens with it.
    window.buttons["Close"].click()
    XCTAssertTrue(body.waitForNonExistence(timeout: 10))
    showDrafts(window)
    let other = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Kept Draft")
    ).firstMatch
    XCTAssertTrue(other.waitForExistence(timeout: 15))
    other.click()
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    waitUntil { body.value as? String == "Kept in Drafts" }
  }

  // #3878: as the current composer does since #3734, a Draft the Draft editor page opens takes
  // keyboard focus, To until it has a recipient and otherwise the page body once the page is ready,
  // so an addressed Draft is typed in without the pointer. This scenario's
  // synthetic messages carry no From in their full format, so a reply here has no recipient; the
  // addressed Draft is a saved New Message instead.
  func testDraftEditorOpeningFocus() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let to = window.textFields["To"]
    let body = window.webViews.textViews["Message body"]
    let recipient = window.buttons["To: petra@example.invalid"]
    // The format bar appears once the page reports that it is ready for commands.
    let ready = window.popUpButtons["Text style"]
    let opened = {
      XCTAssertTrue(body.waitForExistence(timeout: 30))
      XCTAssertTrue(ready.waitForExistence(timeout: 30))
    }
    // New Message has no recipient, so To takes focus.
    window.buttons["New Message"].click()
    opened()
    waitForFocus(to)
    attach("Draft editor page New Message with To focused")
    typeRecipient(to, "petra@example.invalid, ")
    XCTAssertTrue(recipient.waitForExistence(timeout: 10))
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Opening focus")
    saveOnClose(window)
    // Reopened with its recipient, the Draft takes focus in its page body, so keys typed with no
    // click land there.
    showDrafts(window)
    let draft = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft. "))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 10))
    draft.click()
    opened()
    XCTAssertTrue(recipient.exists)
    waitForFocus(body)
    app.typeText("Typed without the pointer")
    waitUntil { (body.value as? String)?.contains("Typed without the pointer") == true }
    XCTAssertEqual(to.value as? String ?? "", "")
    attach("Draft editor page addressed Draft typed without the pointer")
    saveOnClose(window)
    // Forward has no recipient, so To takes focus; the unchanged Draft closes without asking.
    window.buttons["All Inboxes"].click()
    app.typeKey("j", modifierFlags: [])
    let reply = window.buttons["Reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 30))
    waitUntil { reply.isEnabled }
    app.typeKey("f", modifierFlags: [])
    opened()
    XCTAssertTrue((window.textFields["Subject"].value as? String ?? "").hasPrefix("Fwd: "))
    waitForFocus(to)
    window.buttons["Close"].click()
    XCTAssertTrue(body.waitForNonExistence(timeout: 10))
  }

  // #3010: the Draft editor page opens the same Slash Command Menu under the /'s line; typing
  // filters it, Down and Return set the block as one page edit, one Undo restores the typed query,
  // and Escape closes the menu, keeping the text.
  func testDraftEditorSlashCommandMenu() throws {
    try draftEditorSlashCommandMenu(appearance: "Light")
  }

  func testDraftEditorSlashCommandMenuDark() throws {
    try draftEditorSlashCommandMenu(appearance: "Dark")
  }

  private func draftEditorSlashCommandMenu(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    turnOnMailAssistance(app)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let style = window.popUpButtons["Text style"]
    body.click()
    body.typeText("Hi")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("/")
    let slash = webText("/", in: window)
    XCTAssertTrue(slash.waitForExistence(timeout: 10))
    // The menu's rows are its accessible elements, each read with its Markdown marker, and it
    // hangs under the /'s line, starting right of the /.
    let text = window.buttons["Text"]
    XCTAssertTrue(text.waitForExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Code Block, ```"].exists)
    XCTAssertGreaterThanOrEqual(text.frame.minY, slash.frame.maxY)
    XCTAssertGreaterThan(text.frame.minX, slash.frame.minX)
    attach("Draft editor page Slash Command Menu")
    app.typeText("he")
    let second = window.buttons["Heading 2, ##"]
    XCTAssertTrue(text.waitForNonExistence(timeout: 10))
    XCTAssertTrue(second.exists)
    attach("Draft editor page Slash Command Menu filtered")
    // Down then Return sets Heading 2 and removes the query, keeping focus in the body.
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(second.waitForNonExistence(timeout: 10))
    XCTAssertTrue(webText("/he", in: window).waitForNonExistence(timeout: 10))
    waitUntil { (style.value as? String) == "Heading 2" }
    app.typeText("Plan")
    XCTAssertTrue(webText("Plan", in: window).waitForExistence(timeout: 10))
    attach("Heading 2 from the Draft editor page Slash Command Menu")
    // Undo takes back the typing, then restores the query as typed, as a paragraph, without
    // opening the menu.
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(webText("Plan", in: window).waitForNonExistence(timeout: 10))
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(webText("/he", in: window).waitForExistence(timeout: 10))
    waitUntil { (style.value as? String) == "Body" }
    XCTAssertFalse(window.buttons["Heading 1, #"].exists)
    // Escape closes a menu typed again, keeping its text, and typing on does not reopen it.
    app.typeKey(.return, modifierFlags: [])
    app.typeText("/")
    XCTAssertTrue(text.waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(text.waitForNonExistence(timeout: 10))
    app.typeText("h")
    XCTAssertTrue(webText("/h", in: window).waitForExistence(timeout: 10))
    XCTAssertFalse(window.buttons["Heading 1, #"].exists)
    // #2791: a writing tool removes the query, and runs once the page made that edit.
    app.typeKey(.return, modifierFlags: [])
    app.typeText("/sho")
    waitUntil { window.buttons["Shorten Text"].isSelected }
    attach("Draft editor page Slash Command Menu Writing tools filtered")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(rewriteResult(in: window).waitForExistence(timeout: 30))
    XCTAssertFalse(webText("/sho", in: window).exists)
    attach("Shorten Text from the Draft editor page Slash Command Menu")
    // #2999: Translate to… opens the languages once the page removed the query.
    window.buttons["Keep your text and close this suggestion"].click()
    body.click()
    app.typeKey(.downArrow, modifierFlags: .command)
    app.typeText("/tra")
    waitUntil { window.buttons["Translate to…"].isSelected }
    app.typeKey(.return, modifierFlags: [])
    let german = app.menuItems["Translate into German"]
    XCTAssertTrue(german.waitForExistence(timeout: 10))
    XCTAssertFalse(webText("/tra", in: window).exists)
    german.click()
    let replace = window.buttons["Replace your text with this translation"]
    XCTAssertTrue(replace.waitForExistence(timeout: 30))
    attach("Translation from the Draft editor page Slash Command Menu")
    replace.click()
    XCTAssertTrue(
      webText("Synthetic translation of local mail.", in: window).waitForExistence(timeout: 10))
    XCTAssertFalse(webText("Hi", in: window).exists)
  }

  // #3451: @ in the Draft editor page's empty body opens Recipient Suggestions under it; Return
  // makes the greeting one page edit and adds the person to To, one Undo restores the @ and
  // removes them, and Redo applies both again.
  func testDraftEditorBodyRecipientShortcut() throws {
    try draftEditorBodyRecipientShortcut(appearance: "Light")
  }

  func testDraftEditorBodyRecipientShortcutDark() throws {
    try draftEditorBodyRecipientShortcut(appearance: "Dark")
  }

  private func draftEditorBodyRecipientShortcut(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    body.click()
    body.typeText("@")
    let at = webText("@", in: window)
    XCTAssertTrue(at.waitForExistence(timeout: 10))
    // The menu's rows are its accessible elements, each read as name and address; the first is
    // the newest correspondent, and the menu hangs under the @.
    let row = window.buttons.matching(
      NSPredicate(format: "label MATCHES %@", "[^.,]+, [^ ,]+@example\\.invalid")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    let label = row.label
    let given = try XCTUnwrap(label.split(separator: " ").first)
    XCTAssertGreaterThanOrEqual(row.frame.minY, at.frame.maxY)
    attach("Draft editor page Body Recipient Shortcut")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(window.buttons[label].waitForNonExistence(timeout: 10))
    let greeting = webText("Hi \(given)", in: window)
    XCTAssertTrue(greeting.waitForExistence(timeout: 10))
    let token = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "To: "))
    waitUntil { token.count == 1 }
    attach("Draft editor page Body Recipient Shortcut greeting")
    // One Undo restores the @ and removes the person; Redo applies both again.
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(greeting.waitForNonExistence(timeout: 10))
    XCTAssertTrue(at.waitForExistence(timeout: 10))
    waitUntil { token.count == 0 }
    XCTAssertFalse(window.buttons[label].exists)
    app.typeKey("z", modifierFlags: [.command, .shift])
    XCTAssertTrue(greeting.waitForExistence(timeout: 10))
    waitUntil { token.count == 1 }
  }

  // #2597: Outdent and Indent follow the list buttons; Format › Increase Indent (Command-]) and
  // Decrease Indent (Command-[) and Tab and Shift-Tab nest the item three levels deep, Indent
  // switches off at the third, and each change is one Undo step.
  func testListIndent() throws {
    try listIndent(appearance: "Light")
  }

  func testListIndentDark() throws {
    try listIndent(appearance: "Dark")
  }

  private func listIndent(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    let body = window.textViews.firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    body.click()
    body.typeText("Plan")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("Seats")
    app.typeKey("a", modifierFlags: .command)
    window.buttons["Bulleted List"].click()
    app.typeKey(.rightArrow, modifierFlags: [])
    let nesting = "\u{2003}\u{2002}"
    func shows(_ levels: Int) {
      waitUntil {
        body.value as? String == "• Plan\n\(String(repeating: nesting, count: levels))• Seats"
      }
    }
    shows(0)
    let outdent = window.buttons["Outdent"]
    let indent = window.buttons["Indent"]
    XCTAssertFalse(outdent.isEnabled)
    XCTAssertTrue(indent.isEnabled)
    let format = app.menuBars.menuBarItems["Format"]
    func menuItem(_ title: String) -> XCUIElement { format.menuItems[title] }
    app.typeKey("]", modifierFlags: .command)
    shows(1)
    XCTAssertTrue(outdent.isEnabled)
    attach("List Indent")
    format.click()
    menuItem("Increase Indent").click()
    shows(2)
    XCTAssertFalse(indent.isEnabled)
    format.click()
    XCTAssertFalse(menuItem("Increase Indent").isEnabled)
    XCTAssertTrue(menuItem("Decrease Indent").isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    attach("List Indent third level")
    // One Undo takes back one level; Shift-Tab and Tab outdent and indent; Command-[ outdents.
    app.typeKey("z", modifierFlags: .command)
    shows(1)
    app.typeKey(.tab, modifierFlags: .shift)
    shows(0)
    app.typeKey(.tab, modifierFlags: [])
    shows(1)
    app.typeKey("[", modifierFlags: .command)
    shows(0)
  }

  // #3438: a mailto: link opens a new Inbox window of the Startup Profile, whose New Message holds
  // the link's recipients, subject and body; the window already open keeps its own state.
  func testMailLink() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    app.open(
      try XCTUnwrap(
        URL(
          string:
            "mailto:maya@example.invalid?cc=ana@example.invalid&subject=Garden%20plan&body=See%20you%20soon"
            + "&from=other@example.invalid")))
    let linked = app.windows["Inbox 2"]
    XCTAssertTrue(linked.waitForExistence(timeout: 30))
    XCTAssertTrue(linked.buttons["Undo"].waitForExistence(timeout: 60))
    let subject = linked.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 15))
    XCTAssertEqual(subject.value as? String, "Garden plan")
    XCTAssertEqual(linked.textViews.firstMatch.value as? String, "See you soon")
    func token(_ role: String, _ address: String) -> XCUIElement {
      linked.buttons.matching(
        NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "\(role): ", address)
      )
      .firstMatch
    }
    XCTAssertTrue(token("To", "maya@example.invalid").exists)
    XCTAssertTrue(token("Cc", "ana@example.invalid").exists)
    // The link's from is ignored: the Startup Profile's Default Sending Identity sends it.
    let from = linked.popUpButtons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send from"))
      .firstMatch
    XCTAssertEqual(from.label, "Send from casey@example.invalid")
    let attachment = XCTAttachment(screenshot: linked.screenshot())
    attachment.name = "Mail link New Message"
    attachment.lifetime = .keepAlways
    add(attachment)
    // The window already open shows its Inbox, with no composer.
    XCTAssertTrue(window.buttons["New Message"].exists)
    XCTAssertFalse(window.textFields["Subject"].exists)
    // A link that launches the application arrives too.
    app.terminate()
    app.open(try XCTUnwrap(URL(string: "mailto:lee@example.invalid?subject=Cold%20start")))
    XCTAssertTrue(
      app.textFields.matching(NSPredicate(format: "value == %@", "Cold start")).firstMatch
        .waitForExistence(timeout: 60))
  }

  // #3987: the composer's Templates menu ends with Manage Templates…, which opens Settings ›
  // Templates and leaves the Draft open. The capture is judged against the Templates menu
  // frames, 89:34026 and 89:35331.
  func testManageTemplates() throws {
    try manageTemplates(appearance: "Light")
  }

  func testManageTemplatesDark() throws {
    try manageTemplates(appearance: "Dark")
  }

  private func manageTemplates(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSignIn(window)
    window.buttons["New Message"].click()
    let subject = window.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    let templates = window.menuButtons["Templates"]
    let sheet = window.sheets.firstMatch
    // The frames' three templates, each saved from the Draft's subject at the time.
    for (name, text) in [
      ("Lease confirmation", "Lease signing on Thursday"),
      ("Out of office", "Away until 27 October"),
      ("Shipping address", ""),
    ] {
      subject.click()
      subject.typeKey("a", modifierFlags: .command)
      subject.typeKey(.delete, modifierFlags: [])
      if !text.isEmpty { subject.typeText(text) }
      templates.click()
      app.menuItems["New Template from This Message…"].click()
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      sheet.textFields.firstMatch.typeText(name)
      sheet.buttons["Save Template"].click()
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    }
    let shipping = app.menuItems.matching(
      NSPredicate(format: "title BEGINSWITH %@", "Shipping address")
    )
    .firstMatch
    // The composer reads its templates again after a save; a menu opened before that ends shows
    // the earlier list.
    templates.click()
    if !shipping.waitForExistence(timeout: 5) {
      app.typeKey(.escape, modifierFlags: [])
      templates.click()
      XCTAssertTrue(shipping.waitForExistence(timeout: 10))
    }
    let manage = app.menuItems["Manage Templates…"]
    XCTAssertTrue(manage.exists)
    // The menu is its own window, so the screen holds it.
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Templates menu (\(appearance))"
    shot.lifetime = .keepAlways
    add(shot)
    manage.click()
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertTrue(text("Edit “Lease confirmation”", in: settings).waitForExistence(timeout: 15))
    // The Draft stays open in the Inbox window.
    XCTAssertTrue(subject.exists)
  }

  // #3739: Settings › Templates starts three templates by name, writes the M1 frame's Pilot
  // follow-up with a variable from Insert Variable, saves it and asks before leaving a change.
  // The captures are named after the #1714 frames.
  func testTemplateSettings() throws {
    try templateSettings(appearance: "Light")
  }

  func testTemplateSettingsDark() throws {
    try templateSettings(appearance: "Dark")
  }

  private func templateSettings(appearance: String) throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    performanceSignIn(app.windows["Inbox 1"])
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    func attach(_ name: String, _ screenshot: XCUIScreenshot? = nil) {
      let attachment = XCTAttachment(screenshot: screenshot ?? settings.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    settings.buttons["Templates"].click()
    XCTAssertTrue(text("No templates", in: settings).waitForExistence(timeout: 15))
    attach("No templates")
    let sheet = settings.sheets.firstMatch
    for name in ["Lease follow-up", "Pilot follow-up", "Out of office"] {
      settings.buttons["New Template"].firstMatch.click()
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      if name == "Lease follow-up" { attach("New Template") }
      sheet.textFields.firstMatch.typeText(name)
      sheet.buttons["Save Template"].click()
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
      XCTAssertTrue(text("Edit “\(name)”", in: settings).waitForExistence(timeout: 15))
    }
    settings.buttons["Pilot follow-up"].click()
    XCTAssertTrue(text("Edit “Pilot follow-up”", in: settings).waitForExistence(timeout: 15))
    let subject = settings.textFields["Subject"]
    subject.click()
    subject.typeText("Next steps for the Northwind pilot")
    // A multiline text input's label is on its wrapper, around an unlabelled text view.
    let body = settings.otherElements["Body of Pilot follow-up"].textViews.firstMatch
    body.click()
    body.typeText(
      "Hi {First Name},\nThanks for your time. We can start the Northwind pilot on {Start date}"
        + " with 20 seats.\nBest, ")
    let insert = settings.menuButtons["Insert Variable"]
    insert.click()
    let myName = app.menuItems["My Name"]
    XCTAssertTrue(myName.waitForExistence(timeout: 5))
    attach("M1 Insert Variable", XCUIScreen.main.screenshot())
    myName.click()
    waitUntil { (body.value as? String)?.hasSuffix("Best, {My Name}") == true }
    // Leaving for another page asks first; Cancel stays with the change, then Save Template stores it.
    settings.buttons["Signatures"].click()
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    XCTAssertTrue(sheet.buttons["Don’t Save"].exists)
    attach("Save changes question")
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    settings.buttons["Save Template"].click()
    settings.buttons["Lease follow-up"].click()
    XCTAssertTrue(text("Edit “Lease follow-up”", in: settings).waitForExistence(timeout: 15))
    XCTAssertFalse(sheet.exists)
    settings.buttons["Pilot follow-up"].click()
    XCTAssertTrue(text("Edit “Pilot follow-up”", in: settings).waitForExistence(timeout: 15))
    XCTAssertEqual(subject.value as? String, "Next steps for the Northwind pilot")
    attach("M1 Templates")
    // Quit asks about a change too, and Don't Save lets it finish.
    subject.click()
    subject.typeText(" today")
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    sheet.buttons["Don’t Save"].click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 30))
  }

  // #3802: Settings › Accounts lists each Mail Profile's accounts under its name and colors one
  // from its pop-up's AppKit menu; that account's unread dots then take the Color. #3891: a drag
  // reorders a Profile's accounts and Use Standard Order returns them.
  func testConnectionColors() throws {
    try connectionColors(appearance: "Light")
  }

  func testConnectionColorsDark() throws {
    try connectionColors(appearance: "Dark")
  }

  private func connectionColors(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String, _ screenshot: XCUIScreenshot) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    let rows = settings.descendants(matching: .any)
    func row(_ label: String) -> XCUIElement {
      rows.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
    // One Profile's card of two rows: a hairline along its top and none above its last row.
    settings.buttons["Accounts"].click()
    XCTAssertTrue(row("Gmail, other@example.invalid, No color").waitForExistence(timeout: 15))
    XCTAssertTrue(row("Microsoft, casey@example.invalid, No color").exists)
    XCTAssertFalse(text("Work", in: settings).exists)
    attach("M1 Accounts, one Profile", settings.screenshot())
    // #3891: Microsoft, added first, dragged onto Gmail's place moves below it, here and in the
    // sidebar.
    let gmail = row("Gmail, other@example.invalid, No color")
    let microsoft = row("Microsoft, casey@example.invalid, No color")
    let gmailInbox = window.buttons["Inbox. In other@example.invalid"]
    let microsoftInbox = window.buttons["Inbox. In casey@example.invalid"]
    func gmailFirst() -> Bool {
      gmail.frame.minY < microsoft.frame.minY && gmailInbox.frame.minY < microsoftInbox.frame.minY
    }
    func microsoftFirst() -> Bool {
      microsoft.frame.minY < gmail.frame.minY && microsoftInbox.frame.minY < gmailInbox.frame.minY
    }
    XCTAssertTrue(microsoftFirst())
    let standard = settings.buttons["Use Standard Order"]
    XCTAssertTrue(standard.isEnabled)
    microsoft.click(forDuration: 0.2, thenDragTo: gmail)
    waitUntil { gmailFirst() && standard.isEnabled }
    attach("M1 Accounts, reordered", settings.screenshot())
    // The mock session refuses the standard order once: the order stays, and a toast offers Try Again.
    standard.click()
    XCTAssertTrue(row("The accounts couldn’t be reordered").waitForExistence(timeout: 15))
    XCTAssertTrue(gmailFirst())
    attach("M2 Order, save failed", settings.screenshot())
    settings.buttons["Try Again"].click()
    waitUntil { microsoftFirst() }
    // The Microsoft mailbox moves to a Work Profile, so the page lists two Profiles.
    settings.buttons["Profiles"].click()
    settings.buttons["Add Profile…"].click()
    let sheet = settings.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    sheet.textFields.firstMatch.click()
    sheet.typeText("Work")
    sheet.buttons["Create"].click()
    XCTAssertTrue(settings.buttons["Work"].waitForExistence(timeout: 15))
    settings.buttons["Primary Profile"].click()
    let profile = settings.popUpButtons["Profile for casey@example.invalid"]
    XCTAssertTrue(profile.waitForExistence(timeout: 15))
    profile.click()
    app.menuItems["Work"].click()
    XCTAssertTrue(profile.waitForNonExistence(timeout: 30))
    settings.buttons["Accounts"].click()
    XCTAssertTrue(row("Gmail, other@example.invalid, No color").waitForExistence(timeout: 15))
    XCTAssertTrue(row("Microsoft, casey@example.invalid, No color").exists)
    XCTAssertTrue(text("Primary Profile", in: settings).exists)
    XCTAssertTrue(text("Work", in: settings).exists)
    attach("M1 Accounts", settings.screenshot())
    let color = settings.popUpButtons["Color for other@example.invalid"]
    XCTAssertEqual(color.value as? String, "No color")
    color.click()
    XCTAssertTrue(app.menuItems["Blue"].waitForExistence(timeout: 5))
    app.menuItems["Blue"].click()
    waitUntil { color.value as? String == "Blue" }
    XCTAssertTrue(row("Gmail, other@example.invalid, Blue").waitForExistence(timeout: 15))
    color.click()
    XCTAssertTrue(app.menuItems["Teal"].waitForExistence(timeout: 5))
    // The menu's own element has an empty frame, so the screen is captured.
    attach("M1 Color menu", XCUIScreen.main.screenshot())
    app.menuItems["Teal"].click()
    // The mock session refuses this save once: Gmail stays Blue, and the M2 toast offers Try Again.
    XCTAssertTrue(
      row("Couldn’t save Teal. other@example.invalid stays Blue.").waitForExistence(timeout: 15))
    XCTAssertEqual(color.value as? String, "Blue")
    attach("M2 Color, save failed", settings.screenshot())
    settings.buttons["Try Again"].click()
    waitUntil { color.value as? String == "Teal" }
    XCTAssertTrue(row("Gmail, other@example.invalid, Teal").waitForExistence(timeout: 15))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    // The Gmail mailbox's unread rows now carry a Teal dot.
    XCTAssertTrue(window.buttons["Inbox. In other@example.invalid"].waitForExistence(timeout: 15))
    attach("Teal unread dots", window.screenshot())
  }

  // #3366: a New Message starts with its From identity's signature, which From changes swap,
  // remove or, once edited, offer to replace. The captures are named after the #850 frames.
  func testComposerSignature() throws {
    try composerSignature(appearance: "Light")
  }

  func testComposerSignatureDark() throws {
    try composerSignature(appearance: "Dark")
  }

  private func composerSignature(appearance: String) throws {
    continueAfterFailure = false
    // Typing into two text views and visiting Settings twice outlasts the 2-minute default under load.
    executionTimeAllowance = 600
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    // The #850 frames draw the New Message window, so the captures come from it.
    var composer = window
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: composer.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    // A multiline text input's label is on its wrapper, around an unlabelled text view.
    func textView(_ root: XCUIElement, _ label: String) -> XCUIElement {
      root.otherElements[label].textViews.firstMatch
    }
    let casey = "casey@example.invalid"
    let other = "other@example.invalid"
    // Settings › Signatures stores a signature once its editor is left, here by closing Settings.
    func sign(_ address: String, _ signature: String) {
      app.typeKey(",", modifierFlags: .command)
      let settings = app.windows["settings-window"]
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.buttons["Signatures"].click()
      let row = settings.buttons[address]
      XCTAssertTrue(row.waitForExistence(timeout: 15))
      row.click()
      let editor = textView(settings, "Signature for \(address)")
      XCTAssertTrue(editor.waitForExistence(timeout: 15))
      editor.click()
      editor.typeText(signature)
      app.typeKey("w", modifierFlags: .command)
      XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    }
    sign(casey, "Casey Lee\n+420 601 234 567")
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    window.buttons["Expand"].click()
    composer = app.windows["composer-window-1"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    let body = composer.textViews.firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    body.click()
    body.typeText("Hi Maya,")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("Thursday at 6 pm works for me.")
    let from = composer.popUpButtons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Send from")
    )
    .firstMatch
    func send(from address: String) {
      from.click()
      let item = app.menuItems[address]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      item.click()
      waitUntil { from.label == "Send from \(address)" }
    }
    // The signature by its text; VoiceOver reads its label on the text view itself.
    func signature(_ text: String) -> XCUIElement {
      composer.textViews.matching(NSPredicate(format: "value BEGINSWITH %@", text)).firstMatch
    }
    let caseySignature = signature("Casey Lee")
    XCTAssertTrue(caseySignature.waitForExistence(timeout: 15))
    XCTAssertEqual(caseySignature.label, "Signature for \(casey)")
    attach("S1 Signature inserted")
    let signedFrame = caseySignature.frame
    // S4: an identity without a signature shows none; one Undo restores From and the signature.
    send(from: other)
    XCTAssertTrue(caseySignature.waitForNonExistence(timeout: 10))
    attach("S4 Identity without signature")
    app.typeKey("z", modifierFlags: .command)
    waitUntil { from.label == "Send from \(casey)" }
    XCTAssertTrue(caseySignature.waitForExistence(timeout: 10))
    // S2: the identity's own signature replaces an unedited one.
    sign(other, "Other Person")
    send(from: other)
    XCTAssertTrue(signature("Other Person").waitForExistence(timeout: 10))
    attach("S2 From changed, signature swapped")
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(caseySignature.waitForExistence(timeout: 10))
    // The restored two-line signature takes its full height again, not the one-line swap's.
    waitUntil { caseySignature.frame == signedFrame }
    // Tab moves from the body into the signature and Shift-Tab returns; Down Arrow from the body's
    // last line moves into it too.
    body.click()
    app.typeKey("\t", modifierFlags: [])
    waitForFocus(caseySignature)
    app.typeKey("\t", modifierFlags: .shift)
    waitForFocus(body)
    XCTAssertEqual(body.value as? String, "Hi Maya,\nThursday at 6 pm works for me.")
    app.typeKey(.upArrow, modifierFlags: .command)
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.downArrow, modifierFlags: [])
    waitForFocus(caseySignature)
    // S3: an edited signature stays through a From change, and the banner offers the identity's.
    app.typeKey(.upArrow, modifierFlags: .command)
    app.typeKey(.rightArrow, modifierFlags: .command)
    app.typeText(" · away until 2 December")
    let edited = signature("Casey Lee · away until 2 December")
    XCTAssertTrue(edited.waitForExistence(timeout: 10))
    waitUntil { edited.label == "Edited signature" }
    send(from: other)
    let replace = composer.buttons["Replace Signature"]
    XCTAssertTrue(replace.waitForExistence(timeout: 10))
    XCTAssertTrue(composer.buttons["Keep Edited Signature"].exists)
    attach("S3 Edited signature kept")
    composer.buttons["Keep Edited Signature"].click()
    XCTAssertTrue(replace.waitForNonExistence(timeout: 10))
    XCTAssertTrue(edited.exists)
    // Settings › Signatures › Delete empties a saved signature taller than the editor's minimum
    // and shrinks the editor back to it.
    let settings = app.windows["settings-window"]
    let editor = textView(settings, "Signature for \(casey)")
    func openSignature() {
      app.typeKey(",", modifierFlags: .command)
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.buttons["Signatures"].click()
      settings.buttons[casey].click()
      XCTAssertTrue(editor.waitForExistence(timeout: 15))
    }
    openSignature()
    waitUntil { editor.value as? String == "Casey Lee\n+420 601 234 567" }
    let minimumHeight = editor.frame.height
    editor.click()
    app.typeKey(.downArrow, modifierFlags: .command)
    editor.typeText("\nNorthwind Traders\nPrague")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    openSignature()
    waitUntil { (editor.value as? String)?.hasSuffix("Prague") == true }
    XCTAssertGreaterThan(editor.frame.height, minimumHeight)
    settings.buttons["Delete"].click()
    waitUntil { editor.value as? String == "" }
    waitUntil { editor.frame.height == minimumHeight }
  }

  // #3916: the Draft editor page starts a New Message with its From identity's signature after the
  // page body, as the current composer does. The captures are named after the #850 frames, which
  // draw the New Message window.
  func testDraftEditorSignature() throws {
    try draftEditorSignature(appearance: "Light")
  }

  func testDraftEditorSignatureDark() throws {
    try draftEditorSignature(appearance: "Dark")
  }

  private func draftEditorSignature(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    // Settings › Signatures gives the sending identity a signature, stored once Settings closes.
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Signatures"].click()
    let row = settings.buttons.matching(
      NSPredicate(format: "label ENDSWITH %@ AND value == %@", "@example.invalid", "None")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    let address = row.label
    row.click()
    let editor = settings.otherElements["Signature for \(address)"].textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 15))
    editor.click()
    editor.typeText("Pat Example")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))

    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    window.buttons["Expand"].click()
    let composer = app.windows["composer-window-1"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: composer.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let body = composer.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 30))
    let signature = composer.textViews.matching(
      NSPredicate(format: "value BEGINSWITH %@", "Pat Example")
    ).firstMatch
    XCTAssertTrue(signature.waitForExistence(timeout: 15))
    XCTAssertEqual(signature.label, "Signature for \(address)")
    body.click()
    body.typeText("Hi Maya,")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("Thursday at 6 pm works for me.")
    // The caption follows the page body's last line as the S1 frame draws it: 14pt below the
    // line's 22pt box, with the signature's first line 18pt below the caption's top. The caption is
    // not an accessibility element, so the gap runs from the line's text (2pt inside its box) to the
    // signature's text view, whose frame starts 3pt above its first line: 2 + 14 + 18 - 3.
    let line = webText("Thursday at 6 pm", in: composer)
    XCTAssertTrue(line.waitForExistence(timeout: 10))
    let gap = { signature.frame.minY - line.frame.maxY }
    let placed = NSPredicate { _, _ in abs(gap() - 31) <= 2 }
    _ = XCTWaiter.wait(
      for: [XCTNSPredicateExpectation(predicate: placed, object: nil)], timeout: 15)
    XCTAssertEqual(gap(), 31, accuracy: 2, "line \(line.frame), signature \(signature.frame)")
    attach("S1 Signature inserted")
    // Shift-Tab in the signature returns to the page body, and so does Up Arrow from anywhere in
    // its first row.
    signature.click()
    waitForFocus(signature)
    app.typeKey("\t", modifierFlags: .shift)
    waitForFocus(body)
    signature.click()
    waitForFocus(signature)
    app.typeKey(.rightArrow, modifierFlags: .command)
    app.typeKey(.upArrow, modifierFlags: [])
    waitForFocus(body)
    // An edit makes it the Draft's own, under the Edited signature caption.
    signature.click()
    app.typeKey(.rightArrow, modifierFlags: .command)
    app.typeText(" · away until 2 December")
    waitUntil { signature.label == "Edited signature" }
    attach("S1 Edited signature")
    // Command-Z in the signature changes nothing: the Mac keeps no text field Undo.
    app.typeKey("z", modifierFlags: .command)
    XCTAssertEqual(signature.value as? String, "Pat Example · away until 2 December")
    // From its second row Up Arrow stays in the signature, taking the caret up a row.
    app.typeKey(.return, modifierFlags: [])
    app.typeText("Mobile")
    app.typeKey(.upArrow, modifierFlags: [])
    app.typeKey(.rightArrow, modifierFlags: .command)
    app.typeText("!")
    waitUntil { signature.value as? String == "Pat Example · away until 2 December!\nMobile" }
    // With a selection from its start into the second row, Up Arrow stays in the signature too.
    app.typeKey("a", modifierFlags: .command)
    app.typeKey(.upArrow, modifierFlags: [])
    app.typeKey(.rightArrow, modifierFlags: .command)
    app.typeText("?")
    waitUntil { signature.value as? String == "Pat Example · away until 2 December!?\nMobile" }
    app.typeKey(.upArrow, modifierFlags: [])
    waitForFocus(body)
    XCTAssertEqual(app.state, .runningForeground)
  }

  // #3261: the Draft editor page nests list items as the current composer does: the format bar,
  // Format › Increase Indent and Decrease Indent, and Tab and Shift-Tab, one Undo step each.
  func testDraftEditorListIndent() throws {
    try draftEditorListIndent(appearance: "Light")
  }

  func testDraftEditorListIndentDark() throws {
    try draftEditorListIndent(appearance: "Dark")
  }

  private func draftEditorListIndent(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    body.click()
    body.typeText("Plan")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("Seats")
    XCTAssertTrue(webText("Seats", in: window).waitForExistence(timeout: 10))
    let outdent = window.buttons["Outdent"]
    let indent = window.buttons["Indent"]
    XCTAssertFalse(outdent.isEnabled)
    XCTAssertFalse(indent.isEnabled)
    window.buttons["Bulleted List"].click()
    // Which of them the page allows, and how far the item's text has moved in.
    func level(_ outdents: Bool, _ indents: Bool) {
      waitUntil { outdent.isEnabled == outdents && indent.isEnabled == indents }
    }
    func left() -> CGFloat { webText("Seats", in: window).frame.minX }
    level(false, true)
    let first = left()
    body.click()
    app.typeKey(.downArrow, modifierFlags: .command)
    let format = app.menuBars.menuBarItems["Format"]
    app.typeKey("]", modifierFlags: .command)
    level(true, true)
    XCTAssertGreaterThan(left(), first)
    attach("Draft editor page List Indent")
    format.click()
    format.menuItems["Increase Indent"].click()
    level(true, false)
    format.click()
    XCTAssertFalse(format.menuItems["Increase Indent"].isEnabled)
    XCTAssertTrue(format.menuItems["Decrease Indent"].isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    attach("Draft editor page List Indent third level")
    // One Undo takes back one level; Shift-Tab and Tab outdent and indent; Command-[ outdents.
    app.typeKey("z", modifierFlags: .command)
    level(true, true)
    app.typeKey(.tab, modifierFlags: .shift)
    level(false, true)
    XCTAssertEqual(left(), first, accuracy: 1)
    app.typeKey(.tab, modifierFlags: [])
    level(true, true)
    app.typeKey("[", modifierFlags: .command)
    level(false, true)
    indent.click()
    level(true, true)
  }

  // #2350: Send stays unavailable until the Draft has a complete recipient, and To says why.
  func testSendBlockedReason() throws {
    try sendBlockedReason(appearance: "Light")
  }

  func testSendBlockedReasonDark() throws {
    try sendBlockedReason(appearance: "Dark")
  }

  private func sendBlockedReason(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let send = window.buttons["Send"].firstMatch
    XCTAssertTrue(text("Add a recipient to send.", in: window).waitForExistence(timeout: 10))
    XCTAssertFalse(send.isEnabled)
    attach("Send blocked without a recipient")
    let to = window.textFields["To"]
    typeRecipient(to, "not an address")
    window.textFields["Subject"].click()
    XCTAssertTrue(
      text("“not an address” is not a complete address. Correct it to send.", in: window)
        .waitForExistence(timeout: 10))
    XCTAssertFalse(send.isEnabled)
    attach("Send blocked by an incomplete address")
    to.click()
    window.typeKey("a", modifierFlags: .command)
    window.typeKey(.delete, modifierFlags: [])
    to.typeText("jordan@example.invalid")
    // The address's contact suggestion covers Subject; Return accepts it.
    window.typeKey(.return, modifierFlags: [])
    waitUntil { send.isEnabled }
    XCTAssertFalse(text("not a complete address", in: window).exists)
  }

  // #3732: Control-clicking a Recent suggestion offers Don’t Suggest This Address and Copy Address;
  // hiding it leaves To focused with its text, so typing continues the entry.
  func testDontSuggestAddress() throws {
    try dontSuggestAddress(appearance: "Light")
  }

  func testDontSuggestAddressDark() throws {
    try dontSuggestAddress(appearance: "Dark")
  }

  private func dontSuggestAddress(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ screenshot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let to = window.textFields["To"]
    typeRecipient(to, "jo")
    let row = window.buttons["Jordan Lee, jordan@example.invalid"]
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    let hide = app.menuItems["Don’t Suggest This Address"]
    XCTAssertTrue(hide.waitForExistence(timeout: 5))
    XCTAssertTrue(app.menuItems["Copy Address"].exists)
    // The menu is its own window, so the screen holds it.
    attach(XCUIScreen.main.screenshot(), "Don’t Suggest This Address menu")
    hide.click()
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    XCTAssertEqual(to.value as? String, "jo")
    app.typeText("r")
    waitUntil { to.value as? String == "jor" }
    attach(window.screenshot(), "Don’t Suggest This Address hidden")
  }

  // #3779: Control-clicking a recipient token offers Remove “domain” Recipients…; its sheet lists
  // every address at that domain, Remove takes them out of every field, and Undo restores them.
  func testRemoveDomainRecipients() throws {
    try removeDomainRecipients(appearance: "Light")
  }

  func testRemoveDomainRecipientsDark() throws {
    try removeDomainRecipients(appearance: "Dark")
  }

  private func removeDomainRecipients(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ screenshot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    typeRecipient(window.textFields["To"], "petra@example.invalid, ")
    window.buttons["Show Cc and Bcc"].click()
    let cc = window.textFields["Cc"]
    XCTAssertTrue(cc.waitForExistence(timeout: 10))
    cc.click()
    cc.typeText("anna@kestrel.studio, milan@kestrel.studio, ")
    let tokens = ["Cc: anna@kestrel.studio", "Cc: milan@kestrel.studio"].map { window.buttons[$0] }
    let anna = try XCTUnwrap(tokens.first)
    XCTAssertTrue(anna.waitForExistence(timeout: 10))
    XCUIElement.perform(withKeyModifiers: .control) {
      anna.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
    let item = app.menuItems["Remove “kestrel.studio” Recipients…"]
    XCTAssertTrue(item.waitForExistence(timeout: 5))
    // The menu is its own window, so the screen holds it.
    attach(XCUIScreen.main.screenshot(), "Remove domain recipients menu")
    item.click()
    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    XCTAssertEqual(
      sheet.textViews.firstMatch.value as? String,
      "anna@kestrel.studio · Cc\nmilan@kestrel.studio · Cc"
    )
    attach(window.screenshot(), "Remove domain recipients review")
    sheet.buttons["Remove 2"].click()
    for token in tokens {
      XCTAssertTrue(token.waitForNonExistence(timeout: 10))
    }
    XCTAssertTrue(window.buttons["To: petra@example.invalid"].exists)
    window.buttons["Undo"].click()
    for token in tokens {
      XCTAssertTrue(token.waitForExistence(timeout: 10))
    }
  }

  // #3897: More offers Thank and Reply for Ondřej Beneš's introduction of Lena Fischer (M2). The
  // Reply All opens with Review these changes (M3); Apply Changes moves Ondřej to Bcc and Lena to
  // To with the Recipients changed toast (M4), and one Command-Z puts them back.
  func testThankAndReply() throws {
    try thankAndReply(appearance: "Light")
  }

  func testThankAndReplyDark() throws {
    try thankAndReply(appearance: "Dark")
  }

  private func thankAndReply(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let row = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Intro: Mara, meet Lena")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 60))
    // The frames' 1280×800 window.
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    row.click()
    let more = window.menuButtons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    // Thank and Reply joins More once the message's headers load; a menu opened before then lacks
    // it, so close it and open More again.
    let item = app.menuItems["Thank Ondřej and Reply to Lena"]
    for _ in 0..<5 {
      more.click()
      if item.waitForExistence(timeout: 3) { break }
      app.typeKey(.escape, modifierFlags: [])
    }
    XCTAssertTrue(item.isEnabled)
    attach("M2 More with Thank and Reply")
    item.click()

    let ondrej = window.buttons["To: Ondřej Beneš <ondrej@example.invalid>"]
    let bcc = window.buttons["Bcc: Ondřej Beneš <ondrej@example.invalid>"]
    XCTAssertTrue(text("Review these changes", in: window).waitForExistence(timeout: 30))
    XCTAssertTrue(ondrej.exists)
    attach("M3 Review these changes")
    window.buttons["Apply Changes"].click()
    XCTAssertTrue(text("Recipients changed", in: window).waitForExistence(timeout: 10))
    XCTAssertTrue(bcc.exists)
    XCTAssertTrue(window.buttons["To: Lena Fischer <lena.fischer@example.invalid>"].exists)
    let thanks = window.textViews.matching(
      NSPredicate(format: "value CONTAINS %@", "Thanks, Ondřej")
    ).firstMatch
    XCTAssertTrue(thanks.exists)
    attach("M4 Recipients changed")
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(ondrej.waitForExistence(timeout: 10))
    XCTAssertFalse(bcc.exists)
    // One Command-Z puts every change back: Lena returns to Cc and the thank-you line goes.
    XCTAssertTrue(window.buttons["Cc: Lena Fischer <lena.fischer@example.invalid>"].exists)
    XCTAssertFalse(window.buttons["To: Lena Fischer <lena.fischer@example.invalid>"].exists)
    XCTAssertFalse(thanks.exists)
  }

  // #4002: Lena's message about an introduction Ondřej or Tomáš made. More offers Thank and Reply to
  // Lena, which asks who made the introduction (M1); choosing Tomáš opens the review for him.
  func testThankWhoIntroduced() throws {
    try thankWhoIntroduced(appearance: "Light")
  }

  func testThankWhoIntroducedDark() throws {
    try thankWhoIntroduced(appearance: "Dark")
  }

  private func thankWhoIntroduced(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let row = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Introduction: Mara and Lena")
    ).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 60))
    // The frames' 1280×800 window.
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    row.click()
    let more = window.menuButtons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    let item = app.menuItems["Thank and Reply to Lena"]
    for _ in 0..<5 {
      more.click()
      if item.waitForExistence(timeout: 3) { break }
      app.typeKey(.escape, modifierFlags: [])
    }
    item.click()
    let tomas = window.sheets.firstMatch.buttons["Tomáš Král"]
    XCTAssertTrue(tomas.waitForExistence(timeout: 10))
    XCTAssertTrue(window.sheets.firstMatch.buttons["Ondřej Beneš"].exists)
    XCTAssertTrue(window.sheets.firstMatch.buttons["Not Now"].exists)
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "M1 Who made this introduction (\(appearance))"
    attachment.lifetime = .keepAlways
    add(attachment)
    tomas.click()
    XCTAssertTrue(text("Review these changes", in: window).waitForExistence(timeout: 30))
    XCTAssertTrue(
      window.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "Tomáš Král, from Cc to Bcc")
      ).firstMatch.exists)
  }

  // #2594: Send's menu offers Send Now, which hands the message to the Outbox with no Undo Send
  // Window, so it never waits as "Sending soon".
  func testSendNow() throws {
    try sendNow(appearance: "Light")
  }

  func testSendNowDark() throws {
    try sendNow(appearance: "Dark")
  }

  private func sendNow(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ screenshot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let send = window.buttons["Send"].firstMatch
    typeRecipient(window.textFields["To"], "jordan@example.invalid")
    // The address's contact suggestion covers Subject; Return accepts it.
    window.typeKey(.return, modifierFlags: [])
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Send Now check")
    waitUntil { send.isEnabled }
    send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    // AppKit names the item by its title and subtitle.
    let item = app.menuItems["Send Now, No Undo"]
    XCTAssertTrue(item.waitForExistence(timeout: 5))
    XCTAssertTrue(item.isEnabled)
    // The menu's own element has an empty frame, so the screen is captured.
    attach(XCUIScreen.main.screenshot(), "Send menu with Send Now")
    // Send keeps the sidebar's Outbox for its 10-second Undo Send Window; within 8 seconds of the
    // click, Send Now's composer closes and its delivered message leaves the Outbox.
    let deadline = Date().addingTimeInterval(8)
    item.click()
    XCTAssertTrue(subject.waitForNonExistence(timeout: deadline.timeIntervalSinceNow))
    XCTAssertTrue(
      window.buttons["Outbox"].waitForNonExistence(timeout: max(0, deadline.timeIntervalSinceNow)))
    attach(window.screenshot(), "After Send Now")
  }

  // #3440: Command-Return sends the open Draft as Send does, while a composer field has focus. With
  // no recipient Send is unavailable, so the key leaves the Draft open; File shows no Send item.
  func testSendShortcut() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let send = window.buttons["Send"].firstMatch
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Send shortcut check")
    XCTAssertFalse(send.isEnabled)
    app.typeKey(.return, modifierFlags: .command)
    // Two seconds is enough for a send to close the composer, as the second press shows.
    XCTAssertFalse(subject.waitForNonExistence(timeout: 2))
    app.menuBars.menuBarItems["File"].click()
    XCTAssertTrue(app.menuItems["Close Window"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.menuItems["Send"].exists)
    app.typeKey(.escape, modifierFlags: [])
    typeRecipient(window.textFields["To"], "jordan@example.invalid")
    // The address's contact suggestion covers Subject; Return accepts it.
    window.typeKey(.return, modifierFlags: [])
    waitUntil { send.isEnabled }
    subject.click()
    waitForFocus(subject)
    app.typeKey(.return, modifierFlags: .command)
    XCTAssertTrue(subject.waitForNonExistence(timeout: 2))
    // The message waits out its Undo Send Window in the Outbox.
    XCTAssertTrue(window.buttons["Outbox"].waitForExistence(timeout: 5))
  }

  // #2980: Choose Date and Time… opens AppKit's calendar and time field in a popover from Send and
  // from the banner's Change. It starts at tomorrow's Tomorrow Morning time and then at the stored
  // reminder; Return sets the reminder, Escape keeps it, and a time that has passed dims Set
  // Reminder.
  func testSendReminderChooseDateAndTime() throws {
    try sendReminderChooseDateAndTime(appearance: "Light")
  }

  func testSendReminderChooseDateAndTimeDark() throws {
    try sendReminderChooseDateAndTime(appearance: "Dark")
  }

  private func sendReminderChooseDateAndTime(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ screenshot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Keys for the flat")
    let popover = app.popovers.firstMatch
    let time = popover.datePickers["Time"]
    let set = popover.buttons["Set Reminder"]
    func choose(from anchor: XCUIElement, menu: String?) {
      if let menu {
        anchor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
        app.menuItems[menu].click()
      } else {
        anchor.click()
      }
      let item = app.menuItems["Choose Date and Time…"]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      // #3001: the times every platform offers, each titled with its time; This Evening depends on
      // the clock, and This Weekend is offered from Sunday to Thursday.
      func offered(_ title: String) -> Bool {
        app.menuItems.matching(
          NSPredicate(format: "label BEGINSWITH %@ OR title BEGINSWITH %@", title, title)
        )
        .firstMatch.exists
      }
      XCTAssertTrue(offered("Tomorrow Morning"), app.menuItems.debugDescription)
      // The time trails the title and is spoken with it.
      XCTAssertTrue(
        app.menuItems.matching(NSPredicate(format: "label BEGINSWITH %@", "Tomorrow Morning, "))
          .firstMatch.exists)
      XCTAssertTrue(offered("Next Week"))
      XCTAssertEqual(
        offered("This Weekend"),
        (1...5).contains(Calendar.current.component(.weekday, from: Date())))
      if menu != nil { attach(XCUIScreen.main.screenshot(), "Reminder menu") }
      item.click()
      XCTAssertTrue(set.waitForExistence(timeout: 10))
    }

    // From Send it starts tomorrow at 8:00. In the inline composer Send sits at the window's bottom,
    // so the popover opens above it; Escape closes it without a reminder.
    let clocks = Calendar.current
    let today = clocks.startOfDay(for: Date())
    let tomorrow = try XCTUnwrap(
      clocks.date(
        bySettingHour: 8, minute: 0, second: 0,
        of: clocks.date(byAdding: .day, value: 1, to: today)!))
    // XCUITest passes the field's date only as its description, such as "2026-11-27 08:00:00 +0000".
    func shows(_ date: Date) -> Bool {
      String(describing: time.value ?? "").contains(date.description)
    }
    let inlineSend = window.buttons["Send"].firstMatch
    choose(from: inlineSend, menu: "Remind Me to Send…")
    // The popover keeps a point of its edge on its anchor.
    XCTAssertLessThanOrEqual(
      popover.frame.maxY, inlineSend.frame.minY + 1, "\(popover.frame) covers Send")
    XCTAssertTrue(window.frame.contains(popover.frame), "\(popover.frame) leaves \(window.frame)")
    XCTAssertTrue(shows(tomorrow), "\(String(describing: time.value))")
    attach(window.screenshot(), "Choose Date and Time above Send")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(set.waitForNonExistence(timeout: 10))

    // In its own window Send sits in the toolbar, and the popover opens below it. Return sets the
    // reminder, and the banner shows it.
    window.buttons["Expand"].click()
    let composer = app.windows["composer-window-1"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    let send = composer.buttons["Send"].firstMatch
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    choose(from: send, menu: "Remind Me to Send…")
    XCTAssertGreaterThanOrEqual(
      popover.frame.minY, send.frame.maxY - 1, "\(popover.frame) covers Send")
    XCTAssertTrue(
      composer.frame.contains(popover.frame), "\(popover.frame) leaves \(composer.frame)")
    XCTAssertTrue(shows(tomorrow), "\(String(describing: time.value))")
    XCTAssertTrue(set.isEnabled)
    attach(composer.screenshot(), "Choose Date and Time from Send")
    attach(popover.screenshot(), "Choose Date and Time popover")
    composer.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(set.waitForNonExistence(timeout: 10))
    // The banner's clock follows the host's locale; Change below checks the stored 8:00.
    let banner = text("Reminder for tomorrow,", in: composer)
    XCTAssertTrue(banner.waitForExistence(timeout: 10))

    // From Change it starts at the stored reminder. The calendar has the keyboard focus, and Left
    // Arrow chooses today; an hour earlier than now says the time has passed and dims Set Reminder.
    // Escape keeps the reminder.
    choose(from: composer.buttons["Change"], menu: nil)
    XCTAssertTrue(shows(tomorrow), "\(String(describing: time.value))")
    let passed = text("That time has passed. Choose a later time.", in: popover)
    XCTAssertFalse(passed.exists)
    app.typeKey(.leftArrow, modifierFlags: [])
    let todayAtEight = try XCTUnwrap(clocks.date(bySettingHour: 8, minute: 0, second: 0, of: today))
    waitUntil { shows(todayAtEight) }
    time.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).click()
    for _ in 0..<24 where !passed.exists {
      app.typeKey(.downArrow, modifierFlags: [])
    }
    XCTAssertTrue(passed.waitForExistence(timeout: 5))
    XCTAssertFalse(set.isEnabled)
    attach(composer.screenshot(), "Time has passed")
    attach(popover.screenshot(), "Time has passed popover")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(set.waitForNonExistence(timeout: 10))
    XCTAssertTrue(banner.exists)
  }

  // #2406: a force quit mid-typing keeps the New Message's unsaved edits, which Restore recovers
  // after the relaunch; Discard removes them, so the next launch offers nothing.
  func testComposerRecoveryAfterForceQuit() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    // The sandboxed copy may read and write only its run directory, beside Mock.app.
    let file = appURL.deletingLastPathComponent().appending(path: "recovery-note.txt")
    try Data("Attached before the force quit".utf8).write(to: file)
    addTeardownBlock { try? FileManager.default.removeItem(at: file) }
    // Pasting the file attaches it; give the person their pasteboard back.
    let pasteboard = NSPasteboard.general
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    pasteboard.clearContents()
    pasteboard.writeObjects([file as NSURL])
    let written = pasteboard.changeCount
    addTeardownBlock {
      guard pasteboard.changeCount == written else { return }
      pasteboard.clearContents()
      pasteboard.writeObjects(saved)
    }

    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    typeRecipient(window.textFields["To"], "jordan@example.invalid")
    // The address matches a contact, whose suggestion covers Subject; Return accepts it as a token.
    let suggestion = window.buttons["Jordan Lee, jordan@example.invalid"]
    XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(suggestion.waitForNonExistence(timeout: 10))
    let recipient = window.buttons.matching(
      NSPredicate(
        format: "label BEGINSWITH %@ AND label CONTAINS %@", "To: ", "jordan@example.invalid"))
    waitUntil { recipient.count == 1 }
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Recovered after a force quit")
    // The body is the window's only text view.
    let body = window.textViews.firstMatch
    body.click()
    body.typeText("Typed just before the app ended")
    body.typeKey("v", modifierFlags: .command)
    // An imported attachment shows its size; a failed one adds why.
    let attachment = window.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "recovery-note.txt, 30 bytes")).firstMatch
    XCTAssertTrue(attachment.waitForExistence(timeout: 15))
    // The composer journals 2 s after the last edit; nothing on screen shows the write.
    Thread.sleep(forTimeInterval: 5)

    // Restore opens the composer on the recovered edits.
    let offer = window.sheets.firstMatch
    forceQuitAndRelaunch(app, at: appURL)
    XCTAssertTrue(offer.buttons["Restore"].waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    let capture = XCTAttachment(screenshot: window.screenshot())
    capture.name = "Recover unsaved message"
    capture.lifetime = .keepAlways
    add(capture)
    offer.buttons["Restore"].click()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    XCTAssertEqual(subject.value as? String, "Recovered after a force quit")
    XCTAssertEqual(recipient.count, 1)
    XCTAssertEqual(body.value as? String, "Typed just before the app ended")
    XCTAssertTrue(attachment.waitForExistence(timeout: 15))
    // The row shows the size before its bytes are read again; a damaged or missing file then
    // adds why, so look again once that check has had time to finish.
    Thread.sleep(forTimeInterval: 5)
    XCTAssertTrue(attachment.exists)
    let restored = XCTAttachment(screenshot: window.screenshot())
    restored.name = "Restored composer"
    restored.lifetime = .keepAlways
    add(restored)

    // The restored composer leaves the record until a Save, Send or Discard; Discard removes it.
    forceQuitAndRelaunch(app, at: appURL)
    XCTAssertTrue(offer.buttons["Discard"].waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    offer.buttons["Discard"].click()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertFalse(subject.exists)
    // The record's removal follows the answer; nothing on screen shows it.
    Thread.sleep(forTimeInterval: 5)
    forceQuitAndRelaunch(app, at: appURL)
    let newMessage = window.buttons["New Message"]
    XCTAssertTrue(newMessage.waitForExistence(timeout: 45))
    waitUntil { newMessage.isEnabled }
    // The offer above came once the Drafts opened; give this launch as long.
    XCTAssertFalse(offer.waitForExistence(timeout: 45))
  }

  // Ends the app as a crash would, with SIGKILL, so no Close, Quit or save runs, then relaunches.
  private func forceQuitAndRelaunch(_ app: XCUIApplication, at url: URL) {
    let running = NSWorkspace.shared.runningApplications.filter {
      $0.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
    }
    XCTAssertEqual(running.count, 1)
    XCTAssertTrue(running.allSatisfy { $0.forceTerminate() })
    waitUntil { app.state == .notRunning }
    app.launch()
  }

  // The offer names no message details; NSAlert's texts match by value.
  private func assertRecoveryOffer(_ offer: XCUIElement) {
    for value in ["Recover unsaved message?", "Your unsaved changes were kept on this device."] {
      XCTAssertTrue(
        offer.staticTexts.matching(NSPredicate(format: "value == %@", value)).firstMatch.exists)
    }
    let titles = Set(offer.buttons.allElementsBoundByIndex.map(\.title).filter { !$0.isEmpty })
    XCTAssertEqual(titles, ["Restore", "Discard"])
  }

  // #3880: with the Draft editor page's body focused, Return still edits the page and
  // Command-Return sends the addressed Draft, as File's hidden Send does in the current composer.
  func testDraftEditorSendKey() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)

    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    typeRecipient(window.textFields["To"], "petra@example.invalid, ")
    XCTAssertTrue(window.buttons["To: petra@example.invalid"].waitForExistence(timeout: 10))
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Sent from the page")
    body.click()
    waitForFocus(body)
    app.typeText("First line")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("Second line")
    XCTAssertTrue(webText("Second line", in: window).waitForExistence(timeout: 10))
    // Return made a second paragraph.
    XCTAssertEqual(webText("First line", in: window).value as? String, "First line")
    app.typeKey(.return, modifierFlags: .command)
    XCTAssertTrue(body.waitForNonExistence(timeout: 10))
    // The message waits out its Undo Send Window in the Outbox.
    XCTAssertTrue(window.buttons["Outbox"].waitForExistence(timeout: 5))
  }

  // #2933: a force quit keeps the Draft editor page's unsaved edits, which Restore reopens in the
  // page after the relaunch; Discard removes them, so the next launch offers nothing.
  func testDraftEditorRecoveryAfterForceQuit() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)

    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Recovered in the page")
    body.click()
    body.typeText("Typed just before the app ended")
    let typed = webText("Typed just before the app ended", in: window)
    XCTAssertTrue(typed.waitForExistence(timeout: 10))
    // The editor journals 2 s after the last edit; nothing on screen shows the write.
    Thread.sleep(forTimeInterval: 5)

    // Restore opens the page, not the current composer, on the recovered edits.
    let offer = window.sheets.firstMatch
    forceQuitAndRelaunch(app, at: appURL)
    XCTAssertTrue(offer.buttons["Restore"].waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    offer.buttons["Restore"].click()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertTrue(typed.waitForExistence(timeout: 30))
    XCTAssertEqual(subject.value as? String, "Recovered in the page")
    let restored = XCTAttachment(screenshot: window.screenshot())
    restored.name = "Restored Draft editor page"
    restored.lifetime = .keepAlways
    add(restored)

    // The restored editor leaves the record until a Save, Send or Discard; Discard removes it.
    forceQuitAndRelaunch(app, at: appURL)
    XCTAssertTrue(offer.buttons["Discard"].waitForExistence(timeout: 45))
    assertRecoveryOffer(offer)
    offer.buttons["Discard"].click()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 10))
    XCTAssertFalse(body.exists)
    // The record's removal follows the answer; nothing on screen shows it.
    Thread.sleep(forTimeInterval: 5)
    forceQuitAndRelaunch(app, at: appURL)
    let newMessage = window.buttons["New Message"]
    XCTAssertTrue(newMessage.waitForExistence(timeout: 45))
    waitUntil { newMessage.isEnabled }
    // The offer above came once the Drafts opened; give this launch as long.
    XCTAssertFalse(offer.waitForExistence(timeout: 45))
  }

  // #2948: Insert Image… places an image chosen in the system open panel at the page's selection,
  // and the page shows its thumbnail once the bytes verify. Attach Instead and Show Inline from
  // the row's context menu are each one edit that Undo and Redo step through, and the image keeps
  // its place through Save, relaunch and reopening, as the iPhone and iPad journey checks there.
  func testDraftEditorInlineImage() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    // The sandboxed runner may write only its run directory, beside Mock.app.
    let file = appURL.deletingLastPathComponent().appending(path: "inline-photo.png")
    // Wide enough that the image fits the docked body's height at each display size.
    let drawn = NSImage(size: NSSize(width: 600, height: 200), flipped: false) { rect in
      NSColor.systemTeal.setFill()
      rect.fill()
      return true
    }
    let png = try XCTUnwrap(
      drawn.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
        .representation(using: .png, properties: [:]))
    try png.write(to: file)
    addTeardownBlock { try? FileManager.default.removeItem(at: file) }
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: window.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }

    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    body.click()
    // The caret goes back between the words, so an image added at the end would not pass.
    body.typeText("Before after")
    XCTAssertTrue(webText("Before after", in: window).waitForExistence(timeout: 10))
    for _ in 0..<" after".count { body.typeKey(.leftArrow, modifierFlags: []) }
    window.buttons["Insert Image…"].click()
    let panel = window.sheets.firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 15))
    // Go to Folder selects the file once it lists the path, which it does not for one with `..`.
    panel.typeKey("g", modifierFlags: [.command, .shift])
    let goTo = panel.sheets["GoToWindow"]
    XCTAssertTrue(goTo.waitForExistence(timeout: 10))
    app.typeText(file.standardizedFileURL.path)
    waitUntil { goTo.tables.firstMatch.cells.count > 0 }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(goTo.waitForNonExistence(timeout: 10))
    let open = panel.buttons["Open"]
    waitUntil { open.isEnabled }
    open.click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 15))
    let row = window.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "inline-photo.png, ")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    XCTAssertTrue(window.images["Inline image inline-photo.png"].waitForExistence(timeout: 30))
    // The placeholder gives way to the native thumbnail once the bytes verify.
    let inline = body.images.firstMatch
    XCTAssertTrue(inline.waitForExistence(timeout: 30))
    waitUntil { inline.frame.width > 60 }
    assertBetweenWords(inline, in: window)
    capture("Draft editor page inline image")

    // #3469: a display size draws the image at that width, fitted to the body with its height
    // following the aspect ratio; Original shows the thumbnail again.
    let thumbnail = inline.frame.size
    func resize(to size: String) {
      row.rightClick()
      let sizes = app.menuItems["Image Size"]
      XCTAssertTrue(sizes.waitForExistence(timeout: 10))
      sizes.hover()
      let item = app.menuItems.matching(
        NSPredicate(format: "title BEGINSWITH %@ OR label CONTAINS %@", size, " at \(size) size")
      ).firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      item.click()
    }
    let ratio = { inline.frame.width / inline.frame.height }
    resize(to: "Small")
    // WebKit reports frames rounded out to whole points, so 320 can read as 321.
    waitUntil { abs(inline.frame.width - 320) <= 1.5 }
    XCTAssertEqual(ratio(), 3, accuracy: 0.05)
    capture("Draft editor page inline image at Small")
    resize(to: "Large")
    waitUntil { inline.frame.width > 320 + 1.5 }
    XCTAssertLessThanOrEqual(inline.frame.width, min(1024, body.frame.width))
    XCTAssertEqual(ratio(), 3, accuracy: 0.05)
    capture("Draft editor page inline image at Large")
    resize(to: "Original")
    waitUntil { abs(inline.frame.width - thumbnail.width) <= 1.5 }
    XCTAssertEqual(inline.frame.height, thumbnail.height, accuracy: 1.5)

    row.rightClick()
    let toAttachment = app.menuItems["Attach Instead"]
    XCTAssertTrue(toAttachment.waitForExistence(timeout: 10))
    capture("Draft editor page image context menu")
    toAttachment.click()
    waitUntil { body.images.count == 0 }
    // The row keeps its label as an Attachment and can still show the inline menu for a moment.
    let toInline = app.menuItems["Show Inline"]
    for _ in 0..<5 {
      row.rightClick()
      if toInline.waitForExistence(timeout: 3) { break }
      window.typeKey(.escape, modifierFlags: [])
    }
    XCTAssertTrue(toInline.exists)
    capture("Draft editor page image as Attachment")
    toInline.click()
    waitUntil { body.images.count == 1 }
    // Each conversion is one edit: Undo reverts Show Inline, then Attach Instead; Redo replays them.
    let undo = window.buttons["Undo"]
    let redo = window.buttons["Redo"]
    undo.click()
    waitUntil { body.images.count == 0 }
    undo.click()
    waitUntil { body.images.count == 1 }
    redo.click()
    waitUntil { body.images.count == 0 }
    redo.click()
    waitUntil { body.images.count == 1 }

    // Reopened from encrypted storage, the image keeps its place and shows its thumbnail again.
    reopenDraft(app)
    let reopened = window.webViews.textViews["Message body"].images.firstMatch
    XCTAssertTrue(reopened.waitForExistence(timeout: 30))
    waitUntil { reopened.frame.width > 60 }
    assertBetweenWords(reopened, in: window)
    XCTAssertTrue(window.images["Inline image inline-photo.png"].waitForExistence(timeout: 30))
    capture("Draft editor page inline image after relaunch")
    // Reopening changed nothing, so Close needs no save choice.
    window.buttons["Close"].click()
    waitUntil { window.webViews.count == 0 }
    XCTAssertFalse(window.sheets.firstMatch.exists)
  }

  // The image splits "Before after" at the caret into two texts, one on each side of it.
  private func assertBetweenWords(_ image: XCUIElement, in window: XCUIElement) {
    let texts = window.webViews.staticTexts
    let before = texts.matching(NSPredicate(format: "value BEGINSWITH %@", "Before")).firstMatch
    let after = texts.matching(NSPredicate(format: "value ENDSWITH %@", "after")).firstMatch
    XCTAssertTrue(before.waitForExistence(timeout: 15))
    XCTAssertTrue(after.waitForExistence(timeout: 15))
    // Exactly at the caret: the space stays with "after".
    XCTAssertEqual(before.value as? String, "Before")
    XCTAssertEqual(after.value as? String, " after")
    XCTAssertLessThanOrEqual(before.frame.maxX, image.frame.minX + 1)
    // The text after the image follows it on its line, or wraps below it.
    XCTAssertTrue(
      after.frame.minX >= image.frame.maxX - 1 || after.frame.minY >= image.frame.maxY - 1)
  }

  // #2950: a file dragged from Finder onto the Draft editor page is attached, as on the current
  // composer, and stays attached through Save, a relaunch and reopening the Draft.
  func testDraftEditorFileDrop() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-draft-editor")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    draftEditorSignIn(window)
    window.buttons["New Message"].click()
    let body = window.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    body.click()
    body.typeText("Dropped below this line")
    let typed = webText("Dropped below this line", in: window)
    XCTAssertTrue(typed.waitForExistence(timeout: 10))
    let text = body.value as? String

    // A folder of the runner's own, outside the app's container: the app can read the file only
    // through the access the drop grants it.
    let folder = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let file = folder.appending(path: "drop-note.txt")
    let outside = folder.appending(path: "subject-note.txt")
    XCTAssertNoThrow(
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
    XCTAssertNoThrow(try Data("Dropped on the page".utf8).write(to: file))
    XCTAssertNoThrow(try Data("Dropped on Subject".utf8).write(to: outside))
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    NSWorkspace.shared.activateFileViewerSelecting([file])
    let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
    let shown = finder.windows[folder.lastPathComponent]
    XCTAssertTrue(shown.waitForExistence(timeout: 15))
    addTeardownBlock { if shown.exists { shown.typeKey("w", modifierFlags: .command) } }
    // The file's row, not the preview's title below it.
    let rowOf = { (name: String) -> XCUIElement? in
      let names = shown.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@ OR value == %@", name, name))
      XCTAssertTrue(names.firstMatch.waitForExistence(timeout: 10))
      return names.allElementsBoundByIndex.min { $0.frame.minY < $1.frame.minY }
    }
    let item = try XCTUnwrap(rowOf("drop-note.txt"))
    // Finder's window moves down until the row sits above the Dock, clear of the page's drop
    // point.
    let screen = try XCTUnwrap(NSScreen.main).frame
    let bar = shown.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
      .withOffset(CGVector(dx: 0, dy: 12))
    bar.click(
      forDuration: 0.2,
      thenDragTo: bar.withOffset(CGVector(dx: 0, dy: screen.height - 200 - item.frame.midY)))
    waitUntil { abs(item.frame.midY - (screen.height - 200)) < 20 }
    let target = CGPoint(x: body.frame.midX, y: body.frame.midY)
    XCTAssertFalse(shown.frame.contains(target))
    // Both apps' frames are in screen points, so one coordinate reaches the other app.
    let start = item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.click(
      forDuration: 0.5,
      thenDragTo: start.withOffset(
        CGVector(dx: target.x - item.frame.midX, dy: target.y - item.frame.midY)),
      withVelocity: .slow, thenHoldForDuration: 1)

    let row = window.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "drop-note.txt, ")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    // The import reads the bytes, which fails for a file the app was given no access to.
    waitUntil { !row.label.contains("…") }
    XCTAssertFalse(row.label.contains("Not added"), row.label)
    let attached = row.label
    XCTAssertEqual(body.value as? String, text)
    XCTAssertEqual(body.images.count, 0)
    let dropped = XCTAttachment(screenshot: window.screenshot())
    dropped.name = "Draft editor page with a dropped file"
    dropped.lifetime = .keepAlways
    add(dropped)

    // A file dropped outside the page, on Subject, is attached too, as in the current composer,
    // and the file dropped on the page stays attached once.
    let subject = window.textFields["Subject"]
    let onSubject = CGPoint(x: subject.frame.midX, y: subject.frame.midY)
    XCTAssertFalse(shown.frame.contains(onSubject))
    let other = try XCTUnwrap(rowOf("subject-note.txt"))
    let from = other.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    from.click(
      forDuration: 0.5,
      thenDragTo: from.withOffset(
        CGVector(dx: onSubject.x - other.frame.midX, dy: onSubject.y - other.frame.midY)),
      withVelocity: .slow, thenHoldForDuration: 1)
    let outsideRow = window.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "subject-note.txt, ")).firstMatch
    XCTAssertTrue(outsideRow.waitForExistence(timeout: 30))
    waitUntil { !outsideRow.label.contains("…") }
    XCTAssertFalse(outsideRow.label.contains("Not added"), outsideRow.label)
    let attachedOutside = outsideRow.label
    XCTAssertEqual(
      window.descendants(matching: .any)
        .matching(NSPredicate(format: "label BEGINSWITH %@", "drop-note.txt, ")).count, 1)
    XCTAssertEqual(subject.value as? String ?? "", "")
    XCTAssertEqual(body.value as? String, text)
    let droppedOnSubject = XCTAttachment(screenshot: window.screenshot())
    droppedOnSubject.name = "Draft editor page with a file dropped on Subject"
    droppedOnSubject.lifetime = .keepAlways
    add(droppedOnSubject)
    shown.typeKey("w", modifierFlags: .command)

    saveOnClose(window)
    app.terminate()
    app.launch()
    let relaunched = app.windows["Inbox 1"]
    showDrafts(relaunched)
    let draft = relaunched.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.click()
    XCTAssertTrue(
      webText("Dropped below this line", in: relaunched).waitForExistence(timeout: 15))
    XCTAssertEqual(relaunched.webViews.textViews["Message body"].value as? String, text)
    let kept = relaunched.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "drop-note.txt, ")).firstMatch
    XCTAssertTrue(kept.waitForExistence(timeout: 15))
    // The row shows the size before its bytes are read again; a damaged or missing file then
    // adds why, so look again once that check has had time to finish.
    Thread.sleep(forTimeInterval: 5)
    XCTAssertEqual(kept.label, attached)
    let keptOutside = relaunched.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "subject-note.txt, ")).firstMatch
    XCTAssertTrue(keptOutside.exists)
    XCTAssertEqual(keptOutside.label, attachedOutside)
    let reopened = XCTAttachment(screenshot: relaunched.screenshot())
    reopened.name = "Reopened Draft with the dropped file"
    reopened.lifetime = .keepAlways
    add(reopened)
  }

  // Moving the entry into the reader must keep the open query and command rows in the window.
  func testCommandPaletteWindowBounds() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    app.typeKey("k", modifierFlags: .command)
    let query = window.textFields["Type a command"]
    XCTAssertTrue(query.waitForExistence(timeout: 15))
    let command = window.buttons["Reply. Select a Thread"]
    XCTAssertTrue(command.waitForExistence(timeout: 10))
    func assertBounds() {
      for element in [query, command] {
        XCTAssertGreaterThanOrEqual(element.frame.minX, window.frame.minX)
        XCTAssertLessThanOrEqual(element.frame.maxX, window.frame.maxX)
      }
    }
    assertBounds()
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    window.buttons["Open Command Palette"].click()
    XCTAssertTrue(query.waitForExistence(timeout: 10))
    window.buttons["Search Mail, Command F"].click()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    XCTAssertTrue(window.textFields["Search senders and subjects"].exists)
  }

  // #3875: Save Search… on a search's results names it in a sheet; the sidebar's Saved Searches
  // section reopens it under its name, and its context menu renames and deletes it. The captures
  // are named after the frames: "Search Results" (85:10128, 85:31156) and "Saved Search menu"
  // (1299:33677, 1299:34062).
  func testSavedSearches() throws {
    try savedSearches(appearance: "Light")
  }

  func testSavedSearchesDark() throws {
    try savedSearches(appearance: "Dark")
  }

  private func savedSearches(appearance: String) throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String, _ screenshot: XCUIScreenshot) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    // A sidebar row, which its context menu's host may repeat.
    func savedRow(_ name: String) -> XCUIElement { window.buttons[name].firstMatch }
    // The frames' 1280×800 window. A drag can end several points short, so a short drag repeats.
    for _ in 0..<3
    where abs(window.frame.width - 1280) > 5 || abs(window.frame.height - 800) > 5 {
      let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        .withOffset(CGVector(dx: -2, dy: -2))
      corner.click(
        forDuration: 0.2,
        thenDragTo: corner.withOffset(
          CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
        withVelocity: .slow, thenHoldForDuration: 0.5)
    }
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)
    window.buttons["All Inboxes"].click()
    // The mock connections list more folders than the frames; collapsing the Microsoft section
    // keeps the Saved Searches section on screen, as the frames show it.
    let microsoft = window.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Microsoft · ")
    ).firstMatch
    microsoft.click()
    waitUntil { microsoft.value as? String == "Collapsed" }
    let search = window.textFields["Search senders and subjects"]
    let sheet = window.sheets.firstMatch
    // Saves the search for `query` as `name`.
    func save(_ query: String, as name: String) {
      search.click()
      waitForFocus(search)
      app.typeKey("a", modifierFlags: .command)
      app.typeText(query)
      let saveSearch = window.buttons["Save Search…"]
      XCTAssertTrue(saveSearch.waitForExistence(timeout: 15))
      saveSearch.click()
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      sheet.textFields.firstMatch.typeText(name)
      sheet.buttons["Save"].click()
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
      XCTAssertTrue(savedRow(name).waitForExistence(timeout: 15))
    }
    save("Outlook update 00", as: "Outlook updates")
    save("Gmail update 00", as: "Gmail updates")
    row("Gmail update 001").click()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 15))
    attach("Search Results", window.screenshot())

    // Choosing one shows its results under its name, with the search field hidden.
    savedRow("Gmail updates").click()
    let subtitle = window.descendants(matching: .any).matching(
      NSPredicate(
        format: "label CONTAINS %@ OR value CONTAINS %@", "Saved search · ", "Saved search · ")
    ).firstMatch
    XCTAssertTrue(subtitle.waitForExistence(timeout: 15))
    XCTAssertTrue(search.waitForNonExistence(timeout: 10))
    row("Gmail update 001").click()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 15))
    savedRow("Gmail updates").rightClick()
    let rename = app.menuItems["Rename…"]
    XCTAssertTrue(rename.waitForExistence(timeout: 5))
    XCTAssertTrue(app.menuItems["Delete Search"].exists)
    // The menu is its own window, so the screen holds it.
    attach("Saved Search menu", XCUIScreen.main.screenshot())

    // Rename… starts from the name.
    rename.click()
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    XCTAssertEqual(sheet.textFields.firstMatch.value as? String, "Gmail updates")
    app.typeKey("a", modifierFlags: .command)
    sheet.textFields.firstMatch.typeText("Gmail news")
    sheet.buttons["Rename"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    XCTAssertTrue(savedRow("Gmail news").waitForExistence(timeout: 15))

    // Delete Search removes it; Search then shows the field again.
    savedRow("Gmail news").rightClick()
    let delete = app.menuItems["Delete Search"]
    XCTAssertTrue(delete.waitForExistence(timeout: 5))
    delete.click()
    XCTAssertTrue(savedRow("Gmail news").waitForNonExistence(timeout: 15))
    XCTAssertTrue(savedRow("Outlook updates").exists)
    runCommand("Search Mail", in: app)
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertEqual(search.value as? String, "Gmail update 00")
  }

  struct Event: Decodable {
    let event: String
    let pid: Int
    let session: String
    let windows: Int
    let workTicks: Int
  }

  // React Native macOS exposes registration text as the label of its enclosing element.
  private func text(_ value: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", value))
      .firstMatch
  }

  // A composer's first recipient keystroke asks for Apple Contacts in a UserNotificationCenter
  // alert, which takes keyboard focus and outlives the app; each run's disposable identity asks
  // again (#2198). Decline only this app's prompt, so suggestions stay synthetic and another
  // app's permission stays untouched, then type the rest.
  private func typeRecipient(_ field: XCUIElement, _ text: String) {
    field.click()
    field.typeText(String(text.prefix(1)))
    let prompt = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter").dialogs
      .containing(
        NSPredicate(
          format:
            "(label CONTAINS %@ AND label CONTAINS[c] %@) OR (value CONTAINS %@ AND value CONTAINS[c] %@)",
          "Unwired Mail", "contacts", "Unwired Mail", "contacts")
      ).firstMatch
    if prompt.waitForExistence(timeout: 10) {
      prompt.buttons.matching(NSPredicate(format: "title BEGINSWITH %@", "Don")).firstMatch.click()
      XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
      field.click()
      // Focusing the field again selects what it holds; replace that with the whole text.
      field.typeKey("a", modifierFlags: .command)
      field.typeText(text)
      return
    }
    field.typeText(String(text.dropFirst()))
  }

  // Selectable keys are native text views holding the grouped characters as their value.
  // Enrollment codes display their groups separated by spaces so they wrap; Recovery Keys keep
  // hyphens.
  private func key(groups: Int, in window: XCUIElement) -> XCUIElement {
    window.textViews.matching(
      NSPredicate(format: "value MATCHES %@", "([0-9A-Z]{4}[- ]){\(groups - 1)}[0-9A-Z]{4}")
    ).firstMatch
  }

  private func recoveryKey(in window: XCUIElement) -> XCUIElement {
    key(groups: 13, in: window)
  }

  private func enrollmentCode(in window: XCUIElement) -> XCUIElement {
    key(groups: 14, in: window)
  }

  // This device created the keys; removing the account's iPad first proposes a replacement
  // Recovery Key, and only its confirmation removes the device and rotates the keys.
  private func revocationJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: first).value as? String ?? ""
    let initialEntry = first.textFields["Last four characters"]
    initialEntry.click()
    initialEntry.typeText(String(presented.suffix(4)))
    first.buttons["Confirm Recovery Key"].click()
    // Private sync is ready, so the only selectable key is the proposed replacement.
    // Its row opens the iPad's detail, which removes it.
    let row = first.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "iPad, "))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    row.click()
    func prepare() {
      XCTAssertTrue(first.buttons["Remove iPad"].waitForExistence(timeout: 15))
      first.buttons["Remove iPad"].click()
      XCTAssertTrue(first.sheets.firstMatch.waitForExistence(timeout: 15))
      XCTAssertTrue(
        first.sheets.firstMatch.staticTexts.matching(
          NSPredicate(format: "value CONTAINS %@", "cannot be erased remotely")
        ).firstMatch.exists)
      first.sheets.firstMatch.buttons["Remove iPad"].click()
      XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    }
    prepare()
    // Cancelling the prepared removal keeps the device.
    first.buttons["Cancel"].click()
    XCTAssertTrue(recoveryKey(in: first).waitForNonExistence(timeout: 15))
    prepare()
    let replaced = recoveryKey(in: first).value as? String ?? ""
    XCTAssertEqual(replaced.count, 64)
    XCTAssertNotEqual(replaced, presented)
    let entry = first.textFields["Last four characters of the new Recovery Key"]
    entry.click()
    entry.typeText(String(replaced.suffix(4)))
    first.buttons["Remove iPad"].click()
    XCTAssertTrue(text("The device was removed.", in: first).waitForExistence(timeout: 15))
    XCTAssertFalse(row.exists)
    XCTAssertFalse(recoveryKey(in: first).exists)
    XCTAssertTrue(text("Sync is on", in: first).exists)
    app.terminate()
    app.launch()
    let resumed = app.windows["Inbox 1"]
    XCTAssertTrue(text("Sync is on", in: resumed).waitForExistence(timeout: 15))
    XCTAssertFalse(
      resumed.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "iPad, ")).firstMatch
        .exists)
  }

  // Another device removed this one: the relaunch purges the account and explains it.
  private func revokedJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(first.buttons["Gmail"].waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    let resumed = app.windows["Inbox 1"]
    XCTAssertTrue(text("This device was removed", in: resumed).waitForExistence(timeout: 20))
    XCTAssertTrue(text("cannot be erased remotely", in: resumed).exists)
    XCTAssertFalse(recoveryKey(in: resumed).exists)
    // A fresh sign-in mints a new device identifier, which waits for a trusted device or the
    // Recovery Key like any new device; it gets no mailbox access meanwhile.
    resumed.buttons["Sign in with Google"].click()
    XCTAssertTrue(text("Approve this device", in: resumed).waitForExistence(timeout: 15))
    XCTAssertTrue(enrollmentCode(in: resumed).exists)
    XCTAssertTrue(text("Use your Recovery Key", in: resumed).exists)
    XCTAssertTrue(resumed.buttons["Check for Approval"].exists)
    XCTAssertFalse(resumed.buttons["Gmail"].exists)
    XCTAssertFalse(text("This device cannot join", in: resumed).exists)
    // Signing out of the gate leaves nothing of the account on this device.
    resumed.buttons["Sign Out of This Device"].click()
    XCTAssertTrue(text("Your other devices", in: resumed).waitForExistence(timeout: 15))
    resumed.buttons["Sign Out of This Device"].click()
    XCTAssertTrue(text("Your mail,", in: resumed).waitForExistence(timeout: 15))
  }

  // Sign-out keeps nothing of the account on this device; deletion ends the account everywhere.
  private func removalJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    // At the narrowest window the sign-in actions stay whole beside the brand panel.
    let google = first.buttons["Sign in with Google"]
    XCTAssertTrue(google.waitForExistence(timeout: 10))
    let corner = first.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -600, dy: 0)))
    XCTAssertEqual(first.frame.width, 760, accuracy: 1)
    XCTAssertLessThanOrEqual(google.frame.maxX, first.frame.maxX)
    google.click()
    XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    let key = recoveryKey(in: first).value as? String ?? ""
    let entry = first.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(key.suffix(4)))
    first.buttons["Confirm Recovery Key"].click()
    XCTAssertTrue(text("Sync is on", in: first).waitForExistence(timeout: 15))
    first.buttons["Sign Out of This Device"].click()
    XCTAssertTrue(text("Your other devices", in: first).waitForExistence(timeout: 15))
    first.buttons["Sign Out of This Device"].click()
    XCTAssertTrue(text("Your mail,", in: first).waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    let resumed = app.windows["Inbox 1"]
    XCTAssertTrue(text("Your mail,", in: resumed).waitForExistence(timeout: 20))
    // The keys left with the sign-out, so the account must approve this device again.
    XCTAssertTrue(resumed.buttons["Continue"].waitForExistence(timeout: 20))
    resumed.buttons["Continue"].click()
    resumed.buttons["Sign in with Google"].click()
    XCTAssertTrue(text("Approve this device", in: resumed).waitForExistence(timeout: 15))
    XCTAssertFalse(recoveryKey(in: resumed).exists)
    resumed.buttons["Delete Unwired Account"].click()
    XCTAssertTrue(text("cannot be undone", in: resumed).waitForExistence(timeout: 15))
    resumed.buttons["Delete Permanently"].click()
    // The deletion's reply is lost (#1173). After relaunch, retrying it confirms the deletion and
    // leaves its confirmation for Welcome.
    XCTAssertTrue(
      text("Deletion could not be confirmed", in: resumed).waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    let pending = app.windows["Inbox 1"]
    XCTAssertTrue(text("Confirm account deletion", in: pending).waitForExistence(timeout: 20))
    pending.buttons["Delete Permanently"].click()
    XCTAssertTrue(text("Unwired account deleted", in: pending).waitForExistence(timeout: 15))
    // The deleted account cannot be reopened, and this device keeps nothing of it.
    pending.buttons["Sign in with Google"].click()
    XCTAssertTrue(text("Unwired account deleted", in: pending).waitForExistence(timeout: 15))
  }

  private func registrationJourney(_ app: XCUIApplication, first: XCUIElement, apple: Bool) {
    // Apple identifies the Product Account; Gmail access still needs its own Google grant.
    let signIn = apple ? "Sign in with Apple" : "Sign in with Google"
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    XCTAssertTrue(first.buttons[signIn].waitForExistence(timeout: 20))
    first.buttons[signIn].click()
    XCTAssertTrue(first.buttons["Gmail"].waitForExistence(timeout: 15))
    // Sign-in connects no mailbox; Gmail and Microsoft mail are offered alike.
    XCTAssertTrue(first.buttons["Microsoft 365 and Outlook"].exists)
    XCTAssertFalse(text("connected on this device", in: first).exists)
    if apple {
      XCTAssertTrue(text("relay@privaterelay.example.invalid", in: first).exists)
    }
    // A new Product Account presents its Recovery Key until setup is confirmed.
    XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: first).value as? String ?? ""
    XCTAssertEqual(presented.count, 64)
    app.terminate()
    app.launch()
    let resumed = app.windows["Inbox 1"]
    XCTAssertTrue(resumed.buttons["Gmail"].waitForExistence(timeout: 15))
    // Relaunch keeps the device-held keys; nothing is regenerated.
    XCTAssertEqual(recoveryKey(in: resumed).value as? String, presented)
    resumed.buttons[apple ? "Gmail" : "Choose Another Google Mailbox"].click()
    XCTAssertTrue(text("connected on this device", in: resumed).waitForExistence(timeout: 15))
    let entry = resumed.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(presented.suffix(4)))
    resumed.buttons["Confirm Recovery Key"].click()
    // Confirmed setup opens the synchronized Gmail Inbox, listed over two Gmail pages. An Apple
    // account's account page stays open until Open Inbox.
    if apple {
      XCTAssertTrue(resumed.buttons["Open Inbox"].waitForExistence(timeout: 15))
      resumed.buttons["Open Inbox"].click()
    }
    let rowan = "Unread. Rowan Hale. Garden plans for spring"
    XCTAssertTrue(resumed.buttons[rowan].waitForExistence(timeout: 20))
    XCTAssertTrue(
      resumed.buttons["test@example.invalid. Welcome to your synthetic Inbox"].waitForExistence(
        timeout: 15))
    resumed.buttons[rowan].click()
    XCTAssertTrue(text("rowan@example.invalid", in: resumed).waitForExistence(timeout: 10))
    // Opening it read it.
    let opened = "Rowan Hale. Garden plans for spring"
    XCTAssertTrue(resumed.buttons[opened].waitForExistence(timeout: 15))
    // The opened body arrives from Gmail as text; its image is not loaded.
    XCTAssertTrue(
      text("Images in this message are not loaded.", in: resumed).waitForExistence(timeout: 15))
    // The sanitized HTML renders inside the isolated WebKit view.
    let seedOrder = webText("seed order", in: resumed)
    XCTAssertTrue(seedOrder.waitForExistence(timeout: 15))
    // #1191: a secondary click opens the context menus of the row, the reader's sender and a link.
    func opensMenu(_ item: String, from target: XCUIElement) {
      target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
      XCTAssertTrue(app.menuItems[item].waitForExistence(timeout: 5))
      app.typeKey(.escape, modifierFlags: [])
      XCTAssertTrue(app.menuItems[item].waitForNonExistence(timeout: 5))
    }
    opensMenu("Archive", from: resumed.buttons[opened])
    // The sender's label repeats on its inner text, so it is clicked by position.
    opensMenu(
      "Copy Address", from: resumed.staticTexts["Rowan Hale, rowan@example.invalid"].firstMatch)
    opensMenu(
      "Copy Link",
      from: resumed.links.matching(identifier: "message-link-control")
        .matching(NSPredicate(format: "label == %@", "garden plan")).firstMatch)
    // #1217: a letter the read-only page leaves unhandled must not abort the app.
    seedOrder.click()
    resumed.typeKey("j", modifierFlags: [])
    XCTAssertTrue(seedOrder.waitForExistence(timeout: 5))
    XCTAssertEqual(app.state, .runningForeground)
    // Organizing goes through the packaged native Gmail modify: a star from the Command Palette,
    // the only place that offers it (#2084), then an archive and Undo, chosen as Edit › Undo,
    // Command-Z (#2188).
    XCTAssertFalse(resumed.buttons["Star"].exists)
    let query = resumed.textFields["Type a command"]
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(query.waitForExistence(timeout: 15))
    resumed.buttons["Star"].click()
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    assertProviderActionsSettled(resumed)
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(
      resumed.buttons.matching(NSPredicate(format: "label ==[c] %@", "Remove Star")).firstMatch
        .waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    // The row carries no star marker.
    let starred = opened
    resumed.buttons["Archive"].click()
    XCTAssertTrue(resumed.buttons["Undo"].waitForExistence(timeout: 10))
    assertProviderActionsSettled(resumed)
    XCTAssertTrue(resumed.buttons["Undo"].exists)
    XCTAssertFalse(resumed.buttons[starred].exists)
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(resumed.buttons[starred].waitForExistence(timeout: 15))
    assertProviderActionsSettled(resumed)
    XCTAssertTrue(resumed.buttons[starred].exists)
    XCTAssertFalse(recoveryKey(in: resumed).exists)
    app.terminate()
    app.launch()
    // An Apple relaunch has no backend session to read the mailbox back from private sync, so the
    // account page opens first. Relaunch reopens the encrypted cache, then setup stays reachable
    // from the Inbox.
    let relaunched = app.windows["Inbox 1"]
    if apple {
      XCTAssertTrue(
        text("Your Gmail mailbox changes are still waiting", in: relaunched).waitForExistence(
          timeout: 20))
      waitUntil { relaunched.buttons["Open Inbox"].isEnabled }
      relaunched.buttons["Open Inbox"].click()
    }
    XCTAssertTrue(relaunched.buttons[starred].waitForExistence(timeout: 20))
    relaunched.buttons[starred].click()
    relaunched.buttons["Settings"].click()
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertTrue(text("connected on this device", in: settings).waitForExistence(timeout: 15))
    XCTAssertTrue(text("Sync is on", in: settings).exists)
    XCTAssertFalse(recoveryKey(in: settings).exists)
    app.typeKey(",", modifierFlags: .command)
    XCTAssertEqual(app.windows.matching(identifier: "settings-window").count, 1)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    XCTAssertTrue(relaunched.buttons[starred].exists)
    XCTAssertTrue(text("rowan@example.invalid", in: relaunched).exists)
    if apple { composerMenuJourney(app, first: relaunched) }
  }

  // #1915: Lena Fischer's Gmail invitation is answered in the reader, in Dark and then in Light.
  // Dark captures the unanswered card, Accept and Decline; Light starts from Decline and accepts.
  private func invitationJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    XCTAssertTrue(first.buttons["Sign in with Google"].waitForExistence(timeout: 20))
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: first).value as? String ?? ""
    first.buttons["Choose Another Google Mailbox"].click()
    XCTAssertTrue(text("connected on this device", in: first).waitForExistence(timeout: 15))
    let entry = first.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(presented.suffix(4)))
    first.buttons["Confirm Recovery Key"].click()
    XCTAssertTrue(
      first.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 20))
    for appearance in ["Dark", "Light"] {
      app.terminate()
      app.launchArguments = [
        "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
        "-UnwiredAppearance", appearance.lowercased(),
      ]
      app.launch()
      let window = app.windows["Inbox 1"]
      // Opens Lena Fischer's invitation with `subject`; the row starts with Unread. until read.
      func open(_ subject: String) {
        let row = window.buttons.matching(
          NSPredicate(format: "label CONTAINS %@", "Lena Fischer. " + subject)
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), subject)
        row.click()
      }
      open("Invitation: Q4 roadmap review")
      func capture(_ state: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "Invitation \(state) \(appearance)"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      func respond(_ button: String, _ status: String) {
        window.buttons[button].click()
        XCTAssertTrue(
          text("\(status). Gmail confirmed", in: window).waitForExistence(timeout: 20))
        XCTAssertTrue(window.buttons[status].exists)
        capture(status)
      }
      if appearance == "Dark" {
        XCTAssertTrue(window.buttons["Accept"].waitForExistence(timeout: 20))
        XCTAssertTrue(window.buttons["Maybe"].exists)
        XCTAssertTrue(window.buttons["Decline"].exists)
        capture("card")
        respond("Accept", "Accepted")
        respond("Decline", "Declined")
      } else {
        // The answer Gmail confirmed is kept across the relaunch.
        XCTAssertTrue(
          text("Declined. Gmail confirmed", in: window).waitForExistence(timeout: 20))
        capture("Declined")
        respond("Accept", "Accepted")
        // The revision below names the declined answer, as on iPhone and iPad.
        window.buttons["Decline"].click()
        XCTAssertTrue(
          text("Declined. Gmail confirmed", in: window).waitForExistence(timeout: 20))
      }
      // #1921: each other invitation states why it can't be answered, or which meetings of a
      // series a response answers.
      for (subject, status, answerable, name) in [
        ("Invitation: Hiring sync", "You can’t respond from here", false, "not your address"),
        ("Cancelled: Budget check-in", "This meeting was cancelled", false, "cancelled"),
        ("Invitation: Weekly design review", "applies to every meeting", true, "whole series"),
        (
          "Updated invitation: Weekly design review on 20 Nov", "applies only to", true,
          "one meeting"
        ),
        ("Updated series: Weekly design review", "can’t tell which meeting", false, "ambiguous"),
        ("Invitation: Daily launch check", "can’t read this invitation", false, "unreadable"),
      ] {
        open(subject)
        XCTAssertTrue(text(status, in: window).waitForExistence(timeout: 20), subject)
        XCTAssertEqual(window.buttons["Accept"].exists, answerable, subject)
        capture(name)
      }
      guard appearance == "Light" else { continue }
      // The Q4 roadmap review moved after the declined answer: the revision names it, and
      // answering it makes the original an older version whose Show Latest opens it.
      open("Updated invitation: Q4 roadmap review")
      XCTAssertTrue(text("Lena Fischer changed the time", in: window).waitForExistence(timeout: 20))
      XCTAssertTrue(text("You declined the earlier time", in: window).exists)
      capture("updated time")
      respond("Accept", "Accepted")
      open("Invitation: Q4 roadmap review")
      XCTAssertTrue(
        text("There’s a newer version of this invitation", in: window)
          .waitForExistence(timeout: 20))
      XCTAssertFalse(window.buttons["Accept"].exists)
      capture("older version")
      window.buttons["Show Latest"].click()
      XCTAssertTrue(text("Accepted. Gmail confirmed", in: window).waitForExistence(timeout: 20))
      // Gmail fails each response to the supplier walkthrough in turn: offline, refused, then
      // delivery unknown, whose Check Again finds nothing in Sent, and after Respond Again a
      // sign-in.
      open("Invitation: Supplier walkthrough")
      for (status, name) in [
        ("You’re offline", "offline"), ("Not sent", "not sent"), ("Delivery unknown", "unknown"),
      ] {
        window.buttons["Accept"].click()
        XCTAssertTrue(text(status, in: window).waitForExistence(timeout: 20), name)
        capture(name)
      }
      window.buttons["Check Again"].click()
      XCTAssertTrue(text("Checking with Gmail", in: window).waitForExistence(timeout: 5))
      capture("checking sent")
      XCTAssertTrue(text("Delivery unknown", in: window).waitForExistence(timeout: 20))
      window.buttons["Respond Again…"].click()
      let confirm = window.sheets.firstMatch.buttons["Respond Again"]
      XCTAssertTrue(confirm.waitForExistence(timeout: 5))
      confirm.click()
      XCTAssertTrue(
        text("Gmail needs you to sign in again", in: window).waitForExistence(timeout: 20))
      XCTAssertTrue(window.buttons["Sign In…"].exists)
      capture("sign-in needed")
    }
  }

  // #1076: the composer's Text style, From and actions pop-ups open AppKit menus that the system
  // dismisses, and each choice changes only the Draft of the window that opened the menu.
  private func composerMenuJourney(_ app: XCUIApplication, first: XCUIElement) {
    func compose(in window: XCUIElement) -> XCUIElement {
      window.buttons["New Message"].click()
      let style = window.popUpButtons["Text style"]
      XCTAssertTrue(style.waitForExistence(timeout: 15))
      return style
    }
    // XCUITest does not expose an AppKit menu's checkmark (isSelected is the pointer highlight),
    // so each pop-up reports its current choice as its accessibility value.
    func shows(_ control: XCUIElement, _ choice: String) {
      waitUntil { (control.value as? String) == choice }
    }
    let style = compose(in: first)
    shows(style, "Body")
    style.click()
    let heading = app.menuItems["Heading 1"]
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    // Escape and a click outside the menu dismiss it without a choice.
    first.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
    style.click()
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).click()
    XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
    shows(style, "Body")
    style.click()
    heading.click()
    XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
    shows(style, "Heading 1")
    // The sender menu lists the Profile's mailboxes.
    let from = first.popUpButtons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send from"))
      .firstMatch
    XCTAssertTrue(from.waitForExistence(timeout: 5))
    let sender = from.label.replacing("Send from ", with: "")
    from.click()
    XCTAssertTrue(app.menuItems[sender].waitForExistence(timeout: 5))
    first.typeKey(.escape, modifierFlags: [])
    // A second window's Draft keeps its own text style.
    app.typeKey("n", modifierFlags: [.command, .option])
    let second = app.windows["Inbox 2"]
    // A new window may open on the confirmed-setup account page (#1189).
    if second.buttons["Open Inbox"].waitForExistence(timeout: 10) {
      second.buttons["Open Inbox"].click()
    }
    XCTAssertTrue(second.buttons["New Message"].waitForExistence(timeout: 15))
    let secondStyle = compose(in: second)
    shows(secondStyle, "Body")
    secondStyle.click()
    app.menuItems["Quote"].click()
    shows(secondStyle, "Quote")
    shows(style, "Heading 1")
    // Discard is the destructive action and asks before removing the Draft.
    first.click()
    first.menuButtons["Compose actions"].click()
    let discard = app.menuItems["Discard"]
    XCTAssertTrue(discard.waitForExistence(timeout: 5))
    discard.click()
    XCTAssertTrue(first.buttons["Discard Draft"].waitForExistence(timeout: 5))
    first.buttons["Keep Editing"].click()
    XCTAssertTrue(second.popUpButtons["Text style"].exists)
    app.terminate()
  }

  // Signs the registration-draft-editor build in with Google and confirms the Recovery Key, which
  // opens the Inbox.
  private func draftEditorSignIn(_ first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    XCTAssertTrue(first.buttons["Sign in with Google"].waitForExistence(timeout: 20))
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: first).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: first).value as? String ?? ""
    first.buttons["Choose Another Google Mailbox"].click()
    XCTAssertTrue(text("connected on this device", in: first).waitForExistence(timeout: 15))
    let entry = first.textFields["Last four characters"]
    entry.click()
    // Confirm each character reached the controlled field before sending the next one.
    var confirmation = ""
    for character in presented.suffix(4) {
      entry.typeText(String(character))
      confirmation += String(character)
      let entered = NSPredicate(format: "value == %@", confirmation)
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: entered, object: entry)], timeout: 5),
        .completed)
    }
    first.buttons["Confirm Recovery Key"].click()
    XCTAssertTrue(
      first.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 20))
  }

  // The Tiptap evaluation editor (#818): a new Draft is typed into the packaged page, saved through
  // the encrypted Draft store, and reopened after relaunch. Focus, resize and teardown are recorded.
  private func draftEditorJourney(_ app: XCUIApplication, first: XCUIElement) {
    draftEditorSignIn(first)
    // Assistance in the editor needs Mail Assistance Enablement; this build's model is synthetic.
    first.buttons["Settings"].click()
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertTrue(settings.buttons["Privacy & Data"].waitForExistence(timeout: 15))
    settings.buttons["Privacy & Data"].click()
    settings.switches["Mail Assistance"].click()
    XCTAssertTrue(text("On-device assistance is on.", in: settings).waitForExistence(timeout: 15))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    // The disposable Draft belongs to this run's synthetic Product Account only.
    first.buttons["New Message"].click()
    let body = first.webViews.textViews["Message body"]
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The toolbar appears once the page is ready and moves the page down; focus it after that.
    XCTAssertTrue(first.buttons["Undo"].waitForExistence(timeout: 30))
    // Focus: typing reaches the page only once its editable body holds keyboard focus.
    body.click()
    body.typeText("Evaluation paragraph")
    let typed = first.webViews.staticTexts.matching(
      NSPredicate(format: "value == %@", "Evaluation paragraph")
    ).firstMatch
    XCTAssertTrue(typed.waitForExistence(timeout: 10))
    // Settings opens beside an unfinished editor without offering its Save/Delete decision.
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertFalse(first.buttons["Save"].exists)
    app.typeKey(",", modifierFlags: .command)
    XCTAssertEqual(app.windows.matching(identifier: "settings-window").count, 1)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    XCTAssertTrue(typed.exists)
    // Resize: the page follows a narrower window without reloading or losing its text.
    let before = first.webViews.firstMatch.frame
    let corner = first.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -160, dy: 0)))
    let resized = NSPredicate { _, _ in first.webViews.firstMatch.frame.width != before.width }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: resized, object: nil)], timeout: 10),
      .completed)
    XCTAssertTrue(typed.exists)
    formattingJourney(app, typed: typed)
    // The last round trip reopened the Draft unchanged, so Close needs no save choice.
    first.buttons["Close"].click()
    waitUntil { first.webViews.count == 0 }
    XCTAssertFalse(first.buttons["Save"].exists)
    app.terminate()
    app.launch()
    let relaunched = app.windows["Inbox 1"]
    showDrafts(relaunched)
    let draft = relaunched.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Draft."))
      .firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 20))
    draft.click()
    // The accepted reply body reopens as it was saved.
    XCTAssertTrue(
      webText("Synthetic reply to local mail.", in: relaunched).waitForExistence(timeout: 15))
    pastedImageJourney(app, window: relaunched)
    nativeCloseJourney(app, window: relaunched)
  }

  // #2929: an image pasted into the page is read from the pasteboard by native code, goes inline
  // with its verified thumbnail, and keeps its place through Save, relaunch and reopening.
  private func pastedImageJourney(_ app: XCUIApplication, window: XCUIElement) {
    let image = NSImage(size: NSSize(width: 120, height: 80), flipped: false) { rect in
      NSColor.systemTeal.setFill()
      rect.fill()
      return true
    }
    let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
      .representation(using: .png, properties: [:])
    XCTAssertNotNil(png)
    // Give the person their pasteboard back afterwards.
    let pasteboard = NSPasteboard.general
    let before = pasteboard.changeCount
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    // A pasted file that is not an image becomes an Attachment. The sandboxed copy may read only
    // its run directory, beside Mock.app.
    let appURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["UNWIRED_APP_PATH"] ?? "")
    let file = appURL.deletingLastPathComponent().appending(path: "paste-note.txt")
    XCTAssertNoThrow(try Data("Pasted into the page".utf8).write(to: file))
    addTeardownBlock { try? FileManager.default.removeItem(at: file) }
    guard pasteboard.changeCount == before else {
      XCTFail("Another app wrote to the pasteboard during the journey")
      return
    }
    // The count clearContents returns is ours: a later copy by another app changes it.
    var written = pasteboard.clearContents()
    pasteboard.writeObjects([file as NSURL])
    addTeardownBlock {
      guard pasteboard.changeCount == written else { return }
      pasteboard.clearContents()
      pasteboard.writeObjects(saved)
    }
    let body = window.webViews.textViews["Message body"]
    webText("Synthetic reply to local mail.", in: window).click()
    window.typeKey(.downArrow, modifierFlags: .command)
    window.typeKey("v", modifierFlags: .command)
    let note = window.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "paste-note.txt, ")).firstMatch
    XCTAssertTrue(note.waitForExistence(timeout: 30))
    XCTAssertEqual(body.images.count, 0)
    // Another app's newer copy is never overwritten.
    guard pasteboard.changeCount == written else {
      XCTFail("Another app wrote to the pasteboard during the journey")
      return
    }
    written = pasteboard.clearContents()
    pasteboard.setData(png, forType: .png)
    window.typeKey("v", modifierFlags: .command)
    let row = window.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Pasted image, ")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    let inline = body.images.firstMatch
    XCTAssertTrue(inline.waitForExistence(timeout: 30))
    // The placeholder gives way to the native thumbnail once the bytes verify.
    waitUntil { inline.frame.width > 60 }
    let pasted = XCTAttachment(screenshot: window.screenshot())
    pasted.name = "Evaluation editor pasted image"
    pasted.lifetime = .keepAlways
    add(pasted)
    reopenDraft(app)
    XCTAssertTrue(
      webText("Synthetic reply to local mail.", in: window).waitForExistence(timeout: 15))
    let reopened = window.webViews.textViews["Message body"].images.firstMatch
    XCTAssertTrue(reopened.waitForExistence(timeout: 30))
    waitUntil { reopened.frame.width > 60 }
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(note.exists)
    let shot = XCTAttachment(screenshot: window.screenshot())
    shot.name = "Evaluation Draft with pasted image after relaunch"
    shot.lifetime = .keepAlways
    add(shot)
  }

  private func nativeCloseJourney(_ app: XCUIApplication, window: XCUIElement) {
    let subject = window.textFields["Subject"]
    subject.click()
    subject.typeText("Native close")
    let body = window.webViews.textViews["Message body"]
    body.click()
    window.typeKey("w", modifierFlags: .command)
    // The question is an AppKit alert sheet on this window; Escape answers Cancel.
    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.buttons["Save"].waitForExistence(timeout: 10))
    XCTAssertTrue(sheet.buttons["Don’t Save"].exists)
    window.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    // Typing continues in the body, where the sheet returned keyboard focus.
    app.typeText(" Resumed")
    XCTAssertTrue(webText("Resumed", in: window).waitForExistence(timeout: 10))
    // A refused Save must also return typing to the body, rather than an unfocused WebView.
    let to = window.textFields["To"]
    typeRecipient(to, "invalid-address")
    body.click()
    window.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(sheet.buttons["Save"].waitForExistence(timeout: 10))
    sheet.buttons["Save"].click()
    XCTAssertTrue(
      text("Correct or remove the invalid address to close this Draft.", in: window)
        .waitForExistence(timeout: 10))
    app.typeText(" After refusal")
    XCTAssertTrue(webText("After refusal", in: window).waitForExistence(timeout: 10))
    to.click()
    window.typeKey("a", modifierFlags: .command)
    window.typeKey(.delete, modifierFlags: [])
    body.click()
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(sheet.buttons["Save"].waitForExistence(timeout: 10))
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    // Saving later must not revive a cancelled Quit.
    saveOnClose(window)
    XCTAssertTrue(window.buttons["New Message"].waitForExistence(timeout: 10))
    // File › New Message, Command-N, starts a Draft as the button does.
    app.typeKey("n", modifierFlags: .command)
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    window.textFields["Subject"].click()
    window.textFields["Subject"].typeText("First guarded window")
    app.typeKey("n", modifierFlags: [.command, .option])
    let second = app.windows["Inbox 2"]
    XCTAssertTrue(second.buttons["New Message"].waitForExistence(timeout: 15))
    second.buttons["New Message"].click()
    XCTAssertTrue(second.buttons["Undo"].waitForExistence(timeout: 30))
    second.textFields["Subject"].click()
    second.textFields["Subject"].typeText("Second guarded window")
    app.typeKey("q", modifierFlags: .command)
    // One Quit asks each window, then actually stops the process.
    let saving = app.sheets.firstMatch
    XCTAssertTrue(saving.buttons["Save"].waitForExistence(timeout: 10))
    saving.buttons["Save"].click()
    waitUntil { app.windows.count == 1 }
    let remaining = app.windows.firstMatch.sheets.firstMatch
    XCTAssertTrue(remaining.buttons["Don’t Save"].waitForExistence(timeout: 10))
    remaining.buttons["Don’t Save"].click()
    waitUntil { app.state == .notRunning }
    twoWindowJourney(app)
  }

  // #2938: two windows edit one saved Draft in the page. The window that saves second keeps its
  // version as a conflicting copy, and its close button asks as Command-W does.
  private func twoWindowJourney(_ app: XCUIApplication) {
    app.launch()
    let first = app.windows["Inbox 1"]
    let original = NSPredicate(
      format: "label BEGINSWITH %@ AND label CONTAINS %@", "Draft.", "Native close")
    let copy = NSPredicate(
      format: "label BEGINSWITH %@ AND label CONTAINS %@", "Conflicting Draft.", "Native close")
    openDraft(first, original)
    app.typeKey("n", modifierFlags: [.command, .option])
    let second = app.windows["Inbox 2"]
    XCTAssertTrue(second.waitForExistence(timeout: 15))
    openDraft(second, original)
    // The saved body, which each version must keep beside its own text.
    func keepsBody(_ window: XCUIElement) {
      for saved in ["Synthetic reply to local mail.", "Resumed", "After refusal"] {
        XCTAssertTrue(webText(saved, in: window).waitForExistence(timeout: 15))
      }
    }
    // Typing reaches the page of the window in front, at the end of its body.
    func append(_ value: String, in window: XCUIElement) {
      window.webViews.textViews["Message body"].click()
      window.typeKey(.downArrow, modifierFlags: .command)
      app.typeText(value)
      XCTAssertTrue(webText(value, in: window).waitForExistence(timeout: 10))
      keepsBody(window)
    }
    append(" Window B", in: second)
    app.menuBars.menuBarItems["Window"].click()
    app.menuItems["Inbox 1"].click()
    append(" Window A", in: first)
    saveOnClose(first)
    XCTAssertFalse(webText("Window A", in: second).exists)
    // Inbox 1 overlaps the close button of the window behind it.
    app.menuBars.menuBarItems["Window"].click()
    app.menuItems["Inbox 2"].click()
    let close = second.buttons[XCUIIdentifierCloseWindow]
    close.click()
    let sheet = second.sheets.firstMatch
    XCTAssertTrue(sheet.buttons["Save"].waitForExistence(timeout: 10))
    XCTAssertTrue(sheet.buttons["Don’t Save"].exists)
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    XCTAssertTrue(webText("Window B", in: second).exists)
    keepsBody(second)
    close.click()
    XCTAssertTrue(sheet.buttons["Save"].waitForExistence(timeout: 10))
    sheet.buttons["Save"].click()
    XCTAssertTrue(second.waitForNonExistence(timeout: 20))
    XCTAssertTrue(first.buttons.matching(copy).firstMatch.waitForExistence(timeout: 20))
    // Both versions survive a relaunch, each in its own Draft.
    app.terminate()
    app.launch()
    openDraft(first, copy)
    XCTAssertTrue(webText("Window B", in: first).waitForExistence(timeout: 15))
    XCTAssertFalse(webText("Window A", in: first).exists)
    keepsBody(first)
    // Unchanged since it opened, so Close needs no save choice.
    first.buttons["Close"].click()
    waitUntil { first.webViews.count == 0 }
    openDraft(first, original)
    XCTAssertTrue(webText("Window A", in: first).waitForExistence(timeout: 15))
    XCTAssertFalse(webText("Window B", in: first).exists)
    keepsBody(first)
  }

  private func webText(_ value: String, in window: XCUIElement) -> XCUIElement {
    window.webViews.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", value))
      .firstMatch
  }

  // A Writing tools item of the AppKit menu the sparkles button opens. The menu shows the page
  // state from when it opened, so it reopens until a selection reported since enables the item.
  private func writingTool(
    _ name: String, in window: XCUIElement, of app: XCUIApplication
  ) -> XCUIElement {
    let tools = window.menuButtons["Writing tools"]
    XCTAssertTrue(tools.waitForExistence(timeout: 30))
    let action = app.menuItems[name]
    for _ in 0..<5 {
      tools.click()
      if action.waitForExistence(timeout: 5) && action.isEnabled { return action }
      window.typeKey(.escape, modifierFlags: [])
    }
    XCTFail("Writing tools never offered \(name)")
    return action
  }

  private func saveOnClose(_ window: XCUIElement) {
    window.buttons["Close"].click()
    let save = window.sheets.firstMatch.buttons["Save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.click()
    // A reader beside a reply keeps its own web view, so wait for the editor's body to go.
    XCTAssertTrue(window.webViews.textViews["Message body"].waitForNonExistence(timeout: 20))
  }

  // #819: Command-B formats the selection in the page, Command-Z and Shift-Command-Z step the
  // page's history, and an accepted rewrite is one edit that one Undo reverts.
  private func formattingJourney(_ app: XCUIApplication, typed: XCUIElement) {
    let window = app.windows["Inbox 1"]
    // Select the whole body, so every word of it is bold when the Draft reopens.
    typed.click()
    window.typeKey("a", modifierFlags: .command)
    window.typeKey("b", modifierFlags: .command)
    let numbered = window.buttons["Numbered List"]
    numbered.click()
    // The page draws the number with CSS (#2884), so the bar's selected list shows the list item.
    waitUntil { numbered.isSelected }
    window.typeKey("z", modifierFlags: .command)
    window.typeKey("z", modifierFlags: .command)
    waitUntil { !numbered.isSelected }
    window.typeKey("z", modifierFlags: [.command, .shift])
    window.typeKey("z", modifierFlags: [.command, .shift])
    waitUntil { numbered.isSelected }
    reopenDraft(app)
    webText("Evaluation paragraph", in: window).doubleClick()
    waitUntil { window.buttons["Bold"].isSelected && window.buttons["Numbered List"].isSelected }
    // #1568: Select All starts outside the list item, and the bar still shows the list selected.
    window.typeKey("a", modifierFlags: .command)
    for _ in 0..<3 {
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      XCTAssertTrue(window.buttons["Numbered List"].isSelected)
    }
    // The text's centre falls on the space between its words, which selects no text.
    let firstWord = {
      window.webViews.staticTexts.firstMatch.coordinate(
        withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
    }
    assistanceRoundTrips(
      app, result: "Synthetic rewrite of local mail.", apply: "Replace your text with this rewrite",
      boldAfterApply: true
    ) {
      firstWord().doubleClick()
      self.writingTool("Rewrite the selected text", in: window, of: app).click()
    }
    assistanceRoundTrips(
      app, result: "Synthetic rewrite of local mail.", apply: "Replace your text with this rewrite",
      boldAfterApply: false
    ) {
      window.webViews.textViews["Message body"].click()
      self.writingTool("Rewrite the message body", in: window, of: app).click()
    }
    // #1625: Generate a Draft asks from its prompt alone and inserts the result at the caret.
    assistanceRoundTrips(
      app, result: "Synthetic rewrite of local mail.", apply: "Insert this draft at the cursor",
      boldAfterApply: false
    ) {
      window.webViews.textViews["Message body"].click()
      self.writingTool("Generate a draft from a description of what to write", in: window, of: app)
        .click()
      let generate = app.buttons["Generate a draft from this description"]
      XCTAssertTrue(generate.waitForExistence(timeout: 10))
      XCTAssertFalse(generate.isEnabled)
      // The prompt field has keyboard focus when the popover opens.
      app.typeText("confirm Thursday")
      waitUntil { generate.isEnabled }
      app.typeText("\r")
    }
    assistanceRoundTrips(
      app, result: "Synthetic translation of local mail.",
      apply: "Replace the selected text with this translation", boldAfterApply: false
    ) {
      firstWord().doubleClick()
      // Translate To opens its submenu of the device's languages.
      self.writingTool("Translate the selected text", in: window, of: app).hover()
      let german = app.menuItems["Translate into German"]
      XCTAssertTrue(german.waitForExistence(timeout: 10))
      german.click()
    }
    evaluationLinkJourney(app)
    window.buttons["Close"].click()
    waitUntil { window.webViews.count == 0 }
    // Reopening the Draft left the window on Drafts; the message is in the Inbox.
    window.buttons["All Inboxes"].click()
    window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Garden plans for spring"))
      .firstMatch.click()
    window.buttons["Reply"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    assistanceRoundTrips(
      app, result: "Synthetic reply to local mail.",
      apply: "Replace your reply with this suggestion",
      draft: "Garden plans for spring", numbered: false, boldAfterApply: false
    ) {
      self.writingTool("Suggest a reply to the quoted message", in: window, of: app).click()
    }
  }

  // #2876: the Link Editor links the translated paragraph as one edit that one Undo reverts and
  // Redo restores, and the link and its destination survive Save, relaunch and reopening.
  private func evaluationLinkJourney(_ app: XCUIApplication) {
    let window = app.windows["Inbox 1"]
    let body = window.webViews.textViews["Message body"]
    let pageText = { body.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? "" } }
    // WebKit reads the list item's CSS number (#2884) as texts before the paragraph's, "1" and ".".
    let paragraph = { (texts: [String]) in String(texts.joined().trimmingPrefix("1.")) }
    let unlinked = pageText()
    let link = body.links.firstMatch
    // The one link in the page holds the whole paragraph, not part of it.
    let linked = {
      body.links.count == 1
        && link.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? "" }.joined()
          == paragraph(unlinked)
    }
    let addLink = window.buttons["Add Link"]
    let edit = window.buttons["Edit Link"]
    let destination = app.textFields["Link"]
    // Select the paragraph from its first character to its last, inside its one block.
    webText("Synthetic translation of local mail.", in: window).click()
    window.typeKey(.upArrow, modifierFlags: .command)
    window.typeKey(.downArrow, modifierFlags: [.command, .shift])
    waitUntil { addLink.isEnabled }
    addLink.click()
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    waitForFocus(destination)
    XCTAssertEqual(destination.value as? String, "")
    XCTAssertEqual(app.textFields["Text"].value as? String, paragraph(unlinked))
    XCTAssertFalse(app.buttons["Remove Link"].exists)
    app.typeText("https://example.com/evaluation")
    let apply = app.buttons["Apply"]
    waitUntil { apply.isEnabled }
    apply.click()
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    waitUntil(linked)
    // Edit Link offers Remove Link and the saved destination; Escape changes nothing.
    let editLink = { (shot: String) in
      self.waitUntil { edit.isEnabled }
      edit.click()
      XCTAssertTrue(app.buttons["Remove Link"].waitForExistence(timeout: 10))
      XCTAssertEqual(destination.value as? String, "https://example.com/evaluation")
      let capture = XCTAttachment(screenshot: window.screenshot())
      capture.name = shot
      capture.lifetime = .keepAlways
      self.add(capture)
      app.typeKey(.escape, modifierFlags: [])
      XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    }
    editLink("Evaluation Edit Link")
    waitUntil { window.buttons["Undo"].isEnabled }
    window.buttons["Undo"].click()
    waitUntil { !link.exists && pageText() == unlinked }
    waitUntil { window.buttons["Redo"].isEnabled }
    window.buttons["Redo"].click()
    waitUntil(linked)
    reopenDraft(app)
    waitUntil(linked)
    // A click puts the caret in the reopened link, which the page never opens.
    link.click()
    editLink("Evaluation Edit Link after relaunch")
  }

  private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 20) {
    let met = NSPredicate { _, _ in condition() }
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [XCTNSPredicateExpectation(predicate: met, object: nil)], timeout: timeout),
      .completed)
  }

  private func reopenDraft(_ app: XCUIApplication, titled title: String = "") {
    let window = app.windows["Inbox 1"]
    saveOnClose(window)
    app.terminate()
    app.launch()
    // A Draft row names its subject; without a title, the only Draft so far.
    // CONTAINS never matches an empty string, so an untitled reopen matches the prefix alone.
    openDraft(
      window,
      title.isEmpty
        ? NSPredicate(format: "label BEGINSWITH %@", "Draft.")
        : NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Draft.", title))
  }

  // The sidebar's Drafts row shows the Drafts screen, the only list of Drafts (#3966).
  private func showDrafts(_ window: XCUIElement) {
    let drafts = window.buttons["Drafts"]
    // Restoring the session after a launch can take a while on a loaded host.
    XCTAssertTrue(drafts.waitForExistence(timeout: 45))
    drafts.click()
  }

  private func openDraft(_ window: XCUIElement, _ label: NSPredicate) {
    showDrafts(window)
    let draft = window.buttons.matching(label).firstMatch
    // Restoring the session after a launch can take a while on a loaded host.
    XCTAssertTrue(draft.waitForExistence(timeout: 45))
    // Rows can still move while the restored list settles; tap the row once it stays in place.
    var placed = draft.frame
    for _ in 0..<10 {
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      if draft.frame == placed { break }
      placed = draft.frame
    }
    draft.click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
  }

  private func assistanceRoundTrips(
    _ app: XCUIApplication, result: String, apply: String, draft title: String = "",
    numbered: Bool = true, boldAfterApply: Bool, start: () -> Void
  ) {
    let window = app.windows["Inbox 1"]
    // The editor's text alone: a reader beside a reply shows its message in a web view too.
    let body = {
      window.webViews.textViews["Message body"].staticTexts.allElementsBoundByIndex
        .map { $0.value as? String ?? "" }
    }
    for leaveUndone in [true, false] {
      let original = body()
      let originalBold = window.buttons["Bold"].isSelected
      start()
      // The selectable result is a native text view holding it as its value.
      let shown = window.textViews.matching(NSPredicate(format: "value == %@", result)).firstMatch
      XCTAssertTrue(shown.waitForExistence(timeout: 15))
      let accept = window.buttons[apply]
      XCTAssertTrue(accept.waitForExistence(timeout: 15))
      accept.click()
      waitUntil { body() != original }
      waitUntil { body().joined(separator: " ").contains(result) }
      let accepted = body()
      waitUntil {
        window.buttons["Numbered List"].isSelected == numbered
          && window.buttons["Bold"].isSelected == boldAfterApply
      }
      waitUntil { window.buttons["Undo"].isEnabled }
      window.buttons["Undo"].click()
      waitUntil { body() == original }
      waitUntil {
        window.buttons["Numbered List"].isSelected == numbered
          && window.buttons["Bold"].isSelected == originalBold
      }
      if !leaveUndone {
        waitUntil { window.buttons["Redo"].isEnabled }
        window.buttons["Redo"].click()
        waitUntil { body() == accepted }
        waitUntil {
          window.buttons["Numbered List"].isSelected == numbered
            && window.buttons["Bold"].isSelected == boldAfterApply
        }
      }
      reopenDraft(app, titled: title)
      // The reopened page replaces any editor shown at launch once it has loaded.
      let expected = leaveUndone ? original : accepted
      waitUntil { body() == expected }
      let expectedBold = leaveUndone ? originalBold : boldAfterApply
      waitUntil {
        window.buttons["Numbered List"].isSelected == numbered
          && window.buttons["Bold"].isSelected == expectedBold
      }
    }
  }

  // A new device of an existing account waits until a trusted device approves it; signing in alone
  // admits nothing, so Gmail authorization appears only afterwards.
  private func enrollmentJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    XCTAssertTrue(first.buttons["Sign in with Google"].waitForExistence(timeout: 20))
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(text("Approve this device", in: first).waitForExistence(timeout: 15))
    XCTAssertTrue(enrollmentCode(in: first).exists)
    XCTAssertFalse(recoveryKey(in: first).exists)
    XCTAssertFalse(first.buttons["Gmail"].exists)
    XCTAssertFalse(first.buttons["Choose Another Google Mailbox"].exists)
    let mailboxes = "Encrypted mailbox list: alex@example.invalid."
    XCTAssertFalse(text(mailboxes, in: first).exists)
    // The synthetic trusted device approves with the code shown on this device.
    first.buttons["Check for Approval"].click()
    XCTAssertTrue(text("Sync is on", in: first).waitForExistence(timeout: 15))
    XCTAssertTrue(text(mailboxes, in: first).exists)
    // Gmail on this device still needs its own authorization.
    XCTAssertTrue(first.buttons["Gmail"].exists)
    app.terminate()
    app.launch()
    let relaunched = app.windows["Inbox 1"]
    XCTAssertTrue(text("Sync is on", in: relaunched).waitForExistence(timeout: 15))
    XCTAssertTrue(text(mailboxes, in: relaunched).waitForExistence(timeout: 15))
    XCTAssertFalse(enrollmentCode(in: relaunched).exists)
  }

  // Without a trusted device, the Recovery Key admits this device and unlocks the account's keys.
  private func recoveryJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    XCTAssertTrue(first.buttons["Sign in with Google"].waitForExistence(timeout: 20))
    first.buttons["Sign in with Google"].click()
    XCTAssertTrue(text("Use your Recovery Key", in: first).waitForExistence(timeout: 15))
    XCTAssertTrue(enrollmentCode(in: first).exists)
    XCTAssertFalse(first.buttons["Gmail"].exists)
    let mailboxes = "Encrypted mailbox list: alex@example.invalid."
    XCTAssertFalse(text(mailboxes, in: first).exists)
    let entry = first.textFields["Recovery Key"]
    // A key with one changed character unlocks nothing.
    entry.click()
    entry.typeText("100G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG")
    first.buttons["Unlock with Recovery Key"].click()
    XCTAssertTrue(
      text("does not unlock this Unwired account", in: first).waitForExistence(timeout: 15))
    XCTAssertTrue(text("Approve this device", in: first).exists)
    entry.click()
    entry.typeKey("a", modifierFlags: .command)
    entry.typeText("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG")
    first.buttons["Unlock with Recovery Key"].click()
    XCTAssertTrue(text("Sync is on", in: first).waitForExistence(timeout: 15))
    XCTAssertTrue(text(mailboxes, in: first).exists)
    XCTAssertFalse(enrollmentCode(in: first).exists)
    // Gmail on this device still needs its own authorization.
    XCTAssertTrue(first.buttons["Gmail"].exists)
    app.terminate()
    app.launch()
    let relaunched = app.windows["Inbox 1"]
    XCTAssertTrue(text("Sync is on", in: relaunched).waitForExistence(timeout: 15))
    XCTAssertTrue(text(mailboxes, in: relaunched).waitForExistence(timeout: 15))
    XCTAssertFalse(relaunched.textFields["Recovery Key"].exists)
  }

  // #1130: a link asks in an AppKit sheet on its own window, showing the full destination as
  // selectable text. Escape and Cancel close it without acting, and Command-K stays closed behind
  // it. A flagged link's first button, Cancel, is the default and answers Escape too. Nothing is
  // opened or copied: either would reach the desktop's browser or pasteboard.
  private func linkSheetJourney(_ app: XCUIApplication, window: XCUIElement) throws {
    let sheet = window.sheets.firstMatch
    // AppKit exposes the alert's texts as values.
    func shows(_ value: String) -> Bool {
      sheet.descendants(matching: .any).matching(NSPredicate(format: "value == %@", value))
        .firstMatch.exists
    }
    func ask(_ link: String, title: String, destination: String, buttons: [String]) {
      window.links.matching(identifier: "message-link-control")
        .matching(NSPredicate(format: "label == %@", link)).firstMatch.click()
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      XCTAssertTrue(shows(title))
      XCTAssertTrue(shows(destination))
      // AppKit lists the buttons in no fixed order, beside an untitled scroller.
      XCTAssertEqual(
        Set(sheet.buttons.allElementsBoundByIndex.map(\.title).filter { !$0.isEmpty }), Set(buttons)
      )
    }
    let garden = "https://example.invalid/garden"
    ask(
      "garden plan", title: "Open this link in your browser?", destination: garden,
      buttons: ["Open Link", "Cancel"])
    app.typeKey("k", modifierFlags: .command)
    XCTAssertFalse(window.textFields["Type a command"].waitForExistence(timeout: 2))
    XCTAssertTrue(sheet.exists)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    ask(
      "garden plan", title: "Open this link in your browser?", destination: garden,
      buttons: ["Open Link", "Cancel"])
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    let flagged = "https://garden.example.invalid/order"
    let seeds = "https://seeds.example.invalid/order"
    let caution = "This link may not be what it seems"
    for key in [XCUIKeyboardKey.escape, .return] {
      ask(flagged, title: caution, destination: seeds, buttons: ["Cancel", "Copy Link", "Proceed"])
      if key == .escape { try audit(app, "Link sheet") }
      app.typeKey(key, modifierFlags: [])
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    }
    // Focus returns to the window, whose Command Palette opens again.
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(window.textFields["Type a command"].waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(window.textFields["Type a command"].waitForNonExistence(timeout: 10))
  }

  // #1225: removing a Mail Profile asks in a sheet on Settings, where Cancel is the default button
  // that Escape and Return answer; only Remove removes it.
  private func profileRemovalJourney(_ app: XCUIApplication, settings: XCUIElement) {
    let sheet = settings.sheets.firstMatch
    settings.buttons["Profiles"].click()
    settings.buttons["Add Profile…"].click()
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    sheet.textFields.firstMatch.click()
    sheet.typeText("Travel")
    sheet.buttons["Create"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    let travel = settings.buttons["Travel"]
    XCTAssertTrue(travel.waitForExistence(timeout: 15))
    travel.click()
    // #1619: a new Mail Profile is Graphite with its First Letter; each pop-up's AppKit menu
    // owns the choice.
    for (label, from, to) in [("Color", "Graphite", "Blue"), ("Icon", "First Letter", "Airplane")] {
      let popUp = settings.popUpButtons[label]
      XCTAssertTrue(popUp.waitForExistence(timeout: 15))
      XCTAssertEqual(popUp.value as? String, from)
      popUp.click()
      let item = app.menuItems[to]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      item.click()
      waitUntil { popUp.value as? String == to }
    }
    let remove = settings.buttons["Remove Profile…"]
    func ask() {
      XCTAssertTrue(remove.waitForExistence(timeout: 15))
      remove.click()
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      // AppKit exposes the alert's texts as values.
      XCTAssertTrue(
        sheet.descendants(matching: .any).matching(
          NSPredicate(format: "value == %@", "Remove “Travel”?")
        )
        .firstMatch.exists)
      XCTAssertEqual(
        Set(sheet.buttons.allElementsBoundByIndex.map(\.title).filter { !$0.isEmpty }),
        ["Cancel", "Remove"])
    }
    for key in [XCUIKeyboardKey.escape, .return] {
      ask()
      app.typeKey(key, modifierFlags: [])
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
      XCTAssertTrue(travel.exists)
    }
    ask()
    sheet.buttons["Remove"].click()
    XCTAssertTrue(travel.waitForNonExistence(timeout: 15))
  }

  // Linking verifies both identities; the Gmail grant never becomes a sign-in method.
  private func linkJourney(_ app: XCUIApplication, first: XCUIElement) {
    XCTAssertTrue(first.buttons["Continue"].waitForExistence(timeout: 20))
    first.buttons["Continue"].click()
    XCTAssertTrue(first.buttons["Sign in with Apple"].waitForExistence(timeout: 20))
    first.buttons["Sign in with Apple"].click()
    XCTAssertTrue(first.buttons["Gmail"].waitForExistence(timeout: 15))
    first.buttons["Gmail"].click()
    XCTAssertTrue(text("connected on this device", in: first).waitForExistence(timeout: 15))
    XCTAssertTrue(text("Only Apple opens this Unwired account", in: first).exists)
    first.buttons["Link Google Sign-In"].click()
    let linked = "Sign in with Apple or Google to open this Unwired account."
    XCTAssertTrue(text(linked, in: first).waitForExistence(timeout: 15))
    XCTAssertFalse(first.buttons["Link Google Sign-In"].exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(text(linked, in: app.windows["Inbox 1"]).waitForExistence(timeout: 15))
  }

  // Keep language changes, window menus, and relaunch in one native journey, through the sign-in
  // page's Language pop-up, whose AppKit menu owns the choice (#1196).
  func testLanguagePreferenceAcrossWindowsAndRelaunch() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    // Every launch starts from one new window, whatever AppKit saved at the previous quit. Unlike
    // the other journeys, it leaves `interfaceLanguage` unpinned: the pop-up's choice must apply.
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    // Past Welcome, the sign-in page of `window` ends with the Language pop-up.
    func language(in window: XCUIElement) -> XCUIElement {
      XCTAssertTrue(window.buttons["Continue"].waitForExistence(timeout: 30))
      window.buttons["Continue"].click()
      let popUp = window.popUpButtons["Language"]
      XCTAssertTrue(popUp.waitForExistence(timeout: 15))
      return popUp
    }
    func choose(_ title: String, from popUp: XCUIElement) {
      popUp.click()
      let item = app.menuItems[title]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      item.click()
      waitUntil { popUp.value as? String == title }
    }
    let first = app.windows["Inbox 1"]
    let firstLanguage = language(in: first)
    choose("English", from: firstLanguage)
    app.typeKey("n", modifierFlags: [.command, .option])
    let second = app.windows["Inbox 2"]
    let secondLanguage = language(in: second)
    XCTAssertEqual(secondLanguage.value as? String, "English")
    for preference in ["System Default", "English", "System Default", "English"] {
      choose(preference, from: secondLanguage)
      waitUntil { firstLanguage.value as? String == preference }
      assertWindowMenu(app, titles: ["Inbox 1", "Inbox 2"])
    }
    app.menuBars.menuBarItems["Window"].click()
    app.menuItems["Inbox 2"].click()
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(second.waitForNonExistence(timeout: 10))
    assertWindowMenu(app, titles: ["Inbox 1"])
    app.terminate()
    app.launch()
    let relaunched = language(in: first)
    XCTAssertEqual(relaunched.value as? String, "English")
    choose("System Default", from: relaunched)
    app.menuBars.menuBarItems["File"].click()
    XCTAssertTrue(app.menuItems["New Window"].exists)
    app.typeKey(.escape, modifierFlags: [])
  }

  private func assertWindowMenu(
    _ app: XCUIApplication, titles: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    app.menuBars.menuBarItems["Window"].click()
    // A window's entry carries its name as the title, with no label, and its action as the
    // identifier.
    let entries = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Inbox "))
    XCTAssertEqual(entries.count, titles.count, file: file, line: line)
    for title in titles {
      let entry = entries.matching(NSPredicate(format: "title == %@", title))
      XCTAssertEqual(entry.count, 1, file: file, line: line)
    }
    XCTAssertFalse(app.menuItems["Merge All Windows"].exists, file: file, line: line)
    app.typeKey(.escape, modifierFlags: [])
  }

  // Keep the existing single-process lifecycle journey together.
  func testIndependentWindowsCloseReopenAndQuit() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    // The sandboxed session writes the runner-created record; this external probe only reads it.
    let evidence = appURL.deletingLastPathComponent().appending(path: "lifecycle.jsonl")
    addTeardownBlock { [self] in
      if let data = try? Data(contentsOf: evidence) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "Lifecycle events"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }
    let app = XCUIApplication(url: appURL)
    // Every launch starts from one new window, whatever AppKit saved at the previous quit.
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = evidence.path
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }

    // The reader names its sender as one text, "Maya Chen, maya@example.com".
    func address(_ window: XCUIElement, _ value: String) -> XCUIElement {
      window.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", ", " + value)).firstMatch
    }
    let first = app.windows["Inbox 1"]
    XCTAssertTrue(first.waitForExistence(timeout: 30))
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-link" {
      linkJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-enrollment" {
      enrollmentJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-recovery" {
      recoveryJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-revocation" {
      revocationJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-revoked" {
      revokedJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-removal" {
      removalJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-draft-editor" {
      // XCTest's default ten minutes stays below the runner's maximum otherwise.
      executionTimeAllowance = 900
      draftEditorJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"] == "registration-invitation" {
      invitationJourney(app, first: first)
      return
    }
    if environment["UNWIRED_TEST_SCENARIO"]?.hasPrefix("registration-") == true {
      registrationJourney(
        app, first: first, apple: environment["UNWIRED_TEST_SCENARIO"] == "registration-apple")
      return
    }
    let maya = first.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Maya Chen"))
      .firstMatch
    XCTAssertTrue(maya.waitForExistence(timeout: 20))
    maya.click()
    XCTAssertTrue(address(first, "maya@example.com").waitForExistence(timeout: 10))
    // A summary runs only when asked, through the packaged assistance bridge, whose synthetic
    // model answers in this build.
    first.buttons["Summarize this message"].click()
    let summary = NSPredicate(format: "value == %@", "Synthetic summary of local mail.")
    XCTAssertTrue(first.textViews.matching(summary).firstMatch.waitForExistence(timeout: 10))
    // Translate is one click into the app language; its arrow chooses another, which it names.
    func shows(_ text: String) -> Bool {
      first.textViews.matching(NSPredicate(format: "value == %@", text)).firstMatch
        .waitForExistence(timeout: 10)
    }
    first.buttons["Translate this message"].click()
    XCTAssertTrue(
      text("Translation into English · On device", in: first).waitForExistence(timeout: 10))
    XCTAssertTrue(shows("Synthetic translation of local mail."))
    first.buttons["Translate Into"].click()
    XCTAssertFalse(app.menuItems["Translate into English"].exists)
    app.menuItems["Translate into German"].click()
    XCTAssertTrue(
      text("Translation into German · On device", in: first).waitForExistence(timeout: 10))
    XCTAssertTrue(first.buttons["Translate into German"].exists)
    first.buttons["Show the original message and forget the translation"].click()
    XCTAssertTrue(first.buttons["Translate Into"].waitForExistence(timeout: 10))
    app.typeKey("n", modifierFlags: [.command, .option])
    let second = app.windows["Inbox 2"]
    XCTAssertTrue(second.waitForExistence(timeout: 10))
    let oliver = second.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Oliver Park"))
      .firstMatch
    XCTAssertTrue(oliver.waitForExistence(timeout: 10))
    oliver.click()
    XCTAssertTrue(address(second, "oliver@example.com").waitForExistence(timeout: 10))
    XCTAssertTrue(address(first, "maya@example.com").exists)
    // Opening it read it, in both windows.
    XCTAssertTrue(second.buttons["Mark as Unread"].waitForExistence(timeout: 10))
    XCTAssertTrue(
      first.buttons["Oliver Park. Saturday, by the river?"].waitForExistence(timeout: 10))
    XCTAssertFalse(address(second, "maya@example.com").exists)

    app.menuBars.menuBarItems["Window"].click()
    app.menuItems["Inbox 1"].click()
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(first.waitForNonExistence(timeout: 10))
    XCTAssertTrue(address(second, "oliver@example.com").exists)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(second.waitForNonExistence(timeout: 10))
    XCTAssertNotEqual(app.state, .notRunning)

    func events() throws -> [Event] {
      try String(contentsOf: evidence, encoding: .utf8).split(separator: "\n").compactMap {
        try? JSONDecoder().decode(Event.self, from: Data($0.utf8))
      }
    }
    let lastClose = try XCTUnwrap(events().last { $0.event == "window-close" })
    let workContinues = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard let records = try? events() else { return false }
        return records.contains {
          $0.event == "work" && $0.windows == 0 && $0.workTicks > lastClose.workTicks
        }
      }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [workContinues], timeout: 10), .completed)

    // Activating an already running app follows the Dock/Finder reopen path.
    let opener = Process()
    opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    opener.arguments = [appURL.path]
    try opener.run()
    opener.waitUntilExit()
    XCTAssertEqual(opener.terminationStatus, 0)
    let reopened = app.windows["Inbox 3"]
    XCTAssertTrue(reopened.waitForExistence(timeout: 10))
    XCTAssertTrue(
      reopened.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "No Thread Selected")
      ).firstMatch.waitForExistence(timeout: 10))
    reopened.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Oliver Park")).firstMatch
      .click()
    XCTAssertTrue(address(reopened, "oliver@example.com").waitForExistence(timeout: 10))
    app.menuBars.menuBarItems["Unwired Mail"].click()
    app.menuItems["Quit Unwired Mail"].click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    let records = try events()
    let quit = try XCTUnwrap(records.lastIndex { $0.event == "quit" })
    XCTAssertFalse(records.suffix(from: quit).contains { $0.event == "work" })
    XCTAssertEqual(Set(records.map(\.pid)).count, 1)
    XCTAssertEqual(Set(records.map(\.session)).count, 1)
    XCTAssertEqual(records.filter { $0.event == "launch" }.count, 1)
    app.launch()
    let restored = app.windows["Inbox 1"].buttons["Oliver Park. Saturday, by the river?"]
    XCTAssertTrue(restored.waitForExistence(timeout: 30))
    XCTAssertFalse(restored.label.hasPrefix("Unread."))
    restored.click()
    XCTAssertTrue(app.windows["Inbox 1"].buttons["Mark as Unread"].waitForExistence(timeout: 10))

  }

  // #2957: the memory of the app and of each process macOS holds it responsible for, WebKit's
  // among them, with no composer, one and four, each body holding the same pasted paragraph. The
  // registration-performance build has the current composer, the registration-draft-editor build
  // the Draft editor page. No budget applies, so the readings are reported, not judged.
  func testComposerMemory() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    let page = environment["UNWIRED_TEST_SCENARIO"] == "registration-draft-editor"
    if !page { XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance") }
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let first = app.windows["Inbox 1"]
    if page {
      XCTAssertTrue(first.waitForExistence(timeout: 30))
      draftEditorSignIn(first)
    } else {
      performanceSetup(app, window: first)
    }
    // One paragraph of 50,007 characters.
    let paragraph =
      String(repeating: "Memory paragraph text for both composers. ", count: 1190)
      + "End of the memory paragraph"
    // Give the person their pasteboard back unless something else has written it since.
    let pasteboard = NSPasteboard.general
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    pasteboard.clearContents()
    pasteboard.setString(paragraph, forType: .string)
    let written = pasteboard.changeCount
    addTeardownBlock {
      guard pasteboard.changeCount == written else { return }
      pasteboard.clearContents()
      pasteboard.writeObjects(saved)
    }
    func compose(in window: XCUIElement) {
      window.buttons["New Message"].click()
      let message = NSPredicate(format: "label == %@", page ? "Message body" : "Message")
      let body = (page ? window.webViews.textViews : window.textViews).matching(message).firstMatch
      XCTAssertTrue(body.waitForExistence(timeout: 15))
      // The page's toolbar appears once the page is ready and moves the page down.
      XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
      body.click()
      app.typeKey("v", modifierFlags: .command)
      // The whole paragraph must arrive. The current composer's body drops its "Message" label
      // once it holds text.
      let shown =
        page
        ? webText(paragraph, in: window)
        : window.textViews.matching(NSPredicate(format: "value == %@", paragraph)).firstMatch
      XCTAssertTrue(shown.waitForExistence(timeout: 30))
    }
    // Each state is read three times, a second apart; its increase compares the median totals.
    var states: [[String: Any]] = []
    func read(_ state: String) throws {
      var readings: [[String: Any]] = []
      var totals: [UInt64] = []
      for index in 0..<3 {
        if index > 0 { Thread.sleep(forTimeInterval: 1) }
        let processes = try footprints(of: appURL)
        // The page draws in WebKit's content process, which must be among those read.
        if page && state != "no-composer" {
          XCTAssertTrue(
            processes.contains { $0.name == "com.apple.WebKit.WebContent" },
            "No WebKit content process for \(state)")
        }
        let total = processes.map(\.bytes).reduce(0, +)
        totals.append(total)
        readings.append([
          "totalBytes": total,
          "processes": processes.map { ["name": $0.name, "pid": $0.pid, "bytes": $0.bytes] },
        ])
      }
      let median = totals.sorted()[1]
      let baseline = states.first?["medianTotalBytes"] as? UInt64 ?? median
      states.append([
        "state": state, "readings": readings, "medianTotalBytes": median,
        "increaseBytes": Int64(median) - Int64(baseline),
      ])
    }
    try read("no-composer")
    compose(in: first)
    try read("one-composer")
    for number in 2...4 {
      app.typeKey("n", modifierFlags: [.command, .option])
      let window = app.windows["Inbox \(number)"]
      XCTAssertTrue(window.buttons["New Message"].waitForExistence(timeout: 15))
      compose(in: window)
    }
    try read("four-composers")
    let lines = states.map { state in
      json(state.merging(["composer": page ? "page" : "current"]) { $1 })
    }
    print(lines.map { "PERFORMANCE \($0)" }.joined(separator: "\n"))
    let attachment = XCTAttachment(
      data: Data("[\(lines.joined(separator: ","))]".utf8), uniformTypeIdentifier: "public.json")
    attachment.name = "Composer memory"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // The physical footprint, as `footprint` reports it, of the app at `appURL` and of each process
  // macOS holds the app responsible for, such as its WebKit processes.
  private func footprints(of appURL: URL) throws -> [(name: String, pid: Int32, bytes: UInt64)] {
    var pids = [pid_t](repeating: 0, count: 16_384)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    func path(_ pid: pid_t) -> String? {
      var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
      return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }
    let executables = appURL.resolvingSymlinksInPath().path + "/Contents/MacOS/"
    let running = pids.prefix(Int(max(count, 0))).filter { $0 > 0 }
    let app = try XCTUnwrap(
      running.first { path($0)?.hasPrefix(executables) == true }, "The app is not running")
    return try running.filter { $0 == app || responsiblePID($0) == app }.map { pid in
      var usage = rusage_info_v4()
      let result = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
          proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
      }
      let name = try XCTUnwrap(path(pid), "Process \(pid) ended while it was read")
      XCTAssertEqual(result, 0, "No footprint for \(name)")
      return (URL(fileURLWithPath: name).lastPathComponent, pid, usage.ri_phys_footprint)
    }
  }

  // #4317: use the same release-to-render clock as the maintained journey. The pilot has
  // no provider body path. Its seed launch fills both caches before the first timed launch.
  func testSwiftPilotPerformance() throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let url = URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"]))
    let evidence = url.deletingLastPathComponent().appending(path: "lifecycle.jsonl")
    let app = XCUIApplication(url: url)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = evidence.path
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows.firstMatch
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    let outlook = row("Outlook update 001")
    let gmail = row("Gmail update 001")
    // XCUITest evaluates its queries on the app's main thread, and the first one in a new window can
    // block it for over 100 ms (#4714). The stall check reads launches that nothing queries.
    var quiet = [ClosedRange<Double>]()
    func launchQuietly(for seconds: Double) {
      app.terminate()
      let start = uptime()
      app.launch()
      Thread.sleep(forTimeInterval: seconds)
      quiet.append(start...uptime())
      XCTAssertTrue(outlook.exists && gmail.exists, "The list came after the stall check")
    }
    // The first launch fills the cache before it builds the Inbox.
    launchQuietly(for: 10)

    var groups = [PerformanceGroup]()
    func measure(_ name: String, _ count: Int, _ sample: (Int) -> (Double, Double)) {
      let before = firstQueryResults
      let windows = (0..<count).map(sample)
      groups.append(
        (name, name == "launch-to-first-list" ? 1000 : 200, windows, firstQueryResults - before, [])
      )
    }
    measure("launch-to-first-list", 10) { _ in
      app.terminate()
      let start = uptime()
      app.launch()
      // The sidebar joins the window after the list.
      return (start, until(outlook, from: start, and: gmail, window.buttons["All Inboxes"]))
    }

    for _ in 0..<10 { launchQuietly(for: 3) }

    let views = [
      "Inbox. In casey@example.invalid", "Inbox. In other@example.invalid", "All Inboxes",
    ]
    func show(_ index: Int) -> (Double, Double) {
      let start = uptime()
      window.buttons[views[index]].click()
      if index == 2 { return (start, until(outlook, from: start, and: gmail)) }
      return (
        start,
        until(index == 0 ? outlook : gmail, from: start, without: index == 0 ? gmail : outlook)
      )
    }
    func open(_ prefix: String, _ index: Int) -> (Double, Double) {
      let subject = String(format: "\(prefix) update %03d", index % 5 + 1)
      let start = uptime()
      row(subject).click()
      return (start, until(webText("\(subject) body.", in: window), from: start))
    }
    let providers = ["Outlook", "Gmail"]
    for (index, provider) in providers.enumerated() {
      _ = show(index)
      for message in 0..<5 { _ = open(provider, message) }
    }
    _ = show(2)
    measure("cached-mailbox-switch", 21) { show($0 % 3) }
    for (index, provider) in providers.enumerated() {
      _ = show(index)
      measure("pilot-body \(provider)", 10) { open(provider, $0) }
    }
    let pid = try XCTUnwrap(
      NSWorkspace.shared.runningApplications.first {
        $0.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
      }?.processIdentifier)
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
      }
    }
    XCTAssertEqual(result, 0)
    print("PERFORMANCE peak footprint bytes \(usage.ri_lifetime_max_phys_footprint)")
    try reportPerformance(
      groups, evidence: evidence, overhead: queryOverhead(gmail), name: "Swift pilot")
    // #4714: building the first Inbox must not block the main thread.
    // Only the part of a stall after bootstrap counts: an earlier one can end just past it.
    struct Event: Decodable {
      let event: String
      let uptime, milliseconds: Double
    }
    let events = try String(contentsOf: evidence, encoding: .utf8).split(separator: "\n")
      .map { try JSONDecoder().decode(Event.self, from: Data($0.utf8)) }
    for launch in quiet {
      let events = events.filter { launch.contains($0.uptime) }
      let bootstrap = try XCTUnwrap(
        events.first { $0.event == "bootstrap" }?.uptime, "A launch recorded no bootstrap")
      // The window draws after this event, so a second must remain to see that stall.
      XCTAssertTrue(
        events.contains { $0.event == "built" && $0.uptime < launch.upperBound - 1000 },
        "The whole window came too late for the stall check")
      let stalls = events.filter {
        $0.event == "stall" && $0.uptime + $0.milliseconds - max($0.uptime, bootstrap) >= 100
      }
      XCTAssertEqual(stalls.map(\.milliseconds), [], "Stall after bootstrap")
    }
  }

  // #626: warm encrypted-cache timings on this Mac for the local-mail budgets, over the
  // registration-performance build's Gmail and Microsoft Inboxes and their 250 added Threads.
  // A click sample runs from the release the app recorded to the first accessibility query that
  // finds the rendered result; a launch sample from the launch request. Both include XCUITest's
  // queries, so they are upper bounds. A key or format bar sample runs from the key press or
  // button release to the body edit showing its result, all recorded by the app. The app also
  // records each main-thread stall of 100 ms or longer, which the samples' windows attribute.
  func testWarmCachePerformance() throws {
    continueAfterFailure = false
    executionTimeAllowance = 1200
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let evidence = appURL.deletingLastPathComponent().appending(path: "lifecycle.jsonl")
    let app = XCUIApplication(url: appURL)
    // Every launch starts from one new window, whatever AppKit saved at the previous quit.
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = evidence.path
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    func inbox(_ address: String) -> XCUIElement { window.buttons["Inbox. In \(address)"] }
    // Each mailbox's Inbox, its own messages the window shows, and the other mailbox's.
    let samples = [
      ("casey@example.invalid", "Outlook", "Gmail"), ("other@example.invalid", "Gmail", "Outlook"),
    ]
    .map { address, own, other in
      (address, (1...5).map { String(format: "\(own) update %03d", $0) }, "\(other) update")
    }
    func show(_ address: String, _ messages: [String], without other: String) {
      inbox(address).click()
      _ = until(row(messages[0]), from: uptime(), without: row(other))
    }
    // Opening each sample message once saves its body in the encrypted cache.
    for (address, messages, other) in samples {
      show(address, messages, without: other)
      for message in messages {
        row(message).click()
        XCTAssertTrue(body("\(message) body.", in: window).waitForExistence(timeout: 15))
      }
    }
    window.buttons["All Inboxes"].click()

    var groups: [PerformanceGroup] = []
    func measure(
      _ name: String, budget: Double, count: Int = 20, _ sample: (Int) -> (Double, Double)
    ) {
      let before = firstQueryResults
      let windows = (0..<count).map(sample)
      groups.append((name, budget, windows, firstQueryResults - before, []))
    }
    // Each relaunch reopens the encrypted cache of both mailboxes.
    measure("launch-to-first-list", budget: 1000, count: 10) { _ in
      app.terminate()
      let start = uptime()
      app.launch()
      return (start, until(row("Jordan Lee"), from: start, and: window.buttons["All Inboxes"]))
    }
    // All Inboxes aggregates every listed Thread of both mailboxes.
    let views = [
      (inbox("casey@example.invalid"), "Outlook update 001", "Gmail update 001"),
      (inbox("other@example.invalid"), "Gmail update 001", "Outlook update 001"),
      (window.buttons["All Inboxes"], "Outlook update 001", "Rowan Hale"),
    ]
    measure("cached-mailbox-switch", budget: 200, count: 21) { index in
      let (view, shown, required) = views[index % views.count]
      let start = uptime()
      view.click()
      // A mailbox's own Inbox no longer shows the other mailbox; All Inboxes shows both.
      return index % views.count == 2
        ? (start, until(row(shown), from: start, and: row(required)))
        : (start, until(row(shown), from: start, without: row(required)))
    }
    // Changing selection releases the previous reader's body; each open reads the encrypted cache.
    for (address, messages, other) in samples {
      show(address, messages, without: other)
      measure("cached-body \(address)", budget: 200, count: 10) { index in
        let message = messages[index % messages.count]
        let start = uptime()
        row(message).click()
        return (start, until(body("\(message) body.", in: window), from: start))
      }
    }
    // Each composer sample ends with Close; closing a composer used to abort this host (#1174).
    let subject = window.textFields["Subject"]
    func close() {
      window.buttons["Close"].click()
      XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    }
    measure("empty-composer", budget: 300, count: 10) { _ in
      let start = uptime()
      window.buttons["New Message"].click()
      let end = until(subject, from: start)
      close()
      return (start, end)
    }
    window.buttons["New Message"].click()
    XCTAssertTrue(subject.waitForExistence(timeout: 10))
    subject.click()
    subject.typeText("Warm composer")
    // Close asks to save the edit, and the Drafts screen lists the Draft once Save stores it (#1609).
    window.buttons["Close"].click()
    let save = window.sheets.firstMatch.buttons["Save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.click()
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    showDrafts(window)
    XCTAssertTrue(row("Draft. Warm composer").waitForExistence(timeout: 10))
    measure("warm-composer", budget: 200, count: 10) { _ in
      let start = uptime()
      row("Warm composer").click()
      let end = until(
        window.textFields.matching(NSPredicate(format: "value == %@", "Warm composer")).firstMatch,
        from: start)
      close()
      return (start, end)
    }
    window.buttons["New Message"].click()
    let message = window.textViews.matching(NSPredicate(format: "label == %@", "Message"))
      .firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 10))
    groups += typingSamples(app, window: window, body: message)
    let overhead = queryOverhead(window.buttons["New Message"])
    // The running app keeps appending probe records; read them only after it quits.
    app.terminate()
    try reportPerformance(groups, evidence: evidence, overhead: overhead)
  }

  // #2962: the performance journey's typing and formatting feedback in either composer, from the
  // same empty new message: the current composer in a registration-performance build, the Draft
  // editor page in a registration-draft-editor build. The page's injected probe writes its edits
  // and their rendering updates as the text view probe does (page-typing-probe.ts).
  func testTypingResponse() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    let page = environment["UNWIRED_TEST_SCENARIO"] == "registration-draft-editor"
    if !page { XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance") }
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let evidence = appURL.deletingLastPathComponent().appending(path: "lifecycle.jsonl")
    let app = XCUIApplication(url: appURL)
    // With the system's inline predictions on, the three synthesized key presses after "feedb"
    // reached the page about 5 s late and never reached the app’s key monitor (#2966). Both
    // composers run with them off, so they type the same way.
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-NSAutomaticInlinePredictionEnabled", "NO",
    ]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = evidence.path
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    if page { draftEditorSignIn(window) } else { performanceSetup(app, window: window) }
    window.buttons["New Message"].click()
    let body =
      page
      ? window.webViews.textViews["Message body"]
      : window.textViews.matching(NSPredicate(format: "label == %@", "Message")).firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    // The page's toolbar appears once the page is ready and moves the page down.
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    let groups = typingSamples(app, window: window, body: body)
    let overhead = queryOverhead(window.buttons["New Message"])
    // The running app keeps appending probe records; read them only after it quits.
    app.terminate()
    try reportPerformance(
      groups, evidence: evidence, overhead: overhead,
      name: page ? "Typing response, Draft editor page" : "Typing response, current composer")
  }

  // #2955: opening a new message and a saved Draft, in the current composer
  // (registration-performance) or the Draft editor page (registration-draft-editor). A sample runs
  // from the click release the app records to the first accessibility query that finds the body
  // ready: the body and the format bar's Undo, which the page shows once it is ready, and for the
  // Draft the body's saved paragraph. Samples include XCUITest's queries, so they are upper bounds.
  func testComposerOpening() throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let (app, window, evidence, page) = try signedInComposerApp()
    let body =
      page
      ? window.webViews.textViews["Message body"]
      : window.textViews.matching(NSPredicate(format: "label == %@", "Message")).firstMatch
    let undo = window.buttons["Undo"]
    let paragraph = "Warm composer paragraph"
    // The current composer's body is labelled Message only while it is empty.
    let saved =
      page
      ? webText(paragraph, in: window)
      : window.textViews.matching(NSPredicate(format: "value CONTAINS %@", paragraph)).firstMatch
    // The page hides Undo when Close begins; the composer is gone once Subject is.
    let subject = window.textFields["Subject"]
    func close() {
      window.buttons["Close"].click()
      XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
      XCTAssertFalse(undo.exists)
    }

    var groups: [PerformanceGroup] = []
    func measure(_ name: String, budget: Double, _ open: () -> Void, ready: XCUIElement) {
      let before = firstQueryResults
      let windows = (0..<10).map { _ -> (start: Double, end: Double) in
        let start = uptime()
        open()
        let end = until(ready, from: start, and: undo)
        close()
        return (start, end)
      }
      groups.append((name, budget, windows, firstQueryResults - before, []))
    }
    XCTAssertFalse(subject.exists)
    measure("empty-composer", budget: 300, { window.buttons["New Message"].click() }, ready: body)
    // Close asks to save the edit, and the Inbox lists the Draft once Save stores it.
    window.buttons["New Message"].click()
    XCTAssertTrue(undo.waitForExistence(timeout: 30))
    subject.click()
    subject.typeText("Warm composer")
    body.click()
    body.typeText(paragraph)
    XCTAssertTrue(saved.waitForExistence(timeout: 10))
    window.buttons["Close"].click()
    let save = window.sheets.firstMatch.buttons["Save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.click()
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    showDrafts(window)
    let draft = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Draft. Warm composer")
    ).firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 10))
    measure("warm-composer", budget: 200, { draft.click() }, ready: saved)
    let overhead = queryOverhead(window.buttons["New Message"])
    // The running app keeps appending probe records; read them only after it quits.
    app.terminate()
    try reportPerformance(
      groups, evidence: evidence, overhead: overhead, name: "Composer opening",
      composer: page ? "page" : "current")
  }

  // #2965: what a launch costs each composer, in the same builds as testComposerOpening. Each of 10
  // samples quits and launches the app, timed from the launch request to the Inbox's first listed
  // row, then opens a new message, the first composer of that app, which for the page starts its
  // WebKit processes and loads it: from the click release the app records to the body and the
  // format bar's Undo. The two builds list different mail, so their launches are not like for like.
  func testLaunchAndFirstComposer() throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let (app, window, evidence, page) = try signedInComposerApp()
    let listed =
      page
      ? window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Garden plans for spring"))
        .firstMatch
      : window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Jordan Lee")).firstMatch
    // As in testWarmCachePerformance, the two mailboxes' sidebar must show too.
    let sidebar = page ? nil : window.buttons["All Inboxes"]
    let body =
      page
      ? window.webViews.textViews["Message body"]
      : window.textViews.matching(NSPredicate(format: "label == %@", "Message")).firstMatch
    let undo = window.buttons["Undo"]
    let subject = window.textFields["Subject"]
    var launches: [(start: Double, end: Double)] = []
    var composers: [(start: Double, end: Double)] = []
    var launchesOnFirstQuery = 0
    var composersOnFirstQuery = 0
    for _ in 0..<10 {
      app.terminate()
      var before = firstQueryResults
      let start = uptime()
      app.launch()
      launches.append((start, until(listed, from: start, and: sidebar)))
      launchesOnFirstQuery += firstQueryResults - before
      XCTAssertFalse(subject.exists)
      before = firstQueryResults
      let open = uptime()
      window.buttons["New Message"].click()
      composers.append((open, until(body, from: open, and: undo)))
      composersOnFirstQuery += firstQueryResults - before
      // The untouched message closes without asking; the next launch starts without a composer.
      window.buttons["Close"].click()
      XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    }
    let overhead = queryOverhead(window.buttons["New Message"])
    // The running app keeps appending probe records; read them only after it quits.
    app.terminate()
    try reportPerformance(
      [
        ("launch-to-first-list", 1000, launches, launchesOnFirstQuery, []),
        ("first-composer", 300, composers, composersOnFirstQuery, []),
      ], evidence: evidence, overhead: overhead, name: "Launch and first composer",
      composer: page ? "page" : "current")
  }

  // Launches a registration-performance build, signed in as testWarmCachePerformance is and showing
  // All Inboxes, or a registration-draft-editor build signed in to its Inbox.
  private func signedInComposerApp() throws -> (
    app: XCUIApplication, window: XCUIElement, evidence: URL, page: Bool
  ) {
    let environment = ProcessInfo.processInfo.environment
    let page = environment["UNWIRED_TEST_SCENARIO"] == "registration-draft-editor"
    XCTAssertTrue(page || environment["UNWIRED_TEST_SCENARIO"] == "registration-performance")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let evidence = appURL.deletingLastPathComponent().appending(path: "lifecycle.jsonl")
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = evidence.path
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    if page {
      XCTAssertTrue(window.waitForExistence(timeout: 30))
      draftEditorSignIn(window)
    } else {
      performanceSetup(app, window: window)
      // The Draft's row is listed with both mailboxes' Threads.
      window.buttons["All Inboxes"].click()
    }
    return (app, window, evidence, page)
  }

  // #2951: selection changes at the end of a one-paragraph and a 1,000-paragraph body, in the
  // current composer (registration-performance) or the Draft editor page (registration-draft-editor).
  // Each sample runs from the key press the app records to the mount of the format bar's commit that
  // shows the new selection, which computes the Link control's state and the Writing tools' over the
  // body.
  func testSelectionChangeLatency() throws {
    continueAfterFailure = false
    executionTimeAllowance = 600
    let environment = ProcessInfo.processInfo.environment
    let page = environment["UNWIRED_TEST_SCENARIO"] == "registration-draft-editor"
    XCTAssertTrue(page || environment["UNWIRED_TEST_SCENARIO"] == "registration-performance")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    let evidence = appURL.deletingLastPathComponent().appending(path: "lifecycle.jsonl")
    let app = XCUIApplication(url: appURL)
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launchEnvironment["UNWIRED_LIFECYCLE_PATH"] = evidence.path
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    if page {
      XCTAssertTrue(window.waitForExistence(timeout: 30))
      draftEditorSignIn(window)
    } else {
      performanceSetup(app, window: window)
    }
    // Give the person their pasteboard back after the pasted bodies.
    let pasteboard = NSPasteboard.general
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    var written = pasteboard.changeCount
    addTeardownBlock {
      guard pasteboard.changeCount == written else { return }
      pasteboard.clearContents()
      pasteboard.writeObjects(saved)
    }

    window.buttons["New Message"].click()
    XCTAssertTrue(window.buttons["Undo"].waitForExistence(timeout: 30))
    // The current composer's body is the window's only text view.
    let body = page ? window.webViews.textViews["Message body"] : window.textViews.firstMatch
    XCTAssertTrue(body.waitForExistence(timeout: 15))
    body.click()
    let addLink = window.buttons["Add Link"]
    var groups: [(name: String, windows: [(start: Double, end: Double)])] = []
    for count in [1, 1000] {
      let paragraphs = (1...count).map {
        String(format: "Paragraph %04d of the selection fixture, long enough to wrap once.", $0)
      }
      pasteboard.clearContents()
      pasteboard.setString(paragraphs.joined(separator: "\n"), forType: .string)
      written = pasteboard.changeCount
      app.typeKey("a", modifierFlags: .command)
      app.typeKey("v", modifierFlags: .command)
      let last = try XCTUnwrap(paragraphs.last)
      waitUntil(
        {
          page
            ? self.webText(last, in: window).exists
            : (body.value as? String)?.hasSuffix(last) == true
        }, timeout: 60)
      waitUntil { !addLink.exists }
      // Shift-Left selects the last character, which Add Link can link; Right collapses the
      // selection at the end again, where the Link control is unavailable.
      let windows = (0..<20).map { index -> (start: Double, end: Double) in
        let start = uptime()
        if index.isMultiple(of: 2) {
          app.typeKey(.leftArrow, modifierFlags: .shift)
          waitUntil { addLink.isEnabled }
        } else {
          app.typeKey(.rightArrow, modifierFlags: [])
          waitUntil { !addLink.exists }
        }
        return (start, uptime())
      }
      groups.append(("selection-\(count)-paragraph\(count == 1 ? "" : "s")", windows))
    }
    // The running app keeps appending probe records; read them only after it quits.
    app.terminate()
    try reportSelectionLatency(groups, composer: page ? "page" : "current", evidence: evidence)
  }

  // Pairs each selection sample's recorded key press with the first mount after it that shows its
  // selection, alternately linkable and not, within the sample: before the journey saw it.
  private func reportSelectionLatency(
    _ groups: [(name: String, windows: [(start: Double, end: Double)])], composer: String,
    evidence: URL
  ) throws {
    struct Record: Decodable {
      let event: String
      let uptime: Double?
      let milliseconds: Double?
      let linkable: Bool?
    }
    let records = try String(contentsOf: evidence, encoding: .utf8)
      .split(separator: "\n")
      .map { try JSONDecoder().decode(Record.self, from: Data($0.utf8)) }
    let keys = records.filter { $0.event == "key-down" }
    let shown = records.filter { $0.event == "selection-shown" }
    let stalls = try records.filter { $0.event == "stall" }.map {
      (uptime: try XCTUnwrap($0.uptime), milliseconds: try XCTUnwrap($0.milliseconds))
    }
    func percentile(_ sorted: [Double], _ rank: Double) -> Double {
      sorted[max(0, Int((rank * Double(sorted.count)).rounded(.up)) - 1)]
    }
    var lines: [String] = []
    for group in groups {
      let presses = try group.windows.map { window in
        try XCTUnwrap(
          keys.last { ($0.uptime ?? 0) >= window.start && ($0.uptime ?? 0) <= window.end },
          "Missing key press for \(group.name)")
      }
      let samples = try zip(presses, group.windows).enumerated().map {
        index, sample -> Double in
        let pressed = try XCTUnwrap(sample.0.uptime)
        let commit = try XCTUnwrap(
          shown.first {
            ($0.uptime ?? 0) >= pressed && ($0.uptime ?? 0) <= sample.1.end
              && $0.linkable == index.isMultiple(of: 2)
          }, "No mount showed sample \(index) of \(group.name)")
        return try XCTUnwrap(commit.uptime) - pressed
      }.sorted()
      let during = stalls.filter { stall in
        group.windows.contains {
          stall.uptime <= $0.end && stall.uptime + stall.milliseconds >= $0.start
        }
      }.map(\.milliseconds)
      lines.append(
        json([
          "composer": composer, "interaction": group.name, "samplesMs": samples,
          "p50Ms": percentile(samples, 0.5), "p95Ms": percentile(samples, 0.95),
          "maxMs": samples.last ?? 0, "stallsMs": during,
          "frameMs": try XCTUnwrap(keys.compactMap(\.milliseconds).max()),
        ]))
    }
    print(lines.map { "PERFORMANCE \($0)" }.joined(separator: "\n"))
    let attachment = XCTAttachment(
      data: Data((lines.joined(separator: "\n") + "\n").utf8), uniformTypeIdentifier: "public.json")
    attachment.name = "Selection-change latency (\(composer) composer)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // #626: the core mail loop by keyboard where the Mac app offers a keyboard path, over the
  // registration-performance build's Gmail and Microsoft mailboxes, with XCTest's accessibility
  // audit of each screen. Opening a row, sending and moving between controls with Tab still need
  // the pointer (#849); testComposerOpeningFocus answers by keyboard (#3734).
  // Every audit issue is printed, and one outside knownAccessibilityGap fails the journey.
  // The journey sets its appearance, so the desktop's does not change what the audits measure.
  func testKeyboardAndAccessibility() throws {
    try keyboardAndAccessibility(appearance: "Light")
  }

  func testKeyboardAndAccessibilityDark() throws {
    try keyboardAndAccessibility(appearance: "Dark")
  }

  // #1923: an IMAP server that marks no Spam or Trash folder keeps its connection out of All Mail
  // until both are chosen, in a sheet from the All Mail notice or from Settings › Email Accounts.
  func testImapSpamAndTrashFolders() throws {
    try imapSpamAndTrashFolders(appearance: "Light")
  }

  func testImapSpamAndTrashFoldersDark() throws {
    try imapSpamAndTrashFolders(appearance: "Dark")
  }

  private func imapSpamAndTrashFolders(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    let address = "pat@example.invalid"
    let notice = "\(address) isn’t included"
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    func choose(_ popUp: XCUIElement, _ folder: String) {
      popUp.click()
      app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", folder)).firstMatch.click()
      waitUntil { popUp.value as? String == folder }
    }
    func attach(_ element: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: element.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func openSettings() {
      app.typeKey(",", modifierFlags: .command)
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.buttons["Email Accounts"].click()
    }

    // Settings › Email Accounts connects the synthetic IMAP server, which marks only Sent.
    openSettings()
    settings.buttons["Add an IMAP Mailbox"].click()
    settings.buttons["Other IMAP Account"].click()
    // #2176: an address at a catalogued provider fills in its servers and says so; clearing it
    // empties them again for manual entry.
    let email = settings.textFields["Email address"]
    XCTAssertTrue(email.waitForExistence(timeout: 15))
    email.click()
    email.typeText("pat@seznam.cz")
    let found = text("Found server settings for seznam.cz.", in: settings)
    XCTAssertTrue(found.waitForExistence(timeout: 15))
    XCTAssertEqual(settings.textFields["IMAP server"].value as? String, "imap.seznam.cz")
    XCTAssertEqual(settings.textFields["SMTP server"].value as? String, "smtp.seznam.cz")
    // The note is below the fold of the Settings window.
    let page = settings.scrollViews.firstMatch
    page.scroll(byDeltaX: 0, deltaY: -400)
    attach(settings, "Catalogued provider found")
    page.scroll(byDeltaX: 0, deltaY: 400)
    email.typeKey("a", modifierFlags: .command)
    email.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(found.waitForNonExistence(timeout: 15))
    XCTAssertEqual(settings.textFields["IMAP server"].value as? String, "")
    for (label, value) in [
      ("Email address", address), ("User name", "pat"), ("IMAP server", "imap.example.invalid"),
      ("SMTP server", "smtp.example.invalid"),
    ] {
      let field = settings.textFields[label]
      XCTAssertTrue(field.waitForExistence(timeout: 15))
      field.click()
      field.typeText(value)
    }
    let password = settings.secureTextFields["Password"]
    password.click()
    password.typeText("synthetic")
    // Connect appears once the password reaches the form (#1924 kept it out on macOS 27).
    XCTAssertTrue(settings.buttons["Connect"].waitForExistence(timeout: 15))
    settings.buttons["Connect"].click()
    XCTAssertTrue(settings.buttons["Choose Folders… \(address)"].waitForExistence(timeout: 60))
    XCTAssertTrue(text("Spam and Trash not chosen · not in All Mail", in: settings).exists)
    attach(settings, "Settings before choosing")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))

    // All Mail leaves the connection out and says so; Choose Folders… opens the choice as a sheet,
    // which Save stays disabled in until both folders are chosen, and Escape cancels.
    let allMail = window.buttons["All Mail. In All Mailboxes"]
    XCTAssertTrue(allMail.waitForExistence(timeout: 30))
    allMail.click()
    XCTAssertTrue(text(notice, in: window).waitForExistence(timeout: 30))
    XCTAssertFalse(row("Welcome to IMAP").exists)
    attach(window, "All Mail notice")
    try audit(app, "All Mail notice")
    let sheet = window.sheets.firstMatch
    window.buttons["Choose Folders…"].click()
    XCTAssertTrue(sheet.waitForExistence(timeout: 15))
    XCTAssertTrue(text("Choose Spam and Trash Folders", in: sheet).exists)
    let spam = sheet.popUpButtons["Spam"]
    let trash = sheet.popUpButtons["Trash"]
    XCTAssertEqual(spam.value as? String, "Choose a Folder")
    XCTAssertEqual(trash.value as? String, "Choose a Folder")
    XCTAssertFalse(sheet.buttons["Save"].isEnabled)
    try audit(app, "Choose Spam and Trash Folders")
    attach(sheet, "Choose sheet")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    XCTAssertTrue(text(notice, in: window).exists)

    // Return saves both choices: All Mail then lists the Inbox message but not Spam's or Trash's.
    window.buttons["Choose Folders…"].click()
    XCTAssertTrue(sheet.waitForExistence(timeout: 15))
    choose(spam, "Bulk Mail")
    choose(trash, "Deleted Messages")
    XCTAssertTrue(sheet.buttons["Save"].isEnabled)
    attach(sheet, "Choose sheet ready to save")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 30))
    XCTAssertTrue(row("Welcome to IMAP").waitForExistence(timeout: 30))
    waitUntil {
      !self.text(notice, in: window).exists && !row("Unwanted offer").exists
        && !row("Old receipt").exists
    }
    attach(window, "All Mail with the connection")

    // Settings shows the chosen folders; Change… opens them pre-filled, and Escape keeps them.
    openSettings()
    let chosen = "Spam: Bulk Mail · Trash: Deleted Messages · chosen by you"
    XCTAssertTrue(text(chosen, in: settings).waitForExistence(timeout: 15))
    attach(settings, "Settings after choosing")
    try audit(app, "Email Accounts")
    settings.buttons["Change… \(address)"].click()
    let change = settings.sheets.firstMatch
    XCTAssertTrue(change.waitForExistence(timeout: 15))
    XCTAssertEqual(change.popUpButtons["Spam"].value as? String, "Bulk Mail")
    XCTAssertEqual(change.popUpButtons["Trash"].value as? String, "Deleted Messages")
    try audit(app, "Spam and Trash Folders")
    attach(change, "Change sheet")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(change.waitForNonExistence(timeout: 10))
    XCTAssertTrue(text(chosen, in: settings).exists)
  }

  // #2621: each Email Accounts row's buttons name that row's own mailbox to accessibility, with two
  // IMAP mailboxes connected and after a relaunch.
  func testSettingsMailboxRowLabels() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    let addresses = ["pat@example.invalid", "robin@example.invalid"]
    func openEmailAccounts() {
      app.typeKey(",", modifierFlags: .command)
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.buttons["Email Accounts"].click()
    }
    // In row order, so a row carrying another row's address fails.
    func checkRows(_ context: String) {
      let titles = ["Enter the Password…", "Remove…", "Choose Folders…"]
      let labels = settings.buttons.matching(NSPredicate(format: "title IN %@", titles))
        .allElementsBoundByIndex.map(\.label)
      XCTAssertEqual(
        labels,
        ["Remove casey@example.invalid", "Remove other@example.invalid"]
          + addresses.flatMap { ["Enter the Password for \($0) Again", "Remove \($0)"] }
          + addresses.map { "Choose Folders… \($0)" },
        context)
    }
    openEmailAccounts()
    for address in addresses {
      settings.buttons["Add an IMAP Mailbox"].click()
      settings.buttons["Other IMAP Account"].click()
      for (label, value) in [
        ("Email address", address), ("User name", address), ("IMAP server", "imap.example.invalid"),
        ("SMTP server", "smtp.example.invalid"), ("Password", "synthetic"),
      ] {
        // By label: #3253, the form opened again loses some fields' role.
        let field = settings.descendants(matching: .any)[label].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.click()
        field.typeText(value)
      }
      XCTAssertTrue(settings.buttons["Connect"].waitForExistence(timeout: 15))
      // Connect is below the fold of the Settings window.
      settings.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
      settings.buttons["Connect"].click()
      XCTAssertTrue(settings.buttons["Choose Folders… \(address)"].waitForExistence(timeout: 60))
    }
    checkRows("after connecting")
    app.terminate()
    app.launch()
    XCTAssertTrue(
      window.buttons["Inbox. In robin@example.invalid"].waitForExistence(timeout: 60))
    openEmailAccounts()
    // Each mailbox loads on its own, so wait until both rows have their button.
    XCTAssertTrue(
      settings.buttons.matching(NSPredicate(format: "title == %@", "Choose Folders…"))
        .element(boundBy: 1).waitForExistence(timeout: 60))
    checkRows("after a relaunch")
  }

  // #2235: a Mailbox Connection's problem stays beside its sidebar header, expanded and collapsed.
  func testSidebarConnectionProblem() throws {
    try sidebarConnectionProblem(appearance: "Light")
  }

  func testSidebarConnectionProblemDark() throws {
    try sidebarConnectionProblem(appearance: "Dark")
  }

  private func sidebarConnectionProblem(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    // The synthetic IMAP server accepts this password, then cannot be reached.
    let address = "pat@example.invalid"
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Email Accounts"].click()
    settings.buttons["Add an IMAP Mailbox"].click()
    settings.buttons["Other IMAP Account"].click()
    for (label, value) in [
      ("Email address", address), ("User name", "pat"), ("IMAP server", "imap.example.invalid"),
      ("SMTP server", "smtp.example.invalid"),
    ] {
      let field = settings.textFields[label]
      XCTAssertTrue(field.waitForExistence(timeout: 15))
      field.click()
      field.typeText(value)
    }
    let password = settings.secureTextFields["Password"]
    password.click()
    password.typeText("unreachable")
    XCTAssertTrue(settings.buttons["Connect"].waitForExistence(timeout: 15))
    settings.buttons["Connect"].click()
    XCTAssertTrue(settings.buttons["Choose Folders… \(address)"].waitForExistence(timeout: 60))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))

    // The header names the problem with its title, expanded and collapsed. The connection was never
    // listed, so its section has no folder rows to keep.
    let problem = "The mail server could not be reached"
    let header = window.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "IMAP · \(address)")
    ).firstMatch
    XCTAssertTrue(header.waitForExistence(timeout: 30))
    waitUntil { header.label.contains(problem) }
    XCTAssertEqual(header.value as? String, "expanded")
    // The new section is last; scroll the sidebar to it so the captures show the header.
    header.scroll(byDeltaX: 0, deltaY: -600)
    attach("Expanded with a problem")
    try audit(app, "Sidebar with a problem")
    header.click()
    waitUntil { header.value as? String == "Collapsed" }
    XCTAssertTrue(header.label.contains(problem))
    attach("Collapsed with a problem")
    header.click()
    waitUntil { header.value as? String == "expanded" }
    XCTAssertTrue(header.label.contains(problem))
  }

  // #2738: Gmail's timed usage limit is said in the sidebar, and Sync Status keeps Try Again
  // unavailable until Gmail's time.
  func testGmailPaused() throws {
    try gmailPaused(appearance: "Light")
  }

  func testGmailPausedDark() throws {
    try gmailPaused(appearance: "Dark")
  }

  private func gmailPaused(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-sync-status-paused")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    // Settings › Appearance for this launch, which the app applies whatever the Mac's appearance.
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    // The mock's fixed retry time, in the app's interface language and this Mac's time zone.
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en")
    formatter.timeStyle = .short
    // Foundation and Intl can use different spaces before AM or PM.
    func normalized(_ label: String) -> String {
      label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let retryTime = normalized(
      formatter.string(
        from: try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-07-02T12:20:00Z"))))

    XCTAssertTrue(window.buttons["Continue"].waitForExistence(timeout: 30))
    window.buttons["Continue"].click()
    XCTAssertTrue(window.buttons["Sign in with Google"].waitForExistence(timeout: 20))
    window.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: window).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: window).value as? String ?? ""
    window.buttons["Choose Another Google Mailbox"].click()
    XCTAssertTrue(text("connected on this device", in: window).waitForExistence(timeout: 15))
    let entry = window.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(presented.suffix(4)))
    window.buttons["Confirm Recovery Key"].click()
    // The first history page stays listed while Gmail pauses the rest.
    XCTAssertTrue(
      window.buttons["Unread. Rowan Hale. Garden plans for spring"].waitForExistence(timeout: 20))
    let paused = window.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Gmail paused")
    ).firstMatch
    XCTAssertTrue(paused.waitForExistence(timeout: 30))
    print("Expected retry time \(retryTime). Sidebar shows \(paused.label).")
    XCTAssertEqual(normalized(paused.label), "Gmail paused, until \(retryTime)")
    attach("Gmail paused")
    try audit(app, "Gmail paused")

    paused.click()
    let title = text("Sync Status", in: window)
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    // The popover opens beside the sidebar, not over it.
    XCTAssertGreaterThan(title.frame.minX, paused.frame.maxX)
    let available = window.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Available at ")
    ).firstMatch
    XCTAssertTrue(available.waitForExistence(timeout: 10))
    XCTAssertEqual(normalized(available.label), "Available at \(retryTime)")
    let tryAgain = window.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Try Again for Gmail")
    ).firstMatch
    XCTAssertTrue(tryAgain.exists)
    XCTAssertFalse(tryAgain.isEnabled)
    let footer = text(
      "Mail already on this Mac stays readable. Sending has its own status in Outbox.", in: window)
    XCTAssertTrue(footer.exists)
    // Level with the warning, the popover stays within the window.
    XCTAssertLessThanOrEqual(footer.frame.maxY, window.frame.maxY)
    attach("Paused Sync Status popover")
    try audit(app, "Paused Sync Status")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(available.waitForNonExistence(timeout: 10))
  }

  // #2988: each newsletter's banner offers Unsubscribe…, the popover confirms it, and the banner
  // then shows the mock request's outcome: sent, failed and uncertain (#2967).
  func testUnsubscribe() throws {
    try unsubscribe(appearance: "Light")
  }

  func testUnsubscribeDark() throws {
    try unsubscribe(appearance: "Dark")
  }

  private func unsubscribe(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-unsubscribe")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "Unsubscribe \(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    XCTAssertTrue(window.buttons["Continue"].waitForExistence(timeout: 30))
    window.buttons["Continue"].click()
    XCTAssertTrue(window.buttons["Sign in with Google"].waitForExistence(timeout: 20))
    window.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: window).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: window).value as? String ?? ""
    window.buttons["Choose Another Google Mailbox"].click()
    XCTAssertTrue(text("connected on this device", in: window).waitForExistence(timeout: 15))
    let entry = window.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(presented.suffix(4)))
    window.buttons["Confirm Recovery Key"].click()
    // The frames' 1280×800 window.
    let first = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Trail Notes. This week in Trail Notes")
    ).firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 30))
    // A drag can end several points short, so a short drag repeats.
    for _ in 0..<3
    where abs(window.frame.width - 1280) > 5 || abs(window.frame.height - 800) > 5 {
      let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        .withOffset(CGVector(dx: -2, dy: -2))
      corner.click(
        forDuration: 0.2,
        thenDragTo: corner.withOffset(
          CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
        withVelocity: .slow, thenHoldForDuration: 0.5)
    }
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)

    for (list, outcome, name) in [
      ("Trail Notes", "Unsubscribe request sent", "sent"),
      ("Market Weekly", "Couldn’t send the request", "failed"),
      ("City Bulletin", "No clear answer to the request", "uncertain"),
    ] {
      window.buttons.matching(
        NSPredicate(format: "label CONTAINS %@", "\(list). This week in \(list)")
      ).firstMatch.click()
      let offer = window.buttons["Unsubscribe…"]
      XCTAssertTrue(offer.waitForExistence(timeout: 20), list)
      // The button stays disabled until the saved-request lookup answers.
      waitUntil { offer.isEnabled }
      // #3555: each list's one newsletter arrived a day before the session started. The count
      // shows once the Inbox listing covers it, which can be after Unsubscribe… is enabled.
      XCTAssertTrue(
        text("1 message in this Inbox in the last 30 days.", in: window)
          .waitForExistence(timeout: 20), list)
      if name == "sent" { attach("banner") }
      offer.click()
      let confirmation = app.popovers.firstMatch
      XCTAssertTrue(confirmation.waitForExistence(timeout: 10), list)
      XCTAssertTrue(text("Unsubscribe from \(list)?", in: confirmation).exists, list)
      if name == "sent" { attach("confirmation") }
      confirmation.buttons["Unsubscribe"].click()
      XCTAssertTrue(text(outcome, in: window).waitForExistence(timeout: 20), list)
      XCTAssertFalse(offer.exists, list)
      attach(name)
    }
  }

  // #2593: Edit Favorites hides a row and reorders two, and the sidebar keeps them after a relaunch.
  // #3437: Command-1 selects All Inboxes as its row does; Command-F focuses the search field,
  // which then takes typing. Both menu items are hidden, so the menus match their frames.
  func testAllInboxesAndSearchShortcuts() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let allInboxes = window.buttons["All Inboxes"]
    let sent = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sent"))
      .firstMatch
    XCTAssertTrue(sent.waitForExistence(timeout: 15))
    sent.click()
    waitUntil { sent.isSelected && !allInboxes.isSelected }
    app.typeKey("1", modifierFlags: .command)
    waitUntil { allInboxes.isSelected && !sent.isSelected }
    let search = window.textFields["Search senders and subjects"]
    XCTAssertTrue(search.exists)
    app.typeKey("f", modifierFlags: .command)
    waitForFocus(search)
    app.typeText("jk")
    waitUntil { search.value as? String == "jk" }
    app.menuBars.menuBarItems["View"].click()
    XCTAssertTrue(app.menuItems["Refresh"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.menuItems["All Inboxes"].exists)
    app.typeKey(.escape, modifierFlags: [])
  }

  // #3694: Help › Keyboard Shortcuts opens the window's sheet, and Help offers it no second time
  // while it is open; Escape and Done end it. The captures "Help menu" and "Keyboard Shortcuts" are
  // named with the appearance.
  func testKeyboardShortcuts() throws {
    try keyboardShortcuts(appearance: "Light")
  }

  func testKeyboardShortcutsDark() throws {
    try keyboardShortcuts(appearance: "Dark")
  }

  private func keyboardShortcuts(appearance: String) throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    XCTAssertEqual(env["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    // The frames' 1280×800 window. A drag can end several points short, so a short drag repeats.
    for _ in 0..<3
    where abs(window.frame.width - 1280) > 5 || abs(window.frame.height - 800) > 5 {
      let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        .withOffset(CGVector(dx: -2, dy: -2))
      corner.click(
        forDuration: 0.2,
        thenDragTo: corner.withOffset(
          CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
        withVelocity: .slow, thenHoldForDuration: 0.5)
    }
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)
    let sheet = window.sheets.firstMatch
    let item = app.menuItems["Keyboard Shortcuts"]
    func open(capturing: Bool = false) throws {
      app.menuBars.menuBarItems["Help"].click()
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      // AppKit's Help Search field stays out: Keyboard Shortcuts is Help's only item.
      XCTAssertEqual(app.menuBars.menuBarItems["Help"].menuItems.count, 1)
      if capturing {
        // Only the Help title and its open menu: the rest of the screen shows other apps.
        let screen = XCUIScreen.main.screenshot().image
        let image = try XCTUnwrap(screen.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let scale = CGFloat(image.width) / screen.size.width
        let region = app.menuBars.menuBarItems["Help"].frame.union(item.frame)
          .insetBy(dx: -12, dy: -2).intersection(CGRect(origin: .zero, size: screen.size))
        let crop = try XCTUnwrap(
          image.cropping(
            to: CGRect(
              x: region.minX * scale, y: region.minY * scale, width: region.width * scale,
              height: region.height * scale)))
        let menu = XCTAttachment(image: NSImage(cgImage: crop, size: region.size))
        menu.name = "Help menu (\(appearance))"
        menu.lifetime = .keepAlways
        add(menu)
      }
      item.click()
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      XCTAssertTrue(text("Keyboard Shortcuts", in: sheet).exists)
    }
    try open(capturing: true)
    let attachment = XCTAttachment(screenshot: window.screenshot())
    attachment.name = "Keyboard Shortcuts (\(appearance))"
    attachment.lifetime = .keepAlways
    add(attachment)
    // VoiceOver reads a row as one text element: its label and its keys.
    XCTAssertTrue(sheet.staticTexts["Reply All, Shift R"].exists)
    XCTAssertFalse(sheet.staticTexts["Reply All"].exists)
    app.menuBars.menuBarItems["Help"].click()
    XCTAssertTrue(item.waitForExistence(timeout: 10))
    XCTAssertFalse(item.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey(.escape, modifierFlags: [])
    waitUntil { !sheet.exists }
    try open()
    sheet.buttons["Done"].click()
    waitUntil { !sheet.exists }
  }

  func testEditFavorites() throws {
    try editFavorites(appearance: "Light")
  }

  func testEditFavoritesDark() throws {
    try editFavorites(appearance: "Dark")
  }

  private func editFavorites(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    // The sidebar's Favorites rows from top to bottom.
    func favorites() -> [String] {
      let names = ["All Inboxes", "Sent", "Archive", "All Mail", "Spam", "Trash"]
      return window.buttons.allElementsBoundByIndex
        .map { ($0.label.replacing(". In All Mailboxes", with: ""), $0.frame.minY) }
        .filter { names.contains($0.0) }
        .sorted { $0.1 < $1.1 }
        .map(\.0)
    }

    let header = window.buttons["Favorites"]
    XCTAssertTrue(header.waitForExistence(timeout: 15))
    header.rightClick()
    XCTAssertTrue(app.menuItems["Edit Favorites…"].waitForExistence(timeout: 5))
    app.menuItems["Edit Favorites…"].click()
    let done = window.buttons["Done"]
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    let spam = window.buttons["Spam"]
    XCTAssertEqual(spam.value as? String, "Shown")
    attach("Edit Favorites")
    try audit(app, "Edit Favorites")
    spam.click()
    waitUntil { spam.value as? String == "Hidden" }
    // Trash's handle, at the row's trailing end, drags it two rows up, above Spam and All Mail.
    let trash = window.buttons["Trash"]
    let allMail = window.buttons["All Mail"]
    let handle = trash.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
      .withOffset(CGVector(dx: -12, dy: 0))
    handle.click(forDuration: 0.3, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: -56)))
    waitUntil { trash.frame.minY < allMail.frame.minY }
    attach("Spam hidden, Trash above All Mail")
    done.click()
    XCTAssertTrue(done.waitForNonExistence(timeout: 10))
    let edited = ["All Inboxes", "Sent", "Archive", "Trash", "All Mail"]
    waitUntil { favorites() == edited }
    attach("Edited Favorites")

    app.typeKey("q", modifierFlags: .command)
    waitUntil { app.state == .notRunning }
    app.launch()
    XCTAssertTrue(window.buttons["All Inboxes"].waitForExistence(timeout: 45))
    waitUntil { favorites() == edited }
    attach("Edited Favorites after a relaunch")
  }

  // #1901: moving the Microsoft mailbox into a Work Mail Profile takes its messages, Search
  // results and Drafts to Work's window only, beside a Primary Profile window that keeps the
  // Gmail mailbox; moving it back restores them to the Primary Profile.
  func testMailProfileIsolation() throws {
    continueAfterFailure = false
    // Two Inbox windows at their 760-point minimum width need a display at least twice as wide.
    let half = try XCTUnwrap(NSScreen.main?.visibleFrame.width) / 2
    try XCTSkipIf(half - 20 < 760, "The display is too narrow for two Inbox windows side by side")
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let primary = app.windows["Inbox 1"]
    performanceSetup(app, window: primary)
    let settings = app.windows["settings-window"]
    let microsoft = ("casey@example.invalid", "Outlook update")
    let gmail = ("other@example.invalid", "Gmail update")
    func row(_ window: XCUIElement, _ label: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }
    let draft = NSPredicate(
      format: "label BEGINSWITH %@ AND label CONTAINS %@", "Draft.", "Work agenda")
    // A window lists its Profile's mailbox and messages and none of the other mailbox's.
    func lists(_ window: XCUIElement, _ own: (String, String), without other: (String, String)) {
      XCTAssertTrue(window.buttons["Inbox. In \(own.0)"].waitForExistence(timeout: 30))
      XCTAssertTrue(row(window, own.1).waitForExistence(timeout: 30))
      waitUntil { !window.buttons["Inbox. In \(other.0)"].exists && !row(window, other.1).exists }
    }
    // Search Mail runs in the key window; an empty query shows the whole list again.
    func search(_ window: XCUIElement, _ query: String) {
      window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).click()
      runCommand("Search Mail", in: app)
      let field = window.textFields["Search senders and subjects"]
      waitForFocus(field)
      app.typeKey("a", modifierFlags: .command)
      if query.isEmpty { app.typeKey(.delete, modifierFlags: []) } else { app.typeText(query) }
      waitUntil { field.value as? String == query }
    }
    // Settings › Mail Profiles moves the Microsoft mailbox out of the selected Profile.
    func move(from source: String, to target: String) {
      settings.buttons[source].click()
      let popUp = settings.popUpButtons["Profile for \(microsoft.0)"]
      XCTAssertTrue(popUp.waitForExistence(timeout: 15))
      popUp.click()
      app.menuItems[target].click()
      XCTAssertTrue(popUp.waitForNonExistence(timeout: 30))
    }
    func attach(_ window: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Profiles"].click()
    settings.buttons["Add Profile…"].click()
    let sheet = settings.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    sheet.textFields.firstMatch.click()
    sheet.typeText("Work")
    sheet.buttons["Create"].click()
    XCTAssertTrue(settings.buttons["Work"].waitForExistence(timeout: 15))
    move(from: "Primary Profile", to: "Work")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    lists(primary, gmail, without: microsoft)

    // A second window opens the Startup Profile, and its switcher's menu switches it to Work.
    app.typeKey("n", modifierFlags: [.command, .option])
    let work = app.windows["Inbox 2"]
    let switcher = work.buttons["Profile, Primary Profile"]
    XCTAssertTrue(switcher.waitForExistence(timeout: 15))
    switcher.click()
    // Each Profile Menu item adds its connections and unread count to the Profile's name.
    app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Work, Microsoft")).firstMatch
      .click()
    XCTAssertTrue(work.buttons["Profile, Work"].waitForExistence(timeout: 15))
    // Each window takes its own half of the screen, so both stay in view side by side. The new
    // window starts in front, offset below the first's title bar: narrow it and move it right,
    // then drag the first by its uncovered title bar to the left and narrow it.
    func narrow(_ window: XCUIElement) {
      let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        .withOffset(CGVector(dx: -2, dy: -2))
      corner.click(
        forDuration: 0.2,
        thenDragTo: corner.withOffset(CGVector(dx: half - 20 - window.frame.width, dy: 0)))
    }
    func place(_ window: XCUIElement, _ targetX: CGFloat, from grabX: CGFloat) {
      let top = window.coordinate(withNormalizedOffset: CGVector(dx: grabX, dy: 0.01))
      top.click(
        forDuration: 0.2,
        thenDragTo: top.withOffset(CGVector(dx: targetX - window.frame.minX, dy: 0)))
    }
    narrow(work)
    place(work, half, from: 0.9)
    place(primary, 10, from: 0.1)
    narrow(primary)
    XCTAssertLessThanOrEqual(primary.frame.maxX, work.frame.minX)
    lists(work, microsoft, without: gmail)
    lists(primary, gmail, without: microsoft)
    for (window, own, other, name) in [
      (work, microsoft, gmail, "Work window"),
      (primary, gmail, microsoft, "Primary Profile window"),
    ] {
      search(window, "update 003")
      XCTAssertTrue(row(window, "\(own.1) 003").waitForExistence(timeout: 15))
      waitUntil { !row(window, "\(other.1) 003").exists }
      search(window, "")
      attach(window, name)
    }

    work.buttons["New Message"].click()
    let subject = work.textFields["Subject"]
    XCTAssertTrue(subject.waitForExistence(timeout: 30))
    subject.click()
    subject.typeText("Work agenda")
    saveOnClose(work)
    showDrafts(work)
    XCTAssertTrue(work.buttons.matching(draft).firstMatch.waitForExistence(timeout: 30))
    lists(primary, gmail, without: microsoft)
    // The Primary Profile's Drafts screen lists none of Work's Drafts.
    showDrafts(primary)
    XCTAssertTrue(text("No Drafts", in: primary).waitForExistence(timeout: 15))
    XCTAssertFalse(primary.buttons.matching(draft).firstMatch.exists)
    primary.buttons["All Inboxes"].click()
    attach(work, "Work window with its Draft")

    // #1909, #2421: Work's sidebar offers its Outbox after Sent for the Undo Send Window, opening it
    // lists the sent message, the Primary Profile's window shows no Outbox, and delivery then
    // empties it, so the row leaves and the list returns to the Inbox.
    work.buttons["New Message"].click()
    let recipient = work.textFields["To"]
    XCTAssertTrue(recipient.waitForExistence(timeout: 30))
    typeRecipient(recipient, "maya@example.invalid")
    subject.click()
    subject.typeText("Work report")
    let sentAt = Date()
    work.buttons["Send"].click()
    func outbox(_ window: XCUIElement) -> XCUIElement {
      window.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Outbox"))
        .firstMatch
    }
    let sending = NSPredicate(
      format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Work report.", ". Sending soon")
    // Send closes the composer once the Outbox admits the message; the Inbox column lists no Outbox.
    XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    XCTAssertTrue(work.buttons["Outbox"].waitForExistence(timeout: 5))
    XCTAssertFalse(work.descendants(matching: .any).matching(sending).firstMatch.exists)
    work.buttons["Outbox"].click()
    XCTAssertTrue(
      work.descendants(matching: .any).matching(sending).firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(outbox(primary).exists)
    XCTAssertFalse(primary.descendants(matching: .any).matching(sending).firstMatch.exists)
    attach(work, "Work window with its Outbox")
    attach(primary, "Primary Profile window without an Outbox")
    // Admission follows the click, so the 10 s Undo Send Window outlasts sentAt + 9 s.
    Thread.sleep(forTimeInterval: max(0, 9 - Date().timeIntervalSince(sentAt)))
    XCTAssertTrue(outbox(work).exists)
    XCTAssertTrue(outbox(work).waitForNonExistence(timeout: 40))
    lists(work, microsoft, without: gmail)
    attach(work, "Work window after its Outbox emptied")

    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Profiles"].click()
    move(from: "Work", to: "Primary Profile")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    XCTAssertTrue(primary.buttons["Inbox. In \(microsoft.0)"].waitForExistence(timeout: 30))
    XCTAssertTrue(row(primary, microsoft.1).waitForExistence(timeout: 30))
    waitUntil {
      !work.buttons["Inbox. In \(microsoft.0)"].exists && !row(work, microsoft.1).exists
    }
    showDrafts(primary)
    XCTAssertTrue(primary.buttons.matching(draft).firstMatch.waitForExistence(timeout: 30))
    showDrafts(work)
    XCTAssertTrue(text("No Drafts", in: work).waitForExistence(timeout: 30))
    XCTAssertFalse(work.buttons.matching(draft).firstMatch.exists)
    attach(primary, "Primary Profile window after moving back")
  }

  // #2141: the reader's sender menu blocks the sender's exact address once its sheet confirms, and
  // Settings › Blocked Senders lists it until − unblocks it, in each appearance.
  func testBlockSender() throws {
    try blockSender(appearance: "Light")
  }

  func testBlockSenderDark() throws {
    try blockSender(appearance: "Dark")
  }

  private func blockSender(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    let address = "sender001@example.invalid"
    func attach(_ element: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: element.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001")).firstMatch
      .click()
    // The sender's label repeats on its inner text, so it is clicked by position.
    let sender = window.staticTexts["Sender 001, \(address)"].firstMatch
    XCTAssertTrue(sender.waitForExistence(timeout: 15))
    sender.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
    XCTAssertTrue(app.menuItems["Block Sender…"].waitForExistence(timeout: 5))
    app.menuItems["Block Sender…"].click()
    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    // An alert's title is its text's value.
    XCTAssertTrue(
      sheet.descendants(matching: .any)
        .matching(NSPredicate(format: "value == %@", "Block \(address)?")).firstMatch
        .waitForExistence(timeout: 5))
    attach(window, "Block Sender sheet")
    sheet.buttons["Block Sender"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))

    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Blocked Senders"].click()
    let row = settings.buttons[address]
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(text("0 since", in: settings).exists)
    row.click()
    attach(settings, "Settings › Blocked Senders")
    settings.buttons["Unblock"].click()
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    XCTAssertTrue(text("No Blocked Senders.", in: settings).waitForExistence(timeout: 10))
    attach(settings, "Settings › Blocked Senders empty")
  }

  // #2817: the reader's sender menu blocks the sender's exact domain from its sheet, and Settings ›
  // Blocked Senders lists it under Domains until − unblocks it, in each appearance.
  func testBlockDomain() throws {
    try blockDomain(appearance: "Light")
  }

  func testBlockDomainDark() throws {
    try blockDomain(appearance: "Dark")
  }

  private func blockDomain(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    let domain = "example.invalid"
    func attach(_ element: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: element.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001")).firstMatch
      .click()
    // The sender's label repeats on its inner text, so it is clicked by position.
    let sender = window.staticTexts["Sender 001, sender001@\(domain)"].firstMatch
    XCTAssertTrue(sender.waitForExistence(timeout: 15))
    func openSheet(capturing: Bool = false) {
      sender.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
      XCTAssertTrue(app.menuItems["Block Domain…"].waitForExistence(timeout: 5))
      if capturing {
        // The menu is outside the window, so the screen is captured.
        let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        menu.name = "Sender menu with Block Domain… (\(appearance))"
        menu.lifetime = .keepAlways
        add(menu)
      }
      app.menuItems["Block Domain…"].click()
    }
    openSheet(capturing: true)
    let sheet = window.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    // Escape cancels, blocking nothing.
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    openSheet()
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    // Block waits for the Contacts read.
    let block = sheet.buttons["Block \(domain)"]
    expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: block)
    waitForExpectations(timeout: 10)
    attach(window, "Block Domain sheet")
    block.click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))

    // The Blocked Domain is stored on this device, so Settings lists it after a relaunch.
    app.terminate()
    app.launch()
    XCTAssertTrue(window.waitForExistence(timeout: 60))
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Blocked Senders"].click()
    let row = settings.buttons[domain]
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(text("With subdomains", in: settings).exists)
    row.click()
    attach(settings, "Settings › Blocked Senders with a domain")
    settings.buttons["Unblock"].click()
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    XCTAssertTrue(text("No Blocked Senders.", in: settings).waitForExistence(timeout: 10))
  }

  // #2829: Settings › Reading offers each Mail Profile's Mark as Read pop-up, Immediately by default,
  // and keeps a Work Profile's After 2 seconds, in each appearance.
  func testMarkAsRead() throws {
    try markAsRead(appearance: "Light")
  }

  func testMarkAsReadDark() throws {
    try markAsRead(appearance: "Dark")
  }

  private func markAsRead(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    performanceSetup(app, window: app.windows["Inbox 1"])
    let settings = app.windows["settings-window"]
    func popUp(_ profile: String) -> XCUIElement {
      settings.popUpButtons["Mark as Read for \(profile)"]
    }
    // Each choice's title carries its description: "After 2 seconds, If a message stays open…".
    func choice(_ title: String) -> XCUIElement {
      app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "\(title), ")).firstMatch
    }
    func attach(_ screenshot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }

    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Profiles"].click()
    settings.buttons["Add Profile…"].click()
    let sheet = settings.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    sheet.textFields.firstMatch.click()
    sheet.typeText("Work")
    sheet.buttons["Create"].click()
    XCTAssertTrue(settings.buttons["Work"].waitForExistence(timeout: 15))
    settings.buttons["Reading"].click()
    XCTAssertTrue(popUp("Work").waitForExistence(timeout: 15))
    XCTAssertEqual(popUp("Primary Profile").value as? String, "Immediately")
    popUp("Work").click()
    XCTAssertTrue(choice("After 2 seconds").waitForExistence(timeout: 5))
    choice("After 2 seconds").click()
    waitUntil { popUp("Work").value as? String == "After 2 seconds" }
    attach(settings.screenshot(), "Settings › Reading")
    popUp("Primary Profile").click()
    XCTAssertTrue(choice("Manually").waitForExistence(timeout: 5))
    // The menu is outside the window, so the screen is captured.
    attach(XCUIScreen.main.screenshot(), "Mark as Read choices")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(choice("Manually").waitForNonExistence(timeout: 5))
    XCTAssertEqual(popUp("Primary Profile").value as? String, "Immediately")
  }

  // #2280: the reader's Pin pins the message's Thread, and its row shows the pinned marker until
  // Unpin.
  func testPinThread() throws {
    try pinThread(appearance: "Light")
  }

  func testPinThreadDark() throws {
    try pinThread(appearance: "Dark")
  }

  private func pinThread(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func row(_ format: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: format, "Gmail update 001", ". Pinned"))
        .firstMatch
    }

    row("label CONTAINS %@ AND NOT label CONTAINS %@").click()
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 15))
    window.buttons["Pin"].click()
    let pinned = row("label CONTAINS %@ AND label CONTAINS %@")
    XCTAssertTrue(pinned.waitForExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Unpin"].waitForExistence(timeout: 5))
    attach("Pinned Thread")

    // The Pin is stored on this device, so the marker and Unpin return after a relaunch.
    app.terminate()
    app.launch()
    XCTAssertTrue(pinned.waitForExistence(timeout: 60))
    pinned.click()
    XCTAssertTrue(window.buttons["Unpin"].waitForExistence(timeout: 15))
    window.buttons["Unpin"].click()
    XCTAssertTrue(pinned.waitForNonExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Pin"].waitForExistence(timeout: 5))
  }

  // #2459: Labels, which More › Labels › New Label… opens below the reader's toolbar, stays inside
  // the window at M1's width and where the toolbar wraps. The captures show the typed name with no
  // placeholder under it.
  func testNewLabelPopover() throws {
    try newLabelPopover(appearance: "Light")
  }

  func testNewLabelPopoverDark() throws {
    try newLabelPopover(appearance: "Dark")
  }

  private func newLabelPopover(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001")).firstMatch
      .click()
    let more = window.menuButtons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    let labels = app.popovers.firstMatch
    let name = app.textFields["Label name"]
    for width: CGFloat in [1278, 902] {
      // A drag can end several points short, and AppKit ignores one of a few points, so a short
      // drag repeats and the width is about the target.
      for _ in 0..<3 where abs(window.frame.width - width) > 8 {
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
          .withOffset(CGVector(dx: -2, dy: -2))
        corner.click(
          forDuration: 0.2,
          thenDragTo: corner.withOffset(CGVector(dx: width - window.frame.width, dy: 0)))
      }
      XCTAssertEqual(window.frame.width, width, accuracy: 8)
      more.click()
      app.menuItems["Labels"].click()
      app.menuItems["New Label…"].click()
      XCTAssertTrue(name.waitForExistence(timeout: 10))
      name.typeText("Travel/Spain")
      XCTAssertEqual(name.value as? String, "Travel/Spain")
      XCTAssertTrue(
        window.frame.contains(labels.frame), "Labels at \(labels.frame) leaves \(window.frame)")
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "Labels at \(Int(width)) pt (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
      app.typeKey(.escape, modifierFlags: [])
      XCTAssertTrue(name.waitForNonExistence(timeout: 10))
    }
  }

  // #2814: More lists Move to Spam, which Undo brings back, and Not Spam in Spam; the toolbar shows
  // neither. Undo is in the toast and also reverses Not Spam. The captures are the menus and toasts.
  func testReaderMoveToSpam() throws {
    try readerMoveToSpam(appearance: "Light")
  }

  func testReaderMoveToSpamDark() throws {
    try readerMoveToSpam(appearance: "Dark")
  }

  private func readerMoveToSpam(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let row = window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001"))
      .firstMatch
    let more = window.menuButtons["More"]
    let closed = text("No Thread Selected", in: window)
    // The frames' 1280×800 window, where More ends the toolbar's single row.
    XCTAssertTrue(row.waitForExistence(timeout: 60))
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)
    func choose(_ title: String, capture: String? = nil) {
      row.click()
      XCTAssertTrue(more.waitForExistence(timeout: 15))
      XCTAssertFalse(window.buttons["Move to Spam"].exists)
      XCTAssertFalse(window.buttons["Move to Inbox"].exists)
      more.click()
      let item = app.menuItems[title]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      if let capture { attach(capture) }
      item.click()
      XCTAssertTrue(row.waitForNonExistence(timeout: 15))
      XCTAssertTrue(closed.waitForExistence(timeout: 10))
    }

    // The toast above the search bar holds the outcome and Undo; the list says nothing.
    func undo(_ outcome: String) {
      let button = window.buttons["Undo"]
      XCTAssertTrue(button.waitForExistence(timeout: 10))
      let search = window.descendants(matching: .any)["Search senders and subjects"]
      XCTAssertEqual(button.frame.maxY, search.frame.minY - 12, accuracy: 20)
      let said = NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", outcome, outcome)
      for element in window.descendants(matching: .any).matching(said).allElementsBoundByIndex {
        XCTAssertGreaterThan(element.frame.minY, window.frame.midY, outcome)
      }
      attach("Toast: \(outcome)")
      button.click()
    }

    choose("Move to Spam", capture: "More with Move to Spam")
    undo("Reported as spam")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForNonExistence(timeout: 10))

    choose("Move to Spam")
    window.buttons["Spam. In All Mailboxes"].click()
    XCTAssertTrue(row.waitForExistence(timeout: 30))
    choose("Not Spam", capture: "More with Not Spam")
    undo("Moved back to the Inbox")
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    XCTAssertTrue(window.buttons["Undo"].waitForNonExistence(timeout: 10))
    choose("Not Spam")
    window.buttons["All Inboxes"].click()
    XCTAssertTrue(row.waitForExistence(timeout: 30))
  }

  // #3322: the reader shows the opened message's whole Thread, newest first, and keeps an older
  // opened message in view.
  func testThreadReader() throws {
    try threadReader(appearance: "Light")
  }

  func testThreadReaderDark() throws {
    try threadReader(appearance: "Dark")
  }

  // The `registration-thread` session, registered, with its Gmail Inbox's window and path.
  private func threadSession(appearance: String) throws -> (
    app: XCUIApplication, window: XCUIElement, path: String
  ) {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-thread")
    let path = try XCTUnwrap(environment["UNWIRED_APP_PATH"])
    let app = XCUIApplication(url: URL(fileURLWithPath: path))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    XCTAssertTrue(window.buttons["Continue"].waitForExistence(timeout: 30))
    window.buttons["Continue"].click()
    window.buttons["Sign in with Google"].click()
    XCTAssertTrue(recoveryKey(in: window).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: window).value as? String ?? ""
    window.buttons["Choose Another Google Mailbox"].click()
    XCTAssertTrue(text("connected on this device", in: window).waitForExistence(timeout: 15))
    let entry = window.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(presented.suffix(4)))
    window.buttons["Confirm Recovery Key"].click()
    return (app, window, path)
  }

  // The Thread frames' 1280×800 window.
  private func frameSized(_ window: XCUIElement) {
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
  }

  private func threadReader(appearance: String) throws {
    let (_, window, path) = try threadSession(appearance: appearance)
    func row(_ crew: Int) -> XCUIElement {
      window.buttons.matching(
        NSPredicate(
          format: "label CONTAINS %@ AND label CONTAINS %@", "Crew \(crew)", "Trail maintenance")
      ).firstMatch
    }
    func header(_ crew: Int) -> XCUIElement {
      text("Crew \(crew), crew\(crew)@example.invalid", in: window)
    }
    func attach(_ name: String) {
      let attachment = XCTAttachment(screenshot: window.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertTrue(row(6).waitForExistence(timeout: 60))
    frameSized(window)
    // The newest message opens at the top, the older ones below it, newest first. The mailbox
    // line, which counts the Thread, is plain text outside the accessibility tree: see the capture.
    row(6).click()
    XCTAssertTrue(header(6).waitForExistence(timeout: 20))
    XCTAssertTrue(body("Crew 6, note 2.", in: window).waitForExistence(timeout: 20))
    XCTAssertTrue(header(5).waitForExistence(timeout: 20))
    XCTAssertTrue(window.frame.contains(header(6).frame))
    XCTAssertLessThan(header(6).frame.minY, header(5).frame.minY)
    XCTAssertLessThan(header(5).frame.minY, header(4).frame.minY)
    attach("Thread opened at its newest message")
    // The separator and Crew 5's compact header, scrolled to the reader's upper half.
    for _ in 0..<60 where header(5).frame.minY > window.frame.midY {
      window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        .scroll(byDeltaX: 0, deltaY: -100)
    }
    XCTAssertLessThan(header(5).frame.minY, window.frame.midY)
    attach("Thread scrolled to an older message")
    // An older message opens in view, below the newer ones, and stays there while Crew 4's body,
    // which the synthetic relay holds until this notification, loads above it.
    row(3).click()
    XCTAssertTrue(header(3).waitForExistence(timeout: 20))
    waitUntil { window.frame.contains(header(3).frame) }
    XCTAssertLessThan(header(4).frame.minY, header(3).frame.minY)
    XCTAssertTrue(body("Crew 3, note 2.", in: window).waitForExistence(timeout: 20))
    XCTAssertFalse(body("Crew 4, note 40.", in: window).exists)
    let anchored = header(3).frame.minY
    let identifier = try XCTUnwrap(Bundle(url: URL(fileURLWithPath: path))?.bundleIdentifier)
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName((identifier + ".thread-body-release") as CFString), nil, nil, true)
    XCTAssertTrue(body("Crew 4, note 40.", in: window).waitForExistence(timeout: 20))
    waitUntil { abs(header(3).frame.minY - anchored) <= 2 }
    attach("Thread opened at an older message")
  }

  // #3768: an IMAP message opens its whole Thread from the mail this Mac saved, its Sent reply
  // above it.
  func testImapThreadReader() throws {
    try imapThreadReader(appearance: "Light")
  }

  func testImapThreadReaderDark() throws {
    try imapThreadReader(appearance: "Dark")
  }

  private func imapThreadReader(appearance: String) throws {
    let (app, window, _) = try threadSession(appearance: appearance)
    let settings = app.windows["settings-window"]
    let address = "pat@example.invalid"
    XCTAssertTrue(window.buttons["All Inboxes"].waitForExistence(timeout: 60))
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Email Accounts"].click()
    settings.buttons["Add an IMAP Mailbox"].click()
    settings.buttons["Other IMAP Account"].click()
    for (label, value) in [
      ("Email address", address), ("User name", "pat"), ("IMAP server", "imap.example.invalid"),
      ("SMTP server", "smtp.example.invalid"), ("Password", "synthetic"),
    ] {
      let field = settings.descendants(matching: .any)[label].firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 15))
      field.click()
      field.typeText(value)
    }
    XCTAssertTrue(settings.buttons["Connect"].waitForExistence(timeout: 15))
    settings.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
    settings.buttons["Connect"].click()
    XCTAssertTrue(settings.buttons["Choose Folders… \(address)"].waitForExistence(timeout: 60))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    frameSized(window)
    let inbox = window.buttons["Inbox. In \(address)"]
    XCTAssertTrue(inbox.waitForExistence(timeout: 60))
    inbox.click()
    let row = window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Lisbon weekend"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 60))
    row.click()
    // The opened message below its newer Sent reply, both with their bodies. The mailbox line,
    // which counts the Thread, is plain text outside the accessibility tree: see the capture.
    let opened = text("Ana Costa, ana@example.invalid", in: window)
    let reply = text("Pat Doe, pat@example.invalid", in: window)
    XCTAssertTrue(opened.waitForExistence(timeout: 20))
    XCTAssertTrue(reply.waitForExistence(timeout: 60))
    XCTAssertTrue(body("Re: Lisbon weekend.", in: window).waitForExistence(timeout: 20))
    // The opened body, "Lisbon weekend.", is also part of the reply's.
    let bodies = window.descendants(matching: .any).matching(
      NSPredicate(
        format: "(elementType == %d OR elementType == %d) AND value CONTAINS %@",
        XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.staticText.rawValue,
        "Lisbon weekend."))
    waitUntil { bodies.count == 2 }
    XCTAssertLessThan(reply.frame.minY, opened.frame.minY)
    let attachment = XCTAttachment(screenshot: window.screenshot())
    attachment.name = "IMAP Thread opened at its older message (\(appearance))"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // #2808: More › Message Zoom… is dimmed for plain text and names the formatted message's zoom,
  // which View › Zoom In, Zoom Out and Actual Size change; its panel opens below More. The
  // captures are the More menu, the panel and the View menu of #2804's M1–M3 frames.
  func testMessageZoom() throws {
    try messageZoom(appearance: "Light")
  }

  func testMessageZoomDark() throws {
    try messageZoom(appearance: "Dark")
  }

  private func messageZoom(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ shot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: shot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func open(_ subject: String) {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch.click()
    }
    let more = window.menuButtons["More"]
    let zoom = app.menuItems.matching(NSPredicate(format: "label BEGINSWITH %@", "Message Zoom…"))
      .firstMatch
    // The frames' 1280×800 window, where More ends the toolbar's single row.
    let first = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Gmail update 001")
    )
    .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 60))
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)
    // Gmail update 001 is plain text, 002 formatted.
    open("Gmail update 001")
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    more.click()
    XCTAssertTrue(zoom.waitForExistence(timeout: 10))
    XCTAssertFalse(zoom.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    // View's zoom items are dimmed there too.
    app.menuBars.menuBarItems["View"].click()
    XCTAssertTrue(app.menuItems["Zoom In"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.menuItems["Zoom In"].isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    open("Gmail update 002")
    XCTAssertTrue(window.webViews.firstMatch.waitForExistence(timeout: 15))
    // Command-= zooms in as Command-+ does.
    app.typeKey("=", modifierFlags: .command)
    app.typeKey("+", modifierFlags: .command)
    app.typeKey("+", modifierFlags: .command)
    more.click()
    XCTAssertTrue(zoom.waitForExistence(timeout: 10))
    XCTAssertTrue(zoom.isEnabled)
    XCTAssertEqual(zoom.label, "Message Zoom…, 150%")
    attach(XCUIScreen.main.screenshot(), "More with Message Zoom…")
    zoom.click()
    let panel = app.popovers.firstMatch
    XCTAssertTrue(panel.staticTexts["Message zoom · 150%"].waitForExistence(timeout: 10))
    attach(window.screenshot(), "Message Zoom panel")
    // The shortcuts also work while the panel is open, and it follows each of them.
    app.typeKey("+", modifierFlags: .command)
    XCTAssertTrue(panel.staticTexts["Message zoom · 175%"].waitForExistence(timeout: 10))
    app.typeKey("-", modifierFlags: .command)
    XCTAssertTrue(panel.staticTexts["Message zoom · 150%"].waitForExistence(timeout: 10))
    app.typeKey("0", modifierFlags: .command)
    XCTAssertTrue(panel.staticTexts["Message zoom · 100%"].waitForExistence(timeout: 10))
    panel.buttons["Zoom In"].click()
    XCTAssertTrue(panel.staticTexts["Message zoom · 115%"].waitForExistence(timeout: 10))
    panel.buttons["Actual Size"].click()
    XCTAssertTrue(panel.staticTexts["Message zoom · 100%"].waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(panel.waitForNonExistence(timeout: 10))
    app.menuBars.menuBarItems["View"].click()
    XCTAssertTrue(app.menuItems["Actual Size"].waitForExistence(timeout: 10))
    attach(XCUIScreen.main.screenshot(), "View menu")
    app.typeKey(.escape, modifierFlags: [])
    more.click()
    XCTAssertTrue(zoom.waitForExistence(timeout: 10))
    XCTAssertEqual(zoom.label, "Message Zoom…, 100%")
    app.typeKey(.escape, modifierFlags: [])
  }

  // #3449: More › Print… and File › Print… (Command-P) open the system print panel as a sheet on the
  // Inbox window for the open message; File's item is dimmed until a message's body has loaded.
  func testMessagePrint() throws {
    try messagePrint(appearance: "Light")
  }

  func testMessagePrintDark() throws {
    try messagePrint(appearance: "Dark")
  }

  private func messagePrint(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ shot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: shot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func fileItem() -> XCUIElement {
      let file = app.menuBars.menuBarItems["File"]
      file.click()
      let item = file.menuItems["Print…"]
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      return item
    }
    let first = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Gmail update 002")
    )
    .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 60))
    // The frames' 1280×800 window.
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    XCTAssertEqual(window.frame.height, 800, accuracy: 5)
    // Nothing is open yet, so File › Print… is dimmed.
    XCTAssertFalse(fileItem().isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    first.click()
    XCTAssertTrue(window.webViews.firstMatch.waitForExistence(timeout: 15))
    let more = window.menuButtons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    more.click()
    // File's Print… shares the title.
    let print = more.menuItems["Print…"]
    XCTAssertTrue(print.waitForExistence(timeout: 10))
    XCTAssertTrue(print.isEnabled)
    attach(XCUIScreen.main.screenshot(), "More with Print…")
    print.click()
    let panel = window.sheets.firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 20))
    // The panel looks for printers, so the system asks for the local network; decline this run's
    // prompt, which outlives the app.
    let prompt = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter").dialogs
      .containing(
        NSPredicate(
          format: "label CONTAINS %@ OR value CONTAINS %@",
          "“Mock” to find devices on local networks", "“Mock” to find devices on local networks")
      ).firstMatch
    if prompt.waitForExistence(timeout: 10) {
      prompt.buttons.matching(NSPredicate(format: "title BEGINSWITH %@", "Don")).firstMatch.click()
      XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
    }
    // The preview shows the page: the reader's header above the formatted body.
    sleep(2)
    attach(window.screenshot(), "Print panel from More")
    // While the panel is open, File › Print… is dimmed, so a second Print… starts nothing.
    XCTAssertFalse(fileItem().isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    panel.buttons["Cancel"].click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 10))
    // Command-P prints the open message too.
    XCTAssertTrue(fileItem().isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("p", modifierFlags: .command)
    XCTAssertTrue(panel.waitForExistence(timeout: 20))
    sleep(2)
    attach(window.screenshot(), "Print panel from Command-P")
    panel.buttons["Cancel"].click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 10))
  }

  // #3530: More › Export as PDF… opens the system save panel as a sheet on the Inbox window and
  // saves the open message as a PDF where the panel chose.
  func testMessageExportPDF() throws {
    try messageExportPDF(appearance: "Light")
  }

  func testMessageExportPDFDark() throws {
    try messageExportPDF(appearance: "Dark")
  }

  private func messageExportPDF(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func attach(_ shot: XCUIScreenshot, _ name: String) {
      let attachment = XCTAttachment(screenshot: shot)
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    // A folder of the runner's own, outside the app's container: the app writes there only
    // through the access the save panel grants it.
    let folder = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    XCTAssertNoThrow(
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    let first = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Gmail update 002")
    )
    .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 60))
    // The frames' 1280×800 window.
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    first.click()
    XCTAssertTrue(window.webViews.firstMatch.waitForExistence(timeout: 15))
    let more = window.menuButtons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 15))
    more.click()
    let export = more.menuItems["Export as PDF…"]
    XCTAssertTrue(export.waitForExistence(timeout: 10))
    XCTAssertTrue(export.isEnabled)
    attach(XCUIScreen.main.screenshot(), "More with Export as PDF…")
    export.click()
    let panel = window.sheets.firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 20))
    // The panel names the file after the subject.
    let name = panel.textFields.firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    XCTAssertTrue((name.value as? String ?? "").contains("Gmail update 002"), "\(name.value ?? "")")
    attach(window.screenshot(), "Save panel from More")
    panel.typeKey("g", modifierFlags: [.command, .shift])
    let goTo = panel.sheets["GoToWindow"]
    XCTAssertTrue(goTo.waitForExistence(timeout: 10))
    app.typeText(folder.standardizedFileURL.path)
    waitUntil { goTo.tables.firstMatch.cells.count > 0 }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(goTo.waitForNonExistence(timeout: 10))
    panel.buttons["Save"].click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 15))
    func saved() -> [URL] {
      (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
        .filter { $0.pathExtension == "pdf" } ?? []
    }
    waitUntil { saved().count == 1 && PDFDocument(url: saved()[0])?.string != nil }
    // The PDF holds the page Print… prints: the reader's header above the body.
    let pdf = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(saved().first)))
    XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
    let text = pdf.string ?? ""
    for line in [
      "Gmail update 002", "Sender 002", "sender002@example.invalid",
      "Nothing here came from a real mailbox.",
    ] {
      XCTAssertTrue(text.contains(line), "\(line) missing from: \(text)")
    }
    XCTAssertLessThan(
      text.range(of: "sender002@example.invalid")!.lowerBound,
      text.range(of: "Nothing here came from a real mailbox.")!.lowerBound)
    let page = try XCTUnwrap(pdf.page(at: 0))
    let image = page.thumbnail(of: page.bounds(for: .mediaBox).size, for: .mediaBox)
    let attachment = XCTAttachment(image: image)
    attachment.name = "Exported PDF first page (\(appearance))"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // #2359: with the German test catalog, the Inbox with a Thread open, the Command Palette, a New
  // Message window and Settings › Notifications lay out as #2096's frames draw them.
  func testGermanStrings() throws {
    try germanStrings(appearance: "Light")
  }

  func testGermanStringsDark() throws {
    try germanStrings(appearance: "Dark")
  }

  private func germanStrings(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    // Sign-in runs in English even where the Mac prefers German, which this build offers.
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["inbox-window-1"]
    performanceSetup(app, window: window)
    // The relaunch chooses German and the appearance for this launch only.
    app.terminate()
    app.launchArguments = [
      "-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "de",
      "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    func attach(_ element: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: element.screenshot())
      attachment.name = "\(name) (\(appearance))"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    // Each element lies inside its window, and no two overlap.
    func assertLaidOut(_ elements: [XCUIElement], in container: XCUIElement, line: UInt = #line) {
      let frames = elements.map { element in
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element)", line: line)
        return element.frame
      }
      for (index, frame) in frames.enumerated() {
        XCTAssertTrue(
          container.frame.insetBy(dx: -1, dy: -1).contains(frame), "\(elements[index])", line: line)
        for (other, next) in frames.enumerated().dropFirst(index + 1) {
          XCTAssertFalse(
            frame.insetBy(dx: 1, dy: 1).intersects(next),
            "\(elements[index]) overlaps \(elements[other])", line: line)
        }
      }
    }

    // The Inbox frame's size.
    let row = window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 60))
    let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
      .withOffset(CGVector(dx: -2, dy: -2))
    // Slow, holding at the end: a quick drag ends before the window catches up.
    corner.click(
      forDuration: 0.2,
      thenDragTo: corner.withOffset(
        CGVector(dx: 1280 - window.frame.width, dy: 800 - window.frame.height)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    XCTAssertEqual(window.frame.width, 1280, accuracy: 5)
    row.click()
    XCTAssertTrue(window.buttons["Antworten"].waitForExistence(timeout: 15))
    let toolbar = [
      window.buttons["Befehlspalette öffnen"], window.buttons["Archivieren"],
      window.buttons["Löschen"], window.menuButtons["Ordner"], window.buttons["Antworten"],
      window.buttons["Allen antworten"], window.buttons["Weiterleiten"],
      // Move to Spam is in More (#3222).
      window.buttons["Anheften"], window.buttons["Als ungelesen markieren"],
      window.menuButtons["Mehr"],
    ]
    assertLaidOut(toolbar, in: window)
    // One toolbar row, as drawn.
    for button in toolbar {
      XCTAssertEqual(button.frame.midY, toolbar[0].frame.midY, accuracy: 3, "\(button)")
    }
    // The heading stays in the list column, clear of the reader's toolbar.
    let heading = window.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Alle Posteingänge. ")
    ).firstMatch
    XCTAssertLessThanOrEqual(heading.frame.maxX, toolbar[0].frame.minX)
    attach(window, "Inbox with a Thread open")

    app.typeKey("k", modifierFlags: .command)
    let query = window.textFields["Befehl eingeben"]
    XCTAssertTrue(query.waitForExistence(timeout: 15))
    let commands = [
      "Antworten", "Bewegen nach …", "Als ungelesen markieren", "E-Mails durchsuchen",
    ]
    .map { window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", $0)).firstMatch }
    assertLaidOut([query] + commands, in: window)
    attach(window, "Command Palette")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))

    // #2784: Search's Searching and No Results, as #2090's frames draw them. The Mock Mail
    // Session holds the mail server search, asked once typing pauses, for 30 seconds, then finds
    // nothing.
    let search = window.textFields["Absender und Betreffe durchsuchen"]
    app.typeKey("f", modifierFlags: .command)
    waitForFocus(search)
    app.typeText("zzqx")
    let searching = text("Alle Postfächer wird durchsucht …", in: window)
    XCTAssertTrue(searching.waitForExistence(timeout: 15))
    assertLaidOut(
      [searching, window.progressIndicators["Mail-Server werden durchsucht"], search], in: window)
    XCTAssertLessThanOrEqual(searching.frame.maxX, toolbar[0].frame.minX)
    attach(window, "Search Searching")
    let noResults = window.staticTexts["Keine Ergebnisse"]
    XCTAssertTrue(noResults.waitForExistence(timeout: 45))
    let searchHeading = text("Keine Ergebnisse · Alle Postfächer", in: window)
    let detail = text("Prüfe die Schreibweise oder suche nach weniger Wörtern.", in: window)
    assertLaidOut([searchHeading, noResults, detail, search], in: window)
    XCTAssertLessThanOrEqual(searchHeading.frame.maxX, toolbar[0].frame.minX)
    attach(window, "Search No Results")
    // Clearing the query shows the Inbox again.
    app.typeKey("a", modifierFlags: .command)
    app.typeKey(.delete, modifierFlags: [])
    waitUntil { (search.value as? String ?? "").isEmpty }

    window.buttons["Neue Nachricht"].click()
    XCTAssertTrue(window.buttons["Erweitern"].waitForExistence(timeout: 15))
    window.buttons["Erweitern"].click()
    let composer = app.windows["composer-window-1"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    XCTAssertEqual(composer.title, "Neue Nachricht")
    // Send grows with its German title, and the title beside the window controls gives way.
    assertLaidOut(
      [
        composer.buttons[XCUIIdentifierCloseWindow], composer.buttons["Befehlspalette öffnen"],
        composer.popUpButtons.matching(NSPredicate(format: "label BEGINSWITH %@", "Senden von"))
          .firstMatch,
        composer.menuButtons["Aktionen zum Verfassen"], composer.buttons["Senden"],
      ], in: composer)
    attach(composer, "New Message")

    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Mitteilungen"].click()
    assertLaidOut(
      [
        text("Berechtigung", in: settings), settings.buttons["Erlauben …"],
        text("Absender und Betreff anzeigen", in: settings),
        settings.switches["Absender und Betreff anzeigen"],
        settings.buttons["Befehlspalette öffnen"],
      ], in: settings)
    attach(settings, "Settings › Notifications")
  }

  // #2153: Settings › Appearance switches every window to Light or Dark at once, and a relaunch
  // opens in the saved choice before the first window draws.
  func testAppearance() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    func attach(_ element: XCUIElement, _ name: String) {
      let attachment = XCTAttachment(screenshot: element.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    // The brightness of a window's empty lower-right corner, which shows its content surface.
    func brightness(_ element: XCUIElement) throws -> CGFloat {
      let bitmap = try XCTUnwrap(
        element.screenshot().image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
      let color = try XCTUnwrap(
        bitmap.colorAt(x: bitmap.pixelsWide * 9 / 10, y: bitmap.pixelsHigh * 9 / 10)?
          .usingColorSpace(.deviceRGB))
      return color.brightnessComponent
    }
    // React Native macOS exposes a radio row as a group whose value reads its role and state.
    func row(_ appearance: String) -> XCUIElement { settings.otherElements[appearance] }
    func choose(_ appearance: String) {
      row(appearance).click()
      XCTAssertEqual(row(appearance).value as? String, "radio button, checked")
    }
    // AppKit redraws the windows after the click, so the corner is polled.
    func expect(_ element: XCUIElement, dark: Bool) {
      let drawn = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in
          guard let value = try? brightness(element) else { return false }
          return dark ? value < 0.3 : value > 0.7
        }, object: nil)
      XCTAssertEqual(XCTWaiter().wait(for: [drawn], timeout: 10), .completed)
    }

    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Appearance"].click()
    XCTAssertTrue(row("System").waitForExistence(timeout: 10))
    XCTAssertEqual(row("System").value as? String, "radio button, checked")
    XCTAssertTrue(
      text(
        "System follows macOS. Increase Contrast and Reduce Transparency apply in every choice.",
        in: settings
      ).exists)
    choose("Dark")
    expect(settings, dark: true)
    expect(window, dark: true)
    attach(settings, "Settings › Appearance · Dark")
    choose("Light")
    expect(settings, dark: false)
    expect(window, dark: false)
    attach(settings, "Settings › Appearance · Light")
    // #2222: Message list › Preview lines, one line by default; three lines make every row taller.
    let lines = settings.popUpButtons["Preview lines"]
    func preview(_ to: String) {
      lines.click()
      let item = app.menuItems[to]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      item.click()
      waitUntil { lines.value as? String == to }
    }
    let message = window.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Gmail update 001")
    )
    .firstMatch
    XCTAssertTrue(lines.waitForExistence(timeout: 10))
    XCTAssertEqual(lines.value as? String, "1 Line")
    XCTAssertTrue(text("Row height follows the macOS sidebar icon size.", in: settings).exists)
    let oneLine = message.frame.height
    preview("3 Lines")
    waitUntil { message.frame.height > oneLine + 20 }
    attach(settings, "Settings › Appearance · 3 preview lines")
    attach(window, "Inbox · 3 preview lines")
    choose("Dark")
    expect(settings, dark: true)

    app.terminate()
    app.launch()
    XCTAssertTrue(window.waitForExistence(timeout: 30))
    expect(window, dark: true)
    XCTAssertTrue(message.waitForExistence(timeout: 60))
    waitUntil { message.frame.height > oneLine + 20 }
    attach(window, "Inbox after relaunch · Dark · 3 preview lines")
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Appearance"].click()
    XCTAssertTrue(row("Dark").waitForExistence(timeout: 10))
    XCTAssertEqual(row("Dark").value as? String, "radio button, checked")
    XCTAssertEqual(lines.value as? String, "3 Lines")
    attach(settings, "Settings › Appearance after relaunch · Dark")
    preview("None")
    waitUntil { message.frame.height < oneLine }
    attach(window, "Inbox · no preview · Dark")
    preview("1 Line")
    waitUntil { abs(message.frame.height - oneLine) < 1 }
    choose("System")
  }

  // #2605: Settings › Notifications' Dock badge pop-up chooses Unread in Inbox, asking for
  // notification permission the first time. The runner cannot read the Dock tile's badge, so the
  // count it draws is checked from the shell (docs/native-journeys.md).
  func testDockBadge() throws {
    try dockBadge(appearance: "Light")
  }

  func testDockBadgeDark() throws {
    try dockBadge(appearance: "Dark")
  }

  private func dockBadge(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let path = try XCTUnwrap(environment["UNWIRED_APP_PATH"])
    let app = XCUIApplication(url: URL(fileURLWithPath: path))
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-interfaceLanguage", "en"]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Appearance"].click()
    let look = settings.otherElements[appearance]
    XCTAssertTrue(look.waitForExistence(timeout: 10))
    look.click()
    waitUntil { look.value as? String == "radio button, checked" }
    settings.buttons["Notifications"].click()
    let badge = settings.popUpButtons["Dock badge"]
    XCTAssertTrue(badge.waitForExistence(timeout: 15))
    XCTAssertEqual(badge.value as? String, "Off")
    // Each run's disposable identity asks for permission again. Another copy of the app shares
    // its name, so the one request that appears after the choice is this run's.
    let center = XCUIApplication(bundleIdentifier: "com.apple.notificationcenterui")
    let requests = center.groups.matching(
      NSPredicate(format: "label BEGINSWITH %@", "“Unwired Mail” Notifications"))
    XCTAssertEqual(requests.count, 0)
    badge.click()
    app.menuItems["Unread in Inbox"].click()
    let request = requests.firstMatch
    XCTAssertTrue(request.waitForExistence(timeout: 15))
    XCTAssertEqual(requests.count, 1)
    // The banner shows Options while the pointer is over it. Its menu (Allow, Don't Allow) is not
    // in the accessibility tree, so Allow is chosen from the keyboard.
    request.hover()
    let options = request.menuButtons["Options"]
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    options.click()
    center.typeKey(.downArrow, modifierFlags: [])
    center.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(text("Allowed", in: settings).waitForExistence(timeout: 30))
    waitUntil { badge.value as? String == "Unread in Inbox" }
    // #2811: the Mac's alert sounds and each Profile's Badge and sound switch.
    let sound = settings.popUpButtons["New mail sound"]
    XCTAssertEqual(sound.value as? String, "Default")
    sound.click()
    app.menuItems["Glass"].click()
    waitUntil { sound.value as? String == "Glass" }
    let profile = settings.switches["Badge and sound for Primary Profile"]
    XCTAssertTrue(profile.waitForExistence(timeout: 10))
    let attachment = XCTAttachment(screenshot: settings.screenshot())
    attachment.name = "Settings › Notifications, Unread in Inbox and Glass (\(appearance))"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // #1538: a window switched to a Mail Profile that owns no mailbox shows No Mailboxes, with
  // Manage Mail Profiles… opening Settings › Mail Profiles, in each appearance.
  func testMailProfileWithoutMailboxes() throws {
    try mailProfileWithoutMailboxes(appearance: "Light")
  }

  func testMailProfileWithoutMailboxesDark() throws {
    try mailProfileWithoutMailboxes(appearance: "Dark")
  }

  private func mailProfileWithoutMailboxes(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let app = XCUIApplication(
      url: URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"])))
    app.launchArguments += [
      "-interfaceLanguage", "en", "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    let settings = app.windows["settings-window"]
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Profiles"].click()
    settings.buttons["Add Profile…"].click()
    let sheet = settings.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    sheet.textFields.firstMatch.click()
    sheet.typeText("Work")
    sheet.buttons["Create"].click()
    XCTAssertTrue(settings.buttons["Work"].waitForExistence(timeout: 15))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))

    window.buttons["Profile, Primary Profile"].click()
    app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Work")).firstMatch.click()
    XCTAssertTrue(window.buttons["Profile, Work"].waitForExistence(timeout: 15))
    func labelled(_ label: String) -> XCUIElement {
      window.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
        .firstMatch
    }
    // The heading names the Profile's scope, not Gmail, and the sidebar keeps Favorites only.
    XCTAssertTrue(labelled("All Inboxes. No mailboxes").waitForExistence(timeout: 30))
    XCTAssertTrue(labelled("No Mailboxes").exists)
    XCTAssertTrue(labelled("Move a mailbox into Work from its current Profile.").exists)
    // No mailbox section header or Inbox row names either account.
    XCTAssertFalse(
      window.descendants(matching: .any)
        .matching(NSPredicate(format: "label CONTAINS %@", "@example.invalid")).firstMatch.exists)
    let attachment = XCTAttachment(screenshot: window.screenshot())
    attachment.name = "Mail Profile without mailboxes, \(appearance)"
    attachment.lifetime = .keepAlways
    add(attachment)
    try audit(app, "Mail Profile without mailboxes")

    window.buttons["Manage Profiles…"].click()
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    XCTAssertTrue(settings.buttons["Add Profile…"].waitForExistence(timeout: 10))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
  }

  private func keyboardAndAccessibility(appearance: String) throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    XCTAssertEqual(environment["UNWIRED_TEST_SCENARIO"], "registration-performance")
    let appURL = URL(fileURLWithPath: try XCTUnwrap(environment["UNWIRED_APP_PATH"]))
    // Cut and Copy write the desktop's pasteboard; give the person their contents back unless
    // something else has written it since the journey's last write.
    let pasteboard = NSPasteboard.general
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    var written = pasteboard.changeCount
    addTeardownBlock {
      guard pasteboard.changeCount == written else { return }
      pasteboard.clearContents()
      pasteboard.writeObjects(saved)
    }
    let app = XCUIApplication(url: appURL)
    // Settings › Appearance for this launch, which the app applies whatever the Mac's appearance.
    app.launchArguments += [
      "-interfaceLanguage", "en", "-UnwiredAppearance", appearance.lowercased(),
    ]
    app.launch()
    addTeardownBlock { if app.state != .notRunning { app.terminate() } }
    let window = app.windows["Inbox 1"]
    performanceSetup(app, window: window)
    func row(_ subject: String) -> XCUIElement {
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", subject)).firstMatch
    }
    try audit(app, "Inbox")

    // Search Mail focuses the search field, which takes typing, Cut and Paste.
    let search = window.textFields["Search senders and subjects"]
    runCommand("Search Mail", in: app)
    waitForFocus(search)
    app.typeText("Outlook update 003")
    XCTAssertTrue(row("Outlook update 003").waitForExistence(timeout: 15))
    waitUntil { !row("Outlook update 004").exists }
    app.typeKey("a", modifierFlags: .command)
    app.typeKey("x", modifierFlags: .command)
    waitUntil { search.value as? String == "" }
    XCTAssertEqual(pasteboard.string(forType: .string), "Outlook update 003")
    written = pasteboard.changeCount
    app.typeKey("v", modifierFlags: .command)
    waitUntil { search.value as? String == "Outlook update 003" }
    XCTAssertTrue(row("Outlook update 003").waitForExistence(timeout: 15))
    // Escape closes the palette and hands focus back to the control that had it.
    let closed = window.screenshot()
    app.typeKey("k", modifierFlags: .command)
    let command = window.textFields["Type a command"]
    waitForFocus(command)
    assertPaletteDrawn(in: window, beneath: command, over: closed)
    try audit(app, "Command Palette")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(command.waitForNonExistence(timeout: 10))
    waitForFocus(search)
    // Down reaches Account, then two Up presses return to the interior Search Mail command.
    // If Up does nothing, Return opens Settings instead, so focus cannot return to search.
    app.typeKey("k", modifierFlags: .command)
    waitForFocus(command)
    for key in [XCUIKeyboardKey.downArrow, .downArrow, .downArrow, .upArrow, .upArrow] {
      app.typeKey(key, modifierFlags: [])
    }
    // #1194: the highlighted command is the selected element assistive technology reads.
    let highlighted = window.buttons.matching(
      NSPredicate(format: "selected == true AND label BEGINSWITH %@", "Search Mail")
    ).firstMatch
    XCTAssertTrue(highlighted.waitForExistence(timeout: 5))
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(command.waitForNonExistence(timeout: 10))
    waitForFocus(search)
    let settings = app.windows["settings-window"]
    XCTAssertFalse(settings.exists)
    runCommand("Account", in: app)
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    try audit(app, "Settings")
    // #1196: a remote-content policy is a pop-up whose AppKit menu owns the choice and dismissal.
    settings.buttons["Privacy & Data"].click()
    let policy = settings.popUpButtons["On this device"]
    XCTAssertTrue(policy.waitForExistence(timeout: 15))
    XCTAssertEqual(policy.value as? String, "Ask")
    policy.click()
    let never = app.menuItems["Never"]
    XCTAssertTrue(never.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(never.waitForNonExistence(timeout: 5))
    XCTAssertEqual(policy.value as? String, "Ask")
    policy.click()
    never.click()
    waitUntil { policy.value as? String == "Never" }
    try audit(app, "Privacy & Data")
    // Writing tools in the reply need Mail Assistance Enablement; this build's model is synthetic.
    settings.switches["Mail Assistance"].click()
    XCTAssertTrue(text("On-device assistance is on.", in: settings).waitForExistence(timeout: 15))
    // #1196: so is the interface language.
    settings.buttons["Language"].click()
    let language = settings.popUpButtons["Language"]
    XCTAssertTrue(language.waitForExistence(timeout: 15))
    // The journey launches with `-interfaceLanguage en`, which chooses English (#2359).
    XCTAssertEqual(language.value as? String, "English")
    try audit(app, "Language")
    profileRemovalJourney(app, settings: settings)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))

    // #1125: Move's AppKit menu lists the Microsoft mailbox's own folders. Escape and a click
    // outside dismiss it; the keyboard chooses a folder, which moves the message and closes its
    // reader.
    func searchFor(_ query: String) {
      runCommand("Search Mail", in: app)
      waitForFocus(search)
      app.typeKey("a", modifierFlags: .command)
      app.typeText(query)
      XCTAssertTrue(row(query).waitForExistence(timeout: 15))
    }
    searchFor("Garden plans for spring")
    row("Garden plans for spring").click()
    XCTAssertTrue(body("seed order", in: window).waitForExistence(timeout: 15))
    try linkSheetJourney(app, window: window)
    searchFor("Quarterly planning")
    row("Quarterly planning").click()
    let agenda = body("Agenda for Thursday.", in: window)
    XCTAssertTrue(agenda.waitForExistence(timeout: 15))
    let move = window.menuButtons["Folders"]
    let projects = app.menuItems["Projects"]
    move.click()
    XCTAssertTrue(projects.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(projects.waitForNonExistence(timeout: 5))
    move.click()
    XCTAssertTrue(projects.waitForExistence(timeout: 5))
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).click()
    XCTAssertTrue(projects.waitForNonExistence(timeout: 5))
    XCTAssertTrue(agenda.exists)
    move.click()
    XCTAssertTrue(projects.waitForExistence(timeout: 5))
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(projects.waitForNonExistence(timeout: 5))
    XCTAssertTrue(agenda.waitForNonExistence(timeout: 15))
    let moved = text("Moved: “Quarterly planning”.", in: window)
    XCTAssertTrue(moved.waitForExistence(timeout: 10))
    assertProviderActionsSettled(window, provider: "Microsoft")
    XCTAssertTrue(moved.exists)
    searchFor("Outlook update 003")

    // Reply from the palette starts a Draft beside the reader; it keeps typed text across relaunch.
    row("Outlook update 003").click()
    XCTAssertTrue(body("Outlook update 003 body.", in: window).waitForExistence(timeout: 15))
    waitUntil { row("Outlook update 003").isSelected }
    try audit(app, "Reader")
    runCommand("Reply", in: app)
    // The reply has its recipient, so its body takes keyboard focus (#3734); once typed into, it
    // is found by its text.
    let message = window.textViews.matching(
      NSPredicate(format: "hasKeyboardFocus == true AND label CONTAINS %@", "Message")
    ).firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 15))
    app.typeText("Keyboard reply")
    let typed = window.textViews.matching(
      NSPredicate(format: "value CONTAINS %@", "Keyboard reply")
    )
    .firstMatch
    XCTAssertTrue(typed.waitForExistence(timeout: 10))
    // Paste goes through the Edit menu into the body as well.
    app.typeKey("a", modifierFlags: .command)
    app.typeKey("c", modifierFlags: .command)
    waitUntil { pasteboard.string(forType: .string) == "Keyboard reply" }
    written = pasteboard.changeCount
    app.typeKey(.rightArrow, modifierFlags: [])
    app.typeKey("v", modifierFlags: .command)
    waitUntil { typed.value as? String == "Keyboard replyKeyboard reply" }
    try audit(app, "Composer")
    try linkEditorJourney(app, window: window, typed: typed, appearance: appearance)
    // #1211: the reader's toolbar above the docked reply takes clicks. Folders opens its menu and
    // the read toggle flips, and the reply keeps its text.
    move.click()
    XCTAssertTrue(projects.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(projects.waitForNonExistence(timeout: 5))
    let read = window.buttons["Mark as Read"]
    let unread = window.buttons["Mark as Unread"]
    let (toggle, toggled) = read.exists ? (read, unread) : (unread, read)
    toggle.click()
    XCTAssertTrue(toggled.waitForExistence(timeout: 10))
    assertProviderActionsSettled(window, provider: "Microsoft")
    XCTAssertEqual(typed.value as? String, "Keyboard replyKeyboard reply")
    // The composer hides the search field; Search Mail shows it again, and clearing the query lists
    // the Inbox again.
    runCommand("Search Mail", in: app)
    waitForFocus(search)
    app.typeKey("a", modifierFlags: .command)
    app.typeKey(.delete, modifierFlags: [])
    // Only Save stores the reply (#1609) and its link (#1792); Close asks first.
    window.buttons["Close"].click()
    let save = window.sheets.firstMatch.buttons["Save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    save.click()
    XCTAssertTrue(typed.waitForNonExistence(timeout: 10))
    let draft = row("Draft. Re: Outlook update 003")
    showDrafts(window)
    XCTAssertTrue(draft.waitForExistence(timeout: 15))
    app.terminate()
    app.launch()
    showDrafts(window)
    XCTAssertTrue(draft.waitForExistence(timeout: 30))
    draft.click()
    XCTAssertTrue(typed.waitForExistence(timeout: 15))
    XCTAssertEqual(typed.value as? String, "Keyboard replyKeyboard reply")
    typed.click()
    app.typeKey("a", modifierFlags: .command)
    let edit = window.buttons["Edit Link"]
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    edit.click()
    let destination = app.textFields["Link"]
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    XCTAssertEqual(destination.value as? String, "https://example.com/garden")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    try detailCheckJourney(app, window: window, typed: typed, appearance: appearance)

    // Window commands: a new Inbox, cycling, Show Inbox and closing, each window with its own view.
    app.typeKey("n", modifierFlags: [.command, .option])
    let second = app.windows["Inbox 2"]
    XCTAssertTrue(second.waitForExistence(timeout: 15))
    XCTAssertTrue(
      second.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "No Thread Selected")
      ).firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(typed.exists)
    // Windows are listed front to back.
    func front(_ identifier: String) {
      waitUntil { app.windows.firstMatch.identifier == identifier }
    }
    front("inbox-window-2")
    app.typeKey("`", modifierFlags: .command)
    front("inbox-window-1")
    app.typeKey("`", modifierFlags: .command)
    front("inbox-window-2")
    app.typeKey("0", modifierFlags: [.command, .shift])
    front("inbox-window-1")
    app.typeKey("`", modifierFlags: .command)
    front("inbox-window-2")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(second.waitForNonExistence(timeout: 10))
    front("inbox-window-1")
    XCTAssertTrue(typed.exists)

    // #1266: Expand saves the Draft and moves it into its own New Message window, closing the
    // overlay; Command-W closes that window, and the app keeps running. Its Save Draft returns the
    // Draft to the Inbox window's overlay (#1671).
    window.buttons["Expand"].click()
    let composer = app.windows["composer-window-1"]
    XCTAssertTrue(composer.waitForExistence(timeout: 15))
    XCTAssertEqual(composer.title, "New Message")
    let windowBody = composer.textViews.matching(
      NSPredicate(format: "value CONTAINS %@", "Keyboard reply")
    ).firstMatch
    XCTAssertTrue(windowBody.waitForExistence(timeout: 15))
    XCTAssertEqual(windowBody.value as? String, "Keyboard replyKeyboard reply")
    XCTAssertTrue(typed.waitForNonExistence(timeout: 10))
    XCTAssertFalse(composer.buttons["Expand"].exists)
    // #1286: Send and the Command Palette sit in the toolbar row beside the window controls and
    // take clicks there.
    let send = composer.buttons["Send"]
    XCTAssertTrue(send.waitForExistence(timeout: 10))
    XCTAssertEqual(
      send.frame.midY, composer.buttons[XCUIIdentifierCloseWindow].frame.midY, accuracy: 3)
    // #2094: closed, the Command Input keeps only its symbol and key cap in 75pt.
    XCTAssertEqual(composer.buttons["Open Command Palette"].frame.width, 75, accuracy: 1)
    let composerClosed = composer.screenshot()
    composer.buttons["Open Command Palette"].click()
    let query = composer.textFields.matching(NSPredicate(format: "label == %@", "Type a command"))
      .firstMatch
    XCTAssertTrue(query.waitForExistence(timeout: 10))
    assertPaletteDrawn(in: composer, beneath: query, over: composerClosed)
    composer.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 10))
    // Both native exits must reach the regular editor's save question and recipient guard (#1609).
    let to = composer.textFields.matching(NSPredicate(format: "label == %@", "To")).firstMatch
    XCTAssertTrue(to.waitForExistence(timeout: 10))
    typeRecipient(to, "unfinished")
    waitUntil { to.value as? String == "unfinished" }
    let question = composer.sheets.firstMatch
    composer.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(question.buttons["Save Draft"].waitForExistence(timeout: 10))
    question.buttons["Save Draft"].click()
    let invalid = text("Correct or remove the invalid address to close this Draft.", in: composer)
    XCTAssertTrue(invalid.waitForExistence(timeout: 10))
    // Quit asks too, and Cancel keeps the app running with the Draft open.
    composer.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(question.buttons["Cancel"].waitForExistence(timeout: 10))
    question.buttons["Cancel"].click()
    XCTAssertTrue(question.waitForNonExistence(timeout: 10))
    XCTAssertEqual(app.state, .runningForeground)
    to.click()
    composer.typeKey("a", modifierFlags: .command)
    composer.typeKey(.delete, modifierFlags: [])
    waitUntil { (to.value as? String ?? "").isEmpty }
    func capture(_ element: XCUIElement, _ name: String) {
      let shot = XCTAttachment(screenshot: element.screenshot())
      shot.name = "#1671 \(name) \(appearance)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    composer.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(question.buttons["Save Draft"].waitForExistence(timeout: 10))
    capture(composer, "C1 Close the New Message window")
    question.buttons["Save Draft"].click()
    XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
    // A composer unmount aborted the host within seconds before (#1174).
    Thread.sleep(forTimeInterval: 5)
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertTrue(typed.waitForExistence(timeout: 15))
    front("inbox-window-1")
    XCTAssertEqual(typed.value as? String, "Keyboard replyKeyboard reply")
    capture(window, "C2 Back in its Inbox window")
    // The refused Quit was cancelled, so it did not terminate after the later successful Close.
    // A fresh New Message window also permits Quit through its own successful save/close guard.
    window.buttons["Expand"].click()
    let quittingComposer = app.windows["composer-window-2"]
    XCTAssertTrue(quittingComposer.waitForExistence(timeout: 15))
    XCTAssertTrue(quittingComposer.buttons["Send"].waitForExistence(timeout: 15))
    quittingComposer.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
  }

  // #1898: a Writing tools rewrite of the reply says which details it changed. The synthetic
  // rewrite keeps the reply's link, so Replace Text takes the accent tint; once the reply has a
  // time the rewrite drops, Keep Original does. Return stays with the body (#1900).
  private func detailCheckJourney(
    _ app: XCUIApplication, window: XCUIElement, typed: XCUIElement, appearance: String
  ) throws {
    let reply = "Keyboard replyKeyboard reply"
    let replace = window.buttons["Replace your text with this rewrite"]
    let keep = window.buttons["Keep your text and close this suggestion"]
    let withChanges = window.buttons[
      "Replace your text with this rewrite, including its changed details"]
    // Selectable text is a text view holding its words as its value.
    func shown(_ words: String) -> XCUIElement {
      window.textViews.matching(NSPredicate(format: "value CONTAINS %@", words)).firstMatch
    }
    func review(_ state: String) throws {
      // With the caret at the end and no selection, Writing tools rewrite the whole body.
      typed.click()
      app.typeKey(.downArrow, modifierFlags: .command)
      writingTool("Rewrite the message body", in: window, of: app).click()
      XCTAssertTrue(keep.waitForExistence(timeout: 15))
      XCTAssertTrue(window.buttons["Try Again to get writing help"].exists)
      let capture = XCTAttachment(screenshot: window.screenshot())
      capture.name = "Writing tools \(state) \(appearance)"
      capture.lifetime = .keepAlways
      add(capture)
      try audit(app, "Writing tools \(state)")
    }
    try review("W1")
    XCTAssertTrue(shown("Kept: https://example.com/garden").exists)
    XCTAssertTrue(replace.exists)
    XCTAssertFalse(withChanges.exists)
    // Keyboard focus stays in the body, which takes Return for a new line. Like any edit, it
    // closes the result, and Undo removes it.
    app.typeKey(.return, modifierFlags: [])
    waitUntil { typed.value as? String == reply + "\n" }
    XCTAssertTrue(keep.waitForNonExistence(timeout: 10))
    app.typeKey("z", modifierFlags: .command)
    waitUntil { typed.value as? String == reply }
    writingTool("Rewrite the message body", in: window, of: app).click()
    XCTAssertTrue(replace.waitForExistence(timeout: 15))
    replace.click()
    XCTAssertTrue(keep.waitForNonExistence(timeout: 10))
    // With the result closed, only the body holds the rewrite.
    let rewritten = window.textViews.matching(
      NSPredicate(format: "value == %@", "Synthetic rewrite of local mail.")
    ).firstMatch
    XCTAssertTrue(rewritten.waitForExistence(timeout: 10))
    rewritten.click()
    app.typeKey("z", modifierFlags: .command)
    waitUntil { typed.value as? String == reply }
    app.typeKey(.downArrow, modifierFlags: .command)
    app.typeText(" at 9:30")
    waitUntil { typed.value as? String == reply + " at 9:30" }
    try review("W2")
    // #1902: the count line is one text element between the result text and its row.
    let count = shown("1 detail differs from your original. Compare it before using this rewrite.")
    let row = text("Time. Original: 9:30. Rewrite: —. Removed", in: window)
    XCTAssertTrue(count.exists)
    XCTAssertEqual(
      window.textViews.matching(NSPredicate(format: "value CONTAINS %@", "detail differs")).count, 1
    )
    XCTAssertTrue(row.exists)
    XCTAssertGreaterThan(count.frame.minY, shown("Synthetic rewrite of local mail.").frame.maxY)
    XCTAssertLessThan(count.frame.maxY, row.frame.minY)
    // Queries return elements in accessibility order, which VoiceOver follows.
    let order = window.descendants(matching: .any).matching(
      NSPredicate(
        format: "(elementType == %d AND (value CONTAINS %@ OR value CONTAINS %@))"
          + " OR (elementType == %d AND label CONTAINS %@)",
        XCUIElement.ElementType.textView.rawValue, "Synthetic rewrite", "detail differs",
        XCUIElement.ElementType.staticText.rawValue, ". Original: ")
    ).allElementsBoundByIndex.map { element -> String in
      if element.elementType == .staticText { return "row" }
      return (element.value as? String ?? "").contains("Synthetic") ? "rewrite" : "count"
    }
    XCTAssertEqual(order, ["rewrite", "count", "row"])
    XCTAssertEqual(
      window.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", ". Original: ")).count, 1
    )
    XCTAssertTrue(withChanges.exists)
    XCTAssertFalse(replace.exists)
    keep.click()
    XCTAssertTrue(keep.waitForNonExistence(timeout: 10))
    XCTAssertEqual(typed.value as? String, reply + " at 9:30")
    typed.click()
    app.typeKey(.downArrow, modifierFlags: .command)
    for _ in 0..<8 { app.typeKey(.delete, modifierFlags: []) }
    waitUntil { typed.value as? String == reply }
  }

  // #1792: the format bar's Link control adds a link to the selected reply text in its native
  // popover, Link focused; an invalid destination says why, Escape keeps the selection, and one
  // Undo reverts the applied link.
  private func linkEditorJourney(
    _ app: XCUIApplication, window: XCUIElement, typed: XCUIElement, appearance: String
  ) throws {
    let body = typed.value as? String
    app.typeKey("a", modifierFlags: .command)
    let addLink = window.buttons["Add Link"]
    waitUntil { addLink.isEnabled }
    addLink.click()
    let destination = app.textFields["Link"]
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    waitForFocus(destination)
    XCTAssertEqual(destination.value as? String, "")
    XCTAssertEqual(app.textFields["Text"].value as? String, body)
    XCTAssertFalse(app.buttons["Remove Link"].exists)
    let apply = app.buttons["Apply"]
    XCTAssertFalse(apply.isEnabled)
    let capture = XCTAttachment(screenshot: app.screenshot())
    capture.name = "Add Link \(appearance)"
    capture.lifetime = .keepAlways
    add(capture)
    try audit(app, "Link Editor")
    app.typeText("not a link\r")
    let reason = text("Enter a valid web, email or phone link.", in: app)
    XCTAssertTrue(reason.waitForExistence(timeout: 10))
    XCTAssertFalse(apply.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    XCTAssertEqual(typed.value as? String, body)
    XCTAssertTrue(addLink.isEnabled)
    addLink.click()
    waitForFocus(destination)
    XCTAssertEqual(app.textFields["Text"].value as? String, body)
    app.typeText("https://example.com/garden")
    waitUntil { apply.isEnabled }
    apply.click()
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    let edit = window.buttons["Edit Link"]
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    XCTAssertEqual(typed.value as? String, body)
    // The format bar's Undo, on Edit Link's row; an earlier move's notice offers its own Undo.
    let undo = try XCTUnwrap(
      window.buttons.matching(identifier: "Undo").allElementsBoundByIndex.first {
        abs($0.frame.midY - edit.frame.midY) < 1
      })
    undo.click()
    // Undo leaves the caret after the text, so Edit Link is unavailable once no link touches it.
    waitUntil { !edit.isEnabled }
    XCTAssertEqual(typed.value as? String, body)
    window.buttons["Redo"].click()
    XCTAssertTrue(edit.waitForExistence(timeout: 10))
    edit.click()
    XCTAssertTrue(app.buttons["Remove Link"].waitForExistence(timeout: 10))
    XCTAssertEqual(destination.value as? String, "https://example.com/garden")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(destination.waitForNonExistence(timeout: 10))
    typed.click()
  }

  // Opens the key window's Command Palette, narrows it to one command and runs it with Return.
  private func runCommand(_ name: String, in app: XCUIApplication) {
    app.typeKey("k", modifierFlags: .command)
    let input = app.textFields.matching(NSPredicate(format: "label == %@", "Type a command"))
      .firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    waitForFocus(input)
    app.typeText(name)
    waitUntil { input.value as? String == name }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(input.waitForNonExistence(timeout: 10))
  }

  // #1573: the open palette's panel draws beneath its query field over what the window showed
  // before it opened, so most points sampled there change colour.
  private func assertPaletteDrawn(
    in window: XCUIElement, beneath query: XCUIElement, over closed: XCUIScreenshot,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    // The panel eases in over 200 ms.
    Thread.sleep(forTimeInterval: 0.5)
    let open = window.screenshot()
    let capture = XCTAttachment(screenshot: open)
    capture.name = "Command Palette open"
    capture.lifetime = .keepAlways
    add(capture)
    func bitmap(_ shot: XCUIScreenshot) -> NSBitmapImageRep? {
      shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        .map(NSBitmapImageRep.init(cgImage:))
    }
    guard let before = bitmap(closed), let after = bitmap(open),
      before.pixelsWide == after.pixelsWide, before.pixelsHigh == after.pixelsHigh
    else {
      return XCTFail("the window's captures differ in size", file: file, line: line)
    }
    // The 460pt panel's first rows, inside the window.
    let field = query.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
    let panel = CGRect(x: field.minX + 12, y: field.maxY + 18, width: 436, height: 240)
      .intersection(CGRect(origin: .zero, size: window.frame.size))
    let scale = CGFloat(after.pixelsWide) / window.frame.width
    var sampled = 0
    var changed = 0
    for column in 0..<19 {
      for row in 0..<9 {
        let x = Int((panel.minX + panel.width * (CGFloat(column) + 0.5) / 19) * scale)
        let y = Int((panel.minY + panel.height * (CGFloat(row) + 0.5) / 9) * scale)
        guard let old = before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
          let new = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
        else { continue }
        sampled += 1
        let distance =
          abs(old.redComponent - new.redComponent) + abs(old.greenComponent - new.greenComponent)
          + abs(old.blueComponent - new.blueComponent)
        if distance > 0.03 { changed += 1 }
      }
    }
    print("PALETTE DRAWN " + json(["changed": changed, "sampled": sampled]))
    // Undrawn, no point changes; over white, the translucent glass changes few besides its rows.
    XCTAssertGreaterThan(
      changed * 10, sampled, "the open palette's panel is not drawn", file: file, line: line)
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

  // Runs every XCTest accessibility audit on the app as shown, prints each issue as an
  // ACCESSIBILITY line and fails on one that no known gap explains.
  private func audit(_ app: XCUIApplication, _ screen: String) throws {
    // AppKit shows its text Touch Bar only while a text input has keyboard focus.
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
    let textFocused =
      focused.exists && [.textField, .searchField, .textView].contains(focused.elementType)
    try app.performAccessibilityAudit { issue in
      if issue.auditType == .parentChild && issue.element == nil {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Accessibility \(screen): \(issue.compactDescription)"
        capture.lifetime = .keepAlways
        self.add(capture)
      }
      let gap = self.knownAccessibilityGap(issue, in: app, screen: screen, textFocused: textFocused)
      print(
        "ACCESSIBILITY "
          + self.json([
            "screen": screen, "audit": issue.compactDescription, "textFocused": textFocused,
            "elementType": issue.element?.elementType.rawValue ?? -1,
            "label": issue.element?.label ?? "", "knownGap": gap ?? "",
          ]))
      return gap != nil
    }
  }

  // XCTest's contrast audit flags text whose drawn pixels pass, and text that another window or
  // view covers, that a sheet dims in the window it belongs to, or that the list fades under the
  // search bar (#1550). Such text is audited where it is in front; other text passes when its own
  // capture is drawn at WCAG AA.
  private func drawnContrastGap(_ text: XCUIElement, in app: XCUIApplication) -> String? {
    if !text.isHittable { return "Covered" }
    // A hit test ignores other apps' windows, such as the crash alert UserNotificationCenter shows
    // when another process quits unexpectedly, though the audit measures what they draw (#3820).
    let center = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
    let alerts = center.state == .notRunning ? [] : (try? center.snapshot())?.children ?? []
    if alerts.contains(where: { $0.frame.intersects(text.frame) }) {
      return "Covered by a system alert"
    }
    let front = app.windows.firstMatch
    let sheet = front.sheets.firstMatch
    if sheet.exists && front.frame.contains(text.frame) && !sheet.frame.contains(text.frame) {
      return "Dimmed by a sheet"
    }
    // The list fades its last 72pt into the search bar's scroll edge (inbox-bar.tsx); text that
    // reaches above it is measured.
    if front.textFields["Search senders and subjects"].exists
      && text.frame.minY >= front.frame.maxY - 72
      && front.scrollViews.allElementsBoundByIndex.contains(where: {
        $0.frame.maxY == front.frame.maxY && $0.frame.contains(text.frame)
      })
    {
      return "Faded by the scroll edge"
    }
    guard let weakest = weakestWord(text), weakest >= 4.5 else { return nil }
    return String(format: "Weakest word drawn at %.2f:1", weakest)
  }

  // The WCAG contrast of a text's weakest drawn word. Pixels that stand out from the capture's most
  // common colour by 1.1:1 are ink, and ink within 2.5pt along a line forms a word. A word is
  // measured by its strongest pixel against its own backdrop, the most common colour within 1pt
  // of it. A thin stroke that never reaches its ink at 1x so counts with its neighbours, while
  // weaker text sharing the element, such as a secondary run, is its own words.
  private func weakestWord(_ element: XCUIElement) -> Double? {
    // Drawing the capture into an sRGB context converts it from its own colour space.
    guard
      let image = element.screenshot().image.cgImage(
        forProposedRect: nil, context: nil, hints: nil),
      let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let data = context.data else { return nil }
    let bytes = data.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
    let width = image.width
    let height = image.height
    let scale = Double(width) / element.frame.width
    func linear(_ channel: UInt8) -> Double {
      let value = Double(channel) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    func contrast(_ first: Double, _ second: Double) -> Double {
      (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
    var colors = [Int](repeating: 0, count: width * height)
    var luminances = [Double](repeating: 0, count: width * height)
    for pixel in colors.indices {
      let (red, green, blue) = (bytes[pixel * 4], bytes[pixel * 4 + 1], bytes[pixel * 4 + 2])
      colors[pixel] = Int(red) << 16 | Int(green) << 8 | Int(blue)
      luminances[pixel] = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    // The luminance of the most common colour among these pixels.
    func backdrop(_ pixels: [Int]) -> Double? {
      var counts: [Int: (count: Int, pixel: Int)] = [:]
      for pixel in pixels { counts[colors[pixel], default: (0, pixel)].count += 1 }
      return counts.values.max { $0.count < $1.count }.map { luminances[$0.pixel] }
    }
    guard let background = backdrop(Array(colors.indices)) else { return nil }
    let ink = luminances.map { contrast($0, background) >= 1.1 }
    let reach = Int((2.5 * scale).rounded())
    let margin = Int(scale.rounded())
    var seen = [Bool](repeating: false, count: ink.count)
    var weakest: Double?
    for start in ink.indices where ink[start] && !seen[start] {
      seen[start] = true
      var stack = [start]
      var word: [Int] = []
      while let pixel = stack.popLast() {
        word.append(pixel)
        let (x, y) = (pixel % width, pixel / width)
        for nextY in max(0, y - 1)...min(height - 1, y + 1) {
          for nextX in max(0, x - reach)...min(width - 1, x + reach) {
            let next = nextY * width + nextX
            if ink[next] && !seen[next] {
              seen[next] = true
              stack.append(next)
            }
          }
        }
      }
      // Smaller specks are anti-aliasing fringes and separators such as a middle dot, not words.
      guard Double(word.count) >= 8 * scale * scale else { continue }
      let xs = word.map { $0 % width }
      let ys = word.map { $0 / width }
      let columns = max(0, xs.min()! - margin)...min(width - 1, xs.max()! + margin)
      let around = (max(0, ys.min()! - margin)...min(height - 1, ys.max()! + margin))
        .flatMap { y in columns.map { y * width + $0 } }
      guard let local = backdrop(around) else { continue }
      let strongest = word.map { contrast(luminances[$0], local) }.max()!
      weakest = min(weakest ?? strongest, strongest)
    }
    return weakest
  }

  private static let privateCloudFooter =
    "When you ask, summaries and suggested replies may send the opened message, current-Thread context and readable attachments to Apple Private Cloud Compute. Rewrite sends the text you choose. Translation and background assistance stay on this Mac. Each choice applies only to its Profile on this Mac. Other devices and accounts keep their own choices."

  // The issue that owns each accessibility gap the audits still find, or why it is not the app's.
  private func knownAccessibilityGap(
    _ issue: XCUIAccessibilityAuditIssue, in app: XCUIApplication, screen: String, textFocused: Bool
  ) -> String? {
    let type = issue.element?.elementType
    let label = issue.element?.label ?? ""
    // AppKit's Touch Bar for a focused text view.
    let touchBar =
      type == .touchBar
      || (type == .popUpButton && ["list style", "text alignment"].contains(label))
    switch issue.auditType {
    // Private Cloud's row is dimmed until Mail Assistance is on; WCAG exempts inactive controls.
    case .contrast
    where type == .staticText && screen == "Privacy & Data"
      && ["Use Private Cloud", "Turn on Mail Assistance above to use Private Cloud."].contains(
        label):
      return "Inactive control"
    case .contrast where type == .staticText:
      return issue.element.flatMap { drawnContrastGap($0, in: app) }
    case .action where touchBar, .sufficientElementDescription where touchBar:
      return "AppKit Touch Bar"
    // The candidate bar's suggestion buttons report a parent that does not list them on these
    // audited screens. XCTest gives these issues no element or specific detail, so the focused
    // text input is the narrowest check. Other unlocated issues fail; xcresults hold captures.
    case .parentChild
    where issue.element == nil && issue.compactDescription == "Parent/Child mismatch"
      && textFocused && ["Command Palette", "Reader", "Composer"].contains(screen):
      return "AppKit Touch Bar"
    // An email address is the readable name of the signed-in account or of a mailbox's row.
    case .sufficientElementDescription
    where type == .staticText
      && [
        "relay@privaterelay.example.invalid", "casey@example.invalid", "other@example.invalid",
        "pat@example.invalid",
      ].contains(label):
      return "email address"
    // The Link Editor's hint, Private Cloud's explanation and the Writing tools result's privacy
    // note are sentences containing the word "text", not labels repeating their role.
    case _
    where type == .staticText && issue.compactDescription == "Label duplicates role description"
      && [
        "Enter a web, email or phone link for the selected text.", WindowTests.privateCloudFooter,
        "Written on this device. It may be inaccurate, is not saved, and changes nothing until you use it. Used text takes the style of the text before it.",
      ].contains(label):
      return "sentence"
    // A message link whose text is a web address reads as that address.
    case .sufficientElementDescription
    where type == .link
      && [label, issue.element?.title ?? ""].contains { $0.hasPrefix("https://") }:
      return "web address"
    default:
      return nil
    }
  }

  // Signs in with Apple and connects the Microsoft mailbox, casey@example.invalid.
  private func performanceSignIn(_ window: XCUIElement) {
    XCTAssertTrue(window.buttons["Continue"].waitForExistence(timeout: 30))
    window.buttons["Continue"].click()
    XCTAssertTrue(window.buttons["Sign in with Apple"].waitForExistence(timeout: 20))
    window.buttons["Sign in with Apple"].click()
    XCTAssertTrue(window.buttons["Microsoft 365 and Outlook"].waitForExistence(timeout: 15))
    window.buttons["Microsoft 365 and Outlook"].click()
    XCTAssertTrue(
      text("casey@example.invalid is connected", in: window).waitForExistence(timeout: 15))
    let presented = recoveryKey(in: window).value as? String ?? ""
    let entry = window.textFields["Last four characters"]
    entry.click()
    entry.typeText(String(presented.suffix(4)))
    window.buttons["Confirm Recovery Key"].click()
    XCTAssertTrue(window.buttons["Inbox. In casey@example.invalid"].waitForExistence(timeout: 15))
  }

  // Signs in with Apple and connects the synthetic Microsoft mailbox, confirms the Recovery Key,
  // which opens the Inbox, then adds the synthetic Gmail mailbox in Settings.
  private func performanceSetup(_ app: XCUIApplication, window: XCUIElement) {
    performanceSignIn(window)
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["settings-window"]
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.buttons["Email Accounts"].click()
    XCTAssertTrue(settings.buttons["Add Another Gmail Mailbox"].waitForExistence(timeout: 15))
    settings.buttons["Add Another Gmail Mailbox"].click()
    XCTAssertTrue(text("other@example.invalid", in: settings).waitForExistence(timeout: 15))
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    XCTAssertTrue(window.buttons["Inbox. In other@example.invalid"].waitForExistence(timeout: 30))
    XCTAssertTrue(
      window.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Gmail update 001"))
        .firstMatch.waitForExistence(timeout: 60))
  }

  // A reader's body text: a selectable text view for plain text, static text inside the isolated
  // WebKit view for HTML.
  private func body(_ marker: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(
      NSPredicate(
        format: "(elementType == %d OR elementType == %d) AND value CONTAINS %@",
        XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.staticText.rawValue,
        marker)
    ).firstMatch
  }

  // Samples whose result had rendered before XCUITest's first query: bounded by XCUITest itself.
  private var firstQueryResults = 0

  private func uptime() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }

  // When `shown` exists, every `also` exists and `without` does not, querying as fast as XCUITest
  // answers; a result missing after 10 s fails the journey.
  private func until(
    _ shown: XCUIElement, from start: Double, and also: XCUIElement?...,
    without hidden: XCUIElement? = nil
  ) -> Double {
    var queries = 1
    defer { if queries == 1 { firstQueryResults += 1 } }
    while !(shown.exists && also.allSatisfy { $0?.exists != false } && hidden?.exists != true) {
      queries += 1
      if uptime() - start > 10_000 {
        XCTFail("No rendered result within 10 s: \(shown)")
        break
      }
    }
    return uptime()
  }

  // The median time one accessibility query takes, which every sample includes at least once.
  private func queryOverhead(_ element: XCUIElement) -> Double {
    let durations = (0..<20).map { _ in
      let start = uptime()
      _ = element.exists
      return uptime() - start
    }.sorted()
    return durations[durations.count / 2]
  }

  // A key or format bar group's windows bracket its inputs, and `shows` is the body each must reach.
  private typealias PerformanceGroup = (
    name: String, budget: Double, windows: [(start: Double, end: Double)], firstQuery: Int,
    shows: [(text: String, marks: String)]
  )

  // Typing and formatting feedback: each sample runs from the key press or format bar button
  // release the app recorded to its first recorded edit of the body that shows exactly the
  // expected text and marks (bold 1, italic 2, underline 4 per character), so a later input
  // cannot hide a late result. The budget is the frame interval the app recorded.
  private func typingSamples(
    _ app: XCUIApplication, window: XCUIElement, body: XCUIElement
  ) -> [PerformanceGroup] {
    body.click()
    var groups: [PerformanceGroup] = []
    var text = ""
    var marks: [Int] = []
    func press(
      _ name: String, _ keys: [String], _ input: (String) -> Void, _ change: (String) -> Void
    ) {
      var windows: [(start: Double, end: Double)] = []
      var shows: [(text: String, marks: String)] = []
      for key in keys {
        let start = uptime()
        input(key)
        windows.append((start, uptime()))
        change(key)
        shows.append((text, marks.map(String.init).joined()))
      }
      groups.append((name, 0, windows, 0, shows))
    }
    let type = { (key: String) in app.typeKey(key, modifierFlags: []) }
    press("typing", "typing feedback test".map(String.init), type) { key in
      text += key
      marks.append(0)
    }
    // Command-B at the caret marks what is typed next.
    app.typeKey("b", modifierFlags: .command)
    press("marked-typing", " bold words".map(String.init), type) { key in
      text += key
      marks.append(1)
    }
    // Option-Shift-Left selects the last word; each shortcut toggles its mark on it, then back.
    app.typeKey(.leftArrow, modifierFlags: [.option, .shift])
    let bits = ["b": 1, "i": 2, "u": 4]
    let toggles = (0..<12).map { ["b", "i", "u"][$0 / 2 % 3] }
    let toggle = { (key: String) in
      for index in marks.indices.suffix(5) { marks[index] ^= bits[key, default: 0] }
    }
    press("formatting", toggles, { app.typeKey($0, modifierFlags: .command) }, toggle)
    // The format bar's mark buttons toggle the same marks on the still-selected word.
    let buttons = ["b": "Bold", "i": "Italic", "u": "Underline"]
    let click = { (key: String) in window.buttons[buttons[key, default: ""]].firstMatch.click() }
    press("format-bar", toggles, click, toggle)
    // Right collapses the selection at the word's end, so Command-B right after it turns bold off
    // for what is typed next and leaves the word bold (#1229).
    app.typeKey(.rightArrow, modifierFlags: [])
    app.typeKey("b", modifierFlags: .command)
    press("collapsed-typing", " end".map(String.init), type) { key in
      text += key
      marks.append(0)
    }
    return groups
  }

  private func reportPerformance(
    _ groups: [PerformanceGroup],
    evidence: URL, overhead: Double, name: String = "Warm-cache performance",
    composer: String? = nil
  ) throws {
    struct Record: Decodable {
      let event: String
      let milliseconds: Double?
      let uptime: Double?
      let text: String?
      let marks: String?
      let frameStart: Double?
    }
    let records = try String(contentsOf: evidence, encoding: .utf8)
      .split(separator: "\n")
      .map { try JSONDecoder().decode(Record.self, from: Data($0.utf8)) }
    func times(_ event: String) throws -> [Double] {
      try records.filter { $0.event == event }.map { try XCTUnwrap($0.uptime) }
    }
    let keys = records.filter { $0.event == "key-down" }
    // Indices into the evidence, which each source writes in the order it noted them.
    let edits = records.indices.filter { records[$0].event == "text-edit" }
    let draws = records.indices.filter { records[$0].event == "text-drawn" }
    var lastEdit = -1
    let presses = try times("mouse-down")
    let releases = try times("mouse-up")
    // Body requests the synthetic providers answered; priming the cache must have made some.
    let providerBodies = try times("provider-body")
    if groups.contains(where: { $0.name.hasPrefix("cached-body") }) {
      XCTAssertFalse(providerBodies.isEmpty, "The probe recorded no provider body request")
    }
    let stalls = try records.filter { $0.event == "stall" }.map {
      (uptime: try XCTUnwrap($0.uptime), milliseconds: try XCTUnwrap($0.milliseconds))
    }
    var lines: [String] = []
    var pressToRelease: [Double] = []
    // Nearest-rank percentiles.
    func percentile<Value>(_ sorted: [Value], _ rank: Double) -> Value {
      sorted[max(0, Int((rank * Double(sorted.count)).rounded(.up)) - 1)]
    }
    for var group in groups {
      // A key group runs from each recorded key press, and the format bar group from each
      // recorded release, to the first edit showing its result. The body's first draw after that
      // edit falls in the display frame that started last before it; display frames start every
      // interval from any recorded start. Frames late counts the frames that started after the
      // input and before that one: 0 is the next rendered frame.
      var drawn: [Double] = []
      var framesLate: [Int] = []
      if !group.shows.isEmpty {
        let inputs = group.name == "format-bar" ? releases : try times("key-down")
        let starts = try group.windows.map { window in
          try XCTUnwrap(
            inputs.last { $0 >= window.start && $0 <= window.end },
            "Missing input for \(group.name)")
        }
        group.budget = try XCTUnwrap(keys.compactMap(\.milliseconds).max())
        group.windows = try zip(starts, group.shows).map { start, shown in
          // Each input has its own edit, so a later input's result cannot stand in for it.
          let editIndex = try XCTUnwrap(
            edits.first {
              $0 > lastEdit && (records[$0].uptime ?? 0) >= start
                && records[$0].text == shown.text && records[$0].marks == shown.marks
            }, "No edit showed \(shown) for \(group.name)")
          lastEdit = editIndex
          let edit = records[editIndex]
          let end = try XCTUnwrap(edit.uptime)
          let drawIndex = try XCTUnwrap(
            draws.first { $0 > editIndex }, "No draw after \(shown) for \(group.name)")
          let draw = records[drawIndex]
          let drawEnd = try XCTUnwrap(draw.uptime)
          // A draw shows the body's latest edit; a result a later input replaced first never showed.
          let drawnEdit = edits.last { $0 < drawIndex }.map { records[$0] }
          XCTAssertTrue(
            drawnEdit?.text == edit.text && drawnEdit?.marks == edit.marks,
            "\(shown) for \(group.name) was replaced before it was drawn")
          let frameStart = try XCTUnwrap(draw.frameStart)
          let interval = try XCTUnwrap(draw.milliseconds)
          XCTAssertGreaterThan(frameStart, 0, "No display frame before \(group.name)")
          let frame = ((drawEnd - frameStart) / interval).rounded(.down)
          let next = ((start - frameStart) / interval).rounded(.up)
          drawn.append(drawEnd - start)
          framesLate.append(max(0, Int(frame - next)))
          return (start, end)
        }
      }
      // A click selects on release: its sample starts at the release of its last press.
      let windows = try group.windows.map { window -> (start: Double, end: Double) in
        if group.name == "launch-to-first-list" || !group.shows.isEmpty { return window }
        let press = try XCTUnwrap(
          presses.last(where: { $0 >= window.start && $0 <= window.end }),
          "Missing mouse press for \(group.name)")
        let release = try XCTUnwrap(
          releases.first(where: { $0 >= press && $0 <= window.end }),
          "Missing mouse release for \(group.name)")
        pressToRelease.append(release - press)
        return (release, window.end)
      }
      // A cached body is read from the encrypted cache, never from the provider.
      if group.name.hasPrefix("cached-body") {
        XCTAssertFalse(
          providerBodies.contains { body in group.windows.contains { $0.start...$0.end ~= body } },
          "\(group.name) requested a provider body")
      }
      let samples = windows.map { $0.end - $0.start }.sorted()
      let during = stalls.filter { stall in
        windows.contains { stall.uptime <= $0.end && stall.uptime + stall.milliseconds >= $0.start }
      }.map(\.milliseconds)
      var record: [String: Any] = [
        "interaction": group.name, "budgetMs": group.budget, "samplesMs": samples,
        "p50Ms": percentile(samples, 0.5), "p95Ms": percentile(samples, 0.95),
        "maxMs": samples.last ?? 0, "withinBudget": percentile(samples, 0.95) <= group.budget,
        "stallsMs": during, "resultsOnFirstQuery": group.firstQuery,
      ]
      if let composer { record["composer"] = composer }
      if !framesLate.isEmpty {
        framesLate.sort()
        record["drawnMs"] = drawn.sorted()
        record["framesLate"] = framesLate
        record["nextRenderedFrame"] = percentile(framesLate, 0.95) == 0
      }
      lines.append(json(record))
    }
    pressToRelease.sort()
    lines.append(
      json([
        "queryOverheadMs": overhead,
        "pressToReleaseMedianMs": pressToRelease.isEmpty
          ? 0 : pressToRelease[pressToRelease.count / 2],
        "sessionStallsMs": stalls.map(\.milliseconds),
      ]))
    print(lines.map { "PERFORMANCE \($0)" }.joined(separator: "\n"))
    let attachment = XCTAttachment(
      data: Data((lines.joined(separator: "\n") + "\n").utf8), uniformTypeIdentifier: "public.json")
    attachment.name = composer.map { "\(name) (\($0) composer)" } ?? name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func json(_ object: [String: Any]) -> String {
    // Callers pass only JSON values.
    // swiftlint:disable:next force_try
    let data = try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    return String(decoding: data, as: UTF8.self)
  }
}
