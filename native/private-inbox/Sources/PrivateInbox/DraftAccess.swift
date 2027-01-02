import Foundation
import Synchronization

// Unlike mailbox access, opening local Drafts does not need a live provider grant.
// Invalidate the handle on replacement, removal or a change to Profile ownership.
@MainActor public final class DraftAccess {
  public typealias Record = (id: String, version: Int, updatedAt: Double, draft: String?)
  private struct Owner: Equatable {
    let device: String
    let profiles: Data?
    let connections: [String: String?]

    @MainActor init(_ store: RegistrationStore, account: String) throws {
      // Signing out or a revoked device leaves no registration. An unreadable one throws instead.
      guard let saved = try store.load(), let product = saved.product,
        product.productAccountId == account, product.pending != true, saved.accountRemoval == nil
      else { throw PrivateInboxError.mailboxInvalidated }
      device = product.trustedDeviceId
      profiles = try saved.accessProfiles()
      connections = Dictionary(
        saved.connections.map { ($0.id, $0.epoch) }, uniquingKeysWith: { first, _ in first })
    }
  }

  private let store: RegistrationStore
  private let gate: RegistrationOperationGate
  private let account: String
  private let owner: Owner

  init(store: RegistrationStore, gate: RegistrationOperationGate, account: String) throws {
    self.store = store
    self.gate = gate
    self.account = account
    owner = try Owner(store, account: account)
  }

  public var isCurrent: Bool { (try? validate()) != nil }

  private func validate() throws {
    guard try Owner(store, account: account) == owner else {
      throw PrivateInboxError.mailboxInvalidated
    }
  }

