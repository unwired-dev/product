import Foundation
@testable import MailPresentation
import SwiftUI
import Testing

private let theme = URL(filePath: #filePath).deletingLastPathComponent()
  .appending(path: "../../../../packages/mail-core/src/theme.ts").standardizedFileURL

/// The sRGB channels of each palette token in theme.ts that names a color, by scheme.
private func palette(_ scheme: ColorScheme) throws -> [String: [Float]] {
  let source = try String(contentsOf: theme, encoding: .utf8)
  let start = try #require(source.firstRange(of: "export const palette = {")).upperBound
  let section = try #require(source[start...].firstRange(of: "\n};")).lowerBound
  let blocks = source[start..<section].split(separator: "\n  dark: {")
  let block = blocks[scheme == .light ? 0 : 1]
  var tokens: [String: [Float]] = [:]
  for match in block.matches(of: /(\w+):\s*'([^']*)'/) {
    let value = String(match.output.2)
    if let hex = value.wholeMatch(of: /#([0-9A-F]{6})/), let rgb = Int(hex.output.1, radix: 16) {
      tokens[String(match.output.1)] =
        [rgb >> 16, (rgb >> 8) & 255, rgb & 255].map {
          Float($0) / 255
        } + [1]
    } else if let rgba = value.firstMatch(of: /rgba\(([\d.]+), ([\d.]+), ([\d.]+), ([\d.]+)\)/) {
      let channels = [rgba.output.1, rgba.output.2, rgba.output.3].compactMap { Float($0) }
      tokens[String(match.output.1)] = channels.map { $0 / 255 } + [Float(rgba.output.4) ?? -1]
    }
  }
  return tokens
}

@Test(arguments: [ColorScheme.light, .dark]) @MainActor
func mailColorsMatchTheSharedTheme(scheme: ColorScheme) throws {
  let expected = try palette(scheme)
  let colors = MailColors(scheme: scheme)
  let tokens: KeyValuePairs<String, Color> = [
    "surfaceContent": colors.content, "textPrimary": colors.primary,
    "textSecondary": colors.secondary, "accentFill": colors.accent, "accentInk": colors.ink,
    "accentOnFill": colors.accentOnFill, "accentUnread": colors.unread,
    "accentSelectionSubtle": colors.selection, "statusDestructive": colors.destructive,
    "statusWarning": colors.warning, "surfacePanel": colors.panel, "focusRing": colors.focusRing,
    "fillQuiet": colors.quiet, "fillControl": colors.control, "fillTrack": colors.track,
    "fillDisabled": colors.disabledFill, "textDisabled": colors.disabledText,
    "separator": colors.separator, "brandMonogram": colors.monogram,
    "onDeviceInk": colors.onDevice, "onDeviceSurface": colors.onDeviceSurface,
    "glassTint": colors.glassTint, "scrimTouch": colors.scrim, "cardShadow": colors.cardShadow,
    "dockShadow": colors.dockShadow,
  ]
  for (name, color) in tokens {
    let channels = try #require(expected[name], "theme.ts has no \(name)")
    let resolved = color.resolve(in: EnvironmentValues())
    let actual = [resolved.red, resolved.green, resolved.blue, resolved.opacity]
    #expect(zip(actual, channels).allSatisfy { abs($0 - $1) < 0.003 }, "\(name)")
  }
}
