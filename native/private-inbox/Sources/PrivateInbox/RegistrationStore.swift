import CryptoKit
import Foundation

#if os(iOS)
  import UIKit
#endif

public enum RegistrationError: Error {
  case cancelled, declined, gmailUnavailable, invalidIdentity, unavailable
  // Linking: the identity belongs to another Product Account, or a sign-in is no longer recent.
  case identityOwned, staleAuthentication
  // The mailbox is already connected; only a password repair may change it.
  case alreadyConnected
  // The entry does not match the end of the Recovery Key shown for setup.
  case recoveryKeyMismatch
  // Enrollment: a mistyped approval code, or a request that can no longer be approved.
  case enrollmentCodeInvalid, enrollmentUnavailable
  // Another Trusted Device removed this one; its identifier stays refused.
  case revoked
  // This Pending Device's record ended, for example with its Enrollment Code; signing in renews it.
  case pendingDeviceUnavailable
  // The Product Account was deleted, from this device or another.
  case deleted
  // Convex refused a deletion before fencing anything: a malformed request or a device proof for
  // another account. Apple authorization is required because Sign in with Apple opens the account.
  case removalRefused, appleAuthorizationRequired

  // This device's access to the Product Account has ended; it keeps none of its data.
  var endsAccess: Bool { self == .revoked || self == .deleted }
}

extension RegistrationError {
  var code: String {
    switch self {
    case .cancelled: "cancelled"
    case .declined: "declined"
    case .gmailUnavailable: "gmail-unavailable"
    case .invalidIdentity: "invalid-identity"
    case .unavailable: "unavailable"
    case .identityOwned: "identity-owned"
    case .alreadyConnected: "already-connected"
    case .staleAuthentication: "stale-authentication"
    case .recoveryKeyMismatch: "recovery-key-mismatch"
    case .enrollmentCodeInvalid: "enrollment-code-invalid"
    case .enrollmentUnavailable: "enrollment-unavailable"
    case .revoked: "revoked"
    case .pendingDeviceUnavailable: "unavailable"
    case .deleted: "deleted"
    case .removalRefused, .appleAuthorizationRequired: "removal-refused"
    }
  }
}

extension RegistrationStore {
  // The fixed code a vault operation rejects with. A known transport failure is `offline`, which
  // lets the flow open the last verified saved Inbox; it reaches hosts as `unavailable`.
  static func rejectionCode(_ error: any Error) -> String {
    if let error = error as? RegistrationError { return error.code }
    if (error as? PrivateInboxError) == .locked { return "locked" }
    if let error = error as? ImapFailure { return error.code }
    if let error = error as? SmtpFailure { return error.code }
    return transientMailboxFailure(error) ? "offline" : "unavailable"
  }
}

extension ImapFailure {
  var code: String {
    switch self {
    case .authentication: "imap-refused"
    case .offline: "offline"
    case .insecure: "imap-insecure"
    case .changed: "imap-changed"
    case .missing: "imap-missing"
    case .tooLarge: "too-large"
    case .unsupported: "imap-unsupported"
    case .rejected: "imap-rejected"
    case .interrupted: "imap-interrupted"
    }
  }
}

public enum SignInProvider: String, Codable, Sendable {
  case google, apple
}

struct GoogleRegistrationIdentity {
  let subject: String
  let credential: Data
  let idToken: String
  let accessToken: String
  let scopes: Set<String>
  let tokenExpiresAt: Double

  var access: GoogleAccess { GoogleAccess(subject: subject, accessToken: accessToken) }
  var productIdentity: ProductSignInIdentity {
    ProductSignInIdentity(
      provider: .google, subject: subject, idToken: idToken,
      credential: credential, contactEmail: nil, tokenExpiresAt: tokenExpiresAt)
  }
}

// What a Gmail or Calendar request sends. The request can outlive the connection, or the account, so
// it never holds the archived credential.
struct GoogleAccess {
  let subject: String
  let accessToken: String
}

struct AppleRegistrationIdentity {
  let subject: String
  let idToken: String
  // Possibly a private relay address; display and contact information only.
  let email: String?
  // Single-use proof Convex exchanges and revokes when the Product Account is deleted.
  var authorizationCode: String?
  var tokenExpiresAt: Double?
}

enum AppleCredentialState {
  case authorized, revoked, unavailable
}

// The verified Product Sign-In presented to the backend.
struct ProductSignInIdentity {
  let provider: SignInProvider
  let subject: String
  let idToken: String
  let credential: Data
  let contactEmail: String?
  // Sign in with Apple only: lets Convex revoke this authorization when deleting the account.
  var authorizationCode: String?
  var tokenExpiresAt: Double?
}

// The Mail Provider a Mailbox Connection reads, named as TypeScript and Product Sync name it.
public enum MailProvider: String, Codable, Sendable {
  case gmail
  case microsoftGraph = "microsoft-graph"
  case imap
}

// A verified mailbox: its provider account and address. Receipts written before Microsoft mail
// carry no provider and are Gmail.
struct GmailRegistrationReceipt: Codable {
  let subject: String
  let address: String
  var provider: MailProvider?

  var mailProvider: MailProvider { provider ?? .gmail }
  // The provider account, unique across providers; Product Sync names the descriptor by it.
  var account: String { mailProvider.rawValue + ":" + subject }
}

struct ProductRegistrationReceipt: Codable {
  let productAccountId: String
  // While `pending`, these identify this device's Pending Device record and its credential, which
  // carries over when a Trusted Device approves it or the Recovery Key unlocks it.
  let trustedDeviceId: String
  let trustedDeviceCredential: String
  // A Pending Device has no Product Account operations beyond its own admission and removal.
  var pending: Bool?
  // Every Sign-In Provider that opens the Product Account; absent in records before linking.
  var signInProviders: [SignInProvider]?
  // As reported by the latest connect; absent means unknown, which never permits creating keys
  // and reports setup as pending until the next connect.
  var productSyncMaterialInitialized: Bool?
}

// Convex's reply to productAccount:connect. A device the account has not admitted connects as a
// Pending Device.
struct ConnectReply: Decodable {
  let productAccountId: String
  let trustedDeviceId: String?
  let trustedDeviceCredential: String?
  let pendingDeviceId: String?
  let pendingDeviceCredential: String?
  let signInProviders: [SignInProvider]?
  let productSyncMaterialInitialized: Bool?
}

extension ProductRegistrationReceipt {
  // What a connect presents: a reconnect sends its existing credential and never creates or
  // reaches another Product Account.
  static func connectArguments(
    deviceIdentifier: String, platform: String, previous: ProductRegistrationReceipt?
  ) -> [String: Any] {
    var args: [String: Any] = [
      "deviceIdentifier": deviceIdentifier, "platform": platform,
      "supportsDeviceCredentials": true,
    ]
    if let previous {
      args[previous.pending == true ? "pendingDeviceCredential" : "trustedDeviceCredential"] =
        previous.trustedDeviceCredential
      args["expectedProductAccountId"] = previous.productAccountId
    }
    return args
  }

