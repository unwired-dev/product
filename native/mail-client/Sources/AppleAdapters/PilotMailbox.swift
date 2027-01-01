#if DEBUG
  import Foundation
  import MailDomain
  import PrivateInbox

  /// Isolated synthetic registration for signed pilot builds. Only the provider is simulated.
  public actor PilotMailbox: CachedBodyStore, GmailTransport {
    public let scope: MailboxScope
    private let store: PrivateInboxStore
    private let provider: any GmailTransport
    private let connection: String
    public let address: String
    private var cacheOnly = false

    public init(provider: any GmailTransport, directory: URL, identifier: String, slot: Int) {
      self.provider = provider
      scope = provider.scope
      connection = String(format: "%032x", slot)
      address = provider.scope.connection.id.rawValue + "@example.test"
      store = PrivateInboxStore(directory: directory, service: identifier + ".private-inbox")
    }

    // The mailbox commits before the bodies. Check the inventory without opening each body.
    public func needsSeed(messageIDs: [String]) throws -> Bool {
      guard try read().document != nil else { return true }
      let bodies = try store.listMessageBodies(
        connection: connection, address: address, subject: scope.account.id, ids: messageIDs)
      return bodies.stored.count != messageIDs.count || !bodies.excluded.isEmpty
    }

    public func prepare(seed: String, bodies: [String: String]) throws {
      let value = try read()
      if value.document == nil {
        guard value.revision.number == 0 else { throw MailboxFailure.invalidated }
        _ = try commit(document: seed, expectedRevision: value.revision)
      }
      // A reopened action is readable before the synthetic grant is restored.
      cacheOnly = value.revision.number > 1
      for (id, body) in bodies where try self.body(id: id, readOnly: true) == nil {
        guard
          try store.commitMessageBody(
            connection: connection, address: address, subject: scope.account.id,
            id: id, document: body, tier: .prefetched, protectedIds: [])
        else { throw MailboxFailure.unavailable }
      }
    }

    public func reconnect() { cacheOnly = false }

    public func body(id: String, readOnly: Bool) throws -> String? {
      try store.openMessageBody(
        connection: connection, address: address, subject: scope.account.id, id: id, readOnly: true)
    }

    public func savedBodies(_ ids: [String]) throws -> Set<String> {
      let bodies = try store.listMessageBodies(
        connection: connection, address: address, subject: scope.account.id, ids: ids)
      return Set(bodies.stored).subtracting(bodies.excluded)
    }

    public func bodies(_ ids: [String]) throws -> [String?] {
      try ids.map { try body(id: $0, readOnly: true) }
    }

    public func read() throws(MailboxFailure) -> MailboxDocument {
      do {
        let value = try store.openMailbox(
          connection: connection, address: address, subject: scope.account.id)
        guard let number = value["revision"] as? Int else { throw PrivateInboxError.invalidStore }
        return MailboxDocument(
          revision: MailboxRevision(scope: scope, number: number),
          document: value["document"] as? String,
          cacheOnly: cacheOnly)
      } catch { throw failure(error) }
    }

    public func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
      -> MailboxRevision
    {
      guard !cacheOnly else { throw .unavailable }
      guard expectedRevision.scope == scope else { throw .invalidated }
      do {
        let result = try store.commitMailbox(
          connection: connection, address: address, subject: scope.account.id,
          expectedRevision: expectedRevision.number, document: document)
        guard let number = result["revision"] as? Int else { throw PrivateInboxError.invalidStore }
        return MailboxRevision(scope: scope, number: number)
      } catch { throw failure(error) }
    }

    public func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
      guard !cacheOnly else { throw .unavailable }
      return try await provider.request(request)
    }
  }
#endif