  public func profile(_ connection: String) throws -> String {
    try validate()
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection) else { return "default" }
    return try store.profile(of: mailbox, saved: saved)
  }

  public func isConnected(_ connection: String) throws -> Bool {
    try validate()
    return try store.saved().connection(connection) != nil
  }

  /// The Mail Profile a connection is assigned to, also while it is quarantined.
  public func assignment(_ connection: String) throws -> String {
    try validate()
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection) else { return "default" }
    return try store.ownership(of: mailbox, saved: saved).assignment
  }

  private func local<T: Sendable>(
    _ work: @escaping @Sendable (PrivateInboxStore, String) throws -> T
  ) async throws -> T {
    try await gate.perform {
      try validate()
      let (_, result) = try await store.draftWork(work)
      try validate()
      return result
    }
  }

  public func read() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openDraftDocument(owner: $1) }
  }

  #if os(macOS)
    public func sendingIdentities() throws -> [(
      profile: String, id: String, address: String, available: Bool, chosen: String?,
      previousAliases: [String]
    )] {
      let defaults = try defaultSenders()
      let saved = try store.saved()
      return try saved.connections.compactMap { mailbox in
        guard let profile = try store.ownership(of: mailbox, saved: saved).profile else {
          return nil
        }
        let available =
          mailbox.authorizationNeeded != true
          && (mailbox.receipt.mailProvider != .imap || mailbox.smtp != nil)
        let chosen = defaults[profile].flatMap { $0.connection == mailbox.id ? $0.address : nil }
        return (
          profile, mailbox.id, mailbox.receipt.address, available, chosen,
          try previousAliases(mailbox.id)
        )
      }
    }

    // AppKit may request the last place synchronously during termination.
    public func windowPlaces() throws -> (revision: Int, document: String?) {
      try validate()
      return try store.draftOwner().0.openWindowPlaceDocument(owner: account)
    }

    public func saveWindowPlaces(_ document: String, expected: Int) throws {
      try validate()
      _ = try store.draftOwner().0.commitWindowPlaceDocument(
        owner: account, expectedRevision: expected, document: document)
    }
  #endif

  // Restoring the registration holds the gate while servers answer, and the app can end meanwhile.
  // A place skips it: the owner's check and the turn in the store's queue are one step, and a removal
  // changes the owner before it takes its own turn to erase.
  private func placeWork<T: Sendable>(
    _ work: @escaping @Sendable (PrivateInboxStore, String) throws -> T
  ) async throws -> T {
    try validate()
    let (cache, owner) = try store.draftOwner()
    return try await withCheckedThrowingContinuation { continuation in
      PrivateInboxStore.queue.async {
        continuation.resume(with: Result { try work(cache, owner) })
      }
    }
  }

  public func readWindowPlaces() async throws -> String? {
    try await placeWork { try $0.openWindowPlaceDocument(owner: $1).document }
  }

  public func editWindowPlaces(_ edit: @escaping @Sendable (String?) throws -> String?)
    async throws
  {
    try await placeWork { try $0.editWindowPlaceDocument(owner: $1, edit) }
  }

  public func unsubscribeRequests() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openUnsubscribeRequestDocument(owner: $1) }
  }

  public func saveUnsubscribeRequests(_ document: String, expected: Int) async throws {
    _ = try await local {
      try $0.commitUnsubscribeRequestDocument(
        owner: $1, expectedRevision: expected, document: document)
    }
  }

  public func receivingAddress(connection: String, generation: String, epoch: String?) throws
    -> String
  {
    try validate()
    guard let mailbox = try store.saved().connection(connection), mailbox.epoch == epoch,
      store.mailboxGeneration(connection).uuidString == generation
    else { throw PrivateInboxError.mailboxInvalidated }
    return mailbox.receipt.address
  }

  public func oneClick(_ url: URL, connection: String, generation: String) async -> String {
    #if UNWIRED_REGISTRATION_MOCK || UNWIRED_ASSISTANCE_MOCK || UNWIRED_ASSISTANCE_QUALIFICATION
      return "failed"
    #else
      let budget = RemoteContentBudget(bytes: 1024 * 1024)
      let fetcher = RemoteContentFetcher(
        exchange: { [self] destination in
          guard await current(connection, generation: generation) else {
            throw RemoteContentError.unavailable
          }
          return try await RemoteTransport(budget: budget).exchange(destination)
        }, budget: budget)
      return await OneClickUnsubscribe(fetcher: fetcher).send(url).rawValue
    #endif
  }

  private func current(_ connection: String, generation: String) -> Bool {
    guard !Task.isCancelled, (try? validate()) != nil,
      (try? store.saved().connection(connection)) != nil
    else { return false }
    return store.mailboxGeneration(connection).uuidString == generation
  }

  public func reminders() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openSendReminderDocument(owner: $1) }
  }

  public func notificationRules(
    connection: String, epoch: String, generation: String, profile: String
  )
    async throws -> (enabled: Bool, published: String?)
  {
    let result = try await notifications(
      connection: connection, epoch: epoch,
      generation: generation, profile: profile, delivery: true, change: nil)
    return (result?.enabled == true, result?.published)
  }

  public func notificationChoice(
    connection: String, epoch: String, generation: String, profile: String,
    change: (enabled: Bool, version: Int)?
  ) async throws -> (enabled: Bool, version: Int) {
    guard
      let result = try await notifications(
        connection: connection, epoch: epoch,
        generation: generation, profile: profile, delivery: false, change: change)
    else { throw PrivateInboxError.mailboxInvalidated }
    return (result.enabled, result.version)
  }

  private func notifications(
    connection: String, epoch: String, generation: String, profile: String,
    delivery: Bool, change: (enabled: Bool, version: Int)?
  ) async throws -> (enabled: Bool, version: Int, published: String?)? {
    try validate()
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection), mailbox.epoch == epoch,
      store.mailboxGeneration(connection).uuidString == generation,
      try store.profile(of: mailbox, saved: saved) == profile
    else { throw PrivateInboxError.mailboxInvalidated }
    // Rules need published keys. Going without them is expected, so it posts no alert and isn't a
    // failure. They need no sign-in: a push can arrive after it expired or after an Apple relaunch.
    if delivery, try store.loadVault(account)?.published != true { return nil }
    return try await remote(signedIn: !delivery) { sync in
      try await sync.notificationChoice(
        mailbox: mailbox, epoch: epoch, profile: profile,
        saved: saved.profiles, delivery: delivery, change: change
      ) {
        try validate()
        guard store.mailboxGeneration(connection).uuidString == generation else {
          throw PrivateInboxError.mailboxInvalidated
        }
      }
    }
  }

  public func withNotificationAccess(_ work: () async throws -> Void) async throws {
    try await gate.perform {
      try validate()
      guard try store.draftOwner().0.isProtectedDataAvailable() else {
        throw PrivateInboxError.locked
      }
      try Task.checkCancellation()
      try await work()
    }
  }

  public func commit(
    _ document: String, expected: Int, keep: [String], consuming: Set<String>,
    closingEmpty: (id: String, tokens: Set<String>)? = nil
  ) async throws -> Int {
    try await local {
      try $0.commitDraftDocument(
        owner: $1, expectedRevision: expected, document: document,
        keep: keep, consuming: consuming, closingEmpty: closingEmpty)
    }
  }

  public func recoveries() async throws -> [(id: String, document: String, token: String)] {
    try await local { try $0.openCheckpoints(owner: $1) }
  }

  /// The device locked after it stored the record with this token.
  public struct LockedRecord: Error { public let token: String }

  /// Throws `LockedRecord` when the device locked before the reply. Without its token, the editor
  /// could not remove the record while the records cannot be read.
  public func journal(id: String, document: String, assets: [String]) async throws -> String {
    let written = Mutex<String?>(nil)
    do {
      return try await local { store, owner in
        let token = try store.writeCheckpoint(
          owner: owner, id: id, document: document, assets: assets)
        written.withLock { $0 = token }
        return token
      }
    } catch PrivateInboxError.locked {
      guard let token = written.withLock({ $0 }) else { throw PrivateInboxError.locked }
      throw LockedRecord(token: token)
    }
  }

  public func forget(id: String, token: String) async throws {
    try await gate.perform {
      // The token names one record of this account, so a locked registration need not confirm it.
      do { try validate() } catch PrivateInboxError.locked {}
      try await store.removeComposerRecovery(id: id, matching: token)
    }
  }

  public func pickedBytes(_ url: URL) async throws -> Data {
    try await local { _, _ in try RegistrationStore.pickedBytes(url) }
  }

  public func store(id: String, bytes: Data) async throws -> String {
    // The session durably records the placeholder first. Journal and document
    // references already protect the bytes, including across relaunch.
    try await local {
      try $0.importDraftAsset(owner: $1, id: id, bytes: bytes, pending: false, immutable: true)
        .digest
    }
  }

  public func bytes(id: String, digest: String) async throws -> Data {
    try await local { try $0.readDraftAsset(owner: $1, id: id, digest: digest) }
  }

  // Never hold registration across transport. Recheck the initiating device before
  // accepting a reply or processing a revocation, including for a lazy download.
  func remote<T>(
    signedIn: Bool = true, requireProof: Bool = false,
    _ work: (DraftSync) async throws -> T
  ) async throws -> T {
    try await gate.perform {
      try validate()
      let sync = try store.draftSync(owner: account, signedIn: signedIn)
      do {
        let result = try await gate.released {
          do {
            if requireProof {
              guard let probe = store.deviceRevoked else { throw RegistrationError.unavailable }
              if try await probe(sync.product) { throw RegistrationError.revoked }
            } else {
              try await store.requireNotRevoked(sync.product)
            }
            try validate()
            return try await work(sync)
          } catch let error as RegistrationError where error.endsAccess {
            // A sign-in prompt can hold registration for as long as the person leaves it open.
            store.rememberRemoval(of: owner.device)
            throw error
          }
        }
        try validate()
        return result
      } catch {
        // A Profile change invalidates a successful read, never a revocation
        // of the initiating device. Do not purge a replacement registration.
        guard try Owner(store, account: account).device == owner.device else {
          throw PrivateInboxError.mailboxInvalidated
        }
        try await store.draftSyncFailure(owner: account, error: error)
        throw error
      }
    }
  }

  public func download(id: String, digest: String, size: Int) async throws -> Data {
    guard size >= 0 else { throw PrivateInboxError.invalidStore }
    let bytes = try await remote { try await $0.download(id: id, digest: digest, size: size) }
    try await local {
      _ = try $0.importDraftAsset(owner: $1, id: id, bytes: bytes, pending: false, immutable: true)
    }
    return bytes
  }

  public func upload(id: String, digest: String, size: Int) async throws {
    let data = try await bytes(id: id, digest: digest)
    guard data.count == size else { throw PrivateInboxError.invalidStore }
    try await remote { try await $0.upload(data, id: id, digest: digest) }
  }

  public func pull(known: [String]) async throws -> (records: [Record], unreadable: [String]) {
    try await remote { try await $0.readRecords(DraftRecord.self, known: known) }
  }

  public func push(id: String, version: Int, draft: String?, expected: Double?) async throws
    -> Double?
  {
    try await remote {
      try await $0.writeRecord(
        DraftRecord(id: id, version: version, draft: draft), expected: expected)
    }
  }
}

