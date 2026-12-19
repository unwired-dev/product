import Foundation

/// Names one `Owner`. It is never empty, and it is encoded as the bare string.
///
/// Each owner has its own type, so a Draft identifier cannot select a mailbox connection.
public struct Identifier<Owner>: RawRepresentable, Hashable, Comparable, Codable, Sendable,
  CustomStringConvertible
{
  public let rawValue: String
  public var description: String { rawValue }

  public init?(rawValue: String) {
    guard !rawValue.isEmpty else { return nil }
    self.rawValue = rawValue
  }

  /// A new identifier, after the ID it was derived from when there is one.
  package static func unique(after root: String = "") -> Self {
    Self(nonempty: root + UUID().uuidString.lowercased())
  }

  private init(nonempty value: String) { rawValue = value }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A provider's conversation: a Gmail thread, a Microsoft conversation or an IMAP root message.
public enum ProviderThread { public typealias ID = Identifier<Self> }

/// One open IMAP connection inside the vault.
public enum IMAPSession { public typealias ID = Identifier<Self> }
