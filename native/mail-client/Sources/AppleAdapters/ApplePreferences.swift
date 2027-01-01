import MailDomain
import PrivateInbox

extension AppleSession {
  /// What mail takes on this device. Clearing needs the copy the person confirmed.
  public struct Downloads: Sendable {
    fileprivate let inventory: PrivateInboxStore.Downloads

    /// Bodies and attachments, with the ones still open.
    public var stored: Int { total(\.stored) }
    public var clearable: Int { total(\.bytes) }
    /// The message lists and history, which are also what search reads.
    public var lists: Int { total(\.lists) }

    private func total(_ size: (PrivateInboxStore.Downloads.Mailbox) -> Int) -> Int {
      inventory.mailboxes.values.reduce(0) { $0 + size($1) }
    }

    public func usage(of messages: [String], in connection: MailboxScope.Connection.ID) -> (
      attachments: Int, bodies: Int, bytes: Int
    ) { inventory.usage(of: messages, in: connection.rawValue) }
  }

  public func downloads(account: MailboxScope.Account) async throws(MailboxFailure) -> Downloads {
    do { return Downloads(inventory: try await vault.downloads(account: account.id)) } catch {
      throw failure(error)
    }
  }

  /// Throws `.conflict` without removing anything if the copies changed since `confirmed`.
  public func clearDownloads(account: MailboxScope.Account, confirmed: Downloads)
    async throws(MailboxFailure)
  {
    do {
      _ = try await vault.downloads(account: account.id, clearing: confirmed.inventory)
    } catch { throw failure(error) }
  }
}

private extension PreferenceFile {
  var file: SessionVault.PreferenceFile {
    switch self {
    case .inbox: .inbox
    case .reading: .reading
    case .compose: .compose
    case .blocked: .blocked
    case .rules: .rules
    }
  }
}

extension AppleSession: PreferenceOperations {
  public func beginPreferences(account: String, profile: String) throws {
    try beginCommand()
    try validatePreferences(account: account, profile: profile)
  }

  public func acquirePreferences(account: String, profile: String) async throws {
    await vault.beginRestoration()
    try validatePreferences(account: account, profile: profile)
  }

  private func validatePreferences(account: String, profile: String) throws {
    do {
      try Task.checkCancellation()
      let current = try profiles(account: account)
      guard profile == "default" || current.contains(where: { $0.id == profile })
      else { throw SyncFailure.changed }
    } catch {
      endCommand()
      throw error
    }
  }

  public func endPreferences() { endCommand() }

  public func profiles(account: String) throws -> [ProfileDetails] {
    try read { try vault.profiles(account: account) }
  }

  public func editProfile(
    account: String, profile: ProfileDetails, creating: Bool, settling: Set<String>
  ) throws {
    try read {
      try vault.editProfile(
        account: account, id: profile.id, name: profile.name,
        color: profile.color, icon: profile.icon, creating: creating, settling: settling)
    }
  }

  public func requireProfileSupport() async throws {
    try await run(vault.requireProfileSupport)
  }

  public func publishProfiles() async throws {
    try await run(vault.publishProfiles)
  }

  public func badges(profile: String) -> Bool { vault.badges(profile: profile) }
  public func setBadges(_ enabled: Bool, profile: String) {
    vault.setBadges(enabled, profile: profile)
  }

  public func open(_ file: PreferenceFile, account: String) async throws -> StoredPreferences {
    try await run { try await vault.openPreferences(file.file, account: account) }
  }

  public func save(_ file: PreferenceFile, account: String, revision: Int, document: String)
    async throws -> Int
  {
    try await run {
      try await vault.savePreferences(
        file.file, account: account, revision: revision, document: document)
    }
  }

  public func pull(_ file: PreferenceFile, account: String, profile: String) async throws
    -> PublishedPreferences?
  {
    try await run { try await vault.pullPreferences(file.file, account: account, profile: profile) }
  }

  public func push(
    _ file: PreferenceFile, account: String, profile: String, document: String,
    over previous: PublishedPreferences?
  ) async throws -> Bool {
    try await run {
      try await vault.pushPreferences(
        file.file, account: account, profile: profile,
        document: document, version: (previous?.version ?? 0) + 1, expected: previous?.updatedAt)
    }
  }
}
