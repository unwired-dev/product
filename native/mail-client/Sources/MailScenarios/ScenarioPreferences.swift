import MailDomain

/// The synthetic account's Reading and Inbox documents. Each simulated device has its own local copy.
@MainActor public final class ScenarioPreferences: PreferenceOperations {
  public final class Sync {
    var records = [String: PublishedPreferences]()
    public init() {}
  }

  private let sync: Sync
  public var offline = false
  public var refuseSave = false
  /// Another command holds the session gate. Only `beforeAcquire` waits for it.
  public var busy = false
  public var beforeAcquire: (() async -> Void)?
  public var beforePush: (() async throws -> Void)?
  public var beforeSave: (() async throws -> Void)?
  private var local = [PreferenceFile: StoredPreferences]()

  public init(sync: Sync = Sync()) { self.sync = sync }

  public func open(_ file: PreferenceFile, account: String) throws -> StoredPreferences {
    guard file == .reading || file == .inbox || file == .rules else { throw SyncFailure.rejected }
    return local[file] ?? (0, nil)
  }

  public func save(_ file: PreferenceFile, account: String, revision: Int, document: String)
    async throws -> Int
  {
    try await beforeSave?()
    guard !refuseSave, revision == (try open(file, account: account)).revision else {
      throw SyncFailure.changed
    }
    local[file] = (revision + 1, document)
    return revision + 1
  }

  public func pull(_ file: PreferenceFile, account: String, profile: String) throws
    -> PublishedPreferences?
  {
    guard !offline else { throw SyncFailure.rejected }
    return sync.records[file.rawValue + ":" + profile]
  }

  public func push(
    _ file: PreferenceFile, account: String, profile: String, document: String,
    over previous: PublishedPreferences?
  ) async throws -> Bool {
    try await beforePush?()
    guard !offline else { throw SyncFailure.rejected }
    let key = file.rawValue + ":" + profile
    guard sync.records[key]?.version == previous?.version else { return false }
    let version = (previous?.version ?? 0) + 1
    sync.records[key] = (version, Double(version), document)
    return true
  }

  public func beginPreferences(account: String, profile: String) throws {
    if busy { throw SyncFailure.rejected }
  }
  public func acquirePreferences(account: String, profile: String) async throws {
    await beforeAcquire?()
    try Task.checkCancellation()
  }
  public func endPreferences() {}
  public var profiles = [ProfileDetails]()
  public func profiles(account: String) -> [ProfileDetails] { profiles }
  public func editProfile(
    account: String, profile: ProfileDetails, creating: Bool, settling: Set<String>
  ) throws { throw SyncFailure.rejected }
  public func requireProfileSupport() throws { throw SyncFailure.rejected }
  /// The Profiles that publishing learns from another device. Without any, it is refused.
  public var learned = [ProfileDetails]()
  public func publishProfiles() throws {
    guard !learned.isEmpty else { throw SyncFailure.rejected }
    profiles += learned
    learned = []
  }
  public func badges(profile: String) -> Bool { false }
  public func setBadges(_ enabled: Bool, profile: String) {}
}
