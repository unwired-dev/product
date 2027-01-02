/// A connection whose Product Account keeps an encrypted Snooze document on this device, so that its
/// mailbox hides snoozed Threads from the first list on.
public protocol SnoozeStore: MailboxStore {
  /// The epochs that this device gave the connection before it adopted the published one. Empty
  /// for none.
  var formerEpochs: [String] { get }
  func snoozes() async throws(MailboxFailure) -> StoredPreferences
  /// Saves over the `expected` revision alone, and returns the new one.
  func saveSnoozes(_ document: String, expected: Int) async throws(MailboxFailure) -> Int
}
