import XCTest

/// Settings icons keep their default size at the largest text size, so they stay clear of the names
/// and inside their cards. They are hidden from accessibility, so this measures their pixels.
final class PilotSettingsTextSizeTests: XCTestCase {
  @MainActor func testIconsKeepTheirSizeAsNamesGrow() throws {
    let standard = try measure(at: "UICTContentSizeCategoryL")
    let largest = try measure(at: "UICTContentSizeCategoryAccessibilityXXXL")
    for (name, before) in standard {
      let after = try XCTUnwrap(largest[name])
      XCTAssertGreaterThan(before.icon.width, 5, "\(name) has no icon where the test looks")
      XCTAssertEqual(after.icon.width, before.icon.width, accuracy: 1, "\(name) icon width")
      XCTAssertEqual(after.icon.height, before.icon.height, accuracy: 1, "\(name) icon height")
      XCTAssertGreaterThan(after.row, before.row, "\(name) row height")
    }
  }

  /// The bottom bar's round buttons, and on iPad the two Back buttons in Settings, do not grow with
  /// the text, so neither may their symbols.
  @MainActor func testSymbolsStayInsideRoundButtons() throws {
    let standard = try roundButtons(at: "UICTContentSizeCategoryL")
    let largest = try roundButtons(at: "UICTContentSizeCategoryAccessibilityXXXL")
    for (name, before) in standard {
      let after = try XCTUnwrap(largest[name])
      XCTAssertGreaterThan(before.width, 5, "\(name) has no symbol where the test looks")
      XCTAssertEqual(after.width, before.width, accuracy: 1, "\(name) symbol width")
      XCTAssertEqual(after.height, before.height, accuracy: 1, "\(name) symbol height")
    }
  }

