import Foundation

public enum MailCollection: Sendable { case searches, pins }
public typealias CollectionRecord = (id: String, version: Int, updatedAt: Double, content: String?)

/// A single account's encrypted Saved Searches and Pins, using their existing v1 records.
@MainActor public protocol CollectionOperations: Sendable {
  var account: MailboxScope.Account { get }
  func open(_ file: MailCollection) async throws -> StoredPreferences
  func save(_ file: MailCollection, document: String, expected: Int) async throws -> Int
  func pull(_ file: MailCollection, known: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  )
  func push(_ file: MailCollection, id: String, version: Int, content: String, expected: Double?)
    async throws -> Double?
}

/// The account's recent searches in one encrypted document, which stays on this device.
@MainActor public protocol RecentSearchOperations: Sendable {
  func recentSearches() async throws -> StoredPreferences
  func saveRecentSearches(_ document: String, expected: Int) async throws -> Int
}

/// The last place of each window in one encrypted document, which stays on this device.
@MainActor public protocol PlaceOperations {
  func place(window: String) async throws -> Data?
  func save(_ place: Data, window: String) async throws
}
