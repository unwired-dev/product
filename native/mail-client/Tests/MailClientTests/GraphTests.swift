#if os(macOS)
  import Foundation
  import MailDomain
  import MailEngine
  import Synchronization
  import Testing

  // Keep the maintained Graph fixture alive across worker restarts. Only
  // storage is substituted here. The hosted suite exercises the vault.
  private actor Outlook: GraphTransport, GmailHistoryStore {
    let scope = MailboxScope(account: "test", connection: UUID().uuidString, epoch: "1", generation: "1")
    let isMicrosoft = true
    let provider = Process()
    let input = Pipe(), output = Pipe()
    private var revision = 0
    private var document: String?
    private var segments = [String: String]()
    private var beforeCommit: (@Sendable () async throws -> Void)?
    private var beforeSearch: (@Sendable () async throws -> Void)?
    private(set) var writes = 0
    private(set) var bytes: Data?

    init(messages: Int = 4, pageSize: Int = 2) throws {
      provider.executableURL = URL(filePath: "/usr/bin/env")
      provider.currentDirectoryURL = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../packages/mail-core").standardizedFileURL
      provider.arguments = ["node", "--input-type=module", "-e", """
        import {createInterface} from 'node:readline'
        import {Effect} from 'effect'
        import {decodeDocument} from './src/mailbox-document.ts'
        import {createSyntheticGraph} from './src/testing/graph-mailbox.ts'
        const graph = createSyntheticGraph({messages: \(messages), pageSize: \(pageSize), inboxName: 'Posteingang'})
        graph.withoutFolder('junkemail')
        graph.createFolder('Travel', graph.createFolder('Work'))
        const item = graph.deliver({subject:'Itinerary', categories:['Work'],
          attachments:[{name:'plan.pdf', contentType:'application/pdf', bytes:[1,2,3]}]})
        let refuseFiles = false
        let deliverAfterDelta = false
        for await (const line of createInterface({input:process.stdin})) {
          const {url,change,command,document} = JSON.parse(line)
          try {
            if (document) await Effect.runPromise(decodeDocument(document))
            if (command === 'expire') {graph.expireDelta(); graph.deliver({subject:'Arrival'})}
            if (command === 'move') graph.move(item,'archive')
            if (command === 'categorize') graph.categorize(item,['Work','Elsewhere'])
            if (command === 'lost') graph.failModify({lost:true})
            if (command === 'denied') graph.failModify({status:403})
            if (command === 'read') graph.markRead(item)
            if (command === 'refill') {graph.remove(item); deliverAfterDelta = true}
            if (command === 'denyFiles') refuseFiles = true
            if (refuseFiles && url?.includes('/attachments?')) {
              refuseFiles = false
              console.log(JSON.stringify({status:403,body:''}))
              continue
            }
            const result = url ? await graph.native.graphRequest(url,{})
              : change ? await graph.native.graphModify(change,{}) : {status:200,body:''}
            if (deliverAfterDelta && url?.includes('$deltatoken')) {
              deliverAfterDelta = false
              graph.deliver({subject:'New arrival'})
              graph.deliver({subject:'Already read', isRead:true})
            }
            console.log(JSON.stringify(result))
          } catch (error) {
            if (document) console.error(error)
            console.log(JSON.stringify({status:503,body:''}))
          }
        }
        """]
      provider.standardInput = input
      provider.standardOutput = output
      try provider.run()
    }

    func close() {
      try? input.fileHandleForWriting.close()
      provider.waitUntilExit()
    }

    private func send(_ value: [String: Any]) throws(MailboxFailure) -> GmailReply {
      do {
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: value) + Data([10]))
        var data = Data()
        while data.last != 10 {
          let next = output.fileHandleForReading.availableData
          guard !next.isEmpty else { throw MailboxFailure.unavailable }
          data.append(next)
        }
        struct Reply: Decodable { let status: Int; let body: String }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return .init(status: reply.status, body: reply.body)
      } catch { throw .unavailable }
    }

    func command(_ name: String) throws {
      #expect(try send(["command": name, "document": document ?? ""]).status == 200)
    }

    func raceCommit(_ work: @escaping @Sendable () async throws -> Void) { beforeCommit = work }
    func raceSearch(_ work: @escaping @Sendable () async throws -> Void) { beforeSearch = work }

    func graph(_ request: GraphRequest) async throws(MailboxFailure) -> GmailReply {
      let change: [String: Any]
      switch request {
      case .read(let url):
        let reply = try send(["url": url])
        if url.contains("$search"), let race = beforeSearch {
          beforeSearch = nil
          do { try await race() } catch { throw .unavailable }
        }
        return reply
      case .categories(let id, let names): change = ["message": id, "categories": names]
      case .move(let id, let folder): change = ["message": id, "folder": folder]
      case .readState(let id, let read): change = ["message": id, "read": read]
      default: throw .unavailable
      }
      writes += 1
      return try send(["change": change])
    }

    func read() -> MailboxDocument {
      .init(revision: .init(scope: scope, number: revision), document: document, cacheOnly: false)
    }

    func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure) -> MailboxRevision {
      if let race = beforeCommit {
        beforeCommit = nil
        do { try await race() } catch { throw .unavailable }
      }
      guard read().revision == expectedRevision else { throw .conflict }
      self.document = document
      revision += 1
      return read().revision
    }

    func segment(_ name: String) throws(MailboxFailure) -> String {
      guard let file = segments[name] else { throw .unavailable }
      return file
    }

    func commit(document: String, expectedRevision: MailboxRevision, segments files: [String: String],
      keep: Set<String>) async throws(MailboxFailure) -> MailboxRevision
    {
      let revision = try await commit(document: document, expectedRevision: expectedRevision)
      segments.merge(files) { _, latest in latest }
      segments = segments.filter { keep.contains($0.key) }
      return revision
    }

    func save(name: String, bytes: Data, protecting: Set<String>) -> String {
      self.bytes = bytes
      return name
    }

    func discard(_ file: String) { bytes = nil }
  }

  private func snapshot(_ inbox: MailboxWorker.Inbox) async throws -> MailboxWorker.Snapshot {
    var stream = inbox.snapshots.makeAsyncIterator()
    return try #require(await stream.next())
  }

  @Test(.timeLimit(.minutes(1))) func graphDeltaExpiryAndStalePages() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh()
    let initial = try await snapshot(inbox)
    #expect(initial.rows.count == 5)
    #expect(initial.complete && initial.downloaded == 5)
    #expect(initial.labels.contains { $0.path == ["Work", "Travel"] })
    #expect(!initial.graphRoles.contains("SPAM"))
    let first = try #require(initial.rows.first)
    await #expect(throws: MailboxFailure.unavailable) { try await worker.organize(.spam, first, in: inbox) }
    try await store.command("expire")
    let next = MailboxWorker(mailbox: store, profile: "personal")
    let second = try await next.open(profile: "personal")
    try await next.refresh()
    let resumed = try await snapshot(second)
    #expect(resumed.complete && resumed.downloaded == 6)
    #expect(resumed.rows.first?.message.subject == "Arrival")
    // A competing worker commits the newer move before the older delta page.
    try await store.command("read")
    await store.raceCommit {
      try await store.command("move")
      try await next.refresh()
    }
    try await worker.refresh()
    let final = try await snapshot(inbox)
    #expect(!final.rows.contains { $0.message.id == first.message.id })
    #expect(try await worker.folder("ARCHIVE", in: inbox).first?.message.id == first.message.id)
    #expect(try await worker.historyPage(0, in: inbox, folder: "ARCHIVE").first?.message.id == first.message.id)
    try await store.command("validate")
  }

  private struct NoImages: RemoteImages {
    func image(_ url: URL) async throws(MailboxFailure) -> Data? { nil }
  }

  @Test(.timeLimit(.minutes(1))) func graphRefillLeavesArrivalsForTheirDeltaPage() async throws {
    let store = try Outlook(messages: 200, pageSize: 50)
    defer { Task { await store.close() } }
    let arrivals = Mutex([String]())
    let worker = MailboxWorker(mailbox: store, profile: "personal", arrived: { rows in
      arrivals.withLock { $0 += rows.map(\.subject) }
    })
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    #expect(arrivals.withLock { $0 } == ["New arrival"])
  }

  @Test(.timeLimit(.minutes(1))) func graphLostMoveAndLateSearch() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first)
    try await store.command("denyFiles")
    let partial = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(partial.attachmentFailure == .authorizationRequired && partial.attachments.isEmpty)
    #expect(partial.body.plainText.contains("Synthetic body."))
    let reader = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(reader.attachments.first?.name == "plan.pdf")
    #expect(try await reader.download(at: 0) == "plan.pdf")
    #expect(await store.bytes == Data([1, 2, 3]))
    let label = try #require(GraphCategory.label("Trip"))
    try await worker.organize(.label(label), row, in: inbox)
    try await store.command("categorize")
    try await store.command("denied")
    await #expect(throws: MailboxFailure.authorizationRequired) { try await worker.reconnect() }
    #expect(try await snapshot(inbox).pending == 1)
    try await worker.reconnect()
    let result = try #require(try await worker.search("Itinerary", in: inbox).first)
    #expect(result.message.labels.compactMap(GraphCategory.name) == ["Work", "Elsewhere", "Trip"])
    let competing = MailboxWorker(mailbox: store, profile: "personal")
    try await competing.refresh(allowBackfill: { false })
    await #expect(throws: MailboxFailure.invalidated) { try await worker.organize(.read, result, in: inbox) }
    try await store.command("lost")
    await store.raceSearch {
      _ = try await worker.archive(row, in: inbox)
      await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    }
    await #expect(throws: MailboxFailure.conflict) { try await worker.search("Itinerary", in: inbox) }
    let writes = await store.writes
    let next = MailboxWorker(mailbox: store, profile: "personal")
    let reopened = try await next.open(profile: "personal")
    try await next.reconnect()
    let settled = try await snapshot(reopened)
    #expect(settled.pending == 0 && !settled.rows.contains { $0.message.id == row.message.id })
    #expect(await store.writes == writes)
    #expect(try await next.search("Itinerary", in: reopened).first?.message.labels.first == "ARCHIVE")
    try await store.command("validate")
  }
#endif
