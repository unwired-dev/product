import Foundation
import Synchronization
import Testing

@testable import PrivateInbox

// Keychain items in memory that note every read the main thread makes.
final class RecordingKeychain: DeviceKeychain.Store {
  private struct State {
    var items: [String: Data] = [:]
    var reads = 0
    var mainThreadReads: [String] = []
    var locked = false
    var nextUpdateFailure: PrivateInboxError?
  }

  private let state = Mutex(State())

  var reads: Int { state.withLock { $0.reads } }
  var mainThreadReads: [String] { state.withLock { $0.mainThreadReads } }

  func lock(_ locked: Bool) { state.withLock { $0.locked = locked } }

  func failNextUpdate(_ failure: PrivateInboxError = .unavailable) {
    state.withLock { $0.nextUpdateFailure = failure }
  }

  // Every stored account, without recording a read.
  var stored: [String] {
    state.withLock { $0.items.keys.map { String($0.split(separator: "/")[1]) } }
  }

  func read(service: String, account: String) throws -> Data? {
    let main = Thread.isMainThread
    return try state.withLock { state in
      state.reads += 1
      if main { state.mainThreadReads.append(account) }
      guard !state.locked else { throw PrivateInboxError.locked }
      return state.items[service + "/" + account]
    }
  }

  func accounts(service: String) throws -> [String] {
    let main = Thread.isMainThread
    return state.withLock { state in
      state.reads += 1
      if main { state.mainThreadReads.append("*") }
      return state.items.keys.compactMap { key in
        key.hasPrefix(service + "/") ? String(key.dropFirst(service.count + 1)) : nil
      }
    }
  }

  func insert(_ data: Data, service: String, account: String) throws {
    state.withLock { $0.items[service + "/" + account] = data }
  }

  func update(_ data: Data, service: String, account: String) throws -> Bool {
    try state.withLock { state in
      if let failure = state.nextUpdateFailure {
        state.nextUpdateFailure = nil
        throw failure
      }
      guard state.items[service + "/" + account] != nil else { return false }
      state.items[service + "/" + account] = data
      return true
    }
  }

  func remove(service: String, account: String) throws {
    _ = state.withLock { $0.items.removeValue(forKey: service + "/" + account) }
  }
}

