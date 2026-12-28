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
  // Keychain. On iOS the copy is used only once UIKit reports protected data available.
  func warm() async {
    #if os(iOS)
      // UIKit delivers its protected-data notifications on the main actor too, so none is missed.
      await MainActor.run {
        items.confirm(available: UIApplication.shared.isProtectedDataAvailable)
      }
    #endif
    items.remember(self)
    await Items.settle()
  }

  // Drops this process's copy, which misses what another Mac process wrote.
  func forget() { items.forget(service) }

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
      // Services whose every item is in `items` or being written, so any other account is absent.
      var complete: Set<String> = []
      // Items with a write in progress, which only the Keychain answers.
      var writing: [Key: Int] = [:]
      // Advances on every write, failure and lock change, so a read or write that started earlier
      // fills nothing.
      var epoch = 0
      var available: Bool
      // Whether `available` came from UIKit; only a launch read may set it before a notification.
      var confirmed: Bool
      var warmed: [String: DeviceKeychain] = [:]
      #if os(iOS)
        var observations: [NotificationCenter.ObservationToken] = []
      #endif
    }

    // On iOS nothing is kept until `warm()` confirms that protected data is available.
    static let system: Items = {
      #if os(iOS)
        let items = Items(SystemKeychain(), available: false)
        let center = NotificationCenter.default
        let observations = [
          center.addObserver(of: UIApplication.self, for: .protectedDataWillBecomeUnavailable) {
            _ in items.protectedData(available: false)
          },
          center.addObserver(of: UIApplication.self, for: .protectedDataDidBecomeAvailable) {
            _ in items.protectedData(available: true)
          },
        ]
        items.state.withLock { $0.observations = observations }
        return items
      #else
        return Items(SystemKeychain())
      #endif
    }()
    static let queue = DispatchQueue(label: "dev.unwired.keychain", qos: .userInitiated)

    let store: any Store
    private let state: Mutex<State>

    init(_ store: any Store, available: Bool = true) {
      self.store = store
      state = Mutex(State(available: available, confirmed: available))
    }

    // Returns once every read the queue already holds, such as the one after unlock, finished.
    static func settle() async {
      await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    func cached(_ key: Key) -> Lookup {
      state.withLock { state in
        guard state.available, state.writing[key] == nil else { return .unknown(state.epoch) }
        if let data = state.items[key] { return .known(data) }
        return state.complete.contains(key.service) ? .known(nil) : .unknown(state.epoch)
      }
    }

    func fill(_ key: Key, _ data: Data?, epoch: Int) {
      state.withLock { state in
        guard state.available, state.epoch == epoch, state.writing[key] == nil,
          state.items[key] == nil
        else { return }
        state.items[key] = .some(data)
      }
    }

    // Keeps the written value only when nothing else wrote, failed or changed lock state
    // meanwhile; otherwise the next read asks the Keychain.
    func write(_ key: Key, _ data: Data?, _ operation: (any Store) throws -> Void) throws {
      let started = state.withLock { state in
        state.writing[key, default: 0] += 1
        state.epoch += 1
        return state.epoch
      }
      var failure: (any Error)?
      do { try operation(store) } catch { failure = error }
      state.withLock { state in
        state.writing[key] = state.writing[key].flatMap { $0 > 1 ? $0 - 1 : nil }
        if failure == nil, state.available, state.epoch == started {
          state.items[key] = .some(data)
        } else {
          state.items[key] = nil
          state.complete.remove(key.service)
        }
        state.epoch += 1
      }
      if let failure { throw failure }
    }

    var epoch: Int { state.withLock { $0.epoch } }

    func complete(_ service: String, epoch: Int) {
      state.withLock { state in
        guard state.available, state.epoch == epoch else { return }
        state.complete.insert(service)
      }
    }

    func forget(_ service: String) {
      state.withLock { state in
        state.items = state.items.filter { $0.key.service != service }
        state.complete.remove(service)
        state.epoch += 1
      }
    }

    func remember(_ keychain: DeviceKeychain) {
      state.withLock { $0.warmed[keychain.service] = keychain }
      Self.queue.async { keychain.load() }
    }

    // A lock notification may arrive before UIKit reports the lock, so the launch read cannot
    // override it.
    func confirm(available: Bool) {
      state.withLock { state in
        guard !state.confirmed else { return }
        state.confirmed = true
        state.available = available
        state.items = [:]
        state.complete = []
        state.epoch += 1
      }
    }

    func protectedData(available: Bool) {
      let warmed = state.withLock { state in
        state.confirmed = true
        state.available = available
        state.items = [:]
        state.complete = []
        state.epoch += 1
        return available ? Array(state.warmed.values) : []
      }
      for keychain in warmed { Self.queue.async { keychain.load() } }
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
