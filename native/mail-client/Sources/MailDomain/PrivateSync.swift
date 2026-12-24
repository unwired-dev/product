public struct TrustedDeviceSummary: Sendable, Identifiable {
  public let id, name: String
  public let kind: String?
  public let registeredAt: Double
  public let activeAt: Double?
  public let current: Bool

  public init(
    id: String, name: String, kind: String?, registeredAt: Double, activeAt: Double?, current: Bool
  ) {
    self.id = id
    self.name = name
    self.kind = kind
    self.registeredAt = registeredAt
    self.activeAt = activeAt
    self.current = current
  }
}

public struct DeviceTrust: Sendable {
  public let pending: Bool
  public let initialized: Bool?
  public let deviceKey: Bool
  public let enrolling: Bool
  public let epoch: Int?
  public let published: Bool
  public let backupRequired: Bool
  public let replacing: Bool
  public let removalSubmitted: Bool?

  public init(
    pending: Bool, initialized: Bool?, deviceKey: Bool, enrolling: Bool, epoch: Int?,
    published: Bool, backupRequired: Bool, replacing: Bool, removalSubmitted: Bool?
  ) {
    self.pending = pending
    self.initialized = initialized
    self.deviceKey = deviceKey
    self.enrolling = enrolling
    self.epoch = epoch
    self.published = published
    self.backupRequired = backupRequired
    self.replacing = replacing
    self.removalSubmitted = removalSubmitted
  }
}

public enum EnrollmentCollection { case waiting, renew, stored }
public enum SyncFailure: Error {
  case changed, rotationRequired, recoveryRequired, rejected
  /// Another Trusted Device runs a version that cannot keep Profiles apart.
  case upgradeRequired
}

public typealias SyncConnection = (
  id: MailboxScope.Connection.ID, record: String, epoch: String?, published: Bool, fresh: Bool,
  usable: Bool, observed: String?
)
public typealias SyncRemoval = (record: String, epoch: String?)
public typealias SyncedDescriptor = (
  revision: Double, readable: Bool, epoch: String?, removed: Bool, matchesAddress: Bool
)

@MainActor public protocol PrivateSyncOperations: AnyObject {
  func beginSync() throws
  func finishSync()
  func trust() throws -> DeviceTrust
  func initializeKeys() async throws -> Bool
  func confirmBackup(_ entry: String) throws
  func prepareRecoveryKey() async throws -> (key: String, revision: Double?)
  func confirmsRecoveryKey(_ key: String, _ entry: String) -> Bool
  func replaceRecoveryKey(_ key: String, preparedAt revision: Double?) async throws
  func reenroll() async throws
  func requestEnrollment() async throws
  func collectEnrollment() async throws -> EnrollmentCollection
  func confirmAdmission() async throws -> Bool
  func readsAsRecoveryKey(_ entry: String) -> Bool
  func recover(_ entry: String) async throws
  func roster() async throws -> (pending: [String], trusted: [TrustedDeviceSummary])
  func answer(_ id: String, code: String?) async throws
  @discardableResult func catchUp() async throws -> (proposal: String, current: Bool)?
  func prepareRemoval(_ target: String) async throws
  func activateRemoval(_ entry: String, proposal: String) async throws -> Bool
  func discardRemoval(proposal: String) throws

  func localMailboxes() throws -> (connections: [SyncConnection], removals: [SyncRemoval])
  func descriptors(readback: Bool) async throws -> [String: SyncedDescriptor]
  func publish(_ record: String, epoch: String, removed: Bool, revision: Double?) async throws
    -> SyncedDescriptor
  func checkpoint(_ id: MailboxScope.Connection.ID, epoch: String?, published: Bool) throws
  func settleRemovals(_ records: [String]) async throws
  func purgeMailbox(_ id: MailboxScope.Connection.ID) async throws

  func refreshProfiles() async throws
  func reportActivity() async throws
  /// Nil while the connection is quarantined.
  func assignedProfile(_ connection: MailboxScope.Connection.ID) throws -> String?
  func assign(_ connection: MailboxScope.Connection.ID, to profile: String) async throws -> Bool
  func chooseSignature(
    _ scope: MailboxScope, address: String, text: String?, replacing: Double?,
    descriptorRevision: Double
  ) async throws
  func chooseSender(
    _ scope: MailboxScope, address: String, descriptorRevision: Double, replacing: String?)
    async throws
}
