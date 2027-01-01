import Foundation
import MailDomain
import PrivateInbox

extension AppleSession {
  @MainActor public struct AliasVerification: AliasCode {
    fileprivate let challenge: DraftAccess.AliasChallenge
    fileprivate let session: AppleSession

    public func verify(_ code: String) async throws -> AliasOutcome {
      switch try await session.run({ try await challenge.verify(code) }) {
      case .verified: .verified
      case .mismatch: .mismatch
      case .expired: .expired
      case .exhausted: .exhausted
      }
    }

    public func cancel() { challenge.cancel() }
  }

  private func aliasAccess(_ scope: MailboxScope) throws -> DraftAccess {
    let access = try vault.drafts(account: scope.account.id)
    guard try access.profile(scope.connection.id.rawValue) == scope.profile else {
      throw PrivateInboxError.mailboxInvalidated
    }
    _ = try access.receivingAddress(
      connection: scope.connection.id.rawValue, generation: scope.generation,
      epoch: scope.connection.epoch)
    return access
  }

  public func verifyAlias(_ alias: String, in scope: MailboxScope) async throws -> AliasVerification
  {
    try await run {
      let challenge = try await aliasAccess(scope).startVerification(
        connection: scope.connection.id.rawValue,
        generation: scope.generation, alias: alias)
      return AliasVerification(challenge: challenge, session: self)
    }
  }

  public func manualAliases(in scope: MailboxScope) async throws -> [String] {
    try await run {
      try await aliasAccess(scope).manualAliases(
        connection: scope.connection.id.rawValue, generation: scope.generation)
    }
  }

  public func identity(in scope: MailboxScope) throws -> (
    address: String, canSend: Bool, previousAliases: [String], imapHost: String?,
    smtpHost: String?
  ) {
    try read {
      let access = try vault.drafts(account: scope.account.id)
      let address = try access.receivingAddress(
        connection: scope.connection.id.rawValue,
        generation: scope.generation, epoch: scope.connection.epoch)
      return (
        address, try access.sender(scope.connection.id.rawValue) != nil,
        try access.previousAliases(scope.connection.id.rawValue),
        try access.imapHost(scope.connection.id.rawValue),
        try access.smtpHost(scope.connection.id.rawValue)
      )
    }
  }

  public func defaultSenders(account: MailboxScope.Account) throws -> [String: (
    connection: MailboxScope.Connection.ID, address: String, isAlias: Bool
  )] {
    try read {
      try vault.drafts(account: account.id).defaultSenders().mapValues {
        (try Self.connection($0.connection), $0.address, $0.isAlias)
      }
    }
  }

  public func drafts(account: MailboxScope.Account) throws -> any DraftOperations {
    try read {
      AppleDrafts(
        accountID: account.id, session: self, access: try vault.drafts(account: account.id))
    }
  }

  public func pendingRemovals() async throws -> [ConfirmedRemoval] {
    do {
      return try await vault.pendingRemovals().map {
        .init(connection: try Self.connection($0.connection), epoch: $0.epoch)
      }
    } catch PrivateInboxError.invalidStore { throw DraftFailure.invalid } catch {
      throw Self.sessionFailure(error)
    }
  }
}

private struct AppleDrafts: DeliveryOperations {
  let accountID: String
  let session: AppleSession
  let access: DraftAccess
  var isCurrent: Bool { access.isCurrent }

  private func run<T>(_ operation: () async throws -> T) async throws -> T {
    do { return try await operation() } catch PrivateInboxError.attachmentMissing {
      throw DraftFailure.missingAsset
    } catch PrivateInboxError.tooLarge { throw DraftFailure.tooLarge } catch PrivateInboxError
      .conflict
    { throw DraftFailure.stale } catch PrivateInboxError
      .invalidStore
    { throw DraftFailure.invalid } catch let record as DraftAccess.LockedRecord {
      throw LockedRecord(token: record.token)
    } catch { throw AppleSession.sessionFailure(error) }
  }

  func profile(_ connection: MailboxScope.Connection.ID) throws -> String {
    do { return try access.profile(connection.rawValue) } catch PrivateInboxError.mailboxInvalidated
    {
      throw DraftFailure.stale
    } catch { throw AppleSession.sessionFailure(error) }
  }

  func isConnected(_ connection: MailboxScope.Connection.ID) throws -> Bool {
    try session.read { try access.isConnected(connection.rawValue) }
  }

  func assignment(_ connection: MailboxScope.Connection.ID) throws -> String {
    try session.read { try access.assignment(connection.rawValue) }
  }

