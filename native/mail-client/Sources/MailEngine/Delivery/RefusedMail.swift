import MailDomain
import Observation

/// Messages that wait in the Outbox because a mail server refused the password. A new password
/// answers those refused so far, although they stay there until the person retries them. Runtimes
/// come and go meanwhile, so the account's `SessionCoordinator` keeps this.
@MainActor @Observable public final class RefusedMail {
  private var refused = [OutboxEntry]()
  private var answered = Set<Draft.ID>()

  public init() {}

  func update(_ entries: [OutboxEntry]) {
    refused = entries.filter { $0.problem == .authorization }
    // A retried message can be refused again.
    answered.formIntersection(refused.map(\.id))
  }

  func answer(_ connection: MailboxScope.Connection.ID) {
    answered.formUnion(refused.filter { $0.draft.connection == connection }.map(\.id))
  }

  func needsPassword(_ connection: MailboxScope.Connection) -> Bool {
    refused.contains {
      $0.draft.connection == connection.id && !answered.contains($0.id)
        && ($0.epoch == nil || $0.epoch == connection.epoch)
    }
  }

  func clear() {
    refused = []
    answered = []
  }
}
