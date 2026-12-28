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

  /// Verify Alias asks for the code beside the address it went to, which must stay readable.
  @MainActor func testVerifyAliasShowsTheWholeAddress() {
    continueAfterFailure = false
    let standard = measureAlias(at: "UICTContentSizeCategoryL")
    XCTAssertLessThan(standard.address, 1.5 * standard.line, "The address has one line")
    let largest = measureAlias(at: "UICTContentSizeCategoryAccessibilityXXXL")
    XCTAssertGreaterThan(largest.address, 1.5 * largest.line, "The address is cut short")
  }

  /// The heights of a long address and of the empty code field, which has one line, in points.
  @MainActor private func measureAlias(at textSize: String) -> (address: CGFloat, line: CGFloat) {
    let app = launch("alias", at: textSize)
    defer { app.terminate() }
    app.buttons["Email Accounts"].tap()
    let open = app.buttons["Verify…"]
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    open.tap()
    let field = app.textFields["Address"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("mara.novak.newsletters@studio.example\n")
    let code = app.textFields["Code"]
    XCTAssertTrue(code.waitForExistence(timeout: 15))
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "alias-" + textSize
    capture.lifetime = .keepAlways
    add(capture)
    return (app.staticTexts["Address"].frame.height, code.frame.height)
  }

  /// The size of each icon and the height of the element that names it, in points.
  @MainActor private func measure(at textSize: String) throws
    -> [String: (icon: CGSize, row: CGFloat)]
  {
    let app = launch("settings", at: textSize)
    defer { app.terminate() }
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
    return sizes
  }

  @MainActor private func launch(_ fixture: String, at textSize: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-interfaceLanguage", "en", "-MobileFixture", fixture,
      "-UIPreferredContentSizeCategoryName", textSize,
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Email Accounts"].waitForExistence(timeout: 20))
    // Settings slides in. A tap or a measurement misses its target until the screen is still.
    var last = Data()
    for _ in 0..<20 {
      let screen = XCUIScreen.main.screenshot().pngRepresentation
      if screen == last { return app }
      last = screen
      Thread.sleep(forTimeInterval: 0.5)
    }
    XCTFail("Settings did not stop moving")
    return app
  }

  /// The size of what is drawn on the plain background around the middle of `row`.
  @MainActor private func inkSize(from x: CGFloat, width: CGFloat, in row: CGRect) throws
    -> CGSize
  {
    let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
    let scale = CGFloat(image.width) / XCUIApplication().frame.width
    let area = CGRect(x: x, y: row.midY - 12, width: width, height: 24)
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
