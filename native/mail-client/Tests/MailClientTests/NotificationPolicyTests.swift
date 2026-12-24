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
  var submissionTimes = [Date]()
  var counts = [Int]()
  var document: String?
  var preferences: String?
  var schedules = [[ReminderAlert]]()
  var failures = [any Error]()
  // Requests the system refuses: a message's identifier, "badge" or "schedule".
  var refuses = Set<String>()

  private func request(_ name: String) throws {
    if refuses.contains(name) { throw SessionFailure.unavailable }
  }

  func notificationSettings() async -> NotificationSettings { settings }
  func badges(profile: String) -> Bool { profile != "silent" }
  func setBadge(_ count: Int, account: String) async throws {
    try request("badge")
    counts.append(count)
  }
  func post(
    in scope: MailboxScope, previews: Bool, archive: String, read: String,
    alerts: (NotificationRules) -> MailBatch?
  ) async throws {
    guard let batch = alerts(rules) else { return }
    var refused: (any Error)?
    for alert in batch.alerts {
      guard batch.permitted(submissionTimes.isEmpty ? .now : submissionTimes.removeFirst()) else {
        break
      }
      do {
        try request(alert.message)
        mail.append(alert)
      } catch { refused = refused ?? error }
    }
    if let refused { throw refused }
  }
  func reminders(account: String) async throws -> StoredPreferences { (3, document) }
  func schedule(
    _ alerts: [ReminderAlert], account: String, previews: Bool,
    draftRevision: Int, reminderRevision: Int,
    permitted: ([ReminderAlert], String?) -> [ReminderAlert]
  ) async throws {
    schedules.append(permitted(alerts, preferences))
    try request("schedule")
  }

  func policy(_ drafts: DraftFixture) -> NotificationPolicy {
    NotificationPolicy(
      self, account: scope.account, drafts: DraftRepository(drafts),
      failed: { self.failures.append($0) }
    ) { key, values in
      values["recipients"] ?? key
    }
  }
}

