import AuthenticationServices
import Foundation
import MailDomain
import PrivateInbox

// Supply the initiating scene's window throughout a command, including both link prompts.
@MainActor public final class AppleSession: SessionOperations {
  let vault: SessionVault
  public var unfinishedRemovals = [ConfirmedRemoval]()
  public var removalsUnread = false

  public init(_ vault: SessionVault) { self.vault = vault }

  public enum StartupFailure: String, Error {
    case keychain, registration, storage, unexpected
  }

  public convenience init(
    window: @escaping @MainActor () -> ASPresentationAnchor?,
    signedOut: () -> Void = {},
    withdrawNotifications: @escaping @MainActor (MailboxScope.Connection.ID?) -> Void
  ) async throws {
    do {
      self.init(
        try await SessionVault.application(
          window: window, signedOut: signedOut,
          withdrawNotifications: { id in
            // Nil withdraws every notification, so an unusable ID must not become nil.
            guard let id else { return withdrawNotifications(nil) }
            if let connection = MailboxScope.Connection.ID(rawValue: id) {
              withdrawNotifications(connection)
            }
          }))
    } catch {
      switch error {
      case is SessionVault.OpeningError: throw StartupFailure.keychain
      case is RegistrationError: throw StartupFailure.registration
      case is PrivateInboxError, is CocoaError, is DecodingError: throw StartupFailure.storage
      default: throw StartupFailure.unexpected
      }
    }
  }

  public static var canSeparate: Bool { SessionVault.canSeparate }

  public static func useSeparateStorage() async throws {
    do { try await SessionVault.useSeparateStorage() } catch is SessionVault.OpeningError {
      throw StartupFailure.keychain
    } catch { throw StartupFailure.storage }
  }

  public static func handleRedirect(_ url: URL) -> Bool {
    SessionVault.handleGoogleRedirect(url)
  }

  // Never forward an SDK error, response body or transport URL to the engine.
  public static func sessionFailure(_ error: any Error) -> SessionFailure {
    switch error {
    case let failure as SessionFailure: failure
    case SessionVault.Refusal.stale: .staleAuthentication
    case SessionVault.Refusal.refused: .removalRefused
    case SessionVault.Refusal.appleRequired: .appleRequired
    case SessionVault.Refusal.aborted: .deletionAborted
    case let failure as RegistrationError:
      switch failure {
      case .cancelled: .cancelled
      case .declined: .declined
      case .gmailUnavailable: .mailboxUnavailable
      case .invalidIdentity: .invalidIdentity
      case .identityOwned: .identityOwned
      case .staleAuthentication: .staleAuthentication
      case .alreadyConnected: .alreadyConnected
      case .revoked: .revoked
      case .deleted: .deleted
      case .removalRefused: .removalRefused
      case .appleAuthorizationRequired: .appleRequired
      case .unavailable, .recoveryKeyMismatch, .enrollmentCodeInvalid, .enrollmentUnavailable,
        .pendingDeviceUnavailable:
        .unavailable
      }
    case let failure as ImapFailure:
      switch failure {
      case .authentication: .imapRefused
      case .insecure: .imapInsecure
      case .offline: .offline
      case .changed, .missing, .tooLarge, .unsupported, .rejected, .interrupted: .unavailable
      }
    case let failure as SmtpFailure:
      switch failure {
      case .authentication: .smtpRefused
      case .insecure: .smtpInsecure
      case .offline: .offline
      case .rejected: .unavailable
      }
    case PrivateInboxError.locked: .locked
    case is CancellationError, URLError.cancelled: .cancelled
    default: SessionVault.isOffline(error) ? .offline : .unavailable
    }
  }

  // The vault never stores an empty ID, so one is a broken record.
  static func connection(_ id: String) throws(SessionFailure) -> MailboxScope.Connection.ID {
    guard let id = MailboxScope.Connection.ID(rawValue: id) else { throw .unavailable }
    return id
  }

  func read<T>(_ work: () throws -> T) throws -> T {
    do { return try work() } catch { throw Self.sessionFailure(error) }
  }

  func run<T>(_ work: () async throws -> T) async throws -> T {
    do { return try await work() } catch SessionVault.WriteFailure.rotation {
      throw SyncFailure.rotationRequired
    } catch SessionVault.WriteFailure.upgrade {
      throw SyncFailure.upgradeRequired
    } catch SessionVault.WriteFailure.changed { throw SyncFailure.changed } catch SessionVault
      .WriteFailure.mismatch
    { throw SyncFailure.rejected } catch {
      throw Self.sessionFailure(error)
    }
  }

