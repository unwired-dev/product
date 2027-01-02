import MailDomain
import PrivateInbox

extension AppleSession: PrivateSyncOperations {
  public func beginSync() throws { try read(vault.beginSync) }
  public func finishSync() { vault.finishSync() }
  public func trust() throws -> DeviceTrust {
    let value = try read(vault.trust)
    return DeviceTrust(
      pending: value.pending, initialized: value.initialized, deviceKey: value.deviceKey,
      enrolling: value.enrolling, epoch: value.epoch, published: value.published,
      backupRequired: value.backupRequired, replacing: value.replacing,
      removalSubmitted: value.removalSubmitted)
  }
  public func initializeKeys() async throws -> Bool { try await run(vault.initializeKeys) }
  public func confirmBackup(_ entry: String) throws {
    do { try vault.confirmBackup(entry) } catch RegistrationError.recoveryKeyMismatch {
      throw SyncFailure.rejected
    } catch { throw Self.sessionFailure(error) }
  }
  public func prepareRecoveryKey() async throws -> (key: String, revision: Double?) {
    try await run(vault.prepareRecoveryKey)
  }
  public func awaitsReplacement(_ key: String) throws -> Bool {
    try read { try vault.awaitsReplacement(key) }
  }
  public func confirmsRecoveryKey(_ key: String, _ entry: String) -> Bool {
    vault.confirmsRecoveryKey(key, entry)
  }
  public func replaceRecoveryKey(_ key: String, preparedAt revision: Double?) async throws {
    try await run { try await vault.replaceRecoveryKey(key, preparedAt: revision) }
  }
  public func reenroll() async throws { try await run(vault.reenroll) }
  public func requestEnrollment() async throws { try await run(vault.requestEnrollment) }
  public func collectEnrollment() async throws -> EnrollmentCollection {
    switch try await run(vault.collectEnrollment) {
    case .waiting: .waiting
    case .renew: .renew
    case .stored: .stored
    }
  }
  public func confirmAdmission() async throws -> Bool { try await run(vault.confirmAdmission) }
  public func readsAsRecoveryKey(_ entry: String) -> Bool { vault.readsAsRecoveryKey(entry) }
  public func recover(_ entry: String) async throws {
    try await run { try await vault.recover(entry) }
  }
  public func roster() async throws -> (pending: [String], trusted: [TrustedDeviceSummary]) {
    let roster = try await run(vault.roster)
    return (
      roster.pending,
      roster.trusted.map {
        TrustedDeviceSummary(
          id: $0.id, name: $0.name, kind: $0.kind,
          registeredAt: $0.registeredAt, activeAt: $0.activeAt, current: $0.current)
      }
    )
  }
  public func contactEmail(account: MailboxScope.Account) throws -> String? {
    try read { try vault.contactEmail(account: account.id) }
  }
  public func answer(_ id: String, code: String?) async throws {
    try await run { try await vault.answer(id, code: code) }
  }
  @discardableResult public func catchUp() async throws -> (proposal: String, current: Bool)? {
    try await run(vault.catchUp)
  }
  public func prepareRemoval(_ target: String) async throws {
    try await run { try await vault.prepareRemoval(target) }
  }
  public func preparedRemoval(account: MailboxScope.Account) throws -> (
    device: String, proposal: String, submitted: Bool
  )? {
    try read { try vault.preparedRemoval(account: account.id) }
  }
  public func supersededRemoval(account: MailboxScope.Account, acknowledging shown: String? = nil)
    throws -> String?
  {
    try read { try vault.supersededRemoval(account: account.id, acknowledging: shown) }
  }
  public func activateRemoval(_ entry: String, proposal: String) async throws -> Bool {
    try await run { try await vault.activateRemoval(entry, proposal: proposal) }
  }
  public func discardRemoval(proposal: String) throws {
    try read { try vault.discardRemoval(proposal: proposal) }
  }

