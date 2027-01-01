import Foundation

// A single owner of the saved registration and the transient proof for this command.
// No provider subjects, link tickets or credential-bearing envelopes cross this boundary.
@MainActor public final class SessionVault {
  public struct Mailbox {
    public let id: String
    public let provider: MailProvider
    public let authorizationNeeded: Bool
    public let verified: Bool
    public let cached: Bool
    /// A new one for each connection, also when the same mailbox is connected again. It stays when
    /// synchronization gives the connection another epoch.
    public let epoch: String
  }

  public struct Account {
    public let id: String
    public let provider: SignInProvider
    public let providers: [SignInProvider]
    public let pending: Bool
    public let mailboxes: [Mailbox]
    public let lastMailboxRemoved: Bool
    public let mailboxRemovalPending: Bool
    public let setupReason: String?
  }

  public enum State {
    case absent
    case interrupted(SignInProvider)
    case account(Account)
    case removing(operation: String, acknowledged: Bool)
  }

  let store: RegistrationStore
  let gate = RegistrationOperationGate()
  /// How long Google's renewal, or the server of a mailbox that already opens here, may keep other
  /// work waiting.
  var verificationLimit = Duration.seconds(10)
  var link: (ticket: String, provider: SignInProvider, account: String)?

  init(_ store: RegistrationStore) {
    self.store = store
    store.gate = gate
  }

  /// The mail servers a domain's SRV records name.
  public static func discoverIMAP(domain: String) async -> (
    host: String, port: Int, smtpHost: String, smtpPort: Int, implicitTLS: Bool
  )? {
    guard let found = await MailServiceDiscovery.servers(domain: domain) else { return nil }
    return (found.imap.host, found.imap.port, found.smtp.host, found.smtp.port, found.implicitTLS)
  }

  public static func failureCode(_ error: any Error) -> String {
    if error is CancellationError || (error as? URLError)?.code == .cancelled { return "cancelled" }
    return RegistrationStore.rejectionCode(error)
  }

  /// Whether a known transport failure kept the request from its provider.
  public static func isOffline(_ error: any Error) -> Bool {
    RegistrationStore.transientMailboxFailure(error)
  }

  // Waits first for Keychain reads queued at unlock, so restoration reads none on the main actor.
  public func beginRestoration() async {
    await DeviceKeychain.Items.settle()
    await gate.acquire()
  }

  /// A mailbox's removal waits in `work`, and no provider holds it up.
  public func interruptingProviders<Value>(_ work: () async throws -> Value) async rethrows -> Value
  {
    try await gate.interruptingProviders(work)
  }

  public func beginCommand() throws {
    guard gate.tryAcquire() else { throw RegistrationError.unavailable }
  }

  public func endCommand() {
    store.identity = nil
    store.mailboxAuthorization = nil
    link = nil
    gate.release()
  }

  public func drafts(account: String) throws -> DraftAccess {
    try DraftAccess(store: store, gate: gate, account: account)
  }

  /// The confirmed removals of the mailboxes still saved on a Pending Device, which may not open its
  /// Drafts, so nothing else of their record leaves the vault. Call it inside a command.
  public func pendingRemovals() async throws -> [(connection: String, epoch: String)] {
    struct Record: Decodable {
      struct Removal: Decodable {
        let connection: String
        let epoch: String?
      }
      let version: Int
      let mailboxRemovals: [Removal]?
    }
    guard store.mailCache != nil, try store.saved().product?.pending == true else { return [] }
    let (_, removals) = try await store.draftWork(pending: true) { cache, owner in
      guard let document = try cache.openDraftDocument(owner: owner).document else {
        return [(String, String?)]()
      }
      // What is stored is intact, so a later version may read it.
      guard let record = try? JSONDecoder().decode(Record.self, from: Data(document.utf8)),
        record.version == 1
      else { throw PrivateInboxError.unavailable }
      return (record.mailboxRemovals ?? []).map { ($0.connection, $0.epoch) }
    }
    return try store.saved().connections.map { ($0.id, $0.firstEpoch) }.filter { saved in
      removals.contains { $0.0 == saved.0 && $0.1 == saved.1 }
    }
  }

  public func downloads(account: String, clearing confirmed: PrivateInboxStore.Downloads? = nil)
    async throws -> PrivateInboxStore.Downloads
  {
    try await gate.perform {
      let saved = try store.saved()
      guard saved.product?.productAccountId == account else {
        throw PrivateInboxError.mailboxInvalidated
      }
      let identities = saved.connections.reduce(
        into: [String: (address: String, subject: String)]()
      ) {
        $0[$1.id] = ($1.receipt.address, $1.receipt.subject)
      }
      let generations = Dictionary(
        uniqueKeysWithValues: identities.keys.map { ($0, store.mailboxGeneration($0)) })
      let presented = store.presentedAttachments
      return try await store.draftWork { cache, owner in
        guard owner == account else { throw PrivateInboxError.mailboxInvalidated }
        try Task.checkCancellation()
        return try cache.downloads(
          owner: owner, connections: identities, generations: generations,
          presented: presented, clearing: confirmed)
      }.1
    }
  }

