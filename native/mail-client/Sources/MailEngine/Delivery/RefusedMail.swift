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
  }
  private var refused = [Message]()
  private var answered = Set<Draft.ID>()
  /// Whether a runtime has read the Outbox and reports every change. Without one, the Outbox can
  /// save a refusal that is missing here.
  var followed = false

  public init() {}

  func update(_ entries: [OutboxEntry]) {
    refused = entries.filter { $0.problem == .authorization }.map {
      Message(id: $0.id, connection: $0.draft.connection, epoch: $0.epoch)
    }
    // A retried message can be refused again.
    answered.formIntersection(refused.map(\.id))
  }

  func answer(_ connection: MailboxScope.Connection.ID) {
    answered.formUnion(refused.filter { $0.connection == connection }.map(\.id))
  }

  func needsSignIn(_ connection: MailboxScope.Connection) -> Bool {
    refused.contains {
      $0.connection == connection.id && !answered.contains($0.id)
        && ($0.epoch == nil || $0.epoch == connection.epoch)
    }
  }

  func clear() {
    refused = []
    answered = []
    followed = false
  }
}
