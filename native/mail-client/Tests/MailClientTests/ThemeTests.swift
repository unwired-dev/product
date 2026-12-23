import Foundation
@testable import MailPresentation
import SwiftUI
import Testing

private let theme = URL(filePath: #filePath).deletingLastPathComponent()
  .appending(path: "../../../../packages/mail-core/src/theme.ts").standardizedFileURL

private func section(_ name: String) throws -> Substring {
  let source = try String(contentsOf: theme, encoding: .utf8)
  let start = try #require(source.firstRange(of: "export const \(name) = {")).upperBound
  return source[start..<(try #require(source[start...].firstRange(of: "};")).lowerBound)]
}

/// The `name: number` tokens of an object in theme.ts.
private func numbers(_ name: String) throws -> [String: CGFloat] {
  try Dictionary(
    uniqueKeysWithValues: section(name).matches(of: /(\w+): ([\d.]+)(?=[,\s])/).map {
      (String($0.output.1), CGFloat(try #require(Double($0.output.2))))
    })
}

/// The font size and weight of each style in a theme.ts type ramp.
private func ramp(_ name: String) throws -> [String: (size: CGFloat, weight: String)] {
  let source = try section("typography")
  let start = try #require(source.firstRange(of: "\n  \(name): {")).upperBound
  let end = try #require(source[start...].firstRange(of: "\n  }")).lowerBound
  return try Dictionary(
    uniqueKeysWithValues: source[start..<end]
      .matches(of: /(\w+): style\((\d+), \d+, '(\d+)'\)/).map {
        (
          String($0.output.1),
          (CGFloat(try #require(Double($0.output.2))), String($0.output.3))
        )
      })
}

/// The sRGB channels of each palette token in theme.ts that names a color, by scheme.
private func palette(_ scheme: ColorScheme) throws -> [String: [Float]] {
  let blocks = try section("palette").split(separator: "\n  dark: {")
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
    "statusWarning": colors.warning, "statusSuccess": colors.success, "surfacePanel": colors.panel,
    "focusRing": colors.focusRing,
    "fillQuiet": colors.quiet, "fillControl": colors.control, "fillTrack": colors.track,
    "fillDisabled": colors.disabledFill, "textDisabled": colors.disabledText,
    "separator": colors.separator, "brandMonogram": colors.monogram,
    "onDeviceInk": colors.onDevice, "onDeviceSurface": colors.onDeviceSurface,
    "glassTint": colors.glassTint, "scrimTouch": colors.scrim, "cardShadow": colors.cardShadow,
    "dockShadow": colors.dockShadow, "largeGlassShadow": colors.largeGlassShadow,
    "smallGlassShadow": colors.smallGlassShadow, "macPaletteShadow": colors.macPaletteShadow,
    "ipadPaletteShadow": colors.ipadPaletteShadow,
    "iphonePaletteShadow": colors.iphonePaletteShadow, "sheetGlassShade": colors.sheetGlassShade,
    "brandDeep": MailColors.brandDeep, "brandOnDeep": MailColors.brandOnDeep,
    "brandSeal": MailColors.brandSeal, "brandWell": MailColors.brandWell,
    "brandWellBorder": MailColors.brandWellBorder, "brandAction": MailColors.brandAction,
    "brandDisabledFill": MailColors.brandDisabledFill,
    "brandDisabledInk": MailColors.brandDisabledInk,
  ]
  for (name, color) in tokens {
    let channels = try #require(expected[name], "theme.ts has no \(name)")
    let resolved = color.resolve(in: EnvironmentValues())
    let actual = [resolved.red, resolved.green, resolved.blue, resolved.opacity]
    #expect(zip(actual, channels).allSatisfy { abs($0 - $1) < 0.003 }, "\(name)")
  }
}

@Test func spacingAndRadiusMatchTheSharedTheme() throws {
  let spacing = try numbers("spacing")
  let steps: KeyValuePairs = [
    "xs": MailSpacing.xs, "s": MailSpacing.s, "m": MailSpacing.m, "l": MailSpacing.l,
    "xl": MailSpacing.xl, "xxl": MailSpacing.xxl,
  ]
  for (name, value) in steps { #expect(spacing[name] == value, "spacing.\(name)") }
  let radius = try numbers("radius")
  let corners: KeyValuePairs = [
    "control": MailRadius.control, "row": MailRadius.row, "card": MailRadius.card,
    "menu": MailRadius.menu, "window": MailRadius.window,
    "mailboxGroup": MailRadius.mailboxGroup, "profileSwitcher": MailRadius.profileSwitcher,
  ]
  for (name, value) in corners { #expect(radius[name] == value, "radius.\(name)") }
  let source = try String(contentsOf: theme, encoding: .utf8)
  let scale = source.firstMatch(of: /export const ipadListScale = ([\d.]+);/)?.output.1
  #expect(scale.flatMap { Double($0) } == Double(MailScale.ipadList))
}

#if os(macOS)
  /// The Mac's text styles draw the sizes and weights of theme.ts's macOS ramp.
  @Test func macTypeMatchesTheSharedTheme() throws {
    let shared = try ramp("macos")
    let context = EnvironmentValues().fontResolutionContext
    let styles: KeyValuePairs<String, Font> = [
      "title3Emphasized": MailType.standard.title3Emphasized, "body": MailType.standard.body,
      "subheadline": MailType.standard.subheadline, "caption1Emphasized": .caption.weight(.medium),
    ]
    let weights: [String: Font.Weight] = ["400": .regular, "500": .medium, "600": .semibold]
    for (name, font) in styles {
      let (expected, actual) = (try #require(shared[name]), font.resolve(in: context))
      #expect(expected.size == actual.pointSize, "macos.\(name)")
      // Resolving rounds a weight, so the expected one is resolved too.
      let weight = Font.body.weight(try #require(weights[expected.weight])).resolve(in: context)
        .weight
      #expect(weight == actual.weight, "macos.\(name)")
    }
  }
#endif

/// Each iPad list size is the size of the iOS text style that stands for it.
@Test func ipadListTypeMatchesTheSharedTheme() throws {
  let (list, ios) = (try ramp("ipadList"), try ramp("ios"))
  let styles: [(name: String, token: Font, style: String, font: Font)] = [
    ("title3Emphasized", MailType.ipadList.title3Emphasized, "headline", .headline),
    ("body", MailType.ipadList.body, "subheadline", .subheadline),
    ("subheadline", MailType.ipadList.subheadline, "footnote", .footnote),
  ]
  for (name, token, style, font) in styles {
    #expect(token == font, "ipadList.\(name)")
    let (expected, actual) = (try #require(list[name]), try #require(ios[style]))
    #expect(expected == actual, "ipadList.\(name)")
  }
}
