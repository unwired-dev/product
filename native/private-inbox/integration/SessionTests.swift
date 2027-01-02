import AppleAdapters
import Darwin
import Foundation
import MailDomain
import MailEngine
import MailPresentation
import Testing

@testable import PrivateInbox

// Substitute SDK and network responses only. Each new vault reopens the same Keychain item.
@MainActor private final class RegistrationFixture {
  let keys = DeviceKeychain(service: "dev.unwired.registration.tests.\(UUID().uuidString)")
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private(set) lazy var cache = PrivateInboxStore(
    directory: folder, service: keys.service, protectedDataAvailable: { true })
  let google = SyntheticGoogleRegistrationProvider()
  let apple = SyntheticAppleRegistrationProvider()
  var connections = 0
  var interrupted = false
  var pending = false
  var linked = false
  var deletedLinkAccount: String?
  var deletion: (Int, String)?
  var requests: [String] = []
  var revoked = false
  var loseSignOut = false

  func store() -> RegistrationStore {
    RegistrationStore(
      keys: keys, deployment: "https://example.convex.cloud", clientID: "test",
      provider: google, apple: apple, deviceRevoked: { [self] _ in revoked },
      transport: { [self] request in
        requests.append(request.path)
        let url = try RegistrationBackend.urlRequest(
          base: #require(URL(string: "https://example.convex.cloud")), request)
        let body = String(decoding: try #require(url.httpBody), as: UTF8.self)
        for secret in [
          google.subject, apple.subject, google.address, "synthetic-access-token",
          "synthetic-id-token",
        ] {
          #expect(!body.contains(secret))
        }
        #expect(
          url.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer synthetic-") == true)
        #expect(
          url.url?.host
            == (request.path.hasPrefix("/") ? "example.convex.site" : "example.convex.cloud"))
        switch request.path {
        case "/sign-in-links/request":
          let ticket = String(repeating: "a", count: 64)
          let provider = try #require(request.identity?.provider.rawValue)
          return (
            200,
            Data(
              #"{"status":"success","value":{"signInProviders":["\#(provider)"],"linkTicket":"\#(ticket)"}}"#
                .utf8)
          )
        case "/sign-in-links/complete":
          #expect(request.args["linkTicket"] as? String == String(repeating: "a", count: 64))
          if let deletedLinkAccount {
            return (
              403,
              Data(
                #"{"status":"error","errorData":{"code":"PRODUCT_ACCOUNT_DELETED","productAccountId":"\#(deletedLinkAccount)"}}"#
                  .utf8)
            )
          }
          if request.identity?.subject == "deleted-apple" {
            return (
              403, Data(#"{"status":"error","errorData":{"code":"PRODUCT_ACCOUNT_DELETED"}}"#.utf8)
            )
          }
          linked = true
          return (
            200,
            Data(
              #"{"status":"success","value":{"productAccountId":"account","signInProviders":["apple","google"]}}"#
                .utf8)
          )
        case "/product-account/delete":
          #expect(
            (request.args["authorizationCode"] != nil) == (request.identity?.provider == .apple))
          if request.identity?.subject == "deleted-apple" {
            return request.args["expectedProductAccountId"] as? String == "account"
              ? (403, Data()) : (200, Data(#"{"deleted":true}"#.utf8))
          }
          guard let deletion else { throw URLError(.timedOut) }
          return (deletion.0, Data(deletion.1.utf8))
        case "productAccount:unregisterTrustedDevice", "productAccount:unregisterPendingDevice":
          if loseSignOut { throw URLError(.timedOut) }
          return (200, Data(#"{"status":"success","value":{"registered":false}}"#.utf8))
        case "productSyncEnrollment:status":
          return (200, Data(#"{"status":"success","value":{"state":"expired"}}"#.utf8))
        default: throw RegistrationError.unavailable
        }
      },
      mailCache: cache,
      connect: { [self] identity, _, previous in
        connections += 1
        if identity.subject == "deleted-apple" { throw RegistrationError.deleted }
        if interrupted { throw URLError(.timedOut) }
        if let previous, previous.signInProviders?.contains(identity.provider) != true && !linked {
          throw RegistrationError.invalidIdentity
        }
        return ProductRegistrationReceipt(
          productAccountId: "account", trustedDeviceId: "device",
          trustedDeviceCredential: String(repeating: "c", count: 64), pending: pending,
          signInProviders: linked ? [.google, .apple] : [identity.provider])
      })
  }

  func engine() -> SessionCoordinator { SessionCoordinator(AppleSession(SessionVault(store()))) }

  func cleanup() {
    try? keys.remove("registration")
    try? DeviceKeychain(service: keys.service + ".database").remove("encryption-key")
    try? FileManager.default.removeItem(at: folder)
  }

  func cancel(_ provider: ProductProvider, _ enabled: Bool) {
    if provider == .apple {
      apple.outcome = enabled ? .cancelled : nil
    } else {
      google.outcome = enabled ? .cancelled : nil
    }
  }
}

extension PrivateInboxTests {
  #if os(macOS)
    // A process keeps the installation it opened until it ends, so test.zsh runs each of these two
    // in a StorageHost of its own.
    private static let ownProcess =
      ProcessInfo.processInfo.environment["UNWIRED_OWN_PROCESS"] != nil

    @Test(.enabled(if: ownProcess)) @MainActor
    func originalInstallationReachesSignIn() async throws {
      let identifier = try #require(Bundle.main.bundleIdentifier)
      try #require(identifier == "dev.unwired.storage-probe.StorageHost")
      let picks = PrivateInboxStore.Staging.application.pickedDraftFiles
      try FileManager.default.createDirectory(at: picks, withIntermediateDirectories: true)
      let adapter = try await AppleSession(
        window: { nil },
        withdrawNotifications: { _ in Issue.record("Withdrew the account's notifications") })
      #expect(try adapter.state() == .signedOut(nil))
      #expect(!AppleSession.canSeparate)
      #expect(!FileManager.default.fileExists(atPath: picks.path))
    }

    @Test(.enabled(if: ownProcess)) @MainActor
    func separateStorageWaitsForARunningOwner() async throws {
      let identifier = try #require(Bundle.main.bundleIdentifier)
      try #require(identifier == "dev.unwired.storage-probe.StorageHost")
      let support = URL.applicationSupportDirectory
      let original = support.appending(path: identifier).appending(path: "PrivateInbox")
      let selection = DeviceKeychain(service: identifier + ".swift-storage")
      let picks = PrivateInboxStore.Staging.application.pickedDraftFiles
      let pick = picks.appending(path: "pasted")
      let preview = original.appending(path: "attachments").appending(path: "preview")
      defer {
        try? selection.remove("separate")
        for url in [picks, original, support.appending(path: identifier + ".swift")] {
          try? FileManager.default.removeItem(at: url)
        }
      }
      for file in [pick, preview] {
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: file)
      }
      // A lock on another descriptor excludes this process as it would exclude another one.
      let descriptor = Darwin.open(
        original.appending(path: "writer.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
      try #require(descriptor >= 0)
      defer { close(descriptor) }
      try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
      var withdrawn = 0
      func open() async throws -> AppleSession {
        try await AppleSession(window: { nil }, withdrawNotifications: { _ in withdrawn += 1 })
      }
      await #expect(throws: AppleSession.StartupFailure.storage) { _ = try await open() }
      #expect(!AppleSession.canSeparate)
      await #expect(throws: AppleSession.StartupFailure.storage) {
        try await AppleSession.useSeparateStorage()
      }
      try #require(flock(descriptor, LOCK_UN) == 0)
      #expect(AppleSession.canSeparate)
      try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
      #expect(try selection.read("separate") == nil)
      // The next attempt must follow a choice that another process saved, once that process ends.
      try DeviceKeychain(service: selection.service, items: .init(DeviceKeychain.SystemKeychain()))
        .insert(Data([1]), account: "separate")
      // An opener that read the earlier choice must notice once it has the lock.
      try #require(flock(descriptor, LOCK_UN) == 0)
      await #expect(throws: SessionVault.OpeningError.choiceChanged) {
        try await PrivateInboxStore.applicationStore(runtime: .swift)
      }
      try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
      for file in [pick, preview] {
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: file)
      }
      await #expect(throws: AppleSession.StartupFailure.storage) { _ = try await open() }
      #expect(!AppleSession.canSeparate)
      #expect(withdrawn == 0)
      #expect(FileManager.default.fileExists(atPath: pick.path))
      #expect(FileManager.default.fileExists(atPath: preview.path))
      try #require(flock(descriptor, LOCK_UN) == 0)
      // In either client, a failed open must not hide what another process writes before the next.
      let other = DeviceKeychain.Items(DeviceKeychain.SystemKeychain())
      for (runtime, installation) in [
        (PrivateInboxStore.Runtime.bridge, identifier), (.swift, identifier + ".swift"),
      ] {
        let database = DeviceKeychain(
          service: installation + ".private-inbox.database", items: other)
        let registration = DeviceKeychain(
          service: installation + ".google-registration", items: other)
        defer {
          try? database.remove("encryption-key")
          try? registration.remove("registration")
        }
        try database.insert(Data([1]), account: "encryption-key")
        await #expect(throws: PrivateInboxError.unavailable) {
          try await PrivateInboxStore.applicationStore(runtime: runtime)
        }
        try database.remove("encryption-key")
        try registration.insert(
          JSONEncoder().encode(
            SavedRegistration(
              deployment: "https://previous.invalid", clientID: "previous",
              deviceIdentifier: "installation", subject: "synthetic",
              identityCredential: Data([1]))),
          account: "registration")
        await #expect(throws: RegistrationError.unavailable) {
          try await PrivateInboxStore.applicationStore(runtime: runtime)
        }
      }
      #expect(try await open().state() == .signedOut(nil))
      #expect(withdrawn == 1)
      #expect(!FileManager.default.fileExists(atPath: pick.path))
      #expect(!FileManager.default.fileExists(atPath: preview.path))
      // This process now keeps every other one out of both installations.
      #expect(flock(descriptor, LOCK_EX | LOCK_NB) != 0)
    }
  #endif

  @Test @MainActor func freshInstallationReachesSignIn() async throws {
    let identifier = try #require(Bundle.main.bundleIdentifier)
    try #require(identifier == "dev.unwired.storage-probe.StorageHost")
    // Keychain items can outlive an install. Distinguish an unreadable registration from
    // an empty one with an orphaned mailbox key. Neither may be reset to admit a writer.
    let selection = DeviceKeychain(service: identifier + ".swift-storage")
    let cache = URL.applicationSupportDirectory.appending(path: identifier + ".swift").appending(
      path: "PrivateInbox")
    try #require(!FileManager.default.fileExists(atPath: cache.path))
    do {
      try selection.insert(Data([0]), account: "separate")
      defer {
        try? selection.remove("separate")
        try? FileManager.default.removeItem(at: cache)
      }
      let previews = cache.appending(path: "attachments")
      try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
      try Data([1]).write(to: previews.appending(path: "preview"))
      await #expect(throws: AppleSession.StartupFailure.keychain) {
        try await AppleSession(
          window: { nil }, signedOut: { Issue.record("Opened an unselected account") },
          withdrawNotifications: { _ in })
      }
      #expect(!AppleSession.canSeparate)
      #expect(!FileManager.default.fileExists(atPath: previews.path))
    }
    let malformed = Data([1])
    for (service, account, failure) in [
      (".google-registration", "registration", AppleSession.StartupFailure.registration),
      (".private-inbox.database", "encryption-key", .storage),
    ] {
      let keys = DeviceKeychain(service: identifier + service)
      try keys.insert(malformed, account: account)
      defer { try? keys.remove(account) }
      var offeredSignIn = false
      await #expect(throws: failure) {
        try await AppleSession(
          window: { nil }, signedOut: { offeredSignIn = true }, withdrawNotifications: { _ in })
      }
      #if os(iOS)
        #expect(offeredSignIn == (failure == .storage))
      #else
        #expect(!offeredSignIn)
      #endif
      #expect(try keys.read(account) == malformed)
    }
    // Upgrade over a different deployment. Never send this receipt to the new backend.
    let legacy = URL.applicationSupportDirectory.appending(path: identifier).appending(
      path: "PrivateInbox")
    #if os(iOS)
      try #require(!FileManager.default.fileExists(atPath: legacy.path))
    #endif
    let registration = DeviceKeychain(service: identifier + ".google-registration")
    let database = DeviceKeychain(service: identifier + ".private-inbox.database")
    let receipt = try JSONEncoder().encode(
      SavedRegistration(
        deployment: "https://previous.invalid", clientID: "previous",
        deviceIdentifier: "installation", subject: "synthetic", identityCredential: Data([1])))
    try registration.insert(receipt, account: "registration")
    defer {
      try? registration.remove("registration")
      try? database.remove("encryption-key")
      try? selection.remove("separate")
      try? FileManager.default.removeItem(at: legacy)
    }
    let original = PrivateInboxStore(directory: legacy, service: identifier + ".private-inbox")
    let document = #"{"version":1,"drafts":[{"id":"draft"}],"outbox":[{"id":"queued"}]}"#
    _ = try original.commitDraftDocument(
      owner: "synthetic", expectedRevision: 0, document: document)
    let file = legacy.appending(path: "drafts.enc")
    let before = try Data(contentsOf: file)
    await #expect(throws: AppleSession.StartupFailure.registration) {
      try await AppleSession(
        window: { nil }, signedOut: { Issue.record("Ignored a previous registration") },
        withdrawNotifications: { _ in })
    }
    #expect(try selection.read("separate") == nil)
    try #require(AppleSession.canSeparate)
    // An activation can be opening the installation while the person confirms.
    var opening = false
    let activation = Task {
      opening = true
      return try await AppleSession(window: { nil }, withdrawNotifications: { _ in })
    }
    while !opening { await Task.yield() }
    try await AppleSession.useSeparateStorage()
    await #expect(throws: AppleSession.StartupFailure.registration) {
      _ = try await activation.value
    }
    // The Expo bridge still opens the original store, but must remove Swift previews first.
    do {
      let previews = cache.appending(path: "attachments")
      try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: cache) }
      try Data([1]).write(to: previews.appending(path: "preview"))
      await #expect(throws: RegistrationError.unavailable) {
        try await PrivateInboxStore.applicationStore()
      }
      #expect(!FileManager.default.fileExists(atPath: previews.path))
    }
    // A rollback can leave a plaintext export after the storage choice was saved.
    let export = original.mailExportStaging
    try FileManager.default.createDirectory(at: export, withIntermediateDirectories: true)
    try Data([1]).write(to: export.appending(path: "message"))
    var withdrewAll = false
    let adapter = try await AppleSession(
      window: { nil }, withdrawNotifications: { connection in withdrewAll = connection == nil })
    #expect(try adapter.state() == .signedOut(nil))
    #expect(MacRegistration { try adapter.state() } == .setup(.signedOut(nil)))
    #expect(MacRegistration { throw SessionFailure.locked } == .unavailable)
    #expect(MacRegistration { nil } == .unavailable)
    #expect(try await SessionCoordinator(adapter).restore() == .signedOut(nil))
    // Restoration must withdraw Expo notifications even without a signed-in reconciler.
    #expect(withdrewAll)
    #expect(!AppleSession.canSeparate)
    #expect(try selection.read("separate") != nil)
    #expect(try registration.read("registration") == receipt)
    #expect(try Data(contentsOf: file) == before)
    #expect(try original.openDraftDocument(owner: "synthetic").document == document)
    #expect(!FileManager.default.fileExists(atPath: export.path))
    #if os(iOS)
      #expect(!FileManager.default.fileExists(atPath: cache.path))
    #else
      // The Mac creates its transaction lock there.
      #expect(!FileManager.default.fileExists(atPath: cache.appending(path: "drafts.enc").path))
      defer { try? FileManager.default.removeItem(at: cache) }
    #endif

    // The same Profile ID in either installation must not affect the other one.
    let defaults = UserDefaults.standard
    let key = RegistrationStore.notificationProfilesOffKey
    let prior = defaults.object(forKey: key)
    defer { defaults.set(prior, forKey: key) }
    defaults.set(["default"], forKey: key)
    #expect(adapter.badges(profile: "default"))
    adapter.setBadges(false, profile: "other")
    #expect(!adapter.badges(profile: "other"))
    #expect(defaults.stringArray(forKey: key) == ["default"])
    let reopened = try RegistrationStore.application(
      mailCache: nil, storage: identifier + ".swift")
    try await reopened.purge()
    #expect(adapter.badges(profile: "other"))
    #expect(defaults.stringArray(forKey: key) == ["default"])
  }

  @Test(arguments: [ProductProvider.google, .apple]) @MainActor
  func sessionRestoresWithoutGrantingOrLinkingByAddress(_ provider: ProductProvider) async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    let engine = fixture.engine()
    fixture.cancel(provider, true)
    await #expect(throws: SessionFailure.cancelled) { try await engine.signIn(provider) }
    #expect(try fixture.store().load() == nil)
    fixture.cancel(provider, false)
    fixture.interrupted = true
    await #expect(throws: SessionFailure.offline) { try await engine.signIn(provider) }
    fixture.interrupted = false
    let interrupted = fixture.store()
    var withdrawals = 0
    interrupted.withdrawNotifications = { if $0 == nil { withdrawals += 1 } }
    let restored = SessionCoordinator(AppleSession(SessionVault(interrupted)))
    if provider == .apple {
      #expect(try await restored.restore() == .signedOut(nil))
      #expect(withdrawals == 1)
      _ = try await restored.signIn(provider)
    }
    guard case .account(let account) = try await restored.restore() else {
      Issue.record("Missing restored registration")
      return
    }
    #expect(withdrawals == 1)
    #expect(account.mailboxes.isEmpty)
    #expect(account.providers == [provider])
    let other: ProductProvider = provider == .google ? .apple : .google
    let saved = try fixture.keys.read("registration")
    let original = provider == .apple ? fixture.apple.subject : fixture.google.subject
    if provider == .apple {
      fixture.apple.subject = "wrong"
    } else {
      fixture.google.subject = "wrong"
    }
    await #expect(throws: SessionFailure.invalidIdentity) { try await restored.link(other) }
    #expect(fixture.requests.isEmpty)
    if provider == .apple {
      fixture.apple.subject = original
    } else {
      fixture.google.subject = original
    }
    fixture.cancel(other, true)
    await #expect(throws: SessionFailure.cancelled) { try await restored.link(other) }
    #expect(try fixture.keys.read("registration") == saved)
    #expect(fixture.requests == ["/sign-in-links/request"])
    fixture.cancel(other, false)
    _ = try await restored.link(other)
    #expect(try fixture.store().saved().connections.isEmpty)
    _ = try await restored.signIn(other)
    fixture.google.outcome = .cancelled
    _ = try await restored.authorize(.gmail)
    #expect(try fixture.store().saved().mailboxSetupReason == "cancelled")
    fixture.google.outcome = nil
    fixture.google.scopes = [RegistrationStore.gmailScope]
    guard case .account(let connected) = try await restored.authorize(.gmail) else {
      Issue.record("Missing mailbox")
      return
    }
    #expect(connected.provider == other)
    #expect(connected.mailboxes.map(\.access) == [.verified])
    let snapshot = String(reflecting: connected)
    for secret in [
      fixture.apple.subject, fixture.google.subject, "synthetic-",
      String(repeating: "c", count: 64),
    ] {
      #expect(!snapshot.contains(secret))
    }
    // Reopen the Swift-written item through the maintained emitter's vault projection.
    let reopened = fixture.store()
    let projection = try #require(try reopened.registration())
    #expect(projection["signInProvider"] as? String == other.rawValue)
    #expect(
      (projection["mailboxes"] as? [[String: Any]])?.first?["access"] as? String == "unverified")
    #expect(try await reopened.restore()["kind"] == "connected")
    #expect(try fixture.store().saved().connections.count == 1)
    // Damaged Drafts can name no confirmed removal, and must not keep the person signed in.
    _ = try fixture.cache.commitDraftDocument(
      owner: "account", expectedRevision: 0, document: "{}")
    try Data("damaged".utf8).write(to: fixture.folder.appending(path: "drafts.enc"))
    #expect(try await restored.signOut() == .signedOut(.signOut))
    #expect(try fixture.store().load() == nil)
  }

  @Test(arguments: [ProductProvider.apple, .google]) @MainActor
  func unansweredDeletionFencesEveryNewCommand(_ provider: ProductProvider) async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    fixture.pending = true
    let engine = fixture.engine()
    _ = try await engine.signIn(provider)
    await #expect(throws: SessionFailure.unavailable) { try await engine.authorize(.gmail) }
    fixture.cancel(provider, true)
    await #expect(throws: SessionFailure.cancelled) { try await engine.deleteAccount() }
    #expect(try fixture.store().saved().accountRemoval == nil)
    fixture.cancel(provider, false)
    await #expect(throws: SessionFailure.offline) { try await engine.deleteAccount() }
    let restart = fixture.engine()
    let pending = SessionState.removing(.deletion, acknowledged: false)
    #expect(try await restart.restore() == pending)
    #expect(try await restart.signIn(.google) == pending)
    #expect(try await restart.authorize(.gmail) == pending)
    #expect(try await restart.link(.apple) == pending)
    #expect(try await restart.signOut() == pending)
    fixture.deletion = (401, "")
    await #expect(throws: SessionFailure.unavailable) { try await restart.deleteAccount() }
    #expect(try await restart.restore() == pending)
    fixture.deletion = (200, #"{"deleted":"bad"}"#)
    await #expect(throws: SessionFailure.unavailable) { try await restart.deleteAccount() }
    #expect(try await restart.restore() == pending)
    fixture.deletion = (200, #"{"deleted":false}"#)
    #expect(try await restart.deleteAccount() == .signedOut(.deletion))
    #expect(try fixture.store().load() == nil)
    #expect(fixture.connections == 1)
    #expect(fixture.requests.filter { $0 == "productSyncEnrollment:status" }.count == 1)
  }

  @Test @MainActor func deletionDuringLinkRequiresTheSavedAccount() async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    let engine = fixture.engine()
    _ = try await engine.signIn(.apple)
    let original = try fixture.keys.read("registration")
    fixture.deletedLinkAccount = "another-account"
    await #expect(throws: SessionFailure.invalidIdentity) { try await engine.link(.google) }
    #expect(try fixture.keys.read("registration") == original)
    fixture.deletedLinkAccount = "account"
    #expect(try await engine.link(.google) == .signedOut(.deletion))
    #expect(try fixture.store().load() == nil)
    #expect(fixture.connections == 1)
  }

  @Test @MainActor func anotherAccountsDeletionCannotPurgeThisDevice() async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    let engine = fixture.engine()
    _ = try await engine.signIn(.google)
    let original = try fixture.keys.read("registration")
    let apple = fixture.apple.subject
    fixture.apple.subject = "deleted-apple"
    await #expect(throws: SessionFailure.invalidIdentity) { try await engine.signIn(.apple) }
    await #expect(throws: SessionFailure.invalidIdentity) { try await engine.link(.apple) }
    #expect(try fixture.keys.read("registration") == original)
    fixture.apple.subject = apple
    _ = try await engine.link(.apple)
    fixture.apple.subject = "deleted-apple"
    await #expect(throws: SessionFailure.removalRefused) { try await engine.deleteAccount() }
    #expect(try fixture.store().saved().accountRemoval == nil)
    fixture.apple.subject = apple
    await #expect(throws: SessionFailure.offline) { try await engine.deleteAccount() }
    let restart = fixture.engine()
    fixture.apple.subject = "deleted-apple"
    await #expect(throws: SessionFailure.unavailable) { try await restart.deleteAccount() }
    fixture.apple.subject = apple
    fixture.deletion = (200, #"{"deleted":true}"#)
    await #expect(throws: SessionFailure.unavailable) { try await restart.deleteAccount() }
    #expect(try await restart.restore() == .removing(.deletion, acknowledged: false))
    fixture.deletion = (200, #"{"deleted":true,"productAccountId":"account"}"#)
    #expect(try await restart.deleteAccount() == .signedOut(.deletion))
    #expect(fixture.connections == 2)
  }

  @Test(arguments: [ProductProvider.google, .apple]) @MainActor
  func unconfirmedSignInClosesExistingMailBeforeConsent(_ provider: ProductProvider) async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    let adapter = AppleSession(SessionVault(fixture.store()))
    let engine = SessionCoordinator(adapter)
    _ = try await engine.signIn(provider)
    fixture.google.scopes = [RegistrationStore.gmailScope]
    let connected = try await engine.authorize(.gmail)
    let prompts = fixture.google.hints.count
    if provider == .google {
      fixture.google.refreshFailure = URLError(.notConnectedToInternet)
      await #expect(throws: SessionFailure.offline) { try await engine.authorize(.gmail) }
      #expect(try adapter.state() == connected)
      fixture.google.refreshFailure = RegistrationError.invalidIdentity
    } else {
      fixture.apple.state = .unavailable
    }
    guard case .account(let paused) = try await engine.authorize(.gmail) else {
      Issue.record("Missing retained account")
      return
    }
    #expect(paused.setupReason == (provider == .apple ? "unavailable" : "interrupted"))
    #expect(paused.mailboxes.map(\.access) == [.unverified])
    #expect(fixture.google.hints.count == prompts)
  }

  @Test @MainActor func lostSignOutAndCompetingCommandsCannotReopenMail() async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    let adapter = AppleSession(SessionVault(fixture.store()))
    let engine = SessionCoordinator(adapter)
    _ = try await engine.signIn(.google)
    fixture.google.refreshFailure = URLError(.notConnectedToInternet)
    guard case .account(let setup) = try await engine.restore() else {
      Issue.record("Missing offline setup")
      return
    }
    #expect(setup.setupReason == "unavailable")
    fixture.google.refreshFailure = nil
    fixture.google.beforeRefresh = {
      await #expect(throws: SessionFailure.busy) { try await engine.signIn(.apple) }
    }
    fixture.google.scopes = [RegistrationStore.gmailScope]
    _ = try await engine.authorize(.gmail)
    #expect(fixture.apple.signIns == 0)
    fixture.google.refreshFailure = URLError(.notConnectedToInternet)
    guard case .account(let cached) = try await engine.restore() else {
      Issue.record("Missing offline cache")
      return
    }
    #expect(cached.mailboxes.map(\.access) == [.cached])
    fixture.google.refreshFailure = nil
    // A poll after an offline launch must wait for the registration gate, then verify the cache.
    try adapter.beginCommand()
    let poll = Task.immediate { try await engine.restore(resuming: true) }
    adapter.endCommand()
    guard case .account(let online) = try await poll.value else {
      Issue.record("Missing resumed account")
      return
    }
    #expect(online.mailboxes.map(\.access) == [.verified])
    // Another mailbox's attempt that finds no network leaves this one's access.
    fixture.google.refreshFailure = URLError(.notConnectedToInternet)
    let other = MailboxScope.Connection.ID(rawValue: "other")
    #expect(try await engine.restore(routed: other, resuming: true) == .account(online))
    fixture.google.refreshFailure = nil
    fixture.loseSignOut = true
    await #expect(throws: SessionFailure.offline) { try await engine.signOut() }
    let connects = fixture.connections
    let restart = fixture.engine()
    #expect(try await restart.restore() == .removing(.signOut, acknowledged: false))
    fixture.loseSignOut = false
    #expect(try await restart.signOut() == .signedOut(.signOut))
    #expect(fixture.connections == connects)
    #expect(try fixture.store().load() == nil)
  }

  /// Damaged Drafts can name no confirmed removal either.
  @Test(arguments: [false, true]) @MainActor
  func aPendingDeviceWithoutARemovalSignsOut(damaged: Bool) async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    fixture.pending = true
    let engine = fixture.engine()
    _ = try await engine.signIn(.google)
    #expect(try fixture.store().saved().product?.pending == true)
    if damaged {
      _ = try fixture.cache.commitDraftDocument(
        owner: "account", expectedRevision: 0, document: "{}")
      try Data("damaged".utf8).write(to: fixture.folder.appending(path: "drafts.enc"))
    }
    #expect(try await engine.signOut() == .signedOut(.signOut))
    #expect(try fixture.store().load() == nil)
  }

  @Test @MainActor func revocationPrecedesEvenACancelledPrompt() async throws {
    let fixture = RegistrationFixture()
    defer { fixture.cleanup() }
    let engine = fixture.engine()
    _ = try await engine.signIn(.google)
    fixture.revoked = true
    fixture.cancel(.apple, true)
    #expect(try await engine.signIn(.apple) == .signedOut(.revoked))
    #expect(fixture.apple.signIns == 0)
    #expect(try fixture.store().load() == nil)
  }

  @Test @MainActor func googleRedirectBelongsToThisHost() throws {
    let client = "native.apps.googleusercontent.com"
    let callback = "com.googleusercontent.apps.native:/oauth2callback?state=opaque"
    #expect(try SessionVault.acceptsGoogleRedirect(#require(URL(string: callback)), client: client))
    for url in [
      "com.googleusercontent.apps.other:/oauth2callback",
      "com.googleusercontent.apps.native:/other",
      "com.googleusercontent.apps.native://other/oauth2callback",
    ] {
      #expect(try !SessionVault.acceptsGoogleRedirect(#require(URL(string: url)), client: client))
    }
  }
}
