import Foundation
import MailEngine
import Observation

/// The Notifications page reads local state even when a publish is waiting on the network.
@Observable public final class QuietSettings {
  public typealias Field = PreferenceStore.Field
  public typealias Choice = PreferenceStore.Choice
  public typealias Selection = PreferenceStore.Selection

  public struct Row: Hashable, Identifiable {
    public let field: Field
    public let profile: String
    public var id: Self { self }

    public init(_ field: Field, profile: String) {
      self.field = field
      self.profile = profile
    }
  }

  private let store: PreferenceStore
  private let profile: String
  private let profiles: [String]
  private let reconcile: () async -> Void
  private var revision = 0
  private var saved = [Row: Selection]()
  private var writing = [Row: Choice]()
  public var failed = false
  public private(set) var resolved = 0

  public init(
    store: PreferenceStore, profile: String, profiles: [String],
    reconcile: @escaping () async -> Void
  ) {
    self.store = store
    self.profile = profile
    self.profiles = profiles
    self.reconcile = reconcile
  }

  /// Today's 18:00, only while it is still ahead.
  public static func evening(after now: Date, calendar: Calendar = .current) -> Date? {
    let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now)
    return evening.flatMap { $0 > now ? $0 : nil }
  }

  public func load() async {
    revision += 1
    let reading = revision
    do {
      let snapshot = try await store.quietSelections(profile: profile, profiles: profiles)
      guard revision == reading else { return }
      var rows = [Row: Selection]()
      for (field, value) in snapshot.schedule { rows[Row(field, profile: profile)] = value }
      for (id, value) in snapshot.interruptions { rows[Row(.quietUntil, profile: id)] = value }
      saved = rows
    } catch {
      if revision == reading && !Task.isCancelled { failed = true }
    }
  }

  public func selection(_ row: Row) -> Selection? { saved[row] }
  public func value(_ row: Row) -> Choice? { writing[row] ?? saved[row]?.choice }
  public func waiting(_ row: Row) -> Bool { writing[row] != nil || saved[row]?.pending == true }
  public func saving(_ row: Row) -> Bool { writing[row] != nil }

  /// Compare the exact two edits that were displayed, even when their values recur.
  public func choose(_ choice: Choice, for row: Row, observed: Selection, offline: Bool) {
    guard !saving(row) else { return }
    guard saved[row]?.acceptsEdit(from: observed) == true else { failed = true; return }
    writing[row] = choice
    Task {
      do {
        let result = try await store.selection(
          row.field, profile: row.profile, setting: choice, resolving: observed, offline: offline)
        revision += 1
        saved[row] = result
        if observed.competing != nil { resolved += 1 }
        writing[row] = nil
      } catch {
        writing[row] = nil
        await load()
        failed = true
        return
      }
      Task { await reconcile() }
      // Only a confirmed push or matching pull clears the local pending marker.
      try? await store.synchronize(.inbox, profile: row.profile)
      await load()
      await reconcile()
    }
  }
}
