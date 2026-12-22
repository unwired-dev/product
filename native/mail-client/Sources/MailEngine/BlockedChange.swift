import Foundation
import MailDomain

/// The command token belongs to this incarnation of the source mailbox.
package struct BlockedChange: Identifiable, Equatable, Sendable {
  package struct ID: Hashable, Sendable {
    package let scope: MailboxScope
    package let token: UUID
  }

  package enum Operation: Equatable, Sendable {
    case archive, change(String)
    case unconfirmed(from: String, to: String)
    case transfer(MailboxScope.Connection.ID, String?, String)
  }

  package let scope: MailboxScope
  package let token: UUID
  package let subject: String
  package let operation: Operation
  package let recovery: MailboxWorker.Recovery?
  package let failed: Bool
  package var id: ID { ID(scope: scope, token: token) }
}