  func read() async throws -> (revision: Int, document: String?) { try await run(access.read) }
  func commit(
    _ document: String, expected: Int, keep: [String], consuming: Set<String>,
    closingEmpty: EmptyDraftClose?
  ) async throws -> Int {
    try await run {
      try await access.commit(
        document, expected: expected, keep: keep, consuming: consuming,
        closingEmpty: closingEmpty.map { ($0.id.rawValue, $0.tokens) })
    }
  }
  func recoveries() async throws -> [DraftJournal] {
    // A journal without an ID never matches its Draft, so it is not a recovery.
    try await run(access.recoveries).compactMap { entry in
      Draft.ID(rawValue: entry.id).map { ($0, entry.document, entry.token) }
    }
  }
  func journal(id: Draft.ID, document: String, assets: [String]) async throws -> String {
    try await run { try await access.journal(id: id.rawValue, document: document, assets: assets) }
  }
  func forget(id: Draft.ID, token: String) async throws {
    try await run { try await access.forget(id: id.rawValue, token: token) }
  }
  func pickedBytes(_ url: URL) async throws -> Data {
    try await run { try await access.pickedBytes(url) }
  }
  func store(id: String, bytes: Data) async throws -> String {
    try await run { try await access.store(id: id, bytes: bytes) }
  }
  func bytes(id: String, digest: String) async throws -> Data {
    try await run { try await access.bytes(id: id, digest: digest) }
  }
  func download(id: String, digest: String, size: Int) async throws -> Data {
    try await run { try await access.download(id: id, digest: digest, size: size) }
  }
  func upload(id: String, digest: String, size: Int) async throws {
    try await run { try await access.upload(id: id, digest: digest, size: size) }
  }
  func pull(known: [Draft.ID]) async throws -> (
    records: [DraftRecordValue], unreadable: [Draft.ID]
  ) {
    let pull = try await run { try await access.pull(known: known.map(\.rawValue)) }
    // A record without an ID names no Draft, so it can neither be read nor skipped.
    return (
      pull.records.compactMap { row in
        Draft.ID(rawValue: row.id).map { ($0, row.version, row.updatedAt, row.draft) }
      }, pull.unreadable.compactMap(Draft.ID.init)
    )
  }
  func push(id: Draft.ID, version: Int, draft: String?, expected: Double?) async throws -> Double? {
    try await run {
      try await access.push(id: id.rawValue, version: version, draft: draft, expected: expected)
    }
  }
}

extension AppleDrafts: UnsubscribeOperations {
  func receivingAddress(_ scope: MailboxScope) throws -> String {
    guard accountID == scope.account.id else { throw DraftFailure.stale }
    return try session.read {
      try access.receivingAddress(
        connection: scope.connection.id.rawValue, generation: scope.generation,
        epoch: scope.connection.epoch
      )
    }
  }

  func requests() async throws -> (revision: Int, document: String?) {
    try await run(access.unsubscribeRequests)
  }

  func saveRequests(_ document: String, expected: Int) async throws {
    try await run { try await access.saveUnsubscribeRequests(document, expected: expected) }
  }

  func oneClick(_ url: URL, scope: MailboxScope) async -> UnsubscribeOutcome {
    guard accountID == scope.account.id else { return .failed }
    let result = await access.oneClick(
      url, connection: scope.connection.id.rawValue, generation: scope.generation)
    return UnsubscribeOutcome(rawValue: result) ?? .uncertain
  }

  func sender(_ connection: MailboxScope.Connection.ID) throws -> DeliveryMailbox? {
    guard let sender = try session.read({ try access.sender(connection.rawValue) }),
      let provider = DeliveryProvider(rawValue: sender.provider.rawValue)
    else { return nil }
    return DeliveryMailbox(
      connection: connection, address: sender.address,
      epoch: sender.epoch, firstEpoch: sender.firstEpoch, generation: sender.generation,
      provider: provider,
      access: sender.refused ? .authorizationRequired : sender.verified ? .verified : .cached)
  }

  func aliases(_ mailbox: DeliveryMailbox) async throws -> [String] {
    guard try sender(mailbox.connection) == mailbox, mailbox.access == .verified else {
      throw DraftFailure.stale
    }
    let aliases: [String]
    if mailbox.provider == .gmail {
      let profile = try session.assignedProfile(mailbox.connection)
      let source = try session.vault.mailbox(
        account: accountID, connection: mailbox.connection.rawValue, profile: profile)
      aliases = try await AppleMailbox(source).acceptedGmailAliases()
    } else {
      aliases = try await run {
        try await access.manualAliases(
          connection: mailbox.connection.rawValue, generation: mailbox.generation)
      }
    }
    guard try sender(mailbox.connection) == mailbox else { throw DraftFailure.stale }
    return aliases
  }

  func rememberAliases(_ current: [String], for mailbox: DeliveryMailbox) async throws -> [String] {
    try await run {
      try await access.rememberAliases(
        connection: mailbox.connection.rawValue, generation: mailbox.generation, current: current)
    }
  }

