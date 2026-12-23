import SwiftUI

// The spacing, radius and typography of packages/mail-core/src/theme.ts, beside its colors in
// MailColors. theme.ts holds the values; ThemeTests compares them.

/// The gaps between and around content. Not for sizes, or a number that only happens to match.
public nonisolated enum MailSpacing {
  public static let xs: CGFloat = 4
  public static let s: CGFloat = 8
  public static let m: CGFloat = 12
  public static let l: CGFloat = 16
  public static let xl: CGFloat = 20
  public static let xxl: CGFloat = 24
}

/// Corner radii by role. Two roles can share a value.
public nonisolated enum MailRadius {
  public static let control: CGFloat = 6
  public static let row: CGFloat = 7
  public static let card: CGFloat = 10
  public static let menu: CGFloat = 12
  public static let window: CGFloat = 16
  /// iPhone's Mailboxes groups, and the Profile Switcher above them.
  public static let mailboxGroup: CGFloat = 22
  public static let profileSwitcher: CGFloat = 14
}

public nonisolated enum MailScale {
  /// The iPad Inbox and composer frames draw the Mac recipe this much larger.
  public static let ipadList: CGFloat = 1.15
}

/// The type of a mailbox list. Elsewhere use Apple's text styles directly: they are the macOS and
/// iOS ramps.
///
/// The iPad frames round the Mac sizes times 1.15 to whole points. Each size is also an iOS text
/// style, so the iPad list still follows Dynamic Type.
public nonisolated enum MailType {
  case standard
  case ipadList

  public var title3Emphasized: Font { self == .ipadList ? .headline : .title3.weight(.semibold) }
  public var body: Font { self == .ipadList ? .subheadline : .body }
  public var subheadline: Font { self == .ipadList ? .footnote : .subheadline }
}
