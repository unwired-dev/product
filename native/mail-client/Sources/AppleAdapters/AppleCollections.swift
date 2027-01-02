import MailDomain
import PrivateInbox

extension AppleSession {
  public func collections(account: MailboxScope.Account) throws
    -> some CollectionOperations & RecentSearchOperations
  {
    try read { AppleCollections(account: account, access: try vault.drafts(account: account.id)) }
  }
}

private extension MailCollection {
  var file: DraftAccess.Collection {
    switch self {
    case .searches: .searches
    case .pins: .pins
    case .snoozes: .snoozes
    }
  }
}

private struct AppleCollections: CollectionOperations, RecentSearchOperations {
  let account: MailboxScope.Account
  let access: DraftAccess

  func open(_ file: MailCollection) async throws -> StoredPreferences {
    try await access.open(file.file)
  }

  func save(_ file: MailCollection, document: String, expected: Int) async throws -> Int {
    try await access.save(file.file, document: document, expected: expected)
  }

  func pull(_ file: MailCollection, known: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) {
    let result = try await access.pull(file.file, known: known)
    return (result.records.map { ($0.id, $0.version, $0.updatedAt, $0.draft) }, result.unreadable)
  }

  func push(_ file: MailCollection, id: String, version: Int, content: String, expected: Double?)
    async throws -> Double?
  {
    try await access.push(file.file, id: id, version: version, content: content, expected: expected)
  }

  func recentSearches() async throws -> StoredPreferences { try await access.recentSearches() }

  func saveRecentSearches(_ document: String, expected: Int) async throws -> Int {
    try await access.saveRecentSearches(document, expected: expected)
  }
}
