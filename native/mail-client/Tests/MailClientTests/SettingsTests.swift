@testable import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import MailScenarios
@testable import MailPresentation
import Testing

@testable import PrivateInbox

// The maintained Inbox publisher keeps only value and at, even for unknown fields.
@MainActor private func republishWithCompactDensity(
  _ phone: ScenarioPreferences, account: String, endEditedAt: Int
) async throws {
  let before = try phone.pull(.inbox, account: account, profile: "default")
  let other = """
    {"profile":"default","fields":{"quietEnd":{"value":420,"at":\(endEditedAt)},
    "density":{"value":"compact","at":300}}}
    """
  #expect(
    try await phone.push(
      .inbox, account: account, profile: "default", document: other, over: before))
}

// Publishing Profiles holds the session, so it comes last, and its refusal must not keep an edit made
// offline from the other devices.
@Test(.hangLimit) @MainActor
func activationSendsOfflineEditsWhenProfilesCannotPublish() async throws {
  let sync = ScenarioPreferences.Sync()
  let phone = ScenarioPreferences(sync: sync)
  phone.profiles = [("work", "Work", nil, nil, false, nil)]
  let account = MacInboxFixture.personal.scope.account
  let store = PreferenceStore(phone, account: account, device: .iphone)
  phone.offline = true
  try await store.selection(.quietEnabled, profile: "default", setting: .quietEnabled(true))
  await #expect(throws: SyncFailure.rejected) { try await store.retryPending() }
  // The saved choice holds until a sync succeeds.
  #expect(
    try await store.selection(.quietEnabled, profile: "default").choice == .quietEnabled(true))
  phone.offline = false
  await #expect(throws: SyncFailure.rejected) { try await store.retryPending() }
  let mac = PreferenceStore(ScenarioPreferences(sync: sync), account: account)
  try await mac.synchronize(.inbox, profile: "default")
  #expect(try await mac.selection(.quietEnabled, profile: "default").choice == .quietEnabled(true))
}

// Another activation can be hours away, and the new Profile's mail would follow the defaults.
@Test(.hangLimit) @MainActor
func aProfileLearnedByPublishingGetsItsSettings() async throws {
  let sync = ScenarioPreferences.Sync()
  let account = MacInboxFixture.personal.scope.account
  let work: ProfileDetails = ("work", "Work", nil, nil, false, nil)
  let mac = ScenarioPreferences(sync: sync)
  mac.profiles = [work]
  let sent = PreferenceStore(mac, account: account)
  try await sent.selection(.quietEnabled, profile: "work", setting: .quietEnabled(true))
  try await sent.synchronize(.inbox, profile: "work")
  let phone = ScenarioPreferences(sync: sync)
  phone.learned = [work]
  let store = PreferenceStore(phone, account: account, device: .iphone)
  // This vault keeps only Inbox settings, so the pass ends with a refusal.
  await #expect(throws: SyncFailure.rejected) { try await store.retryPending() }
  #expect(try await store.selection(.quietEnabled, profile: "work").choice == .quietEnabled(true))
}