  public func mailbox(account: String, connection: String, profile: String?) throws
    -> GmailMailboxAccess
  {
    guard let provider = try store.load()?.connection(connection)?.receipt.mailProvider else {
      throw PrivateInboxError.mailboxInvalidated
    }
    let access = try GmailMailboxAccess(
      store: store, gate: gate, account: account, connection: connection,
      provider: provider)
    guard access.profile == profile else { throw PrivateInboxError.mailboxInvalidated }
    return access
  }

  public func imapMailbox(account: String, connection: String, profile: String) throws
    -> IMAPMailboxAccess
  {
    let access = try IMAPMailboxAccess(
      store: store, gate: gate, account: account, connection: connection)
    guard access.profile == profile else { throw PrivateInboxError.mailboxInvalidated }
    return access
  }

  public func state() throws -> State {
    if let failure = store.pushRegistrationFailure { throw failure }
    guard let saved = try store.load() else { return .absent }
    if let removal = saved.accountRemoval {
      return .removing(operation: removal.operation.rawValue, acknowledged: removal.acknowledged)
    }
    guard let product = saved.product else { return .interrupted(saved.provider) }
    return .account(
      Account(
        id: product.productAccountId, provider: saved.provider,
        providers: product.signInProviders ?? [saved.provider], pending: product.pending == true,
        mailboxes: product.pending == true
          ? []
          : saved.connections.map {
            Mailbox(
              id: $0.id, provider: $0.receipt.mailProvider,
              authorizationNeeded: $0.authorizationNeeded == true,
              verified: store.verifiedMailboxes.contains($0.id),
              cached: store.cacheOnlyMailboxes.contains($0.id),
              epoch: $0.firstEpoch)
          },
        // The first grant creates the list. Removing its last connection persists an empty list.
        lastMailboxRemoved: saved.mailboxes?.isEmpty == true,
        // The server can still hold the push registration of a removed mailbox.
        mailboxRemovalPending: saved.mailboxRemovalPending
          || saved.pushRouteRemovals?.isEmpty == false,
        setupReason: saved.mailboxSetupReason)
    )
  }

  public func checkRevocation() async throws {
    if let product = try store.load()?.product, product.pending != true {
      try await store.requireNotRevoked(product)
    }
  }

  public func forgetAccess() throws {
    store.forgetMailboxAccess()
    guard let saved = try store.load() else { return }
    if saved.accountRemoval != nil {
      try store.endSession()
    } else if saved.product == nil {
      // An interrupted sign-in owns no notifications, even if a credential was saved.
      store.withdrawNotifications(nil)
    }
  }

  public func retryCleanup() async throws { try await store.retryMailboxCleanup() }

  public func authenticate(_ provider: SignInProvider, hint: Bool) async throws -> Bool {
    try Task.checkCancellation()
    _ = try await store.signInIdentity(provider, hint: hint)
    try Task.checkCancellation()
    guard let identity = store.identity else { throw RegistrationError.invalidIdentity }
    return try store.opens(store.load(), identity)
  }

  public func renewGoogle() async throws {
    _ = try await gate.answering(until: .now + verificationLimit) {
      try await store.renewIdentity()
    }
    try Task.checkCancellation()
    guard let identity = store.identity, try store.opens(store.load(), identity) else {
      throw RegistrationError.invalidIdentity
    }
  }

  public func checkApple() async throws {
    guard try await store.appleCredentialState() == "authorized" else {
      throw RegistrationError.unavailable
    }
  }

  public func establish(replacing: Bool) async throws {
    try store.saveIdentity(replacing: replacing)
    try await store.connectIdentity(.establish)
  }

  public func switchIdentity() async throws { try await store.connectIdentity(.switch) }

  private func verifyGrant(_ provider: MailProvider) async throws {
    guard let scopes = store.mailboxAuthorization?.grant.scopes else {
      throw RegistrationError.unavailable
    }
    switch provider {
    case .gmail:
      guard
        scopes.contains(RegistrationStore.gmailScope) || scopes.contains("https://mail.google.com/")
      else { throw RegistrationError.declined }
    case .microsoftGraph:
      guard Self.grants("mail.read", in: scopes) || Self.grants("mail.readwrite", in: scopes)
      else { throw RegistrationError.declined }
    case .imap: throw RegistrationError.unavailable
    }
    _ = try await store.verifyMailbox()
    try Task.checkCancellation()
  }

  // Microsoft may name a scope in full.
  private static func grants(_ scope: String, in scopes: Set<String>) -> Bool {
    scopes.contains {
      [scope, "https://graph.microsoft.com/" + scope].contains($0.lowercased())
    }
  }

