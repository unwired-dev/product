/// The account's encrypted template document and its individual sealed records.
@MainActor public protocol TemplateOperations {
  func templateAccess(account: String, profile: String) throws -> any TemplateAccess
}

public typealias TemplatePull = (records: [CollectionRecord], unreadable: [String])

/// Invalidated if the owning registration or Profile changes during a pass.
@MainActor public protocol TemplateAccess {
  func read() async throws -> (revision: Int, document: String?)
  func commit(_ document: String, expected: Int) async throws
  func pull(known: [String]) async throws -> TemplatePull
  func push(id: String, version: Int, content: String, expected: Double?) async throws -> Double?
}
