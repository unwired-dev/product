import MailDomain

/// Fixtures write identifiers as literals. Production code reads each one from its owner.
extension Identifier: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) {
    guard let id = Self(rawValue: value) else {
      preconditionFailure("A fixture identifier is never empty")
    }
    self = id
  }
}