// Each verified address is sealed to one mailbox incarnation.
// The message, code, challenge and provider credentials never enter this record.
private struct VerifiedAliasRecord: SyncedRecord {
  static let kind = "mailbox-alias"
  static let field = "address"
  static let schemaVersion = 1

  let id: String
  let version: Int
  let content: String?
}

extension DraftAccess {
  private func aliasScope(_ connection: String, generation: String, gmail: Bool = false) throws
    -> String
  {
    _ = try verified(connection, generation: generation)
    guard let mailbox = try store.saved().connection(connection),
      (mailbox.receipt.mailProvider == .gmail) == gmail,
      let epoch = mailbox.epoch, mailbox.published == true
    else { throw PrivateInboxError.mailboxInvalidated }
    let record = try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
    return record + "\n" + epoch + "\n"
  }

  private func requireAliasSession() throws {
    let saved = try store.saved()
    guard let session = store.session, session.provider == saved.provider,
      session.subject == saved.subject,
      let expiry = session.tokenExpiresAt, expiry > Date().timeIntervalSince1970
    else { throw RegistrationError.staleAuthentication }
    _ = try store.draftSync(owner: account)
  }

  private func publishAlias(_ alias: String, connection: String, generation: String, token: UUID)
    async throws
  {
    let scope = try aliasScope(connection, generation: generation)
    let id = scope + alias.lowercased()
    try await remote { sync in
      try Task.checkCancellation()
      let record = VerifiedAliasRecord(id: id, version: 1, content: alias)
      try requireAliasSession()
      guard store.aliasChallenges[connection] == token,
        try aliasScope(connection, generation: generation) == scope
      else {
        throw PrivateInboxError.mailboxInvalidated
      }
      if try await sync.writeRecord(record, expected: nil) == nil {
        let read = try await sync.readRecords(VerifiedAliasRecord.self, known: [id])
        guard
          read.records.contains(where: {
            $0.id == id && $0.version == 1 && $0.draft?.lowercased() == alias.lowercased()
          })
        else { throw PrivateInboxError.conflict }
      }
    }
    _ = try aliasScope(connection, generation: generation)
  }

