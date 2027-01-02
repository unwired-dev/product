import Foundation
import Testing

@testable import PrivateInbox

// The sequencing of sign-out and Product Account deletion moved to TypeScript
// (packages/mail-core/test/registration-flow.test.ts). Each retired flow test names its replacement:
// - interruptedRemovalNeverReopensAccessAndResumesAcknowledgedCleanup: "never reopens … access during
//   an unanswered … and resumes acknowledged cleanup" and "keeps a … deletion pending when a retry
//   is refused before fencing anything"
// - signingOutUnregistersFirstAndAnotherAccountSeesNothingOfTheLast: "signs out only after
//   unregistering and never before the Recovery Key is backed up", plus purge below
// - appleSignOutAsksAppleAgainForTheSameIdentity: "asks Apple again for the same identity before
//   signing out"
// - expiredPendingDeviceDeletesWithExistingProofOrRenewsMissingProof: "deletes from an expired
//   Pending Device with its existing proof" and "renews a missing Pending Device proof before
//   recording deletion intent"
// - deletionNeedsAFreshSignInAndEveryReachableDevicePurges: "deletes only after a fresh sign-in and
//   purges every device that reaches the account"
// Native code keeps the Keychain work: recording removal intent, protecting the Recovery Key and
// purging everything the device held.

private func removalDevice() -> DeviceKeychain {
  DeviceKeychain(service: "dev.unwired.account-removal.tests.\(UUID().uuidString)")
}

private func removeItems(_ keys: DeviceKeychain, accounts: [String]) {
  try? keys.remove("registration")
  for account in accounts {
    try? keys.remove("product-sync." + account)
    try? keys.remove("product-sync-enrollment." + account)
    try? keys.remove("mail-assistance." + account)
  }
}

private func holdsNothing(_ keys: DeviceKeychain, account: String) throws -> Bool {
  try keys.read("registration") == nil && keys.read("product-sync." + account) == nil
    && keys.read("product-sync-enrollment." + account) == nil
    && keys.read("mail-assistance." + account) == nil
}

private final class ReportingRemovalOfflineProtocol: URLProtocol, @unchecked Sendable {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
  }
  override func stopLoading() {}
}

extension PrivateInboxTests {
  @Test(
    .enabled(
      if: ProcessInfo.processInfo.environment["UNWIRED_KEYCHAIN_TESTS"] == "1",
      "Requires an entitled native Keychain host.")) @MainActor
  func accountPurgePreservesIndependentReportingDeletionCredential() async throws {
    let service = "dev.unwired.reporting-removal.tests.\(UUID().uuidString)"
    let accountKeys = DeviceKeychain(service: service + ".account")
    let reportingKeys = DeviceKeychain(service: service + ".reporting")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      try? accountKeys.remove("registration")
      try? reportingKeys.remove("installation")
      try? FileManager.default.removeItem(at: directory)
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ReportingRemovalOfflineProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let reporting = ErrorReportingStore(
      persistence: ReportingPersistence(keys: reportingKeys),
      directory: directory, base: URL(string: "https://synthetic.convex.cloud")!, available: true,
      nativeQualified: false,
      metadata: ReportingMetadata(
        appNamespace: "dev.unwired.mail", platform: "macos", appVersion: "1", build: "1",
        osVersion: "27", channel: "qualification"),
      collector: SentryReportingCollector(cache: directory.appending(path: "collector")),
      session: session)
    _ = try reporting.consent(enabled: true, renewIdentity: false)
    let beforeData = try #require(try reportingKeys.read("installation"))
    let before = try #require(try JSONSerialization.jsonObject(with: beforeData) as? [String: Any])
    let store = SyntheticProductSyncBackend().store(
      keys: accountKeys, google: SyntheticGoogleRegistrationProvider())
    store.stopErrorReporting = { try reporting.disableForAccountRemoval() }
    _ = try await store.signIn()
    try await store.purge(notice: "signed-out")
    let afterData = try #require(try reportingKeys.read("installation"))
    let after = try #require(try JSONSerialization.jsonObject(with: afterData) as? [String: Any])
    #expect(after["enabled"] as? Bool == false)
    #expect(after["installationId"] as? String == before["installationId"] as? String)
    #expect(after["credential"] as? String == before["credential"] as? String)
    #expect(try accountKeys.read("registration") == nil)
  }