  /// Returns the connection that got the permission, and whether that covers sending.
  public func consent(_ provider: MailProvider, connection: String?, suggest: Bool) async throws
    -> (connection: String, sends: Bool)
  {
    let saved = try store.saved()
    guard saved.product != nil, saved.product?.pending != true, saved.accountRemoval == nil,
      connection == nil || connection.flatMap(saved.connection)?.receipt.mailProvider == provider
    else { throw RegistrationError.unavailable }
    try Task.checkCancellation()
    _ = try await store.signInMailbox(connection, suggest: suggest, provider: provider)
    try Task.checkCancellation()
    try await verifyGrant(provider)
    guard let authorization = store.mailboxAuthorization, let receipt = authorization.receipt
    else { throw RegistrationError.unavailable }
    let authorized = MailboxConnection.id(receipt)
    if let connection, authorized != connection { throw RegistrationError.gmailUnavailable }
    try await retryCleanup()
    try Task.checkCancellation()
    try store.storeMailbox()
    // Gmail's one scope covers sending.
    return (
      authorized, provider == .gmail || Self.grants("mail.send", in: authorization.grant.scopes)
    )
  }

  /// Holds the gate that opening any mailbox and removing a device need. A `bounded` verification
  /// that takes too long counts as offline, so its mailbox stays open until the next attempt.
  public func verify(_ id: String, bounded: Bool = false) async throws {
    guard bounded else { return try await confirm(id) }
    try await gate.answering(until: .now + verificationLimit) { try await confirm(id) }
  }

  private func confirm(_ id: String) async throws {
    try Task.checkCancellation()
    guard let connection = try store.saved().connection(id) else {
      throw RegistrationError.unavailable
    }
    if connection.receipt.mailProvider == .imap { return try await store.verifyImap(id) }
    _ = try await store.refreshMailbox(id)
    try await verifyGrant(connection.receipt.mailProvider)
    try store.confirmMailbox(id)
  }

  public func mark(_ id: String, cached: Bool, refused: Bool) throws {
    try store.markMailbox(id, access: refused ? "authorization" : cached ? "cached" : "unverified")
  }

  public func pauseSetup(_ reason: String) throws { try store.recordMailboxSetup(reason) }
}

extension SessionVault {
  // SessionCoordinator holds the installation gate for both logins. Adding a
  // mailbox must not replace an existing connection or silently repair it.
  public func connectIMAP(
    account: String, address: String, host: String, port: Int, username: String,
    password: String, smtpHost: String, smtpPort: Int, startTLS: Bool, smtpUsername: String,
    smtpPassword: String?
  ) async throws {
    let saved = try store.saved()
    let incoming = try ImapAccount(host: host, port: port, username: username)
    let outgoing = try SmtpAccount(
      host: smtpHost, port: smtpPort, startTLS: startTLS, username: smtpUsername)
    let receipt = GmailRegistrationReceipt(
      subject: incoming.subject, address: address, provider: .imap)
    guard let product = saved.product, product.productAccountId == account, product.pending != true,
      saved.accountRemoval == nil
    else { throw RegistrationError.unavailable }
    guard saved.connection(MailboxConnection.id(receipt)) == nil else {
      throw RegistrationError.alreadyConnected
    }
    try await store.requireTrustedDevice(product)
    try Task.checkCancellation()
    _ = try await store.connectImap(
      address: address, account: incoming, password: password,
      smtp: outgoing, smtpPassword: smtpPassword)
  }

  public struct IMAPServers {
    public let address, host, username, smtpHost, smtpUsername: String
    public let port, smtpPort: Int
    public let startTLS, separateSMTPPassword: Bool
    public let epoch: String?
  }

  /// The servers `repairIMAP` signs in to. Nil for a mailbox it cannot repair.
  public func imapServers(_ connection: String) throws -> IMAPServers? {
    guard let mailbox = try store.saved().connection(connection), let imap = mailbox.imap,
      let smtp = mailbox.smtp
    else { return nil }
    return IMAPServers(
      address: mailbox.receipt.address, host: imap.host, username: imap.username,
      smtpHost: smtp.host, smtpUsername: smtp.username, port: imap.port, smtpPort: smtp.port,
      startTLS: smtp.startTLS, separateSMTPPassword: mailbox.smtpCredential != nil,
      epoch: mailbox.epoch)
  }

  // SessionCoordinator holds the installation gate here too. A password repair can renew
  // only this connection's already reviewed endpoints. Legacy receive-only accounts still
  // need full endpoint setup.
  public func repairIMAP(
    account: String, connection: String, profile: String,
    password: String, smtpPassword: String?
  ) async throws {
    let saved = try store.saved()
    guard let product = saved.product, product.productAccountId == account,
      product.pending != true,
      saved.accountRemoval == nil, let mailbox = saved.connection(connection),
      mailbox.receipt.mailProvider == .imap, let imap = mailbox.imap, let smtp = mailbox.smtp,
      try store.profile(of: mailbox, saved: saved) == profile,
      mailbox.smtpCredential == nil || smtpPassword != nil
    else { throw PrivateInboxError.mailboxInvalidated }
    try await store.requireTrustedDevice(product)
    try Task.checkCancellation()
    _ = try await store.connectImap(
      address: mailbox.receipt.address, account: imap, password: password,
      smtp: smtp, smtpPassword: smtpPassword)
  }
}