  // The receipt the reply issues: only for a Product Account, a device and a well-formed credential.
  init(connected reply: ConnectReply) throws {
    guard
      (reply.trustedDeviceId == nil) != (reply.pendingDeviceId == nil),
      (reply.trustedDeviceId == nil) == (reply.trustedDeviceCredential == nil),
      (reply.pendingDeviceId == nil) == (reply.pendingDeviceCredential == nil),
      let deviceId = reply.trustedDeviceId ?? reply.pendingDeviceId,
      let credential = reply.trustedDeviceCredential ?? reply.pendingDeviceCredential,
      !reply.productAccountId.isEmpty, !deviceId.isEmpty,
      credential.utf8.count == 64,
      credential.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    else { throw RegistrationError.unavailable }
    self.init(
      productAccountId: reply.productAccountId, trustedDeviceId: deviceId,
      trustedDeviceCredential: credential, pending: reply.pendingDeviceId != nil ? true : nil,
      signInProviders: reply.signInProviders,
      productSyncMaterialInitialized: reply.productSyncMaterialInitialized)
  }
}

@MainActor protocol GoogleRegistrationProvider {
  // An interactive sign-in; `mail` asks for Gmail and `settings` also for its settings scope.
  func signIn(mail: Bool, hint: String?, settings: Bool) async throws -> GoogleRegistrationIdentity
  // An interactive sign-in that asks only for reading calendars and adding events to them.
  func signInCalendar(hint: String?) async throws -> GoogleRegistrationIdentity
  func refresh(_ credential: Data) async throws -> GoogleRegistrationIdentity
  func verifyGmail(_ access: GoogleAccess) async throws -> GmailRegistrationReceipt
  // One Gmail API request with this access token: a read, or a `method` request with
  // a body of `contentType`. HTTP failures are returned, not thrown.
  func gmail(
    _ access: GoogleAccess, url: URL, body: Data?, contentType: String,
    method: String
  ) async throws -> (Int, Data)
}

extension GoogleRegistrationProvider {
  // A read, or a POST of a body of `contentType`.
  func gmail(
    _ access: GoogleAccess, url: URL, body: Data?, contentType: String
  ) async throws -> (Int, Data) {
    try await gmail(access, url: url, body: body, contentType: contentType, method: "POST")
  }

  // A read, or a JSON POST with a body.
  func gmail(_ access: GoogleAccess, url: URL, body: Data?) async throws -> (
    Int, Data
  ) {
    try await gmail(access, url: url, body: body, contentType: "application/json")
  }
}

// A mailbox authorization from its provider, waiting for a connection to store it.
enum MailboxGrant {
  case google(GoogleRegistrationIdentity)
  case microsoft(MicrosoftMailIdentity)

  var credential: Data {
    switch self {
    case .google(let identity): identity.credential
    case .microsoft(let identity): identity.credential
    }
  }
  var scopes: Set<String> {
    switch self {
    case .google(let identity): identity.scopes
    case .microsoft(let identity): identity.scopes
    }
  }
  var readsMail: Bool {
    switch self {
    case .google:
      scopes.contains(RegistrationStore.gmailScope) || scopes.contains("https://mail.google.com/")
    case .microsoft: grants("mail.read") || grants("mail.readwrite")
    }
  }

  // Microsoft may name a scope in full.
  func grants(_ scope: String) -> Bool {
    scopes.contains { [scope, "https://graph.microsoft.com/" + scope].contains($0.lowercased()) }
  }
}

@MainActor protocol AppleRegistrationProvider {
  func signIn() async throws -> AppleRegistrationIdentity
  func credentialState(_ subject: String) async -> AppleCredentialState
}

struct SavedRegistration: Codable {
  var version = 1
  let deployment: String
  let clientID: String
  var deviceIdentifier: String
  // Records written before Apple sign-in carry no provider and are Google.
  var signInProvider: SignInProvider?
  var subject: String
  // Apple has no native refresh credential, so its identity keeps empty data.
  var identityCredential: Data
  var contactEmail: String?
  var product: ProductRegistrationReceipt?
  // Profile metadata survives replacement of the key-ring vault during authorized re-enrollment.
  var profiles: Data?
  // Carry only the warning's opaque identifier while this account reenrolls.
  var supersededRemoval: String?
  // The single mailbox of records written before Mailbox Connections; read as one connection.
  var mailboxCredential: Data?
  var mailbox: GmailRegistrationReceipt?
  // Why the latest mailbox authorization ended without a usable mailbox.
  var mailboxSetupReason: String?
  var mailboxes: [MailboxConnection]?
  var mailboxRemovals: [MailboxRemoval]?
  // Cache cleanup survives interruption after the connection credential has been removed.
  var mailboxCacheRemovals: [String]?
  // The owner of the earlier root cache, retained until it is adopted or removed.
  var legacyMailboxConnection: String?
  var calendars: [CalendarGrant]?
  // Stored before remote removal; acknowledgement precedes every local cleanup step.
  var accountRemoval: AccountRemovalState?
  // The APNs registration the relay last accepted for this device.
  var pushDevice: PushDevice?
  // Relay routes of removed connections that could not be removed yet.
  var pushRouteRemovals: [String]?

  var provider: SignInProvider { signInProvider ?? .google }

  /// Whether a removed mailbox still has mail here, or is still listed for the other devices.
  var mailboxRemovalPending: Bool {
    !(mailboxRemovals ?? []).isEmpty || !(mailboxCacheRemovals ?? []).isEmpty
  }

  // In the order they were added, which the unified Inbox keeps.
  var connections: [MailboxConnection] {
    get {
      if let mailboxes { return mailboxes }
      guard let mailbox, let mailboxCredential else { return [] }
      // A legacy setup reason beside a saved mailbox meant its grant needed renewing.
      return [
        MailboxConnection(
          credential: mailboxCredential, receipt: mailbox,
          authorizationNeeded: mailboxSetupReason == nil ? nil : true)
      ]
    }
    set {
      if mailboxes == nil, let mailbox {
        legacyMailboxConnection = MailboxConnection.id(subject: mailbox.subject)
      }
      mailboxes = newValue
      mailbox = nil
      mailboxCredential = nil
    }
  }

  var legacyCacheConnection: String? {
    legacyMailboxConnection
      ?? (mailboxes == nil ? mailbox.map { MailboxConnection.id(subject: $0.subject) } : nil)
  }

  func connection(_ id: String) -> MailboxConnection? { connections.first { $0.id == id } }
  mutating func update(_ id: String, _ change: (inout MailboxConnection) -> Void) {
    var all = connections
    guard let index = all.firstIndex(where: { $0.id == id }) else { return }
    change(&all[index])
    connections = all
  }
  var usableConnections: [MailboxConnection] {
    connections.filter { $0.authorizationNeeded != true }
  }
}

// One Convex request: a query, mutation or action by function path, or an HTTP action by route.
struct BackendRequest {
  enum Endpoint: String { case query, mutation, action }
  let endpoint: Endpoint
  let path: String
  var args: [String: Any]
  // The Product Sign-In whose token authenticates it, when the call needs one.
  var identity: ProductSignInIdentity?
  // The receipt whose device proof `args` carries, when the call needs one.
  var product: ProductRegistrationReceipt?
}

// Credentialed backend requests carry Product Sign-In tokens, Trusted Device credentials, Recovery
// Key proofs and Apple authorization codes, so they keep nothing on disk, share no cookies, follow
// no redirect and refuse a reply larger than a Convex function result can be.
enum BackendHTTP {
  static let limit = 40 * 1024 * 1024

