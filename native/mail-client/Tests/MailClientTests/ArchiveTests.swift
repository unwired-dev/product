#if os(macOS)
  import AppKit
  import Foundation
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  @testable import MessageEditor
  import MailScenarios
  import Synchronization
  import Testing

  /// Collections whose Pins read fails until `fails` is cleared.
  @MainActor private final class PinsVault: CollectionOperations {
    var fails = true
    let account: MailboxScope.Account
    init(account: MailboxScope.Account) { self.account = account }
    func open(_ file: MailCollection) async throws -> StoredPreferences {
      if fails { throw MailboxFailure.unavailable }
      return (0, nil)
    }
    func save(_ file: MailCollection, document: String, expected: Int) async throws -> Int { 1 }
    func pull(_ file: MailCollection, known: [String]) async throws -> (
      records: [CollectionRecord], unreadable: [String]
    ) { ([], []) }
    func push(_ file: MailCollection, id: String, version: Int, content: String, expected: Double?)
      async throws -> Double?
    { nil }
  }

  private struct Saved: Decodable {
    struct Entry: Decodable {
      struct Action: Decodable { let kind: String }
      struct Attempt: Decodable { let at: Int64 }
      let message: InboxMessage
      let action: Action
      let attempts: [Attempt]
    }
    let messages: [InboxMessage]
    let pending: [Entry]?
  }

  private struct Observation: Decodable, Equatable {
    let visible, stored, provider: Bool
    struct Intent: Decodable, Equatable {
      let action: String
      let at: Int64?
    }
    let pending: [Intent]
    let revision, requests: Int
    var effects: Int
  }

  private struct Trace: Decodable {
    struct Step: Decodable {
      enum Command: String, Decodable {
        case archive, undo, restart, reconnect
      }
      let command: Command
      let expect: String
    }

    struct Scenario: Decodable {
      let connection: MailboxScope.Connection.ID
      let replies: [ArchiveTranscript.Reply]
      let steps: [Step]
    }

    let version, messages: Int
    let account, target: String
    let start: Int64
    let cases: [Scenario]
    let expected: [String: Observation]
  }

  private func maintained(in root: URL) async throws -> [Observation] {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL = root
    process.arguments = ["node", "packages/mail-core/scripts/replay-archive.ts"]
    let (status, output) = try await process.finish()
    try #require(status == 0)
    return try JSONDecoder().decode([Observation].self, from: output)
  }

  // Synthetic messages only. Reopen the file (including the revision) on every read.
  private actor Mailbox: CachedBodyStore, GmailTransport, RemoteImages {
    struct File: Codable {
      let revision: Int
      let document: String
    }

    let scope: MailboxScope
    let provider: ArchiveTranscript
    let url: URL
    var cacheOnly = false
    var valid = true
    private var competingPageAt: Int?
    private var replaceAtDispatch = false
    private var reconnectDuringRead: MailboxWorker?
    private var restoreUnread = false

    init(scope: MailboxScope, provider: ArchiveTranscript, url: URL) {
      self.scope = scope
      self.provider = provider
      self.url = url
    }

    private var bodies: [String: String]?
    func cacheBodies(_ values: [String: String]) { bodies = values }
    func image(_ url: URL) async throws(MailboxFailure) -> Data? {
      Issue.record("Unexpected image request")
      return nil
    }

    func body(id: String, readOnly: Bool) -> String? {
      if let bodies { return bodies[id] }
      return #"{"version":2,"id":"\#(id)","html":"<p onclick='hidden()'>Letter \#(id)</p>"}"#
    }

    func offline(_ value: Bool) { cacheOnly = value }
    func invalidate() { valid = false }
    func racePage(at revision: Int) { competingPageAt = revision }
    func replaceBeforeWrite() { replaceAtDispatch = true }

    func reconnectBeforeReturningCache(_ worker: MailboxWorker) { reconnectDuringRead = worker }
    func markUnreadAndStarred() { restoreUnread = true }

    func read() async throws(MailboxFailure) -> MailboxDocument {
      let snapshot = try stored()
      if let worker = reconnectDuringRead {
        reconnectDuringRead = nil
        cacheOnly = false
        do { try await worker.reconnect() } catch { throw .unavailable }
      }
      return snapshot
    }

    private func stored() throws(MailboxFailure) -> MailboxDocument {
      guard valid else { throw .invalidated }
      guard let file = try? JSONDecoder().decode(File.self, from: Data(contentsOf: url)) else {
        throw .unavailable
      }
      return MailboxDocument(
        revision: MailboxRevision(scope: scope, number: file.revision),
        document: file.document, cacheOnly: cacheOnly)
    }

    func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
      -> MailboxRevision
    {
      let current = try stored()
      guard !cacheOnly, current.revision.scope == expectedRevision.scope else { throw .invalidated }
      guard current.revision == expectedRevision else { throw .conflict }
      if competingPageAt == expectedRevision.number, let latest = current.document {
        competingPageAt = nil
        let page: String
        if expectedRevision.number == 0 {
          page = unread(latest)
        } else if latest.contains(#""messages":[]"#) {
          page = latest.replacing(
            #""messages":[]"#, with: #""messages":[\#(unread(message("132")))]"#)
        } else {
          page = latest.replacing(#""historyId":"2""#, with: #""historyId":"3""#)
        }
        _ = try commit(document: page, expectedRevision: expectedRevision)
        throw .conflict
      }
      let file = File(revision: expectedRevision.number + 1, document: document)
      do { try JSONEncoder().encode(file).write(to: url, options: .atomic) } catch {
        throw .unavailable
      }
      return MailboxRevision(scope: scope, number: file.revision)
    }

    private var beforeHistory: (@Sendable () async throws -> Void)?
    func duringHistory(_ action: @escaping @Sendable () async throws -> Void) {
      beforeHistory = action
    }

    func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
      guard valid, !cacheOnly else { throw .invalidated }
      switch request {
      case .labels: return GmailReply(status: 200, body: "{}")
      case .history(let id):
        if let action = beforeHistory {
          beforeHistory = nil
          do { try await action() } catch { throw .unavailable }
        }
        let next = id == "1" ? "2" : "3"
        return GmailReply(
          status: 200,
          body: """
            {"historyId":"\(next)","history":[{"id":"\(next)","labelsAdded":[{"message":{"id":"132"}}]}]}
            """)
      case .metadata(let id) where id.threadId == nil:
        let labels = await provider.inInbox ? #"["INBOX","UNREAD"]"# : "[]"
        return GmailReply(
          status: 200,
          body: """
            {"id":"132","threadId":"original","internalDate":"1797242400001","labelIds":\(labels)}
            """)
      default: break
      }
      if replaceAtDispatch, case .modify = request { await provider.recreate() }
      let reply = try await provider.request(request)
      guard restoreUnread, case .modify(_, ["INBOX"], []) = request else { return reply }
      return GmailReply(
        status: reply.status,
        body: reply.body.replacing(
          #"["INBOX"]"#, with: #"["INBOX","UNREAD","STARRED"]"#))
    }
  }

  private func unread(_ document: String) -> String {
    document.replacing(#""unread":false"#, with: #""unread":true"#)
      .replacing(#"["INBOX"]"#, with: #"["INBOX","UNREAD"]"#)
  }

  private func message(_ id: String) -> String {
    #"{"id":"\#(id)","threadId":"original","sender":"","address":"","subject":"","preview":"","receivedAt":"2026-12-14T10:00:00.001Z","unread":false,"labels":["INBOX"]}"#
  }

  private func seed(_ url: URL, target: String, count: Int = 1, initiallyUnread: Bool = false)
    throws
  {
    let messages = (0..<count).map { index in
      let id = index == 0 ? target : "m\(index)"
      return message(id)
    }
    let document =
      #"{"version":1,"messages":[\#(messages.joined(separator: ","))],"checkpoint":{"kind":"current","historyId":"1"}}"#
    let file = Mailbox.File(revision: 0, document: initiallyUnread ? unread(document) : document)
    try JSONEncoder().encode(file).write(to: url)
  }

  private func scope(
    _ connection: MailboxScope.Connection.ID, account: String = "test", epoch: String = "1"
  ) -> MailboxScope {
    MailboxScope(
      account: account, connection: connection, epoch: epoch, generation: UUID().uuidString)
  }

  @Test(arguments: [false, true]) @MainActor
  func mobileFixturesKeepMailboxScopeAndReopenTheLease(tablet: Bool) async throws {
    let inbox = try MobileMailbox.gmail.seed(tablet: tablet)
    let other = try MobileMailbox.icloud.seed(tablet: tablet)
    #expect(inbox.unread.count == 9 && other.unread.count == 3)
    #expect(Set(inbox.bodies.keys).isDisjoint(with: other.bodies.keys))
    let search = try MobileMailbox.gmail.seed(tablet: tablet, sample: .search)
    let messages = try JSONDecoder().decode(Saved.self, from: Data(search.document.utf8)).messages
    let query = SavedQuery("lisbon")
    let matches = messages.filter { message in
      query.matches(message)
        || search.bodies[message.id].map { query.matches(text: SavedQuery.fold($0)) } == true
    }
    .sorted { $0.receivedAt > $1.receivedAt }
    let ids =
      tablet ? ["apartments", "132", "booking", "october"] : ["132", "booking", "reply", "tram"]
    #expect(matches.map(\.id) == ids)
    #expect(matches.allSatisfy { search.bodies[$0.id] != nil })
    let reading = try MobileMailbox.gmail.seed(tablet: tablet, sample: .reading)
    #expect(reading.unread.count == 3 && !reading.unread.contains("invoice"))
    let cached = try #require(reading.bodies["invoice"])
    let invoice = try JSONDecoder().decode(CachedBody.self, from: Data(cached.utf8))
    #expect(try await invoice.presentation().body.rich?.document.contains("48 000 CZK") == true)
    let thread = try MobileMailbox.gmail.seed(tablet: tablet, sample: .thread)
    #expect(thread.unread == inbox.unread && thread.bodies.count == inbox.bodies.count + 5)
    for seed in [inbox, search, other, reading, thread] {
      for (id, value) in seed.bodies {
        let body = try JSONDecoder().decode(CachedBody.self, from: Data(value.utf8))
        let complete = try await body.presentation().complete
        #expect(body.id == id && complete)
        #expect(body.headers?.correspondence?["from"] != nil)
      }
    }

    let vault = ScenarioDrafts()
    let repository = DraftRepository(vault)
    let draft = try vault.leaseDraft(tablet: tablet)
    _ = try await repository.create(draft, profile: "personal")
    let session = try await repository.open(id: draft.id, profile: "personal")
    #expect(session.value.from == MobileMailbox.gmail.address)
    #expect(session.value.body == draft.body)
    let asset = try #require(session.value.assets.first)
    let bytes = try await session.bytes(for: asset)
    #expect((290_500..<291_500).contains(bytes.count))
    let provider = try #require(CGDataProvider(data: bytes as CFData))
    #expect(CGPDFDocument(provider)?.numberOfPages == 1)
    await #expect(throws: DraftFailure.missingAsset) {
      try await vault.bytes(id: asset.id, digest: "wrong")
    }
    try await session.close()
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func invitationUsesOnlyTheOpenedMailboxAndNeverQueuesOffline(otherMailbox: Bool) async throws {
    let source = try MobileMailbox.gmail.seed(tablet: true, sample: .invitation)
    let other = try MobileMailbox.icloud.seed(tablet: true, sample: .invitation)
    #expect(source.unread.count == 9 && other.unread.count == 3)
    #expect(!source.unread.contains("roadmap") && other.bodies["roadmap"] == nil)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try JSONEncoder().encode(Mailbox.File(revision: 0, document: source.document)).write(to: url)
    let fixture: MobileMailbox = otherMailbox ? .icloud : .gmail
    let vault = ScenarioDrafts()
    let owner = scope(.init(stringLiteral: fixture.rawValue), account: vault.accountID)
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    await mailbox.cacheBodies(source.bodies)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let connection = InboxConnection(address: fixture.address, worker: worker) {}
    let directory = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    let catalog = InterfaceCatalog(directory: directory, preferred: { ["en"] })
    let sentence = "Your response applies only to Fri 13. 11."
    for date in ["Fri 13. 11.", "Fri 13. 11"] {
      #expect(catalog.text("invitation.oneMeetingDetail", values: ["date": date]) == sentence)
    }
    let scene = MobileScene(
      connections: [connection], drafts: DraftRepository(vault), outbox: nil, catalog: catalog,
      transfer: { mailbox })
    let inbox = scene.inbox
    let observing = Task { await inbox.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { inbox.snapshot != nil }
    let row = try #require(inbox.snapshot?.rows.first { $0.message.id == "roadmap" })
    inbox.select(row.id)
    try await waitUntil { inbox.presentation != nil || inbox.readerFailed }
    let reader = try #require(inbox.presentation)
    let event = try #require(reader.invitation)
    #expect(
      event.organizerName == "Lena Fischer" && event.organizer == "lena.fischer@northwind.example")
    #expect(event.location == "Room 3, Northwind Prague office")
    #expect(event.start.at == 1_793_970_000_000 && event.timeZone == "Europe/Lisbon")
    let schedule = InvitationTime(
      start: event.start, end: event.end, zone: event.timeZone, name: "Lena", catalog: catalog,
      device: try #require(TimeZone(identifier: "Europe/Prague")))
    #expect(schedule.organizerTime?.contains("Lena in Lisbon") == true)
    #expect(schedule.organizerTime?.contains("Prague") == true)
    let same = InvitationTime(
      start: event.start, end: event.end, zone: "Europe/Kiev", name: "Lena", catalog: catalog,
      device: try #require(TimeZone(identifier: "Europe/Kyiv")))
    #expect(same.organizerTime == nil)
    let response = InvitationResponse()
    await response.update(reader: reader, in: scene)
    #expect(response.status == (otherMailbox ? .unavailable : .unanswered))
    if !otherMailbox {
      await response.update(reader: reader, in: scene, choice: .accepted)
      #expect(response.failure == .offline)
    }
    inbox.select(nil)
    let stale = InvitationResponse()
    await stale.update(reader: reader, in: scene, choice: .declined)
    #expect(stale.status == nil && stale.failure == nil)
    #expect(try await vault.read().document == nil)
    #expect(await provider.requests == 0)
  }

  @Test(.hangLimit) @MainActor
  func windowsShareMailButNotSelection() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132", count: 2)
    let owner = scope("offline")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.offline, .ok])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let first = InboxModel(workers: [worker])
    let second = InboxModel(workers: [worker])
    let a = Task { await first.observe(profile: "personal") }
    let b = Task { await second.observe(profile: "personal") }
    defer { a.cancel(); b.cancel() }
    try await waitUntil { first.snapshot != nil && second.snapshot != nil }
    first.select(first.snapshot?.rows.first { $0.message.id == "132" }?.id)
    second.select(second.snapshot?.rows.first { $0.message.id == "m1" }?.id)
    try await waitUntil { first.body != nil && second.body != nil }
    #expect(first.body?.plainText == "Letter 132")
    #expect(second.body?.rich?.document.contains("Letter m1") == true)
    #expect(second.body?.rich?.document.contains("hidden") == false)
    let zoom = MessageZoom(100)
    #expect(MessageZoom(99) == zoom)
    #expect(MessageZoom(50).smaller == nil && MessageZoom(300).larger == nil)
    #expect(zoom.smaller?.percent == 85 && zoom.larger?.percent == 115)
    second.messageZoom = zoom.larger
    #expect(first.messageZoom == nil)
    let observing = try await worker.open(profile: "personal")
    let stale = try #require(try await snapshot(observing).rows.first { $0.message.id == "132" })
    first.archive()
    try await waitUntil {
      !first.saving && first.snapshot?.pending == 1 && second.snapshot?.pending == 1
    }
    #expect(first.selection == nil && first.body == nil)
    #expect(second.selection?.message == "m1" && !second.canUndo)
    #expect(second.snapshot?.rows.map(\.message.id) == ["m1"])
    #expect(second.messageZoom?.percent == 115)
    second.select(nil)
    #expect(second.messageZoom == nil)
    #expect(second.body == nil && !second.canArchive)
    a.cancel()
    await a.value
    #expect(!first.canUndo && !first.canArchive)
    await #expect(throws: MailboxFailure.invalidated) {
      try await worker.reader(stale, in: observing)
    }
    let remaining = try #require(try await snapshot(observing).rows.first)
    await worker.close(observing)
    await #expect(throws: MailboxFailure.invalidated) {
      try await worker.reader(remaining, in: observing)
    }
    // The window's own attempt is the one that finds the mailbox offline.
    try await waitUntil { await provider.requests >= 1 }
    #expect(await provider.requests == 1)
    try await worker.reconnect()
    #expect(await provider.effects == 1)
  }

  @Test func commandQueriesStartAtWordBoundariesInTitlesAndSynonyms() {
    func move(_ query: String) -> Bool {
      commandMatches(query, title: "Move to…", keywords: "folder label file")
    }
    #expect(move("mv"))
    #expect(move("folder"))
    #expect(move("MÓVE-to"))
    #expect(!move("old"))
    #expect(!move("folder old"))
    #expect(!commandMatches("arch", title: "Search Mail"))
  }

  @Test @MainActor func searchRowDatesUseLocalDaysAndSpeakTheFullTimestamp() throws {
    let directory = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = InterfaceCatalog(directory: directory, defaults: defaults)
    catalog.override = "en"
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let now = try Date("2026-03-09T04:30:00Z", strategy: .iso8601)
    func stamp(_ instant: String) throws -> (visible: String, spoken: String) {
      catalog.rowDate(try Date(instant, strategy: .iso8601), now: now, calendar: calendar)
    }
    #expect(try stamp("2026-03-09T04:10:00Z").visible.contains(":10"))
    let prior = try stamp("2026-03-09T03:45:00Z")
    #expect(prior.visible == "Yesterday")
    #expect(
      prior.spoken.contains("Sunday") && prior.spoken.contains("2026")
        && prior.spoken.contains(":45"))
    #expect(try stamp("2026-03-08T04:55:00Z").visible == "Saturday")
    #expect(try stamp("2026-03-03T05:30:00Z").visible == "Tuesday")
    #expect(try stamp("2026-03-02T05:30:00Z").visible.contains("Mar"))

    // Santiago skips midnight on September 6. The next local day starts 23 hours later.
    calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
    let arrival = try Date("2026-09-06T04:30:00Z", strategy: .iso8601)
    func onDay(_ day: String) throws -> String {
      let now = try Date("2026-09-\(day)T03:30:00Z", strategy: .iso8601)
      return catalog.rowDate(arrival, now: now, calendar: calendar).visible
    }
    #expect(try onDay("07") == "Yesterday")
    #expect(try onDay("08") == "Sunday")
    #expect(try onDay("13").contains("Sep"))
  }

  @Test @MainActor func inboxFilterCombinesUnreadWithTheLocalCalendarDay() throws {
    var row = try JSONDecoder().decode(InboxMessage.self, from: Data(message("132").utf8))
    let now = try Date("2026-12-14T12:00:00Z", strategy: .iso8601)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let both = InboxFilter(today: true)
    #expect(!both.includes(row, now: now, calendar: calendar))
    #expect(InboxFilter(unread: false, today: true).includes(row, now: now, calendar: calendar))
    row.unread = true
    #expect(both.includes(row, now: now, calendar: calendar))
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: -11 * 3600))
    #expect(!both.includes(row, now: now, calendar: calendar))
    #expect(InboxFilter().includes(row, now: now, calendar: calendar))
  }

  @Test(.hangLimit) @MainActor
  func emptySearchHidesInboxUntilCancelledAndResultsBypassUnread() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let owner = scope("offline")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
    let worker = MailboxWorker(
      mailbox: Mailbox(scope: owner, provider: provider, url: url), profile: "personal")
    let connection = InboxConnection(address: "offline@example.org", worker: worker) {}
    let scene = MobileScene(
      connections: [connection], drafts: DraftRepository(DraftFixture()),
      outbox: nil, catalog: InterfaceCatalog())
    let inbox = scene.inbox
    let observing = Task { await inbox.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { inbox.snapshot != nil }
    let rows = try #require(inbox.snapshot).rows
    #expect(rows.count == 1)
    scene.applyFilter(InboxFilter())
    scene.navigate(.search)
    #expect(!scene.showsCurrentResults && scene.visibleRows(rows, now: .now).isEmpty)
    scene.query = "before:2026/12/16"
    #expect(scene.visibleRows(rows, now: .now).isEmpty)
    let search = Task { await inbox.observe(profile: "personal", query: scene.query) }
    defer { search.cancel() }
    try await waitUntil { inbox.loadedQuery == scene.query }
    let results = try #require(inbox.snapshot).rows
    #expect(scene.visibleRows(results, now: .now).count == 1)
    scene.query = ""
    #expect(scene.visibleRows(results, now: .now).isEmpty)
    let restored = Task { await inbox.observe(profile: "personal") }
    defer { restored.cancel() }
    try await waitUntil { inbox.loadedQuery == "" }
    #expect(!scene.showsCurrentResults)
    scene.searching = false
    #expect(
      scene.showsCurrentResults && scene.filtering && scene.visibleRows(rows, now: .now).isEmpty)
    scene.applyFilter(InboxFilter(unread: false))
    #expect(scene.visibleRows(rows, now: .now).count == 1)
  }

  @Test(.hangLimit) @MainActor
  func allInboxesScopesFiltersAndRestorationToTheOwningMailbox() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let connections = ["first", "second", "work", "other"].map { id in
      let profile = id == "work" ? "work" : "personal"
      let owner = MailboxScope(
        account: id == "other" ? "other" : "test", connection: .init(stringLiteral: id),
        epoch: "1", generation: "g", profile: profile)
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
      return InboxConnection(
        address: id + "@example.org", worker: MailboxWorker(mailbox: mailbox, profile: profile)
      ) {}
    }
    let scene = MobileScene(
      connections: connections, drafts: DraftRepository(DraftFixture()),
      outbox: nil, defaultSenders: ["personal": connections[0].sender], catalog: InterfaceCatalog())
    let savedProfile = connections[1].profileBookmark
    let restored = MobileScene(
      connections: [connections[2], connections[3], connections[0]],
      drafts: scene.drafts, outbox: nil, catalog: InterfaceCatalog())
    restored.restore(
      .init(
        mailbox: connections[1].bookmark(), unifiedProfile: savedProfile,
        reader: connections[1].bookmark("132")))
    #expect(
      restored.allInboxes && restored.selection == connections[0].worker.scope
        && restored.inbox.selection == nil)
    scene.restore(
      .init(
        mailbox: connections[1].bookmark(), unifiedProfile: savedProfile,
        reader: connections[1].bookmark("132")))
    let combined = scene.inbox
    let observing = Task { await scene.observe() }
    defer { observing.cancel() }
    try await waitUntil { combined.snapshot != nil }
    #expect(scene.readerMailbox?.address == "second@example.org")
    #expect(scene.newMessageSender == connections[0].sender)
    #expect(scene.filterMailboxes.map(\.address) == ["first@example.org", "second@example.org"])
    let rows = try #require(combined.snapshot).rows
    #expect(rows.count == 2)
    scene.applyFilter(InboxFilter(unread: false, excluded: [connections[0].worker.scope]))
    #expect(
      scene.visibleRows(rows, now: .now).map(\.id.thread.scope) == [connections[1].worker.scope])
    scene.navigate(.search)
    #expect(scene.combined && scene.searching && scene.visibleRows(rows, now: .now).isEmpty)
    scene.searching = false
    #expect(scene.allInboxes && scene.filtering && scene.visibleRows(rows, now: .now).count == 1)
    scene.reconcileFilter(visible: [connections[0].worker.scope])
    #expect(!scene.filtering && scene.filter.excluded.isEmpty)
    scene.applyFilter(InboxFilter(today: true, excluded: [connections[0].worker.scope]))
    scene.reconcileFilter(visible: [connections[0].worker.scope])
    #expect(scene.filtering && scene.filter.today && scene.filter.excluded.isEmpty)
    let entry = try await DeliveryFixture().admit()
    scene.undo = entry
    scene.navigate(.inbox)
    #expect(scene.undo == entry)
    #expect(
      !scene.combined && !scene.filtering && scene.selection == connections[1].worker.scope
        && scene.inbox !== combined)
    scene.navigate(.allInboxes)
    scene.navigate(.list(.mailbox(connections[1].worker.scope, folder: nil)))
    #expect(
      !scene.allInboxes && scene.selection == connections[1].worker.scope && scene.undo == entry)
    scene.navigate(.list(.mailbox(connections[2].worker.scope, folder: nil)))
    #expect(scene.undo == nil)
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func searchScopeKeepsTheSelectedMailboxForReplies(receiveOnly: Bool) async throws {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let connections = ["z", "a", "work", "other"].map { id in
      let profile = id == "work" ? "work" : "personal"
      let owner = MailboxScope(
        account: id == "other" ? "other" : "test", connection: .init(stringLiteral: id),
        epoch: "1", generation: "g", profile: profile)
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
      return InboxConnection(
        address: id + "@example.org", worker: MailboxWorker(mailbox: mailbox, profile: profile),
        canSend: !receiveOnly || id != "z"
      ) {}
    }
    let blocked = Draft.Sender(connection: "needs-consent", address: "blocked@example.org")
    let catalog = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    let scene = MobileScene(
      connections: connections, drafts: DraftRepository(DraftFixture()),
      outbox: nil, defaultSenders: ["personal": blocked],
      catalog: InterfaceCatalog(directory: catalog))
    #expect(scene.newMessageSender?.connection == (receiveOnly ? nil : "z"))
    scene.navigate(.allInboxes)
    let combined = scene.inbox
    let reading = Task { await combined.observe(profile: "personal") }
    try await waitUntil { combined.snapshot != nil }
    #expect(combined.snapshot?.rows.map { $0.id.thread.scope.connection.id } == ["z", "a"])
    reading.cancel()
    await reading.value
    scene.navigate(.inbox)
    scene.navigate(.search)
    scene.query = "before:2026/12/16"
    scene.searchAll = true
    let results = scene.inbox
    let observing = Task { await results.observe(profile: "personal", query: scene.query) }
    defer { observing.cancel() }
    try await waitUntil { results.snapshot != nil }
    let rows = try #require(results.snapshot).rows
    #expect(rows.map { $0.id.thread.scope.connection.id } == ["z", "a"])
    if receiveOnly {
      results.select(rows.first?.id)
      #expect(scene.newMessageSender == nil)
      scene.compact = true
      #expect(scene.newMessageSender == blocked)
      scene.open()
      try await waitUntil { !scene.opening }
      let editor = try #require(scene.composer)
      #expect(editor.draft.from == blocked.address && editor.draft.connection == blocked.connection)
      editor.enter("recipient@example.org", in: .to, finish: true)
      #expect(editor.sendProblem == .sender)
      scene.updateDefaults(["personal": connections[1].sender], revisions: ["personal": "new"])
      #expect(scene.composer === editor && scene.profileSender == connections[1].sender)
      #expect(editor.draft.from == blocked.address && editor.sendProblem == .sender)
      #expect(editor.draft.to.count == 1)
      editor.choose(connections[1].sender)
      #expect(editor.draft.from == "a@example.org" && editor.sendProblem == nil)
      scene.retire()
      return
    }
    scene.compact = true
    results.select(rows.last?.id)
    #expect(scene.newMessageSender?.connection == "a")
    // Both mailboxes are Gmail, so a row names the address.
    #expect(scene.rowMailbox(for: try #require(results.selection)) == "a@example.org")
    try await waitUntil { results.body != nil || results.readerFailed }
    try #require(scene.canRespond)
    scene.respond(.reply)
    try await waitUntil { !scene.opening }
    #expect(scene.composer?.draft.from == "a@example.org")
    #expect(scene.composer?.draft.connection == "a")
    scene.searching = false
    #expect(
      !scene.searchAll && scene.readerMailbox == nil
        && scene.selection == connections[0].worker.scope && scene.inbox !== results)
    scene.retire()
  }

  @Test(.hangLimit) @MainActor
  func coldNotificationAndCancelledNavigationStayInTheReceivingScene() async throws {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132", count: 2)
    let connections = ["first", "second"].map { id in
      let owner = scope(.init(stringLiteral: id), account: "account")
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
      return InboxConnection(
        address: id + "@example.org", worker: MailboxWorker(mailbox: mailbox, profile: "personal")
      ) {}
    }
    let vault = DraftFixture()
    let drafts = DraftRepository(vault)
    func window() -> MobileScene {
      MobileScene(
        connections: connections, drafts: drafts, outbox: nil, catalog: InterfaceCatalog())
    }
    let scene = window()
    let other = window()
    let payload = ["account": "account", "connection": "second", "epoch": "1", "message": "132"]
    scene.receive(try #require(MailDestination(notification: payload)))
    scene.restore(
      .init(mailbox: connections[0].bookmark(), reader: connections[0].bookmark("m1")))
    #expect(
      scene.connection.worker === connections[1].worker
        && other.selection == connections[0].worker.scope)
    let live = scene.inbox
    let task = Task { await live.observe(profile: "personal") }
    defer { task.cancel() }
    try await waitUntil { live.snapshot != nil }
    scene.loaded()
    #expect(live.selection?.message == "132" && other.inbox.selection == nil)
    other.restore(
      .init(mailbox: scene.connection.bookmark(), reader: scene.connection.bookmark("132")))
    #expect(other.selection == connections[1].worker.scope && other.inbox !== live)
    scene.receive(.message(account: "account", connection: "first", epoch: "old", message: "132"))
    #expect(scene.failure && scene.inbox === live)
    scene.failure = false
    scene.receive(
      .link(try #require(URL(string: "unwired-mail://message/132?mailbox=first&profileId=work"))))
    #expect(scene.failure && scene.inbox === live)
    scene.receive(.link(try #require(URL(string: "unwired-mail://message/m1?mailbox=second"))))
    #expect(live.selection?.message == "m1")
    scene.failure = false
    scene.open()
    try await waitUntil { !scene.opening }
    let editor = try #require(scene.composer)
    editor.editor.mount()
    editor.editor.view.string = "Last input"
    scene.compact.toggle()
    scene.checkpoint()
    #expect(editor.draft.body.text == "Last input")
    // Returning to the app without new text keeps the notice of a failed Save.
    await editor.session.settle()
    vault.beforeCommit = { throw DraftFailure.unavailable }
    await editor.perform(.save)
    #expect(editor.problem == .save(.save))
    scene.checkpoint()
    #expect(editor.problem == .save(.save))
    editor.editor.unmount()
    #expect(editor.editor.finalText == nil)
    editor.editor.mount()
    editor.editor.view.string = "Last input after unlock"
    scene.navigate(.list(.mailbox(connections[0].worker.scope, folder: nil)))
    try await waitUntil { editor.question }
    editor.keepEditing()
    #expect(editor.draft.body.text == "Last input after unlock" && scene.composer === editor)
    await editor.perform(.save)
    scene.finishNavigation()
    #expect(
      editor.closed && scene.inbox === live && scene.connection.worker === connections[1].worker)

    let id = editor.draft.id
    let interrupted = try await drafts.open(id: id, profile: "personal")
    var edit = interrupted.value
    edit.subject = "Interrupted"
    try interrupted.edit(edit)
    try await interrupted.checkpoint()
    let relaunched = MobileScene(
      connections: connections, drafts: DraftRepository(vault), outbox: nil,
      catalog: InterfaceCatalog())
    #expect(await relaunched.recovery(in: "personal")?.subject == "Interrupted")
    relaunched.answerRecovery(id: id, profile: "work", restore: false)
    #expect(await relaunched.recovery(in: "personal")?.id == id)
    relaunched.answerRecovery(id: id, profile: "personal", restore: false)
    try await waitUntil { !relaunched.opening }
    #expect(await relaunched.recovery(in: "personal") == nil)
    #expect(try await relaunched.drafts.list(profile: "personal").first?.draft == editor.draft)
  }

  // Mail past the first Inbox page, or archived since its notification arrived, opens from its
  // connection's saved mail without paging the Inbox, and the reader acts on it where it is.
  @Test(.hangLimit) @MainActor func savedMailOpensBeyondTheListedInbox() async throws {
    let store = Gmail(count: 310)
    let worker = await store.worker()
    try await worker.refresh()
    await store.change(["300"], to: ["UNREAD", "Label_2"], event: "labelsRemoved")
    try await worker.refresh()
    let scene = MobileScene(
      connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
      drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
    let inbox = scene.inbox
    let observing = Task { await scene.observe() }
    defer { observing.cancel() }
    try await waitUntil { inbox.snapshot != nil }
    let listed = try #require(inbox.snapshot).rows
    #expect(!listed.contains { ["1", "300"].contains($0.message.id) })
    let connection = store.scope.connection.id
    func receive(_ destination: MailDestination, _ id: String) async throws {
      scene.failure = false
      scene.receive(destination)
      try await waitUntil { inbox.selected?.message.id == id || scene.failure }
    }

    // Pause the lookup inside the saved history scan, past the initial cancellation check.
    func supersede(_ message: String, with action: () -> Void) async throws {
      let gate = await store.holdNextSegment()
      defer { gate.open() }
      scene.failure = false
      scene.receive(
        .message(account: "account", connection: connection, epoch: "1", message: message))
      let lookup = try #require(scene.revealTask)
      await gate.entered()
      action()
      gate.open()
      await lookup.value
      #expect(!scene.failure)
    }

    // The lookup shows the list for a moment, which stays where it is after an earlier step.
    inbox.select(listed.first?.id)
    scene.step(to: \.next)
    #expect(inbox.selection == listed[1].id)
    // Focusing Search does not go through the route handler.
    try await supersede("1") {
      #expect(inbox.selection == nil && inbox.takeStep(in: listed) == nil)
      scene.searching = true
    }
    #expect(inbox.selection == nil)
    try await supersede("1") { scene.navigate(.inbox) }
    #expect(inbox.selection == nil)

    try await receive(
      .message(account: "account", connection: connection, epoch: "1", message: "1"), "1")
    #expect(!scene.failure && inbox.canArchive && inbox.snapshot?.rows.count == listed.count)
    try await waitUntil { inbox.body != nil }
    inbox.archive()
    try await waitUntil { inbox.selection == nil && !inbox.saving }
    try await waitUntil { await !store.state("1").contains("INBOX") }

    let link = "unwired-mail://thread/300?mailbox=\(connection.rawValue)&folder=Archive"
    try await receive(.link(try #require(URL(string: link))), "300")
    // Search beside the list closes it, and closing Search holds it again past the next refresh.
    scene.compact = false
    scene.searching = true
    #expect(inbox.selection == nil)
    // Search that opens again during the lookup keeps the message for the next close.
    let gate = await store.holdNextSegment()
    scene.searching = false
    let lookup = try #require(scene.revealTask)
    await gate.entered()
    scene.searching = true
    gate.open()
    await lookup.value
    #expect(inbox.selection == nil)
    // Drafts that open during the next lookup only cover the list, so the message still opens.
    let second = await store.holdNextSegment()
    scene.searching = false
    await second.entered()
    scene.navigate(.drafts)
    second.open()
    try await waitUntil { inbox.selected?.message.id == "300" }
    scene.draftList = false
    // Keep Editing ends a move that would have replaced the message during its lookup.
    scene.searching = true
    let third = await store.holdNextSegment()
    scene.searching = false
    await third.entered()
    scene.open()
    try await waitUntil { !scene.opening }
    let editor = try #require(scene.composer)
    editor.editor.mount()
    editor.editor.view.string = "Kept"
    scene.navigate(.inbox)
    try await waitUntil { editor.question }
    editor.keepEditing()
    third.open()
    try await waitUntil { inbox.selected?.message.id == "300" }
    await editor.perform(.save)
    #expect(editor.closed)
    scene.composer = nil
    // A mailbox that cannot be read as Search closes opens the message once it can be read again.
    scene.searching = true
    await store.lock(true)
    _ = await worker.unreadInbox()
    try await waitUntil { inbox.snapshot?.coverage.contains(where: \.unreadable) == true }
    scene.searching = false
    #expect(inbox.selection == nil && scene.place?.reader != nil)
    await store.lock(false)
    _ = await worker.unreadInbox()
    try await waitUntil { inbox.selected?.message.id == "300" }
    // So does one whose mailbox locks during the lookup.
    scene.searching = true
    let fourth = await store.holdNextSegment()
    scene.searching = false
    let locked = try #require(scene.revealTask)
    await fourth.entered()
    await store.lock(true)
    fourth.open()
    await locked.value
    #expect(inbox.selection == nil && scene.place?.reader != nil)
    // Search in a narrow window without a result, and a message that is gone, keep the wait.
    scene.compact = true
    scene.navigate(.search)
    scene.searching = false
    scene.compact = false
    inbox.select(listed[1].id)
    #expect(inbox.selection == nil && scene.place?.reader != nil)
    await store.lock(false)
    _ = await worker.unreadInbox()
    try await waitUntil { inbox.selected?.message.id == "300" }
    await store.change([listed[0].message.id], to: ["INBOX", "STARRED"], event: "labelsAdded")
    try await worker.refresh()
    try await waitUntil { inbox.snapshot?.rows.contains { $0.message.starred } == true }
    #expect(inbox.selected?.message.id == "300")
    let archived = try #require(inbox.selected)
    try await waitUntil { inbox.body != nil }
    #expect(!inbox.canArchive && inbox.canMarkRead(archived))
    #expect(inbox.snapshot?.canTrash(archived) == true)
    inbox.change(.toggleRead, archived.id)
    try await waitUntil { !inbox.saving && inbox.selected?.message.unread == false }
    try await waitUntil { await !store.state("300").contains("UNREAD") }

    // Protected storage that becomes unreadable withdraws the open message with the list.
    await store.lock(true)
    _ = await worker.unreadInbox()
    try await waitUntil { inbox.selection == nil && inbox.body == nil }
    #expect(inbox.snapshot?.held.isEmpty == true)
    await store.lock(false)
    _ = await worker.unreadInbox()
    try await waitUntil { inbox.snapshot?.rows.count == listed.count }

    try await receive(
      .message(account: "account", connection: connection, epoch: "1", message: "missing"), "")
    #expect(scene.failure && inbox.selection == nil)
    try await receive(
      .message(account: "other", connection: connection, epoch: "1", message: "300"), "")
    #expect(scene.failure && inbox.selection == nil)
    // A listed message opened directly or by a later notification wins over a missing one.
    let newest = try #require(listed.first)
    try await supersede("absent") { inbox.select(newest.id) }
    #expect(inbox.selection == newest.id)
    try await supersede("absent") {
      scene.receive(
        .message(account: "account", connection: connection, epoch: "1", message: newest.id.message)
      )
    }
    #expect(inbox.selection == newest.id)
    #expect(inbox.snapshot?.rows.map(\.id) == listed.map(\.id))
    try await supersede("1") { scene.retire() }
    #expect(inbox.selection == nil)
  }

  // Go to Inbox can come before the first snapshot, when the notification has started no lookup.
  // From a composer, it waits for the composer to close.
  @Test(.hangLimit, arguments: [(false, false), (true, false), (true, true)]) @MainActor
  func navigationBeforeTheFirstSnapshotEndsANotification(
    superseded: Bool, composing: Bool
  ) async throws {
    let store = Gmail(count: 3)
    let worker = await store.worker()
    try await worker.refresh()
    let scene = MobileScene(
      connections: [
        InboxConnection(address: "a@example.org", worker: worker, readOnOpen: .immediately) {}
      ],
      drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog())
    let inbox = scene.inbox
    scene.receive(
      .message(
        account: "account", connection: store.scope.connection.id, epoch: "1", message: "2"))
    if composing {
      scene.open()
      try await waitUntil { !scene.opening }
      try #require(scene.composer).editor.mount()
    }
    if superseded { scene.navigate(.inbox) }
    #expect(scene.inbox === inbox && inbox.snapshot == nil && scene.revealTask == nil)
    let observing = Task { await inbox.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { inbox.snapshot != nil }
    scene.loaded()
    #expect(inbox.selection?.message == (superseded ? nil : "2"))
    #expect(!scene.failure && scene.revealTask == nil)
    if composing {
      try await waitUntil { scene.composer?.closed != false }
      scene.finishNavigation()
    }
    // A message the person opens is read, so the superseded one had its chance to be.
    if superseded { inbox.select(inbox.snapshot?.rows.first { $0.message.id == "1" }?.id) }
    let opened = superseded ? "1" : "2"
    try await waitUntil { await !store.state(opened).contains("UNREAD") }
    try await waitUntil { !inbox.saving && inbox.snapshot?.pending == 0 }
    #expect(await store.requests == 1)
    #expect(await store.state("2").contains("UNREAD") == superseded)
    #expect(inbox.selection?.message == opened && !scene.failure)
  }

  @Test @MainActor func targetedLinksResolveProfilesBeforeMailboxSelection() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let connections = ["default", "work"].map { profile in
      let owner = MailboxScope(
        account: "account", connection: .init(stringLiteral: profile), epoch: "1", generation: "g",
        profile: profile)
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
      return InboxConnection(
        address: profile + "@example.org", worker: MailboxWorker(mailbox: mailbox, profile: profile)
      ) {}
    }
    let scene = MobileScene(
      connections: connections, drafts: DraftRepository(DraftFixture()), outbox: nil,
      catalog: InterfaceCatalog())
    func link(_ parameters: String) throws {
      scene.failure = false
      scene.receive(.link(try #require(URL(string: "unwired-mail://message/132?" + parameters))))
    }
    try link("mailbox=work&profileId=work")
    #expect(scene.selection == connections[1].worker.scope && !scene.failure)
    try link("mailbox=work")
    #expect(scene.failure)
    try link("mailbox=default&profileId=default&profileId=default")
    #expect(scene.selection == connections[1].worker.scope && scene.failure)
    try link("mailbox=default")
    #expect(scene.selection == connections[0].worker.scope && !scene.failure)
  }

  @Test @MainActor func incomingLinkCannotChooseSenderOrSend() async throws {
    let sender = Draft.Sender(connection: "home", address: "me@example.org")
    let url = try #require(
      URL(
        string:
          "mailto:a+b@example.org?cc=c%40example.org&bcc=b%40example.org&from=other@example.org&subject=A%0AB&body=x%0Ay&send=1"
      ))
    let draft = try sender.message(link: url)
    #expect(
      draft.to.map(\.address) == ["a+b@example.org"] && draft.cc.map(\.address) == ["c@example.org"]
    )
    #expect(draft.bcc.map(\.address) == ["b@example.org"] && draft.from == sender.address)
    #expect(draft.subject == "A B" && draft.body.text == "x\ny" && draft.response == nil)
  }

  @Test(.hangLimit) @MainActor
  func assistanceStaysInTheOpenReader() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132", count: 2)
    let owner = MailboxScope(
      account: "account", connection: "home", epoch: "1", generation: "g", profile: "personal")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let fixture = AssistanceFixture()
    fixture.allowed = ["personal"]
    fixture.holdResponse = true
    let model = InboxModel(workers: [worker], assistance: fixture.settings)
    let session = try #require(model.assistance)
    let observing = Task { await model.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot != nil }
    model.select(model.snapshot?.rows.first { $0.message.id == "132" }?.id)
    try await waitUntil { model.body != nil }
    #expect(fixture.inputs.isEmpty)
    model.assist(message: "132")
    let old = session.task
    try await waitUntil { fixture.pending != nil }
    model.select(model.snapshot?.rows.first { $0.message.id == "m1" }?.id)
    #expect(session.state == .idle)
    try await waitUntil { model.body != nil }
    model.assist(message: "m1", translateTo: "de")
    await session.task?.value
    fixture.resume()
    await old?.value
    guard case .preview(let preview) = session.state else {
      Issue.record("Lost translation"); return
    }
    #expect(fixture.cancelled && preview.text == "Hallo")
    #expect(fixture.translations == ["Letter m1"] && model.body?.plainText == "Letter m1")
    #expect(await provider.requests == 0)
    model.select(nil)
    #expect(session.state == .idle)
  }

  @Test(arguments: MacInboxFixture.allCases)
  func macDesignInboxOpensWithMoveDestinations(_ fixture: MacInboxFixture) throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: file))
    let seed = try fixture.seed(trace: trace)
    let owner = MailboxOwner(fixture.scope, profile: fixture.rawValue)
    let inbox = try InboxState.decode(seed.document, owner: owner, graph: false)
    #expect(!inbox.messages.isEmpty)
    #expect(
      inbox.views?.map(\.label)
        == ["ARCHIVED", "SPAM", "TRASH"] + (fixture == .personal ? ["Label_1"] : []))
    if fixture == .personal {
      #expect(inbox.messages[1].id == "132" && inbox.messages[1].unread)
      #expect(inbox.messages[8].sender == "Revolut" && !inbox.messages[8].unread)
      #expect(inbox.messages.count { $0.unread } == 9)
    }
    let empty = try fixture.seed(trace: trace, empty: true)
    #expect(try InboxState.decode(empty.document, owner: owner, graph: false).messages.isEmpty)
    #expect(empty.bodies.isEmpty)
    #expect(
      inbox.labels?.map(\.name) == (fixture == .personal ? ["Receipts", "Travel"] : ["Family"]))
  }

  @Test func macPilotSeedsDraftsOnlyForThePopulatedDesignAccount() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: file))
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let empty = try MacInboxFixture.allCases.map {
      try $0.provider(trace: trace, directory: directory, empty: true).scope
    }
    let populated = MacInboxFixture.allCases.map(\.scope)
    #expect(Set(empty.map(\.account)).isDisjoint(with: populated.map(\.account)))
    #expect(MacInboxFixture.draftScopes(for: empty) == empty)
    #expect(!MacInboxFixture.seedsDrafts(for: empty))
    #expect(!MacInboxFixture.seedsDrafts(for: PerformanceInbox.allCases.map(\.scope)))
    #expect(!MacInboxFixture.seedsDrafts(for: [MacInboxFixture.personal.scope]))
    #expect(MacInboxFixture.seedsDrafts(for: populated))
  }

  @Test(.hangLimit) @MainActor
  func macArchiveDestinationFollowsOnlyTheSelectedConnection() async throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: file))
    let seed = try MacInboxFixture.personal.seed(trace: trace)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    var accounts = [InboxConnection]()
    var mailboxes = [Mailbox]()
    for name in ["one", "two"] {
      let url = directory.appending(path: name)
      try JSONEncoder().encode(Mailbox.File(revision: 0, document: seed.document)).write(to: url)
      let owner = scope(.init(stringLiteral: name))
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.ok])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
      mailboxes.append(mailbox)
      let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
      let subscription = try await worker.open(profile: "personal")
      let row = try #require(try await snapshot(subscription).rows.first { $0.message.id == "132" })
      _ = try await worker.archive(row, in: subscription)
      try await worker.reconnect()
      await worker.close(subscription)
      accounts.append(InboxConnection(address: name, worker: worker) {})
    }

    let inbox = try #require(MacInbox(profile: "personal", connections: accounts))
    #expect(!inbox.allows(.goToArchive))
    let watch = Task { await inbox.observe() }
    defer { watch.cancel() }
    try await waitUntil { inbox.model.snapshot != nil }
    let id = try #require(
      inbox.model.snapshot?.rows.first { $0.id.thread.scope.connection.id == "two" }?.id)
    inbox.model.select(id)
    #expect(inbox.canMoveToArchive && inbox.allows(.moveTo))
    #expect(inbox.receivingAddress == "two")
    inbox.run(.goToArchive)
    #expect(inbox.showingArchive && inbox.selectedID == nil)
    let archive = Task { await inbox.observe() }
    defer { archive.cancel() }
    // Opening the Archive reads it from the provider, whose history reports 132 again.
    try await waitUntil {
      let saved = try await mailboxes[1].read()
      return saved.document?.contains("synchronizedAt") == true
        && inbox.model.snapshot?.coverage.first?.revision == saved.revision.number
    }
    let rows = try #require(inbox.model.snapshot?.rows)
    #expect(rows.map(\.message.id) == ["132"])
    let archived = try #require(rows.first?.id)
    #expect(archived.thread.scope.connection.id == "two")
    inbox.model.select(archived)
    #expect(!inbox.canMoveToArchive && !inbox.allows(.moveTo))
    let place = try #require(inbox.place)
    #expect(place.view.mailbox == "two" && place.view.folder == "ARCHIVED")
    let restored = try #require(
      MacInbox(profile: "personal", connections: accounts, restoring: place))
    let reopened = Task { await restored.observe() }
    defer { reopened.cancel() }
    try await waitUntil { restored.model.snapshot != nil }
    #expect(restored.showingArchive && restored.selectedID == archived)
    restored.choose(accounts[1].id)
    #expect(!restored.showingArchive)
  }

  // A label counts its saved view, as the React Native sidebar does: mail outside the Inbox too.
  @Test func designTravelCountsItsSavedView() async throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: file))
    let seed = try MacInboxFixture.personal.seed(trace: trace)
    var document = try #require(
      try JSONSerialization.jsonObject(with: Data(seed.document.utf8)) as? [String: Any])
    var views = try #require(document["views"] as? [[String: Any]])
    var travel = try #require(views.last)
    var messages = try #require(travel["messages"] as? [[String: Any]])
    var filed = try #require(messages.first)
    filed["id"] = "filed"
    filed["threadId"] = "filed"
    filed["unread"] = true
    filed["labels"] = ["Label_1", "UNREAD"]
    messages.append(filed)
    travel["messages"] = messages
    views[views.count - 1] = travel
    document["views"] = views
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let text = String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
    try JSONEncoder().encode(Mailbox.File(revision: 0, document: text)).write(to: url)
    let owner = scope("one")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.ok])
    let worker = MailboxWorker(
      mailbox: Mailbox(scope: owner, provider: provider, url: url), profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    #expect(try await snapshot(inbox).coverage.unread == ["INBOX": 9, "Label_1": 3])
    await worker.close(inbox)
  }

  @Test(.hangLimit) @MainActor
  func macSidebarCountsInboxesAndRestoresAFavoritesView() async throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: file))
    let seed = try MacInboxFixture.personal.seed(trace: trace)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    var accounts = [InboxConnection]()
    for name in ["one", "two"] {
      let url = directory.appending(path: name)
      try JSONEncoder().encode(Mailbox.File(revision: 0, document: seed.document)).write(to: url)
      let owner = scope(.init(stringLiteral: name))
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.ok])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
      // The scripted provider answers no listing, so the seeded views stand in, as in the pilot.
      let worker = MailboxWorker(
        mailbox: mailbox, profile: "personal", readsOpenedViews: false)
      if name == "two" {
        let subscription = try await worker.open(profile: "personal")
        let row = try #require(
          try await snapshot(subscription).rows.first { $0.message.id == "132" })
        _ = try await worker.archive(row, in: subscription)
        await worker.close(subscription)
      }
      try await worker.reconnect()
      accounts.append(InboxConnection(address: name, worker: worker) {})
    }

    let inbox = try #require(MacInbox(profile: "personal", connections: accounts))
    let watch = Task { await inbox.observe() }
    try await waitUntil { inbox.model.snapshot != nil }
    watch.cancel()
    let rows = try #require(inbox.model.snapshot?.rows)
    func unread(_ name: MailboxScope.Connection.ID, _ label: String) -> Int {
      rows.count {
        $0.id.thread.scope.connection.id == name && $0.message.unread
          && $0.message.labels.contains(label)
      }
    }
    for name: MailboxScope.Connection.ID in ["one", "two"] {
      // Travel counts its saved view, as the React Native sidebar does; Receipts has none.
      // Its two unread may include 132, Ana's message, which the provider reports read.
      #expect(unread(name, "Label_1") > 0)
      #expect(
        inbox.unread[name] == ["INBOX": unread(name, "INBOX"), "Label_1": unread(name, "Label_1")])
      #expect(inbox.folders[name]?.map(\.name) == ["Receipts", "Travel"])
    }

    // Archive is a Favorites view over every mailbox: only the second archived 132.
    inbox.go(.unified(.archive))
    // This window has no catalog directory, so its title is the catalog key.
    #expect(inbox.title == "mailboxes.archive" && inbox.selectedID == nil)
    let archive = Task { await inbox.observe() }
    defer { archive.cancel() }
    try await waitUntil { inbox.place != nil }
    let archived = try #require(inbox.model.snapshot?.rows.first { $0.message.id == "132" }?.id)
    #expect(archived.thread.scope.connection.id == "two")
    inbox.model.select(archived)
    // Any view's list keeps the counts its mailboxes' saved mail gives.
    #expect(
      inbox.unread["two"] == ["INBOX": unread("two", "INBOX"), "Label_1": unread("two", "Label_1")])
    let place = try #require(inbox.place)
    #expect(place.view.mailbox == nil && place.view.unified == "ARCHIVE")
    // The React Native client restores the message from the folder it was listed in.
    #expect(place.selected?.folder == "ARCHIVED")

    let restored = try #require(
      MacInbox(profile: "personal", connections: accounts, restoring: place))
    #expect(restored.destination == .unified(.archive))
    let reopened = Task { await restored.observe() }
    defer { reopened.cancel() }
    try await waitUntil { restored.selectedID != nil }
    #expect(restored.selectedID == archived)
    // A window that never showed an Inbox still has every listed mailbox's counts.
    #expect(restored.unread["one"]?["INBOX"] != nil && restored.unread["two"]?["Label_1"] != nil)
    restored.run(.allInboxes)
    #expect(restored.destination == .allInboxes && restored.selectedID == nil)

    // The React Native client names the selection's own folder in a Unified Mailbox.
    func written(_ view: String) throws -> MacPlace {
      let json = """
        {"profile":"personal","view":\(view),
         "selected":{"mailbox":"two","id":"132","folder":"ARCHIVED"}}
        """
      return try JSONDecoder().decode(MacPlace.self, from: Data(json.utf8))
    }
    let shared = try #require(
      MacInbox(
        profile: "personal", connections: accounts,
        restoring: try written(#"{"unified":"ARCHIVE"}"#)
      ))
    let sharedWatch = Task { await shared.observe() }
    defer { sharedWatch.cancel() }
    try await waitUntil { shared.selectedID != nil }
    #expect(shared.selectedID == archived)
    // A view this window cannot show opens All Inboxes without the selection.
    let unknown = try #require(
      MacInbox(
        profile: "personal", connections: accounts, restoring: try written(#"{"unified":"OTHER"}"#)
      ))
    let unknownWatch = Task { await unknown.observe() }
    defer { unknownWatch.cancel() }
    try await waitUntil { unknown.place != nil }
    #expect(unknown.destination == .allInboxes && unknown.place?.selected == nil)
    // A label the provider removed shows, and is saved as, its mailbox's Inbox.
    let removed = try #require(
      MacInbox(
        profile: "personal", connections: accounts,
        restoring: try written(#"{"mailbox":"one","folder":"Label_Removed"}"#)))
    let one = try #require(accounts[0].id)
    #expect(removed.destination == .mailbox(one, folder: "Label_Removed"))
    let removedWatch = Task { await removed.observe() }
    defer { removedWatch.cancel() }
    try await waitUntil { removed.place != nil }
    #expect(removed.destination == .mailbox(one, folder: nil) && removed.place?.view.folder == nil)

    // The Outbox opens an invitation from any view: one that has left the Inbox, then a listed one.
    let outgoing = Outgoing(
      profile: "personal", outbox: DeliveryFixture().reopen(), catalog: InterfaceCatalog()
    ) { _ in }
    let window = try #require(
      MacInbox(profile: "personal", connections: accounts, outgoing: outgoing))
    var missed = 0
    window.openFailed = { missed += 1 }
    func response(_ connection: String, epoch: String) -> OutboxEntry {
      let draft = Draft(connection: .init(stringLiteral: connection), from: "", updatedAt: 0)
      return OutboxEntry(
        id: draft.id, draft: draft, message: .init(segments: [], size: 0, threadId: nil),
        sendAt: 0, epoch: epoch, state: .failed)
    }
    let first = try #require(rows.first { $0.id.thread.scope == one }?.id)
    for (connection, message) in [("two", "132"), ("one", first.message)] {
      let before = Task { await window.observe() }
      defer { before.cancel() }
      try await waitUntil { window.model.snapshot != nil }
      window.search("plan")
      window.openOutbox()
      #expect(outgoing.folder == .outbox && window.query.isEmpty)
      // The same connection held another mailbox before.
      outgoing.openInvitation(response(connection, epoch: "old"), message)
      #expect(outgoing.folder == .outbox && missed == 1)
      missed = 0
      outgoing.openInvitation(response(connection, epoch: "1"), message)
      #expect(outgoing.folder == nil)
      let after = Task { await window.observe() }
      defer { after.cancel() }
      try await waitUntil { window.selectedID != nil }
      #expect(window.selectedID?.message == message)
      #expect(window.selectedID?.thread.scope.connection.id.rawValue == connection)
      #expect(missed == 0)
    }

    // A restored Pins window whose Pins cannot be read offers Try Again.
    let vault = PinsVault(account: try #require(accounts.first?.workers.first).scope.account)
    let pinsWindow = try #require(
      MacInbox(
        profile: "personal", connections: accounts, restoring: try written(#"{"pins":true}"#)))
    pinsWindow.collections = MailCollections(
      vault, profile: "personal", workers: accounts.flatMap(\.workers))
    await pinsWindow.observe()
    #expect(pinsWindow.destination == .pins && pinsWindow.model.unavailable)
    vault.fails = false
    let retry = Task { await pinsWindow.observe() }
    defer { retry.cancel() }
    try await waitUntil { pinsWindow.model.snapshot != nil }
    #expect(pinsWindow.model.snapshot?.rows.isEmpty == true)
  }

  // The first invitation stays open behind the Outbox while the second is looked up.
  @Test(.hangLimit) @MainActor func outboxOpensOneUnlistedInvitationAfterAnother() async throws {
    let vault = DeliveryFixture()
    let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let outgoing = Outgoing(
      profile: "personal", outbox: vault.reopen(), catalog: InterfaceCatalog()
    ) { _ in }
    let window = try #require(
      MacInbox(
        profile: "personal",
        connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
        outgoing: outgoing))
    var missed = 0
    window.openFailed = { missed += 1 }
    window.choose(worker.scope)
    let observing = Task { await window.observe() }
    defer { observing.cancel() }
    try await waitUntil { window.model.snapshot != nil }
    let draft = Draft(connection: worker.scope.connection.id, from: "", updatedAt: 0)
    let response = OutboxEntry(
      id: draft.id, draft: draft, message: .init(segments: [], size: 0, threadId: nil),
      sendAt: 0, epoch: "original", state: .failed)
    for message in ["7.3.Filed", "9.3.Saved", "7.3.Filed"] {
      window.openOutbox()
      outgoing.openInvitation(response, message)
      try await waitUntil { window.selectedID?.message == message }
      #expect(outgoing.folder == nil && missed == 0)
    }
  }

  @Test func macPilotMoveAndUndoStayOnTheSelectedConnectionAcrossRelaunch() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: file))
    let fixture = MacInboxFixture.personal
    let seed = try fixture.seed(trace: trace)
    let cached = try JSONDecoder().decode(
      CachedBody.self, from: Data(try #require(seed.bodies["132"]).utf8))
    #expect(cached.headers?.correspondence?["to"]?.contains(fixture.address) == true)
    let provider = try fixture.provider(trace: trace, directory: directory)
    let id = GmailMessageID(scope: fixture.scope, id: "132", threadId: "original")
    let moved = try await provider.request(.modify(id, add: ["Label_1"], remove: ["INBOX"]))
    #expect(
      moved.body.contains("UNREAD") && moved.body.contains("Label_1")
        && !moved.body.contains("INBOX"))
    let work = try MacInboxFixture.work.provider(trace: trace, directory: directory)
    await #expect(throws: MailboxFailure.invalidated) { try await work.request(.metadata(id)) }
    let reopened = try fixture.provider(trace: trace, directory: directory)
    #expect(try await reopened.request(.metadata(id)).body.contains("Label_1"))
    let undone = try await reopened.request(.modify(id, add: ["INBOX"], remove: ["Label_1"]))
    #expect(
      undone.body.contains("UNREAD") && undone.body.contains("INBOX")
        && !undone.body.contains("Label_1"))
  }

  @Test func signedTraceKeepsUnreadThroughLostRepliesAndRestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let fixture = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: fixture))
    let scenario = try #require(trace.cases.first { $0.connection == "undo" })
    let provider = try trace.provider(for: scenario, directory: directory)
    let target = GmailMessageID(scope: provider.scope, id: "132", threadId: "original")
    // A failed write must not consume a lost reply or publish the Archive to Refresh.
    await #expect(throws: MailboxFailure.unavailable) {
      try await provider.request(.modify(target, add: [], remove: ["INBOX"]))
    }
    #expect(try await provider.request(.metadata(target)).body.contains("INBOX"))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    await #expect(throws: MailboxFailure.unavailable) {
      try await provider.request(.modify(target, add: [], remove: ["INBOX"]))
    }
    await #expect(throws: MailboxFailure.unavailable) {
      try await provider.request(.modify(target, add: ["INBOX"], remove: []))
    }
    let reopened = try trace.provider(for: scenario, directory: directory)
    let id = GmailMessageID(scope: reopened.scope, id: "132", threadId: "original")
    let reply = try await reopened.request(.metadata(id))
    #expect(reply.body.contains("UNREAD"))
  }

  @Test(.hangLimit) func archiveAcrossRestart() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../..").standardizedFileURL
    let fixture = root.appending(path: "native/mail-client/Tests/Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(Trace.self, from: Data(contentsOf: fixture))
    try #require(trace.version == 1)
    let baseline = try await maintained(in: root)
    var replay: [Observation] = []
    var recoveredOfflineArchive = false
    var reconciledLostUndo = false
    var pendingRestart: (connection: MailboxScope.Connection.ID, state: Observation)?

    for scenario in trace.cases {
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: url) }
      try seed(url, target: trace.target, count: trace.messages)
      let owner = scope(scenario.connection, account: trace.account)
      let provider = ArchiveTranscript(
        scope: owner, target: trace.target, replies: scenario.replies)
      var mailbox = Mailbox(scope: owner, provider: provider, url: url)
      let clock = Mutex(trace.start)
      func worker(_ mailbox: Mailbox) -> MailboxWorker {
        MailboxWorker(mailbox: mailbox, profile: "personal", now: { clock.withLock { $0 } })
      }
      var engine = worker(mailbox)
      var inbox = try await engine.open(profile: "personal")
      var undo: MailboxWorker.Undo?
      for step in scenario.steps {
        let expected = try #require(trace.expected[step.expect])
        switch step.command {
        case .archive:
          let row = try #require(
            try await snapshot(inbox).rows.first { $0.message.id == trace.target })
          undo = try await engine.archive(row, in: inbox)
        case .undo:
          try await engine.undo(try #require(undo), in: inbox)
        case .restart:
          await engine.close(inbox)
          mailbox = Mailbox(scope: owner, provider: provider, url: url)
          await mailbox.offline(true)
          engine = worker(mailbox)
          inbox = try await engine.open(profile: "personal")
        case .reconnect:
          await mailbox.offline(false)
        }
        do { try await engine.reconnect() } catch MailboxFailure.unavailable
          where !expected.pending.isEmpty
        {}
        let visible = try await snapshot(inbox)
        let saved = try await mailbox.read()
        let bytes = Data(try #require(saved.document).utf8)
        let document = try JSONDecoder().decode(Saved.self, from: bytes)
        let pending = document.pending ?? []
        #expect(pending.allSatisfy { $0.message.id == trace.target })
        #expect(visible.revision == saved.revision)
        #expect(visible.pending == pending.count)
        #expect(visible.cacheOnly == (step.command == .restart))
        let actual = await Observation(
          visible: visible.rows.contains { $0.message.id == trace.target },
          stored: document.messages.contains { $0.id == trace.target }, provider: provider.inInbox,
          pending: pending.map { .init(action: $0.action.kind, at: $0.attempts.last?.at) },
          revision: saved.revision.number, requests: provider.requests, effects: provider.effects)
        #expect(actual == expected, "\(scenario.connection) \(step.command)")
        // Both engines can agree on a shortened trace that never reopens pending work.
        if step.command == .reconnect, let (connection, before) = pendingRestart,
          connection == scenario.connection,
          actual.pending.isEmpty, actual.stored == before.visible, actual.provider == actual.stored
        {
          let reply = try #require(scenario.replies.prefix(before.requests).last)
          if reply == .offline && !before.visible && actual.effects == before.effects + 1 {
            recoveredOfflineArchive = true
          }
          if reply == .lost && before.visible && actual.requests == before.requests {
            reconciledLostUndo = true
          }
        }
        pendingRestart =
          step.command == .restart && !actual.pending.isEmpty ? (scenario.connection, actual) : nil
        replay.append(actual)
        clock.withLock { $0 += 1000 }
      }
      #expect(await provider.requests == scenario.replies.count)
    }

    #expect(recoveredOfflineArchive)
    #expect(reconciledLostUndo)
    #expect(replay == baseline)
    let last = try #require(replay.indices.last)
    replay[last].effects += 1
    #expect(replay != baseline)
  }

  @Test func pageLosesToIntakeAndWindowSwitchDoesNotCancelArchive() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let owner = scope("race")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.ok])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let first = try await worker.open(profile: "personal")
    let second = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(first).rows.first)
    await mailbox.duringHistory {
      _ = try await worker.archive(row, in: first)
      await worker.close(first)
    }
    try await worker.refresh()
    let pending = try await snapshot(second)
    #expect(pending.rows.isEmpty && pending.pending == 1 && pending.revision.number == 2)
    await #expect(throws: MailboxFailure.invalidated) { try await worker.open(profile: "work") }
    await #expect(throws: MailboxFailure.invalidated) { try await worker.archive(row, in: second) }
    await worker.close(second)
    // Let another page win the settlement CAS after the mutation took effect.
    await mailbox.racePage(at: 3)
    async let wake: Void = worker.reconnect()
    async let online: Void = worker.reconnect()
    _ = try await (wake, online)
    let saved = try await mailbox.read()
    #expect(saved.revision.number == 5)
    #expect(saved.document?.contains(#""historyId":"3""#) == true)
    #expect(await provider.requests == 1)
    #expect(await provider.effects == 1)
  }

  @Test func recreatedTargetAndReplacementOwnersCannotConsumePendingWork() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let original = scope("original")
    let provider = ArchiveTranscript(scope: original, target: "132", replies: [.ok])
    let mailbox = Mailbox(scope: original, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let first = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(first).rows.first)
    _ = try await worker.archive(row, in: first)
    let queued = try Data(contentsOf: url)
    await mailbox.invalidate()
    await #expect(throws: MailboxFailure.invalidated) { try await worker.reconnect() }
    for (replacement, profile) in [
      (scope("original", account: "other"), "personal"), (scope("other"), "personal"),
      (scope("original", epoch: "2"), "personal"), (scope("original"), "work"),
    ] {
      let other = ArchiveTranscript(scope: replacement, target: "132", replies: [.ok])
      let replaced = Mailbox(scope: replacement, provider: other, url: url)
      let stale = MailboxWorker(mailbox: replaced, profile: profile)
      await #expect(throws: MailboxFailure.invalidated) { try await stale.reconnect() }
      #expect(await other.requests == 0)
    }
    let fresh = scope("original")
    let gmail = ArchiveTranscript(scope: fresh, target: "132", replies: [.ok])
    let reopened = Mailbox(scope: fresh, provider: gmail, url: url)
    let restarted = MailboxWorker(mailbox: reopened, profile: "personal")
    await gmail.recreate()
    await #expect(throws: MailboxFailure.invalidated) { try await restarted.reconnect() }
    #expect(await gmail.requests == 0)
    #expect(try Data(contentsOf: url) == queued)

    let racing = ArchiveTranscript(scope: fresh, target: "132", replies: [.ok])
    let pending = Mailbox(scope: fresh, provider: racing, url: url)
    await pending.replaceBeforeWrite()
    await #expect(throws: MailboxFailure.invalidated) {
      try await MailboxWorker(mailbox: pending, profile: "personal").reconnect()
    }
    #expect(await racing.effects == 0)

    // A restart renews the vault generation without changing the persistent epoch.
    let renewed = scope("original")
    let available = ArchiveTranscript(scope: renewed, target: "132", replies: [.ok])
    let valid = Mailbox(scope: renewed, provider: available, url: url)
    try await MailboxWorker(mailbox: valid, profile: "personal").reconnect()
    #expect(await available.effects == 1)
  }

  @Test func lateCacheReadCannotReverseReconnect() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let owner = scope("late")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    await mailbox.offline(true)
    let first = try await worker.open(profile: "personal")
    #expect(try await snapshot(first).cacheOnly)
    await mailbox.reconnectBeforeReturningCache(worker)
    let second = try await worker.open(profile: "personal")
    #expect(try await !snapshot(first).cacheOnly)
    #expect(try await !snapshot(second).cacheOnly)
    await mailbox.offline(true)
    try await worker.reconnect()
    #expect(try await snapshot(first).cacheOnly)
  }

  @Test(arguments: [1, 2], [false, true])
  func pendingUndoKeepsTheRefreshedInboxRow(pairs: Int, lostReply: Bool) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132")
    let owner = scope("pendingUndo")
    let provider = ArchiveTranscript(
      scope: owner, target: "132", replies: [lostReply ? .lost : .ok, .offline])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    for pair in 1...pairs {
      let row = try #require(try await snapshot(inbox).rows.first)
      let receipt = try await worker.archive(row, in: inbox)
      if pair == pairs { try await worker.refresh() }
      try await worker.undo(receipt, in: inbox)
    }
    let queued = try await snapshot(inbox)
    #expect(queued.pending == pairs * 2)
    #expect(queued.rows.first?.message.unread == true)

    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    if lostReply {
      try await worker.refresh()
      #expect(try await snapshot(inbox).rows.first?.message.unread == true)
      await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    }
    let retry = try await snapshot(inbox)
    #expect(retry.pending == queued.pending - 1)
    #expect(retry.rows.first?.message.labels == ["INBOX", "UNREAD"])
  }

  enum Labels: CaseIterable { case intake, reply, settlement }

  @Test(arguments: Labels.allCases)
  func undoUsesLatestReadStateAfterArchive(source: Labels) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try seed(url, target: "132", initiallyUnread: source == .settlement)
    let owner = scope("labels")
    let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.ok, .ok])
    let mailbox = Mailbox(scope: owner, provider: provider, url: url)
    let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    if source == .intake { await mailbox.racePage(at: 0) }
    let receipt = try await worker.archive(row, in: inbox)
    let pending = try #require(try await mailbox.read().document)
    let saved = try JSONDecoder().decode(Saved.self, from: Data(pending.utf8))
    #expect(saved.pending?.first?.message.unread == (source != .reply))
    try await worker.reconnect()
    try await worker.undo(receipt, in: inbox)
    if source == .reply { await mailbox.markUnreadAndStarred() }
    if source == .settlement { await mailbox.racePage(at: 5) }
    try await worker.reconnect()
    let result = try await snapshot(inbox)
    let restored = try #require(result.rows.first)
    let labels =
      switch source {
      case .intake: ["INBOX"]
      case .reply: ["INBOX", "UNREAD", "STARRED"]
      case .settlement: ["INBOX", "UNREAD"]
      }
    #expect(result.pending == 0)
    #expect(restored.message.labels == labels)
    #expect(restored.message.unread == (source != .intake))
    #expect(await provider.effects == 2)
  }
#endif
