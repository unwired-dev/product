import Foundation

// One immutable, already admitted synthetic Gmail message. A new process gets a new
// handle generation, but never a new delivery ID or Undo deadline.
package struct PilotDelivery: Codable, Equatable {
  package enum State: String, Codable { case queued, claimed, unknown, sent }
  package let id: UUID
  package let device: UUID
  package let account, connection, epoch, profile: String
  package let deadline: Int64
  package let recipient, subject, body: String
  package var state: State = .queued

  package init(
    device: UUID, scope: MailboxScope, profile: String, deadline: Int64,
    recipient: String, subject: String, body: String
  ) throws {
    guard let epoch = scope.connection.epoch else { throw MailboxFailure.invalidated }
    id = UUID()
    self.device = device
    account = scope.account.id
    connection = scope.connection.id
    self.epoch = epoch
    self.profile = profile
    self.deadline = deadline
    self.recipient = recipient
    self.subject = subject
    self.body = body
  }
}

@MainActor package protocol PilotOutbox {
  var scope: MailboxScope { get }
  var device: UUID { get }
  var authorized: Bool { get }
  func read() throws -> PilotDelivery
  func save(_ delivery: PilotDelivery) throws
  func claim(_ id: UUID) throws
  func submit(_ delivery: PilotDelivery) throws
}
