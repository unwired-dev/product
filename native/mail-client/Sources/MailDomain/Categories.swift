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

/// A connection whose Message Categories also travel through Private Sync, as one sealed record
/// per message under an identifier that names neither the connection nor the message.
public protocol CategorySync: CategoryStore {
  /// The stored records of at most 100 messages, each named by its message. A record that does not
  /// open is `unreadable`, never absent.
  func pullCategories(_ messages: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  )
  /// False when the stored record is no longer the one this replaces.
  func pushCategories(_ content: String, message: String, over stored: CollectionRecord?)
    async throws -> Bool
}
