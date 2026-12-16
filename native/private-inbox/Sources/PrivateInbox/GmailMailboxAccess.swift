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
  public let isMicrosoft: Bool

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

  init(store: RegistrationStore, gate: RegistrationOperationGate, account: String, connection: String,
    provider: MailProvider = .gmail) throws
  {
    self.store = store
    self.gate = gate
    self.connection = connection
    isMicrosoft = provider == .microsoftGraph
    owner = try Owner(store, account: account, connection: connection, provider: provider)
  }

  private func validate() throws {
    _ = try Owner(store, account: account, connection: connection,
      provider: isMicrosoft ? .microsoftGraph : .gmail, matching: owner)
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

  public func segment(_ name: String) async throws -> String {
    try await perform(preflight: false) {
      let value = try await store.openMailboxSegment(connection: connection, name: name, generation: generation)
      guard let document = value["document"] as? String else { throw PrivateInboxError.unavailable }
      return document
    }
  }

  public func commit(
    document: String, expectedRevision: Int, generation: String,
    history: (segments: [String: String], keep: Set<String>)? = nil
  ) async throws -> Int {
    guard generation == self.generation else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: true) {
      try await store.writeMailbox(
        connection: connection, address: owner.address, expectedRevision: expectedRevision,
        document: document, generation: generation, history: history, requireOwner: true).revision
    }
  }

  public enum Request: Sendable {
    case profile, labels
    case history(after: String)
    case list(label: String?, pageToken: String?)
    case metadata(message: String)
    case modify(message: String, add: [String], remove: [String])
  }

  public func request(_ request: Request) async throws -> (status: Int, body: String) {
    guard !isMicrosoft else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: false) {
      let result: [String: Any]
      @MainActor func read(_ path: String, _ query: [URLQueryItem] = []) async throws -> [String: Any] {
        try await store.gmail(
          path: path, query: query, connection: connection, address: owner.address,
          generation: generation, gate: gate)
      }
      switch request {
      case .profile: result = try await read("profile")
      case .labels: result = try await read("labels")
      case .history(let id):
        guard id.wholeMatch(of: #/[0-9]+/#) != nil else { throw PrivateInboxError.unavailable }
        result = try await read("history", [
          URLQueryItem(name: "startHistoryId", value: id), URLQueryItem(name: "maxResults", value: "100"),
        ])
      case .list(let label, let token):
        var query = [URLQueryItem]()
        if let label { query.append(URLQueryItem(name: "labelIds", value: label)) }
        query.append(URLQueryItem(name: "maxResults", value: label == nil ? "100" : "50"))
        if label == "SPAM" || label == "TRASH" {
          query.append(URLQueryItem(name: "includeSpamTrash", value: "true"))
        }
        if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
        result = try await read("messages", query)
      case .metadata(let message):
        guard Self.validMessage(message) else { throw PrivateInboxError.unavailable }
        let headers = ["From", "Subject", "To", "Cc", "Bcc", "Content-Type", "List-Id"]
        result = try await read("messages/\(message)", [URLQueryItem(name: "format", value: "metadata")]
          + headers.map { URLQueryItem(name: "metadataHeaders", value: $0) })
      case .modify(let message, let add, let remove):
        result = try await store.gmailModify(
          message: message, add: add, remove: remove,
          connection: connection, address: owner.address, generation: generation)
      }
      guard let status = result["status"] as? Int, let body = result["body"] as? String else {
        throw PrivateInboxError.unavailable
      }
      if case .profile = request, status == 200 {
        struct Profile: Decodable { let emailAddress: String }
        let profile = try JSONDecoder().decode(Profile.self, from: Data(body.utf8))
        guard profile.emailAddress.lowercased() == owner.address.lowercased() else {
          throw PrivateInboxError.mailboxInvalidated
        }
      }
      return (status, body)
    }
  }

  private static func validMessage(_ id: String) -> Bool {
    id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil
  }
}

extension GmailMailboxAccess {
  public enum GraphRequest: Sendable {
    case read(String)
    case modify(String, read: Bool? = nil, folder: String? = nil, categories: [String]? = nil)
    case category([String: String])
  }

  public func graph(_ request: GraphRequest) async throws -> (status: Int, body: String) {
    guard isMicrosoft else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: false) {
      let result: [String: Any]
      switch request {
      case .read(let url):
        result = try await store.graph(url: url, connection: connection, address: owner.address,
          generation: generation, gate: gate)
      case .modify(let id, let read, let folder, let categories):
        result = try await store.graphModify(message: id, read: read, folder: folder, categories: categories,
          connection: connection, address: owner.address, generation: generation)
      case .category(let change):
        result = try await store.graphChangeCategory(change: change, connection: connection,
          address: owner.address, generation: generation)
      }
      guard let status = result["status"] as? Int, let body = result["body"] as? String else {
        throw PrivateInboxError.unavailable
      }
      return (status, body)
    }
  }

  public func save(name: String, bytes: Data, protecting files: Set<String>) async throws -> String {
    guard isMicrosoft else { throw PrivateInboxError.mailboxInvalidated }
    var saved: String?
    do {
      return try await perform(preflight: false) {
        let connection = self.connection
        let file = try await store.bodyWork(
          connection: connection, address: owner.address, generation: generation, verified: true,
          discard: { try $0.discardAttachment(connection: connection, file: $1) }
        ) { cache, _ in
          try cache.saveAttachment(connection: connection, name: name, bytes: bytes, protectedFiles: files)
        }
        saved = file
        try Task.checkCancellation()
        return file
      }
    } catch {
      if let saved { try await discard(saved) }
      throw error
    }
  }

  public func discard(_ file: String) async throws {
    try await store.discardAttachment(connection: connection, file: file)
  }
}

extension GmailMailboxAccess {
  public func body(id: String) async throws -> String? {
    try await perform(preflight: true) {
      try await store.openMessageBody(connection: connection, address: owner.address,
        generation: generation, id: id)["document"] as? String
    }
  }

  public func cache(_ document: String, id: String, revision: Int) async throws {
    guard isMicrosoft else { throw PrivateInboxError.mailboxInvalidated }
    try await perform(preflight: true) {
      _ = try await store.commitMessageBody(connection: connection, address: owner.address,
        generation: generation, id: id, admission: ["document": document, "tier": "opened",
          "protectedIds": [String](), "expectedRevision": Double(revision)])
    }
  }
}
