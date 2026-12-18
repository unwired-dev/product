import Foundation
import Security
import Synchronization

#if os(iOS)
  import UIKit
#endif

public enum PrivateInboxError: Error, Equatable {
  case locked
  case invalidStore
  case unavailable
  // The mailbox cache changed since the caller read it.
  case conflict
  case mailboxInvalidated
  // A Downloaded Attachment or Draft asset the device no longer has.
  case attachmentMissing
  // A Draft asset over the per-file limit or the Outgoing Content Store's remaining space.
  case tooLarge
  // A message send failed after its request may have reached Gmail, so it may have been sent.
  case deliveryUnknown
}

// A service's device-only Keychain items. Reads come from memory after the first read or write
// in this process, so the main actor reads the registration without a Keychain query, which can
// block its thread (#4357). `warm()` reads every item off the main actor first.
struct DeviceKeychain {
  let service: String
  let items: Items

  init(service: String, items: Items = .system) {
    self.service = service
    self.items = items
  }

  // Only an unavailable protected-data state recovers on unlock; other failures do not.
  static func failure(_ status: OSStatus) -> PrivateInboxError {
    status == errSecInteractionNotAllowed ? .locked : .unavailable
  }

  func read(_ account: String) throws -> Data? {
    let key = Items.Key(service: service, account: account)
    switch items.cached(key) {
    case .known(let data): return data
    case .unknown(let epoch):
      let data = try items.store.read(service: service, account: account)
      items.fill(key, data, epoch: epoch)
      return data
    }
  }

  func insert(_ data: Data, account: String) throws {
    try items.write(Items.Key(service: service, account: account), data) {
      try $0.insert(data, service: service, account: account)
    }
  }

  func remove(_ account: String) throws {
    try items.write(Items.Key(service: service, account: account), nil) {
      try $0.remove(service: service, account: account)
    }
  }

  func save(_ data: Data, account: String) throws {
    try items.write(Items.Key(service: service, account: account), data) { store in
      if try !store.update(data, service: service, account: account) {
        try store.insert(data, service: service, account: account)
      }
    }
  }

  // Reads every item of the service on a serial queue, off the main actor and the cooperative
  // pool, and again each time protected data becomes available. A failure leaves reads to the
  // Keychain.
  func warm() async {
    items.remember(self)
    await withCheckedContinuation { continuation in
      Items.queue.async {
        load()
        continuation.resume()
      }
    }
  }

  fileprivate func load() {
    let epoch = items.epoch
    do {
      for account in try items.store.accounts(service: service) { _ = try read(account) }
      items.complete(service, epoch: epoch)
    } catch {}
  }
}

extension DeviceKeychain {
  // The Keychain operations, which a test replaces to record where they run.
  protocol Store: Sendable {
    func read(service: String, account: String) throws -> Data?
    func accounts(service: String) throws -> [String]
    func insert(_ data: Data, service: String, account: String) throws
    // Returns false when the item does not exist.
    func update(_ data: Data, service: String, account: String) throws -> Bool
    func remove(service: String, account: String) throws
  }

  // The process's copy of the items it read or wrote. iOS drops it when protected data becomes
  // unavailable, so a locked device reads the Keychain and fails as `.locked`.
  final class Items: Sendable {
    struct Key: Hashable {
      let service: String
      let account: String
    }

    enum Lookup {
      case known(Data?)
      // The epoch a read must still match to fill the cache.
      case unknown(Int)
    }

    private struct State {
      var items: [Key: Data?] = [:]
      // Services whose every item is in `items`, so any other account is absent.
      var complete: Set<String> = []
      // Advances whenever a value may be stale, so a read that started earlier fills nothing.
      var epoch = 0
      var available = true
      var warmed: [String: DeviceKeychain] = [:]
    }

