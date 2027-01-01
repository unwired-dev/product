import Foundation

public struct IMAPMessageID: Sendable, Equatable {
  public let scope: MailboxScope
  public let folder: String
  public let uidValidity, uid: UInt32

  public init(scope: MailboxScope, folder: String, uidValidity: UInt32, uid: UInt32) {
    self.scope = scope
    self.folder = folder
    self.uidValidity = uidValidity
    self.uid = uid
  }

  /// The place that an IMAP message's own ID names.
  package init?(_ message: String, scope: MailboxScope) {
    let parts = message.split(separator: ".", maxSplits: 2)
    guard parts.count == 3, let validity = UInt32(parts[0]), let uid = UInt32(parts[1]) else {
      return nil
    }
    self.init(scope: scope, folder: String(parts[2]), uidValidity: validity, uid: uid)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.scope == rhs.scope && lhs.folder.utf8.elementsEqual(rhs.folder.utf8)
      && lhs.uidValidity == rhs.uidValidity && lhs.uid == rhs.uid
  }
}

/// Transient input only. Never serialize this into a body, editor state or diagnostic.
public struct MIMEInput: Sendable, CustomStringConvertible, CustomReflectable {
  public let message: IMAPMessageID
  package let bytes: Data
  public var description: String { "MIMEInput(redacted)" }
  public var customMirror: Mirror { Mirror(self, children: [:]) }

  package init(message: IMAPMessageID, bytes: Data) throws {
    guard message.uidValidity > 0, message.uid > 0, !message.folder.isEmpty,
      bytes.count <= 40 * 1024 * 1024
    else { throw MailboxFailure.unavailable }
    self.message = message
    self.bytes = bytes
  }
}

public protocol AttachmentExport: AttachmentStore {
  func exportURL(_ file: String) async throws -> URL
}

// A Gmail or Microsoft connection serves a message's original RFC 5322 bytes.
public protocol GmailSource: AttachmentStore {
  func source(id: String) async throws -> Data
}

// A saved mailbox knows when its device loses the account, from any work on that account.
public protocol RevocationSource {
  @MainActor func revocations() -> AsyncStream<Void>
}

public protocol MessageSource: AttachmentStore {
  var scope: MailboxScope { get }
  func validate() async throws(MailboxFailure)
  func read(_ message: IMAPMessageID) async throws(MailboxFailure) -> MIMEInput
}

public protocol RemoteImages: Sendable {
  func image(_ url: URL) async throws(MailboxFailure) -> Data?
}

public struct ReceivedAttachment: Codable, Equatable, Sendable {
  package let locator: String
  package let providerID: String?
  public let name, mimeType: String
  public let size: Int
  public var downloadable: Bool { (0...25 * 1024 * 1024).contains(size) }

  package init(
    locator: String, providerID: String? = nil, name: String, mimeType: String, size: Int
  ) {
    self.locator = locator
    self.providerID = providerID
    self.name = name
    self.mimeType = mimeType
    self.size = size
  }
}
