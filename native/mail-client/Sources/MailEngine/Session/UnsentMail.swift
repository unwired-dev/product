import MailDomain

/// The messages in this device's Outbox that a mailbox's removal discards. The removal compares
/// them with what the person was told, so nothing that changed meanwhile is lost unseen.
public struct UnsentMail: Sendable, Equatable {
  public enum Outcome: Sendable {
    /// Certainly not sent.
    case waiting
    /// The provider, or another device, may have sent it.
    case uncertain
    /// Sent, without a confirmed copy in Sent.
    case unfiled
    /// Only a newer version can read it, so nothing is known of its delivery.
    case unreadable
  }
  public struct Message: Sendable, Equatable {
    /// One attempt to send. A Draft keeps its identifier when it is edited and sent again.
    let id: String
    public let subject: String
    public let outcome: Outcome

    public init(id: String, subject: String, outcome: Outcome) {
      self.id = id
      self.subject = subject
      self.outcome = outcome
    }
  }
  public let messages: [Message]

  public init(_ messages: [Message]) { self.messages = messages }
}

extension UnsentMail.Message {
  init(_ entry: OutboxEntry) {
    let outcome: UnsentMail.Outcome =
      switch entry.state {
      case .waiting, .queued: .waiting
      case .failed: entry.problem == .claimed ? .uncertain : .waiting
      case .sending, .unknown: .uncertain
      case .filing: .unfiled
      }
    self.init(
      id: entry.messageId ?? entry.boundary ?? entry.id.rawValue, subject: entry.draft.subject,
      outcome: outcome)
  }
}
