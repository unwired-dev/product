public enum ProductProvider: String, Sendable { case apple, google }
public enum ConsentProvider: String, Sendable {
  case gmail
  case microsoft = "microsoft-graph"
}
public enum Removal: String, Sendable { case signOut, deletion, revoked }

public enum SessionFailure: String, Error {
  case unavailable, locked, offline, cancelled, declined, busy
  case imapRefused = "imap-refused"
  case imapInsecure = "imap-insecure"
  case smtpRefused = "smtp-refused"
  case smtpInsecure = "smtp-insecure"
  case invalidIdentity = "invalid-identity"
  case identityOwned = "identity-owned"
  case alreadyConnected = "already-connected"
  case staleAuthentication = "stale-authentication"
  case mailboxUnavailable = "gmail-unavailable"
  case revoked, deleted, removalRefused, deletionAborted, appleRequired, backupRequired
  case removalUnpublished = "removal-unpublished"
}

public struct SessionMailbox: Sendable, Equatable {
  public enum Access: Sendable { case unverified, authorizationRequired, cached, verified }
  public let id: MailboxScope.Connection.ID
  // IMAP has no interactive OAuth consent here.
  public let consent: ConsentProvider?
  public let access: Access
  /// The epoch it was connected with. A mailbox that is removed and connected again gets the same ID
  /// and another epoch. Private Sync can give the connection a newer one, which changes nothing here.
  public let epoch: String?

  public init(
    id: MailboxScope.Connection.ID, consent: ConsentProvider?, access: Access, epoch: String? = nil
  ) {
    self.id = id
    self.consent = consent
    self.access = access
    self.epoch = epoch
  }
}

/// A mailbox's removal that the person confirmed, saved with the loss of its messages. Until the
/// removal ends, the mailbox admits no message, and restoration finishes what was interrupted.
public struct ConfirmedRemoval: Codable, Sendable, Equatable {
  public let connection: MailboxScope.Connection.ID
  public let epoch: String?

  public init(connection: MailboxScope.Connection.ID, epoch: String?) {
    self.connection = connection
    self.epoch = epoch
  }

  /// False for the same mailbox when it was connected again since.
  public func names(_ mailbox: SessionMailbox) -> Bool {
    mailbox.id == connection && mailbox.epoch == epoch
  }
}

public struct AccountSession: Sendable, Equatable {
  public let account: MailboxScope.Account
  public let provider: ProductProvider
  public let providers: Set<ProductProvider>
  public let pendingDevice: Bool
  public let mailboxes: [SessionMailbox]
  public let lastMailboxRemoved: Bool
  /// Whether a removed mailbox is still connected or has mail on this device, or the other devices
  /// still list it.
  public let mailboxRemovalPending: Bool
  /// Whether this device could not check for a confirmed removal of one of its mailboxes.
  public let mailboxRemovalsUnread: Bool
  public let setupReason: String?

  public init(
    id: String, provider: ProductProvider, providers: Set<ProductProvider>,
    pendingDevice: Bool, mailboxes: [SessionMailbox], lastMailboxRemoved: Bool = false,
    mailboxRemovalPending: Bool = false, mailboxRemovalsUnread: Bool = false,
    setupReason: String?
  ) {
    account = .init(id: id)
    self.provider = provider
    self.providers = providers
    self.pendingDevice = pendingDevice
    self.mailboxes = mailboxes
    self.lastMailboxRemoved = lastMailboxRemoved
    self.mailboxRemovalPending = mailboxRemovalPending
    self.mailboxRemovalsUnread = mailboxRemovalsUnread
    self.setupReason = setupReason
  }
}

public enum SessionState: Sendable, Equatable {
  case signedOut(Removal?)
  case interrupted(ProductProvider)
  case account(AccountSession)
  case removing(Removal, acknowledged: Bool)
}

// Only the serialized coordinator uses this capability. Proofs and single-use tickets stay
// in custody across the steps of one command.
@MainActor public protocol SessionOperations: PrivateSyncOperations {
  func state() throws -> SessionState
  /// The confirmed removals that did not finish. `state` reports them as pending while their
  /// mailboxes are connected.
  var unfinishedRemovals: [ConfirmedRemoval] { get set }
  /// Whether the last attempt to read the confirmed removals failed.
  var removalsUnread: Bool { get set }
  func drafts(account: MailboxScope.Account) throws -> any DraftOperations
  /// The confirmed removals of the mailboxes still saved on a Pending Device, whose state lists none.
  /// `DraftFailure.invalid` means that their record is damaged.
  func pendingRemovals() async throws -> [ConfirmedRemoval]
  func checkRevocation() async throws
  func beginRestoration() async
  /// While `work` waits for other commands, none of them waits for a provider.
  func interruptingProviders<Value>(_ work: () async throws -> Value) async rethrows -> Value
  func beginCommand() throws
  func endCommand()
  func forgetAccess() throws
  func retryCleanup() async throws
  func authenticate(_ provider: ProductProvider, hint: Bool) async throws -> Bool
  func renewGoogle() async throws
  func checkApple() async throws
  func establish(replacing: Bool) async throws
  func switchIdentity() async throws
  func requestLink(_ other: ProductProvider) async throws -> Bool
  func completeLink() async throws
  /// Returns the connection that got the permission, and whether that covers sending.
  func consent(
    _ provider: ConsentProvider, connection: MailboxScope.Connection.ID?, suggest: Bool
  ) async throws -> (connection: MailboxScope.Connection.ID, sends: Bool)
  func verify(_ mailbox: SessionMailbox) async throws
  func mark(_ mailbox: SessionMailbox, offline: Bool) throws
  func pauseSetup(_ reason: String) throws
  /// Deletes the mailbox's credential and saved mail here, and records its removal for the other
  /// devices until a synchronization publishes it.
  /// `pending` finishes a confirmed removal on a Pending Device, which starts none.
  func removeMailbox(_ id: MailboxScope.Connection.ID, pending: Bool) async throws
  /// `unpublished`: the other devices do not know yet that a mailbox was removed here.
  func removalIdentity() throws -> (
    provider: ProductProvider, appleLinked: Bool, pending: Bool, unpublished: Bool
  )
  func prepareSignOut() async throws
  func renewMissingProof() async throws
  func beginRemoval(_ operation: Removal) async throws
  func unregister() async throws
  func deleteAccount() async throws
  func refusedDeletion(kept: Bool, needsApple: Bool) throws
  func purge(_ operation: Removal) async throws
}