  public func manualAliases(connection: String, generation: String) async throws -> [String] {
    let scope = try aliasScope(connection, generation: generation)
    let prior = try store.saved().connection(connection)?.manualProof
    // Product Sign-In may be absent after relaunch. Only a fresh proof from
    // the same trusted device can unlock the last confirmed manual proofs.
    if (store.session?.tokenExpiresAt ?? 0) <= Date().timeIntervalSince1970 {
      try await remote(signedIn: false, requireProof: true) { _ in }
      guard try aliasScope(connection, generation: generation) == scope,
        let proof = try store.saved().connection(connection)?.manualProof, proof.scope == scope,
        proof.device == owner.device
      else { throw RegistrationError.staleAuthentication }
      return proof.addresses
    }
    let opened = try await remote { try await $0.readRecords(VerifiedAliasRecord.self, known: []) }
    let aliases = Self.aliases(opened.records, in: scope)
    let next = MailboxConnection.ManualProof(scope: scope, device: owner.device, addresses: aliases)
    return try await gate.perform {
      guard try aliasScope(connection, generation: generation) == scope else {
        throw PrivateInboxError.mailboxInvalidated
      }
      var saved = try store.saved()
      let current = saved.connection(connection)?.manualProof
      guard current != next else { return aliases }
      guard current == prior else { throw PrivateInboxError.conflict }
      saved.update(connection) { $0.manualProof = next }
      try store.save(saved)
      return aliases
    }
  }

  private static func aliases(_ records: [Record], in scope: String) -> [String] {
    records.compactMap { row -> String? in
      guard row.version == 1, let alias = row.draft, RegistrationStore.envelopeAddress(alias),
        row.id == scope + alias.lowercased()
      else { return nil }
      return alias
    }.sorted()
  }

  public func imapHost(_ connection: String) throws -> String? {
    try validate()
    return try store.saved().connection(connection)?.imap?.host
  }

  public func smtpHost(_ connection: String) throws -> String? {
    try validate()
    return try store.saved().connection(connection)?.smtp?.host
  }

  public func previousAliases(_ connection: String) throws -> [String] {
    try validate()
    guard let mailbox = try store.saved().connection(connection),
      let history = mailbox.aliasHistory, history.epoch == mailbox.epoch
    else { return [] }
    return history.addresses
  }