extension PrivateInboxTests {
  // A Google sign-in expires while the app waits in memory, and a Sign in with Apple relaunch
  // verifies none. The device credential reads the rules in both, so neither turns alerts off.
  @Test @MainActor func notificationRulesNeedNoCurrentSignIn() async throws {
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let backend = SyntheticProductSyncBackend()
    let store = backend.store(
      keys: DeviceKeychain(
        service: "dev.unwired.rules.tests.\(UUID().uuidString)", items: .init(RecordingKeychain())),
      google: google)
    _ = try await store.signIn()
    #expect(try await store.authorizeGmail()["kind"] == "connected")
    let account = try #require(try store.saved().product?.productAccountId)
    let mailbox = try #require(try store.saved().connections.first)
    let epoch = try #require(mailbox.epoch)
    let generation = store.mailboxGeneration(mailbox.id).uuidString
    let drafts = try SessionVault(store).drafts(account: account)
    func enabled() async throws -> Bool {
      try await drafts.notificationRules(
        connection: mailbox.id, epoch: epoch, generation: generation, profile: "default"
      ).enabled
    }
    // Keys that aren't published yet leave the alert off, which isn't a failure.
    var vault = try #require(try store.loadVault(account))
    vault.published = false
    try store.saveVault(vault)
    #expect(try await !enabled())
    vault.published = true
    try store.saveVault(vault)
    // Rules that can't be read are a failure, not a mailbox that is off.
    backend.offline = true
    store.session?.tokenExpiresAt = Date().timeIntervalSince1970 - 1
    #expect(!store.hasCurrentSession)
    await #expect(throws: RegistrationError.unavailable) { try await enabled() }
    store.session = nil
    await #expect(throws: RegistrationError.unavailable) { try await enabled() }
    backend.offline = false
    #expect(try await !enabled())
    // Settings still needs a sign-in.
    await #expect(throws: RegistrationError.unavailable) {
      try await drafts.notificationChoice(
        connection: mailbox.id, epoch: epoch, generation: generation, profile: "default",
        change: nil)
    }
  }

  // Keychain queries can block the main thread (#4357).
  @Test @MainActor func relaunchedRoutesReadNoKeychainItemOnTheMainThread() async throws {
    let keychain = RecordingKeychain()
    let service = "dev.unwired.keychain.tests.\(UUID().uuidString)"
    let sync = SyntheticProductSyncBackend()
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let first = sync.store(
      keys: DeviceKeychain(service: service, items: .init(keychain)), google: google)
    _ = try await first.signIn()
    #expect(try await first.authorizeGmail()["kind"] == "connected")
    let account = try #require(try first.saved().product?.productAccountId)
    _ = try first.setMailAssistance(owner: account, profiles: ["default"], privateCloud: [])

    // A relaunched process holds no item until it reads them all off the main actor.
    let keys = DeviceKeychain(service: service, items: .init(keychain))
    let launched = (reads: keychain.reads, main: keychain.mainThreadReads)
    await keys.warm()
    #expect(keychain.reads > launched.reads)
    #expect(keychain.mainThreadReads == launched.main)
    let store = sync.store(keys: keys, google: google)
    let vault = SessionVault(store)
    func routes() throws {
      let saved = try store.saved()
      let connection = try #require(saved.connections.first?.id)
      let drafts = try vault.drafts(account: account)
      // Draft, send and delivery.
      _ = try drafts.profile(connection)
      _ = try drafts.sender(connection)
      // Preferences, Mail Assistance, the push route and Device Revocation.
      _ = try vault.profiles(account: account)
      _ = try store.mailAssistance()
      _ = try vault.pushRoute("synthetic-route")
      try store.settleRevocation(keyEpoch: 1)
      // Every other item a route reads, such as the device key, and one that does not exist.
      for item in keychain.stored { _ = try keys.read(item) }
      #expect(try keys.read("mail-assistance.account-other") == nil)
    }
    let warmed = (reads: keychain.reads, main: keychain.mainThreadReads)
    try routes()
    #expect(keychain.mainThreadReads == warmed.main)
    #expect(keychain.reads == warmed.reads)

    // A write replaces the copy, so the next read needs no query.
    #expect(try store.mailAssistance()["profiles"] as? [String] == ["default"])
    _ = try store.setMailAssistance(owner: account, profiles: [], privateCloud: [])
    #expect(try store.mailAssistance()["profiles"] as? [String] == [])
    #expect(keychain.reads == warmed.reads)

    // A locked device drops the copy, so a read fails as the Keychain does, and unlocking reads
    // every item off the main actor again before restoration continues.
    keychain.lock(true)
    keys.items.protectedData(available: false)
    #expect(throws: PrivateInboxError.locked) { try store.saved() }
    keychain.lock(false)
    let locked = (reads: keychain.reads, main: keychain.mainThreadReads)
    keys.items.protectedData(available: true)
    await vault.beginRestoration()
    vault.endCommand()
    #expect(keychain.reads > locked.reads)
    let unlocked = (reads: keychain.reads, main: keychain.mainThreadReads)
    #expect(unlocked.main == locked.main)
    try routes()
    #expect(keychain.mainThreadReads == unlocked.main)
    #expect(keychain.reads == unlocked.reads)
  }

  @Test @MainActor func unreadableItemsAreNotMistakenForMissingOnes() async throws {
    let keychain = RecordingKeychain()
    let keys = DeviceKeychain(
      service: "dev.unwired.keychain.tests.\(UUID().uuidString)", items: .init(keychain))
    let backend = SyntheticProductSyncBackend()
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let store = backend.store(keys: keys, google: google)
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let connection = try #require(try store.saved().connections.first)

    // A refused mailbox stays verified until the request to authorize it again is saved.
    keychain.lock(true)
    keys.items.protectedData(available: false)
    #expect(throws: PrivateInboxError.locked) {
      try store.markMailbox(connection.id, access: "authorization")
    }
    #expect(store.verifiedMailboxes.contains(connection.id))
    keychain.lock(false)
    keys.items.protectedData(available: true)
    try store.markMailbox(connection.id, access: "authorization")
    #expect(!store.verifiedMailboxes.contains(connection.id))

    // A failed read does not prove that a Synced Draft is gone.
    let owner = try #require(try store.saved().product?.productAccountId)
    let drafts = try store.draftSync(owner: owner)
    backend.beforeGet = { throw URLError(.notConnectedToInternet) }
    await #expect(throws: URLError.self) {
      _ = try await drafts.push(id: "gone", version: 2, draft: "{}", expected: 1)
    }
    backend.beforeGet = nil
    let gone = try await drafts.push(id: "gone", version: 2, draft: "{}", expected: 1)
    #expect(gone["committed"] as? Bool == false)

    // A damaged vault must not pass for one that never read the descriptors.
    try keys.save(Data("{}".utf8), account: store.vaultAccount(owner))
    #expect(throws: (any Error).self) {
      try store.addConnection(credential: connection.credential, receipt: connection.receipt)
    }
    #expect(try store.saved().connection(connection.id)?.authorizationNeeded == true)
  }

  // iOS reports a lock some seconds before the Keychain locks, so a later launch read that still
  // finds protected data available must not start the copy.
  @Test func aLockNoticeOutlastsTheLaunchRead() throws {
    let keychain = RecordingKeychain()
    let keys = DeviceKeychain(service: "synthetic", items: .init(keychain, available: false))
    keys.items.protectedData(available: false)
    keys.items.confirm(available: true)
    try keys.save(Data("secret".utf8), account: "registration")
    keychain.lock(true)
    #expect(throws: PrivateInboxError.locked) { try keys.read("registration") }
    keychain.lock(false)
    keys.items.protectedData(available: true)
    try keys.save(Data("secret".utf8), account: "registration")
    keychain.lock(true)
    #expect(try keys.read("registration") == Data("secret".utf8))
  }
}
