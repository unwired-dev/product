/// The cached Gmail row shared with the maintained v1 mailbox document.
public struct InboxMessage: Codable, Equatable, Sendable {
  public let id, threadId, sender, address, subject, preview, receivedAt: String
  public var unread: Bool
  public var labels: [String]
  public let recipients: [String]?
  public let attachment, draft: Bool?
  public let list: String?

  package func identifies(_ other: InboxMessage) -> Bool {
    id == other.id && threadId == other.threadId && receivedAt == other.receivedAt
  }
}