  // An old Gmail definition can identify a reply, but only the live Send As
  // list authorizes delivery. Manual proofs are already published on verification.
  public func rememberAliases(connection: String, generation: String, current: [String])
    async throws -> [String]
  {
    guard let sender = try sender(connection), sender.generation == generation else {
      throw PrivateInboxError.mailboxInvalidated
    }
    let gmail = sender.provider == .gmail
    // Recognition must survive a cold launch even if Product Sign-In cannot be restored.
    func remember(_ learned: [String]) async throws -> [String] {
      try await gate.perform {
        _ = try verified(connection, generation: generation, provider: sender.provider)
        var saved = try store.saved()
        guard saved.connection(connection)?.epoch == sender.epoch else {
          throw PrivateInboxError.mailboxInvalidated
        }
        let previous = try previousAliases(connection)
        var seen = Set<String>()
        let known = (current + previous + learned).filter {
          RegistrationStore.envelopeAddress($0) && seen.insert($0.lowercased()).inserted
        }
        if known != previous {
          saved.update(connection) {
            $0.aliasHistory = .init(epoch: sender.epoch, addresses: known)
          }
          try store.save(saved)
        }
        return known
      }
    }
    let local = try await remember([])
    guard gmail else { return local }
    let scope = try aliasScope(connection, generation: generation, gmail: true)
    let learned = try await remote { sync in
      let opened = try await sync.readRecords(VerifiedAliasRecord.self, known: [])
      let known = Self.aliases(opened.records, in: scope)
      let published = Set(known.map { $0.lowercased() })
      for alias in current where !published.contains(alias.lowercased()) {
        try Task.checkCancellation()
        guard RegistrationStore.envelopeAddress(alias),
          try aliasScope(connection, generation: generation, gmail: true) == scope
        else {
          throw PrivateInboxError.mailboxInvalidated
        }
        let record = VerifiedAliasRecord(id: scope + alias.lowercased(), version: 1, content: alias)
        _ = try await sync.writeRecord(record, expected: nil)
      }
      return known
    }
    return try await remember(learned)
  }
}

// A verification message is a device-local challenge. It must not be a
// synchronized Draft, an Outbox entry, or a retryable submission.
extension DraftAccess {
  @MainActor public final class AliasChallenge {
    public enum Outcome { case verified, mismatch, expired, exhausted }
    fileprivate let token = UUID()
    private let access: DraftAccess
    private let connection, generation, alias: String
    private var code: String?
    private var attempts = 0
    var deadline = ContinuousClock.now.advanced(by: .seconds(600))

    fileprivate init(access: DraftAccess, connection: String, generation: String, alias: String) {
      self.access = access
      self.connection = connection
      self.generation = generation
      self.alias = alias
    }

    private func current() throws -> String {
      guard access.store.aliasChallenges[connection] == token else {
        throw PrivateInboxError.mailboxInvalidated
      }
      return try access.verified(connection, generation: generation)
    }

    fileprivate func send() async throws {
      try await access.gate.perform {
        try Task.checkCancellation()
        let address = try current()
        try access.requireAliasSession()
        guard let sender = try access.sender(connection), sender.provider != .gmail,
          RegistrationStore.envelopeAddress(alias), alias.lowercased() != address.lowercased()
        else { throw PrivateInboxError.mailboxInvalidated }
        let code = String(Int.random(in: 100_000...999_999))
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = .gmt
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let text = [
          "From: \(alias)", "To: \(alias)", "Date: \(date.string(from: Date()))",
          "Message-ID: <\(UUID().uuidString)@unwired.invalid>",
          "Subject: Unwired Mail verification code",
          "Content-Type: text/plain; charset=us-ascii", "", code, "",
        ].joined(separator: "\r\n")
        let permitted: @MainActor () -> Bool = { [self] in
          !Task.isCancelled && (try? current()) == address
            && (try? access.requireAliasSession()) != nil
        }
        switch sender.provider {
        case .gmail: throw PrivateInboxError.mailboxInvalidated
        case .imap:
          _ = try await access.store.imapSend(
            segments: [["text": text]], recipients: [alias],
            connection: connection, address: address, generation: generation, verifying: alias,
            permitted: permitted, gate: access.gate)
        case .microsoftGraph:
          let reply = try await access.store.graphSend(
            segments: [["text": text]],
            connection: connection, address: address, generation: generation, permitted: permitted,
            gate: access.gate)
          guard reply["status"] as? Int == 202 else { throw RegistrationError.unavailable }
        }
        try Task.checkCancellation()
        _ = try current()
        self.code = code
      }
    }

