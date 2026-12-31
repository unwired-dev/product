import MailDomain

/// The messages in this device's Outbox that a mailbox's removal would discard.
public struct UnsentMail: Sendable, Equatable {
  /// Messages that were certainly not sent.
  public let waiting: Int
  /// The subjects of messages that the provider may have.
  public let uncertain: [String]

  public init(waiting: Int, uncertain: [String]) {
    self.waiting = waiting
    self.uncertain = uncertain
  }

  init(_ entries: [OutboxEntry]) {
    let uncertain = entries.filter { [.sending, .filing, .unknown].contains($0.state) }
    waiting = entries.count - uncertain.count
    self.uncertain = uncertain.map(\.draft.subject)
  }
}
