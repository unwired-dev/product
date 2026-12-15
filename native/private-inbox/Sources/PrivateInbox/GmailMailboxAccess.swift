import Foundation

public struct MailboxSnapshot: Sendable {
  public let revision: Int
  public let document: String?
  public let cacheOnly: Bool
  let address: String
  let generation: String
  let owner: String

  var bridgeValue: [String: Any] {
    var value: [String: Any] = [
      "revision": revision, "address": address, "document": document ?? NSNull(),
      "generation": generation, "owner": owner,
    ]
    if cacheOnly { value["availability"] = "retry" }
    return value
  }
}

// Issued inside the vault for one registered connection. A caller cannot supply a credential,
// change the owner of the handle, or turn a cached authorization into provider access.
@MainActor public final class GmailMailboxAccess {
  public enum AuthorizationFailure: Error {
    case grantRefused, deviceRevoked
  }

  private let store: RegistrationStore
  private let gate: RegistrationOperationGate
  public let connection: String
  public var profile: String { owner.profile }
  public var account: String { owner.account }
  public var epoch: String? { owner.epoch }
  public var generation: String { owner.generation }
  private let owner: Owner

  // Keep the Profile projection inside the vault. If it changes, the worker must obtain a
  // new handle after resolving the assignment, even when the connection itself survived.
  struct Owner: Equatable {
    let account: String
    let device: String
    let address: String
    let epoch: String?
    let generation: String
    let profile: String
    let profiles: Data?

    @MainActor init(
      _ store: RegistrationStore, account: String, connection: String, provider: MailProvider = .gmail,
      matching expected: Owner? = nil
    ) throws {
      guard let saved = try store.load(), let product = saved.product,
        product.productAccountId == account, product.pending != true, saved.accountRemoval == nil,
        let mailbox = saved.connection(connection), mailbox.receipt.mailProvider == provider
      else { throw PrivateInboxError.mailboxInvalidated }
      self.account = account
      device = product.trustedDeviceId
      address = mailbox.receipt.address
      epoch = mailbox.epoch
      generation = store.mailboxGeneration(connection).uuidString
      profile = try store.profile(of: mailbox, saved: saved)
      profiles = saved.profiles
      // Stale work must not start authorization recovery for a replacement connection.
      if let expected, self != expected { throw PrivateInboxError.mailboxInvalidated }
      guard mailbox.authorizationNeeded != true else { throw AuthorizationFailure.grantRefused }
      guard store.verifiedMailboxes.contains(connection) || store.cacheOnlyMailboxes.contains(connection)
      else { throw PrivateInboxError.mailboxInvalidated }
    }
  }

  init(store: RegistrationStore, gate: RegistrationOperationGate, account: String, connection: String)
    throws
  {
    self.store = store
    self.gate = gate
    self.connection = connection
    owner = try Owner(store, account: account, connection: connection)
  }

  private func validate() throws {
    _ = try Owner(store, account: account, connection: connection, matching: owner)
  }

  private func perform<Value>(
    preflight: Bool, _ work: () async throws -> Value
  ) async throws -> Value {
    do {
      return try await gate.perform {
        try Task.checkCancellation()
        try validate()
        if preflight {
          try await store.prepareMailbox(connection)
          try Task.checkCancellation()
          try validate()
        }
        let value = try await work()
        try validate()
        return value
      }
    } catch RegistrationError.revoked, RegistrationError.deleted {
      throw AuthorizationFailure.deviceRevoked
    } catch RegistrationError.gmailUnavailable {
      try validate()
      throw AuthorizationFailure.grantRefused
    }
  }

  public func read() async throws -> MailboxSnapshot {
    try await perform(preflight: true) {
      try await store.readMailbox(connection, requireOwner: true)
    }
  }

  public func commit(document: String, expectedRevision: Int, generation: String) async throws -> Int {
    guard generation == self.generation else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: true) {
      try await store.writeMailbox(
        connection: connection, address: owner.address, expectedRevision: expectedRevision,
        document: document, generation: generation, history: nil, requireOwner: true).revision
    }
  }

  public enum Request: Sendable {
    case inbox(pageToken: String?)
    case metadata(message: String)
    case archive(message: String)
    case restore(message: String)
  }

  public func request(_ request: Request) async throws -> (status: Int, body: String) {
    try await perform(preflight: false) {
      let result: [String: Any]
      switch request {
      case .inbox(let token):
        var query = [
          URLQueryItem(name: "labelIds", value: "INBOX"), URLQueryItem(name: "maxResults", value: "50"),
        ]
        if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
        result = try await store.gmail(
          path: "messages", query: query, connection: connection, address: owner.address,
          generation: generation, gate: gate)
      case .metadata(let message):
        guard Self.validMessage(message) else { throw PrivateInboxError.unavailable }
        result = try await store.gmail(
          path: "messages/\(message)", query: [URLQueryItem(name: "format", value: "metadata")],
          connection: connection, address: owner.address, generation: generation, gate: gate)
      case .archive(let message), .restore(let message):
        guard Self.validMessage(message) else { throw PrivateInboxError.unavailable }
        let restore: Bool
        if case .restore = request { restore = true } else { restore = false }
        result = try await store.gmailModify(
          message: message, add: restore ? ["INBOX"] : [], remove: restore ? [] : ["INBOX"],
          connection: connection, address: owner.address, generation: generation)
      }
      guard let status = result["status"] as? Int, let body = result["body"] as? String else {
        throw PrivateInboxError.unavailable
      }
      return (status, body)
    }
  }

  private static func validMessage(_ id: String) -> Bool {
    id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil
  }
}