    public func verify(_ input: String) async throws -> Outcome {
      guard attempts < 5 else { return .exhausted }
      guard let code, access.store.aliasChallenges[connection] == token,
        ContinuousClock.now < deadline
      else {
        cancel()
        return .expired
      }
      _ = try current()
      guard input == code else {
        attempts += 1
        guard attempts < 5 else {
          cancel()
          return .exhausted
        }
        return .mismatch
      }
      // A publication that failed or got no answer keeps the code, so the same entry can finish it.
      try await access.publishAlias(
        alias, connection: connection, generation: generation, token: token)
      cancel()
      return .verified
    }

    public func cancel() {
      code = nil
      if access.store.aliasChallenges[connection] == token {
        access.store.aliasChallenges[connection] = nil
      }
    }
  }

  public func startVerification(connection: String, generation: String, alias: String) async throws
    -> AliasChallenge
  {
    _ = try aliasScope(connection, generation: generation)
    let candidate = AliasChallenge(
      access: self, connection: connection, generation: generation, alias: alias)
    store.aliasChallenges[connection] = candidate.token
    do {
      try await candidate.send()
      return candidate
    } catch {
      candidate.cancel()
      throw error
    }
  }
}

extension DraftAccess {
  // A default can require renewed authorization and have no active mailbox worker.
  public func defaultSenders() throws -> [String: (
    connection: String, address: String, isAlias: Bool
  )] {
    struct Preferences: Decodable { let sending: [ProfileSendingRecord]? }
    try validate()
    let saved = try store.saved()
    guard let data = saved.profiles,
      let sending = try JSONDecoder().decode(Preferences.self, from: data).sending
    else { return [:] }
    var defaults = [String: (connection: String, address: String, isAlias: Bool)]()
    for mailbox in saved.connections {
      guard let profile = try store.ownership(of: mailbox, saved: saved).profile,
        let identity = sending.first(where: { $0.profile == profile })?.identity,
        identity.epoch == mailbox.epoch,
        identity.address == mailbox.receipt.address
          || RegistrationStore.envelopeAddress(identity.address),
        try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
          == identity.record
      else { continue }
      defaults[profile] = (
        mailbox.id, identity.address, identity.address != mailbox.receipt.address
      )
    }
    return defaults
  }

  public func sender(_ id: String) throws -> (
    address: String, epoch: String, firstEpoch: String, generation: String, verified: Bool,
    refused: Bool, provider: MailProvider
  )? {
    try validate()
    guard let mailbox = try store.saved().connection(id) else { return nil }
    guard mailbox.receipt.mailProvider != .imap || mailbox.smtp != nil else { return nil }
    return (
      mailbox.receipt.address, mailbox.epoch ?? "legacy", mailbox.firstEpoch,
      store.mailboxGeneration(id).uuidString, store.verifiedMailboxes.contains(id),
      mailbox.authorizationNeeded == true,
      mailbox.receipt.mailProvider
    )
  }

  private func verified(_ connection: String, generation: String, provider: MailProvider? = nil)
    throws -> String
  {
    guard let sender = try sender(connection), sender.generation == generation, sender.verified,
      !sender.refused,
      provider == nil || sender.provider == provider
    else { throw PrivateInboxError.mailboxInvalidated }
    return sender.address
  }

  public func claim(_ id: String, connection: String, generation: String) async throws -> Bool {
    try await remote(signedIn: false) { sync in
      _ = try verified(connection, generation: generation)
      let reply = try await sync.claimDelivery(draft: id)
      guard reply["owner"] as? String == account, let claimed = reply["claimed"] as? Bool
      else { throw RegistrationError.unavailable }
      return claimed
    }
  }

  public enum Segment {
    case text(String)
    case asset(id: String, digest: String)
  }

  private func values(_ segments: [Segment]) -> [Any] {
    segments.map { segment in
      switch segment {
      case .text(let text): return ["text": text]
      case .asset(let id, let digest): return ["asset": ["id": id, "digest": digest]]
      }
    }
  }

