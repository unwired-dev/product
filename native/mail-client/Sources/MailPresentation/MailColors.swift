import SwiftUI

/// The colors of `packages/mail-core/src/theme.ts` for one appearance, in sRGB.
public nonisolated struct MailColors {
  public init(scheme: ColorScheme) { self.scheme = scheme }
  let scheme: ColorScheme
  private func token(_ light: Int, _ dark: Int) -> Color {
    let rgb = scheme == .light ? light : dark
    return Color(
      red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }

  public var content: Color { token(0xFFFFFF, 0x1E1E1E) }
  public var primary: Color { (scheme == .light ? Color.black : .white).opacity(0.85) }
  public var secondary: Color { token(0x4F4F54, 0xB0B0B5) }
  public var accent: Color { token(0x3A3D44, 0x6A6E78) }
  public var ink: Color { token(0x3A3D44, 0xC8CBD2) }
  /// A heading in a Mac menu. The menu dims the system's label colors.
  var menuHeading: Color { token(0x9B9B9C, 0x7C7C7C) }
  public var destructive: Color { token(0xD70015, 0xFF6961) }
  /// Behind a swipe action that removes something.
  var destructiveFill: Color { token(0xD70015, 0xCF3830) }
  public var selection: Color { ink.opacity(scheme == .light ? 0.12 : 0.16) }
  public var panel: Color { token(0xF8F8F8, 0x1A1A1A) }
  /// The Mac sidebars' panel. Dark backs the glass, so secondary text keeps its contrast.
  var macSidebar: Color { token(0xF8F8F8, 0x2A2A2C).opacity(scheme == .light ? 1 : 0.92) }
  /// Over the system's glass behind a scrolled title, which is lighter than the frames' bar.
  var barTint: Color { .black.opacity(scheme == .light ? 0.03 : 0.35) }
  /// The trailing value and the chevron of a row that opens a page on iPhone and the Mac.
  public var rowValue: Color { scheme == .light ? secondary : .white.opacity(0.55) }
  public var rowChevron: Color { (scheme == .light ? Color.black : .white).opacity(0.25) }
  /// Around a sidebar's inset panel, and along the inside of its top and bottom edges.
  var sidebarRim: Color { .black.opacity(scheme == .light ? 0.155 : 0.56) }
  var sidebarHighlight: Color { .white.opacity(scheme == .light ? 1 : 0.015) }
  public var focusRing: Color { accent.opacity(scheme == .light ? 0.32 : 0.28) }
  public var quiet: Color { scheme == .light ? .black.opacity(0.05) : .white.opacity(0.06) }
  /// The Mac reader's banner about remote images, with its action's fill and label.
  var banner: Color { token(0xF2F2F5, 0x2B2B2E) }
  var bannerAction: Color { scheme == .light ? .black.opacity(0.07) : .white.opacity(0.14) }
  var bannerLabel: Color { scheme == .light ? .black : .white }
  /// A control on a selected row, darker so its white label keeps its contrast.
  var selectedQuiet: Color { .black.opacity(0.2) }
  var unread: Color { token(0x3A3D44, 0x7A7E88) }
  /// For a line on a sidebar, panel or filled card, where `rule` is too faint.
  public var separator: Color { (scheme == .light ? Color.black : .white).opacity(0.1) }
  public var rule: Color { token(0xE5E5E5, 0x353535) }
  public var monogram: Color { token(0x15171B, 0x6A6E78) }
  public var warning: Color { token(0x9A5B00, 0xFFB340) }
  var success: Color { token(0x147A36, 0x40CC66) }
  public func profile(_ name: String) -> Color {
    switch name {
    case "blue": token(0x0A58CA, 0x3B6FD6)
    case "brown": token(0x7A5C3E, 0x8C6A4A)
    case "green": token(0x237A3A, 0x2A8443)
    case "indigo": token(0x3634A3, 0x5E5CE6)
    case "pink": token(0xC2185B, 0xD6336C)
    case "purple": token(0x8944AB, 0x9558BB)
    case "teal": token(0x0E7490, 0x117C97)
    default: monogram
    }
  }
  public var control: Color { scheme == .light ? .black.opacity(0.08) : .white.opacity(0.07) }
  var track: Color { scheme == .light ? .black.opacity(0.09) : .white.opacity(0.16) }
  var filterSheet: Color { token(0xF8F8F8, 0x1A1A1A) }
  var filterRow: Color { token(0xEBEBEB, 0x272727) }
  var commandField: Color { token(0xF2F2F2, 0x2B2B2B) }
  public var disabledText: Color { token(0x60626A, 0xA2A5AE) }
  public var disabledFill: Color {
    scheme == .light ? token(0x3A3D44, 0).opacity(0.1) : .white.opacity(0.08)
  }
  public var onDevice: Color { token(0xA3321F, 0xFF9E88) }
  var onDeviceSurface: Color { token(0xFBEEEA, 0x3A2420) }
  /// Tints iPhone and iPad Liquid Glass, so that it reads as the panel surface over content.
  public var glassTint: Color { token(0xC6C6C6, 0x3B3B3B) }
  // Brand surfaces look the same in Light and Dark.
  public static let brandDeep = Color(red: 21.0 / 255, green: 23.0 / 255, blue: 27.0 / 255)
  public static let brandOnDeep = Color.white
  public static let brandSeal = Color(red: 194.0 / 255, green: 65.0 / 255, blue: 42.0 / 255)
  public static let brandWell = Color.white.opacity(0.08)
  public static let brandWellBorder = Color.white.opacity(0.16)
  public static let brandAction = Color.white.opacity(0.12)
  public static let brandDisabledFill = Color.white.opacity(0.1)
  public static let brandDisabledInk = Color(
    red: 154.0 / 255, green: 158.0 / 255, blue: 167.0 / 255)
  var avatar: Color { token(0xF1F1F4, 0x2C2C2E) }
  var avatarEdge: Color { token(0xD8D8DB, 0x424243) }
  /// Text and symbols on an `accent` fill, such as a selected row.
  public var accentOnFill: Color { .white }
  func recipientToken(chosen: Bool, invalid: Bool) -> (text: Color, fill: Color) {
    if chosen { return (accentOnFill, accent) }
    guard invalid else { return (primary, quiet) }
    #if os(macOS)
      return (destructive, destructive.opacity(0.14))
    #else
      return (content, destructive)
    #endif
  }
  /// Dims the content behind a touch card, such as the iPad New Message card.
  var scrim: Color { .black.opacity(scheme == .light ? 0.22 : 0.4) }
  var cardShadow: Color { .black.opacity(0.22) }
  /// Above the composer dock's top edge.
  #if os(macOS)
    var dockShadow: Color { .black.opacity(0.08) }
  #else
    var dockShadow: Color { .black.opacity(0.06) }
  #endif
  /// Below glass controls of 48pt or less, such as the Mac Command Input.
  var smallGlassShadow: Color { .black.opacity(scheme == .light ? 0.08 : 0.3) }
  /// Below a sidebar's inset panel.
  var largeGlassShadow: Color { .black.opacity(scheme == .light ? 0.08 : 0.3) }
  /// Below the Mac and iPad Command Palette.
  var macMenuGlassShadow: Color { .black.opacity(scheme == .light ? 0.16 : 0.4) }
  var iphonePaletteShadow: Color { .black.opacity(0.18) }
  /// Below the iPad's link destination.
  var helpTagShadow: Color { .black.opacity(0.18) }
  /// Over an iPad setup sheet's glass, which is lighter than the frame's in Light.
  public var sheetGlassShade: Color { .black.opacity(scheme == .light ? 0.055 : 0) }
  /// The highlight along the top and bottom edges of the Mac password form, at its strongest.
  public var sheetGlassEdge: Color { .white.opacity(scheme == .light ? 0.7 : 0.045) }
}
