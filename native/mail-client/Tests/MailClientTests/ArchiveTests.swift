#if os(macOS)
  import Foundation
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import MailScenarios
  import Synchronization
  import Testing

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
      let connection: String
      let replies: [ArchiveTranscript.Reply]
      let steps: [Step]
    }

    let version, messages: Int
    let account, target: String
    let start: Int64
    let cases: [Scenario]
    let expected: [String: Observation]
  }

  private func maintained(in root: URL) throws -> [Observation] {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL = root
    process.arguments = ["node", "packages/mail-core/scripts/replay-archive.ts"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return try JSONDecoder().decode([Observation].self, from: data)
  }

  // Synthetic messages only. Reopen the file (including the revision) on every read.
  private actor Mailbox: CachedBodyStore, GmailTransport {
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

    func body(id: String, readOnly: Bool) -> String? {
      #"{"version":2,"id":"\#(id)","html":"<p onclick='hidden()'>Letter \#(id)</p>"}"#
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
          page = latest.replacingOccurrences(
            of: #""messages":[]"#, with: #""messages":[\#(unread(message("132")))]"#)
        } else {
          page = latest.replacingOccurrences(of: #""historyId":"2""#, with: #""historyId":"3""#)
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
      case .metadata(let id) where id.threadId.isEmpty:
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
        body: reply.body.replacingOccurrences(
          of: #"["INBOX"]"#, with: #"["INBOX","UNREAD","STARRED"]"#))
    }
  }

  private func unread(_ document: String) -> String {
    document.replacingOccurrences(of: #""unread":false"#, with: #""unread":true"#)
      .replacingOccurrences(of: #"["INBOX"]"#, with: #"["INBOX","UNREAD"]"#)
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

  private func scope(_ connection: String, account: String = "test", epoch: String = "1")
    -> MailboxScope
  {
    MailboxScope(
      account: account, connection: connection, epoch: epoch, generation: UUID().uuidString)
  }

  private func snapshot(_ inbox: MailboxWorker.Inbox) async throws -> MailboxWorker.Snapshot {
    var iterator = inbox.snapshots.makeAsyncIterator()
    return try #require(await iterator.next())
  }

  @Test(.timeLimit(.minutes(1))) @MainActor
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
    while first.snapshot == nil || second.snapshot == nil {
      try await Task.sleep(for: .milliseconds(5))
    }
    first.select(first.snapshot?.rows.first { $0.message.id == "132" }?.id)
    second.select(second.snapshot?.rows.first { $0.message.id == "m1" }?.id)
    while first.body == nil || second.body == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(first.body?.plainText == "Letter 132")
    #expect(second.body?.rich?.document.contains("Letter m1") == true)
    #expect(second.body?.rich?.document.contains("hidden") == false)
    let observing = try await worker.open(profile: "personal")
    let stale = try #require(try await snapshot(observing).rows.first { $0.message.id == "132" })
    first.archive()
    while first.saving || first.snapshot?.pending != 1 || second.snapshot?.pending != 1 {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(first.selection == nil && first.body == nil)
    #expect(second.selection?.message == "m1" && !second.canUndo)
    #expect(second.snapshot?.rows.map(\.message.id) == ["m1"])
    second.select(nil)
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
    try await worker.reconnect()
    #expect(await provider.effects == 1)
  }

  @Test(.timeLimit(.minutes(1))) @MainActor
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
    while model.snapshot == nil { try await Task.sleep(for: .milliseconds(5)) }
    model.select(model.snapshot?.rows.first { $0.message.id == "132" }?.id)
    while model.body == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(fixture.inputs.isEmpty)
    model.assist(message: "132")
    let old = session.task
    while fixture.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
    model.select(model.snapshot?.rows.first { $0.message.id == "m1" }?.id)
    #expect(session.state == .idle)
    while model.body == nil { try await Task.sleep(for: .milliseconds(5)) }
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
    #expect(inbox.views?.map(\.label) == ["ARCHIVED"])
    if fixture == .personal {
      #expect(inbox.messages[1].id == "132" && inbox.messages[1].unread)
      #expect(inbox.messages[8].sender == "Revolut" && !inbox.messages[8].unread)
      #expect(inbox.messages.count { $0.unread } == 12)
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

  @Test(.timeLimit(.minutes(1))) @MainActor
  func macArchiveDestinationFollowsOnlyTheSelectedConnection() async throws {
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
      let owner = scope(name)
      let provider = ArchiveTranscript(scope: owner, target: "132", replies: [.ok])
      let mailbox = Mailbox(scope: owner, provider: provider, url: url)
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
    while inbox.model.snapshot == nil { try await Task.sleep(for: .milliseconds(5)) }
    let id = try #require(
      inbox.model.snapshot?.rows.first { $0.id.thread.scope.connection.id == "two" }?.id)
    inbox.model.select(id)
    #expect(inbox.canMoveToArchive && inbox.allows(.moveTo))
    #expect(inbox.receivingAddress == "two")
    inbox.run(.goToArchive)
    #expect(inbox.showingArchive && inbox.selectedID == nil)
    let archive = Task { await inbox.observe() }
    defer { archive.cancel() }
    while inbox.place == nil { try await Task.sleep(for: .milliseconds(5)) }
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
    while restored.model.snapshot == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(restored.showingArchive && restored.selectedID == archived)
    restored.choose(2)
    #expect(!restored.showingArchive)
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
    #expect(cached.headers?.responseFields["to"]?.contains(fixture.address) == true)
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

  @Test func archiveAcrossRestart() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../..").standardizedFileURL
    let fixture = root.appending(path: "native/mail-client/Tests/Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(Trace.self, from: Data(contentsOf: fixture))
    try #require(trace.version == 1)
    let baseline = try maintained(in: root)
    var replay: [Observation] = []
    var recoveredOfflineArchive = false
    var reconciledLostUndo = false
    var pendingRestart: (connection: String, state: Observation)?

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