  public func submit(
    _ segments: [Segment], thread: String?, connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool
  ) async throws -> (status: Int, body: String) {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .gmail)
      guard permitted() else { throw RegistrationError.unavailable }
      // gmailSend checks trust before and after renewal and permission at the
      // request boundary. Preserve an answer even if the scope has since closed.
      let reply = try await store.gmailSend(
        segments: values(segments), threadId: thread,
        connection: connection, address: address, generation: generation, permitted: permitted,
        gate: gate)
      guard let status = reply["status"] as? Int, let body = reply["body"] as? String
      else { throw PrivateInboxError.deliveryUnknown }
      return (status, body)
    }
  }

  public func sent(connection: String, generation: String, message: String?) async throws -> (
    status: Int, body: String
  ) {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .gmail)
      if message == nil {
        try await store.prepareMailbox(connection)
        _ = try verified(connection, generation: generation, provider: .gmail)
      }
      let path: String, query: [URLQueryItem]
      if let message {
        guard message.wholeMatch(of: #/[a-zA-Z0-9]{1,100}/#) != nil else {
          throw PrivateInboxError.invalidStore
        }
        path = "messages/" + message
        query = [
          URLQueryItem(name: "format", value: "metadata"),
          URLQueryItem(name: "metadataHeaders", value: "Content-Type"),
        ]
      } else {
        path = "messages"
        query = [
          URLQueryItem(name: "labelIds", value: "SENT"),
          URLQueryItem(name: "maxResults", value: "20"),
        ]
      }
      let reply = try await store.gmail(
        path: path, query: query, connection: connection,
        address: address, generation: generation, gate: gate)
      _ = try verified(connection, generation: generation, provider: .gmail)
      guard let status = reply["status"] as? Int, let body = reply["body"] as? String
      else { throw RegistrationError.unavailable }
      return (status, body)
    }
  }
}

extension DraftAccess {
  public typealias GraphFile = (
    id: String, digest: String, name: String, type: String, contentId: String?
  )

  public enum GraphDelivery {
    case send([Segment], prepared: String?)
    case prepare([Segment], String, [GraphFile])
    case discard(String)
    case sent(String)
  }

  public func graph(
    _ request: GraphDelivery, connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { false }
  ) async throws -> (status: Int, body: String) {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .microsoftGraph)
      let reply: [String: Any]
      switch request {
      case .send(let segments, let prepared):
        guard permitted() else { throw RegistrationError.unavailable }
        if let draft = prepared {
          reply = try await store.graphSendDraft(
            draft: draft, connection: connection,
            address: address, generation: generation, permitted: permitted, gate: gate)
        } else {
          reply = try await store.graphSend(
            segments: values(segments), connection: connection,
            address: address, generation: generation, permitted: permitted, gate: gate)
        }
      case .prepare(let segments, let messageId, let files):
        let attachments: [Any] = files.map { file in
          var item: [String: Any] = [
            "asset": ["id": file.id, "digest": file.digest],
            "name": file.name, "type": file.type,
          ]
          item["contentId"] = file.contentId
          return item
        }
        reply = try await store.graphPrepare(
          segments: values(segments), messageId: messageId,
          files: attachments, connection: connection, address: address, generation: generation,
          gate: gate)
      case .discard(let messageId):
        reply = try await store.graphDiscard(
          messageId: messageId, connection: connection,
          address: address, generation: generation, gate: gate)
      case .sent(let url):
        try await store.prepareMailbox(connection)
        _ = try verified(connection, generation: generation, provider: .microsoftGraph)
        reply = try await store.graph(
          url: url, connection: connection, address: address,
          generation: generation, gate: gate)
        _ = try verified(connection, generation: generation, provider: .microsoftGraph)
      }
      // Never discard a handoff answer when the mailbox changes mid-flight.
      guard let status = reply["status"] as? Int, let body = reply["body"] as? String
      else { throw PrivateInboxError.deliveryUnknown }
      if status == 401 || status == 403,
        (try? verified(connection, generation: generation, provider: .microsoftGraph)) == address
      {
        do { try store.markMailbox(connection, access: "authorization") } catch {
          // The handoff answer still counts. A locked store is expected and marks on the next refusal.
          if error as? PrivateInboxError != .locked { store.reportFailure() }
        }
      }
      return (status, body)
    }
  }
}

extension DraftAccess {
  // Reuse the local account handle so device, assignment and connection changes retire consent reads.
  public func assistanceEnabled(profile: String, connection: String?, generation: String?) throws
    -> Bool
  {
    try validate()
    if let connection {
      guard try store.saved().connection(connection) != nil,
        store.mailboxGeneration(connection).uuidString == generation,
        try self.profile(connection) == profile
      else { throw PrivateInboxError.mailboxInvalidated }
    }
    let choice = try store.mailAssistance()
    return choice["owner"] as? String == account
      && (choice["profiles"] as? [String])?.contains(profile) == true
  }

