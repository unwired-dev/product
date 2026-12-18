import MailDomain
import PrivateInbox

extension AppleSession {
  public struct Downloads: Sendable {
    fileprivate let inventory: PrivateInboxStore.Downloads

    public var mailboxes: [String: (messages: Int, attachments: Int, bytes: Int)] {
      inventory.mailboxes.mapValues { ($0.messages, $0.attachments, $0.bytes) }
    }
  }

  public func downloads(account: MailboxScope.Account) async throws -> Downloads {
    try await run { Downloads(inventory: try await vault.downloads(account: account.id)) }
  }

  public func clearDownloads(account: MailboxScope.Account, confirmed: Downloads) async throws {
    try await run {
      _ = try await vault.downloads(account: account.id, clearing: confirmed.inventory)
    }
  }
}

private extension PreferenceFile {
  var file: SessionVault.PreferenceFile {
    switch self {
    case .inbox: .inbox
    case .reading: .reading
    case .compose: .compose
    case .blocked: .blocked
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

  public func editProfile(account: String, profile: ProfileDetails, creating: Bool) throws {
    try read {
      try vault.editProfile(
        account: account, id: profile.id, name: profile.name,
        color: profile.color, icon: profile.icon, creating: creating)
    }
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
