import Foundation

public protocol MailExportSource: Sendable {
  func exportSnapshot() async throws -> (address: String, snapshot: MailboxDocument)
  func exportBody(id: String) async throws -> String?
}

public typealias MailExportRevisions = [(source: any MailExportSource, revision: MailboxRevision)]

public enum MailExportFile: Sendable {
  case manifest, message(mailbox: Int, number: Int)
}

public protocol MailExportDestination: Sendable {
  func beginMailbox(_ number: Int) throws
  func write(_ bytes: Data, as file: MailExportFile) throws
}

/// The cached provider row shared with the maintained v1 mailbox document.
public struct InboxMessage: Codable, Equatable, Sendable {
  public let id: String
  // The maintained client can store a row without a Thread as an empty string.
  private let threadId: String
  public let sender, address, subject, preview, receivedAt: String
  public var unread: Bool
  public var labels: [String]
  public package(set) var recipients: [String]?
  public let attachment, draft: Bool?
  public let list: String?
  public package(set) var sentAt: String?
  public var left: Bool?

  package init(
    id: String, thread: ProviderThread.ID?, sender: String, address: String, subject: String,
    preview: String, receivedAt: String, labels: [String], recipients: [String]?,
    attachment: Bool?, list: String?, draft: Bool? = nil, sentAt: String? = nil
  ) {
    self.id = id
    threadId = thread?.rawValue ?? ""
    self.sender = sender
    self.address = address
    self.subject = subject
    self.preview = preview
    self.receivedAt = receivedAt
    self.labels = labels
    unread = labels.contains("UNREAD")
    self.recipients = recipients
    self.attachment = attachment
    self.list = list
    self.draft = draft
    self.sentAt = sentAt
  }

  public var thread: ProviderThread.ID? { .init(rawValue: threadId) }

  package func identifies(_ other: InboxMessage) -> Bool {
    id == other.id && threadId == other.threadId && receivedAt == other.receivedAt
  }
}