@Test(.hangLimit) @MainActor
func quietOffSurvivesAnEarlierOnPublishFinishingLast() async throws {
  let sync = ScenarioPreferences.Sync()
  let phone = ScenarioPreferences(sync: sync)
  let account = MacInboxFixture.personal.scope.account
  let store = PreferenceStore(phone, account: account, device: .iphone)
  let row = QuietSettings.Row(.quietEnabled, profile: "default")
  try await store.selection(row.field, profile: row.profile, setting: .quietEnabled(false))
  try await store.synchronize(.inbox, profile: row.profile)
  var reconciliations = 0
  let model = QuietSettings(store: store, profile: row.profile, profiles: [row.profile]) {
    reconciliations += 1
  }
  await model.load()

  let first = Gate()
  defer { first.open() }
  phone.beforePush = {
    phone.beforePush = nil
    try await first.hold()
  }
  model.choose(
    .quietEnabled(true), for: row, observed: try #require(model.selection(row)), offline: false)
  await first.entered()
  model.choose(
    .quietEnabled(false), for: row, observed: try #require(model.selection(row)), offline: false)
  try await waitUntil { !model.saving(row) }

  // A background refresh uses a separate store. Neither it nor the second edit can
  // confirm Off against the old remote copy while On can still land.
  let refresh = Task.immediate {
    try await PreferenceStore(phone, account: account).synchronize(.inbox, profile: row.profile)
  }
  try await store.synchronize(.inbox, profile: "work")
  let local = try await store.selection(row.field, profile: row.profile)
  #expect(local.pending && local.choice == .quietEnabled(false))
  #expect(model.waiting(row) && model.value(row) == .quietEnabled(false))

  first.open()
  try await refresh.value
  // Both edits reconcile once after saving locally and once after synchronization.
  try await waitUntil { reconciliations == 4 }
  #expect(!model.waiting(row))
  #expect(!model.failed && model.value(row) == .quietEnabled(false))
  let mac = PreferenceStore(ScenarioPreferences(sync: sync), account: account)
  try await mac.synchronize(.inbox, profile: row.profile)
  let published = try await mac.selection(row.field, profile: row.profile)
  #expect(published.choice == .quietEnabled(false) && published.edit == local.edit)
}

@Test @MainActor func quietOffersTheEveningOnlyWhileItIsAhead() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
  func evening(_ now: String) throws -> Date? {
    QuietSettings.evening(after: try Date(now, strategy: .iso8601), calendar: calendar)
  }
  let six = try Date("2026-12-26T17:00:00Z", strategy: .iso8601)
  #expect(try evening("2026-12-26T08:00:00Z") == six)
  #expect(try evening("2026-12-26T16:59:59Z") == six)
  #expect(try evening("2026-12-26T17:00:00Z") == nil)
  #expect(try evening("2026-12-26T18:00:00Z") == nil)
}

@Test @MainActor func imapAtAnAppleAddressIsICloudMail() {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let catalog = InterfaceCatalog(directory: directory)
  func name(_ provider: String, _ address: String) -> String {
    catalog.text(InboxConnection.providerKey(provider, address: address))
  }
  for address in ["mara@icloud.com", "mara@me.com", "Mara@Mac.com"] {
    #expect(name("imap", address) == "iCloud Mail")
  }
  #expect(name("imap", "mara@example.org") == "IMAP")
  #expect(name("imap", "") == "IMAP")
  #expect(name("gmail", "mara@icloud.com") == "Gmail")
}

@Test(.hangLimit) @MainActor
func quietEditsSurviveConfirmationAndAnOlderClientsUnrelatedPublish() async throws {
  let phone = ScenarioPreferences()
  let account = MacInboxFixture.personal.scope.account
  let store = PreferenceStore(phone, account: account, device: .iphone, now: { 100 })
  let model = QuietSettings(store: store, profile: "default", profiles: ["default"]) {}
  let end = QuietSettings.Row(.quietEnd, profile: "default")
  try await store.selection(.quietEnd, profile: "default", setting: .quietEnd(420), offline: true)
  await model.load()
  let displayed = try #require(model.selection(end))
  #expect(displayed.pending && displayed.edit?.offline == true)
  try await store.synchronize(.inbox, profile: "default")
  await model.load()
  #expect(!model.waiting(end))
  phone.offline = true
  model.choose(.quietEnd(450), for: end, observed: displayed, offline: true)
  try await waitUntil { !model.saving(end) }
  #expect(!model.failed && model.waiting(end) && model.value(end) == .quietEnd(450))

  phone.offline = false
  try await republishWithCompactDensity(phone, account: account.id, endEditedAt: 100)
  try await store.synchronize(.inbox, profile: "default")
  let confirmed = try await store.selection(.quietEnd, profile: "default")
  #expect(!confirmed.pending && confirmed.competing == nil && confirmed.choice == .quietEnd(450))
  #expect(try await store.selection(.density, profile: "default").choice == .density(.compact))
}

@Test(.hangLimit) @MainActor
func quietChoicesRequireTheDisplayedEditsAndConfirmSeparately()
  async throws
{
  let sync = ScenarioPreferences.Sync()
  let phone = ScenarioPreferences(sync: sync)
  let account = MacInboxFixture.personal.scope.account
  let here = PreferenceStore(phone, account: account, device: .iphone, now: { 100 })
  let mac = PreferenceStore(
    ScenarioPreferences(sync: sync), account: account, device: .mac, now: { 200 })
  let model = QuietSettings(store: here, profile: "default", profiles: ["default", "work"]) {}
  let end = QuietSettings.Row(.quietEnd, profile: "default")
  let work = QuietSettings.Row(.quietUntil, profile: "work")
  await model.load()
  phone.offline = true
  model.choose(
    .quietEnd(450), for: end, observed: try #require(model.selection(end)), offline: true)
  model.choose(
    .quietUntil(0), for: work, observed: try #require(model.selection(work)), offline: true)
  #expect(model.waiting(end) && model.waiting(work))
  try await waitUntil { !model.saving(end) && !model.saving(work) }
  try await mac.selection(.quietEnd, profile: "default", setting: .quietEnd(420))
  try await mac.synchronize(.inbox, profile: "default")
  phone.offline = false
  try await here.synchronize(.inbox, profile: "default")
  await model.load()
  let first = try #require(model.selection(end))
  #expect(first.choice == .quietEnd(450) && first.competing == .quietEnd(420))
  #expect(first.edit?.offline == true && first.otherEdit?.device == .mac)

  // An older client can republish the same competing edit without its device kind.
  try await republishWithCompactDensity(phone, account: account.id, endEditedAt: 200)
  try await here.synchronize(.inbox, profile: "default")
  #expect(try await here.selection(.quietEnd, profile: "default") == first)

  // Another device changes its mind twice. The pair looks the same but the edit is new.
  for minutes in [480, 420] {
    try await mac.selection(.quietEnd, profile: "default", setting: .quietEnd(minutes))
    try await mac.synchronize(.inbox, profile: "default")
  }
  try await here.synchronize(.inbox, profile: "default")
  model.choose(first.choice, for: end, observed: first, offline: false)
  try await waitUntil { model.failed }
  let refreshed = try #require(model.selection(end))
  #expect(refreshed.otherEdit?.date != first.otherEdit?.date)
  #expect(refreshed.competing == first.competing)
  model.choose(refreshed.choice, for: end, observed: refreshed, offline: false)
  try await waitUntil { !model.waiting(end) }
  #expect(model.waiting(work))
  try await mac.synchronize(.inbox, profile: "default")
  #expect(try await mac.selection(.quietEnd, profile: "default").choice == .quietEnd(450))
  try await here.synchronize(.inbox, profile: "work")
  await model.load()
  #expect(!model.waiting(work))
}

@Test(.hangLimit) @MainActor func markReadRetriesLocallyAndFollowsTheProfile()
  async throws
{
  let sync = ScenarioPreferences.Sync()
  let phone = ScenarioPreferences(sync: sync)
  let account = MacInboxFixture.personal.scope.account
  let store = PreferenceStore(phone, account: account)
  let settings = MarkReadSettings(store)
  let primary = settings.row("default")
  let work = settings.row("work")
  await settings.refresh()
  #expect(primary.choice == .immediately && work.choice == .immediately)
  #expect(try phone.open(.reading, account: account.id).document == nil)

  phone.refuseSave = true
  work.choose(.manually)
  #expect(work.choice == .manually)
  try await waitUntil { work.failed }
  #expect(work.choice == .immediately && !work.waiting)
  phone.refuseSave = false
  phone.offline = true
  work.retry()
  try await waitUntil { work.waiting }
  #expect(!work.failed && work.choice == .manually)

  let reopened = PreferenceStore(phone, account: account)
  let restored = MarkReadSettings(reopened).row("work")
  await restored.load()
  #expect(restored.choice == .manually && restored.waiting)
  #expect(try await ReadOnOpen(reopened).choice("work") == .manually)
  #expect(try await ReadOnOpen(reopened).choice("default") == .immediately)
  phone.offline = false
  try await reopened.synchronize(.reading, profile: "work")
  await restored.load()
  #expect(!restored.waiting)
  let mac = PreferenceStore(ScenarioPreferences(sync: sync), account: account)
  try await mac.synchronize(.reading, profile: "work")
  #expect(try await ReadOnOpen(mac).choice("work") == .manually)
  #expect(try await ReadOnOpen(mac).choice("default") == .immediately)
}

@Test(.hangLimit) @MainActor func markReadKeepsAnEditDuringARefusedSave()
  async throws
{
  let phone = ScenarioPreferences()
  let store = PreferenceStore(phone, account: MacInboxFixture.personal.scope.account)
  let row = MarkReadSettings(store).row("work")
  await row.load()
  phone.beforeSave = {
    phone.beforeSave = nil
    row.choose(.afterTwoSeconds)
    throw SyncFailure.rejected
  }
  row.choose(.manually)
  try await waitUntil { try await ReadOnOpen(store).choice("work") == .afterTwoSeconds }
  try await waitUntil { !row.waiting }
  #expect(!row.failed && row.choice == .afterTwoSeconds)
}

@Test(.hangLimit) @MainActor func markReadOpeningWaitsForTheLastLocalEdit()
  async throws
{
  let phone = ScenarioPreferences()
  let settings = MarkReadSettings(
    PreferenceStore(phone, account: MacInboxFixture.personal.scope.account))
  let row = settings.row("work")
  await row.load()
  var held: CheckedContinuation<Void, Never>?
  phone.beforeSave = {
    phone.beforeSave = nil
    await withCheckedContinuation { held = $0 }
  }
  row.choose(.afterTwoSeconds)
  try await waitUntil { held != nil }
  row.choose(.manually)
  let opening = Task.immediate { try await settings.readOnOpen.choice("work") }
  held?.resume()
  #expect(try await opening.value == .manually)
}

@Test(.hangLimit) @MainActor func markReadLoadSurvivesClosingAnotherWindow()
  async throws
{
  let phone = ScenarioPreferences()
  let row = MarkReadSettings(
    PreferenceStore(phone, account: MacInboxFixture.personal.scope.account)
  ).row("work")
  var held = [CheckedContinuation<Void, Never>]()
  phone.beforeAcquire = { await withCheckedContinuation { held.append($0) } }
  let first = Task { await row.load() }
  try await waitUntil { held.count == 1 }
  let second = Task { await row.load() }
  try await waitUntil { held.count == 2 }
  second.cancel()
  for continuation in held { continuation.resume() }
  await first.value
  await second.value
  #expect(row.loaded && !row.unavailable)
}

@Test(.hangLimit) @MainActor func listLoadSurvivesClosingAnotherWindow()
  async throws
{
  let device = ScenarioPreferences()
  let settings = WritingSettings(
    sample: PreferenceStore(device, account: MacInboxFixture.personal.scope.account))
  var held = [CheckedContinuation<Void, Never>]()
  device.beforeAcquire = { await withCheckedContinuation { held.append($0) } }
  let inbox = Task { await settings.list("default").load() }
  try await waitUntil { held.count == 1 }
  let appearance = Task { await settings.list("default").load() }
  try await waitUntil { held.count == 2 }
  appearance.cancel()
  device.beforeAcquire = nil
  for continuation in held { continuation.resume() }
  await inbox.value
  await appearance.value
  let list = settings.list("default")
  #expect(list.choice != nil && !list.failed)
}

@Test(.hangLimit) @MainActor func markReadRefusalReconcilesAConcurrentRefresh()
  async throws
{
  let phone = ScenarioPreferences()
  let store = PreferenceStore(phone, account: MacInboxFixture.personal.scope.account)
  let row = MarkReadSettings(store).row("work")
  try await store.selection(.markRead, profile: "work", setting: .markRead(.afterTwoSeconds))
  await row.load()
  #expect(row.waiting)
  try await store.synchronize(.reading, profile: "work")
  phone.refuseSave = true
  row.choose(.manually)
  await row.load()
  try await waitUntil { row.failed && !row.waiting }
  #expect(row.choice == .afterTwoSeconds)
}

// A later edit can reach Private Sync first. Equal stamps use the greater JSON string.
@Test(arguments: [99.0, 100.0, 101.0]) @MainActor func markReadConvergesAcrossDevices(
  manualAt: Double
) async throws {
  let sync = ScenarioPreferences.Sync()
  let account = MacInboxFixture.personal.scope.account
  let phone = PreferenceStore(ScenarioPreferences(sync: sync), account: account, now: { manualAt })
  let mac = PreferenceStore(ScenarioPreferences(sync: sync), account: account, now: { 100 })
  try await phone.selection(.markRead, profile: "work", setting: .markRead(.manually))
  try await mac.selection(.markRead, profile: "work", setting: .markRead(.afterTwoSeconds))
  try await mac.synchronize(.reading, profile: "work")
  try await phone.synchronize(.reading, profile: "work")
  try await mac.synchronize(.reading, profile: "work")
  for store in [phone, mac] {
    let choice = try await store.selection(.markRead, profile: "work")
    #expect(choice.competing == nil && !choice.pending)
    #expect(choice.choice == .markRead(manualAt < 100 ? .afterTwoSeconds : .manually))
  }
}

@Test @MainActor func onlyProtectedDataDenialRequestsDeviceUnlock() {
  let locked = MobileSession(protectedDataAvailable: false) {
    Issue.record("A locked device must not read the installation")
    return .signedOut(nil)
  }
  #expect(locked == .locked)
  #expect(MobileSession(protectedDataAvailable: true) { nil } == .unavailable)
  for failure in [SessionFailure.unavailable, .locked] {
    #expect(MobileSession(protectedDataAvailable: true) { throw failure } == .unavailable)
  }
  #expect(
    MobileSession(protectedDataAvailable: true) { .signedOut(nil) } == .ready(.signedOut(nil)))
}

#if os(macOS)
  import AppKit

  @Test(.hangLimit) @MainActor func markReadMenuKeepsOneDetailWhenHighlightMoves()
    async throws
  {
    _ = NSApplication.shared
    let store = PreferenceStore(
      ScenarioPreferences(), account: MacInboxFixture.personal.scope.account)
    let row = MarkReadSettings(store).row("work")
    await row.load()
    let choices = MacMarkReadMenu.Choices(
      row: row, catalog: InterfaceCatalog(), detail: .systemBrown)
    let menu = choices.menu
    let titles = menu.items.map { $0.attributedTitle?.string }
    for item in menu.items { choices.menu(menu, willHighlight: item) }
    #expect(menu.items.map { $0.attributedTitle?.string } == titles)
    menu.performActionForItem(at: 1)
    try await waitUntil { try await ReadOnOpen(store).choice("work") == .afterTwoSeconds }
  }

  #if DEBUG
    @Test @MainActor func emptyPilotKeepsWorkDraftAndCheckpointOutOfPersonal() async throws {
      final class PilotVault: DraftFixture {
        var active = MacInboxFixture.allCases.map(\.scope)
        override func profile(_ connection: MailboxScope.Connection.ID) throws -> String {
          try MacPilotDrafts.profile(connection, in: MacInboxFixture.draftScopes(for: active))
        }
      }

      let vault = PilotVault()
      let work = MacInboxFixture.work
      let draft = Draft(connection: work.scope.connection.id, from: work.address, updatedAt: 1)
      let repository = DraftRepository(vault)
      _ = try await repository.create(draft, profile: "work")
      let editor = try await repository.open(id: draft.id, profile: "work")
      var edited = draft
      edited.subject = "Work in progress"
      try editor.edit(edited)
      try await editor.checkpoint()

      vault.active = [MacInboxFixture.personal.scope]
      let reopened = DraftRepository(vault)
      #expect(try await reopened.list(profile: "personal").isEmpty)
      #expect(try await reopened.recovered(profile: "personal").isEmpty)
      #expect(try await reopened.list(profile: "work").first?.draft == draft)
      #expect(try await reopened.recovered(profile: "work") == [edited])
      let restored = try await reopened.open(id: draft.id, profile: "work", restoring: true)
      #expect(restored.value == edited)
    }
  #endif

  @Test @MainActor func windowPlacesKeepRollbackRowsAndBoundHistory() throws {
    var revision = 1
    var document =
      #"{"places":[{"window":"earlier","place":{"profile":"work","view":{"mailbox":"work","folder":"Sent"}}}]}"#
    let places = MacWindowPlaces(
      open: { (revision, document) },
      commit: { updated, expected in
        #expect(expected == revision)
        document = updated
        revision += 1
      })
    let original = try #require(try places.place(token: "earlier"))
    let inbox = Data(#"{"profile":"home","view":{},"selected":{"mailbox":"a","id":"123"}}"#.utf8)
    for id in 1...31 { try places.savePlace(inbox, token: String(id)) }
    try places.savePlace(inbox, token: "1")
    #expect(revision == 32)
    let preserved = try #require(try places.place(token: "earlier"))
    #expect(
      try JSONDecoder().decode(MacPlace.self, from: original)
        == JSONDecoder().decode(MacPlace.self, from: preserved))
    try places.savePlace(inbox, token: "32")
    #expect(try places.place(token: "earlier") == nil)
    #expect(try places.place(token: "1") != nil)
    #expect(try places.place(token: "32") != nil)
  }

  @Test @MainActor func macProfileEditsRunInTurnAndExplainRefusals() async throws {
    let catalog = InterfaceCatalog(
      directory: URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL,
      preferred: { ["en"] })
    final class Saved {
      var list: [ProfileDetails] = [
        ("default", "", nil, nil, false, nil), ("work", "Work", nil, "laptop", false, nil),
      ]
      var refused = false
      var settled = Set<String>()
      var profiles: MacProfiles?
    }
    let saved = Saved()
    let accounts: [MacProfiles.Account] = [
      .init(
        mailbox: .init(id: "work", consent: .microsoft, access: .authorizationRequired),
        address: "mara@example.com", profile: "work", provider: "mailProviders.microsoft-graph"),
      .init(
        mailbox: .init(id: "gmail", consent: .gmail, access: .verified),
        address: "mara@example.org", profile: "default", provider: "mailProviders.gmail"),
      .init(
        mailbox: .init(id: "icloud", consent: nil, access: .verified),
        address: "mara@icloud.com", profile: "default", provider: "imap.providers.icloud"),
      .init(
        mailbox: .init(id: "quarantined", consent: .gmail, access: .verified),
        address: "mara@example.net", profile: nil, provider: "mailProviders.gmail"),
    ]
    let profiles = MacProfiles(saved.list, accounts: accounts, catalog: catalog) {
      original, edited, settling in
      await Task.yield()
      if saved.refused { throw SyncFailure.changed }
      if let original {
        let index = try #require(saved.list.firstIndex { $0.id == original.id })
        // The vault refuses an edit that starts from a stale record.
        guard saved.list[index] == original else { throw SyncFailure.changed }
        saved.settled = settling
        saved.list[index] = edited
      } else {
        saved.list.append(("family", edited.name, nil, nil, false, nil))
      }
      saved.profiles?.update(saved.list, accounts: accounts)
    }
    saved.profiles = profiles

    #expect(profiles.name("default") == "Primary Profile")
    #expect(!profiles.canEdit("default") && profiles.canEdit("work"))
    let gmail = catalog.text("mailProviders.gmail")
    let imap = catalog.text("imap.providers.icloud")
    let microsoft = catalog.text("mailProviders.microsoft-graph")
    #expect(profiles.connections("default") == "\(gmail), \(imap)")
    #expect(profiles.detail("default", unread: 12) == "\(gmail) · \(imap) · 12 unread")
    #expect(profiles.detail("default", unread: 0) == "\(gmail) · \(imap)")
    #expect(profiles.detail("work", unread: 3) == "Needs sign-in · \(microsoft) · 3 unread")

    // Settings lists them in the Profiles' order, also one without a worker. A quarantined one can
    // still be removed there, though no Profile shows it.
    #expect(profiles.mailboxes.map(\.id) == ["gmail", "icloud", "work", "quarantined"])
    #expect(profiles.detail(profiles.mailboxes[3]) == gmail)
    #expect(profiles.detail(profiles.mailboxes[1]) == "\(imap) · Primary Profile")
    #expect(profiles.detail(profiles.mailboxes[2]) == "\(microsoft) · Work · Needs sign-in")
    // The running mailbox can learn of a refusal after its access was saved.
    profiles.access = { $0.id == "icloud" ? .authorizationRequired : $0.access }
    #expect(profiles.detail(profiles.mailboxes[1]) == "\(imap) · Primary Profile · Needs sign-in")
    profiles.access = \.access

    // Both edits start before either is saved. The second keeps what the first changed.
    async let renamed: Void = profiles.rename("work", from: "Work", to: "Office")
    async let restyled: Void = profiles.restyle("work", color: "blue", icon: "firstLetter")
    _ = try await (renamed, restyled)
    let work = try #require(profiles["work"])
    #expect(work.name == "Office" && work.color == "blue" && work.icon == nil)
    #expect(!profiles.saving)

    try await profiles.create(name: "Family")
    #expect(profiles.list.map(\.id) == ["default", "work", "family"])
    #expect(profiles.connections("family") == "No mailboxes")

    saved.refused = true
    await #expect(throws: SyncFailure.changed) {
      try await profiles.rename("work", from: "Office", to: "Team")
    }
    #expect(profiles.name("work") == "Office" && !profiles.saving)
    #expect(
      profiles.refusal(.rename, SyncFailure.changed)
        == ("Rename Profile", catalog.text("profiles.changed")))
    #expect(
      profiles.refusal(.new, SyncFailure.rejected)
        == ("New Profile", catalog.text("profiles.newFailed")))
    // A refused edit does not block the next one.
    saved.refused = false
    // A name typed over one that has since changed elsewhere never replaces it.
    await #expect(throws: SyncFailure.changed) {
      try await profiles.rename("work", from: "Work", to: "Wor")
    }
    try await profiles.rename("work", from: "Office", to: "Team")
    #expect(profiles.name("work") == "Team")

    // Only an edit of the contested field reports the conflict.
    let index = try #require(saved.list.firstIndex { $0.id == "work" })
    saved.list[index].competing = ["name": "Studio"]
    profiles.update(saved.list, accounts: accounts)
    try await profiles.restyle("work", color: "pink")
    #expect(saved.settled == ["color"])
    await #expect(throws: SyncFailure.changed) {
      try await profiles.rename("work", from: "Team", to: "Atelier")
    }
    // Confirming the shown name settles the name alone. Without a conflict it saves nothing.
    #expect(saved.settled == ["name"])
    saved.list[index].competing = ["color": ""]
    profiles.update(saved.list, accounts: accounts)
    saved.settled = []
    try await profiles.rename("work", from: "Atelier", to: "Atelier")
    #expect(saved.settled.isEmpty)
    // A name field that repeats its finished rename is not a conflict.
    try await profiles.rename("work", from: "Team", to: "Atelier")
    #expect(saved.settled.isEmpty)
    #expect(
      profiles.refusal(.new, SyncFailure.upgradeRequired)
        == (catalog.text("profiles.upgradeTitle"), catalog.text("profiles.upgradeMessage")))
  }

  @Test @MainActor func shippedCatalogAndRegionalFallback() throws {
    let source = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization").standardizedFileURL
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let fixture = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: fixture)
    }
    let shipped = source.appending(path: "catalogs.bundle")
    let english = InterfaceCatalog(directory: shipped, defaults: defaults, preferred: { ["fr-CA"] })
    #expect(english.language == "en")
    #expect(
      english.text("search.subtitleRegular", count: 0, values: ["scope": "A"]) == "No results · A")
    #expect(
      english.text("inbox.row", values: ["sender": "{{subject}}", "subject": "Hello"])
        == "{{subject}}. Hello")
    #expect(english.text("message.count", count: 1) == "1 Message")
    var message = InboxMessage(
      id: "1", thread: "1", sender: "Ann", address: "ann@example.org", subject: "Hello",
      preview: "", receivedAt: Date.now.ISO8601Format(), labels: [], recipients: nil,
      attachment: nil, list: nil)
    let row = english.rowLabel(message)
    #expect(row == "Ann, Hello")
    #expect(english.rowLabel(row, adding: "Saved") == row + ", Saved")
    message.unread = true
    #expect(english.rowLabel(message) == "Unread, Ann, Hello")
    #expect(message.day(english) == "Today")
    #expect(InboxConnection(readOnlyInboxes: []).name(english) == "All Inboxes")
    // The override also fixes the number format, which otherwise follows the host's region.
    english.override = "en"
    #expect(english.text("inbox.unread", count: 1234) == "1,234 unread")
    english.override = nil
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
    for name in ["languages", "de", "en"] {
      let parent = name == "en" ? shipped : source.appending(path: "src/testing")
      try FileManager.default.copyItem(
        at: parent.appending(path: name + ".json"),
        to: fixture.appending(path: name + ".json"))
    }
    let german = InterfaceCatalog(directory: fixture, defaults: defaults, preferred: { ["de-AT"] })
    #expect(german.text("inbox.updatedMinutes", count: 1) == "Vor 1 Minute aktualisiert")
    #expect(german.text("inbox.updatedMinutes", count: 2) == "Vor 2 Minuten aktualisiert")
    #expect(german.text("gmailSync.limited", count: 12, ordinal: true).contains("12th"))
    #expect(german.text("gmailSync.limited", count: 22, ordinal: true).contains("22nd"))
    #expect(german.text("missing") == "missing")
    german.override = "en"
    let reopened = InterfaceCatalog(directory: fixture, defaults: defaults, preferred: { ["de"] })
    #expect(reopened.text("inbox.title") == "Inbox")
    reopened.override = nil
    #expect(german.text("inbox.title") == "Posteingang")
  }
