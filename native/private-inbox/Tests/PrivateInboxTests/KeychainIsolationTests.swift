import Foundation
import Synchronization
import Testing

@testable import PrivateInbox

// Keychain items in memory that note every read the main thread makes.
private final class RecordingKeychain: DeviceKeychain.Store {
  private struct State {
    var items: [String: Data] = [:]
    var reads = 0
    var mainThreadReads: [String] = []
    var locked = false
  }

  private let state = Mutex(State())

  var reads: Int { state.withLock { $0.reads } }
  var mainThreadReads: [String] { state.withLock { $0.mainThreadReads } }

  func lock(_ locked: Bool) { state.withLock { $0.locked = locked } }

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
    state.withLock { state in
      state.items.keys.compactMap { key in
        key.hasPrefix(service + "/") ? String(key.dropFirst(service.count + 1)) : nil
      }
    }
  }

  func insert(_ data: Data, service: String, account: String) throws {
    state.withLock { $0.items[service + "/" + account] = data }
  }

  func update(_ data: Data, service: String, account: String) throws -> Bool {
    state.withLock { state in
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

    // A relaunched process holds no item until it reads them all off the main actor.
    let keys = DeviceKeychain(service: service, items: .init(keychain))
    await keys.warm()
    let warmed = keychain.reads
    let launched = keychain.mainThreadReads
    #expect(warmed > 0)
    let store = sync.store(keys: keys, google: google)
    let vault = SessionVault(store)
    func routes() throws {
      let saved = try store.saved()
      let account = try #require(saved.product?.productAccountId)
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
    }
    try routes()
    #expect(keychain.mainThreadReads == launched)
    #expect(keychain.reads == warmed)

    // A locked device drops the copy, so a read fails as the Keychain does, and unlocking reads
    // every item off the main actor again.
    keychain.lock(true)
    keys.items.protectedData(available: false)
    #expect(throws: PrivateInboxError.locked) { try store.saved() }
    keychain.lock(false)
    keys.items.protectedData(available: true)
    await keys.warm()
    let unlocked = keychain.mainThreadReads
    try routes()
    #expect(keychain.mainThreadReads == unlocked)
  }
}
