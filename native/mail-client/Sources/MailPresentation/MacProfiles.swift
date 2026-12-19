#if os(macOS)
  import Foundation
  import MailDomain
  import Observation

  /// The account's Profiles. Every Inbox window and Settings share it, so an edit shows in all.
  @MainActor @Observable public final class MacProfiles {
    public struct Account {
      let profile: String
      /// The catalog key of the provider's name.
      let provider: String
      let needsSignIn: Bool

      public init(profile: String, provider: String, needsSignIn: Bool) {
        self.profile = profile
        self.provider = provider
        self.needsSignIn = needsSignIn
      }
    }

    public enum Change: String { case new, rename, restyle }

    // Same curated identifiers and order as mail-core's profile-windows.ts.
    public static let colors = [
      "graphite", "blue", "indigo", "purple", "pink", "teal", "green", "brown",
    ]
    public static let icons = [
      "firstLetter", "person", "people", "laptop", "book", "airplane", "cart", "paintbrush", "star",
    ]

    /// In menu order. The Default Profile, when the account has one, comes first.
    public private(set) var list: [ProfileDetails]
    private var accounts: [Account]
    private let catalog: InterfaceCatalog
    private let save:
      (_ original: ProfileDetails?, _ edited: ProfileDetails, _ settling: Set<String>)
        async throws -> Void
    @ObservationIgnored private var last: Task<Void, any Error>?
    private var pending = 0
    public var saving: Bool { pending > 0 }

    public init(
      _ list: [ProfileDetails], accounts: [Account], catalog: InterfaceCatalog,
      save:
        @escaping (_ original: ProfileDetails?, _ edited: ProfileDetails, _ settling: Set<String>)
        async throws -> Void
    ) {
      self.list = list
      self.accounts = accounts
      self.catalog = catalog
      self.save = save
    }

    public func update(_ list: [ProfileDetails], accounts: [Account]) {
      self.list = list
      self.accounts = accounts
    }

    public subscript(id: String) -> ProfileDetails? { list.first { $0.id == id } }

    public func name(_ id: String) -> String {
      id == "default" ? catalog.text("profiles.primary") : self[id]?.name ?? ""
    }

    /// The Default Profile has no record that could hold a name or style.
    public func canEdit(_ id: String) -> Bool { id != "default" && self[id] != nil }

    private func providers(_ id: String) -> [String] {
      accounts.filter { $0.profile == id }.map { catalog.text($0.provider) }
    }

    /// The providers under a Profile in Settings.
    public func connections(_ id: String) -> String {
      let names = providers(id)
      return names.isEmpty
        ? catalog.text("profiles.noMailboxes")
        : names.formatted(.list(type: .and, width: .narrow).locale(catalog.locale))
    }

    /// The line under a Profile in the Profile menu.
    public func detail(_ id: String, unread: Int) -> String {
      let names = providers(id)
      let joined = names.dropFirst().reduce(names.first ?? catalog.text("profiles.noMailboxes")) {
        catalog.text("profiles.connections", values: ["connections": $0, "provider": $1])
      }
      let signIn = accounts.contains { $0.profile == id && $0.needsSignIn }
      return catalog.text(
        signIn ? "profiles.detail_authorization" : "profiles.detail", count: unread,
        values: ["connections": joined])
    }

    public func create(name: String) async throws {
      try await edit(nil, []) { $0.name = name }
    }

    /// Saves a name typed over `original`, unless the Profile has another name by now.
    public func rename(_ id: String, from original: String, to name: String) async throws {
      try await edit(id, ["name"]) {
        guard $0.name == original || $0.name == name else { throw SyncFailure.changed }
        $0.name = name
      }
    }

    public func restyle(_ id: String, color: String? = nil, icon: String? = nil) async throws {
      var fields = Set<String>()
      if color != nil { fields.insert("color") }
      if icon != nil { fields.insert("icon") }
      try await edit(id, fields) {
        if let color { $0.color = color }
        if let icon { $0.icon = icon == "firstLetter" ? nil : icon }
      }
    }

    /// Edits run in turn, so each starts from what the one before it saved.
    private func edit(
      _ id: String?, _ fields: Set<String>,
      _ change: @escaping (inout ProfileDetails) throws -> Void
    )
      async throws
    {
      let previous = last
      pending += 1
      defer { pending -= 1 }
      let next = Task {
        _ = await previous?.result
        let original = id.flatMap { self[$0] }
        guard id == nil || original != nil else { throw SyncFailure.changed }
        var edited = original ?? (id: "", name: "", color: nil, icon: nil, pending: true, nil)
        try change(&edited)
        // Choosing the same value again settles that field's conflict with another device.
        let contested = original?.competing.map { !fields.isDisjoint(with: $0.keys) } ?? false
        if let original, original == edited, !contested { return }
        try await save(original, edited, fields)
        // Another device may have chosen a different value for what this edit set.
        guard let competing = id.flatMap({ self[$0]?.competing }) else { return }
        if !fields.isDisjoint(with: competing.keys) { throw SyncFailure.changed }
      }
      last = next
      try await next.value
    }

    /// Why a change did not complete.
    public func refusal(_ change: Change, _ error: any Error) -> (title: String, message: String) {
      if case SyncFailure.upgradeRequired = error {
        return (
          catalog.text("profiles.upgradeTitle"),
          catalog.text(change == .new ? "profiles.upgradeMessage" : "profiles.upgradeRetry")
        )
      }
      let reason =
        if case SyncFailure.changed = error { "changed" } else { change.rawValue + "Failed" }
      return (
        catalog.text("profiles." + change.rawValue + "Title"), catalog.text("profiles." + reason)
      )
    }
  }
#endif
