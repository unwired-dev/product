import MailEngine
import Observation

/// Mobile changes the selected Profile's density. Mac changes preview length in all Profiles.
@Observable public final class ListSettings {
  private let store: PreferenceStore
  @ObservationIgnored private weak var owner: WritingSettings?
  private let profile: String
  private let field: PreferenceStore.Field
  private var saved: PreferenceStore.Selection?
  private var requested: PreferenceStore.Choice?
  private var refused: PreferenceStore.Choice?
  private var revision = 0
  public private(set) var failed = false

  init(store: PreferenceStore, profile: String, owner: WritingSettings) {
    self.owner = owner
    self.store = store
    self.profile = profile
    #if os(macOS)
      field = .previewLines
    #else
      field = .density
    #endif
  }

  public var choice: PreferenceStore.Choice? {
    if field == .previewLines, let preview = owner?.requestedPreview { return preview }
    return requested ?? saved?.choice
  }
  public private(set) var pending = false
  public struct Conflict: Identifiable {
    public let id: String
    public let name: String?
    public let local, remote: PreferenceStore.Choice
    fileprivate let observed: PreferenceStore.Selection
  }

  public private(set) var conflicts = [Conflict]()
  public private(set) var resolving = false

  public func resolve(_ conflict: Conflict, keeping choice: PreferenceStore.Choice) async {
    guard !resolving, choice == conflict.local || choice == conflict.remote else { return }
    resolving = true
    defer { resolving = false }
    do {
      try await store.selection(
        field, profile: conflict.id, setting: choice, resolving: conflict.observed)
      await reloadAfterEdit()
      try? await store.synchronize(.inbox, profile: conflict.id)
      await reloadAfterEdit()
    } catch {
      await reloadAfterEdit()
      failed = true
    }
  }

  private func reloadAfterEdit() async {
    await load()
    if field == .previewLines { await owner?.refreshPreviews(except: self) }
  }

  public func load() async {
    guard requested == nil else { return }
    revision += 1
    let reading = revision
    // A window can close while another window still depends on this read.
    await Task { await read(reading) }.value
  }

  private func read(_ reading: Int) async {
    do {
      let value = try await store.selection(field, profile: profile)
      var differences = [Conflict]()
      var waiting = false
      func collect(_ id: String, _ name: String?, _ current: PreferenceStore.Selection) {
        waiting = waiting || current.pending
        if let remote = current.competing {
          differences.append(
            Conflict(
              id: id, name: name, local: current.choice, remote: remote, observed: current))
        }
      }
      collect(profile, nil, value)
      if field == .previewLines && profile == "default" {
        for other in try store.profiles() where other.id != profile {
          collect(other.id, other.name, try await store.selection(field, profile: other.id))
        }
      }
      guard reading == revision else { return }
      pending = waiting
      conflicts = differences
      saved = value
      failed = refused != nil
    } catch {
      if reading == revision { failed = true }
    }
  }

  public func retry() {
    if let refused { choose(refused) } else { Task { await load() } }
  }

  public func choose(_ next: PreferenceStore.Choice) {
    guard saved != nil, conflicts.isEmpty, !resolving else { return }
    let idle = requested == nil
    revision += 1
    requested = next
    if field == .previewLines { owner?.requestedPreview = next }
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
          await owner?.refreshPreviews(except: self)
          saved = try await store.selection(field, profile: profile)
          pending = saved?.pending == true || pending
        } else {
          saved = try await store.selection(
            field, profile: profile, setting: next)
          pending = saved?.pending == true
        }
      } catch {
        if writing == revision {
          refused = next
          failed = true
        }
      }
      if writing == revision {
        requested = nil
        if field == .previewLines { owner?.requestedPreview = nil }
      }
    }
    if field == .previewLines {
      for target in ["default"] + ((try? store.profiles()) ?? []).map(\.id) {
        try? await store.synchronize(.inbox, profile: target)
      }
    } else {
      try? await store.synchronize(.inbox, profile: profile)
    }
    await reloadAfterEdit()
  }

  public var previewLines: Int {
    if case .previewLines(let count) = choice { return count }
    return 1
  }
}
