#if DEBUG && os(macOS)
  import Foundation
  import MailDomain
  import PrivateInbox

  /// Local transactions use the real vault. Synthetic Gmail never leaves the process.
  @MainActor public struct MacPilotDrafts: DeliveryOperations, CollectionOperations {
    public let account: MailboxScope.Account
    public let accountID: String
    public let isCurrent = true
    private let store: PilotDraftStore
    private let draftScopes: [MailboxScope]
    private let mailboxes: [(scope: MailboxScope, address: String)]
    private let aliases: [MailboxScope.Connection.ID: [String]]

    public init(
      mailboxes: [(scope: MailboxScope, address: String)], draftScopes: [MailboxScope],
      aliases: [MailboxScope.Connection.ID: [String]]
    ) throws {
      guard let account = mailboxes.first?.scope.account,
        draftScopes.allSatisfy({ $0.account == account }),
        mailboxes.allSatisfy({ draftScopes.contains($0.scope) })
      else { throw DraftFailure.invalid }
      self.draftScopes = draftScopes
      self.account = account
      accountID = account.id
      store = try PilotDraftStore(owner: account.id)
      self.mailboxes = mailboxes
      self.aliases = aliases
    }

    public func open(_ file: MailCollection) async throws -> StoredPreferences {
      switch file {
      case .pins: try await store.pins()
      case .snoozes: try await store.snoozes()
      case .searches: try await store.searches()
      }
    }

    public func save(_ file: MailCollection, document: String, expected: Int) async throws -> Int {
      switch file {
      case .pins: try await store.savePins(document, expected: expected)
      case .snoozes: try await store.saveSnoozes(document, expected: expected)
      case .searches: try await store.saveSearches(document, expected: expected)
      }
    }

    public func pull(_ file: MailCollection, known: [String]) throws -> (
      records: [CollectionRecord], unreadable: [String]
    ) {
      throw DraftFailure.unavailable
    }

    public func push(
      _ file: MailCollection, id: String, version: Int, content: String, expected: Double?
    ) throws -> Double? {
      throw DraftFailure.unavailable
    }

    public var places: MacWindowPlaces {
      MacWindowPlaces(open: store.windowPlaces, commit: store.saveWindowPlaces)
    }

    public func profile(_ connection: MailboxScope.Connection.ID) throws -> String {
      try Self.profile(connection, in: draftScopes)
    }

    public func isConnected(_ connection: MailboxScope.Connection.ID) throws -> Bool {
      draftScopes.contains { $0.connection.id == connection }
    }

    public func assignment(_ connection: MailboxScope.Connection.ID) throws -> String {
      try profile(connection)
    }

    static func profile(
      _ connection: MailboxScope.Connection.ID, in scopes: [MailboxScope]
    ) throws -> String {
      guard let scope = scopes.first(where: { $0.connection.id == connection })
      else { throw DraftFailure.stale }
      return scope.profile ?? "personal"
    }

    public func read() async throws -> (revision: Int, document: String?) { try await store.read() }

    public func commit(
      _ document: String, expected: Int, keep: [String], consuming: Set<String>,
      closingEmpty: EmptyDraftClose?
    ) async throws -> Int {
      do {
        return try await store.commit(
          document, expected: expected, keep: keep, consuming: consuming,
          closingEmpty: closingEmpty.map { ($0.id.rawValue, $0.tokens) })
      } catch PrivateInboxError.conflict { throw DraftFailure.stale }
    }

    public func recoveries() async throws -> [DraftJournal] {
      try await store.recoveries().compactMap { entry in
        Draft.ID(rawValue: entry.id).map { ($0, entry.document, entry.token) }
      }
    }
    public func journal(id: Draft.ID, document: String, assets: [String]) async throws -> String {
      try await store.journal(id: id.rawValue, document: document, assets: assets)
    }
    public func forget(id: Draft.ID, token: String) async throws {
      try await store.forget(id: id.rawValue, token: token)
    }
    public func pickedBytes(_ url: URL) async throws -> Data { try await store.pickedBytes(url) }
    public func store(id: String, bytes: Data) async throws -> String {
      try await store.store(id: id, bytes: bytes)
    }
    public func bytes(id: String, digest: String) async throws -> Data {
      try await store.bytes(id: id, digest: digest)
    }

    public func receivingAddress(_ scope: MailboxScope) throws -> String {
      guard let mailbox = mailboxes.first(where: { $0.scope == scope }) else {
        throw DraftFailure.stale
      }
      return mailbox.address
    }

    public func sender(_ connection: MailboxScope.Connection.ID) throws -> DeliveryMailbox? {
      guard let mailbox = mailboxes.first(where: { $0.scope.connection.id == connection }),
        let epoch = mailbox.scope.connection.epoch
      else { return nil }
      return DeliveryMailbox(
        connection: connection, address: mailbox.address, epoch: epoch,
        generation: mailbox.scope.generation, provider: .gmail, access: .verified)
    }

    public func aliases(_ mailbox: DeliveryMailbox) -> [String] {
      aliases[mailbox.connection] ?? []
    }
    public func rememberAliases(_ current: [String], for mailbox: DeliveryMailbox) -> [String] {
      current
    }

    public func claim(_ id: Draft.ID, from mailbox: DeliveryMailbox) throws -> Bool {
      try sender(mailbox.connection) == mailbox
    }

    public func submit(
      _ message: FrozenMessage, prepared: String?, from mailbox: DeliveryMailbox,
      permitted: @escaping @MainActor () -> Bool
    ) async -> Submission {
      guard permitted(), (try? sender(mailbox.connection)) == mailbox else { return .unavailable }
      // A recipient's domain chooses a problem to show.
      let headers = message.segments.first?.text ?? ""
      if headers.contains("@too-large.example") { return .tooLarge }
      if headers.contains("@unknown.example") { return .unknown }
      if headers.contains("@offline.example") { return .unavailable }
      if headers.contains("@sending.example") {
        try? await Task.sleep(for: .seconds(600))
        return .unavailable
      }
      return .response(GmailReply(status: 200, body: #"{"id":"\#(UUID().uuidString)"}"#))
    }

    // The local pilot has no Private Sync service, Graph or remote Sent history.
    public func verify(_ mailbox: DeliveryMailbox) throws { throw DraftFailure.unavailable }
    public func prepare(
      _ message: FrozenMessage, messageId: String, files: [GraphDraftFile],
      from mailbox: DeliveryMailbox
    ) -> Submission { .unavailable }
    public func discard(_ messageId: String, from mailbox: DeliveryMailbox) throws -> Bool {
      throw DraftFailure.unavailable
    }
    public func graphSent(_ mailbox: DeliveryMailbox, url: String) throws -> GmailReply {
      throw DraftFailure.unavailable
    }
    public func sent(_ mailbox: DeliveryMailbox, message: String?) throws -> GmailReply {
      throw DraftFailure.unavailable
    }
    public func upload(id: String, digest: String, size: Int) throws {
      throw DraftFailure.unavailable
    }
    public func download(id: String, digest: String, size: Int) throws -> Data {
      throw DraftFailure.unavailable
    }
    public func push(
      id: Draft.ID, version: Int, draft: String?, expected: Double?
    ) throws -> Double? {
      throw DraftFailure.unavailable
    }
    public func pull(known: [Draft.ID]) throws -> (
      records: [DraftRecordValue], unreadable: [Draft.ID]
    ) {
      throw DraftFailure.unavailable
    }
  }
#endif
