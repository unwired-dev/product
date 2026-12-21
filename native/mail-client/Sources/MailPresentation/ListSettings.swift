import MailEngine
import Observation

/// Mobile changes the selected Profile's density. Mac changes preview length in all Profiles.
@Observable public final class ListSettings {
  private let store: PreferenceStore
  private let profile: String
  private let field: PreferenceStore.Field
  private var saved: PreferenceStore.Selection?
  private var requested: PreferenceStore.Choice?
  private var refused: PreferenceStore.Choice?
  private var revision = 0
  public private(set) var failed = false

  init(store: PreferenceStore, profile: String) {
    self.store = store
    self.profile = profile
    #if os(macOS)
      field = .previewLines
    #else
      field = .density
    #endif
  }

  public var choice: PreferenceStore.Choice? { requested ?? saved?.choice }
  public var pending: Bool { saved?.pending == true }
  public var competing: PreferenceStore.Choice? { saved?.competing }

  public func load() async {
    guard requested == nil else { return }
    revision += 1
    let reading = revision
    do {
      let value = try await store.selection(field, profile: profile)
      guard reading == revision else { return }
      saved = value
      failed = refused != nil
    } catch {
      if reading == revision && !Task.isCancelled { failed = true }
    }
  }

  public func retry() {
    if let refused { choose(refused) } else { Task { await load() } }
  }

  public func choose(_ next: PreferenceStore.Choice) {
    guard saved != nil else { return }
    let idle = requested == nil
    revision += 1
    requested = next
    refused = nil
    failed = false
    if idle { Task { await save() } }
  }

  private func save() async {
    while let next = requested {
      let writing = revision
      do {
        if case .previewLines(let count) = next {
          try await store.setPreviewLines(count)
          saved = try await store.selection(field, profile: profile)
        } else {
          saved = try await store.selection(
            field, profile: profile, setting: next,
            resolving: competing == nil ? nil : saved)
        }
      } catch {
        if writing == revision {
          refused = next
          failed = true
        }
      }
      if writing == revision { requested = nil }
    }
    if field == .previewLines {
      for target in ["default"] + ((try? store.profiles()) ?? []).map(\.id) {
        try? await store.synchronize(.inbox, profile: target)
      }
    } else {
      try? await store.synchronize(.inbox, profile: profile)
    }
    await load()
  }

  public var previewLines: Int {
    if case .previewLines(let count) = choice { return count }
    return 1
  }
}
