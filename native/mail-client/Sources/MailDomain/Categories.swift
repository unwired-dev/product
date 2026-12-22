/// A product-provided Category. The raw values are the identifiers ADR 0024 keeps stable, so
/// Orders and Newsletters & Promotions carry their earlier names.
public enum SystemCategory: String, CaseIterable, Codable, Sendable {
  case people = "system:people"
  case invites = "system:invites"
  case orders = "system:invoices"
  case promotions = "system:promotions"
  case flights = "system:flights"
}

/// The connection's encrypted Category document, saved apart from its mailbox document. Its
/// revision is its own.
public protocol CategoryStore: MailboxStore {
  func categories() async throws(MailboxFailure) -> (revision: Int, document: String?)
  func commitCategories(_ document: String, expectedRevision: Int) async throws(MailboxFailure)
    -> Int
}
