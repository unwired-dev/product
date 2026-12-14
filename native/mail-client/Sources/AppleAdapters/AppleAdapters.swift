import MailDomain
import PrivateInbox

public struct AppleMailbox: MailboxStore, GmailTransport {
  private let access: GmailMailboxAccess
  public let scope: MailboxScope

  @MainActor public init(_ access: GmailMailboxAccess) {
    self.access = access
    scope = MailboxScope(
      account: access.account, connection: access.connection, epoch: access.epoch,
      generation: access.generation)
  }

  public func read() async throws(MailboxFailure) -> MailboxDocument {
    do {
      let value = try await access.read()
      return MailboxDocument(
        revision: MailboxRevision(scope: scope, number: value.revision),
        document: value.document, cacheOnly: value.cacheOnly)
    } catch { throw failure(error) }
  }

  public func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
  {
    guard expectedRevision.scope == scope else { throw .invalidated }
    do {
      let number = try await access.commit(
        document: document, expectedRevision: expectedRevision.number,
        generation: expectedRevision.scope.generation)
      return MailboxRevision(scope: scope, number: number)
    } catch { throw failure(error) }
  }

  public func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
    let operation: GmailMailboxAccess.Request
    switch request {
    case .inbox(let pageToken):
      operation = .inbox(pageToken: pageToken)
    case .metadata(let message):
      guard message.scope == scope else { throw .invalidated }
      operation = .metadata(message: message.id)
    case .archive(let message):
      guard message.scope == scope else { throw .invalidated }
      operation = .archive(message: message.id)
    case .restore(let message):
      guard message.scope == scope else { throw .invalidated }
      operation = .restore(message: message.id)
    }
    do {
      let reply = try await access.request(operation)
      return GmailReply(status: reply.status, body: reply.body)
    } catch { throw failure(error) }
  }

  private func failure(_ error: any Error) -> MailboxFailure {
    switch error {
    case PrivateInboxError.locked: .locked
    case PrivateInboxError.conflict: .conflict
    case PrivateInboxError.mailboxInvalidated: .invalidated
    case GmailMailboxAccess.AuthorizationFailure.grantRefused: .authorizationRequired
    case GmailMailboxAccess.AuthorizationFailure.deviceRevoked: .deviceRevoked
    case is CancellationError: .cancelled
    default: .unavailable
    }
  }
}
