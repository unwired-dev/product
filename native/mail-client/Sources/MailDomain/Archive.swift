/// The cached Gmail row shared with the maintained v1 mailbox document.
public struct InboxMessage: Codable, Equatable, Sendable {
  public let id, threadId, sender, address, subject, preview, receivedAt: String
  public var unread: Bool
  public var labels: [String]
  public let recipients: [String]?
  public let attachment, draft: Bool?
  public let list: String?

  package init(
    id: String, threadId: String, sender: String, address: String, subject: String,
    preview: String, receivedAt: String, labels: [String], recipients: [String]?,
    attachment: Bool?, list: String
  ) {
    self.id = id
    self.threadId = threadId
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
    draft = nil
  }

  package func identifies(_ other: InboxMessage) -> Bool {
    id == other.id && threadId == other.threadId && receivedAt == other.receivedAt
  }
}
