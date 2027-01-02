public enum PreferenceFile: String, CaseIterable, Sendable {
  case inbox, reading, compose, blocked, rules
}

public typealias StoredPreferences = (revision: Int, document: String?)
public typealias PublishedPreferences = (version: Int, updatedAt: Double, document: String)
/// `competing` holds another device's value for each contested field, empty where it cleared one.
public typealias ProfileDetails = (
  id: String, name: String, color: String?, icon: String?, pending: Bool,
  competing: [String: String]?
)

@MainActor public protocol PreferenceOperations: AnyObject {
  func beginPreferences(account: String, profile: String) throws
  func acquirePreferences(account: String, profile: String) async throws
  func endPreferences()
  func profiles(account: String) throws -> [ProfileDetails]
  func editProfile(
    account: String, profile: ProfileDetails, creating: Bool, settling: Set<String>) throws
  func requireProfileSupport() async throws
  func publishProfiles() async throws
  func badges(profile: String) -> Bool
  func setBadges(_ enabled: Bool, profile: String)
  func open(_ file: PreferenceFile, account: String) async throws -> StoredPreferences
  @discardableResult func save(
    _ file: PreferenceFile, account: String, revision: Int, document: String
  ) async throws -> Int
  func pull(_ file: PreferenceFile, account: String, profile: String) async throws
    -> PublishedPreferences?
  func push(
    _ file: PreferenceFile, account: String, profile: String, document: String,
    over previous: PublishedPreferences?
  ) async throws -> Bool
}
