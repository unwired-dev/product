import Foundation
import MailDomain
import MailEngine
import Testing

@MainActor private final class NotificationFixture: NotificationOperations {
  let scope = MailboxScope(
    account: "account", connection: "one", epoch: "now",
    generation: "current", profile: "personal")
  var settings: NotificationSettings = (true, false, true)
  var rules: NotificationRules = (true, nil, nil)
  var mail = [MailAlert]()
  var counts = [Int]()
  var document: String?
  var schedules = [[ReminderAlert]]()

  func notificationSettings() async -> NotificationSettings { settings }
  func badges(profile: String) -> Bool { profile != "silent" }
  func setBadge(_ count: Int, account: String) async throws { counts.append(count) }
  func post(
    in scope: MailboxScope, previews: Bool, archive: String, read: String,
    alerts: (NotificationRules) -> [MailAlert]
  ) async throws {
    mail += alerts(rules)
  }
  func reminders(account: String) async throws -> StoredPreferences { (3, document) }
  func schedule(
    _ alerts: [ReminderAlert], account: String, previews: Bool,
    draftRevision: Int, reminderRevision: Int
  ) async throws {
    schedules.append(alerts)
  }

  func policy(_ drafts: DraftFixture) -> NotificationPolicy {
    NotificationPolicy(self, account: scope.account, drafts: DraftRepository(drafts)) {
      key, values in
      values["recipients"] ?? key
    }
  }
}

@Test @MainActor func onlyVisibleUnreadArrivalsExposeOptedInContent() async throws {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  let row = InboxMessage(
    id: "m", threadId: "t", sender: "", address: "from@example.org",
    subject: "private", preview: "", receivedAt: "", labels: ["INBOX", "UNREAD"],
    recipients: nil, attachment: nil, list: nil)
  var read = row, archived = row
  read.unread = false
  archived.labels = ["UNREAD"]
  await policy.arrived([read, archived, row, row], in: sink.scope)
  #expect(sink.mail.count == 1)
  #expect(sink.mail.first?.title == "")
  #expect(sink.mail.first?.body == "notifications.newMail")

  sink.settings.previews = true
  let hidden = #"{"profile":"personal","fields":{"sectionShown:one":{"value":false,"at":1}}}"#
  sink.rules = (true, nil, hidden)
  await policy.arrived([row], in: sink.scope)
  sink.rules = (true, #"{"profiles":[\#(hidden)]}"#, nil)
  await policy.arrived([row], in: sink.scope)
  sink.rules = (true, nil, "{}")
  await policy.arrived([row], in: sink.scope)
  sink.rules = (false, nil, nil)
  await policy.arrived([row], in: sink.scope)
  sink.rules.enabled = true
  sink.settings.authorized = false
  await policy.arrived([row], in: sink.scope)
  sink.settings.authorized = true
  await policy.arrived([row], in: sink.scope)
  #expect(sink.mail.count == 2)
  #expect(sink.mail.last?.title == row.address)
  #expect(sink.mail.last?.body == row.subject)
}

@Test @MainActor func badgeWaitsForCountedProfilesAndClearsWhenDisabled() async {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  let silent = MailboxScope(
    account: "account", connection: "two", epoch: "b",
    generation: "other", profile: "silent")
  await policy.reconcile(unread: [(sink.scope, 4), (silent, nil)])
  await policy.reconcile(unread: [(sink.scope, nil)])
  sink.settings.badge = false
  await policy.reconcile(unread: [(sink.scope, nil)])
  #expect(sink.counts == [4, 0])
}

@Test @MainActor func reminderOwnershipDeadlinesAndLockedDrafts() async throws {
  let sink = NotificationFixture()
  let drafts = DraftFixture()
  let policy = sink.policy(drafts)
  drafts.document = """
    {"version":1,"drafts":[{"id":"d","connection":"one","from":"a@example.org","subject":"private",
    "to":[{"name":"Sam","address":"s@example.org"}],"cc":[],"bcc":[],"updatedAt":1,
    "body":[{"kind":"paragraph","spans":[]}]}]}
    """
  sink.document = #"""
    {"reminders":[{"profile":"personal","draft":"d","dueAt":2222222222000,"timeZone":"UTC"},
      {"profile":"other","draft":"d","dueAt":3333333333000,"timeZone":"UTC"}],
      "notifies":["[\"personal\",\"d\"]"]}
    """#
  sink.settings.previews = true
  #expect(await policy.reminderDeadlines(profile: "personal") == ["d": 2222222222000])
  // The device does not own this notification, but its overdue Draft still needs attention.
  #expect(await policy.reminderDeadlines(profile: "other") == ["d": 3333333333000])
  await policy.reconcile(unread: [])
  let first = try #require(sink.schedules.first)
  #expect(first.count == 1)
  #expect(first.first?.dueAt == 2222222222000)
  #expect(first.first?.title == "private")
  #expect(first.first?.body == "Sam")
  sink.settings.previews = false
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.first?.id == #"send-reminder.2222222222000.["personal","d"]"#)
  #expect(sink.schedules.last?.first?.title == "")
  #expect(sink.schedules.last?.first?.body == "notifications.reminder")
  drafts.beforeRead = { throw DraftFailure.unavailable }
  await policy.reconcile(unread: [])
  #expect(sink.schedules.count == 2)
  drafts.document = nil
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.isEmpty == true)
}