  func verify(_ mailbox: DeliveryMailbox) async throws {
    // Wait for a Draft sync's local read. Refusing instead would skip the revocation check.
    await session.beginRestoration()
    defer { session.endCommand() }
    guard try sender(mailbox.connection) == mailbox else { throw DraftFailure.stale }
    let target = SessionMailbox(
      id: mailbox.connection, consent: ConsentProvider(rawValue: mailbox.provider.rawValue),
      access: mailbox.access)
    do {
      try await session.checkRevocation()
      try await session.verify(target)
    } catch SessionFailure.revoked {
      try await session.purge(.revoked)
      throw SessionFailure.revoked
    } catch SessionFailure.deleted {
      try await session.purge(.deletion)
      throw SessionFailure.deleted
    } catch SessionFailure.mailboxUnavailable, SessionFailure.imapRefused {
      try session.mark(target, offline: false)
    }
  }

  func claim(_ id: Draft.ID, from mailbox: DeliveryMailbox) async throws -> Bool {
    try await run {
      try await access.claim(
        id.rawValue, connection: mailbox.connection.rawValue, generation: mailbox.generation)
    }
  }

  private func segments(_ message: FrozenMessage) throws -> [DraftAccess.Segment] {
    try message.segments.map { item in
      switch (item.text, item.asset) {
      case (let text?, nil): return .text(text)
      case (nil, let file?): return .asset(id: file.id, digest: file.digest)
      default: throw DraftFailure.invalid
      }
    }
  }

  private func submission(_ request: () async throws -> (status: Int, body: String)) async
    -> Submission
  {
    do {
      let reply = try await request()
      return .response(GmailReply(status: reply.status, body: reply.body))
    } catch PrivateInboxError.deliveryUnknown { return .unknown } catch PrivateInboxError
      .attachmentMissing
    { return .assets } catch PrivateInboxError.tooLarge { return .tooLarge } catch RegistrationError
      .gmailUnavailable
    { return .authorization } catch { return .unavailable }
  }

  func prepare(
    _ message: FrozenMessage, messageId: String, files: [GraphDraftFile],
    from mailbox: DeliveryMailbox
  ) async -> Submission {
    await submission {
      let files = files.map {
        (id: $0.id, digest: $0.digest, name: $0.name, type: $0.type, contentId: $0.contentId)
      }
      return try await access.graph(
        .prepare(segments(message), messageId, files),
        connection: mailbox.connection.rawValue, generation: mailbox.generation)
    }
  }

  func discard(_ messageId: String, from mailbox: DeliveryMailbox) async throws -> Bool {
    try await run {
      try await access.graph(
        .discard(messageId), connection: mailbox.connection.rawValue, generation: mailbox.generation
      ).status == 204
    }
  }

  func submit(
    _ message: FrozenMessage, prepared: String?, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission {
    await submission {
      if mailbox.provider == .microsoft {
        return try await access.graph(
          .send(segments(message), prepared: prepared),
          connection: mailbox.connection.rawValue, generation: mailbox.generation,
          permitted: permitted)
      }
      return try await access.submit(
        segments(message), thread: message.threadId?.rawValue,
        connection: mailbox.connection.rawValue, generation: mailbox.generation,
        permitted: permitted)
    }
  }

  func graphSent(_ mailbox: DeliveryMailbox, url: String) async throws -> GmailReply {
    let reply = try await run {
      try await access.graph(
        .sent(url), connection: mailbox.connection.rawValue, generation: mailbox.generation)
    }
    return GmailReply(status: reply.status, body: reply.body)
  }

  func sent(_ mailbox: DeliveryMailbox, message: String?) async throws -> GmailReply {
    let reply = try await run {
      try await access.sent(
        connection: mailbox.connection.rawValue, generation: mailbox.generation, message: message)
    }
    return GmailReply(status: reply.status, body: reply.body)
  }
}

extension AppleDrafts: SMTPDelivery {
  func carries(_ address: String) -> Bool { DraftAccess.carries(address) }

  func imap(_ mailbox: DeliveryMailbox) throws -> any IMAPTransport {
    try AppleMailbox(
      access.imap(connection: mailbox.connection.rawValue, generation: mailbox.generation))
  }

  func smtp(
    _ message: FrozenMessage, recipients: [String], from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission {
    await submission {
      do {
        try await access.smtp(
          segments(message), recipients: recipients, connection: mailbox.connection.rawValue,
          generation: mailbox.generation, permitted: permitted)
        return (200, "")
      } catch DraftAccess.Refusal.rejected { return (400, "") }
    }
  }

  func append(
    _ message: FrozenMessage, folder: String, session: IMAPSession.ID,
    from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    try await access.append(
      segments(message), folder: folder, session: session.rawValue,
      connection: mailbox.connection.rawValue,
      generation: mailbox.generation, permitted: permitted)
  }
}
