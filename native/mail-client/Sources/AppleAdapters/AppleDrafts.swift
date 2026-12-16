import Foundation
import MailDomain
import PrivateInbox

extension AppleSession {
  public func drafts(account: MailboxScope.Account) throws -> some DraftOperations {
    try read { AppleDrafts(access: try vault.drafts(account: account.id)) }
  }
}

private struct AppleDrafts: DraftOperations {
  let access: DraftAccess

  private func run<T>(_ operation: () async throws -> T) async throws -> T {
    do { return try await operation() }
    catch PrivateInboxError.attachmentMissing { throw DraftFailure.missingAsset }
    catch PrivateInboxError.conflict { throw DraftFailure.stale }
    catch PrivateInboxError.invalidStore { throw DraftFailure.invalid }
    catch { throw SessionFailure(rawValue: SessionVault.failureCode(error)) ?? .unavailable }
  }

  func profile(_ connection: String) throws -> String {
    do { return try access.profile(connection) } catch { throw DraftFailure.stale }
  }

  func read() async throws -> (revision: Int, document: String?) { try await run(access.read) }
  func commit(_ document: String, expected: Int, keep: [String], consuming: String?,
    closingEmpty: EmptyDraftClose?) async throws -> Int {
    try await run {
      try await access.commit(document, expected: expected, keep: keep, consuming: consuming, closingEmpty: closingEmpty)
    }
  }
  func recoveries() async throws -> [DraftJournal] { try await run(access.recoveries) }
  func journal(id: String, document: String, assets: [String]) async throws -> String {
    try await run { try await access.journal(id: id, document: document, assets: assets) }
  }
  func forget(id: String, token: String) async throws {
    try await run { try await access.forget(id: id, token: token) }
  }
  func pickedBytes(_ url: URL) async throws -> Data {
    try await run { try await access.pickedBytes(url) }
  }
  func store(id: String, bytes: Data) async throws -> String {
    try await run { try await access.store(id: id, bytes: bytes) }
  }
  func bytes(id: String, digest: String) async throws -> Data {
    try await run { try await access.bytes(id: id, digest: digest) }
  }
  func download(id: String, digest: String, size: Int) async throws -> Data {
    try await run { try await access.download(id: id, digest: digest, size: size) }
  }
  func upload(id: String, digest: String, size: Int) async throws {
    try await run { try await access.upload(id: id, digest: digest, size: size) }
  }
  func pull(known: [String]) async throws -> (records: [DraftRecordValue], unreadable: [String]) {
    try await run { try await access.pull(known: known) }
  }
  func push(id: String, version: Int, draft: String?, expected: Double?) async throws -> Double? {
    try await run { try await access.push(id: id, version: version, draft: draft, expected: expected) }
  }
}
