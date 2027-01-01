import Foundation

/// One verified mailbox incarnation. Reuse the bridge's original-byte read and protected files.
@MainActor public final class IMAPMailboxAccess {
  private let store: RegistrationStore
  private let gate: RegistrationOperationGate
  private let owner: GmailMailboxAccess.Owner
  public let connection: String
  public var profile: String? { owner.profile }
  public var account: String { owner.account }
  public var epoch: String? { owner.epoch }
  public var generation: String { owner.generation }

  init(
    store: RegistrationStore, gate: RegistrationOperationGate, account: String, connection: String
  )
    throws
  {
    self.store = store
    self.gate = gate
    self.connection = connection
    owner = try .init(store, account: account, connection: connection, provider: .imap)
    try validate()
  }

  public func validate() throws {
    do {
      _ = try GmailMailboxAccess.Owner(
        store, account: account, connection: connection, provider: .imap, matching: owner)
      guard store.verifiedMailboxes.contains(connection) else {
        throw PrivateInboxError.mailboxInvalidated
      }
      guard store.mailCache?.isProtectedDataAvailable() == true else {
        throw PrivateInboxError.locked
      }
    } catch {
      store.loseAccess(to: connection, after: error)
      throw error
    }
  }

  public func message(folder: String, uidValidity: UInt32, uid: UInt32) async throws -> Data {
    try await gate.perform {
      try Task.checkCancellation()
      try validate()
      let bytes: Data
      do {
        bytes = try await gate.released {
          try await store.originalMessage(
            connection: connection, address: owner.address, generation: generation, folder: folder,
            uidValidity: uidValidity, uid: uid)
        }
      } catch ImapFailure.missing, ImapFailure.changed {
        throw PrivateInboxError.mailboxInvalidated
      } catch RegistrationError.gmailUnavailable {
        try validate()
        throw GmailMailboxAccess.AuthorizationFailure.grantRefused
      }
      try Task.checkCancellation()
      try validate()
      return bytes
    }
  }

  public func save(name: String, bytes: Data, message: String, protecting files: Set<String>)
    async throws -> String
  {
    try await gate.perform {
      try Task.checkCancellation()
      try validate()
      let connection = self.connection
      let protected = files.union(store.presentedAttachments.keys)
      let file = try await store.bodyWork(
        connection: connection, address: owner.address, generation: generation, verified: true,
        discard: { try $0.discardAttachment(connection: connection, file: $1) }
      ) { cache, _ in
        try cache.saveAttachment(
          connection: connection, name: name, bytes: bytes, protectedFiles: protected)
      }
      do {
        try Task.checkCancellation()
        try validate()
        store.presentedAttachments[file] = message
        return file
      } catch {
        try await discard(file)
        throw error
      }
    }
  }

  public func exportURL(_ file: String) async throws -> URL {
    try await gate.perform {
      try validate()
      let url = try await store.attachmentFile(
        connection: connection, address: owner.address, generation: generation, file: file)
      try validate()
      return url
    }
  }

  public func discard(_ file: String) async throws {
    try await store.discardAttachment(connection: connection, file: file)
  }
}
