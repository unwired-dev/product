import Foundation
import MailEngine
import Observation

/// One Profile's Mail Rules, shared by the windows of its account.
@Observable public final class RuleSettings {
  /// What a rule can name in one of the Profile's mailboxes.
  public struct Mailbox: Identifiable, Equatable, Sendable {
    public let id: MailRule.Mailbox
    public let address: String
    public let folders, labels: [String]
    public let archives: Bool

    public init?(_ connection: InboxConnection) async {
      guard connection.workers.count == 1, let worker = connection.workers.first else { return nil }
      let coverage = await worker.savedCoverage()
      // A rule skips a name that two folders share, so it is not offered.
      folders = Dictionary(grouping: coverage.ruleFolders.filter { $0.id != "INBOX" }, by: \.name)
        .filter { $0.value.count == 1 }.keys
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      labels = coverage.takesLabels ? folders : []
      archives = coverage.rulesArchive
      id = MailRule.Mailbox(worker.scope)
      address = connection.address
    }
  }

  private let store: PreferenceStore
  private let profile: String
  private var revision = 0
  public private(set) var rules = [MailRule]()
  public private(set) var loaded = false
  public private(set) var unavailable = false
  public var failed = false

  init(store: PreferenceStore, profile: String) {
    self.store = store
    self.profile = profile
  }

  public func load() async {
    revision += 1
    let reading = revision
    do {
      let saved = try await store.rules(profile: profile)
      guard reading == revision else { return }
      rules = saved
      loaded = true
      unavailable = false
    } catch {
      if reading == revision { unavailable = true }
    }
  }

  /// The editor stays open with its text when this fails.
  public func save(_ rule: MailRule, over original: MailRule? = nil) async -> Bool {
    await edit { [store, profile] in
      try await store.save(rule, over: original, profile: profile)
    }
  }

  public func toggle(_ rule: MailRule) {
    let enabled = !rule.enabled
    if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index].enabled = enabled }
    change { [store, profile] in
      try await store.setRule(rule.id, enabled: enabled, profile: profile)
    }
  }

  public func move(_ rule: MailRule, earlier: Bool) {
    guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
    let passed = earlier ? index - 1 : index + 1
    guard rules.indices.contains(passed) else { return }
    rules.swapAt(index, passed)
    change { [store, profile] in
      try await store.moveRule(rule.id, earlier: earlier, profile: profile)
    }
  }

  public func remove(_ rule: MailRule) {
    rules.removeAll { $0.id == rule.id }
    change { [store, profile] in try await store.removeRule(rule.id, profile: profile) }
  }

  private func change(_ write: @escaping () async throws -> Void) {
    failed = false
    Task { if await !edit(write) { failed = true } }
  }

  /// The store runs edits in order, so the last read shows them all.
  private func edit(_ write: () async throws -> Void) async -> Bool {
    revision += 1
    do { try await write() } catch {
      await load()
      return false
    }
    await load()
    Task {
      // A refused publication leaves the edit in force here until the next activation.
      try? await store.synchronize(.rules, profile: profile)
      await load()
    }
    return true
  }
}
