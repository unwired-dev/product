import MailDomain

/// The messages in this device's Outbox that a mailbox's removal discards. The removal compares
/// them with what the person was told, so nothing that changed meanwhile is lost unseen.
public struct UnsentMail: Sendable, Equatable {
  public enum Outcome: Sendable {
    /// Certainly not sent yet.
    case waiting
    /// Certainly not sent, and not tried again unless the person asks.
    case failed
    /// The provider, or another device, may have sent it.
    case uncertain
    /// Sent, without a confirmed copy in Sent or a saved receipt.
    case unfiled
    /// Only a newer version can read it, so nothing is known of its delivery.
    case unreadable

    var isCertainlyUnsent: Bool { self == .waiting || self == .failed }
  }
  public struct Message: Sendable, Equatable {
    /// One attempt to send. A Draft keeps its identifier when it is edited and sent again.
    let id: String
    /// Nil when the mailbox's Profile may not show it: another Profile asked to unsubscribe, or the
    /// mailbox is quarantined.
    public internal(set) var subject: String?
    public let outcome: Outcome

    public init(id: String, subject: String?, outcome: Outcome) {
      self.id = id
      self.subject = subject
      self.outcome = outcome
    }

    /// An attempt never changes its subject, which may be withheld from only one side. A waiting
    /// one that fails is as unsent as the person was told.
    public static func == (one: Self, other: Self) -> Bool {
      one.id == other.id
        && (one.outcome == other.outcome
          || one.outcome.isCertainlyUnsent && other.outcome.isCertainlyUnsent)
    }
  }
  public internal(set) var messages: [Message]
  /// Whether the Outbox of the mailbox's Profile lists any of them. It omits a message that this
  /// version cannot read, and an unsubscribe request made before the mailbox changed Profile.
  public let reviewable: Bool
  /// The mailbox's incarnation. One that was connected again since was not asked about.
  var epoch: String?

  public init(_ messages: [Message], reviewable: Bool = false) {
    self.messages = messages
    self.reviewable = reviewable
  }
}

extension UnsentMail.Message {
  init(_ entry: OutboxEntry) {
    let outcome: UnsentMail.Outcome =
      switch entry.state {
      // The provider confirmed the unsubscribe request, and only its receipt is missing.
      case _ where entry.unsubscribe?.sentAt != nil: .unfiled
      case .waiting, .queued: .waiting
      case .failed: entry.problem == .claimed ? .uncertain : .failed
      case .sending, .unknown: .uncertain
      case .filing: .unfiled
      }
    self.init(
      id: entry.messageId ?? entry.boundary ?? entry.id.rawValue, subject: entry.draft.subject,
      outcome: outcome)
  }
}
