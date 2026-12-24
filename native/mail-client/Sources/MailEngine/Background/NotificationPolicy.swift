import Foundation
import MailDomain

@MainActor public final class NotificationPolicy {
  private let adapter: any NotificationOperations
  private let account: MailboxScope.Account
  private let drafts: DraftRepository
  private let text: (String, [String: String]) -> String
  private let failed: (any Error) -> Void

  public init(
    _ adapter: any NotificationOperations, account: MailboxScope.Account,
    drafts: DraftRepository, failed: @escaping (any Error) -> Void = { _ in },
    text: @escaping (String, [String: String]) -> String
  ) {
    self.adapter = adapter
    self.account = account
    self.drafts = drafts
    self.text = text
    self.failed = failed
  }

  // The committed provider checkpoint owns replay protection across batches and launches.
  public func arrived(_ rows: [InboxMessage], in scope: MailboxScope) async {
    guard !rows.isEmpty, scope.account == account, let profile = scope.profile,
      scope.connection.epoch?.isEmpty == false
    else { return }
    let settings = await adapter.notificationSettings()
    guard settings.authorized, !Task.isCancelled else { return }
    do {
      try await adapter.post(
        in: scope, previews: settings.previews,
        archive: text("contextMenu.archive", [:]), read: text("contextMenu.read", [:])
      ) { rules in
        guard rules.enabled else { return nil }
        let permitted: @MainActor (Date) -> Bool
        do {
          guard
            let rule = try PreferenceStore.interruptions(
              rules, profile: profile, connection: scope.connection.id)
          else { return nil }
          permitted = rule
        } catch {
          // Unreadable rules post nothing, because the mailbox may be hidden or quiet.
          failed(error)
          return nil
        }
        var seen = Set<String>()
        let alerts: [MailAlert] = rows.compactMap { row in
          guard row.unread, row.inView("INBOX"), !row.id.isEmpty, seen.insert(row.id).inserted
          else { return nil }
          guard settings.previews else { return (row.id, "", text("notifications.newMail", [:])) }
          return (
            row.id, row.sender.isEmpty ? row.address : row.sender,
            row.subject.isEmpty ? text("notifications.noSubject", [:]) : row.subject
          )
        }
        return (alerts, permitted)
      }
    } catch { failed(error) }
  }

  // Only a connected wake pulls settings. Editing a Draft or reconciling its
  // badge locally must not require network access or overwrite offline changes.
  public func refreshReminderPreferences(_ refresh: (String) async throws -> Void) async {
    guard drafts.vault.accountID == account.id,
      let document = try? await adapter.reminders(account: account.id).document,
      let reminders = try? JSONDecoder().decode(Reminders.self, from: Data(document.utf8))
    else { return }
    let profiles = Set(
      (reminders.notifies ?? []).compactMap { key -> String? in
        guard let pair = try? JSONDecoder().decode([String].self, from: Data(key.utf8)),
          pair.count == 2, !pair[0].isEmpty
        else { return nil }
        return pair[0]
      })
    for profile in profiles.sorted() {
      guard !Task.isCancelled else { return }
      try? await refresh(profile)
    }
  }

  // Notification ownership controls alert delivery, not which Drafts need attention.
  public func reminders(profile: String) async -> [Draft.ID: DraftReminder] {
    guard drafts.vault.accountID == account.id,
      let document = try? await adapter.reminders(account: account.id).document,
      let stored = try? JSONDecoder().decode(Reminders.self, from: Data(document.utf8))
    else { return [:] }
    var found = [Draft.ID: DraftReminder]()
    for reminder in stored.reminders where reminder.profile == profile {
      found[reminder.draft] = DraftReminder(
        due: Date(timeIntervalSince1970: Double(reminder.dueAt) / 1000),
        zone: TimeZone(identifier: reminder.timeZone) ?? .current)
    }
    return found
  }

  public func allowed() async -> Bool { await adapter.notificationSettings().authorized }

  public func reconcile(unread: [(MailboxScope, Int?)]) async {
    guard drafts.vault.accountID == account.id else { return }
    let settings = await adapter.notificationSettings()
    guard !Task.isCancelled else { return }
    if let count = badge(unread, settings) {
      do { try await adapter.setBadge(count, account: account.id) } catch { failed(error) }
    }
    // A locked or malformed file is not an empty schedule.
    do {
      let stored = try await adapter.reminders(account: account.id)
      let reminders = try stored.document.map {
        try JSONDecoder().decode(Reminders.self, from: Data($0.utf8))
      }
      let owned = Set(reminders?.notifies ?? [])
      let listed = try await drafts.read()
      let byID = Dictionary(uniqueKeysWithValues: listed.document.drafts.map { ($0.id, $0) })
      let encoder = JSONEncoder()
      encoder.outputFormatting = .withoutEscapingSlashes
      var alerts = [ReminderAlert]()
      for reminder in reminders?.reminders ?? [] {
        guard !reminder.profile.isEmpty, TimeZone(identifier: reminder.timeZone) != nil
        else { return }
        let key = String(
          decoding: try encoder.encode([reminder.profile, reminder.draft.rawValue]), as: UTF8.self)
        // Its Profile's quiet hours apply, so a reminder from before the Draft's mailbox moved posts
        // nothing. Neither does one for a quarantined mailbox. An unreadable owner leaves the
        // schedule alone, as a locked file does.
        guard owned.contains(key), let draft = byID[reminder.draft],
          try !drafts.connections(of: [draft], ownedBy: reminder.profile).isEmpty
        else { continue }
        let (title, body) = content(draft, previews: settings.previews)
        let prefix = settings.previews ? "send-reminder.preview." : "send-reminder."
        alerts.append(
          (
            prefix + "\(reminder.dueAt)." + key, reminder.profile, draft.id,
            reminder.dueAt, title, body
          ))
      }
      try Task.checkCancellation()
      try await adapter.schedule(
        alerts, account: account.id, previews: settings.previews,
        draftRevision: listed.revision, reminderRevision: stored.revision,
        permitted: PreferenceStore.permittedReminders)
    } catch {
      // Drafts opened before a mailbox was replaced fail to read, which is expected.
      if (drafts.vault as? any DeliveryOperations)?.isCurrent != false { failed(error) }
    }
  }

  private func badge(_ unread: [(MailboxScope, Int?)], _ settings: NotificationSettings) -> Int? {
    guard settings.authorized && settings.badge else { return 0 }
    var total = 0
    for (scope, count) in unread {
      guard scope.account == account, let profile = scope.profile else { return nil }
      guard adapter.badges(profile: profile) else { continue }
      guard let count else { return nil }
      total += count
    }
    return total
  }

  private struct Reminders: Decodable {
    struct Entry: Decodable {
      let profile, timeZone: String
      let draft: Draft.ID
      let dueAt: Int
    }
    let reminders: [Entry]
    let notifies: [String]?
  }

  private func content(_ draft: Draft, previews: Bool) -> (String, String) {
    guard previews else { return ("", text("notifications.reminder", [:])) }
    let title = draft.subject.isEmpty ? text("notifications.noSubject", [:]) : draft.subject
    var names = (draft.to + draft.cc + draft.bcc).map { $0.name ?? $0.address }
    guard let last = names.popLast() else { return (title, text("notifications.reminderOwn", [:])) }
    let recipients =
      names.isEmpty
      ? last
      : text(
        "notifications.reminderRecipients",
        ["names": names.joined(separator: ", "), "last": last])
    return (title, text("notifications.reminderTo", ["recipients": recipients]))
  }
}