  static func configuration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return configuration
  }

  static let session = URLSession(configuration: configuration())

  static func send(_ request: URLRequest, session: URLSession = session) async throws -> (Int, Data)
  {
    try await BoundedResponse.data(for: request, session: session, limit: limit)
  }
}

// Sends a request and returns its HTTP status and body.
typealias BackendTransport = @MainActor (BackendRequest) async throws -> (Int, Data)

// The minimal native vault behind TypeScript's registration flow: the saved registration in the
// Keychain, provider SDK sign-ins and credentialed backend calls. TypeScript decides the flow and
// reads a projection without credentials, tokens or provider subjects; every change goes through an
// operation named by its purpose.
@MainActor final class RegistrationStore {
  nonisolated static let gmailScope = "https://www.googleapis.com/auth/gmail.modify"
  // Asked for only when the person edits Gmail's Out of Office (#3917).
  static let gmailSettingsScope = "https://www.googleapis.com/auth/gmail.settings.basic"
  // Asked for only by Connect Calendar, never with a mailbox.
  static let calendarScopes: Set = [
    "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
    "https://www.googleapis.com/auth/calendar.events",
  ]
  let keychain: DeviceKeychain
  let deployment: String
  let clientID: String
  let provider: any GoogleRegistrationProvider
  let apple: (any AppleRegistrationProvider)?
  // Absent where the host has no Microsoft client configured.
  let microsoft: (any MicrosoftMailProvider)?
  let imap: any ImapProvider
  let smtp: any SmtpProvider
  // Receives the device's previous receipt, whose Product Account a reconnect must reach.
  let connect:
    (ProductSignInIdentity, String, ProductRegistrationReceipt?) async throws ->
      ProductRegistrationReceipt
  let productSync: ProductSyncBackend?
  // Whether the account revoked this device, answered for its credential without a Product Sign-In.
  let deviceRevoked: ((ProductRegistrationReceipt) async throws -> Bool)?
  // The generic credentialed call TypeScript names; absent where a host has no backend.
  let transport: BackendTransport?
  // Each connection's encrypted cache; account removal and connection removal clear it.
  let mailCache: PrivateInboxStore?
  // Per connection, invalidates suspended mailbox work without treating concurrent token renewal
  // as a change of mailbox. Clearing it invalidates every connection's work.
  // Changing either closes the IMAP sessions they no longer authorize.
  var mailboxGenerations: [String: UUID] = [:] {
    didSet {
      closeStaleImapSessions()
      imapReplies = imapReplies.filter {
        mailboxGenerations[$0.key]?.uuidString == $0.value.generation
      }
    }
  }
  var imapReplies: [String: GmailMailboxAccess.MoveReply] = [:]
  // Connections whose Gmail access verified in this process, and those open from cache only.
  var verifiedMailboxes: Set<String> = [] { didSet { closeStaleImapSessions() } }
  // The challenge holds its own code. Only its most recent handle may verify.
  var aliasChallenges: [String: UUID] = [:]
  // Open IMAP sessions by their opaque handle, and the task closing abandoned ones.
  var imapHandles: [String: ImapHandle] = [:]
  var imapSessionLimits = ImapSessionLimits()
  var imapSweep: Task<Void, Never>?
  // Token callbacks must not restart watches between the shared flow's removal steps.
  var pushRoutingPaused = false
  // The digest of an unconfirmed Recovery Key that another device is known to have replaced, until
  // its deletion is saved. `loadVault` leaves that key out, so a failed deletion cannot offer it again.
  var replacedRecoveryKey: SHA256Digest?
  // A native callback purged custody; the shared flow still needs to present its removal notice.
  var pushRegistrationFailure: RegistrationError?
  // The device this process last learned was removed, or whose account was deleted, until another
  // is registered. A purge drops the access and the registration that would tell work already
  // under way.
  private(set) var removedDevice: String?
  // Windows that show mail without reading it again, and the device each belongs to.
  private var revocations = [UUID: (device: String, revoked: AsyncStream<Void>.Continuation)]()
  var accessHandles = [AccessHandle]()
  // The device whose registration this process last saved, if it saved one.
  private var registeredDevice: String?
  var cacheOnlyMailboxes: Set<String> = []
  // Microsoft connections that asked for the import grant this session.
  var importGrantRequests: Set<String> = []
  // The message each file came from, so storage can be counted by mailbox.
  var presentedAttachments: [String: String] = [:]
  // Only the current explicit consent can recreate a tombstone it encounters for the first time.
  var newlyAuthorizedMailboxes: Set<String> = []
  // The latest verified Product Sign-In in this process; Apple tokens cannot be renewed silently.
  var session: ProductSignInIdentity?
  // Convex refuses an expired token, which waits for the next sign-in and isn't a failure.
  var hasCurrentSession: Bool {
    guard let session else { return false }
    return session.tokenExpiresAt.map { $0 > Date().timeIntervalSince1970 } ?? true
  }
  // The latest Product Sign-In in this process, verified or not; the next step presents it.
  var identity: ProductSignInIdentity?
  // The latest mailbox authorization, and its verified receipt, until a connection stores it.
  var mailboxAuthorization: (grant: MailboxGrant, receipt: GmailRegistrationReceipt?)?
  // Wake hints waiting for JavaScript; removing a route drops its own.
  var stopErrorReporting: @MainActor () throws -> Void = {}
  // Records a local failure that no caller can return. It carries no error, so nothing can leak.
  var reportFailure: @MainActor () -> Void = {}
  // The platform host withdraws delivered mail alerts at every native cleanup entry point.
  var withdrawNotifications: @MainActor (String?) -> Void = { _ in }
  // Runs once a mailbox can have another Profile, before the requests that can follow that save.
  var profilesChanged: @MainActor () -> Void = {}
  // What was last saved of all that decides the Profile of a mailbox.
  private(set) var owners: (profiles: Data?, epochs: [String: String?]) = (nil, [:])
  var wakes = PushWakes.shared
  /// Serializes this store's operations, which a mailbox's removal can interrupt.
  var gate: RegistrationOperationGate?
  /// Ends a mailbox's wait for Gmail to stop watching it, which must not hold up its removal.
  var unwatchDeadline: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(5)) }
  /// The Google accounts with a stop that Gmail has not answered. It could end a newer watch.
  var stoppingWatches = [UUID: String]()
  /// The Google accounts with a stop that failed without an answer, and until when Gmail can still carry
  /// it out. The first watch after it sets that time.
  var unansweredStops = [String: Double]()
  // Rechecked after asynchronous credentials/trust work, immediately before provider handoff.
  var deliveryAllowed: @MainActor () -> Bool = {
    #if os(iOS)
      UIApplication.shared.applicationState == .active || DeliveryExecution.shared.held
    #else
      true
    #endif
  }

  init(
    keys: DeviceKeychain,
    profileNotificationKey: String = RegistrationStore.notificationProfilesOffKey,
    deployment: String, clientID: String,
    provider: any GoogleRegistrationProvider, apple: (any AppleRegistrationProvider)? = nil,
    microsoft: (any MicrosoftMailProvider)? = nil, imap: any ImapProvider = SwiftMailImap(),
    smtp: any SmtpProvider = SwiftMailSmtp(),
    productSync: ProductSyncBackend? = nil,
    deviceRevoked: ((ProductRegistrationReceipt) async throws -> Bool)? = nil,
    transport: BackendTransport? = nil, mailCache: PrivateInboxStore? = nil,
    connect:
      @escaping (ProductSignInIdentity, String, ProductRegistrationReceipt?) async throws ->
      ProductRegistrationReceipt
  ) {
    keychain = keys
    self.profileNotificationKey = profileNotificationKey
    self.deployment = deployment
    self.clientID = clientID
    self.provider = provider
    self.apple = apple
    self.microsoft = microsoft
    self.imap = imap
    self.smtp = smtp
    self.productSync = productSync
    self.deviceRevoked = deviceRevoked
    self.transport = transport
    self.mailCache = mailCache
    self.connect = connect
  }

  func load(requireCompatible: Bool = false) throws -> SavedRegistration? {
    try keys.use {
      try Self.load(
        keys: $0, deployment: deployment, clientID: clientID, requireCompatible: requireCompatible)
    }
  }

  nonisolated static func load(
    keys: DeviceKeychain, deployment: String, clientID: String, requireCompatible: Bool
  ) throws -> SavedRegistration? {
    guard let data = try keys.read("registration") else { return nil }
    let saved: SavedRegistration
    do { saved = try JSONDecoder().decode(SavedRegistration.self, from: data) } catch
      where requireCompatible
    {
      // Distinguish an unreadable registration from an unreadable mailbox header at startup.
      throw RegistrationError.unavailable
    }
    // Application startup must distinguish an incompatible receipt from a first sign-in.
    guard saved.version == 1, saved.deployment == deployment, saved.clientID == clientID else {
      if requireCompatible { throw RegistrationError.unavailable }
      return nil
    }
    return saved
  }

  func save(_ saved: SavedRegistration) throws {
    var saved = saved
    // Admission may be observed through a reconnect after a lost reply.
    // Save the warning before dropping its durable copy in registration.
    if let notice = saved.supersededRemoval, let product = saved.product, product.pending != true,
      var vault = try loadVault(product.productAccountId)
    {
      vault.supersededRemoval = notice
      try saveVault(vault)
      saved.supersededRemoval = nil
    }
    try keys.save(JSONEncoder().encode(saved), account: "registration")
    // Late work of the removed device must not close the windows of the one that replaced it.
    if let device = saved.product?.trustedDeviceId {
      registeredDevice = device
      if device != removedDevice { removedDevice = nil }
    }
    let epochs = Dictionary(saved.connections.map { ($0.id, $0.epoch) }) { $1 }
    if owners != (saved.profiles, epochs) {
      owners = (saved.profiles, epochs)
      profilesChanged()
    }
  }

  // Reads no registration, which a locked iPhone refuses. A device replaced since stays forgotten.
  func rememberRemoval(of device: String) {
    guard registeredDevice == nil || registeredDevice == device else { return }
    removedDevice = device
    loseAccess()
    for window in revocations.values where window.device == device { window.revoked.yield() }
  }

  // Yields when this process learns that the device was removed, at once if it already has.
  func revocations(of device: String) -> AsyncStream<Void> {
    let id = UUID(), (stream, revoked) = AsyncStream.makeStream(of: Void.self)
    revocations[id] = (device, revoked)
    revoked.onTermination = { [weak self] _ in Task { @MainActor in self?.revocations[id] = nil } }
    if removedDevice == device { revoked.yield() }
    return stream
  }

  func saved() throws -> SavedRegistration {
    guard let saved = try load() else { throw RegistrationError.unavailable }
    return saved
  }

  // What TypeScript reads of the saved registration: no credential, token or provider subject.
  func registration() throws -> [String: Any]? {
    if let pushRegistrationFailure { throw pushRegistrationFailure }
    guard let saved = try load() else { return nil }
    var result: [String: Any] = [
      "signInProvider": saved.provider.rawValue,
      "mailboxes": saved.connections.map { connection in
        var entry: [String: Any] = [
          "id": connection.id, "provider": connection.receipt.mailProvider.rawValue,
          "address": connection.receipt.address,
          "authorizationNeeded": connection.authorizationNeeded == true,
          "access": verifiedMailboxes.contains(connection.id)
            ? "verified" : cacheOnlyMailboxes.contains(connection.id) ? "cached" : "unverified",
        ]
        if let epoch = connection.epoch { entry["epoch"] = epoch }
        // The reviewed endpoint, shown again when its password is entered again; never the password.
        if let imap = connection.imap {
          entry["imap"] = ["host": imap.host, "port": imap.port, "username": imap.username]
        }
        if let smtp = connection.smtp {
          entry["smtp"] = [
            "host": smtp.host, "port": smtp.port, "security": smtp.startTLS ? "starttls" : "tls",
            "username": smtp.username,
          ]
        }
        return entry
      },
      "mailboxRemovalPending": saved.mailboxRemovalPending,
      "session": session != nil,
    ]
    if let email = saved.contactEmail { result["contactEmail"] = email }
    if let reason = saved.mailboxSetupReason { result["mailboxSetupReason"] = reason }
    if let removal = saved.accountRemoval {
      result["removal"] = [
        "operation": removal.operation.rawValue, "acknowledged": removal.acknowledged,
      ]
    }
    if let product = saved.product {
      var receipt: [String: Any] = [
        "productAccountId": product.productAccountId, "pending": product.pending == true,
      ]
      if let providers = product.signInProviders {
        receipt["signInProviders"] = providers.map(\.rawValue)
      }
      result["product"] = receipt
    }
    // Unreadable local Product Sync state never fails registration or the mailbox.
    do {
      if let state = try productSyncState(saved) { result["productSync"] = state }
    } catch {
      Self.logProductSyncFailure("Product Sync state unreadable", error)
      result["productSync"] = "unreadable"
    }
    // Mail Profile state is saved apart from the keys, so confirmed ownership stays known while
    // they are unreadable; unreadable state itself is reported rather than taken for none.
    if let profiles = saved.profiles {
      result["profiles"] = (try? JSONSerialization.jsonObject(with: profiles)) ?? "unreadable"
    }
    return result
  }

  func appleProvider() throws -> any AppleRegistrationProvider {
    guard let apple else { throw RegistrationError.unavailable }
    return apple
  }

  func microsoftProvider() throws -> any MicrosoftMailProvider {
    guard let microsoft else { throw RegistrationError.unavailable }
    return microsoft
  }

  func productIdentity(_ signInProvider: SignInProvider, hint: String?) async throws
    -> ProductSignInIdentity
  {
    switch signInProvider {
    case .google:
      let identity = try await provider.signIn(mail: false, hint: hint, settings: false)
      return identity.productIdentity
    case .apple:
      let identity = try await appleProvider().signIn()
      return ProductSignInIdentity(
        provider: .apple, subject: identity.subject, idToken: identity.idToken,
        credential: Data(), contactEmail: identity.email,
        authorizationCode: identity.authorizationCode, tokenExpiresAt: identity.tokenExpiresAt)
    }
  }

  // Whether an identity is the saved record's provider and account.
  func opens(_ saved: SavedRegistration?, _ identity: ProductSignInIdentity) -> Bool {
    saved.map { $0.provider == identity.provider && $0.subject == identity.subject } ?? false
  }

  // An interactive Product Sign-In; `hint` suggests the saved Google account.
  func signInIdentity(_ signInProvider: SignInProvider, hint: Bool) async throws -> [String: Any] {
    let saved = try load()
    let signedIn = try await productIdentity(
      signInProvider, hint: hint && saved?.provider == .google ? saved?.subject : nil)
    identity = signedIn
    return ["matches": opens(saved, signedIn)]
  }

  // Renews the saved Google Product Sign-In without a prompt.
  func renewIdentity() async throws -> [String: Any] {
    let saved = try saved()
    guard saved.provider == .google else { throw RegistrationError.unavailable }
    let google = try await answer { [credential = saved.identityCredential] in
      try await self.provider.refresh(credential)
    }
    let renewed = google.productIdentity
    identity = renewed
    return ["matches": opens(saved, renewed)]
  }

  // Native Sign in with Apple cannot renew an identity token silently; its grant is checked instead.
  func appleCredentialState() async throws -> String {
    let saved = try saved()
    let apple = try appleProvider()
    switch try await answer({ [subject = saved.subject] in await apple.credentialState(subject) }) {
    case .authorized: return "authorized"
    case .revoked: return "revoked"
    case .unavailable: return "unavailable"
    }
  }

  func reuseSession() throws {
    guard let session else { throw RegistrationError.unavailable }
    identity = session
  }

  // Persists the latest sign-in before any backend request, so an interruption keeps it. Only a
  // sign-in that never received a Product Account may be replaced by another identity.
  func saveIdentity(replacing: Bool) throws {
    guard let identity else { throw RegistrationError.unavailable }
    let existing = try load()
    if replacing, existing?.product != nil { throw RegistrationError.invalidIdentity }
    if !replacing, let existing, !opens(existing, identity) {
      throw RegistrationError.invalidIdentity
    }
    var next =
      (replacing ? nil : existing)
      ?? SavedRegistration(
        deployment: deployment, clientID: clientID, deviceIdentifier: UUID().uuidString,
        signInProvider: identity.provider, subject: identity.subject,
        identityCredential: identity.credential)
    next.identityCredential = identity.credential
    // Apple returns the address only on first authorization; keep the earlier one.
    if let email = identity.contactEmail { next.contactEmail = email }
    try save(next)
  }

  enum ConnectMode: String {
    // The saved identity reconnects.
    case establish
    // A Linked Sign-In of the same Product Account becomes this device's sign-in.
    case `switch`
    // Any sign-in of the account renews this device's proof; the record keeps its own sign-in.
    case renew
  }

  // Records the end of the saved device's access as the reply arrives, as `send` does.
  func connectSaved(_ saved: SavedRegistration, _ identity: ProductSignInIdentity) async throws
    -> ProductRegistrationReceipt
  {
    do {
      return try await connect(identity, saved.deviceIdentifier, saved.product)
    } catch let error as RegistrationError where error.endsAccess {
      // Convex checks the presented identity's tombstone before the expected account.
      if error == .deleted, !opens(saved, identity) { throw RegistrationError.invalidIdentity }
      if let product = saved.product { rememberRemoval(of: product.trustedDeviceId) }
      throw error
    }
  }

  // Connects the latest sign-in and stores the issued device credential before returning. A
  // reconnect never creates or reaches another Product Account.
  func connectIdentity(_ mode: ConnectMode) async throws {
    guard let identity else { throw RegistrationError.unavailable }
    var saved = try saved()
    guard saved.accountRemoval == nil else { throw RegistrationError.unavailable }
    let previous = saved.product
    switch mode {
    case .establish:
      guard opens(saved, identity) else { throw RegistrationError.invalidIdentity }
    case .switch, .renew:
      guard previous != nil else { throw RegistrationError.unavailable }
    }
    let product = try await connectSaved(saved, identity)
    if let previous, product.productAccountId != previous.productAccountId {
      throw RegistrationError.invalidIdentity
    }
    if mode == .switch {
      saved.signInProvider = identity.provider
      saved.subject = identity.subject
      saved.identityCredential = identity.credential
      if let email = identity.contactEmail { saved.contactEmail = email }
    }
    saved.product = product
    try save(saved)
    if mode != .renew { session = identity }
  }

  // Forgets which connections verified, invalidating all suspended mailbox work, except for the
  // connections `keeping` names, which keep this process's access and work.
  func forgetMailboxAccess(keeping: Set<String> = []) {
    aliasChallenges = aliasChallenges.filter { keeping.contains($0.key) }
    mailboxGenerations = mailboxGenerations.filter { keeping.contains($0.key) }
    verifiedMailboxes = verifiedMailboxes.intersection(keeping)
    cacheOnlyMailboxes = cacheOnlyMailboxes.intersection(keeping)
    for id in Set(accessHandles.map(\.connection)).subtracting(keeping) { loseAccess(to: id) }
  }

  // A provider's answer for an operation that holds the gate.
  func answer<Value>(_ work: @escaping @MainActor () async throws -> Value) async throws
    -> Value
  {
    guard let gate else { return try await work() }
    return try await gate.answer(work)
  }

  // What a caller keeps in memory for a mailbox's saved files belongs to this. It changes only when
  // those files are removed, unlike the epoch, which Product Sync can adopt, and the generation,
  // which a new authorization changes.
  var mailboxFiles: [String: UUID] = [:]

  func mailboxFiles(of id: String) -> UUID {
    if let files = mailboxFiles[id] { return files }
    let files = UUID()
    mailboxFiles[id] = files
    return files
  }

  func mailboxGeneration(_ id: String) -> UUID {
    if let generation = mailboxGenerations[id] { return generation }
    let generation = UUID()
    mailboxGenerations[id] = generation
    return generation
  }

  func retryMailboxCleanup() async throws {
    _ = try await retryMailboxCleanup(saved())
  }

  // Renews a connection's authorization without a prompt. A Google one must stay the same
  // account; a Microsoft refresh token belongs to its account, which verification reads again.
  func refreshMailbox(_ id: String) async throws -> [String: Any] {
    guard let connection = try saved().connection(id) else { throw RegistrationError.unavailable }
    let grant: MailboxGrant
    switch connection.receipt.mailProvider {
    case .gmail:
      grant = .google(
        try await answer {
          [credential = connection.credential, subject = connection.receipt.subject] in
          try await self.renewedGoogle(id, credential: credential, subject: subject)
        })
    case .microsoftGraph:
      grant = .microsoft(
        try await answer { [credential = connection.credential] in
          try await self.renewedMicrosoft(id, credential: credential)
        })
    // An IMAP password is no token; it never reaches Google or Microsoft.
    case .imap:
      throw RegistrationError.unavailable
    }
    mailboxAuthorization = (grant, nil)
    return ["scopes": grant.scopes.sorted()]
  }

  // An interactive authorization with the mailbox's provider. A named connection suggests its
  // own account and keeps its provider; otherwise `suggest` offers the Google sign-in to Gmail.
  // An Apple identity is never a Google account hint.
  func signInMailbox(_ id: String?, suggest: Bool, provider added: MailProvider = .gmail)
    async throws -> [String: Any]
  {
    let saved = try saved()
    let existing = id.flatMap(saved.connection)?.receipt
    let grant: MailboxGrant
    switch existing?.mailProvider ?? added {
    case .gmail:
      let hint = existing?.subject ?? (suggest && saved.provider == .google ? saved.subject : nil)
      grant = .google(try await provider.signIn(mail: true, hint: hint, settings: false))
    case .microsoftGraph:
      grant = .microsoft(
        try await microsoftProvider().signIn(hint: existing?.address, settings: nil))
    // An IMAP connection is authorized by its password, entered again in its own setup.
    case .imap:
      throw RegistrationError.unavailable
    }
    mailboxAuthorization = (grant, nil)
    return ["scopes": grant.scopes.sorted()]
  }

  // Asks a saved Microsoft or Gmail connection's own account for a mailbox settings grant and
  // saves the grant to that connection in place, as a refresh does, only when it still reads mail
  // and holds the asked access for the same account. Its receipt stays, so the open Inbox stays
  // its own. One operation, so no other authorization comes between consent and save. Gmail's mail
  // grant already reads its settings, so only an edit asks Google, for `gmail.settings.basic`.
  func authorizeMailboxSettings(_ id: String, access: MailboxSettingsAccess) async throws {
    guard let connection = try saved().connection(id) else { throw RegistrationError.unavailable }
    let credential: Data
    switch connection.receipt.mailProvider {
    case .gmail:
      guard access == .write else { return }
      let gmail = try await provider.signIn(
        mail: true, hint: connection.receipt.subject, settings: true)
      guard gmail.scopes.isSuperset(of: [Self.gmailScope, Self.gmailSettingsScope]) else {
        throw RegistrationError.declined
      }
      guard gmail.subject == connection.receipt.subject else { throw RegistrationError.unavailable }
      credential = gmail.credential
    case .microsoftGraph:
      let microsoft = try microsoftProvider()
      let identity = try await microsoft.signIn(hint: connection.receipt.address, settings: access)
      let readsMail = identity.scopes.contains {
        $0.lowercased().hasSuffix("mail.read") || $0.lowercased().hasSuffix("mail.readwrite")
      }
      guard readsMail, access.granted(by: identity.scopes) else { throw RegistrationError.declined }
      guard MailboxConnection.id(try await microsoft.verify(identity.accessToken)) == id else {
        throw RegistrationError.unavailable
      }
      credential = identity.credential
    case .imap:
      throw RegistrationError.unavailable
    }
    var saved = try saved()
    guard saved.connection(id) != nil else { throw RegistrationError.unavailable }
    saved.update(id) {
      $0.credential = credential
      $0.authorizationNeeded = nil
    }
    try save(saved)
    verifiedMailboxes.insert(id)
    cacheOnlyMailboxes.remove(id)
  }

  // Reads the authorized mailbox's account and address from its provider. `id` names the saved
  // connection whose own grant this is.
  func verifyMailbox(_ id: String? = nil) async throws -> [String: Any] {
    guard let grant = mailboxAuthorization?.grant else { throw RegistrationError.unavailable }
    guard case .microsoft(let identity) = grant else { return try await verifyGmail(id) }
    let microsoft = try microsoftProvider()
    let receipt = try await verified(id) { [token = identity.accessToken] in
      let receipt = try await microsoft.verify(token)
      guard receipt.mailProvider == .microsoftGraph, !receipt.subject.isEmpty,
        !receipt.address.isEmpty
      else { throw RegistrationError.invalidIdentity }
      return receipt
    }
    mailboxAuthorization = (grant, receipt)
    return ["connection": MailboxConnection.id(receipt), "address": receipt.address]
  }

  // Reads the authorized mailbox's address; it names the same Google account.
  func verifyGmail(_ id: String? = nil) async throws -> [String: Any] {
    guard case .google(let gmail)? = mailboxAuthorization?.grant else {
      throw RegistrationError.unavailable
    }
    let receipt = try await verified(id) { [access = gmail.access, subject = gmail.subject] in
      let receipt = try await self.provider.verifyGmail(access)
      guard receipt.subject == subject, receipt.mailProvider == .gmail, !receipt.address.isEmpty
      else { throw RegistrationError.invalidIdentity }
      return receipt
    }
    mailboxAuthorization = (.google(gmail), receipt)
    return ["connection": MailboxConnection.id(receipt), "address": receipt.address]
  }

  // `asking` inside `answer`, because a refusal that arrives after the time limit still counts.
  private func verified(
    _ id: String?, _ work: @escaping @MainActor () async throws -> GmailRegistrationReceipt
  ) async throws -> GmailRegistrationReceipt {
    try await answer {
      guard let id else { return try await work() }
      return try await self.asking(id) {
        let receipt = try await work()
        // Another account's answer is a refusal too.
        if MailboxConnection.id(receipt) != id { self.loseAccess(to: id) }
        return receipt
      }
    }
  }

  // The verified authorization, consumed by the connection that stores it.
  func verifiedAuthorization() throws -> (MailboxGrant, GmailRegistrationReceipt) {
    guard let grant = mailboxAuthorization?.grant, let receipt = mailboxAuthorization?.receipt
    else { throw RegistrationError.unavailable }
    mailboxAuthorization = nil
    return (grant, receipt)
  }

  // Saves a renewed authorization to the connection it verified for.
  func confirmMailbox(_ id: String) throws {
    let (grant, receipt) = try verifiedAuthorization()
    var saved = try saved()
    guard MailboxConnection.id(receipt) == id else {
      // The grant belongs to another account now.
      loseAccess(to: id)
      throw RegistrationError.unavailable
    }
    try Task.checkCancellation()
    guard saved.connection(id) != nil else { throw RegistrationError.unavailable }
    saved.update(id) {
      $0.credential = grant.credential
      $0.receipt = receipt
      $0.authorizationNeeded = nil
    }
    saved.mailboxSetupReason = nil
    try save(saved)
    verifiedMailboxes.insert(id)
    cacheOnlyMailboxes.remove(id)
  }

  // Adds the verified authorization as a connection, or repairs the existing one for its account.
  func storeMailbox() throws {
    let (grant, receipt) = try verifiedAuthorization()
    try addConnection(credential: grant.credential, receipt: receipt)
  }

  // Adds a verified mailbox as a connection, or repairs the existing one for its account.
  func addConnection(
    credential: Data, receipt: GmailRegistrationReceipt, imap: ImapAccount? = nil,
    smtp: SmtpAccount? = nil, smtpCredential: Data? = nil
  ) throws {
    var next = try saved()
    // Mailbox authorization follows admission; a Pending Device holds no mailbox.
    guard let product = next.product, product.pending != true else {
      throw RegistrationError.unavailable
    }
    let id = MailboxConnection.id(receipt)
    // Never reuse a directory whose previous removal has not finished.
    guard !(next.mailboxCacheRemovals ?? []).contains(id) else {
      throw RegistrationError.unavailable
    }
    // The descriptors this device last read; absent before it ever read them. A vault that cannot
    // be read is not absent: the connection would record that this device never saw them.
    let vault = try loadVault(product.productAccountId)
    let observedEpoch = try vault.flatMap {
      try $0.descriptorEpochs?[$0.ring.identifier("mailbox", receipt.account)]
    }
    if next.connection(id) == nil {
      // Its route's queued removal would delete the one it registers now. Only Gmail has routes, and
      // another provider can use the same subject.
      if receipt.mailProvider == .gmail {
        let route = Self.relayConnection(
          account: product.productAccountId, subject: receipt.subject)
        next.pushRouteRemovals?.removeAll { $0 == route }
      }
      next.connections += [
        MailboxConnection(
          credential: credential, receipt: receipt, imap: imap, smtp: smtp,
          smtpCredential: smtpCredential, epoch: UUID().uuidString,
          observed: vault?.descriptorEpochs == nil ? nil : true,
          observedEpoch: observedEpoch)
      ]
    } else {
      next.update(id) {
        $0.credential = credential
        $0.receipt = receipt
        $0.authorizationNeeded = nil
        // Entering an IMAP password again also sets up or renews its sending.
        if imap != nil {
          $0.smtp = smtp
          $0.smtpCredential = smtpCredential
        }
      }
    }
    // Keep any unanswered removal until its old epoch is fenced in Product Sync.
    next.mailboxSetupReason = nil
    try save(next)
    mailboxGenerations[id] = UUID()
    verifiedMailboxes.insert(id)
    cacheOnlyMailboxes.remove(id)
    newlyAuthorizedMailboxes.insert(id)
  }

  // A connection that did not verify: open from its cache only, waiting for Gmail authorization
  // again, or unverified while it already waits.
  func markMailbox(_ id: String, access: String) throws {
    // Also when the device fails to save it.
    if access != "cached" { loseAccess(to: id) }
    switch access {
    case "cached": cacheOnlyMailboxes.insert(id)
    case "unverified": break
    case "authorization":
      // Until the request is saved, the connection stays verified so the next refusal asks again.
      var saved = try saved()
      saved.update(id) { $0.authorizationNeeded = true }
      try save(saved)
      cacheOnlyMailboxes.remove(id)
    default: throw RegistrationError.unavailable
    }
    verifiedMailboxes.remove(id)
  }

  // Why the latest mailbox authorization ended without a usable mailbox.
  func recordMailboxSetup(_ reason: String) throws {
    guard
      [
        "cancelled", "declined", "gmail-unavailable", "microsoft-unavailable", "interrupted",
        "unavailable", "imap-refused", "imap-offline", "imap-insecure", "smtp-refused",
        "smtp-insecure",
      ].contains(reason)
    else { throw RegistrationError.unavailable }
    var saved = try saved()
    saved.mailboxSetupReason = reason
    try save(saved)
  }

  // The Sign-In Providers that open the Product Account, as the backend reported them.
  func saveSignInProviders(_ providers: [SignInProvider]) throws {
    var saved = try saved()
    guard var product = saved.product else { throw RegistrationError.unavailable }
    product.signInProviders = providers
    saved.product = product
    try save(saved)
  }

  // Removes a connection from this Product Account: its credential and cached mail leave this
  // device, its synchronized descriptor is marked removed, and its Gmail mail is untouched.
  func removeMailbox(_ id: String, pending: Bool = false) async throws {
    guard try (saved().product?.pending == true) == pending else {
      throw RegistrationError.unavailable
    }
    // Stop with its credential, but keep relay deletion behind the synchronized tombstone.
    let routeRemoval = try await unroute(id, deferRemoval: productSync != nil)
    var saved = try saved()
    guard let connection = saved.connection(id) else { throw RegistrationError.unavailable }
    saved.connections = saved.connections.filter { $0.id != id }
    // Synchronization gives an unpublished connection the epoch that this device had read, so the
    // other devices can have that one.
    var epochs = [connection.epoch]
    if connection.published != true, connection.observed == true,
      let observed = connection.observedEpoch, observed != connection.epoch
    {
      epochs.append(observed.isEmpty ? nil : observed)
    }
    // An earlier removal of the same mailbox can still wait to be published. It names another epoch,
    // which may be the one that the other devices have.
    saved.mailboxRemovals =
      (saved.mailboxRemovals ?? []).filter {
        $0.receipt.account != connection.receipt.account || !epochs.contains($0.epoch)
      }
      + epochs.map {
        MailboxRemoval(
          subject: connection.receipt.subject, address: connection.receipt.address, epoch: $0,
          provider: connection.receipt.provider)
      }
    saved.mailboxCacheRemovals = Array(Set((saved.mailboxCacheRemovals ?? []) + [id])).sorted()
    if let routeRemoval {
      saved.pushRouteRemovals = Array(Set((saved.pushRouteRemovals ?? []) + [routeRemoval]))
        .sorted()
    }
    // Credentials leave the durable record before cleanup suspends; its locator stays retryable.
    // TypeScript then synchronizes the removal to Product Sync.
    try save(saved)
    withdrawNotifications(id)
    _ = try await retryMailboxCleanup(saved)
  }

  // Confirms the retained Product Sign-In without an interactive session.
  // A removed device purges before any provider renewal or prompt, which may fail or be cancelled.
  // Offline, the check is skipped and the saved account stays usable.
  func requireNotRevoked(_ product: ProductRegistrationReceipt) async throws {
    if (try? await deviceRevoked?(product)) == true {
      rememberRemoval(of: product.trustedDeviceId)
      throw RegistrationError.revoked
    }
  }

  // A provider write's proof for the account its caller already selected. Unlike the preflight
  // above, a missing or failed proof refuses the write, and a removed device purges first. A failed
  // purge is reported as itself; the next mailbox read reports the removal.
  func requireTrustedDevice(_ product: ProductRegistrationReceipt) async throws {
    guard let deviceRevoked else { throw RegistrationError.unavailable }
    if try await deviceRevoked(product) {
      rememberRemoval(of: product.trustedDeviceId)
      // Another device may have been registered while the server answered.
      guard removedDevice == product.trustedDeviceId else {
        throw PrivateInboxError.mailboxInvalidated
      }
      try await purge()
      throw RegistrationError.revoked
    }
  }

  // The Mail Profiles whose Badge and sound switch is off on this device. Profile ids, such as the
  // Primary Profile's, repeat between Product Accounts, so a purge removes the choices.
  nonisolated static let notificationProfilesOffKey = "dev.unwired.notification-profiles-off"
  let profileNotificationKey: String

  // A revoked device keeps nothing of the Product Account: keys, requests and credentials go.
  // Every item is attempted; the registration record goes last, so a failed purge is retried.
  func purge(notice: String? = nil) async throws {
    defer { owners = (nil, [:]) }
    if notice != "signed-out", let device = try? load()?.product?.trustedDeviceId {
      rememberRemoval(of: device)
    }
    withdrawNotifications(nil)
    UserDefaults.standard.removeObject(forKey: profileNotificationKey)
    try stopErrorReporting()
    forgetMailboxAccess()
    session = nil
    identity = nil
    mailboxAuthorization = nil
    wakes.drop(nil)
    let saved = try load()
    let removalOperation: AccountRemovalState.Operation =
      notice == "deleted" ? .deletion : notice == "signed-out" ? .signOut : .revoked
    if var saved {
      saved.accountRemoval = AccountRemovalState(
        operation: removalOperation, acknowledged: true)
      try save(saved)
    }
    var failure: (any Error)?
    do { try await removeMailboxCaches() } catch { failure = error }
    if let account = saved?.product?.productAccountId {
      for item in [
        vaultAccount(account), enrollmentAccount(account), deviceKeyAccount(account),
        mailAssistanceAccount(account),
      ] {
        do { try keys.remove(item) } catch { failure = failure ?? error }
      }
    }
    if let failure { throw failure }
    replacedRecoveryKey = nil
    try keys.remove("registration")
    pushRegistrationFailure = nil
  }

  // A Trusted Device's proof, or a Pending Device's for its own admission and removal.
  static func proof(_ product: ProductRegistrationReceipt) -> [String: Any] {
    product.pending == true
      ? [
        "pendingDeviceId": product.trustedDeviceId,
        "pendingDeviceCredential": product.trustedDeviceCredential,
      ]
      : [
        "trustedDeviceId": product.trustedDeviceId,
        "trustedDeviceCredential": product.trustedDeviceCredential,
      ]
  }

  // Convex error codes the registration flow distinguishes; others are unavailable.
  static let backendErrors: [String: RegistrationError] = [
    "SIGN_IN_IDENTITY_OWNED": .identityOwned,
    "SIGN_IN_PROVIDER_ALREADY_LINKED": .identityOwned,
    "SIGN_IN_RECENT_AUTHENTICATION_REQUIRED": .staleAuthentication,
    "SIGN_IN_LINK_EXPIRED": .staleAuthentication,
    "SIGN_IN_NOT_LINKED": .invalidIdentity,
    "ENROLLMENT_REQUEST_UNAVAILABLE": .enrollmentUnavailable,
    "PENDING_DEVICE_UNAVAILABLE": .pendingDeviceUnavailable,
    "TRUSTED_DEVICE_REVOKED": .revoked,
    "PRODUCT_ACCOUNT_DELETED": .deleted,
  ]

  // A caller may wait out any failure, so the end of this device's access is recorded as its reply
  // arrives. The Keychain may have locked by then, so the caller says whose identity it presents.
  func send(_ request: BackendRequest, otherIdentity: Bool = false) async throws -> (Int, Data) {
    guard let transport else { throw RegistrationError.unavailable }
    let (status, data) = try await transport(request)
    struct Failure: Decodable { let code: String }
    // A function's refusal is an envelope, an HTTP action's only the code. Neither is large, so a
    // page of records is not decoded twice.
    struct Refusal: Decodable { let code: String?; let errorData: Failure? }
    guard data.count < 65_536, let product = request.product,
      let refusal = try? JSONDecoder().decode(Refusal.self, from: data),
      let code = refusal.errorData?.code ?? refusal.code
    else { return (status, data) }
    switch Self.backendErrors[code] {
    case .revoked: rememberRemoval(of: product.trustedDeviceId)
    // Another sign-in's deleted account says nothing about this one.
    case .deleted where !otherIdentity: rememberRemoval(of: product.trustedDeviceId)
    default: break
    }
    return (status, data)
  }

  // A Convex mutation this vault makes itself, because its arguments carry a Recovery Key proof or
  // its reply issues a credential. It presents this process's verified Product Sign-In and this
  // device's proof. A successful null result is nil.
  func credentialedCall<Value: Decodable>(_ path: String, _ args: [String: Any]) async throws
    -> Value?
  {
    guard let session, let product = try saved().product else {
      throw RegistrationError.unavailable
    }
    let (status, data) = try await send(
      BackendRequest(
        endpoint: .mutation, path: path, args: args.merging(Self.proof(product)) { $1 },
        identity: session, product: product))
    // Application errors carry a code in errorData whatever the HTTP status.
    guard let reply = try? JSONDecoder().decode(ConvexEnvelope<Value>.self, from: data) else {
      throw RegistrationError.unavailable
    }
    if reply.status == "success", status == 200 { return reply.value }
    throw reply.errorData.flatMap { Self.backendErrors[$0.code] } ?? RegistrationError.unavailable
  }

  // An alternate identity's deletion is not evidence about our saved account. Both
  // clients use this check before interpreting a deletion as permission to purge.
  func registrationRequest(_ request: BackendRequest, saved: SavedRegistration?) async throws
    -> (Int, Data)
  {
    guard let identity = request.identity, let product = saved?.product, !opens(saved, identity)
    else { return try await send(request) }
    var request = request
    let deleting = request.path == "/product-account/delete"
    if deleting { request.args["expectedProductAccountId"] = product.productAccountId }
    let (status, data) = try await send(request, otherIdentity: true)
    struct Failure: Decodable { let code: String }
    struct Envelope: Decodable { let errorData: Failure? }
    struct Receipt: Decodable { let productAccountId: String }
    let decoder = JSONDecoder()
    if deleting && status == 200 {
      // Older deployments can acknowledge a different account's tombstone.
      let receipt = try decoder.decode(Receipt.self, from: data)
      guard receipt.productAccountId == product.productAccountId else {
        throw RegistrationError.unavailable
      }
    } else {
      let failure =
        deleting
        ? try? decoder.decode(Failure.self, from: data)
        : try? decoder.decode(Envelope.self, from: data).errorData
      if failure?.code == "PRODUCT_ACCOUNT_DELETED" {
        // A live ticket can outlast the start of deletion on another device.
        struct DeletedLink: Decodable { let errorData: Receipt }
        guard request.path == "/sign-in-links/complete",
          let link = try? decoder.decode(DeletedLink.self, from: data),
          link.errorData.productAccountId == product.productAccountId
        else { throw RegistrationError.invalidIdentity }
        rememberRemoval(of: product.trustedDeviceId)
      }
    }
    return (status, data)
  }

  // TypeScript names a Convex call; this device attaches the credentials it asks for and returns
  // the reply. Connecting issues a credential, so it is only available as its own operation.
  func call(_ request: [String: Any]) async throws -> [String: Any] {
    guard let endpoint = (request["endpoint"] as? String).flatMap(BackendRequest.Endpoint.init),
      let path = request["path"] as? String, path != "productAccount:connect",
      (endpoint == .action) == path.hasPrefix("/"),
      var args = request["args"] as? [String: Any]
    else { throw RegistrationError.unavailable }
    let saved = try load()
    var backend = BackendRequest(endpoint: endpoint, path: path, args: [:])
    if request["identity"] as? Bool == true {
      guard let identity else { throw RegistrationError.unavailable }
      backend.identity = identity
    }
    // This process's verified Product Sign-In, which Product Sync presents.
    if request["session"] as? Bool == true {
      guard let session else { throw RegistrationError.unavailable }
      backend.identity = session
    }
    if request["device"] as? Bool == true {
      guard let product = saved?.product else { throw RegistrationError.unavailable }
      args.merge(Self.proof(product)) { $1 }
      backend.product = product
    }
    if request["installation"] as? Bool == true {
      guard let saved else { throw RegistrationError.unavailable }
      args["deviceIdentifier"] = saved.deviceIdentifier
    }
    // Convex exchanges and revokes it with the client that issued it.
    if request["appleAuthorization"] as? Bool == true, let code = identity?.authorizationCode {
      args["authorizationCode"] = code
    }
    backend.args = args
    let (status, data) = try await registrationRequest(backend, saved: saved)
    return ["status": status, "body": String(decoding: data, as: UTF8.self)]
  }
}