  public func saveAssistance(enabling profile: String?, withdrawing: Set<String>) throws {
    try validate()
    let choice = try store.mailAssistance()
    guard choice["owner"] as? String == account, var profiles = choice["profiles"] as? [String],
      var cloud = choice["privateCloud"] as? [String]
    else { throw PrivateInboxError.mailboxInvalidated }
    profiles.removeAll { withdrawing.contains($0) }
    cloud.removeAll { withdrawing.contains($0) }
    if let profile, !profiles.contains(profile) { profiles.append(profile) }
    _ = try store.setMailAssistance(owner: account, profiles: profiles, privateCloud: cloud)
  }
}

extension DraftAccess {
  public func imap(connection: String, generation: String) throws -> GmailMailboxAccess {
    _ = try verified(connection, generation: generation, provider: .imap)
    return try GmailMailboxAccess(
      store: store, gate: gate, account: account, connection: connection, provider: .imap)
  }

  /// Whether SMTP can carry this address, by the rules of the client that would submit it.
  public nonisolated static func carries(_ address: String) -> Bool {
    SwiftMailSmtp.carries(address)
  }

  public func smtp(
    _ segments: [Segment], recipients: [String], connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .imap)
      do {
        _ = try await store.imapSend(
          segments: values(segments), recipients: recipients,
          connection: connection, address: address, generation: generation, permitted: permitted,
          gate: gate)
      } catch SmtpFailure.authentication {
        // A new password can replace the refused one while the server answers.
        _ = try verified(connection, generation: generation, provider: .imap)
        throw RegistrationError.gmailUnavailable
      } catch SmtpFailure.rejected { throw Refusal.rejected }
    }
  }

  public enum Refusal: Error { case rejected }

  public func append(
    _ segments: [Segment], folder: String, session: String, connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .imap)
      _ = try await store.imapAppend(
        connection: connection, address: address, generation: generation,
        session: session, folder: folder, segments: values(segments), permitted: permitted,
        gate: gate)
    }
  }
}

// These documents share Drafts' account, Profile-generation check and offline access rules.
extension DraftAccess {
  public enum Collection: Sendable { case searches, pins, snoozes, templates }

  public func open(_ file: Collection) async throws -> (revision: Int, document: String?) {
    try await local { cache, owner in
      switch file {
      case .searches: try cache.openSavedSearchDocument(owner: owner)
      case .templates: try cache.openMailTemplateDocument(owner: owner)
      case .pins: try cache.openPinDocument(owner: owner)
      case .snoozes: try cache.openSnoozeDocument(owner: owner)
      }
    }
  }

  public func save(_ file: Collection, document: String, expected: Int) async throws -> Int {
    try await local { cache, owner in
      switch file {
      case .searches:
        try cache.commitSavedSearchDocument(
          owner: owner, expectedRevision: expected, document: document)
      case .templates:
        try cache.commitMailTemplateDocument(
          owner: owner, expectedRevision: expected, document: document)
      case .pins:
        try cache.commitPinDocument(owner: owner, expectedRevision: expected, document: document)
      case .snoozes:
        try cache.commitSnoozeDocument(
          owner: owner, expectedRevision: expected, document: document)
      }
    }
  }

  public func pull(_ file: Collection, known: [String]) async throws -> (
    records: [Record], unreadable: [String]
  ) {
    try await remote { sync in
      switch file {
      case .searches: try await sync.readRecords(SavedSearchRecord.self, known: known)
      case .templates: try await sync.readRecords(MailTemplateRecord.self, known: known)
      case .pins: try await sync.readRecords(PinsRecord.self, known: known)
      case .snoozes: try await sync.readRecords(ThreadSnoozeRecord.self, known: known)
      }
    }
  }

  public func push(_ file: Collection, id: String, version: Int, content: String, expected: Double?)
    async throws -> Double?
  {
    try await remote { sync in
      switch file {
      case .searches:
        try await sync.writeRecord(
          SavedSearchRecord(id: id, version: version, content: content), expected: expected)
      case .templates:
        try await sync.writeRecord(
          MailTemplateRecord(id: id, version: version, content: content), expected: expected)
      case .pins:
        try await sync.writeRecord(
          PinsRecord(id: id, version: version, content: content), expected: expected)
      case .snoozes:
        try await sync.writeRecord(
          ThreadSnoozeRecord(id: id, version: version, content: content), expected: expected)
      }
    }
  }
}

// The recent searches share the same rules, but no record type, so nothing can synchronize them.
extension DraftAccess {
  public func recentSearches() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openRecentSearchDocument(owner: $1) }
  }

  public func saveRecentSearches(_ document: String, expected: Int) async throws -> Int {
    try await local {
      try $0.commitRecentSearchDocument(owner: $1, expectedRevision: expected, document: document)
    }
  }
}