  private func product(_ provider: SignInProvider) -> ProductProvider {
    provider == .apple ? .apple : .google
  }

  public func state() throws -> SessionState {
    switch try read(vault.state) {
    case .absent: return .signedOut(nil)
    case .interrupted(let provider): return .interrupted(product(provider))
    case .removing(let operation, let acknowledged):
      guard let removal = Removal(rawValue: operation) else { throw SessionFailure.unavailable }
      return .removing(removal, acknowledged: acknowledged)
    case .account(let value):
      // A Pending Device lists no mailboxes, but can still have removals to finish.
      let mailboxes = try value.mailboxes.map { mailbox in
        let access: SessionMailbox.Access
        if mailbox.authorizationNeeded {
          access = .authorizationRequired
        } else if mailbox.verified {
          access = .verified
        } else if mailbox.cached {
          access = .cached
        } else {
          access = .unverified
        }
        return SessionMailbox(
          id: try Self.connection(mailbox.id),
          consent: ConsentProvider(rawValue: mailbox.provider.rawValue), access: access,
          epoch: mailbox.epoch)
      }
      return .account(
        AccountSession(
          id: value.id, provider: product(value.provider),
          providers: Set(value.providers.map(product)), pendingDevice: value.pending,
          mailboxes: mailboxes, lastMailboxRemoved: value.lastMailboxRemoved,
          mailboxRemovalPending: value.mailboxRemovalPending
            || unfinishedRemovals.contains {
              value.pending || mailboxes.contains(where: $0.names)
            },
          mailboxRemovalsUnread: removalsUnread && (value.pending || !mailboxes.isEmpty),
          setupReason: value.setupReason))
    }
  }

  public func beginRestoration() async { await vault.beginRestoration() }
  public func interruptingProviders<Value>(_ work: () async throws -> Value) async rethrows -> Value
  {
    try await vault.interruptingProviders(work)
  }
  public func beginCommand() throws {
    do { try vault.beginCommand() } catch { throw SessionFailure.busy }
  }
  public func endCommand() { vault.endCommand() }
  public func checkRevocation() async throws { try await run(vault.checkRevocation) }
  public func forgetAccess() throws { try read(vault.forgetAccess) }
  public func retryCleanup() async throws { try await run(vault.retryCleanup) }

  public func authenticate(_ provider: ProductProvider, hint: Bool) async throws -> Bool {
    try await run {
      try await vault.authenticate(provider == .apple ? .apple : .google, hint: hint)
    }
  }

  public func renewGoogle() async throws { try await run(vault.renewGoogle) }
  public func checkApple() async throws { try await run(vault.checkApple) }
  public func establish(replacing: Bool) async throws {
    try await run { try await vault.establish(replacing: replacing) }
  }
  public func switchIdentity() async throws { try await run(vault.switchIdentity) }
  public func requestLink(_ other: ProductProvider) async throws -> Bool {
    try await run { try await vault.requestLink(other == .apple ? .apple : .google) }
  }
  public func completeLink() async throws { try await run(vault.completeLink) }

  public func consent(
    _ provider: ConsentProvider, connection: MailboxScope.Connection.ID?, suggest: Bool
  ) async throws -> (connection: MailboxScope.Connection.ID, sends: Bool) {
    let granted = try await run {
      try await vault.consent(
        provider == .gmail ? .gmail : .microsoftGraph,
        connection: connection?.rawValue, suggest: suggest)
    }
    guard let id = MailboxScope.Connection.ID(rawValue: granted.connection) else {
      throw SessionFailure.unavailable
    }
    return (id, granted.sends)
  }
  public func verify(_ mailbox: SessionMailbox) async throws {
    try await run {
      try await vault.verify(mailbox.id.rawValue, bounded: mailbox.access != .unverified)
    }
  }
  public func mark(_ mailbox: SessionMailbox, offline: Bool) throws {
    try read {
      try vault.mark(
        mailbox.id.rawValue, cached: offline && mailbox.access != .authorizationRequired,
        refused: !offline)
    }
  }
  public func pauseSetup(_ reason: String) throws { try read { try vault.pauseSetup(reason) } }
  public func removeMailbox(_ id: MailboxScope.Connection.ID, pending: Bool) async throws {
    try await run { try await vault.removeMailbox(id.rawValue, pending: pending) }
  }

