import Foundation

public protocol MailExportSource: Sendable {
  func exportSnapshot() async throws -> (address: String, snapshot: MailboxDocument)
  func exportBody(id: String) async throws -> String?
}

public enum MailExportFormat: String, CaseIterable, Sendable { case mbox, eml }

public enum MailExportFile: Sendable {
  case manifest, message(mailbox: Int, number: Int)
}

public protocol MailExportDestination: Sendable {
  var format: MailExportFormat { get }
  /// Returns the name the manifest gives the mailbox's file or folder.
  func beginMailbox(_ number: Int) throws -> String
  /// A write that fails leaves nothing of itself behind, so it can be repeated.
  func write(_ bytes: Data, as file: MailExportFile) throws
}

/// What an export wrote. A cancelled one keeps its files and is not complete.
public struct MailExportSummary: Sendable {
  public var messages = 0
  public var mailboxes = 0
  public var complete = true
  public package(set) var sources = [any MailExportSource]()

  public init(messages: Int = 0, mailboxes: Int = 0, complete: Bool = true) {
    self.messages = messages
    self.mailboxes = mailboxes
    self.complete = complete
  }
}

/// The cached provider row shared with the maintained v1 mailbox document.
public struct InboxMessage: Codable, Equatable, Sendable {
  public let id: String
  // The maintained client can store a row without a Thread as an empty string.
  private let threadId: String
  public let sender, address, subject, receivedAt: String
  public package(set) var preview: String
  public var unread: Bool
  public var labels: [String]
  public package(set) var recipients: [String]?
  public let attachment: Bool?
  public package(set) var draft: Bool?
  public let list: String?
  public package(set) var sentAt: String?
  public var left: Bool?
  /// Whether the message has more senders than `address`.
  package var severalSenders: Bool?
  /// The addresses in the To and Cc of Inbox mail, for Mail Rules. Saved beside the messages, because
  /// older builds refuse a mailbox whose messages have a field that they do not know.
  package var addressees: [String]?

  private enum CodingKeys: String, CodingKey {
    case id, threadId, sender, address, subject, receivedAt, preview, unread, labels, recipients
    case attachment, draft, list, sentAt, left, severalSenders
  }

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
  /// The provider's star, or IMAP's `\Flagged`. Unwired's own Pins are separate.
  public var starred: Bool { labels.contains("STARRED") }

  /// For a copy that can outlive the message's time in the Inbox.
  package var withoutAddressees: Self {
    var copy = self
    copy.addressees = nil
    return copy
  }

  package func identifies(_ other: InboxMessage) -> Bool {
    id == other.id && threadId == other.threadId && receivedAt == other.receivedAt
  }
}
