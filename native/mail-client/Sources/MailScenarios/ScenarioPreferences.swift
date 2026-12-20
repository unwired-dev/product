import MailDomain

/// The synthetic account's Reading document. Each simulated device has its own local copy.
@MainActor public final class ScenarioPreferences: PreferenceOperations {
  public final class Sync {
    var records = [String: PublishedPreferences]()
    public init() {}
  }

  private let sync: Sync
  public var offline = false
  public var refuseSave = false
  public var beforeAcquire: (() async -> Void)?
  public var beforeSave: (() async throws -> Void)?
  private var local: StoredPreferences = (0, nil)

  public init(sync: Sync = Sync()) { self.sync = sync }

  public func open(_ file: PreferenceFile, account: String) throws -> StoredPreferences {
    guard file == .reading else { throw SyncFailure.rejected }
    return local
  }

  public func save(_ file: PreferenceFile, account: String, revision: Int, document: String)
    async throws -> Int
  {
    try await beforeSave?()
    guard file == .reading, !refuseSave, revision == local.revision else {
      throw SyncFailure.changed
    }
    local = (revision + 1, document)
    return local.revision
  }

  public func pull(_ file: PreferenceFile, account: String, profile: String) throws
    -> PublishedPreferences?
  {
    guard !offline else { throw SyncFailure.rejected }
    return sync.records[profile]
  }

  public func push(
    _ file: PreferenceFile, account: String, profile: String, document: String,
    over previous: PublishedPreferences?
  ) throws -> Bool {
    guard !offline else { throw SyncFailure.rejected }
    guard sync.records[profile]?.version == previous?.version else { return false }
    let version = (previous?.version ?? 0) + 1
    sync.records[profile] = (version, Double(version), document)
    return true
  }

  public func beginPreferences(account: String, profile: String) {}
  public func acquirePreferences(account: String, profile: String) async throws {
    await beforeAcquire?()
    try Task.checkCancellation()
  }
  public func endPreferences() {}
  public func profiles(account: String) -> [ProfileDetails] { [] }
  public func editProfile(
    account: String, profile: ProfileDetails, creating: Bool, settling: Set<String>
  ) throws { throw SyncFailure.rejected }
  public func requireProfileSupport() throws { throw SyncFailure.rejected }
  public func publishProfiles() throws { throw SyncFailure.rejected }
  public func badges(profile: String) -> Bool { false }
  public func setBadges(_ enabled: Bool, profile: String) {}
}