  @Test(
    .enabled(
      if: ProcessInfo.processInfo.environment["UNWIRED_KEYCHAIN_TESTS"] == "1",
      "Requires an entitled native Keychain host.")) @MainActor
  func accountPurgeWaitsForDurableReportingWithdrawalAndRetries() async throws {
    let keys = removalDevice()
    let account = "account-synthetic-product-subject"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      removeItems(keys, accounts: [account])
      try? keys.remove("product-sync-device-key." + account)
      try? FileManager.default.removeItem(at: directory)
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ReportingRemovalOfflineProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    var reportingData: Data?
    var locked = false
    let reporting = ErrorReportingStore(
      persistence: ReportingPersistence(
        read: {
          if locked { throw PrivateInboxError.locked }
          return reportingData
        },
        write: {
          if locked { throw PrivateInboxError.locked }
          reportingData = $0
        }),
      directory: directory, base: URL(string: "https://synthetic.convex.cloud")!, available: true,
      nativeQualified: false,
      metadata: ReportingMetadata(
        appNamespace: "dev.unwired.mail", platform: "macos", appVersion: "1", build: "1",
        osVersion: "27", channel: "qualification"),
      collector: SentryReportingCollector(cache: directory.appending(path: "collector")),
      session: session)
    _ = try reporting.consent(enabled: true, renewIdentity: false)
    let before = reportingData
    let store = SyntheticProductSyncBackend().store(
      keys: keys, google: SyntheticGoogleRegistrationProvider())
    _ = try await store.signIn()
    var saved = try store.saved()
    saved.accountRemoval = AccountRemovalState(operation: .signOut, acknowledged: true)
    try store.save(saved)
    store.stopErrorReporting = { try reporting.disableForAccountRemoval() }
    try Data("blocked directory".utf8).write(to: directory)
    locked = true
    #expect(throws: (any Error).self) { try store.recordRemoval(.signOut) }
    #expect(throws: (any Error).self) { try store.endSession() }
    await #expect(throws: (any Error).self) { try await store.purge(notice: "signed-out") }
    #expect(try store.load()?.accountRemoval?.acknowledged == true)
    #expect(store.session != nil)
    #expect(try keys.read("product-sync." + account) != nil)
    #expect(reportingData == before)
    #expect(reporting.read()["enabled"] as? Bool == false)
    try FileManager.default.removeItem(at: directory)
    try await store.purge(notice: "signed-out")
    #expect(try holdsNothing(keys, account: account))
    #expect(store.session == nil)
    #expect(reportingData == before)
    locked = false
    #expect(reporting.read()["enabled"] as? Bool == false)
    let afterData = try #require(reportingData)
    let after = try #require(try JSONSerialization.jsonObject(with: afterData) as? [String: Any])
    let beforeData = try #require(before)
    let original = try #require(
      try JSONSerialization.jsonObject(with: beforeData) as? [String: Any])
    #expect(after["installationId"] as? String == original["installationId"] as? String)
    #expect(after["credential"] as? String == original["credential"] as? String)
  }

  @Test(arguments: ["signed-out", "deleted", "revoked"]) @MainActor
  func purgingKeepsNothingOfTheProductAccount(_ notice: String) async throws {
    let keys = removalDevice()
    let account = "account-synthetic-product-subject"
    defer { removeItems(keys, accounts: [account]) }
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let store = SyntheticProductSyncBackend().store(keys: keys, google: google)
    _ = try await store.signIn()
    #expect(try await store.authorizeGmail()["kind"] == "connected")
    try keys.save(Data("pending approval".utf8), account: store.enrollmentAccount(account))
    #expect(try keys.read("product-sync." + account) != nil)
    // Mail Assistance Enablement belongs to this Product Account alone.
    #expect(try store.mailAssistance()["profiles"] as? [String] == [])
    #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try store.setMailAssistance(owner: "account-other", profiles: ["default"], privateCloud: [])
    }
    // An item saved before Private Cloud consent never permits Private Cloud Mail Assistance.
    try keys.save(
      JSONEncoder().encode(["default"]), account: store.mailAssistanceAccount(account))
    #expect(try store.mailAssistance()["profiles"] as? [String] == ["default"])
    #expect(try store.mailAssistance()["privateCloud"] as? [String] == [])
    _ = try store.setMailAssistance(
      owner: account, profiles: ["default"], privateCloud: ["default"])
    #expect(try store.mailAssistance()["owner"] as? String == account)
    #expect(try store.mailAssistance()["profiles"] as? [String] == ["default"])
    #expect(try store.mailAssistance()["privateCloud"] as? [String] == ["default"])
    // Its Profiles' Badge and sound choices name ids another Product Account reuses.
    UserDefaults.standard.set(["default"], forKey: RegistrationStore.notificationProfilesOffKey)
    #expect(!store.owners.epochs.isEmpty)
    try await store.purge(notice: notice)
    #expect(store.owners.profiles == nil && store.owners.epochs.isEmpty)
    #expect(try holdsNothing(keys, account: account))
    #expect(
      UserDefaults.standard.object(forKey: RegistrationStore.notificationProfilesOffKey) == nil)
    #expect(try store.mailAssistance()["owner"] is NSNull)
    #expect(store.session == nil)
    #expect(store.identity == nil)
    #expect(store.mailboxAuthorization == nil)
    #expect(store.verifiedMailboxes.isEmpty)
    #expect(try store.registration() == nil)
  }

  @Test @MainActor func signOutPreparationProtectsTheRecoveryKeyAndRecordsIntent() async throws {
    let keys = removalDevice()
    let account = "account-synthetic-product-subject"
    defer { removeItems(keys, accounts: [account]) }
    let google = SyntheticGoogleRegistrationProvider()
    let store = SyntheticProductSyncBackend().store(keys: keys, google: google)
    let shown = try #require(try await store.signIn()["recoveryKey"])
    _ = try await store.signInIdentity(.google, hint: true)
    // Signing out cannot discard the only Recovery Key before its backup is confirmed.
    #expect(try store.prepareSignOut() == false)
    _ = try store.flowConfirmRecoveryKey(String(shown.suffix(4)))
    #expect(try store.prepareSignOut() == true)
    // Another identity cannot sign this account out.
    google.subject = "synthetic-other-subject"
    _ = try await store.signInIdentity(.google, hint: false)
    await #expect(throws: RegistrationError.invalidIdentity) { try await store.prepareSignOut() }
    // Removal intent is recorded before the backend request and can be withdrawn after a refusal.
    #expect(throws: RegistrationError.unavailable) { try store.recordRemoval(.revoked) }
    try store.recordRemoval(.signOut)
    #expect(try store.load()?.accountRemoval?.operation == .signOut)
    #expect(try store.load()?.accountRemoval?.acknowledged == false)
    #expect(
      (try store.registration()?["removal"] as? [String: Any])?["operation"] as? String
        == "signOut")
    // An account being removed permits no assistance.
    #expect(try store.mailAssistance()["owner"] is NSNull)
    #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try store.setMailAssistance(owner: account, profiles: ["default"], privateCloud: [])
    }
    try store.recordRemoval(nil)
    #expect(try store.load()?.accountRemoval == nil)
    #expect(try keys.read("product-sync." + account) != nil)
  }
}
