import MailDomain

/// The synthetic account's Pins and Snoozes, in memory. Nothing arrives from another device.
@MainActor public final class ScenarioCollections: CollectionOperations {
  public let account: MailboxScope.Account
  private var files = [MailCollection: StoredPreferences]()

  public init(account: MailboxScope.Account) { self.account = account }

  public func open(_ file: MailCollection) -> StoredPreferences { files[file] ?? (0, nil) }

  public func save(_ file: MailCollection, document: String, expected: Int) throws -> Int {
    guard open(file).revision == expected else { throw SyncFailure.changed }
    files[file] = (expected + 1, document)
    return expected + 1
  }

  public func pull(_ file: MailCollection, known: [String]) throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) { throw MailboxFailure.unavailable }

  public func push(
    _ file: MailCollection, id: String, version: Int, content: String, expected: Double?
  ) throws -> Double? { throw MailboxFailure.unavailable }
}
