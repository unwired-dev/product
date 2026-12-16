import Foundation
import MailDomain

/// The synthetic Inbox has no registration, provider submission or access to personal files.
@MainActor public final class ScenarioDrafts: DraftOperations {
  public init() {}
  public let accountID = "pilot-archive-v1"
  private var document: String?
  private var revision = 0
  private var journals = [String: DraftJournal]()

  public func profile(_ connection: String) throws -> String { "personal" }
  public func read() async throws -> (revision: Int, document: String?) { (revision, document) }
  public func commit(_ document: String, expected: Int, keep: [String], consuming: String?,
    closingEmpty: EmptyDraftClose?) async throws -> Int {
    guard revision == expected else { throw DraftFailure.stale }
    if let close = closingEmpty, let current = journals[close.id], !close.tokens.contains(current.token) {
      return expected
    }
    if let consuming { journals = journals.filter { $0.value.token != consuming } }
    self.document = document
    revision += 1
    return revision
  }

  public func recoveries() async throws -> [DraftJournal] { Array(journals.values) }
  public func journal(id: String, document: String, assets: [String]) async throws -> String {
    let token = UUID().uuidString
    journals[id] = (id, document, token)
    return token
  }
  public func forget(id: String, token: String) async throws {
    if journals[id]?.token == token { journals[id] = nil }
  }

  public func pull(known: [String]) async throws -> (records: [DraftRecordValue], unreadable: [String]) {
    throw DraftFailure.unavailable
  }
  public func push(id: String, version: Int, draft: String?, expected: Double?) async throws -> Double? {
    throw DraftFailure.unavailable
  }
  public func pickedBytes(_ url: URL) async throws -> Data { throw DraftFailure.unavailable }
  public func store(id: String, bytes: Data) async throws -> String { throw DraftFailure.unavailable }
  public func bytes(id: String, digest: String) async throws -> Data { throw DraftFailure.missingAsset }
  public func download(id: String, digest: String, size: Int) async throws -> Data { throw DraftFailure.missingAsset }
  public func upload(id: String, digest: String, size: Int) async throws { throw DraftFailure.missingAsset }
}
