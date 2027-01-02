import Foundation

public typealias DraftRecordValue = (
  id: Draft.ID, version: Int, updatedAt: Double, draft: String?
)
public typealias DraftJournal = (id: Draft.ID, document: String, token: String)

/// The device locked after it stored the recovery record with this token.
public struct LockedRecord: Error {
  public let token: String
  public init(token: String) { self.token = token }
}

// Only this editor's checkpoints may be removed along with an empty Draft.
public typealias EmptyDraftClose = (id: Draft.ID, tokens: Set<String>)

// One account and Trusted Device. Only the repository opens the combined document.
@MainActor public protocol DraftOperations {
  var accountID: String { get }
  /// What is left of a removed mailbox belongs to the Default Profile.
  func profile(_ connection: MailboxScope.Connection.ID) throws -> String
  func isConnected(_ connection: MailboxScope.Connection.ID) throws -> Bool
  func read() async throws -> (revision: Int, document: String?)
  func commit(
    _ document: String, expected: Int, keep: [String], consuming: Set<String>,
    closingEmpty: EmptyDraftClose?
  ) async throws -> Int
  func recoveries() async throws -> [DraftJournal]
  /// Throws `LockedRecord` when the device locked after it stored the record.
  func journal(id: Draft.ID, document: String, assets: [String]) async throws -> String
  func forget(id: Draft.ID, token: String) async throws
  func pickedBytes(_ url: URL) async throws -> Data
  func store(id: String, bytes: Data) async throws -> String
  func bytes(id: String, digest: String) async throws -> Data
  func download(id: String, digest: String, size: Int) async throws -> Data
  func upload(id: String, digest: String, size: Int) async throws
  func pull(known: [Draft.ID]) async throws -> (
    records: [DraftRecordValue], unreadable: [Draft.ID]
  )
  func push(id: Draft.ID, version: Int, draft: String?, expected: Double?) async throws -> Double?
}
