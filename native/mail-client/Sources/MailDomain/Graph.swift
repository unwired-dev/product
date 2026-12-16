import Foundation

public enum GraphRequest: Sendable {
  case read(String)
  case readState(message: String, read: Bool)
  case move(message: String, folder: String)
  case categories(message: String, names: [String])
  case createCategory(name: String, color: String)
  case recolorCategory(id: String, color: String)
  case deleteCategory(id: String)
}

public protocol AttachmentStore: Sendable {
  func save(name: String, bytes: Data, protecting: Set<String>) async throws(MailboxFailure) -> String
  func discard(_ file: String) async throws(MailboxFailure)
}

public protocol GraphTransport: MailboxStore, AttachmentStore {
  var isMicrosoft: Bool { get }
  func graph(_ request: GraphRequest) async throws(MailboxFailure) -> GmailReply
}

public protocol GraphBodyStore: CachedBodyStore {
  func cache(_ document: String, id: String, revision: MailboxRevision) async throws(MailboxFailure)
}
