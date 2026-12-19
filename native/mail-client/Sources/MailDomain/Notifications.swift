import Foundation

/// When a Draft's Send Reminder is due, and the time zone it was set in.
public struct DraftReminder: Equatable, Sendable {
  package let due: Date
  package let zone: TimeZone

  package init(due: Date, zone: TimeZone) {
    self.due = due
    self.zone = zone
  }
}

public typealias NotificationSettings = (authorized: Bool, previews: Bool, badge: Bool)
public typealias NotificationRules = (enabled: Bool, local: String?, published: String?)
public typealias MailAlert = (message: String, title: String, body: String)
public typealias MailBatch = (alerts: [MailAlert], permitted: @MainActor (Date) -> Bool)
public typealias ReminderAlert = (
  id: String, profile: String, draft: Draft.ID, dueAt: Int, title: String, body: String
)

@MainActor public protocol NotificationOperations: AnyObject {
  func notificationSettings() async -> NotificationSettings
  func badges(profile: String) -> Bool
  func setBadge(_ count: Int, account: String) async throws
  // Evaluate the final snapshot within the same registration gate as posting. A refused alert
  // doesn't stop the others. The first failure is thrown after them, as in `schedule`.
  func post(
    in scope: MailboxScope, previews: Bool, archive: String, read: String,
    alerts: (NotificationRules) -> MailBatch?) async throws
  func reminders(account: String) async throws -> StoredPreferences
  func schedule(
    _ alerts: [ReminderAlert], account: String, previews: Bool,
    draftRevision: Int, reminderRevision: Int,
    permitted: ([ReminderAlert], String?) -> [ReminderAlert]) async throws
}