  public func localMailboxes() throws -> (connections: [SyncConnection], removals: [SyncRemoval]) {
    let local = try read(vault.localMailboxes)
    return (
      try local.connections.map {
        (
          try Self.connection($0.id), $0.record, $0.epoch, $0.published, $0.fresh, $0.usable,
          $0.observed
        )
      }, local.removals
    )
  }
  public func descriptors(readback: Bool) async throws -> [String: SyncedDescriptor] {
    try await run { try await vault.descriptors(readback: readback) }
  }
  public func publish(_ record: String, epoch: String, removed: Bool, revision: Double?)
    async throws -> SyncedDescriptor
  {
    try await run {
      try await vault.publish(record, epoch: epoch, removed: removed, revision: revision)
    }
  }
  public func checkpoint(_ id: MailboxScope.Connection.ID, epoch: String?, published: Bool) throws {
    try read { try vault.checkpoint(id.rawValue, epoch: epoch, published: published) }
  }
  public func settleRemovals(_ records: [String]) async throws {
    try await run { try await vault.settleRemovals(records) }
  }
  public func purgeMailbox(_ id: MailboxScope.Connection.ID) async throws {
    try await run { try await vault.purgeMailbox(id.rawValue) }
  }
  public func refreshProfiles() async throws { try await run(vault.refreshProfiles) }
  public func reportActivity() async throws { try await run(vault.reportActivity) }
  public func onProfilesChanged(_ work: @escaping @MainActor () -> Void) {
    vault.onProfilesChanged(work)
  }
  public func assignedProfile(_ connection: MailboxScope.Connection.ID) throws -> String? {
    try read { try vault.assignedProfile(connection.rawValue) }
  }
  public func mailboxAddress(_ connection: MailboxScope.Connection.ID) throws -> String? {
    try read { try vault.mailboxAddress(connection.rawValue) }
  }
  public func assign(_ connection: MailboxScope.Connection.ID, to profile: String) async throws
    -> Bool
  {
    try await run { try await vault.assign(connection.rawValue, to: profile) }
  }
  public func senderRevisions(account: MailboxScope.Account) throws -> [String: String] {
    try read { try vault.senderRevisions(account: account.id) }
  }
  public func signature(_ scope: MailboxScope, address: String) throws -> (
    text: String?, revision: Double?
  ) {
    guard let epoch = scope.connection.epoch else { throw SyncFailure.changed }
    return try read {
      try vault.signature(
        scope.connection.id.rawValue, account: scope.account.id, epoch: epoch,
        generation: scope.generation, address: address)
    }
  }

  public func chooseSignature(
    _ scope: MailboxScope, address: String, text: String?, replacing: Double?,
    descriptorRevision: Double
  ) async throws {
    guard let epoch = scope.connection.epoch else { throw SyncFailure.changed }
    try await run {
      try await vault.chooseSignature(
        scope.connection.id.rawValue, account: scope.account.id,
        epoch: epoch, generation: scope.generation, address: address, text: text,
        replacing: replacing, descriptorRevision: descriptorRevision)
    }
  }

  public func chooseSender(
    _ scope: MailboxScope, address: String, descriptorRevision: Double,
    replacing: String?
  ) async throws {
    guard let profile = scope.profile, let epoch = scope.connection.epoch else {
      throw SyncFailure.changed
    }
    try await run {
      try await vault.chooseSender(
        scope.connection.id.rawValue, account: scope.account.id, profile: profile,
        epoch: epoch, generation: scope.generation, address: address,
        descriptorRevision: descriptorRevision,
        replacing: replacing)
    }
  }

  public func backupPrompt(account: MailboxScope.Account) throws -> (
    enrollment: String?, recovery: String?
  ) {
    try read { try vault.backupPrompt(account: account.id) }
  }
  /// The account's first Recovery Key until it is confirmed. A prepared removal's key is not one.
  public func firstRecoveryKey(account: MailboxScope.Account) throws -> String? {
    guard try preparedRemoval(account: account) == nil else { return nil }
    return try backupPrompt(account: account).recovery
  }
}

extension AppleSession {
  public func mailbox(
    account: MailboxScope.Account, connection: MailboxScope.Connection.ID, profile: String?
  ) throws -> AppleMailbox {
    do {
      return try AppleMailbox(
        vault.mailbox(account: account.id, connection: connection.rawValue, profile: profile))
    } catch { throw failure(error) }
  }
}
