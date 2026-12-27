import MailDomain
import Observation

/// Messages that wait in the Outbox because a mail server refused the password. A new password
/// answers those refused so far, although they stay there until the person retries them. Runtimes
/// come and go meanwhile, so the account's `SessionCoordinator` keeps this.
@MainActor @Observable public final class RefusedMail {
  private struct Message {
    let id: Draft.ID
    let connection: MailboxScope.Connection.ID
    let epoch: String?
  }
  private var refused = [Message]()
  private var answered = Set<Draft.ID>()
  /// Mailboxes that got a new password before the first `update`, which has the messages refused
  /// before the app started. Nil after it.
  private var early: Set<MailboxScope.Connection.ID>? = []

  public init() {}

  func update(_ entries: [OutboxEntry]) {
    refused = entries.filter { $0.problem == .authorization }.map {
      Message(id: $0.id, connection: $0.draft.connection, epoch: $0.epoch)
    }
    // A retried message can be refused again.
    answered.formIntersection(refused.map(\.id))
    let repaired = early ?? []
    early = nil
    repaired.forEach(answer)
  }

  func answer(_ connection: MailboxScope.Connection.ID) {
    early?.insert(connection)
    answered.formUnion(refused.filter { $0.connection == connection }.map(\.id))
  }

  func needsPassword(_ connection: MailboxScope.Connection) -> Bool {
    refused.contains {
      $0.connection == connection.id && !answered.contains($0.id)
        && ($0.epoch == nil || $0.epoch == connection.epoch)
    }
  }

  func clear() {
    refused = []
    answered = []
    early = []
  }
}