  public func removalIdentity() throws -> (
    provider: ProductProvider, appleLinked: Bool, pending: Bool, unpublished: Bool
  ) {
    let (provider, linked, pending, unpublished) = try read(vault.removalIdentity)
    return (product(provider), linked, pending, unpublished)
  }

  public func prepareSignOut() async throws {
    guard try await run(vault.prepareSignOut) else { throw SessionFailure.backupRequired }
  }

  public func renewMissingProof() async throws { try await run(vault.renewMissingProof) }
  public func beginRemoval(_ operation: Removal) async throws {
    try await run { try await vault.beginRemoval(deleting: operation == .deletion) }
  }
  public func unregister() async throws { try await run(vault.unregister) }
  public func deleteAccount() async throws { try await run(vault.deleteAccount) }
  public func refusedDeletion(kept: Bool, needsApple: Bool) throws {
    try read { try vault.refusedDeletion(kept: kept, needsApple: needsApple) }
  }
  public func purge(_ operation: Removal) async throws {
    let notice =
      switch operation {
      case .deletion: "deleted"
      case .signOut: "signed-out"
      case .revoked: "revoked"
      }
    try await run { try await vault.purge(notice: notice) }
  }
}

extension AppleSession {
  /// Fills in a manual form from the servers its address's domain publishes.
  public static func discover(_ form: IMAPForm) async -> IMAPForm {
    guard let domain = form.lookup,
      let found = await SessionVault.discoverIMAP(domain: domain)
    else { return form }
    var result = form
    result.discovered(
      domain, host: found.host, port: found.port, smtpHost: found.smtpHost,
      smtpPort: found.smtpPort, implicitTLS: found.implicitTLS)
    return result
  }

  public static func imapLogin(_ setup: IMAPSetup, password: String, smtpPassword: String? = nil)
    -> IMAPLogin
  {
    IMAPLogin(setup) { operations, account, username in
      guard let session = operations as? AppleSession else { throw SessionFailure.unavailable }
      try await session.run {
        try await session.vault.connectIMAP(
          account: account.id, address: setup.address, host: setup.host,
          port: setup.port, username: username, password: password, smtpHost: setup.smtpHost,
          smtpPort: setup.smtpPort, startTLS: setup.startTLS, smtpUsername: setup.smtpUsername,
          smtpPassword: smtpPassword)
      }
    }
  }

  /// Nil for a mailbox that was removed or has no Profile, or one saved before SMTP, which needs its
  /// full setup.
  public func imapRepair(_ connection: MailboxScope.Connection.ID) throws -> IMAPRepair? {
    // First, because a removed mailbox's Profile cannot be read.
    guard let servers = try read({ try vault.imapServers(connection.rawValue) }),
      let profile = try assignedProfile(connection)
    else { return nil }
    return IMAPRepair(
      id: connection, epoch: servers.epoch, profile: profile,
      setup: IMAPSetup(
        address: servers.address, host: servers.host, port: servers.port,
        username: servers.username, smtpHost: servers.smtpHost, smtpPort: servers.smtpPort,
        startTLS: servers.startTLS, smtpUsername: servers.smtpUsername),
      separateSMTPPassword: servers.separateSMTPPassword)
  }

  /// An empty SMTP password is the same as the incoming one.
  public static func imapLogin(_ repair: IMAPRepair, password: String, smtpPassword: String = "")
    -> IMAPLogin
  {
    IMAPLogin(repair.setup, repairs: repair.id) { operations, account, _ in
      guard let session = operations as? AppleSession else { throw SessionFailure.unavailable }
      // The command that runs this holds the installation gate, so the servers cannot change after
      // this check. The password may only go to those the person saw.
      guard try session.imapRepair(repair.id) == repair else { throw SessionFailure.unavailable }
      let shared = repair.separateSMTPPassword ? password : nil
      try await session.run {
        try await session.vault.repairIMAP(
          account: account.id, connection: repair.id.rawValue, profile: repair.profile,
          password: password, smtpPassword: smtpPassword.isEmpty ? shared : smtpPassword)
      }
    }
  }
}
