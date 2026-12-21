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

@Test(.timeLimit(.minutes(1))) @MainActor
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

@Test(.timeLimit(.minutes(1))) @MainActor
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

@Test(.timeLimit(.minutes(1))) @MainActor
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

@Test(.timeLimit(.minutes(1))) @MainActor func markReadRetriesLocallyAndFollowsTheProfile()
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

@Test(.timeLimit(.minutes(1))) @MainActor func markReadKeepsAnEditDuringARefusedSave()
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

@Test(.timeLimit(.minutes(1))) @MainActor func markReadOpeningWaitsForTheLastLocalEdit()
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

@Test(.timeLimit(.minutes(1))) @MainActor func markReadLoadSurvivesClosingAnotherWindow()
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

@Test(.timeLimit(.minutes(1))) @MainActor func markReadRefusalReconcilesAConcurrentRefresh()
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

  @Test(.timeLimit(.minutes(1))) @MainActor func markReadMenuKeepsOneDetailWhenHighlightMoves()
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
      .init(profile: "default", provider: "mailProviders.gmail", needsSignIn: false),
      .init(profile: "default", provider: "imap.providers.icloud", needsSignIn: false),
      .init(profile: "work", provider: "mailProviders.microsoft-graph", needsSignIn: true),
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
  var deliver: (() -> Void)?
  func start(
    generation: Int, receive: @escaping @MainActor @Sendable (Int, ReportingReport) -> Void
  ) {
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
    if url.lastPathComponent == "capture" {
      Self.captured.continuation.yield()
      return  // Hold until the consent change cancels this request.
    }
    let status = url.lastPathComponent == "enable" ? "enabled" : "complete"
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{\"status\":\"\(status)\"}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@Test(.timeLimit(.minutes(1))) @MainActor func withdrawalCancelsAndPurgesBeforeReopening()
  async throws
{
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let collector = Collector()
  var data: Data?
  func open() -> ReportingPolicy {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Receiver.self]
    let store = ErrorReportingStore(
      persistence: ReportingPersistence(read: { data }, write: { data = $0 }),
      directory: directory, base: URL(string: "https://synthetic.convex.cloud"),
      available: true, nativeQualified: true,
      metadata: ReportingMetadata(
        appNamespace: "dev.unwired.mail", platform: "macos",
        appVersion: "1", build: "1", osVersion: "27", channel: "qualification"),
      collector: collector, session: URLSession(configuration: config))
    return ReportingPolicy(AppleReporting(ReportingVault(store)))
  }
  let policy = open()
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
  let recorded = String(decoding: try #require(data), as: UTF8.self)
  #expect(recorded.components(separatedBy: "operation-failed").count == 2)
  #expect(recorded.components(separatedBy: "sync-failed").count == 2)
  let sending = Task { try await policy.flush() }
  var events = Receiver.captured.stream.makeAsyncIterator()
  _ = await events.next()
  let cache = directory.appending(path: "collector")
  try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
  try Data("raw".utf8).write(to: cache.appending(path: "event"))
  try policy.setEnabled(false, observed: enabled)
  #expect(!collector.active && !FileManager.default.fileExists(atPath: cache.path))
  collector.deliver?()
  await #expect(throws: (any Error).self) { try await sending.value }
  #expect(throws: (any Error).self) { try policy.setEnabled(true, observed: initial) }
  let restarted = open()
  #expect(try !restarted.state().enabled)
  restarted.record(SessionFailure.unavailable)
  let withdrawn = String(decoding: try #require(data), as: UTF8.self)
  #expect(!withdrawn.contains("NativeCrash") && !withdrawn.contains("-failed"))
  try await restarted.deleteReports()
  let deleted = try restarted.state()
  #expect(deleted.deletion == .complete && !deleted.enabled)
  try restarted.setEnabled(true, observed: deleted)
  #expect(try restarted.state().deletion == .idle)
}
