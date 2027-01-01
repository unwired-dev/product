/// A connection whose Product Account keeps an encrypted Snooze document on this device, so that its
/// mailbox hides snoozed Threads from the first list on.
public protocol SnoozeStore: MailboxStore {
  func snoozes() async throws(MailboxFailure) -> StoredPreferences
}
