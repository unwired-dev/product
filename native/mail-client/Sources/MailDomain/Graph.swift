import Foundation

public enum GraphRequest: Sendable {
  case read(String)
  case readState(message: String, read: Bool)
  case move(message: String, folder: String)
  case categories(message: String, names: [String])
  case createCategory(name: String, color: String)
  case recolorCategory(id: String, color: String)
  case deleteCategory(id: String)
  // A message moved from another connection, imported byte for byte through Graph's beta
  // importMime into a folder ID or well-known name. The bytes are never stored or logged.
  case importMIME(folder: String, message: Data)
}

public protocol AttachmentStore: Sendable {
  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    async throws(MailboxFailure) -> String
  func discard(_ file: String) async throws(MailboxFailure)
}

public protocol GraphTransport: MailboxStore, AttachmentStore {
  var isMicrosoft: Bool { get }
  func graph(_ request: GraphRequest) async throws(MailboxFailure) -> GmailReply
  // The connection's grant covers importing mail, so its folders can take a moved message.
  func importsMIME() async -> Bool
}

extension GraphTransport {
  public func importsMIME() async -> Bool { false }
}