#endif

@MainActor private final class Collector: ReportingCollector {
  var active = false
  var broken = false
  var deliver: (() -> Void)?
  func start(
    generation: Int, receive: @escaping @MainActor @Sendable (Int, ReportingReport) -> Void
  ) throws {
    if broken { throw SessionFailure.unavailable }
    active = true
    deliver = {
      receive(
        generation,
        ReportingReport(
          id: UUID().uuidString,
          createdAt: (Date().timeIntervalSince1970 * 1000).rounded(.down), code: "native-crash",
          name: "NativeCrash", frames: [], causes: [], breadcrumbs: []))
    }
  }
  func stop() { active = false }
}

private final class Receiver: URLProtocol, @unchecked Sendable {
  static let captured = AsyncStream<Void>.makeStream()
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url else { return }
    if url.host()?.hasPrefix("offline") == true {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    if url.lastPathComponent == "capture" {
      Self.captured.continuation.yield()
      return  // Hold until the consent change cancels this request.
    }
    let status = url.lastPathComponent == "enable" ? "enabled" : "complete"
    let failing = url.host()?.hasPrefix("failing") == true
    let response = HTTPURLResponse(
      url: url, statusCode: failing ? 500 : 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{\"status\":\"\(status)\"}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

/// One device's saved reporting state. Each `open` is a launch, and the service's host names how
/// the service answers.
@MainActor private final class ReportingDevice {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let collector = Collector()
  var data: Data?
  /// How many of the next saves the device refuses.
  var refusals = 0
  /// Whether the device refuses to read the saved state.
  var locked = false

  func open(_ service: String = "synthetic") -> ReportingPolicy {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Receiver.self]
    let store = ErrorReportingStore(
      persistence: ReportingPersistence(
        read: {
          if self.locked { throw SessionFailure.unavailable }
          return self.data
        },
        write: {
          if self.refusals > 0 {
            self.refusals -= 1
            throw SessionFailure.unavailable
          }
          self.data = $0
        }),
      directory: directory, base: URL(string: "https://\(service).convex.cloud"),
      available: true, nativeQualified: true,
      metadata: ReportingMetadata(
        appNamespace: "dev.unwired.mail", platform: "macos",
        appVersion: "1", build: "1", osVersion: "27", channel: "qualification"),
      collector: collector, session: URLSession(configuration: config))
    return ReportingPolicy(AppleReporting(ReportingVault(store)))
  }

  /// What the legacy app leaves for the update.
  func saveLegacy(enabled: Bool, deletion: String, reports: [[String: Any]] = []) throws {
    let document = try JSONSerialization.data(withJSONObject: [
      "version": 1, "queue": reports, "deletion": deletion,
    ])
    data = try JSONSerialization.data(withJSONObject: [
      "installationId": "6f1c1f0e-6f0f-4a57-9a53-0d6c3f3f9b11",
      "credential": String(repeating: "a1", count: 32), "generation": 3, "enabled": enabled,
      "everEnabled": true, "revocationPending": false,
      "document": String(decoding: document, as: UTF8.self), "native": [],
    ])
  }

  isolated deinit { try? FileManager.default.removeItem(at: directory) }
}

@Test(.hangLimit) @MainActor func anUpdatedDeviceTurnsLegacyReportingOffAndRetriesItsDeletion()
  async throws
{
  let device = ReportingDevice()
  var waiting: Bool { device.data?.contains(Data("unhandled-js".utf8)) == true }
  try device.saveLegacy(
    enabled: true, deletion: "idle",
    reports: [
      [
        "id": "0b8f5a52-3f0e-4c0b-8d55-3a8a3f6b1c22",
        "createdAt": (Date().timeIntervalSince1970 * 1000).rounded(.down),
        "code": "unhandled-js", "name": "Error", "frames": [], "causes": [], "breadcrumbs": [],
      ]
    ])
  let updated = ReportingSettings(device.open())
  updated.refresh()
  #expect(updated.state?.enabled == true && device.collector.active && waiting)
  updated.setEnabled(false)
  #expect(updated.state?.enabled == false && !device.collector.active && !waiting)
  let restarted = ReportingSettings(device.open())
  restarted.refresh()
  #expect(restarted.state?.enabled == false && !device.collector.active)

  // The legacy app's request continues. Neither an offline nor a refused try completes it.
  let deleting = ReportingDevice()
  try deleting.saveLegacy(enabled: false, deletion: "pending")
  let offline = ReportingSettings(deleting.open("offline"))
  offline.refresh()
  #expect(offline.state?.deletion == .pending)
  await offline.flush()
  #expect(offline.state?.deletion == .offline)
  offline.setEnabled(true)
  #expect(offline.state?.enabled == false)
  let failing = ReportingSettings(deleting.open("failing"))
  await failing.flush()
  #expect(failing.state?.deletion == .failed && !failing.checking)
  let retried = ReportingSettings(deleting.open())
  await retried.flush()
  #expect(retried.state?.deletion == .complete && retried.state?.enabled == false)

  retried.setEnabled(true)
  #expect(retried.state?.enabled == true && retried.state?.deletion == .idle)
  let requesting = ReportingSettings(deleting.open("offline"))
  requesting.refresh()
  #expect(requesting.state?.enabled == true)
  await requesting.deleteReports(observed: try #require(requesting.state))
  #expect(requesting.state?.enabled == false && requesting.state?.deletion == .offline)
}

@Test(.hangLimit) @MainActor func aDeletionTheDeviceCannotSaveStaysFailedUntilARetry() async throws
{
  let device = ReportingDevice()
  let policy = device.open()
  let reporting = ReportingSettings(policy)
  reporting.refresh()
  reporting.setEnabled(true)
  policy.record(SessionFailure.unavailable)
  let enabled = device.data
  device.refusals = .max
  // Neither the Keychain nor the request file can be written at first.
  try Data().write(to: device.directory)
  await reporting.deleteReports(observed: try #require(reporting.state))
  #expect(reporting.state?.enabled == false && reporting.state?.deletion == .failed)
  try FileManager.default.removeItem(at: device.directory)
  await reporting.flush()
  #expect(reporting.state?.deletion == .failed)
  #expect(!device.collector.active)
  reporting.setEnabled(true)
  #expect(reporting.state?.enabled == false)
  // The saved choice is still on, so only the request file keeps the restarted app from collecting.
  #expect(device.data == enabled)
  let cache = device.directory.appending(path: "collector")
  try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
  let reopened = device.open()
  let restarted = ReportingSettings(reopened)
  restarted.refresh()
  #expect(restarted.state?.enabled == false && restarted.state?.deletion == .failed)
  #expect(!device.collector.active && !FileManager.default.fileExists(atPath: cache.path))
  await restarted.flush()
  #expect(restarted.state?.deletion == .failed)
  device.refusals = 0
  reopened.record(SessionFailure.unavailable)
  restarted.refresh()
  #expect(restarted.state?.enabled == false && restarted.state?.deletion == .pending)
  let saved = String(decoding: try #require(device.data), as: UTF8.self)
  #expect(!saved.contains("operation-failed"))
  await restarted.flush()
  #expect(restarted.state?.deletion == .complete)
  let finished = ReportingSettings(device.open())
  finished.refresh()
  #expect(finished.state?.deletion == .complete)
}

@Test(.hangLimit) @MainActor func aRestoredDeletionRequestWithoutItsCredentialNeverCompletes()
  async throws
{
  let device = ReportingDevice()
  let reporting = ReportingSettings(device.open())
  reporting.refresh()
  reporting.setEnabled(true)
  device.refusals = .max
  await reporting.deleteReports(observed: try #require(reporting.state))
  #expect(reporting.state?.deletion == .failed)
  // A restore brings the request file back, but not the device-only Keychain item.
  device.data = nil
  device.refusals = 0
  let restored = ReportingSettings(device.open())
  await restored.flush()
  #expect(restored.state?.enabled == false && restored.state?.deletion == .missing)
  let restarted = ReportingSettings(device.open())
  await restarted.flush()
  #expect(restarted.state?.deletion == .missing)
  // The new installation can report and delete for itself.
  restarted.setEnabled(true)
  #expect(restarted.state?.enabled == true && restarted.state?.deletion == .idle)
  // A request that cannot be read stops collection, but never deletes for this installation.
  let request = device.directory.appending(path: "deletion-requested")
  let policy = device.open()
  _ = try policy.state()
  policy.record(SessionFailure.unavailable)
  let saved = device.data
  func expectClosed() async {
    let unreadable = ReportingSettings(device.open())
    await unreadable.flush()
    #expect(unreadable.state == nil && !device.collector.active && device.data == saved)
  }
  // The last is another installation's valid identifier.
  for damaged in [
    Data(), Data([0xFF]), Data("6f1c1f0e-6f0f".utf8),
    Data("6f1c1f0e-6f0f-4a57-9a53-0d6c3f3f9b11".utf8),
  ] {
    try damaged.write(to: request)
    await expectClosed()
  }
  try FileManager.default.removeItem(at: request)
  // A folder that cannot be searched hides whether a request exists.
  let folder = device.directory.path
  try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
  await expectClosed()
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  await restarted.deleteReports(observed: try #require(restarted.state))
  #expect(restarted.state?.deletion == .complete)
  // This installation's finished deletion does not answer another installation's request.
  try Data("6f1c1f0e-6f0f-4a57-9a53-0d6c3f3f9b11".utf8).write(to: request)
  let foreign = ReportingSettings(device.open())
  await foreign.flush()
  #expect(foreign.state == nil && FileManager.default.fileExists(atPath: request.path))
}

@Test(.hangLimit) @MainActor func aDeletionOfAnUnreadableInstallationOnlyTurnsReportingOff()
  async throws
{
  let device = ReportingDevice()
  let reporting = ReportingSettings(device.open())
  reporting.refresh()
  reporting.setEnabled(true)
  device.locked = true
  await reporting.deleteReports(observed: try #require(reporting.state))
  #expect(reporting.state == nil && !device.collector.active)
  // A request without an installation could delete another one's reports, so none waits.
  device.locked = false
  let restarted = ReportingSettings(device.open())
  await restarted.flush()
  #expect(restarted.state?.enabled == false && restarted.state?.deletion == .idle)
  await restarted.deleteReports(observed: try #require(restarted.state))
  #expect(restarted.state?.deletion == .complete)
}

@Test(.hangLimit, arguments: [DeletionPhase.complete, .missing])
@MainActor func aRequestThatCannotBeRemovedKeepsReportingOff(finished: DeletionPhase) async throws {
  let device = ReportingDevice()
  let request = device.directory.appending(path: "deletion-requested")
  try FileManager.default.createDirectory(at: device.directory, withIntermediateDirectories: true)
  var named = UUID().uuidString.lowercased()
  if finished == .complete {
    try device.saveLegacy(enabled: false, deletion: "complete")
    named = "6f1c1f0e-6f0f-4a57-9a53-0d6c3f3f9b11"
  }
  try Data(named.utf8).write(to: request)
  try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: request.path)
  let reporting = ReportingSettings(device.open())
  reporting.refresh()
  #expect(reporting.state?.deletion == finished)
  reporting.setEnabled(true)
  #expect(reporting.state?.enabled == false && reporting.state?.deletion == finished)
  #expect(reporting.refused)
  try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: request.path)
  reporting.setEnabled(true)
  #expect(!reporting.refused)
  let restarted = ReportingSettings(device.open())
  restarted.refresh()
  #expect(restarted.state?.enabled == true && restarted.state?.deletion == .idle)
}

@Test(.hangLimit) @MainActor func aRestoredRequestStaysUntilItsStateIsSaved() async throws {
  let device = ReportingDevice()
  let reporting = ReportingSettings(device.open())
  reporting.refresh()
  await reporting.deleteReports(observed: try #require(reporting.state))
  let finished = try #require(reporting.state)
  #expect(finished.deletion == .complete)
  let request = device.directory.appending(path: "deletion-requested")
  try Data("6f1c1f0e-6f0f-4a57-9a53-0d6c3f3f9b11".utf8).write(to: request)
  device.refusals = .max
  let refused = device.open()
  #expect(throws: (any Error).self) { try refused.state() }
  #expect(throws: (any Error).self) { try refused.setEnabled(true, observed: finished) }
  #expect(FileManager.default.fileExists(atPath: request.path))
  device.refusals = 0
  let restarted = ReportingSettings(device.open())
  restarted.refresh()
  #expect(restarted.state?.deletion == .missing)
}

@Test(.hangLimit) @MainActor func aLateConfirmationSparesTheNextInstallationsReports()
  async throws
{
  let device = ReportingDevice()
  let reporting = ReportingSettings(device.open())
  reporting.refresh()
  reporting.setEnabled(true)
  let asked = try #require(reporting.state)
  // Another window deletes and turns reporting on again while this one still asks.
  await reporting.deleteReports(observed: asked)
  #expect(reporting.state?.deletion == .complete)
  reporting.setEnabled(true)
  let saved = device.data
  await reporting.deleteReports(observed: asked)
  #expect(reporting.state?.enabled == true && reporting.state?.deletion == .idle)
  #expect(device.collector.active && device.data == saved)
  // The state cannot be read when the collector fails, but the installation still can.
  device.collector.broken = true
  let restarted = ReportingSettings(device.open())
  await restarted.deleteReports(observed: asked)
  #expect(restarted.state == nil && device.data == saved)
  device.collector.broken = false
  await restarted.flush()
  #expect(restarted.state?.enabled == true && restarted.state?.deletion == .idle)
}

@Test(.hangLimit) @MainActor func withdrawalCancelsAndPurgesBeforeReopening()
  async throws
{
  let device = ReportingDevice()
  let collector = device.collector
  let policy = device.open()
  let initial = try policy.state()
  #expect(!initial.enabled && !collector.active)
  try policy.setEnabled(true, observed: initial)
  let enabled = try policy.state()
  #expect(collector.active)
  collector.deliver?()
  // Only these two are failures of this installation.
  for error in [
    SessionFailure.unavailable, SyncFailure.rejected, SessionFailure.offline, SessionFailure.locked,
    MailboxFailure.cancelled, DraftFailure.stale, SyncFailure.changed,
  ] as [any Error] { policy.record(error) }
  let recorded = String(decoding: try #require(device.data), as: UTF8.self)
  #expect(recorded.components(separatedBy: "operation-failed").count == 2)
  #expect(recorded.components(separatedBy: "sync-failed").count == 2)
  let sending = Task { try await policy.flush() }
  var events = Receiver.captured.stream.makeAsyncIterator()
  _ = await events.next()
  let cache = device.directory.appending(path: "collector")
  try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
  try Data("raw".utf8).write(to: cache.appending(path: "event"))
  try policy.setEnabled(false, observed: enabled)
  #expect(!collector.active && !FileManager.default.fileExists(atPath: cache.path))
  collector.deliver?()
  await #expect(throws: (any Error).self) { try await sending.value }
  #expect(throws: (any Error).self) { try policy.setEnabled(true, observed: initial) }
  let restarted = device.open()
  #expect(try !restarted.state().enabled)
  restarted.record(SessionFailure.unavailable)
  let withdrawn = String(decoding: try #require(device.data), as: UTF8.self)
  #expect(!withdrawn.contains("NativeCrash") && !withdrawn.contains("-failed"))
  try restarted.requestDeletion(observed: restarted.state())
  try await restarted.flush()
  let deleted = try restarted.state()
  #expect(deleted.deletion == .complete && !deleted.enabled)
  try restarted.setEnabled(true, observed: deleted)
  #expect(try restarted.state().deletion == .idle)
}

@Test @MainActor func reopeningRetriesOnlyAnUnansweredSignatureLookup() async throws {
  let profile = "personal"
  let vault = DeliveryFixture()
  let worker = MailboxWorker(mailbox: vault.server, profile: profile)
  let scope = vault.server.scope
  let sender = Draft.Sender(connection: scope.connection.id, address: "from@example.org")
  let connections = [InboxConnection(address: sender.address, worker: worker) {}]
  let signature = Draft.paragraphs("Thanks")
  let encoded = String(decoding: try JSONEncoder().encode(signature), as: UTF8.self)
  var readable = false
  let settings = WritingSettings(
    preferences: PreferenceStore(ScenarioPreferences(), account: scope.account),
    templates: TemplateFixture().store
  ) { _, _ in
    guard readable else { throw SyncFailure.changed }
    return (encoded, 1)
  }
  func open(_ draft: Draft) async throws -> ComposerModel {
    let drafts = DraftRepository(vault)
    _ = try await drafts.create(draft, profile: profile)
    let session = try await drafts.open(id: draft.id, profile: profile)
    let model = ComposerModel(session: session, senders: [sender]) { _ in
      Issue.record("Unexpected Send")
    }
    model.use(settings, profile: profile, connections: connections)
    return model
  }
  let missing = try await open(settings.signing(sender.message(), in: connections))
  #expect(missing.signatureUnavailable && missing.draft.signature == nil)
  let pending = settings.signing(sender.message(), in: connections)
  readable = true
  let restored = try await open(pending)
  #expect(!restored.signatureUnavailable && restored.draft.signature == signature)
  #expect(restored.draft.signaturePending == nil && restored.draft.signatureEdit == .unedited)
  #expect(try await restored.session.save().draft.signature == signature)
  missing.use(settings, profile: profile, connections: [])
  #expect(missing.signatureUnavailable && missing.draft.signaturePending == true)
  missing.retrySignature()
  #expect(missing.signatureUnavailable)
  missing.use(settings, profile: profile, connections: connections)
  #expect(!missing.signatureUnavailable && missing.draft.signature == signature)
  // The From choices can refresh before the composer's mailbox scopes.
  let late = try await open(sender.message())
  let other = Draft.Sender(connection: "other", address: "other@example.org")
  late.senders.append(other)
  late.choose(other)
  #expect(late.signatureUnavailable && late.draft.signaturePending == true)
  let added = IMAPFixture(account: "account", connection: "other")
  let mailbox = InboxConnection(
    address: other.address, worker: MailboxWorker(mailbox: added, profile: profile)
  ) {}
  late.use(settings, profile: profile, connections: connections + [mailbox])
  #expect(!late.signatureUnavailable && late.draft.signature == signature)
  #expect(late.draft.signaturePending == nil)
  for state: Draft.SignatureEdit? in [.unedited, .edited, .kept, nil] {
    var unsigned = sender.message()
    unsigned.signatureEdit = state
    let model = try await open(unsigned)
    #expect(model.draft == unsigned)
  }
}

@Test @MainActor func settingsDocumentUsesTheCaretBetweenIdenticalCharacters() {
  var body = Draft.paragraphs("a")
  body[0].spans?[0].marks = [.bold]
  body[0].spans?.append(Draft.Span("a"))
  let editor = SettingsDocument(body)
  editor.selection = .init(
    insertionPoint: editor.text.characters.index(after: editor.text.startIndex))
  editor.text = AttributedString("aaa")
  #expect(editor.blocks.first?.spans?.map(\.text) == ["aa", "a"])
  #expect(editor.blocks.first?.spans?.first?.marks == [.bold])
  #expect(editor.blocks.first?.spans?.last?.marks == nil)
}

@Test @MainActor func settingsTypingStyleFollowsTypingButNotACaretMove() {
  var body = Draft.paragraphs("ab\nplain")
  body[0].spans?[0].link = "https://example.test/"
  let editor = SettingsDocument(body)
  editor.selection = .init(
    insertionPoint: editor.text.characters.index(after: editor.text.startIndex))
  editor.toggle(.bold)
  editor.text = AttributedString("axb\nplain")
  editor.selection = .init(
    insertionPoint: editor.text.characters.index(editor.text.startIndex, offsetBy: 2))
  editor.text = AttributedString("axyb\nplain")
  #expect(editor.blocks[0].spans?[1].marks == [.bold])
  #expect(editor.blocks[0].spans?[1].text == "xy")
  #expect(editor.blocks[0].spans?[1].link == "https://example.test/")
  editor.selection = .init(insertionPoint: editor.text.endIndex)
  editor.text = AttributedString("axyb\nplain!")
  #expect(editor.blocks[1] == Draft.paragraphs("plain!")[0])
}

@Test @MainActor func settingsDocumentKeepsFormattingWhenInsertingAndReopening() throws {
  let editor = SettingsDocument(Draft.paragraphs("Hello"))
  editor.selection = .init(range: editor.text.startIndex..<editor.text.endIndex)
  editor.toggle(.bold)
  #expect(editor.blocks.first?.spans?.first?.marks == [.bold])
  editor.selection = .init(insertionPoint: editor.text.endIndex)
  editor.insert("First Name")
  #expect(editor.blocks.text == "Hello{First Name}")
  editor.selection = .init(range: editor.text.startIndex..<editor.text.endIndex)
  editor.beginLink()
  editor.destination = "https://example.test/"
  editor.applyLink()
  let text = String(decoding: try JSONEncoder().encode(editor.blocks), as: UTF8.self)
  let restored = try Draft.signature(from: text)
  #expect(restored.first?.spans?.first?.link == "https://example.test/")
  #expect(restored.first?.spans?.first?.marks == [.bold])
  #expect(throws: DraftFailure.invalid) {
    try Draft.signature(from: #"[{"kind":"paragraph","spans":[],"extra":1}]"#)
  }
}

@Test @MainActor func retryShowsANewerSignatureBeforeAnEditReplacesIt() async throws {
  let server = DeliveryFixture().server
  var stored: (body: [Draft.Block], revision: Double) = (Draft.paragraphs("First"), 1)
  let settings = WritingSettings(
    preferences: PreferenceStore(ScenarioPreferences(), account: server.scope.account),
    templates: TemplateFixture().store
  ) { _, _ in
    (String(decoding: try JSONEncoder().encode(stored.body), as: UTF8.self), stored.revision)
  }
  var offline = true
  // As in the vault, a save replaces only the revision that it names.
  let perform: SignatureEditor.Perform = { command in
    guard case .signature(_, _, let body?, let revision) = command, !offline else {
      throw SessionFailure.offline
    }
    guard revision == stored.revision else { throw SyncFailure.changed }
    stored = (body, stored.revision + 1)
  }
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  let editor = SignatureEditor(settings)
  editor.select(WritingSettings.Identity(InboxConnection(address: "a@b.c", worker: worker) {}))
  editor.document.text = AttributedString("Mine")
  await editor.save(perform: perform, exited: { false })?.value
  #expect(editor.failed && editor.document.blocks.text == "First")

  // Choosing the row that is already open keeps the edit for Retry.
  editor.save(selecting: editor.selected, perform: perform, exited: { false })
  #expect(editor.failed)

  offline = false
  stored = (Draft.paragraphs("Second device"), 2)
  editor.refresh()
  await editor.retry(perform: perform, exited: { false })?.value
  #expect(stored.body.text == "Second device")
  #expect(editor.failed && editor.document.blocks.text == "Second device")

  await editor.retry(perform: perform, exited: { false })?.value
  #expect(stored.body.text == "Mine" && stored.revision == 3)
  #expect(!editor.failed && editor.document.blocks.text == "Mine")
}

@Test(arguments: [false, true]) @MainActor func signatureRetryReportsAFailureAfterItsPageIsLeft(
  _ leaveDuringRetry: Bool
) async throws {
  let server = DeliveryFixture().server
  let settings = WritingSettings(
    preferences: PreferenceStore(ScenarioPreferences(), account: server.scope.account),
    templates: TemplateFixture().store
  ) { _, _ in (nil, 1) }
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  let editor = SignatureEditor(settings)
  editor.select(WritingSettings.Identity(InboxConnection(address: "a@b.c", worker: worker) {}))
  editor.document.text = AttributedString("Mine")
  var visible = true
  await editor.save(perform: { _ in throw SyncFailure.rejected }, exited: { !visible })?.value
  #expect(editor.failed && settings.exitFailure == nil)
  let retry = editor.retry(
    perform: { _ in
      visible = !leaveDuringRetry
      throw SyncFailure.rejected
    }, exited: { !visible })
  await retry?.value
  #expect(settings.exitFailure == (leaveDuringRetry ? "signatures.changeFailed" : nil))
}

@Test @MainActor func deleteForgetsASignatureThatDidNotSave() async throws {
  let server = DeliveryFixture().server
  var stored: (body: [Draft.Block]?, revision: Double?) = (nil, nil)
  let settings = WritingSettings(
    preferences: PreferenceStore(ScenarioPreferences(), account: server.scope.account),
    templates: TemplateFixture().store
  ) { _, _ in
    let text = try stored.body.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
    return (text, stored.revision)
  }
  var offline = true
  var saves = 0
  let perform: SignatureEditor.Perform = { command in
    guard case .signature(_, _, let body, _) = command, !offline else {
      throw SessionFailure.offline
    }
    saves += 1
    stored = (body, (stored.revision ?? 0) + 1)
  }
  let worker = MailboxWorker(mailbox: server, profile: "personal")
  let editor = SignatureEditor(settings)
  editor.select(WritingSettings.Identity(InboxConnection(address: "a@b.c", worker: worker) {}))
  editor.document.text = AttributedString("Mine")
  await editor.save(perform: perform, exited: { false })?.value
  #expect(editor.failed)

  // Nothing is stored, so Delete has nothing to save and Retry nothing to bring back.
  offline = false
  editor.clear()
  await editor.save(perform: perform, exited: { false })?.value
  #expect(!editor.failed)
  await editor.retry(perform: perform, exited: { false })?.value
  #expect(saves == 0 && stored.body == nil && !editor.failed)

  // A Delete that does not save still fails, and Retry deletes the stored signature.
  stored = (Draft.paragraphs("Stored"), 1)
  editor.refresh()
  offline = true
  editor.clear()
  await editor.save(perform: perform, exited: { false })?.value
  #expect(editor.failed && editor.document.blocks.text == "Stored")
  offline = false
  await editor.retry(perform: perform, exited: { false })?.value
  #expect(saves == 1 && stored.body == nil && !editor.failed)
}

#if os(macOS)
  @Test(.hangLimit) @MainActor func previewLengthRetriesWithoutChangingReading()
    async throws
  {
    let device = ScenarioPreferences()
    let store = PreferenceStore(device, account: MacInboxFixture.personal.scope.account)
    let list = WritingSettings(sample: store).list("default")
    await list.load()
    #expect(list.previewLines == 1)
    device.refuseSave = true
    list.choose(.previewLines(3))
    #expect(list.previewLines == 3)
    try await waitUntil { list.failed }
    #expect(list.previewLines == 1)
    device.refuseSave = false
    list.retry()
    try await waitUntil {
      try await store.selection(.previewLines, profile: "default").choice == .previewLines(3)
    }
    #expect(try device.open(.reading, account: "account").document == nil)
  }

  @Test(.hangLimit) @MainActor func previewLengthWaitsForTheSessionGate() async throws {
    let device = ScenarioPreferences()
    let store = PreferenceStore(device, account: MacInboxFixture.personal.scope.account)
    let list = WritingSettings(sample: store).list("default")
    await list.load()
    device.busy = true
    var held: CheckedContinuation<Void, Never>?
    device.beforeAcquire = { await withCheckedContinuation { held = $0 } }
    list.choose(.previewLines(3))
    try await waitUntil { list.failed || held != nil }
    #expect(!list.failed)
    #expect(try device.open(.inbox, account: "account").document == nil)
    device.busy = false
    device.beforeAcquire = nil
    held?.resume()
    try await waitUntil {
      try await store.selection(.previewLines, profile: "default").choice == .previewLines(3)
    }
  }
#endif

#if os(macOS)
  @Test @MainActor func previewLengthRequiresTheObservedWorkProfileConflict() async throws {
    let device = ScenarioPreferences()
    device.profiles = [("work", "Work", nil, nil, false, nil)]
    let account = MacInboxFixture.personal.scope.account
    let store = PreferenceStore(device, account: account)
    let settings = WritingSettings(sample: store)
    let list = settings.list("default")
    let work = settings.list("work")
    func conflict(_ remote: Int, at revision: Int) async throws {
      let document = """
        {"profiles":[{"profile":"work","fields":{
          "previewLines":{"value":1,"at":2,"base":null,"conflict":{"value":\(remote),"at":4}}
        }}]}
        """
      _ = try await device.save(.inbox, account: account.id, revision: revision, document: document)
    }
    try await conflict(2, at: 0)
    await work.load()
    await list.load()
    let observed = try #require(list.conflicts.first)
    #expect(observed.name == "Work" && observed.remote == .previewLines(2))
    try await conflict(3, at: 1)
    await list.resolve(observed, keeping: observed.remote)
    let current = try #require(list.conflicts.first)
    #expect(current.remote == .previewLines(3))
    device.offline = true
    await list.resolve(current, keeping: current.remote)
    #expect(list.conflicts.isEmpty && list.pending)
    #expect(list.previewLines == 1)
    #expect(work.previewLines == 3)
    device.offline = false
    try await store.synchronize(.inbox, profile: "work")
    await list.load()
    #expect(!list.pending)
    #expect(try await store.selection(.previewLines, profile: "work").choice == .previewLines(3))
  }

  @Test(.hangLimit) @MainActor func macPreviewUsesTheProfileUntilSettingsChangesAll()
    async throws
  {
    let device = ScenarioPreferences()
    device.profiles = [("work", "Work", nil, nil, false, nil)]
    let store = PreferenceStore(device, account: MacInboxFixture.personal.scope.account)
    try await store.selection(.previewLines, profile: "default", setting: .previewLines(2))
    let settings = WritingSettings(sample: store)
    let appearance = settings.list("default")
    let inbox = settings.list("work")
    await appearance.load()
    await inbox.load()
    #expect(inbox.previewLines == 2)
    try await store.selection(.previewLines, profile: "work", setting: .previewLines(3))
    await inbox.load()
    #expect(inbox.previewLines == 3)
    #expect(appearance.previewLines == 2)
    device.refuseSave = true
    appearance.choose(.previewLines(0))
    #expect(inbox.previewLines == 0)
    try await waitUntil { appearance.failed }
    #expect(inbox.previewLines == 3 && appearance.previewLines == 2)
    device.refuseSave = false
    appearance.retry()
    try await waitUntil {
      try await store.selection(.previewLines, profile: "work").choice == .previewLines(0)
        && inbox.previewLines == 0
    }
    try await waitUntil { settings.requestedPreview == nil }
    #expect(appearance.previewLines == 0 && inbox.previewLines == 0)
  }
#endif

@Test(arguments: [SyncFailure.changed, .rejected], [false, true]) @MainActor
func templateSaveFailurePreservesTheEditAndAlertsOnlyAfterNavigation(
  _ failure: SyncFailure, leaveDuringSave: Bool
) async throws {
  let vault = TemplateFixture()
  let settings = WritingSettings(
    preferences: PreferenceStore(
      ScenarioPreferences(), account: MacInboxFixture.personal.scope.account),
    templates: vault.store
  ) { _, _ in (nil, nil) }
  let shelf = settings.shelf("work")
  let initial = try Draft.Template(
    id: "intro", name: "Intro", subject: "Original", body: Draft.paragraphs("Hello"))
  try await vault.store.save(initial, profile: "work", replacing: nil)
  await shelf.load()
  let original = try #require(shelf.templates.first)
  let body = Draft.paragraphs("Keep this edit")
  var visible = true
  vault.beforeCommit = {
    visible = !leaveDuringSave
    throw failure
  }
  let result = await settings.saveTemplate(
    original, in: shelf, subject: "Changed", body: body, removed: false,
    replacing: nil, exited: { !visible })
  guard case .failed(let kept, let conflict) = result else {
    Issue.record("The refused edit was reported as saved")
    return
  }
  #expect(conflict == (failure == .changed))
  #expect(settings.exitFailure == (leaveDuringSave ? "templates.notSavedDetail" : nil))
  #expect(shelf.templates == [original])
  #expect(shelf.unsaved == [kept])
  #expect(kept.original == original)
  #expect(kept.subject == "Changed")
  #expect(kept.body == body)
}

@Test @MainActor func interruptedTemplateEditSurvivesMailboxReplacementWithoutOverwriting()
  async throws
{
  let store = PreferenceStore(
    ScenarioPreferences(), account: MacInboxFixture.personal.scope.account)
  let settings = WritingSettings(sample: store)
  let shelf = settings.shelf("work")
  let body = Draft.paragraphs("Hello")
  _ = try await shelf.save(name: "Intro", subject: "Original", body: body, replacing: nil)
  let original = try #require(shelf.templates.first)
  let edited = Draft.paragraphs("Unsaved text")
  shelf.interrupted(original, subject: original.subject, body: body, replacing: nil, saving: false)
  shelf.interrupted(original, subject: "Saving", body: edited, replacing: nil, saving: true)
  #expect(shelf.unsaved.isEmpty)
  shelf.interrupted(original, subject: "Mine", body: edited, replacing: nil, saving: false)
  _ = try await shelf.save(name: original.name, subject: "Peer", body: body, replacing: original)
  await settings.refresh()
  let reopened = settings.shelf("work")
  let kept = try #require(reopened.unsaved.first)
  #expect(kept.original == original && kept.subject == "Mine" && kept.body == edited)
  #expect(reopened.templates.first?.subject == "Peer")
  #expect(settings.shelf("default").unsaved.isEmpty)
  #expect(WritingSettings(sample: store).shelf("work").unsaved.isEmpty)
  let result = await settings.saveTemplate(
    kept.original, in: reopened, subject: kept.subject, body: kept.body, removed: false,
    replacing: kept, exited: { false })
  guard case .failed(_, conflict: true) = result else {
    Issue.record("The recovered edit bypassed the original revision")
    return
  }
  #expect(reopened.templates.first?.subject == "Peer")
  #expect(reopened.unsaved == [kept])
}

@Test @MainActor func templateRecoveryPreservesOtherWindowsFailedEdits() throws {
  let store = PreferenceStore(
    ScenarioPreferences(), account: MacInboxFixture.personal.scope.account)
  let shelf = WritingSettings(sample: store).shelf("work")
  let body = Draft.paragraphs("Hello")
  let first = try Draft.Template(id: "intro", name: "Intro", subject: "", body: body)
  let second = try Draft.Template(id: "reply", name: "Reply", subject: "", body: body)
  let kept = shelf.keep(first, subject: "First window", body: body, replacing: nil)
  let other = shelf.keep(second, subject: "Second window", body: body, replacing: nil)
  shelf.discard(nil)
  #expect(shelf.unsaved == [kept, other])

  let peer = try Draft.Template(id: "intro", name: "Intro", subject: "Changed", body: body)
  let retry = shelf.keep(peer, subject: "Revised", body: body, replacing: kept)
  #expect(retry.original == first)
  shelf.discard(kept)
  shelf.discard(other)
  #expect(shelf.unsaved == [retry])
}
