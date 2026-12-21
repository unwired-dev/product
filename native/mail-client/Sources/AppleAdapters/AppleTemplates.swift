import MailDomain
import PrivateInbox

extension AppleSession: TemplateOperations {
  public func templateAccess(account: String, profile: String) throws -> any TemplateAccess {
    let current = try profiles(account: account)
    guard profile == "default" || current.contains(where: { $0.id == profile }) else {
      throw SyncFailure.changed
    }
    return try read { AppleTemplates(session: self, access: try vault.drafts(account: account)) }
  }
}

private struct AppleTemplates: TemplateAccess {
  let session: AppleSession
  let access: DraftAccess

  func read() async throws -> (revision: Int, document: String?) {
    try await session.run { try await access.open(.templates) }
  }

  func commit(_ document: String, expected: Int) async throws {
    try await session.run {
      do {
        _ = try await access.save(.templates, document: document, expected: expected)
      } catch PrivateInboxError.conflict { throw SessionVault.WriteFailure.changed }
    }
  }

  func pull(known: [String]) async throws -> TemplatePull {
    try await session.run {
      let result = try await access.pull(.templates, known: known)
      return (result.records.map { ($0.id, $0.version, $0.updatedAt, $0.draft) }, result.unreadable)
    }
  }

  func push(id: String, version: Int, content: String, expected: Double?) async throws -> Double? {
    try await session.run {
      try await access.push(
        .templates, id: id, version: version, content: content, expected: expected)
    }
  }
}