@Test @MainActor func onlyVisibleUnreadArrivalsExposeOptedInContent() async throws {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  let row = InboxMessage(
    id: "m", thread: "t", sender: "", address: "from@example.org",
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
  #expect(sink.failures.isEmpty)
  // A copy that cannot be read may hide this mailbox.
  sink.rules = (true, nil, "{}")
  await policy.arrived([row], in: sink.scope)
  #expect(sink.failures as? [SyncFailure] == [.rejected])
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

@Test @MainActor func quietHoursCanBeginDuringOneArrivalBatch() async {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  sink.rules.published = #"{"profile":"personal","fields":{"quietEnabled":{"value":true,"at":1}}}"#
  let day = Calendar.current.startOfDay(for: .now)
  sink.submissionTimes = [21, 22].map {
    Calendar.current.date(bySettingHour: $0, minute: 0, second: 0, of: day)!
  }
  let rows = ["one", "two"].map { id in
    InboxMessage(
      id: id, thread: .init(stringLiteral: id), sender: "", address: "from@example.org",
      subject: "", preview: "",
      receivedAt: "", labels: ["INBOX", "UNREAD"], recipients: nil, attachment: nil, list: nil)
  }
  await policy.arrived(rows, in: sink.scope)
  #expect(sink.mail.map(\.message) == ["one"])
}

@Test @MainActor func refusedRequestsAreRecordedAndLaterOnesStillRun() async {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  let rows = ["one", "two", "three"].map { id in
    InboxMessage(
      id: id, thread: .init(stringLiteral: id), sender: "", address: "from@example.org",
      subject: "", preview: "",
      receivedAt: "", labels: ["INBOX", "UNREAD"], recipients: nil, attachment: nil, list: nil)
  }
  sink.refuses = ["one"]
  await policy.arrived(Array(rows[..<2]), in: sink.scope)
  #expect(sink.failures as? [SessionFailure] == [.unavailable])
  await policy.arrived([rows[2]], in: sink.scope)
  #expect(sink.mail.map(\.message) == ["two", "three"])

  // A refused badge doesn't hold back the reminders, and both are set again next time.
  sink.refuses = ["badge", "schedule"]
  await policy.reconcile(unread: [(sink.scope, 2)])
  #expect(sink.schedules.count == 1)
  #expect(sink.failures.count == 3)
  sink.refuses = []
  await policy.reconcile(unread: [(sink.scope, 2)])
  #expect(sink.counts == [2])
  #expect(sink.schedules.count == 2)
  #expect(sink.failures.count == 3)
}

@Test @MainActor func unreadableDraftsAreRecordedUnlessTheirMailboxWasReplaced() async {
  let sink = NotificationFixture()
  let drafts = DeliveryFixture()
  let policy = sink.policy(drafts)
  for current in [false, true] {
    #expect(sink.failures.isEmpty)
    drafts.isCurrent = current
    drafts.beforeRead = { throw SessionFailure.unavailable }
    await policy.reconcile(unread: [])
  }
  #expect(sink.failures as? [SessionFailure] == [.unavailable])
}

@Test func quietScheduleUsesWallClockAcrossBothClockChanges() throws {
  var local = Calendar(identifier: .gregorian)
  local.timeZone = try #require(TimeZone(identifier: "America/New_York"))
  var schedule = PreferenceStore.QuietSchedule()
  schedule.enabled = true
  func quiet(_ moment: String) throws -> Bool {
    let instant = try Date(moment, strategy: .iso8601)
    return schedule.contains(instant, calendar: local)
  }
  // Spring forward skips 02:00. The end remains 07:00 local.
  #expect(try !quiet("2026-03-08T02:59:00Z"))
  #expect(try quiet("2026-03-08T03:00:00Z"))
  #expect(try quiet("2026-03-08T10:59:00Z"))
  #expect(try !quiet("2026-03-08T11:00:00Z"))
  // Both occurrences of 01:30 are inside this same-day interval.
  schedule.start = 60
  schedule.end = 120
  #expect(try quiet("2026-11-01T05:30:00Z"))
  #expect(try quiet("2026-11-01T06:30:00Z"))
  #expect(try !quiet("2026-11-01T07:00:00Z"))
}

@Test @MainActor func quietSchedulesRespectProfileAndBothCopiesWithoutSuppressingBadges() async {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  let row = InboxMessage(
    id: "m", thread: "t", sender: "", address: "from@example.org",
    subject: "private", preview: "", receivedAt: "", labels: ["INBOX", "UNREAD"],
    recipients: nil, attachment: nil, list: nil)
  let quiet = #"{"profile":"personal","fields":{"quietUntil":{"value":8640000000000000,"at":1}}}"#
  let local = #"{"profiles":[\#(quiet)]}"#
  sink.rules = (true, local, nil)
  await policy.arrived([row], in: sink.scope)
  sink.rules = (true, nil, quiet)
  await policy.arrived([row], in: sink.scope)
  let indefinite = quiet.replacing("8640000000000000", with: "null")
  let schedule =
    #"{"profile":"personal","fields":{"quietEnabled":{"value":true,"at":1},"quietStart":{"value":420,"at":1}}}"#
  let conflicted = schedule.replacing(
    #""value":true"#,
    with: #""value":false,"conflict":{"value":true,"at":2}"#)
  let invalid = schedule.replacing("420", with: "1440")
  for value in [indefinite, schedule, conflicted, invalid] {
    sink.rules = (true, nil, value)
    await policy.arrived([row], in: sink.scope)
    sink.rules = (true, #"{"profiles":[\#(value)]}"#, nil)
    await policy.arrived([row], in: sink.scope)
  }
  #expect(sink.mail.isEmpty)
  await policy.reconcile(unread: [(sink.scope, 2)])
  #expect(sink.counts == [2])
  sink.rules = (true, local.replacing("personal", with: "work"), nil)
  await policy.arrived([row], in: sink.scope)
  #expect(sink.mail.count == 1)
  sink.rules = (true, nil, quiet.replacing("8640000000000000", with: "1"))
  await policy.arrived([row], in: sink.scope)
  #expect(sink.mail.count == 2)
}

@Test @MainActor func quietConflictsKeepBothPeriodsAndPermitTheGap() async throws {
  let sink = NotificationFixture()
  let policy = sink.policy(DraftFixture())
  let row = InboxMessage(
    id: "m", thread: "t", sender: "", address: "from@example.org",
    subject: "private", preview: "", receivedAt: "", labels: ["INBOX", "UNREAD"],
    recipients: nil, attachment: nil, list: nil)
  let day = Calendar.current.startOfDay(for: .now)
  func expectDelivery(_ times: [Int], start: (Int, Int), end: (Int, Int), allowed: Set<Int>)
    async throws
  {
    sink.rules.local = #"""
      {"profiles":[{"profile":"personal","fields":{
        "quietEnabled":{"value":true,"at":1},
        "quietStart":{"value":\#(start.0 * 60),"at":1,"conflict":{"value":\#(start.1 * 60),"at":2}},
        "quietEnd":{"value":\#(end.0 * 60),"at":1,"conflict":{"value":\#(end.1 * 60),"at":2}}
      }}]}
      """#
    for hour in times {
      let instant = try #require(
        Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day))
      sink.submissionTimes = [instant]
      let count = sink.mail.count
      await policy.arrived([row], in: sink.scope)
      #expect(sink.mail.count == count + (allowed.contains(hour) ? 1 : 0))
    }
  }
  try await expectDelivery(
    [9, 10, 13, 17, 18], start: (9, 17), end: (10, 18), allowed: [10, 13, 18])
  try await expectDelivery([21, 22, 7, 8, 12], start: (21, 22), end: (7, 8), allowed: [8, 12])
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
  let due = Date(timeIntervalSince1970: 2_222_222_222)
  #expect(await policy.reminders(profile: "personal") == ["d": .init(due: due, zone: .gmt)])
  // The device does not own this notification, but its overdue Draft still needs attention.
  #expect(
    await policy.reminders(profile: "other")["d"]?.due
      == Date(timeIntervalSince1970: 3_333_333_333))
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
  var pulled = [String]()
  await policy.refreshReminderPreferences { profile in
    pulled.append(profile)
    sink.preferences =
      #"{"profiles":[{"profile":"personal","fields":{"quietUntil":{"value":null,"at":1}}}]}"#
  }
  #expect(pulled == ["personal"])
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.isEmpty == true)
  drafts.beforeRead = { throw DraftFailure.unavailable }
  await policy.reconcile(unread: [])
  #expect(sink.schedules.count == 3)
  sink.preferences =
    #"{"profiles":[{"profile":"personal","fields":{"quietUntil":{"value":2222222222001,"at":1}}}]}"#
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.isEmpty == true)
  sink.preferences =
    #"{"profiles":[{"profile":"personal","fields":{"quietUntil":{"value":2222222222000,"at":1}}}]}"#
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.count == 1)
  drafts.document = nil
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.isEmpty == true)
}

@Test @MainActor func reminderAlertsFollowTheDraftsCurrentProfile() async throws {
  let sink = NotificationFixture()
  let drafts = DraftFixture()
  let policy = sink.policy(drafts)
  // The Draft's connection moved from Work to Personal, and this device owns both reminders.
  drafts.document = """
    {"version":1,"drafts":[{"id":"d","connection":"one","from":"a@example.org","subject":"private",
    "to":[],"cc":[],"bcc":[],"updatedAt":1,"body":[{"kind":"paragraph","spans":[]}]}]}
    """
  sink.document = #"""
    {"reminders":[{"profile":"work","draft":"d","dueAt":2222222222000,"timeZone":"UTC"},
      {"profile":"personal","draft":"d","dueAt":3333333333000,"timeZone":"UTC"}],
      "notifies":["[\"work\",\"d\"]","[\"personal\",\"d\"]"]}
    """#
  sink.settings.previews = true
  sink.preferences =
    #"{"profiles":[{"profile":"personal","fields":{"quietUntil":{"value":null,"at":1}}}]}"#
  await policy.reconcile(unread: [])
  // An empty schedule also withdraws the alerts that are already pending.
  #expect(sink.schedules.map(\.count) == [0])
  sink.preferences = nil
  await policy.reconcile(unread: [])
  #expect(
    sink.schedules.last?.map(\.id)
      == [#"send-reminder.preview.3333333333000.["personal","d"]"#])
  drafts.profileFailure = .unavailable
  await policy.reconcile(unread: [])
  #expect(sink.schedules.count == 2)
  #expect(sink.failures.count == 1)
  // Owning the stale reminder never claims the matching one that another device set.
  drafts.profileFailure = nil
  sink.document = sink.document?.replacing(#","[\"personal\",\"d\"]""#, with: "")
  await policy.reconcile(unread: [])
  #expect(sink.schedules.count == 3)
  #expect(sink.schedules.last?.isEmpty == true)
}

@Test @MainActor func quarantinedMailboxWithdrawsOnlyItsOwnReminderAlerts() async throws {
  let sink = NotificationFixture()
  let drafts = DraftFixture()
  let policy = sink.policy(drafts)
  drafts.document = """
    {"version":1,"drafts":[{"id":"d","connection":"one","from":"a@example.org","subject":"private",
    "to":[],"cc":[],"bcc":[],"updatedAt":1,"body":[{"kind":"paragraph","spans":[]}]},
    {"id":"e","connection":"two","from":"b@example.org","subject":"kept",
    "to":[],"cc":[],"bcc":[],"updatedAt":1,"body":[{"kind":"paragraph","spans":[]}]}]}
    """
  sink.document = #"""
    {"reminders":[{"profile":"personal","draft":"d","dueAt":2222222222000,"timeZone":"UTC"},
      {"profile":"personal","draft":"e","dueAt":3333333333000,"timeZone":"UTC"}],
      "notifies":["[\"personal\",\"d\"]","[\"personal\",\"e\"]"]}
    """#
  drafts.quarantined = ["one"]
  await policy.reconcile(unread: [])
  #expect(sink.schedules.map { $0.map(\.draft) } == [["e"]] && sink.failures.isEmpty)
  drafts.quarantined = []
  await policy.reconcile(unread: [])
  #expect(sink.schedules.last?.map(\.draft) == ["d", "e"])
}