    static let system: Items = {
      let items = Items(SystemKeychain())
      #if os(iOS)
        // The process observes for its lifetime, so it never removes these observers.
        let center = NotificationCenter.default
        _ = center.addObserver(of: UIApplication.self, for: .protectedDataWillBecomeUnavailable) {
          _ in items.protectedData(available: false)
        }
        _ = center.addObserver(of: UIApplication.self, for: .protectedDataDidBecomeAvailable) {
          _ in items.protectedData(available: true)
        }
      #endif
      return items
    }()
    static let queue = DispatchQueue(label: "dev.unwired.keychain", qos: .userInitiated)

    let store: any Store
    private let state = Mutex(State())

    init(_ store: any Store) {
      self.store = store
    }

    func cached(_ key: Key) -> Lookup {
      state.withLock { state in
        guard state.available else { return .unknown(state.epoch) }
        if let data = state.items[key] { return .known(data) }
        return state.complete.contains(key.service) ? .known(nil) : .unknown(state.epoch)
      }
    }

    func fill(_ key: Key, _ data: Data?, epoch: Int) {
      state.withLock { state in
        guard state.available, state.epoch == epoch, state.items[key] == nil else { return }
        state.items[key] = .some(data)
      }
    }

    func write(_ key: Key, _ data: Data?, _ operation: (any Store) throws -> Void) throws {
      do {
        try operation(store)
      } catch {
        forget { state in
          state.items[key] = nil
          state.complete.remove(key.service)
        }
        throw error
      }
      state.withLock { state in
        guard state.available else { return }
        state.items[key] = .some(data)
      }
    }

    var epoch: Int { state.withLock { $0.epoch } }

    func complete(_ service: String, epoch: Int) {
      state.withLock { state in
        guard state.available, state.epoch == epoch else { return }
        state.complete.insert(service)
      }
    }

    func remember(_ keychain: DeviceKeychain) {
      state.withLock { $0.warmed[keychain.service] = keychain }
    }

    func protectedData(available: Bool) {
      let warmed = state.withLock { state in
        state.available = available
        state.items = [:]
        state.complete = []
        state.epoch += 1
        return available ? Array(state.warmed.values) : []
      }
      for keychain in warmed { Self.queue.async { keychain.load() } }
    }

    private func forget(_ change: (inout State) -> Void) {
      state.withLock { state in
        change(&state)
        state.epoch += 1
      }
    }
  }

  struct SystemKeychain: Store {
    private func query(_ service: String, _ account: String?) -> [String: Any] {
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrSynchronizable as String: false,
        kSecUseDataProtectionKeychain as String: true,
      ]
      query[kSecAttrAccount as String] = account
      return query
    }

    func read(service: String, account: String) throws -> Data? {
      var request = query(service, account)
      request[kSecReturnData as String] = true
      request[kSecMatchLimit as String] = kSecMatchLimitOne
      var result: CFTypeRef?
      let status = SecItemCopyMatching(request as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess, let data = result as? Data else {
        throw DeviceKeychain.failure(status)
      }
      return data
    }

    func accounts(service: String) throws -> [String] {
      var request = query(service, nil)
      request[kSecReturnAttributes as String] = true
      request[kSecMatchLimit as String] = kSecMatchLimitAll
      var result: CFTypeRef?
      let status = SecItemCopyMatching(request as CFDictionary, &result)
      if status == errSecItemNotFound { return [] }
      guard status == errSecSuccess, let items = result as? [[String: Any]] else {
        throw DeviceKeychain.failure(status)
      }
      return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func insert(_ data: Data, service: String, account: String) throws {
      var request = query(service, account)
      request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      request[kSecValueData as String] = data
      let status = SecItemAdd(request as CFDictionary, nil)
      guard status == errSecSuccess else { throw DeviceKeychain.failure(status) }
    }

    func update(_ data: Data, service: String, account: String) throws -> Bool {
      let status = SecItemUpdate(
        query(service, account) as CFDictionary,
        [kSecValueData as String: data] as CFDictionary)
      if status == errSecItemNotFound { return false }
      guard status == errSecSuccess else { throw DeviceKeychain.failure(status) }
      return true
    }

    func remove(service: String, account: String) throws {
      let status = SecItemDelete(query(service, account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw DeviceKeychain.failure(status)
      }
    }
  }
}
