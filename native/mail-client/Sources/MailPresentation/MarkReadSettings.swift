import MailEngine
import Observation

/// One account's Reading settings, shared by its windows. The reader always consults storage.
public final class MarkReadSettings {
  public typealias Reading = ReadOnOpen.Reading
  private let store: PreferenceStore
  private var rows = [String: Row]()

  public init(_ store: PreferenceStore) { self.store = store }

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
        let selection = try await store.selection(.markRead, profile: profile)
        guard reading == revision else { return }
        saved = selection
        unavailable = false
      } catch {
        if reading == revision && !Task.isCancelled { unavailable = true }
      }
    }

    public func retry() {
      if let refused { choose(refused) } else { Task { await load() } }
    }

    public func choose(_ value: Reading) {
      guard loaded else { return }
      revision += 1
      refused = nil
      let saving = requested != nil
      requested = value
      // An admitted edit outlives the page. Only local writes queue behind one another.
      if !saving { Task { await save() } }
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
      guard changed else { return }
      // A refused publication leaves the local choice in force until the next activation.
      try? await store.synchronize(.reading, profile: profile)
      await load()
    }
  }
}
