import Foundation
import MailDomain
import PrivateInbox

public struct AppleMessageSource: MessageSource, AttachmentExport {
  private let access: IMAPMailboxAccess
  public let scope: MailboxScope

  @MainActor public init(_ access: IMAPMailboxAccess) throws(MailboxFailure) {
    guard let connection = MailboxScope.Connection.ID(rawValue: access.connection) else {
      throw .unavailable
    }
    self.access = access
    scope = MailboxScope(
      account: access.account, connection: connection, epoch: access.epoch,
      generation: access.generation, profile: access.profile)
  }

  public func validate() async throws(MailboxFailure) {
    do { try await access.validate() } catch { throw failure(error) }
  }

  public func read(_ message: IMAPMessageID) async throws(MailboxFailure) -> MIMEInput {
    guard message.scope == scope else { throw .invalidated }
    do {
      let bytes = try await access.message(
        folder: message.folder, uidValidity: message.uidValidity, uid: message.uid)
      return try MIMEInput(message: message, bytes: bytes)
    } catch { throw failure(error) }
  }

  public func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    async throws(MailboxFailure) -> String
  {
    do {
      return try await access.save(
        name: name, bytes: bytes, message: message, protecting: protecting)
    } catch { throw failure(error) }
  }

  public func exportURL(_ file: String) async throws -> URL {
    do { return try await access.exportURL(file) } catch { throw failure(error) }
  }

  public func discard(_ file: String) async throws(MailboxFailure) {
    do { try await access.discard(file) } catch { throw failure(error) }
  }
}

public struct AppleRemoteImages: RemoteImages {
  private let transfer = RemoteImageTransfer()

  public init() {}

  public func image(_ url: URL) async throws(MailboxFailure) -> Data? {
    do { return try await transfer.image(url) } catch { throw failure(error) }
  }
}

extension AppleSession {
  public func messageSource(
    account: MailboxScope.Account, connection: MailboxScope.Connection.ID, profile: String
  ) throws -> AppleMessageSource {
    do {
      return try AppleMessageSource(
        vault.imapMailbox(account: account.id, connection: connection.rawValue, profile: profile))
    } catch { throw failure(error) }
  }
}
