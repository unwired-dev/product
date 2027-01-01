import MailDomain
import Observation

/// Messages that wait in the Outbox because a provider refused the mailbox's permission or
/// password. Signing in again answers those refused so far, although they stay there until the
/// person retries them. Runtimes come and go meanwhile, so the account's `SessionCoordinator`
/// keeps this.
@MainActor @Observable public final class RefusedMail {
  private struct Message {
    let id: Draft.ID
    let connection: MailboxScope.Connection.ID
    let epoch: String?
    /// Otherwise it is being sent, and its provider can still refuse what it was sent with.
    let refused: Bool
  }
  private var messages = [Message]()
  private var answered = Set<Draft.ID>()
  /// Whether a runtime has read the Outbox and reports every change. Without one, the Outbox can
  /// save a refusal that is missing here.
  var followed = false

  public init() {}

  func update(_ entries: [OutboxEntry]) {
    messages = entries.compactMap {
      let refused = $0.problem == .authorization
      guard refused || $0.state == .sending || $0.state == .unknown else { return nil }
      return Message(
        id: $0.id, connection: $0.draft.connection, epoch: $0.epoch, refused: refused)
    }
    // A retried message can be refused again. It waits first, which forgets its answer.
    answered.formIntersection(messages.map(\.id))
  }

  /// A permission that cannot send answers nothing, and takes back what one before it answered.
  func answer(_ connection: MailboxScope.Connection.ID, sends: Bool = true) {
    let ids = messages.filter { $0.connection == connection }.map(\.id)
    if sends { answered.formUnion(ids) } else { answered.subtract(ids) }
  }

  func needsSignIn(_ connection: MailboxScope.Connection) -> Bool {
    messages.contains {
      $0.refused && $0.connection == connection.id && !answered.contains($0.id)
        && ($0.epoch == nil || $0.epoch == connection.epoch)
    }
  }

  /// Whether the person signed in again after this message was refused.
  func answered(_ entry: OutboxEntry) -> Bool { answered.contains(entry.id) }

  func clear() {
    messages = []
    answered = []
    followed = false
  }
}
