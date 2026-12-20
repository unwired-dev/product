@testable import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import MailScenarios
@testable import MailPresentation
import Testing

@testable import PrivateInbox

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
