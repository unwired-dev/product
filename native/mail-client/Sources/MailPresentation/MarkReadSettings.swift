import MailEngine
import Observation

/// One account's Reading settings, shared by its windows. The reader always consults storage.
public final class MarkReadSettings {
  public typealias Reading = ReadOnOpen.Reading
  private let store: PreferenceStore
  private var rows = [String: Row]()

  public init(_ store: PreferenceStore) { self.store = store }

  /// Only local edits admitted before this opening can hold it up. Publication runs separately.
  public var readOnOpen: ReadOnOpen {
    ReadOnOpen { [self] profile in
      await rows[profile]?.localWrite?.value
      return try await ReadOnOpen(store).choice(profile)
    }
  }

  public func row(_ profile: String) -> Row {
    if let row = rows[profile] { return row }
    let row = Row(profile: profile, store: store)
    rows[profile] = row
    return row
  }

  /// Foreground sync can publish an offline choice or bring one from another device.
  public func refresh() async {
    for row in rows.values { await row.load() }
  }

  @Observable public final class Row {
    private let profile: String
    private let store: PreferenceStore
    private var saved: PreferenceStore.Selection?
    private var requested: Reading?
    private var refused: Reading?
    private var revision = 0
    @ObservationIgnored fileprivate var localWrite: Task<Void, Never>?
    public private(set) var unavailable = false

    fileprivate init(profile: String, store: PreferenceStore) {
      self.profile = profile
      self.store = store
    }

    public var choice: Reading {
      if let requested { return requested }
      if case .markRead(let value) = saved?.choice { return value }
      return .immediately
    }
    public var waiting: Bool { saved?.pending == true }
    public var failed: Bool { refused != nil }
    public var loaded: Bool { saved != nil }

    public func load() async {
      guard requested == nil else { return }
      revision += 1
      let reading = revision
      do {
        // The latest read belongs to the account, even if its window closes while queued.
        let selection = try await Task {
          try await store.selection(.markRead, profile: profile)
        }.value
        guard reading == revision else { return }
        saved = selection
        unavailable = false
      } catch {
        if reading == revision { unavailable = true }
      }
    }

    public func retry() {
      if let refused { choose(refused) } else { Task { await load() } }
    }

    public func choose(_ value: Reading) {
      guard loaded else { return }
      revision += 1
      refused = nil
      requested = value
      // An admitted edit outlives the page. Only local writes queue behind one another.
      if localWrite == nil { localWrite = Task { await save() } }
    }

    private func save() async {
      var changed = false
      while let value = requested {
        let writing = revision
        do {
          saved = try await store.selection(.markRead, profile: profile, setting: .markRead(value))
          unavailable = false
          changed = true
        } catch {
          if writing == revision { refused = value }
        }
        if writing == revision { requested = nil }
      }
      localWrite = nil
      // A foreground sync may have changed storage while the failed edit hid its refresh.
      if failed { await load() }
      guard changed else { return }
      Task {
        // A refused publication leaves the local choice in force until the next activation.
        try? await store.synchronize(.reading, profile: profile)
        await load()
      }
    }
  }
}