  /// The size of the symbol in each round button, in points.
  @MainActor private func roundButtons(at textSize: String) throws -> [String: CGSize] {
    let app = XCUIApplication()
    let language = ["-AppleLanguages", "(en)", "-interfaceLanguage", "en"]
    let size = ["-UIPreferredContentSizeCategoryName", textSize]
    var sizes: [String: CGSize] = [:]
    // Only the middle of the button, which the circle fills.
    func measure(_ name: String, width: CGFloat) throws {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 20), name)
      sizes[name] = try inkSize(from: button.frame.midX - width / 2, width: width, in: button.frame)
    }

    XCUIDevice.shared.orientation = .portrait
    app.launchArguments = language + size
    app.launch()
    defer { app.terminate() }
    try measure("New Message", width: 30)
    try measure("Filter", width: 30)
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    if phone {
      // With a filter on, Search shrinks from a field to a round button.
      app.buttons["Filter"].firstMatch.tap()
      try measure("Search", width: 30)
      app.buttons["Filter"].firstMatch.tap()
    }
    app.textFields["Search"].firstMatch.tap()
    try measure("Close Search", width: 30)
    if phone { return sizes }

    app.terminate()
    app.launchArguments = language + size + ["-MobileFixture", "settings"]
    app.launch()
    try measure("Back to Mail", width: 28)
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mara Novak'")).firstMatch
    let mac = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mara’s MacBook Pro'"))
      .firstMatch
    row.tap()
    // A tap while Settings still opens can be lost.
    if !mac.waitForExistence(timeout: 5) { row.tap() }
    XCTAssertTrue(mac.waitForExistence(timeout: 10))
    mac.tap()
    try measure("Back", width: 20)
    return sizes
  }

  /// The size of each icon and the height of the element that names it, in points.
  @MainActor private func measure(at textSize: String) throws
    -> [String: (icon: CGSize, row: CGFloat)]
  {
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", "settings",
      "-UIPreferredContentSizeCategoryName", textSize,
    ]
    app.launch()
    defer { app.terminate() }
    XCTAssertTrue(app.buttons["Email Accounts"].waitForExistence(timeout: 20))
    let regular = app.frame.width > 500
    var sizes: [String: (icon: CGSize, row: CGFloat)] = [:]

    // The part of the account's circle that its monogram fills.
    let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mara Novak'"))
      .firstMatch.frame
    sizes["Account"] = (
      try inkSize(from: account.minX + (regular ? 14 : 23), width: regular ? 27 : 38, in: account),
      account.height
    )
    for name in ["Email Accounts", "Profiles", "Signatures"] {
      let row = app.buttons[name].frame
      sizes[name] = (
        try inkSize(from: row.minX + 1, width: regular ? 35 : 50, in: row), row.height
      )
    }

    app.buttons["Privacy & Data"].tap()
    let content = app.staticTexts["Remote Message Content"]
    XCTAssertTrue(content.waitForExistence(timeout: 10))
    sizes["Photo"] = (
      try inkSize(from: content.frame.minX - 37, width: 36, in: content.frame),
      content.frame.height
    )
    if regular {
      // The chevron in a pop-up's disc. On iPhone its font has a fixed size.
      let popUp = app.buttons["Remote Message Content"].frame
      sizes["Pop-up"] = (
        try inkSize(from: popUp.maxX - 15, width: 12, height: 12, in: popUp), content.frame.height
      )
    }

    // A Mac has the widest symbol. This looks inside its circle, which the symbol must not fill.
    app.terminate()
    app.launch()
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mara Novak'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    row.tap()
    let mac = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mara’s MacBook Pro'"))
      .firstMatch
    // A tap while Settings still opens can be lost.
    if !mac.waitForExistence(timeout: 5) { row.tap() }
    XCTAssertTrue(mac.waitForExistence(timeout: 10))
    mac.tap()
    XCTAssertTrue(app.staticTexts["Added"].waitForExistence(timeout: 10))
    // The page's title has the same text and comes first.
    let names = app.staticTexts.matching(identifier: "Mara’s MacBook Pro")
    let name = names.element(boundBy: names.count - 1).frame
      .union(app.staticTexts["Mac"].firstMatch.frame)
    sizes["Device"] = (try inkSize(from: name.minX - 70, width: 48, in: name), name.height)

    if !regular {
      // The iPad shows no symbol beside this status.
      app.terminate()
      app.launch()
      XCTAssertTrue(app.buttons["Email Accounts"].waitForExistence(timeout: 20))
      app.buttons["Email Accounts"].tap()
      let verify = app.buttons["Verify…"].firstMatch
      if !verify.waitForExistence(timeout: 5) { app.buttons["Email Accounts"].tap() }
      XCTAssertTrue(verify.waitForExistence(timeout: 10))
      scrollToTop(verify, in: app)
      verify.tap()
      let address = app.textFields["Address"]
      XCTAssertTrue(address.waitForExistence(timeout: 10))
      address.tap()
      address.typeText("m@novak.cz")
      app.buttons["Send Code"].tap()
      let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent.'"))
        .firstMatch
      XCTAssertTrue(sent.waitForExistence(timeout: 15))
      scrollToTop(sent, in: app)
      var line = sent.frame
      line.size.height = min(line.height, 60)
      sizes["Alias status"] = (
        try inkSize(from: line.minX - 26, width: 18, height: line.height, in: line),
        sent.frame.height
      )
    }

    app.terminate()
    app.launchArguments += ["-QuietFixture", "schedule"]
    app.launch()
    let conflict = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH 'The Quiet Schedule'")
    ).firstMatch
    XCTAssertTrue(conflict.waitForExistence(timeout: 20))
    scrollToTop(conflict, in: app)
    var line = conflict.frame
    line.size.height = regular ? 21 : 24
    sizes["Quiet conflict"] = (
      try inkSize(from: line.minX - (regular ? 32 : 34), width: line.height, in: line),
      conflict.frame.height
    )
    return sizes
  }

  /// Scrolls until `element` starts near the top of the screen, without momentum.
  @MainActor private func scrollToTop(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<14 {
      let distance = element.frame.minY - 190
      if distance < 20 { return }
      let before = element.frame.minY
      let start = app.windows.firstMatch.coordinate(
        withNormalizedOffset: CGVector(dx: 0.55, dy: 0.85))
      start.press(
        forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -min(distance, 400))),
        withVelocity: .slow, thenHoldForDuration: 0.4)
      if element.frame.minY == before { return }
    }
  }

  /// The size of what is drawn on the plain background around the middle of `row`.
  @MainActor private func inkSize(
    from x: CGFloat, width: CGFloat, height: CGFloat = 24, in row: CGRect
  ) throws -> CGSize {
    let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
    let scale = CGFloat(image.width) / XCUIApplication().frame.width
    let area = CGRect(x: x, y: row.midY - height / 2, width: width, height: height)
      .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
    let strip = try XCTUnwrap(image.cropping(to: area))
    let (columns, rows) = (strip.width, strip.height)
    var pixels = [UInt8](repeating: 0, count: columns * rows)
    let context = try XCTUnwrap(
      CGContext(
        data: &pixels, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.draw(strip, in: CGRect(x: 0, y: 0, width: columns, height: rows))
    func extent(_ lines: [[UInt8]]) -> CGFloat {
      let ink = lines.indices.filter { (lines[$0].max() ?? 0) - (lines[$0].min() ?? 0) >= 16 }
      return CGFloat((ink.last ?? -1) - (ink.first ?? 0) + 1) / scale
    }
    return CGSize(
      width: extent(
        (0..<columns).map { x in stride(from: x, to: pixels.count, by: columns).map { pixels[$0] } }
      ),
      height: extent((0..<rows).map { y in Array(pixels[y * columns..<(y + 1) * columns]) }))
  }
}
