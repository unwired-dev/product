#if os(macOS)
  import Foundation
  import MailContent
  import MailDomain
  @testable import MailEngine
  @testable import MailPresentation
  import Synchronization
  import Testing

  // Keep the maintained Graph fixture alive across worker restarts. Only
  // storage is substituted here. The hosted suite exercises the vault.
  actor Outlook: GraphTransport, GmailHistoryStore, WritableBodyStore, CategoryStore {
    // Each request blocks until Node answers. It blocks this queue's thread, because Swift's shared
    // threads are few on a CI runner and every other test needs them.
    private let queue = DispatchSerialQueue(label: "Outlook")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var categoryFile: (revision: Int, document: String?) = (0, nil)
    func categories() -> (revision: Int, document: String?) { categoryFile }
    func commitCategories(_ document: String, expectedRevision: Int) throws(MailboxFailure) -> Int {
      guard expectedRevision == categoryFile.revision else { throw .conflict }
      categoryFile = (expectedRevision + 1, document)
      return categoryFile.revision
    }

    let scope: MailboxScope
    let isMicrosoft = true
    let provider = Process()
    let input = Pipe(), output = Pipe()
    private let exit: AsyncStream<Int32>
    private var revision = 0
    private var document: String?
    private var segments = [String: String]()
    private var beforeCommit: (@Sendable () async throws -> Void)?
    private var afterRead: (String, @Sendable () async throws -> Void)?
    private var settings = [GmailReply]()
    private var beforeRead: (@Sendable () async -> Void)?
    private(set) var fileReads = 0
    private(set) var urls = [String]()
    var searches: Int { urls.count { $0.contains("$search") } }
    private(set) var bodyReads = 0
    private var cacheOnly = false
    /// How the store does not save the next body: false when it does not fit.
    enum Refusal: CaseIterable { case fails, full }
    private var refusal: Refusal?
    private var bodies = [String: String]()
    private(set) var writes = 0
    private(set) var bytes: Data?
    // A move's source bytes by message ID, and whether the grant takes imported mail.
    private(set) var rawSources = [String: Data]()
    func supplyRaw(_ id: String, _ bytes: Data) { rawSources[id] = bytes }
    private var importGrant = false
    func grantImport() { importGrant = true }
    func importsMIME() -> Bool { importGrant }
    private(set) var imports = 0
    private var loseImportReply = false
    func loseImport() { loseImportReply = true }

    init(
      messages: Int = 4, pageSize: Int = 2, account: String = "test", scope: MailboxScope? = nil,
      junk: Bool = false, moveFolders: Bool = true
    ) throws {
      self.scope =
        scope
        ?? MailboxScope(
          account: account, connection: .init(stringLiteral: UUID().uuidString), epoch: "1",
          generation: "1")
      provider.executableURL = URL(filePath: "/usr/bin/env")
      provider.currentDirectoryURL =
        URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../packages/mail-core").standardizedFileURL
      provider.arguments = [
        "node", "--input-type=module", "-e",
        """
        import {createInterface} from 'node:readline'
        import {Effect} from 'effect'
        import {decodeDocument} from './src/mailbox-document.ts'
        import {decodeBodyDocument} from './src/body-document.ts'
        import {createSyntheticGraph} from './src/testing/graph-mailbox.ts'
        const graph = createSyntheticGraph({messages: \(messages), pageSize: \(pageSize), inboxName: 'Posteingang'})
        if (!\(junk)) graph.withoutFolder('junkemail')
        if (!\(moveFolders)) graph.withoutFolder('archive')
        const travel = \(moveFolders) ? graph.createFolder('Travel', graph.createFolder('Work')) : null
        const item = graph.deliver({subject:'Itinerary', conversation:'plans', categories:['Work'],
          body:{contentType:'html', content:'<p>Synthetic body.</p><img src="cid:ordinary">'},
          attachments:[{name:'plan.pdf', contentType:'application/pdf', bytes:[1,2,3]},
            {name:'ordinary.png', contentType:'image/png', contentId:'ordinary', bytes:[4,5]}]})
        let failingArchive = false
        let failingTravel = false, failingRemoved = false
        let refuseFiles = false
        let replaceFile = false, omitDraft = false, attachItem = false
        let deliverAfterDelta = false
        let purged = false, left = null, unlisted = null, unreadable = false, missed = false
        let draft = false
        let unsent, reply, arrival, crowd, returned = 0, modified = '2026-09-01T00:05:00Z'
        let senders = []
        for await (const line of createInterface({input:process.stdin})) {
          const {url,change,command,document,cache,imported} = JSON.parse(line)
          try {
            if (document) await Effect.runPromise(decodeDocument(document))
            if (cache && decodeBodyDocument(cache)._tag !== 'Some') throw Error('Invalid body cache')
            if (command === 'bodies') {
              graph.deliver({subject:'Styled',body:{contentType:'html',
                content:'<html><head><style>p {color:red}</style></head><body style="word-wrap:break-word">' +
                  '<p style="color:red;opacity:+5e1%"><span style="font-size:12pt;mso-fareast-font-family:Calibri">Hello &amp; welcome<o:p></o:p></span></p>' +
                  '<span style="opacity:.0">Fraction</span><span style="opacity:-2%">Negative</span>' +
                  '<span style="opacity:+0e2!important">Exponent</span><span style="font-size:.0px">Zero</span>' +
                  '<p hidden>Secret</p><p style="display:none">Secret</p></body></html>'}})
              const event = [
                'BEGIN:VCALENDAR','VERSION:2.0','METHOD:REQUEST','BEGIN:VEVENT','UID:project',
                'DTSTART:20261103T120000Z','ORGANIZER:mailto:pat@example.org',
                'ATTENDEE:mailto:from@example.org','END:VEVENT','END:VCALENDAR'].join('\\r\\n')
              graph.deliver({subject:'Photo',calendar:event,body:{contentType:'html',content:'<p>Look</p><img src="cid:picture">'},
                attachments:[{name:'photo.png',contentType:'image/png',isInline:true,contentId:'picture',
                  bytes:Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg==','base64')}]})
              graph.deliver({subject:'Oversized',calendar:event,
                attachments:[{name:'other.ics',contentType:'application/ics',bytes:Buffer.from(event.replace('UID:project','UID:other'))},
                  {name:'large.pdf',contentType:'application/pdf',bytes:Buffer.alloc(5*1024*1024)}]})
              graph.deliver({subject:'Meeting',calendar:event,
                attachments:[{name:'unrelated.ics',contentType:'application/ics',bytes:[1,2,3]}],
                headers:[{name:'List-Id',value:'Team <team.example.org>'},
                 {name:'List-Unsubscribe',value:'<mailto:unsubscribe@example.org>'}]})
              graph.deliver({subject:'Transient',folder:'archive'})
            }
            if (command === 'picture') graph.deliver({subject:'Picture',
              body:{contentType:'html',content:'<img src="cid:picture">'},
              attachments:[{name:'photo.png',contentType:'image/png',isInline:true,
                contentId:'picture',bytes:[1]}]})
            if (command === 'huge') graph.deliver({subject:'Huge',
              body:{contentType:'text',content:'x'.repeat(256 * 1024 + 1)}})
            if (command === 'expire') {graph.expireDelta(); arrival = graph.deliver({subject:'Arrival'})}
            if (command === 'crowd') for (let i = 0; i < 200; i++) crowd = graph.deliver({subject:'Crowd'})
            if (command === 'thin') graph.remove(crowd)
            const notes = [{name:'notes.pdf',contentType:'application/pdf',bytes:[1]}]
            const invitation = [{name:'invite.ics',contentType:'text/calendar',bytes:Buffer.from(
              'BEGIN:VCALENDAR\\r\\nMETHOD:REQUEST\\r\\nEND:VCALENDAR')}]
            if (command === 'sendDetached') graph.sendDraft(unsent,{attachments:[]})
            if (command === 'sendLonger') graph.sendDraft(unsent,{bodyPreview:'Sent preview',
              body:{contentType:'text',content:'Provider text and more'}})
            if (command === 'sendStyled') graph.sendDraft(unsent,{
              body:{contentType:'html',content:'<p>Sent text</p>'}})
            if (command === 'sendImage') graph.sendDraft(unsent,{
              body:{contentType:'html',content:'<img src="https://sent.example/a.png">'}})
            if (command === 'sendAttached') graph.sendDraft(unsent,{attachments:notes})
            if (command === 'unsentImage') unsent = graph.deliver({subject:'Unsent',isDraft:true,
              attachments:notes,
              body:{contentType:'html',content:'<img src="https://draft.example/a.png">'}})
            if (['unsent','unsentPlain','unsentInvitation'].includes(command)) {
              unsent = graph.deliver({subject:'Unsent',preview:'Provider text',isDraft:true,
                attachments:{unsent:notes,unsentPlain:[],unsentInvitation:invitation}[command],
                headers:[{name:'From',value:'Casey <casey@example.invalid>'}],
                body:{contentType:'text',content:'Unsent text'}})
            }
            if (command === 'send') graph.sendDraft(unsent,{bodyPreview:'Sent preview',
              body:{contentType:'text',content:'Sent text'}})
            if (command === 'sendFile') graph.sendDraft(unsent,{bodyPreview:'',
              body:{contentType:'text',content:''}})
            if (command === 'sendEmpty') graph.sendDraft(unsent,{bodyPreview:'',attachments:[],
              body:{contentType:'text',content:''}})
            if (command === 'returnSent') graph.move(unsent,'inbox')
            if (command === 'folder') graph.deliver({subject:'New plan', folder:graph.createFolder('Projects')})
            if (command === 'failArchive') failingArchive = true
            if (command === 'resumeArchive') failingArchive = false
            if (command === 'folders' || command === 'manyFolders') {
              const count = command === 'folders' ? 8 : 200
              if (command === 'manyFolders') graph.rotateDelta()
              for (let i = 1; i <= count; i++) graph.createFolder('Project ' + i)
            }
            if (command === 'trip') graph.deliver({subject:'Trip', folder:travel})
            if (command === 'failTravel') failingTravel = true
            if (command === 'failRemoved') failingRemoved = true
            if (failingArchive && url?.includes('archive') && url.includes('/messages')
              || failingRemoved && /junkemail|deleteditems/.test(url) && url.includes('/messages')
              || failingTravel && url?.includes(travel.slice(0, -1)) && url.includes('/messages')) {
              console.log(JSON.stringify({status:503,body:''}))
              continue
            }
            if (command === 'move') graph.move(item,'archive')
            if (command === 'moveBack') graph.move(item,'inbox')
            if (command === 'moveToUnlisted') {
              unlisted = graph.createFolder('Projects')
              graph.move(item,unlisted)
            }
            if (command === 'list') unlisted = null
            if (command === 'failItem') unreadable = true
            if (command === 'resumeItem') unreadable = false
            if (command === 'failItemInInbox') missed = true
            if (unreadable && url?.includes(`/me/messages/${item}?`)
              || missed && url?.includes(`/inbox/messages/${item}?`)) {
              console.log(JSON.stringify({status:503,body:''}))
              continue
            }
            if (command === 'returnArrival') {
              graph.restore(arrival); returned++; modified = '2026-09-01T01:00:00Z'
            }
            if (command === 'fileArrival') graph.move(arrival,'archive')
            if (command === 'junk') graph.move(item,'junkemail')
            if (command === 'trash') graph.move(item,'deleteditems')
            if (command === 'junkArchived') {graph.move(item,'junkemail'); left = 'archive'}
            if (command === 'reply') reply = graph.deliver({subject:'Re: Itinerary', conversation:'plans'})
            if (command === 'burst') {
              graph.deliver({subject:'Re: Synthetic message 199', conversation:'conversation-200'})
              for (let i = 0; i < 200; i++) graph.deliver({subject:'Newer'})
            }
            if (['fillArchive','nearlyFillArchive','fillJunk'].includes(command)) {
              const folder = command === 'fillJunk' ? 'junkemail' : 'archive'
              const count = command === 'nearlyFillArchive' ? 199 : 200
              for (let i = 0; i < count; i++) graph.deliver({subject:'Filed', folder})
            }
            if (command === 'moveReply') graph.move(reply,'archive')
            if (command === 'several') senders = [{name:'From',
              value:'Pat <pat@example.org>, Casey <casey@example.org>'}]
            if (command === 'delete') graph.remove(item)
            if (command === 'deleteFromInbox') {graph.remove(item); left = 'inbox'}
            // Its mail goes with it, and no other folder's delta names that mail.
            if (command === 'purgeArchive') {graph.withoutFolder('archive'); purged = true}
            if (command === 'purgeTravel') {graph.deleteFolder(travel); purged = true}
            if (purged && url?.includes('$search')) {
              console.log(JSON.stringify({status:200,body:JSON.stringify({value:[]})}))
              continue
            }
            if (command === 'draft') draft = true
            if (command === 'categorize') graph.categorize(item,['Work','Elsewhere'])
            if (command === 'lost') graph.failModify({lost:true})
            if (command === 'denied') graph.failModify({status:403})
            if (command === 'read') graph.markRead(item)
            if (command === 'refill') {graph.remove(item); deliverAfterDelta = true}
            if (command === 'denyFiles') refuseFiles = true
            if (command === 'replaceFile') replaceFile = true
            if (command === 'omitDraft') omitDraft = true
            if (command === 'attachItem') attachItem = true
            if (refuseFiles && url?.includes('/attachments?')) {
              refuseFiles = false
              console.log(JSON.stringify({status:403,body:''}))
              continue
            }
            if (imported) {
              console.log(JSON.stringify(graph.importMime(imported.folder,
                Buffer.from(imported.raw,'base64').toString('latin1'))))
              continue
            }
            const result = url ? await graph.native.graphRequest(url,{})
              : change ? await graph.native.graphModify(change,{}) : {status:200,body:''}
            if (unlisted && url?.includes('mailFolders?')) {
              const page = JSON.parse(result.body)
              result.body = JSON.stringify({...page,
                value:page.value.filter(each => each.id !== unlisted)})
            }
            // Only the folder that it left names it.
            if (left && url?.includes('delta') && !url.toLowerCase().includes(left)) {
              const page = JSON.parse(result.body)
              result.body = JSON.stringify({...page,
                value:page.value?.filter(each => each.id !== item || !each['@removed'])})
            }
            if (url?.includes('changeKey') && result.status === 200) {
              const body = JSON.parse(result.body)
              const versioned = each => ({...each, changeKey:String(
                graph.modifies.filter(({message}) => message === each.id).length
                  + (each.id === arrival ? returned : 0))})
              result.body = JSON.stringify(
                body.value ? {...body, value:body.value.map(versioned)} : versioned(body))
            }
            if (url?.includes('lastModifiedDateTime') && result.status === 200) {
              result.body = JSON.stringify({...JSON.parse(result.body),lastModifiedDateTime:modified})
            }
            if (omitDraft && url?.includes('id,body')) {
              result.body = JSON.stringify({...JSON.parse(result.body),isDraft:undefined})
            }
            if (draft && url?.includes('parentFolderId') && url.includes('isDraft')) {
              result.body = JSON.stringify({...JSON.parse(result.body),isDraft:true})
            }
            if (replaceFile && url?.includes('/attachments?')) {
              const listing = JSON.parse(result.body)
              listing.value[0].id = 'replacement'
              result.body = JSON.stringify(listing)
            }
            if (attachItem && url?.includes('/attachments?')) {
              const listing = JSON.parse(result.body)
              listing.value[0]['@odata.type'] = '#microsoft.graph.itemAttachment'
              result.body = JSON.stringify(listing)
            }
            if (deliverAfterDelta && url?.includes('$deltatoken')) {
              deliverAfterDelta = false
              arrival = graph.deliver({subject:'New arrival', headers:senders,
                from:{name:'Pat',address:'pat@example.org'}})
              graph.deliver({subject:'Already read', isRead:true})
            }
            console.log(JSON.stringify(result))
          } catch (error) {
            if (document) console.error(error)
            console.log(JSON.stringify({status:503,body:''}))
          }
        }
        """,
      ]
      provider.standardInput = input
      provider.standardOutput = output
      exit = try provider.start()
    }

    func close() async {
      try? input.fileHandleForWriting.close()
      for await _ in exit {}
    }

    private func send(_ value: [String: Any]) throws(MailboxFailure) -> GmailReply {
      do {
        try input.fileHandleForWriting.write(
          contentsOf: JSONSerialization.data(withJSONObject: value) + Data([10]))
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
    func raceRead(_ path: String, _ work: @escaping @Sendable () async throws -> Void) {
      afterRead = (path, work)
    }
    func answerSettings(_ replies: [GmailReply]) { settings = replies }
    func onRead(_ work: @escaping @Sendable () async -> Void) { beforeRead = work }
    private var throttlesBody = false
    func throttleBody() { throttlesBody = true }

    private func settingsReply() throws(MailboxFailure) -> GmailReply {
      guard !settings.isEmpty else { throw .unavailable }
      return settings.removeFirst()
    }

    func graph(_ request: GraphRequest) async throws(MailboxFailure) -> GmailReply {
      let change: [String: Any]
      switch request {
      case .read(let url):
        if url.contains("id,body") {
          bodyReads += 1
          if throttlesBody {
            throttlesBody = false
            return GmailReply(status: 429, body: "")
          }
        }
        if url.hasSuffix("/masterCategories") { return try settingsReply() }
        if url.contains("/attachments/") { fileReads += 1 }
        let reply = try send(["url": url])
        urls.append(url)
        if let (path, race) = afterRead, url.contains(path) {
          afterRead = nil
          do { try await race() } catch MailboxFailure.authorizationRequired {
            return GmailReply(status: 403, body: "")
          } catch { throw .unavailable }
        }
        return reply
      case .categories(let id, let names): change = ["message": id, "categories": names]
      case .move(let id, let folder): change = ["message": id, "folder": folder]
      case .readState(let id, let read): change = ["message": id, "read": read]
      case .createCategory, .recolorCategory, .deleteCategory:
        writes += 1
        return try settingsReply()
      case .importMIME(let folder, let message):
        imports += 1
        let reply = try send(["imported": ["folder": folder, "raw": message.base64EncodedString()]])
        if loseImportReply {
          loseImportReply = false
          throw .unavailable
        }
        return reply
      }
      writes += 1
      return try send(["change": change])
    }

    func read() async -> MailboxDocument {
      let work = beforeRead
      beforeRead = nil
      await work?()
      return .init(
        revision: .init(scope: scope, number: revision), document: document, cacheOnly: cacheOnly)
    }

    func offline() { cacheOnly = true }
    func refuseNextCache(_ how: Refusal) { refusal = how }
    private var afterLook: (@Sendable () async -> Void)?
    func raceSave(_ work: @escaping @Sendable () async -> Void) { afterLook = work }
    func bodyBeforeSave(_ id: String) async -> String? {
      let body = bodies[id], work = afterLook
      afterLook = nil
      await work?()
      return body
    }
    func body(id: String, readOnly: Bool) -> String? { bodies[id] }
    func evictBodies() { bodies = [:] }

    @discardableResult func cache(
      _ document: String, id: String, preflight: Bool = true, protectedIDs: [String],
      revision: MailboxRevision
    ) throws(MailboxFailure) -> Bool {
      guard revision.number == self.revision else { throw .conflict }
      if let how = refusal {
        refusal = nil
        guard how == .full else { throw .unavailable }
        return false
      }
      guard try send(["cache": document]).status == 200 else { throw .unavailable }
      bodies[id] = document
      return true
    }

    func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
      -> MailboxRevision
    {
      if let race = beforeCommit {
        beforeCommit = nil
        do { try await race() } catch { throw .unavailable }
      }
      guard expectedRevision == MailboxRevision(scope: scope, number: revision) else {
        throw .conflict
      }
      self.document = document
      revision += 1
      return .init(scope: scope, number: revision)
    }

    func loseSegments() { segments = [:] }
    func loseSegment(_ name: String) { segments[name] = nil }
    private var segmentGate: Gate?
    func holdNextSegment() -> Gate {
      let gate = Gate()
      segmentGate = gate
      return gate
    }

    func segment(_ name: String) async throws(MailboxFailure) -> String {
      if let gate = segmentGate {
        segmentGate = nil
        do { try await gate.hold() } catch { throw .cancelled }
      }
      guard let file = segments[name] else { throw .unavailable }
      return file
    }

    func commit(
      document: String, expectedRevision: MailboxRevision, segments files: [String: String],
      keep: Set<String>
    ) async throws(MailboxFailure) -> MailboxRevision {
      let revision = try await commit(document: document, expectedRevision: expectedRevision)
      segments.merge(files) { _, latest in latest }
      segments = segments.filter { keep.contains($0.key) }
      return revision
    }

    func save(name: String, bytes: Data, message: String, protecting: Set<String>) -> String {
      self.bytes = bytes
      return name
    }

    func discard(_ file: String) { bytes = nil }
  }

  extension Outlook: GmailSource {
    func source(id: String) throws -> Data {
      guard let raw = rawSources[id] else { throw MailboxFailure.unavailable }
      return raw
    }
  }

  @Test(.hangLimit) func graphDeltaExpiryAndStalePages() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await store.command("failArchive")
    await #expect(throws: MailboxFailure.unavailable) {
      try await worker.folder("ARCHIVE", in: inbox)
    }
    try await store.command("resumeArchive")
    try await worker.refresh()
    let initial = try await snapshot(inbox)
    #expect(initial.failedFolders.isEmpty)
    #expect(initial.rows.count == 5)
    #expect(initial.complete && initial.downloaded == 5)
    #expect(initial.labels.contains { $0.path == ["Work", "Travel"] })
    #expect(!initial.graphRoles.contains("SPAM"))
    let first = try #require(initial.rows.first)
    await #expect(throws: MailboxFailure.unavailable) {
      try await worker.organize(.spam, first, in: inbox)
    }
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
      try await store.command("folder")
      try await store.command("move")
      try await next.refresh()
    }
    try await worker.refresh()
    let final = try await snapshot(inbox)
    let projects = try #require(final.labels.first { $0.name == "Projects" })
    #expect(
      try await worker.historyPage(0, in: inbox, folder: projects.id).first?.message.subject
        == "New plan")
    #expect(!final.rows.contains { $0.message.id == first.message.id })
    #expect(try await worker.folder("ARCHIVE", in: inbox).first?.message.id == first.message.id)
    #expect(
      try await worker.historyPage(0, in: inbox, folder: "ARCHIVE").first?.message.id
        == first.message.id)
    try await store.command("failArchive")
    try await worker.refresh()
    #expect(try await snapshot(inbox).failedFolders == ["ARCHIVE"])
    #expect(try await worker.folder("ARCHIVE", in: inbox).first?.message.id == first.message.id)
    try await store.command("validate")
  }

  @Test(.hangLimit) func graphSettingsGrantAndStoredCategory() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    let category = #"{"id":"work","displayName":"Work","color":"Preset7"}"#
    await store.answerSettings([
      .init(status: 403, body: ""), .init(status: 401, body: ""),
      .init(status: 200, body: #"{"value":[{"id":"a","displayName":"A","color":"preset25"}]}"#),
      .init(status: 201, body: category), .init(status: 204, body: ""),
    ])
    await #expect(throws: GraphCategory.Failure.permissionDenied) {
      try await worker.categories(in: inbox)
    }
    await #expect(throws: MailboxFailure.authorizationRequired) {
      try await worker.categories(in: inbox)
    }
    await #expect(throws: MailboxFailure.unavailable) { try await worker.categories(in: inbox) }
    let saved = try await worker.changeCategory(.create(name: "Work", color: "preset7"), in: inbox)
    #expect(saved?.color == "preset7")
    #expect(try await worker.changeCategory(.delete(id: "work"), in: inbox) == nil)
    await store.onRead { await worker.close(inbox) }
    await #expect(throws: MailboxFailure.invalidated) {
      try await worker.changeCategory(.create(name: "Travel", color: "none"), in: inbox)
    }
    #expect(await store.writes == 2)
  }

  private struct NoImages: RemoteImages {
    func image(_ url: URL) async throws(MailboxFailure) -> Data? { nil }
  }

  @Test(.hangLimit) @MainActor func graphSearchResponseAdvancesOnlyItsOwnRevision()
    async throws
  {
    let store = try Outlook(
      scope: .init(
        account: "account", connection: "graph", epoch: "original", generation: "session"))
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await worker.search("Meeting", in: inbox).first)
    let reader = try await worker.presentation(row, in: inbox) { NoImages() }
    let vault = DeliveryFixture()
    vault.provider = .microsoft
    let processor = vault.reopen()
    let status = try await processor.respond(.accepted, to: reader)
    guard case .sent = status else { Issue.record("Missing sent response"); return }
    #expect(try await processor.invitationStatus(reader) == status)
    let file = try await reader.download(at: 0)
    #expect(await store.bytes == Data([1, 2, 3]))
    await store.discard(file)
    _ = try await reader.organize(.read)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await processor.invitationStatus(reader) == status)
    await #expect(throws: MailboxFailure.invalidated) {
      _ = try await processor.respond(.declined, to: reader)
    }
    #expect(vault.submissions.count == 1)
  }

  @Test(.hangLimit) func anOpenedDraftKeepsTheProvidersPreviewAndReadsOffline() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    // It can be edited and sent under the same ID, and its text here would then be out of date.
    let next = try await worker.open(profile: "personal")
    let listed = try await snapshot(next).rows.first { $0.message.id == draft.message.id }
    #expect(listed?.preview == "Provider text")
    await store.offline()
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
  }

  /// What the body saved while the message was a draft says about that.
  enum SavedDraft: CaseIterable { case marked, unmarked }

  /// As saved by a version that did not record whether the message was a draft.
  private func unmark(_ id: String, in store: Outlook) async throws {
    let body = try #require(await store.body(id: id, readOnly: true))
    var old = try #require(
      try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    #expect(old.removeValue(forKey: "draft") != nil)
    try await store.cache(
      String(decoding: JSONSerialization.data(withJSONObject: old), as: UTF8.self), id: id,
      protectedIDs: [], revision: store.read().revision)
  }

  @Test(.hangLimit, arguments: SavedDraft.allCases)
  func aSentDraftOpensWithTheTextThatWasSent(saved: SavedDraft) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(try await worker.search("Unsent", in: inbox).first)
    let id = draft.message.id
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    if saved == .unmarked { try await unmark(id, in: store) }

    try await store.command("send")
    try await worker.refresh(allowBackfill: { false })
    func sent() async throws -> MailboxWorker.Row {
      try #require(try await worker.folder("SENT", in: inbox).first { $0.message.id == id })
    }
    // While Microsoft does not answer, the saved text opens. The row does not list it.
    await store.raceRead("id,body") { throw MailboxFailure.unavailable }
    #expect(try await worker.reader(sent(), in: inbox).plainText == "Unsent text")
    #expect(try await sent().preview == "Sent preview")
    // The text that was sent shows even when its files cannot be listed.
    try await store.command("denyFiles")
    let partial = try await worker.presentation(sent(), in: inbox) { NoImages() }
    #expect(partial.body.plainText == "Sent text")
    #expect(partial.attachmentFailure == .authorizationRequired)
    #expect(try await sent().preview == "Sent text")
    let reader = try await worker.presentation(sent(), in: inbox) { NoImages() }
    #expect(reader.body.plainText == "Sent text" && reader.attachments.count == 1)
    #expect(try await sent().preview == "Sent text")
    // It can no longer change, so it opens without another request.
    let reads = await store.bodyReads
    #expect(try await worker.reader(sent(), in: inbox).plainText == "Sent text")
    #expect(await store.bodyReads == reads)
  }

  // A search keeps the text it has read, but Microsoft changes a draft's under the same ID.
  @Test(.hangLimit, arguments: SavedDraft.allCases)
  func aSearchReadsTheTextOfASentDraftAgain(saved: SavedDraft) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(try await worker.search("Unsent", in: inbox).first)
    _ = try await worker.reader(draft, in: inbox)
    if saved == .unmarked { try await unmark(draft.message.id, in: store) }
    func finds(_ text: String) async throws -> Bool {
      try await worker.readTexts([draft.message.id])
      guard case .read(let read, _, _) = worker.texts[draft.message.id] else { return false }
      return read.contains(text)
    }
    #expect(try await finds("UNSENT TEXT"))
    try await store.command("send")
    _ = try await worker.reader(draft, in: inbox)
    #expect(try await finds("SENT TEXT"))
    #expect(try await !finds("UNSENT TEXT"))
  }

  @Test(.hangLimit, arguments: SavedDraft.allCases)
  func aPartialReadOfASentDraftIsReadOffline(saved: SavedDraft) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(try await worker.search("Unsent", in: inbox).first)
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    if saved == .unmarked { try await unmark(draft.message.id, in: store) }
    try await store.command("send")
    try await store.command("denyFiles")
    #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
    try await worker.refresh(allowBackfill: { false })
    _ = try await worker.folder("SENT", in: inbox)
    await store.offline()
    let next = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await next.open(profile: "personal")
    let sent = try #require(
      try await next.folder("SENT", in: window).first { $0.message.id == draft.message.id })
    let reader = try await next.presentation(sent, in: window) { NoImages() }
    #expect(reader.body.plainText == "Sent text" && !reader.attachmentInventoryComplete)
  }

  @Test(.hangLimit, arguments: Outlook.Refusal.allCases)
  func sentTextThatCannotBeSavedStillDropsTheDraftsText(refusal: Outlook.Refusal) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    try await store.command("send")
    await store.refuseNextCache(refusal)
    #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
    await store.offline()
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reader(draft, in: inbox) }
  }

  /// For an open that waits for another one. Four of them in one account would take all its loads and
  /// wait forever.
  private func ownAccount() throws -> Outlook { try Outlook(account: UUID().uuidString) }

  @Test(.hangLimit) func aLateReadOfADraftKeepsTheTextThatWasSent() async throws {
    let store = try ownAccount()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    await store.raceRead("id,body") {
      try await store.command("send")
      #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
    }
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    await store.offline()
    #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
  }

  @Test(.hangLimit) func aLateReadOfADraftIsNotSavedAfterAPartialReadOfTheSentText() async throws {
    let store = try ownAccount()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    await store.raceRead("id,body") {
      try await store.command("send")
      try await store.command("denyFiles")
      #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
    }
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    #expect(await store.body(id: draft.message.id, readOnly: true) == nil)
  }

  @Test(.hangLimit) func anUnansweredOpenShowsTheSentTextSavedMeanwhile() async throws {
    let store = try ownAccount()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    await store.raceRead("id,body") {
      try await store.command("send")
      #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
      throw MailboxFailure.unavailable
    }
    #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
  }

  @Test(.hangLimit, arguments: Outlook.Refusal.allCases)
  func anUnansweredOpenDoesNotShowTheDraftsTextDroppedMeanwhile(refusal: Outlook.Refusal)
    async throws
  {
    let store = try ownAccount()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    await store.raceRead("id,body") {
      try await store.command("send")
      await store.refuseNextCache(refusal)
      #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
      throw MailboxFailure.unavailable
    }
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reader(draft, in: inbox) }
  }

  @Test(.hangLimit) func theDraftsTextNeverOverwritesASentCopySavedMeanwhile() async throws {
    let store = try ownAccount()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    let sent = Mutex<Task<String, any Error>?>(nil)
    let received = AsyncStream<Void>.makeStream()
    // Once the other open has all of the sent message, it gets a second to save it between the
    // draft's look at the saved copy and its save.
    await store.raceSave {
      try? await store.command("send")
      await store.raceRead("/attachments") { received.continuation.finish() }
      let open = Task { try await worker.reader(draft, in: inbox).plainText }
      sent.withLock { $0 = open }
      for await _ in received.stream {}
      for _ in 0..<100 where await store.body(id: draft.message.id, readOnly: true) == nil {
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    #expect(try await #require(sent.withLock { $0 }).value == "Sent text")
    await store.offline()
    #expect(try await worker.reader(draft, in: inbox).plainText == "Sent text")
  }

  @Test(.hangLimit) func aSentDraftOpenedFromItsOldRowListsAllItsText() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    // It starts with what the row of the draft lists.
    #expect(draft.preview == "Provider text")
    try await store.command("sendLonger")
    #expect(try await worker.reader(draft, in: inbox).plainText == "Provider text and more")
    try await worker.refresh(allowBackfill: { false })
    let sent = try await worker.folder("SENT", in: inbox).first {
      $0.message.id == draft.message.id
    }
    #expect(sent?.preview == "Provider text and more")
  }

  @Test(.hangLimit) func anInvitationRemovedFromADraftIsNotReadAhead() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsentInvitation")
    let opener = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await opener.open(profile: "personal")
    try await opener.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(window).rows.first { $0.message.subject == "Unsent" })
    _ = try await opener.reader(draft, in: window)
    func saved() async throws -> [String: Any] {
      let body = try #require(await store.body(id: draft.message.id, readOnly: true))
      return try #require(
        try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    }
    #expect(try await saved()["calendar"] != nil)
    try await store.command("sendDetached")
    try await store.command("returnSent")
    let worker = try await recentWorker(store)
    while try await worker.prefetchStep() {}
    let sent = try await saved()
    #expect(sent["draft"] as? Bool == false && sent["calendar"] == nil)
    #expect((sent["attachments"] as? [Any])?.isEmpty == true)
  }

  @Test(.hangLimit) func aFileAddedToADraftIsMissedOffline() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsentPlain")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    #expect(
      try await worker.presentation(draft, in: inbox) { NoImages() }.attachmentInventoryComplete)
    try await store.command("sendAttached")
    try await store.command("denyFiles")
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    await store.offline()
    let reader = try await worker.presentation(draft, in: inbox) { NoImages() }
    #expect(reader.body.plainText == "Unsent text" && !reader.attachmentInventoryComplete)
  }

  // #4732: a draft sent with the same text can have other files, which its saved copy does not know.
  // Also when Microsoft does not say whether it was sent.
  @Test(.hangLimit, arguments: ["unsentInvitation", "unsentPlain"], [false, true])
  func theFilesOfADraftAreNotThoseOfTheSentMessage(draft command: String, omits: Bool) async throws
  {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command(command)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    let id = draft.message.id
    if command == "unsentPlain" {
      try await store.cache(
        #"{"version":2,"id":"\#(id)","text":"Unsent text","listed":[],"draft":true}"#, id: id,
        protectedIDs: [], revision: store.read().revision)
    } else {
      let whole = try await worker.presentation(draft, in: inbox) { NoImages() }
      #expect(whole.attachments.count == 1)
    }
    try await store.command("sendAttached")
    try await store.command("denyFiles")
    if omits { try await store.command("omitDraft") }
    let online = try await worker.presentation(draft, in: inbox) { NoImages() }
    #expect(online.body.plainText == "Unsent text" && online.attachmentListFailure != nil)
    await store.offline()
    let offline = try await worker.presentation(draft, in: inbox) { NoImages() }
    #expect(offline.body.plainText == "Unsent text" && offline.attachmentListFailure != nil)
    // A response to the draft's invitation would tell its organizer the ID of the sent message.
    let copy = try #require(await store.body(id: id, readOnly: true))
    #expect(!copy.contains("VCALENDAR"))
  }

  // #4732: the sent message could not be saved, so the copy of its draft still says that it has no
  // files. Offline, Try Again must not take that for an answer.
  @Test(.hangLimit) func aRetryDoesNotTrustTheCopyOfADraft() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsentPlain")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    #expect(try await worker.presentation(row, in: inbox) { NoImages() }.attachments.isEmpty)
    try await store.command("sendAttached")
    try await store.command("denyFiles")
    await store.refuseNextCache(.full)
    let sent = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(sent.attachmentListFailure != nil)
    await store.offline()
    await #expect(throws: MailboxFailure.unavailable) {
      try await worker.presentation(row, in: inbox, keeping: sent.body) { NoImages() }
    }
    await #expect(throws: MailboxFailure.unavailable) {
      try await worker.text(row, in: inbox, keeping: sent.body)
    }
  }

  // #4732: the React Native apps can list an inline image that the text does not show. It is no file,
  // so such a list does not stand for the files that the sent message has.
  @Test(.hangLimit) func anInlineImageOfADraftIsNotAFileOfTheSentMessage() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsentPlain")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    let older = CachedBody(
      version: 2, id: row.message.id, text: "Unsent text", html: nil, excluded: nil,
      attachments: [.init(locator: "0.0.2", name: "logo", mimeType: "image/png", size: 3)])
    try await store.cache(
      String(decoding: JSONEncoder().encode(older), as: UTF8.self), id: row.message.id,
      protectedIDs: [], revision: store.read().revision)
    try await store.command("sendAttached")
    try await store.command("denyFiles")
    #expect(try await worker.reader(row, in: inbox).plainText == "Unsent text")
    await store.offline()
    let offline = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(offline.body.plainText == "Unsent text" && offline.attachmentListFailure != nil)
  }

  // #4732: an answer that does not say whether the message is still a draft drops its text too.
  @Test(.hangLimit) func aRetryDropsTheTextOfADraftThatMayBeSent() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    let shown = try await worker.reader(row, in: inbox)
    try await store.command("sendFile")
    try await store.command("omitDraft")
    let reader = try await worker.presentation(row, in: inbox, keeping: shown) { NoImages() }
    #expect(reader.body.isEmpty && reader.attachments.count == 1)
  }

  // #4732: a draft that shows only an image does not stay on the screen beside the headers of the
  // message that was sent. Nil is a copy that does not say whether it was a draft's.
  @Test(
    .hangLimit, arguments: [true, nil],
    [
      #"<img src="https://images.example/draft.png">"#, #"<img src="cid:picture">"#,
      #"<img src="cid:earlier">"#,
    ])
  func aRetryDropsTheImageOfASentDraft(draft: Bool?, html: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("picture")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Picture" })
    let shown = try await CachedBody(
      version: 2, id: row.message.id, text: nil, html: html, excluded: nil,
      images: .init(admitted: [
        .init(contentId: "picture", mimeType: "image/png", data: png, width: 2, height: 2),
        .init(contentId: "earlier", mimeType: "image/png", data: png, width: 2, height: 2),
      ]), draft: draft
    ).presentation().body
    await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
    let reader = try await worker.presentation(row, in: inbox, keeping: shown) { NoImages() }
    #expect(reader.body.isEmpty || reader.messageID == nil && reader.correspondence == nil)
    #expect(reader.body.isEmpty == (draft == true || !html.contains("picture")))
  }

  // #4732: the text of a draft gives way when the message was sent empty, also without a saved copy,
  // and when a file that it has now does not load.
  @Test(.hangLimit, arguments: [true, nil], ["sendEmpty", "sendFile"])
  func aRetryDropsTheTextOfADraftSentEmpty(draft: Bool?, send: String)
    async throws
  {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    var shown = ReaderBody(plainText: "Unsent text", rich: nil)
    shown.isDraft = draft
    try await store.command(send)
    try await store.command("denyFiles")
    let reader = try await worker.presentation(row, in: inbox, keeping: shown) { NoImages() }
    #expect(reader.body.isEmpty)
    #expect((reader.attachmentListFailure == nil) == (send == "sendEmpty"))
  }

  // #4732: a sent message with no text and only an attached Outlook item, which is not among the
  // files, has nothing to show. Its list still loaded, so the notice goes.
  @Test(.hangLimit, arguments: [true, false]) @MainActor
  func aLaterRetryClearsTheNoticeOfAnEmptySentDraft(actions: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    if actions { model.transfer = { NoImages() } }
    let observing = Task { await model.observe(profile: "personal", query: "") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.rows.isEmpty == false }
    try await store.command("denyFiles")
    model.select(model.snapshot?.rows.first { $0.message.subject == "Unsent" }?.id)
    let open = try #require(model.open)
    try await waitUntil { open.body != nil }
    await open.reading?.value
    try await store.command("sendFile")
    try await store.command("attachItem")
    for fails in [true, false] {
      if fails { try await store.command("denyFiles") }
      model.loadAttachments(of: open)
      try await waitUntil { !open.loadingAttachments }
      #expect(open.body?.plainText == "")
      #expect((model.attachmentFailure(of: open) != nil) == fails)
    }
  }

  // #4732: Try Again on a draft that was sent meanwhile shows the sent text, also when its files
  // still do not load. The same text comes with the headers of the sent message, for Reply.
  @Test(.hangLimit, arguments: [true, false], ["send", "sendFile", "sendAttached"]) @MainActor
  func aRetryShowsTheSentTextWithoutTheFiles(actions: Bool, send: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    if actions { model.transfer = { NoImages() } }
    let observing = Task { await model.observe(profile: "personal", query: "") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.rows.isEmpty == false }
    try await store.command("denyFiles")
    model.select(model.snapshot?.rows.first { $0.message.subject == "Unsent" }?.id)
    let open = try #require(model.open)
    try await waitUntil { open.body != nil }
    await open.reading?.value
    #expect(open.body?.plainText == "Unsent text" && model.attachmentFailure(of: open) != nil)
    let draft = open.presentation
    try await store.command(send)
    try await store.command("denyFiles")
    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    let text = ["send": "Sent text", "sendFile": "", "sendAttached": "Unsent text"][send]
    #expect(open.body?.plainText == text && model.attachmentFailure(of: open) != nil)
    #expect(!actions || open.presentation != nil && open.presentation !== draft)
  }

  // #4732: the draft's document could not be shown, which says nothing about the one that was sent.
  // One with only an image differs in nothing but its address.
  @Test(
    .hangLimit,
    arguments: [("unsent", "sendStyled"), ("unsent", "sendAttached"), ("unsentImage", "sendImage")])
  @MainActor
  func aRetryShowsTheDocumentOfTheSentMessage(draft: String, send: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command(draft)
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: "") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.rows.isEmpty == false }
    try await store.command("denyFiles")
    model.select(model.snapshot?.rows.first { $0.message.subject == "Unsent" }?.id)
    let open = try #require(model.open)
    try await waitUntil { open.body != nil }
    await open.reading?.value
    open.fallback = true
    try await store.command(send)
    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    #expect(model.attachmentFailure(of: open) == nil)
    #expect(open.fallback == (send == "sendAttached"))
    #expect((open.body?.rich != nil) == (send != "sendAttached"))
  }

  // #4732: a retry can end during an export, which must not then hand over a draft. Its images and
  // recipients can differ under the same text.
  @Test(.hangLimit, arguments: ["send", "sendAttached"]) @MainActor
  func anExportEndsWhenItsDraftWasSent(send: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    try await store.command("denyFiles")
    let draft = try await worker.presentation(row, in: inbox) { NoImages() }
    try await store.command(send)
    let sent = try await worker.presentation(row, in: inbox, keeping: draft.body) { NoImages() }
    let pdf = MessageOutput.Destination.pdf(
      render: { page in
        #expect(page.contains("Unsent text"))
        draft.handOver(to: sent)
        return Data(page.utf8)
      },
      save: { _, _, present in try await present(URL(filePath: "/synthetic.pdf")) },
      present: { _ in true })
    let saved = try await MessageOutput().present(pdf, reader: draft, plainTextOnly: false) { true }
    #expect(!saved)
  }

  #if os(macOS)
    // #4732: the same for a page that the Mac prints, and for a summary beside the message.
    @Test(.hangLimit) @MainActor func aSentDraftTakesItsPageAndSummaryAway() async throws {
      let store = try Outlook(
        scope: MailboxScope(
          account: "account", connection: "assisted", epoch: "1", generation: "1",
          profile: "personal"
        ))
      defer { Task { await store.close() } }
      try await store.command("unsent")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let fixture = AssistanceFixture()
      fixture.allowed = ["personal"]
      let home = InboxConnection(
        address: "home@example.org", worker: worker, assistance: fixture.settings
      ) {}
      let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
      inbox.transfer = { NoImages() }
      let model = inbox.model
      let observing = Task { await inbox.observe() }
      defer { observing.cancel() }
      try await waitUntil { model.snapshot?.rows.isEmpty == false }
      try await store.command("denyFiles")
      let row = try #require(model.snapshot?.rows.first { $0.message.subject == "Unsent" })
      model.select(row.id)
      let open = try #require(model.open)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      let session = try #require(model.assistance)
      model.assist(message: row.message.id)
      await session.task?.value
      #expect(session.state != .idle)
      let page = try #require(inbox.printPage)
      #expect(page.1.contains("Unsent text") && page.isCurrent())
      try await store.command("send")
      model.loadAttachments(of: open)
      try await waitUntil { !open.loadingAttachments }
      #expect(open.body?.plainText == "Sent text" && !page.isCurrent() && session.state == .idle)
      #expect(inbox.printPage?.isCurrent() == true)
    }
  #endif

  @Test(.hangLimit, arguments: ["sendEmpty", "sendFile"])
  func aDraftSentEmptyDoesNotOpenWithItsOldText(send: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let draft = try #require(try await worker.search("Unsent", in: inbox).first)
    #expect(try await worker.reader(draft, in: inbox).plainText == "Unsent text")
    try await store.command(send)
    try await worker.refresh(allowBackfill: { false })
    let sent = try #require(
      try await worker.folder("SENT", in: inbox).first { $0.message.id == draft.message.id })
    try await store.command("denyFiles")
    await #expect(throws: MailboxFailure.invalidated) { try await worker.reader(sent, in: inbox) }
    await store.offline()
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reader(sent, in: inbox) }
  }

  @Test(.hangLimit) func graphBodyCacheAndTransientSearch() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let rows = try await snapshot(inbox).rows
    let meeting = try #require(rows.first { $0.message.subject == "Meeting" })
    let old =
      #"{"version":2,"id":"\#(meeting.message.id)","text":"old","attachments":[],"draft":false,"headers":{"from":"old@example.org","messageId":"<old@example.org>"}}"#
    try await store.cache(
      old, id: meeting.message.id, protectedIDs: [], revision: store.read().revision)
    let reads = await store.bodyReads
    #expect(try await worker.reader(meeting, in: inbox).plainText == "old")
    #expect(await store.bodyReads == reads)
    let request = try await worker.presentation(meeting, in: inbox) { NoImages() }
    #expect(await store.bodyReads == reads + 1)
    #expect(request.correspondence != nil)
    #expect(request.invitation?.uid == "project")
    #expect(request.unsubscribe?.identity == "team.example.org")
    let oversized = try #require(rows.first { $0.message.subject == "Oversized" })
    let limited = try await worker.presentation(oversized, in: inbox) { NoImages() }
    #expect(
      limited.invitation == nil && !limited.unreadableInvitation && limited.attachments.count == 2)
    #expect(await store.fileReads == 0)
    let styled = try #require(rows.first { $0.message.subject == "Styled" })
    #expect(try await worker.reader(styled, in: inbox).plainText == "Hello & welcome")
    let hit = try #require(try await worker.search("Transient", in: inbox).first)
    #expect(try await worker.reader(hit, in: inbox).plainText.contains("Synthetic body."))
    #expect(await store.body(id: hit.message.id, readOnly: true) == nil)
    let photo = try #require(rows.first { $0.message.subject == "Photo" })
    // It has no ordinary files, so only its picture is missing when the list does not load.
    await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
    let pictureless = try await worker.presentation(photo, in: inbox) { NoImages() }
    #expect(
      pictureless.attachmentFailure == .unavailable && pictureless.attachmentListFailure == nil)
    #expect(pictureless.body.plainText.contains("Look"))
    let online = try #require(try await worker.reader(photo, in: inbox).rich?.inlineImages[0])
    let count = await store.bodyReads
    #expect(
      try await worker.reader(photo, in: inbox).rich?.inlineImages[0]?.source == online.source)
    #expect(await store.bodyReads == count)
    #expect(await store.fileReads == 1)
    // An older cached result needs completion, but its search revision loses
    // authority while the failed provider request is in flight.
    let id = hit.message.id
    try await store.cache(
      #"{"version":2,"id":"\#(id)","text":"Earlier"}"#, id: id, protectedIDs: [],
      revision: store.read().revision)
    let competing = MailboxWorker(mailbox: store, profile: "personal")
    await store.raceRead("id,body") {
      try await competing.refresh(allowBackfill: { false })
      throw MailboxFailure.unavailable
    }
    await #expect(throws: MailboxFailure.invalidated) { try await worker.reader(hit, in: inbox) }
    await store.offline()
    #expect(
      try await worker.reader(photo, in: inbox).rich?.inlineImages[0]?.source == online.source)
  }

  // Its clock stands at the fixture's newest message.
  private func recentWorker(_ store: Outlook) async throws -> MailboxWorker {
    let seeding = MailboxWorker(mailbox: store, profile: "personal")
    try await seeding.refresh(allowBackfill: { false })
    let seeded = try await snapshot(seeding.open(profile: "personal")).rows
    let received = try #require(seeded.first).message.receivedAt
    let newest = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(received)
    let now = Int64(newest.timeIntervalSince1970 * 1000)
    let worker = MailboxWorker(mailbox: store, profile: "personal", now: { now })
    try await worker.refresh(allowBackfill: { false })
    return worker
  }

  @Test(.hangLimit, arguments: ["SPAM", "TRASH"])
  func graphReadsNoTextOfMailThatJustLeftTheInbox(folder: String) async throws {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = try await recentWorker(store)
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder(folder, in: inbox)
    // The Inbox is read first, so its saved row stays until the next synchronization.
    await store.raceRead("delta") { try await store.command(folder == "SPAM" ? "junk" : "delete") }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.folder(folder, in: inbox).map(\.message.subject) == ["Itinerary"])
    let row = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Itinerary" }
    ).message
    while try await worker.prefetchStep() {}
    #expect(await store.body(id: row.id, readOnly: true) == nil)
  }

  @Test(.hangLimit) func graphReadsNoTextOfMailThatHistorySawLeave() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = try await recentWorker(store)
    while try await worker.backfillStep() {}
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await snapshot(inbox).rows.first { $0.message.subject == "Itinerary" }
    ).message
    // The Inbox is synchronized, and its history has yet to ask for changes.
    try await store.command("junk")
    while try await worker.backfillStep() {}
    while try await worker.prefetchStep() {}
    #expect(await store.body(id: row.id, readOnly: true) == nil)
  }

  @Test(.hangLimit) @MainActor func graphSnoozeIgnoresAReplyThatHistorySawLeave() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    while try await worker.backfillStep() {}
    try await store.command("reply")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    // The Inbox still lists the reply when history learns that it left.
    try await store.command("moveReply")
    while try await worker.backfillStep() {}
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    func listed(_ view: MailboxSelection) async throws -> [String] {
      try await worker.saved(view, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
        .filter { $0.hasSuffix("Itinerary") }
    }
    #expect(try await listed(.snoozed) == ["Itinerary"])
    try await worker.refresh()
    while try await worker.backfillStep() {}
    #expect(try await listed(.inboxes).isEmpty)
    // A snoozed Thread stays in Snoozed when its last Inbox message is archived.
    try await store.command("move")
    try await worker.refresh()
    while try await worker.backfillStep() {}
    #expect(try await listed(.snoozed).count == 1)
    try await store.command("reply")
    try await worker.refresh()
    #expect(try await listed(.inboxes) == ["Re: Itinerary"])
    #expect(try await listed(.snoozed).isEmpty)
  }

  @Test(.hangLimit, arguments: ["SPAM", "TRASH"]) @MainActor
  func graphSnoozedLeavesOutMailThatJustLeftTheInbox(folder: String) async throws {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder(folder, in: inbox)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    #expect(try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count == 1)
    // The Inbox is read first, so its saved row stays until the next synchronization.
    await store.raceRead("delta") { try await store.command(folder == "SPAM" ? "junk" : "delete") }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.folder(folder, in: inbox).map(\.message.subject) == ["Itinerary"])
    #expect(try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.isEmpty)
  }

  @Test(.hangLimit, arguments: ["reply", "expire"]) @MainActor
  func graphSnoozedListsWhatNewerMailPushedOutOfTheWindow(arrival: String) async throws {
    let store = try Outlook(messages: 200, pageSize: 50)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
    #expect(rows.count == 200)
    let oldest = try #require(rows.min { $0.message.receivedAt < $1.message.receivedAt })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(oldest, .reply)
    func snoozed() async throws -> [String] {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.map(\.message.id)
    }
    try await store.command(arrival)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == [oldest.message.id])
    while try await worker.backfillStep() {}
    #expect(try await snoozed() == [oldest.message.id])
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedLosesWhatWasDeletedBeforeTheDeltaExpired(pushedOut: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    try await store.command("burst")
    if pushedOut { try await worker.refresh(allowBackfill: { false }) }
    #expect(try await snoozed() == 1)
    try await store.command("delete")
    try await store.command("expire")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == 0)
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedLosesWhatWasDeletedFromArchive(expired: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await worker.organize(.archive, row.source, in: inbox)
    try await worker.reconnect()
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    _ = try await worker.folder("ARCHIVE", in: inbox)
    #expect(try await snoozed() == 1)
    try await store.command("delete")
    if expired { try await store.command("expire") }
    _ = try await worker.folder("ARCHIVE", in: inbox)
    #expect(try await snoozed() == 0)
  }

  enum ArchivedElsewhere: CaseIterable {
    case belowNewerMail, duringASync, duringASyncOfAFullInbox, beforeTheDeltaExpired
    case beforeNewerMail, beforeANewListing, beforeOtherFolders
  }

  // Another device archives a snoozed message, and the Archive has no place for it among its 200
  // newest messages, or is no longer among the folders that this device keeps.
  @Test(.hangLimit, arguments: ArchivedElsewhere.allCases, ["delete", "purgeArchive"]) @MainActor
  func graphSnoozedListsWhatAnotherDeviceArchived(when: ArchivedElsewhere, removal: String)
    async throws
  {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let races = when == .duringASync || when == .duringASyncOfAFullInbox
    let fills = when == .belowNewerMail || when == .beforeTheDeltaExpired || races
    if fills { try await store.command("fillArchive") }
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    func snoozed() async throws -> [String] {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    if races {
      await store.raceRead("delta") { try await store.command("move") }
    } else {
      try await store.command("move")
    }
    if when == .beforeTheDeltaExpired { try await store.command("expire") }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == ["Itinerary"])
    if when == .duringASyncOfAFullInbox { try await store.command("crowd") }
    if !fills && when != .beforeOtherFolders { try await store.command("fillArchive") }
    if when == .beforeANewListing { try await store.command("expire") }
    if when == .beforeOtherFolders {
      try await store.command("folders")
      try await worker.refresh(allowBackfill: { false })
      let folders = try await worker.read().1.labels?.filter { $0.name.hasPrefix("Project") } ?? []
      try #require(folders.count == 8)
      for folder in folders { _ = try await worker.folder(folder.id, in: inbox) }
      #expect(try await worker.read().1.views?.contains { $0.label == "ARCHIVE" } == false)
    }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == ["Itinerary"])
    try await store.command(removal)
    if when == .beforeOtherFolders && removal == "delete" {
      _ = try await worker.folder("ARCHIVE", in: inbox)
    }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed().isEmpty)
  }

  // The new lists of both folders have no place for it.
  @Test(.hangLimit) @MainActor
  func graphSnoozedListsWhatReturnedToAFullInboxBeforeTheDeltaExpired() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    try await store.command("move")
    try await worker.refresh(allowBackfill: { false })
    for command in ["crowd", "moveBack", "expire"] { try await store.command(command) }
    try await worker.refresh(allowBackfill: { false })
    func subjects(_ view: MailboxSelection) async throws -> [String] {
      try await worker.saved(view, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    #expect(try await subjects(.snoozed) == ["Itinerary"])
    try await collections.snooze(row, nil)
    #expect(try await subjects(.inboxes).contains("Itinerary"))
  }

  // The downloaded mail has the message where it was until it is downloaded again.
  @Test(.hangLimit, arguments: ["trash", "delete", "move"], [false, true]) @MainActor
  func graphSnoozedKnowsWhatLeftDownloadedMailBeforeTheDeltaExpired(
    command: String, complete: Bool
  ) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    if complete { while try await worker.backfillStep() {} }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    #expect(try await snoozed() == 1)
    try await store.command(command)
    try await store.command("expire")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == (command == "move" ? 1 : 0))
    while try await worker.backfillStep() {}
    #expect(try await snoozed() == (command == "move" ? 1 : 0))
  }

  // This device never opened the folder, and its history can have read the move first.
  @Test(.hangLimit, arguments: ["move", "junk"], [false, true]) @MainActor
  func graphSnoozedListsWhatMovedToAnUnopenedFolder(command: String, downloadedFirst: Bool)
    async throws
  {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    while try await worker.backfillStep() {}
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    try await store.command(command)
    if downloadedFirst {
      let next = MailboxWorker(mailbox: store, profile: "personal")
      while try await next.backfillStep() {}
    }
    let listed = command == "move" ? 1 : 0
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == listed)
    while try await worker.backfillStep() {}
    #expect(try await snoozed() == listed)
    try await store.command("delete")
    try await worker.refresh()
    while try await worker.backfillStep() {}
    #expect(try await snoozed() == 0)
  }

  // Another client makes the folder after this device read the list of folders, or Microsoft lists
  // it late or never.
  @Test(.hangLimit, arguments: ["list", "move", "moveBack", "delete", "unsnooze"]) @MainActor
  func graphSnoozedFindsWhatMovedToAFolderThatIsNotListed(next: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    try await store.command("moveToUnlisted")
    for _ in 0..<2 {
      try await worker.refresh(allowBackfill: { false })
      for view in [MailboxSelection.snoozed, .unified(.all)] {
        let rows = try await worker.saved(view, in: inbox, query: nil, pins: []).rows
        #expect(!rows.contains { $0.message.subject == "Itinerary" })
      }
      #expect(await store.read().document?.contains("unplacedMail") == true)
    }
    if next == "unsnooze" {
      try await collections.snooze(row, nil)
    } else {
      try await store.command(next)
    }
    try await worker.refresh(allowBackfill: { false })
    let rows = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
    #expect(rows.count == (["delete", "unsnooze"].contains(next) ? 0 : 1))
    #expect(await store.read().document?.contains("unplacedMail") == false)
  }

  // The Archive cannot be read while another client moves the message back and then on.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedLeavesOutTheCopyOfAFolderThatCannotBeRead(expired: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await store.command("move")
    #expect(try await worker.folder("ARCHIVE", in: inbox).map(\.message.id) == [row.message.id])
    try await store.command("failArchive")
    try await store.command("moveBack")
    try await worker.refresh(allowBackfill: { false })
    for command in ["moveToUnlisted", "delete"] {
      try await store.command(command)
      if expired { try await store.command("expire") }
      try await worker.refresh(allowBackfill: { false })
      let rows = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
      #expect(rows.isEmpty, "\(command)")
      let archived = try await worker.saved(.unified(.archive), in: inbox, query: nil, pins: [])
      #expect(archived.rows.isEmpty, "\(command)")
    }
  }

  @Test(.hangLimit) @MainActor
  func graphMailThatCannotBePlacedDoesNotHoldUpTheInbox() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    func listed() async throws -> [InboxMessage] {
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows.map(\.message)
    }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await store.command("moveToUnlisted")
    try await worker.refresh(allowBackfill: { false })
    for command in ["failItem", "reply"] { try await store.command(command) }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await listed().contains { $0.subject == "Re: Itinerary" })
  }

  // The first request for where it went fails, or the one for mail that was just snoozed.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedAsksAgainForMailThatCouldNotBePlaced(snoozedLater: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    func subjects(_ view: MailboxSelection) async throws -> [String] {
      try await worker.saved(view, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    if snoozedLater {
      try await store.command("crowd")
      try await worker.refresh(allowBackfill: { false })
    }
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    if !snoozedLater { try await store.command("moveToUnlisted") }
    for command in ["failItem", "picture"] { try await store.command(command) }
    for _ in 0..<2 {
      try await worker.refresh(allowBackfill: { false })
      #expect(try await subjects(.inboxes).contains("Picture"))
      #expect(try await subjects(.snoozed) == (snoozedLater ? ["Itinerary"] : []))
      #expect(await store.read().document?.contains("unplacedMail") == true)
    }
    for command in ["resumeItem", "list"] { try await store.command(command) }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await subjects(.snoozed) == ["Itinerary"])
    #expect(await store.read().document?.contains("unplacedMail") == false)
  }

  // Newer mail takes its place in the new list of the Inbox, and Microsoft does not say where it is.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphDisplacedMailThatCannotBeReadDoesNotHoldUpTheInbox(snoozed: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    func subjects(_ view: MailboxSelection) async throws -> [String] {
      try await worker.saved(view, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    if snoozed {
      try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
        .snooze(row, .reply)
    }
    for command in ["crowd", "failItem", "failItemInInbox", "expire"] {
      try await store.command(command)
    }
    for command in ["picture", "trip"] {
      try await worker.refresh(allowBackfill: { false })
      #expect(try await subjects(.inboxes).contains("Arrival"))
      #expect(try await subjects(.snoozed) == (snoozed ? ["Itinerary"] : []))
      #expect(await store.read().document?.contains("unplacedMail") == snoozed)
      try await store.command(command)
    }
    try await store.command("resumeItem")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await subjects(.inboxes).contains("Picture"))
    #expect(try await subjects(.snoozed) == (snoozed ? ["Itinerary"] : []))
    #expect(await store.read().document?.contains("unplacedMail") == false)
  }

  // The new list of the Inbox leaves it out, and Microsoft does not say where it is.
  @Test(.hangLimit) @MainActor
  func graphSnoozedLosesDownloadedMailThatLeftBeforeItCouldBePlaced() async throws {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    while try await worker.backfillStep() {}
    let inbox = try await worker.open(profile: "personal")
    func snoozed() async throws -> [String] {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    #expect(try await snoozed() == ["Itinerary"])
    for command in ["trash", "failItem", "expire"] { try await store.command(command) }
    for _ in 0..<2 {
      try await worker.refresh(allowBackfill: { false })
      #expect(try await snoozed() == [])
    }
    for command in ["resumeItem", "moveBack"] { try await store.command(command) }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == ["Itinerary"])
  }

  // Another client trashes it, it is snoozed while this device reads or saves that, and Microsoft
  // does not say where it is.
  @Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
  func graphTrashedMailSnoozedDuringARefreshStaysOutOfTheInbox(saving: Bool, expired: Bool)
    async throws
  {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    func subjects(_ view: MailboxSelection) async throws -> [String] {
      try await worker.saved(view, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    for command in ["trash", "failItem"] + (expired ? ["expire"] : []) {
      try await store.command(command)
    }
    if saving {
      await store.raceCommit { try await collections.snooze(row, .reply) }
    } else {
      await store.raceRead(expired ? "/messages?" : "delta") {
        try await collections.snooze(row, .reply)
      }
    }
    for _ in 0..<2 {
      try await worker.refresh(allowBackfill: { false })
      #expect(try await subjects(.snoozed) == [])
    }
    try await collections.snooze(row, nil)
    #expect(try await !subjects(.inboxes).contains("Itinerary"))
    try await collections.snooze(row, .reply)
    for command in ["resumeItem", "moveBack"] { try await store.command(command) }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await subjects(.snoozed) == ["Itinerary"])
  }

  // The downloaded mail is from before the delta expired, and only the new list has the message, or
  // the one that fills a gap in it.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedKeepsWhatOnlyTheNewListOfTheInboxHad(refilled: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    while try await worker.backfillStep() {}
    let inbox = try await worker.open(profile: "personal")
    for command in ["crowd", "expire"] { try await store.command(command) }
    try await worker.refresh(allowBackfill: { false })
    if refilled {
      try await store.command("thin")
      try await worker.refresh(allowBackfill: { false })
    }
    let oldest = try #require(try await worker.read().1.messages.last)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: [], pages: .max).rows
        .first { $0.message.id == oldest.id })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    func snoozed() async throws -> [String] {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.map(\.message.id)
    }
    for command in ["picture", "trip", "picture"] {
      try await store.command(command)
      try await worker.refresh(allowBackfill: { false })
      #expect(try await snoozed() == [oldest.id])
    }
    while try await worker.backfillStep() {}
    #expect(try await snoozed() == [oldest.id])
  }

  // Another client restores it while this device cannot read the folder that still lists it.
  @Test(.hangLimit, arguments: [("junk", "SPAM"), ("trash", "TRASH")], [false, true]) @MainActor
  func graphSnoozedListsWhatWasRestoredFromAFolderThatCannotBeRead(
    from: (command: String, folder: String), expired: Bool
  ) async throws {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await store.command(from.command)
    #expect(try await worker.folder(from.folder, in: inbox).map(\.message.id) == [row.message.id])
    for command in ["failRemoved", "moveBack"] + (expired ? ["expire"] : []) {
      try await store.command(command)
    }
    try await worker.refresh(allowBackfill: { false })
    let rows = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
    #expect(rows.map(\.message.id) == [row.message.id])
    let pinned = try await worker.saved(.pins, in: inbox, query: nil, pins: [row.source.pinKey])
      .rows
    #expect(pinned.map { $0.message.inView("INBOX") } == [true])
  }

  @Test(.hangLimit) @MainActor func graphDueMailReturnsToTheInboxAfterOlderMailIsRead() async throws
  {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    func listed() async throws -> MailboxProjection.Row? {
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" }
    }
    let row = try #require(try await listed())
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    try await store.command("crowd")
    try await worker.refresh(allowBackfill: { false })
    while try await worker.backfillStep() {}
    let unread = try #require(await worker.savedInbox().unread)
    try await collections.snooze(row, nil)
    for command in ["picture", "move"] {
      #expect(try await listed() != nil)
      #expect(await worker.savedInbox().unread == unread + 1)
      try await store.command(command)
      try await worker.refresh(allowBackfill: { false })
    }
    #expect(try await listed() == nil)
    #expect(await worker.savedInbox().unread == unread)
  }

  // The Inbox is read first and has the message again when the Archive's new list leaves it out.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedLosesWhatReturnedToTheInboxBeforeItWasDeleted(snoozedLater: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh()
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    while try await worker.backfillStep() {}
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    if !snoozedLater { try await collections.snooze(row, .reply) }
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    try await store.command("move")
    try await worker.refresh(allowBackfill: { false })
    try await store.command("moveBack")
    try await store.command("expire")
    try await worker.refresh(allowBackfill: { false })
    if snoozedLater { try await collections.snooze(row, .reply) }
    #expect(try await snoozed() == 1)
    try await store.command("deleteFromInbox")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == 0)
  }

  // Another device moves or deletes it, and it is snoozed here while this device reads or saves
  // what changed.
  @Test(
    .hangLimit, arguments: ["move", "delete"],
    [(false, false), (false, true), (true, false), (true, true)])
  @MainActor
  func graphSnoozedListsWhatWasSnoozedWhileTheExpiredDeltaWasRead(
    command: String, when: (saving: Bool, downloaded: Bool)
  ) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("ARCHIVE", in: inbox)
    if when.downloaded { while try await worker.backfillStep() {} }
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    for command in [command, "fillArchive", "expire"] { try await store.command(command) }
    if when.saving {
      await store.raceCommit { try await collections.snooze(row, .reply) }
    } else {
      await store.raceRead("delta") { try await collections.snooze(row, .reply) }
    }
    try await worker.refresh(allowBackfill: { false })
    let rows = try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows
    #expect(rows.map(\.message.subject) == (command == "move" ? ["Itinerary"] : []))
  }

  @Test(.hangLimit) @MainActor
  func graphSnoozedListsWhatALocalArchiveDisplaced() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
    let row = try #require(rows.first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await store.command("move")
    try await store.command("nearlyFillArchive")
    try await store.command("picture")
    #expect(try await worker.folder("ARCHIVE", in: inbox).count == 200)
    try await worker.refresh(allowBackfill: { false })
    func snoozed() async throws -> [String] {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.map(\.message.subject)
    }
    #expect(try await snoozed() == ["Itinerary"])
    let picture = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Picture" })
    try await worker.organize(.archive, picture.source, in: inbox)
    try await worker.reconnect()
    let archive = try await worker.read().1.views?.first { $0.label == "ARCHIVE" }
    #expect(archive?.messages.contains { $0.id == row.message.id } == false)
    #expect(try await snoozed() == ["Itinerary"])
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == ["Itinerary"])
  }

  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func graphSnoozedLosesDownloadedMailWithItsFolder(duringASync: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh()
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    if duringASync { _ = try await worker.folder("ARCHIVE", in: inbox) }
    try await store.command("move")
    try await worker.refresh()
    while try await worker.backfillStep() {}
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    #expect(try await snoozed() == 1)
    if duringASync {
      await store.raceRead("delta") { try await store.command("purgeArchive") }
    } else {
      try await store.command("purgeArchive")
    }
    try await worker.refresh(allowBackfill: { false })
    #expect(try await snoozed() == 0)
    let history = try await worker.read().1.graphHistory
    #expect(history?.folders.contains { $0.folder == "ARCHIVE" } == false)
  }

  @Test(.hangLimit) @MainActor
  func graphSnoozedLosesWhatHistorySawLeaveArchive() async throws {
    let store = try Outlook(messages: 200, pageSize: 50, junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await store.command("fillArchive")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    _ = try await worker.folder("ARCHIVE", in: inbox)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await store.command("move")
    try await worker.refresh(allowBackfill: { false })
    func snoozed() async throws -> Int {
      try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.count
    }
    func archive() async throws -> GraphHistory.Folder? {
      try await worker.read().1.graphHistory?.folders.first { $0.folder == "ARCHIVE" }
    }
    while try await archive()?.link == nil { #expect(try await worker.backfillStep()) }
    #expect(try await snoozed() == 1)
    try await store.command("junkArchived")
    // The next start asks for the changes of every folder again before it downloads more.
    let next = MailboxWorker(mailbox: store, profile: "personal")
    while try await archive()?.history.changes.contains(where: {
      $0.id == row.message.id && $0.message == nil
    }) != true { try #require(try await next.backfillStep()) }
    // Only the Archive's history has it, and older mail is still to come.
    let folders = try await worker.read().1.graphHistory?.folders
    let other = folders?.first { $0.folder == "INBOX" }
    #expect(other?.history.changes.contains { $0.id == row.message.id } == false)
    repeat { #expect(try await snoozed() == 0) } while try await next.backfillStep()
  }

  @Test(.hangLimit) @MainActor
  func graphUnsnoozedMailThatHistorySawLeaveStaysOutOfTheInbox() async throws {
    let store = try Outlook(messages: 200, pageSize: 50, junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    func rows(_ view: MailboxSelection) async throws -> [MailboxProjection.Row] {
      try await worker.saved(view, in: inbox, query: nil, pins: []).rows
        .filter { $0.message.subject == "Itinerary" }
    }
    func history() async throws -> GraphHistory.Folder? {
      try await worker.read().1.graphHistory?.folders.first { $0.folder == "INBOX" }
    }
    let row = try #require(try await rows(.inboxes).first)
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    try await store.command("crowd")
    try await worker.refresh(allowBackfill: { false })
    while try await history()?.link == nil { #expect(try await worker.backfillStep()) }
    #expect(try await rows(.snoozed).count == 1)
    try await store.command("junk")
    // The next start asks for the changes of every folder again before it downloads more.
    let next = MailboxWorker(mailbox: store, profile: "personal")
    while try await history()?.history.changes.contains(where: {
      $0.id == row.message.id && $0.message == nil
    }) != true { try #require(try await next.backfillStep()) }
    let unread = await worker.unreadInbox()
    try await collections.snooze(row, nil)
    #expect(try await rows(.inboxes).isEmpty)
    #expect(await worker.unreadInbox() == unread)
  }

  @Test(.hangLimit) @MainActor func graphJunkListsNoSnoozedMailBelowItsNewest() async throws {
    let store = try Outlook(junk: true)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await store.command("fillJunk")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.folder("SPAM", in: inbox)
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await store.command("junk")
    #expect(try await worker.folder("SPAM", in: inbox).count == 200)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.folder("SPAM", in: inbox).count == 200)
    #expect(try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.isEmpty)
  }

  @Test(.hangLimit) @MainActor
  func graphSnoozeEndsAtAReplyThatAnotherProcessSavesDuringASync() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Itinerary" })
    try await MailCollections(Collections(store.scope), profile: "personal", workers: [worker])
      .snooze(row, .reply)
    try await waitUntil { await !worker.snoozesUnexamined }
    try await store.command("read")
    await store.raceRead("delta") {
      try await store.command("reply")
      try await MailboxWorker(mailbox: store, profile: "personal")
        .refresh(allowBackfill: { false })
      try await store.command("moveReply")
    }
    try await worker.refresh(allowBackfill: { false })
    let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
    #expect(rows.contains { $0.message.subject == "Itinerary" })
    #expect(!rows.contains { $0.message.subject == "Re: Itinerary" })
  }

  @Test(.hangLimit) @MainActor
  func graphReplyBelowTheWindowEndsASnoozeBeforeHistoryIsRead() async throws {
    let store = try Outlook(messages: 200, pageSize: 50)
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(
      try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
        .first { $0.message.subject == "Synthetic message 199" })
    #expect(row.message.conversation == "conversation-200")
    let collections = MailCollections(
      Collections(store.scope), profile: "personal", workers: [worker])
    try await collections.snooze(row, .reply)
    try await store.command("burst")
    try await worker.refresh(allowBackfill: { false })
    let rows = try await worker.saved(.inboxes, in: inbox, query: nil, pins: []).rows
    #expect(rows.contains { $0.message.subject == "Re: Synthetic message 199" })
    #expect(try await worker.saved(.snoozed, in: inbox, query: nil, pins: []).rows.isEmpty)
  }

  @Test(.hangLimit) func graphReadsRecentTextAheadWithoutFiles() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    try await store.command("bodies")
    let worker = try await recentWorker(store)
    let inbox = try await worker.open(profile: "personal")
    while try await worker.prefetchStep() {}
    let rows = try await snapshot(inbox).rows
    let styled = try #require(rows.first { $0.message.subject == "Styled" })
    #expect(styled.preview == "Hello & welcome")
    // A draft can still change under the same ID.
    let draft = try #require(rows.first { $0.message.subject == "Unsent" })
    #expect(draft.preview == "Provider text")
    #expect(await store.body(id: draft.message.id, readOnly: true) == nil)
    #expect(await store.fileReads == 0)
    #expect(await !store.urls.contains { $0.contains("/attachments") })
    let reads = await store.bodyReads
    #expect(try await worker.reader(styled, in: inbox).plainText == "Hello & welcome")
    #expect(await store.bodyReads == reads)
    // An open reads the image that was left out.
    let photo = try #require(rows.first { $0.message.subject == "Photo" })
    #expect(try await worker.reader(photo, in: inbox).rich?.inlineImages[0] != nil)
    #expect(await store.fileReads == 1)
  }

  @Test(.hangLimit, arguments: SavedDraft.allCases)
  func aSentDraftInTheInboxIsReadAheadAgain(saved: SavedDraft) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let opener = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await opener.open(profile: "personal")
    try await opener.refresh(allowBackfill: { false })
    let rows = try await snapshot(window).rows
    let draft = try #require(rows.first { $0.message.subject == "Unsent" })
    #expect(try await opener.reader(draft, in: window).plainText == "Unsent text")
    let received = try #require(rows.first { $0.message.subject == "Itinerary" })
    _ = try await opener.reader(received, in: window)
    if saved == .unmarked {
      for row in [draft, received] { try await unmark(row.message.id, in: store) }
    }
    let copy = try #require(await store.body(id: received.message.id, readOnly: true))
    #expect(copy.contains("plan.pdf"))
    try await store.command("send")
    try await store.command("returnSent")

    let worker = try await recentWorker(store)
    let inbox = try await worker.open(profile: "personal")
    while try await worker.prefetchStep() {}
    let listed = try await snapshot(inbox).rows
    #expect(listed.first { $0.message.subject == "Unsent" }?.preview == "Sent text")
    #expect(listed.first { $0.message.subject == "Itinerary" }?.preview == "Synthetic body.")
    // Its files stay on the device.
    #expect(await store.body(id: received.message.id, readOnly: true) == copy)
  }

  // The open searches hear of all the bodies together, but a new one can start before that.
  @Test(.hangLimit) func noSearchUsesADraftsTextThatReadingAheadReplaced() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    try await store.command("bodies")
    let opener = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await opener.open(profile: "personal")
    try await opener.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(window).rows.first { $0.message.subject == "Unsent" })
    let id = draft.message.id
    #expect(try await opener.reader(draft, in: window).plainText == "Unsent text")
    try await store.command("send")
    try await store.command("returnSent")

    let worker = try await recentWorker(store)
    try await worker.readTexts([id])
    guard case .read("UNSENT TEXT\n", _, _) = worker.texts[id] else {
      Issue.record("The draft's text was not read"); return
    }
    var more = true
    while more, await store.body(id: id, readOnly: true)?.contains("Sent text") != true {
      more = try await worker.prefetchStep()
    }
    #expect(more && worker.texts[id] == nil)
    try await worker.readTexts([id])
    guard case .read("SENT TEXT\n", _, _) = worker.texts[id] else {
      Issue.record("The sent text was not read"); return
    }
  }

  @Test(.hangLimit, arguments: ["sendEmpty", "sendFile"])
  func aDraftSentEmptyIsReadAheadWithoutItsOldText(send: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let opener = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await opener.open(profile: "personal")
    try await opener.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(window).rows.first { $0.message.subject == "Unsent" })
    #expect(try await opener.reader(draft, in: window).plainText == "Unsent text")
    try await store.command(send)
    try await store.command("returnSent")

    let worker = try await recentWorker(store)
    let inbox = try await worker.open(profile: "personal")
    while try await worker.prefetchStep() {}
    await store.offline()
    let sent = try #require(
      try await snapshot(inbox).rows.first { $0.message.id == draft.message.id })
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reader(sent, in: inbox) }
    // So a search does not say that it can be read offline.
    let id = sent.message.id
    let saved = try #require(try await worker.savedBodies([id]))
    #expect(saved == [id])
    try await worker.readTexts([id])
    #expect(await worker.hasBody(id, in: saved) == false)
  }

  @Test(.hangLimit) func aSearchPromisesAMessageWithOnlyAFileOffline() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    for command in ["unsent", "sendFile", "returnSent"] { try await store.command(command) }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Unsent" })
    _ = try await worker.presentation(row, in: inbox) { NoImages() }
    let id = row.message.id
    try await worker.readTexts([id])
    #expect(await worker.hasBody(id, in: [id]) == true)
    await store.offline()
    let reader = try await worker.presentation(row, in: inbox, actions: false) { NoImages() }
    #expect(reader.body.isEmpty && reader.attachments.count == 1)
  }

  @Test(.hangLimit) func searchesLearnThatReadingAheadDroppedTheDraftsText() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let opener = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await opener.open(profile: "personal")
    try await opener.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(window).rows.first { $0.message.subject == "Unsent" })
    #expect(try await opener.reader(draft, in: window).plainText == "Unsent text")
    try await store.command("send")
    try await store.command("returnSent")

    let worker = try await recentWorker(store)
    let saves = await worker.bodySaves
    await store.refuseNextCache(.full)
    #expect(try await !worker.prefetchStep())
    #expect(await store.body(id: draft.message.id, readOnly: true)?.contains("excluded") == true)
    #expect(await worker.bodySaves == saves + 1)
  }

  @Test(.hangLimit) func anOpenThatJoinsARefusedReadShowsTheSavedText() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("unsent")
    let opener = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await opener.open(profile: "personal")
    try await opener.refresh(allowBackfill: { false })
    let draft = try #require(
      try await snapshot(window).rows.first { $0.message.subject == "Unsent" })
    let id = draft.message.id
    #expect(try await opener.reader(draft, in: window).plainText == "Unsent text")
    try await store.command("send")
    try await store.command("returnSent")

    let worker = try await recentWorker(store)
    let inbox = try await worker.open(profile: "personal")
    let sent = try #require(try await snapshot(inbox).rows.first { $0.message.id == id })
    let open = Mutex<Task<String, any Error>?>(nil)
    await store.raceRead("messages/\(id)?$select=id,body") {
      let joining = Task { try await worker.reader(sent, in: inbox).plainText }
      open.withLock { $0 = joining }
      try await waitUntil { await worker.opening[id] != nil }
      throw MailboxFailure.authorizationRequired
    }
    await #expect(throws: MailboxFailure.authorizationRequired) {
      while try await worker.prefetchStep() {}
    }
    let reads = await store.bodyReads
    #expect(try await #require(open.withLock { $0 }).value == "Unsent text")
    #expect(await store.bodyReads == reads)
  }

  @Test(.hangLimit) func graphTextOverTheLimitKeepsItsPreview() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("huge")
    let worker = try await recentWorker(store)
    #expect(try await !worker.prefetchStep())
    let huge = try #require(try await snapshot(worker.open(profile: "personal")).rows.first)
    #expect(huge.message.subject == "Huge")
    #expect(!huge.preview.isEmpty && huge.preview == huge.message.preview)
    #expect(await store.body(id: huge.message.id, readOnly: true) == nil)
  }

  @Test(.hangLimit) func graphCalendarFailureKeepsInlineImageAndRetries() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Photo" })
    await store.raceRead("/$value") { throw MailboxFailure.unavailable }
    let partial = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(partial.body.rich?.inlineImages[0] != nil && partial.attachmentFailure == nil)
    #expect(partial.attachmentListFailure == nil)
    #expect(await store.body(id: row.message.id, readOnly: true) == nil)
    let refreshed = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(refreshed.body.rich?.inlineImages[0] != nil && refreshed.invitation?.uid == "project")
    #expect(await store.bodyReads == 2)
  }

  // #4732: a saved copy without a list learns that the message has no files, also when its image or
  // invitation does not load.
  @Test(.hangLimit, arguments: ["/attachments?", "/$value"])
  func graphKeepsThatAMessageHasNoFiles(failing: String) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Photo" })
    let id = row.message.id
    try await store.cache(
      #"{"version":2,"id":"\#(id)","html":"<p>Look</p><img src=\"cid:picture\">"}"#, id: id,
      protectedIDs: [], revision: store.read().revision)
    await store.raceRead(failing) { throw MailboxFailure.unavailable }
    let online = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(online.attachmentListFailure == nil)
    await store.raceRead("id,body") { throw MailboxFailure.unavailable }
    let offline = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(offline.body.preview == "Look" && offline.attachmentListFailure == nil)
    // The next open still reads what did not load.
    let whole = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(whole.body.rich?.inlineImages[0] != nil && whole.invitation?.uid == "project")
  }

  // #4732: the same for a message that shows nothing but the image of its saved copy.
  @Test(.hangLimit) func graphKeepsThatAPictureHasNoFiles() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("picture")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Picture" })
    let id = row.message.id
    let older = CachedBody(
      version: 2, id: id, text: nil, html: #"<img src="cid:picture">"#, excluded: nil,
      images: .init(admitted: [
        .init(contentId: "picture", mimeType: "image/png", data: png, width: 2, height: 2)
      ]), attachments: nil, headers: nil)
    try await store.cache(
      String(decoding: JSONEncoder().encode(older), as: UTF8.self), id: id, protectedIDs: [],
      revision: store.read().revision)
    for failing in ["/attachments?", "id,body"] {
      await store.raceRead(failing) { throw MailboxFailure.unavailable }
      let reader = try await worker.presentation(row, in: inbox) { NoImages() }
      #expect(reader.body.rich?.inlineImages[0] != nil && reader.attachmentListFailure == nil)
    }
    // The saved copy can make room for others while the image is on the screen.
    let shown = try await #require(CachedBody.decode(store.exportBody(id: id), id: id))
      .presentation().body
    for actions in [true, false] {
      try await store.cache(
        #"{"version":2,"id":"\#(id)","excluded":true}"#, id: id, protectedIDs: [],
        revision: store.read().revision)
      await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
      if actions {
        let retried = try await worker.presentation(row, in: inbox, keeping: shown) { NoImages() }
        #expect(retried.body.rich?.inlineImages[0] != nil && retried.attachmentListFailure == nil)
      } else {
        let retried = try await worker.text(row, in: inbox, keeping: shown)
        #expect(retried.body.rich?.inlineImages[0] != nil && retried.listFailure == nil)
      }
    }
  }

  // #4732: the saved copy knows the files of a meeting whose invitation did not load. They stay
  // known when the next open cannot list them.
  @Test(.hangLimit) func graphKeepsTheKnownFilesOfAMeeting() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Meeting" })
    let id = row.message.id
    try await store.cache(
      #"{"version":2,"id":"\#(id)","text":"Join us"}"#, id: id, protectedIDs: [],
      revision: store.read().revision)
    await store.raceRead("/$value") { throw MailboxFailure.unavailable }
    let first = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(first.attachments.count == 1 && first.attachmentListFailure == nil)
    await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
    let second = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(second.attachments.map(\.name) == first.attachments.map(\.name))
    #expect(second.attachmentListFailure == nil && !second.attachmentInventoryComplete)
  }

  // #4732: another client can save an empty list beside the invitation of an inline file, so a
  // read whose own calendar fails shows none.
  @Test(.hangLimit) func graphShowsNoSavedInvitationWhenItsReadFails() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Meeting" })
    let id = row.message.id
    let other = try await worker.presentation(row, in: inbox) { NoImages() }.calendar
    let older = CachedBody(
      version: 2, id: id, text: "Join us", html: nil, excluded: nil, images: nil, attachments: [],
      calendar: other, headers: nil)
    try await store.cache(
      String(decoding: JSONEncoder().encode(older), as: UTF8.self), id: id, protectedIDs: [],
      revision: store.read().revision)
    await store.raceRead("/$value") { throw MailboxFailure.unavailable }
    let reader = try await worker.presentation(row, in: inbox, calendar: other) { NoImages() }
    #expect(reader.attachments.count == 1 && reader.invitation == nil)
  }

  // #4732: another client lists files without the identifiers that their downloads check, so they
  // do not show. An empty list needs none, and an inline image that it lists is not a file here.
  @Test(.hangLimit, arguments: ["0.1", "0.0.2", nil], [true, false])
  func graphShowsOnlyIdentifiedFilesOfAnotherClient(locator: String?, complete: Bool) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first { $0.message.subject == "Meeting" })
    let id = row.message.id
    let files = locator.map {
      [ReceivedAttachment(locator: $0, name: "plan", mimeType: "image/png", size: 3)]
    }
    let older = CachedBody(
      version: 2, id: id, text: "Join us", html: nil, excluded: nil, images: nil,
      attachments: complete ? files ?? [] : nil, headers: ActionHeaders([:]),
      listed: complete ? nil : files ?? [])
    try await store.cache(
      String(decoding: JSONEncoder().encode(older), as: UTF8.self), id: id, protectedIDs: [],
      revision: store.read().revision)
    await store.raceRead("id,body") { throw MailboxFailure.unavailable }
    let reader = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(reader.body.plainText == "Join us" && reader.attachments.isEmpty)
    #expect(reader.attachmentListFailure == (locator == "0.1" ? .unavailable : nil))
  }

  // #4732: other clients can have saved an invitation that is not the message's own. It never
  // shows, in whichever order the requests of the first read and of Try Again fail.
  // The inline calendar without a name is not among the files.
  @Test(
    .hangLimit, arguments: ["application/ics", "application/pdf"],
    [["/attachments?", "id,body"], ["id,body", "/attachments?"]])
  @MainActor
  func graphDropsAnInvitationOfAnotherFile(listed: String, failing: [String]) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    try await store.command("bodies")
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let rows = try await snapshot(inbox).rows
    let row = try #require(rows.first { $0.message.subject == "Oversized" })
    let meeting = try #require(rows.first { $0.message.subject == "Meeting" })
    let other = try #require(
      try await worker.presentation(meeting, in: inbox) { NoImages() }.calendar)
    let id = row.message.id
    let older = CachedBody(
      version: 2, id: id, text: "Join us", html: nil, excluded: nil, images: nil,
      attachments: [
        .init(locator: "0.1", name: "other", mimeType: listed, size: 200)
      ], calendar: other, headers: ActionHeaders([:]), draft: false)
    try await store.cache(
      String(decoding: JSONEncoder().encode(older), as: UTF8.self), id: id, protectedIDs: [],
      revision: store.read().revision)

    let model = InboxModel(workers: [worker])
    model.transfer = { NoImages() }
    let observing = Task { await model.observe(profile: "personal", query: "") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.rows.isEmpty == false }
    await store.raceRead(failing[0]) { throw MailboxFailure.unavailable }
    model.select(try #require(model.snapshot?.rows.first { $0.id.message == id }).id)
    let open = try #require(model.open)
    try await waitUntil { open.presentation != nil }
    #expect(model.attachmentFailure(of: open) == .unavailable)
    #expect(open.presentation?.invitation == nil)
    let preview = try #require(open.body?.preview)
    func shown() async -> String { await worker.readerPreview(id) ?? row.message.preview }
    let listed = await shown()
    #expect(preview.hasPrefix(listed))
    // The other text, which these failures bring, does not show, so the list keeps its preview.
    await store.raceRead(failing[1]) { throw MailboxFailure.unavailable }
    let text = try await worker.text(row, in: inbox, keeping: open.body)
    #expect(text.listFailure == .unavailable && text.body.preview == preview)
    #expect(await shown() == listed)
    await store.raceRead(failing[1]) { throw MailboxFailure.unavailable }
    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    #expect(model.attachmentFailure(of: open) == .unavailable)
    #expect(open.presentation?.invitation == nil)
    #expect(open.body?.preview == preview)
    #expect(await shown() == listed)
    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    #expect(model.attachmentFailure(of: open) == nil)
    #expect(open.presentation?.attachments.count == 2 && open.presentation?.invitation == nil)
  }

  @Test(.hangLimit) func graphLatePartialReadPreservesCompleteCopy() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first)
    await store.raceRead("/attachments?") {
      let complete = try await worker.presentation(row, in: inbox) { NoImages() }
      #expect(complete.attachments.count == 2)
      throw MailboxFailure.unavailable
    }
    let partial = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(partial.attachmentFailure == .unavailable)
    await store.offline()
    let offline = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(offline.attachments.count == 2)
  }

  @Test(.hangLimit) func graphPartialActionRefreshPreservesCache() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first)
    let id = row.message.id
    let reader = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(reader.attachments.count == 2)
    let cached = try #require(await store.body(id: id, readOnly: true))
    var old = try #require(
      try JSONSerialization.jsonObject(with: Data(cached.utf8)) as? [String: Any])
    old.removeValue(forKey: "headers")
    let document = String(decoding: try JSONSerialization.data(withJSONObject: old), as: UTF8.self)
    try await store.cache(document, id: id, protectedIDs: [], revision: store.read().revision)
    try await store.command("denyFiles")
    let partial = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(
      partial.attachmentFailure == .authorizationRequired
        && partial.attachments == reader.attachments && partial.attachmentListFailure == nil)
    await store.offline()
    let offline = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(offline.attachments == reader.attachments)
  }

  @Test(.hangLimit) func anOlderCopyStillForwardsWithoutAnAnswer() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first)
    _ = try await worker.presentation(row, in: inbox) { NoImages() }
    try await unmark(row.message.id, in: store)
    let reads = await store.bodyReads
    await store.raceRead("id,body") { throw MailboxFailure.unavailable }
    let reader = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(await store.bodyReads == reads + 1)
    #expect(reader.attachmentInventoryComplete && reader.attachments.count == 2)
  }

  /// What the local copy of a message records about its attachments.
  enum SavedFiles: CaseIterable { case missing, unidentified, none, listed }

  @Test(.hangLimit, arguments: SavedFiles.allCases) @MainActor
  func mobileForwardNeedsAKnownAttachmentListOffline(files: SavedFiles) async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let window = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(window).rows.first)
    let id = row.message.id
    let online = try await worker.presentation(row, in: window) { NoImages() }
    #expect(online.attachments.count == 2)
    let saved = try #require(await store.body(id: id, readOnly: true))
    var copy = try #require(
      try JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any])
    switch files {
    case .missing: copy.removeValue(forKey: "attachments")
    case .unidentified:
      let listed = try #require(copy["attachments"] as? [[String: Any]])
      copy["attachments"] = listed.map { $0.filter { $0.key != "providerID" } }
    case .none: copy["attachments"] = [[String: Any]]()
    case .listed: break
    }
    let document = String(decoding: try JSONSerialization.data(withJSONObject: copy), as: UTF8.self)
    try await store.cache(document, id: id, protectedIDs: [], revision: store.read().revision)
    await store.offline()

    let scene = MobileScene(
      connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
      drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
      transfer: { NoImages() })
    let inbox = scene.inbox
    let observing = Task { await inbox.observe(profile: "personal") }
    defer { observing.cancel() }
    try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
    inbox.select(try #require(inbox.snapshot?.rows.first { $0.message.id == id }).id)
    try await waitUntil { inbox.presentation != nil || inbox.readerFailed }
    try #require(scene.canRespond)

    let known = files == .none || files == .listed
    #expect(inbox.open?.attachmentFailure == (known ? nil : .unavailable))
    scene.respond(.forward)
    #expect(scene.forwardRefused != known && scene.opening == known)
    try await waitUntil { !scene.opening }
    #expect(!scene.failure && (scene.composer != nil) == known)
    let forwarded = scene.composer?.draft.attachments?.map(\.name) ?? []
    #expect(forwarded == (files == .listed ? ["plan.pdf", "ordinary.png"] : []))
    scene.retire()
  }

  // #4732: the reader says that the files are missing until a read lists them.
  @Test(.hangLimit) @MainActor func missingAttachmentsLoadAgainBesideTheirText() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let model = InboxModel(workers: [worker])
    model.transfer = { NoImages() }
    // A search result belongs to one mailbox revision, so a commit ends its reads.
    let observing = Task { await model.observe(profile: "personal", query: "Itinerary") }
    defer { observing.cancel() }
    try await waitUntil { model.snapshot?.rows.isEmpty == false }

    await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
    let row = try #require(model.snapshot?.rows.first)
    try #require(row.readerRevision != nil)
    model.select(row.id)
    let open = try #require(model.open)
    try await waitUntil { open.presentation != nil }
    let text = try #require(open.body?.plainText)
    #expect(model.attachmentFailure(of: open) == .unavailable)

    // The provider now asks for a sign-in. The text and its reader stay meanwhile.
    let first = open.presentation
    try await store.command("denyFiles")
    model.loadAttachments(of: open)
    #expect(open.loadingAttachments && open.body?.plainText == text)
    try await waitUntil { !open.loadingAttachments }
    #expect(model.attachmentFailure(of: open) == .authorizationRequired)
    #expect(open.presentation === first && open.body?.plainText == text && !open.failed)

    // A commit during the read restarts it, and must not end it without the files.
    let before = await store.bodyReads
    await store.raceRead("/attachments?") {
      try await store.command("categorize")
      try await worker.refresh(allowBackfill: { false })
    }
    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    #expect(await store.bodyReads == before + 2)
    #expect(open.presentation !== first)
    #expect(model.attachmentFailure(of: open) == nil && open.body?.plainText == text)
    #expect(open.presentation?.attachments.map(\.name) == ["plan.pdf", "ordinary.png"])
    let reads = await store.bodyReads
    model.loadAttachments(of: open)
    #expect(!open.loadingAttachments)
    #expect(await store.bodyReads == reads)
  }

  // The Mac window reads the text alone and gives its reader no transfer.
  @Test(.hangLimit) @MainActor func macSaysThatAttachmentsAreMissing() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    let observing = Task { await inbox.observe() }
    defer { observing.cancel() }
    let model = inbox.model
    try await waitUntil { model.snapshot?.rows.isEmpty == false }

    await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
    model.select(try #require(model.snapshot?.rows.first).id)
    let open = try #require(model.open)
    try await waitUntil { open.body != nil }
    let text = open.body?.plainText
    #expect(model.attachmentFailure(of: open) == .unavailable && open.presentation == nil)

    await store.raceRead("/attachments?") { throw MailboxFailure.unavailable }
    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    #expect(model.attachmentFailure(of: open) == .unavailable && open.body?.plainText == text)

    model.loadAttachments(of: open)
    try await waitUntil { !open.loadingAttachments }
    #expect(model.attachmentFailure(of: open) == nil && open.body?.plainText == text)
  }

  @Test(.hangLimit) func graphOpenSurvivesUnrelatedHistoryCommit() async throws {
    let store = try Outlook()
    defer { Task { await store.close() } }
    let worker = MailboxWorker(mailbox: store, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    try await worker.refresh(allowBackfill: { false })
    let row = try #require(try await snapshot(inbox).rows.first)
    let revision = await store.read().revision
    let started = AsyncStream<Void>.makeStream()
    let received = AsyncStream<Void>.makeStream()
    await store.raceCommit {
      started.continuation.finish()
      for await _ in received.stream {}
    }
    let backfill = Task { try await worker.backfillStep() }
    for await _ in started.stream {}
    await store.raceRead("id,body") {
      received.continuation.finish()
      _ = try await backfill.value
    }
    #expect(try await worker.reader(row, in: inbox).plainText.contains("Synthetic body."))
    #expect(try await snapshot(inbox).revision.number > revision.number)
    #expect(await store.body(id: row.message.id, readOnly: true) != nil)
  }

  @Test(.hangLimit) func graphRefillLeavesArrivalsForTheirDeltaPage() async throws {
    let store = try Outlook(messages: 200, pageSize: 50)
    defer { Task { await store.close() } }
    let arrivals = Mutex([String]())
    let worker = MailboxWorker(
      mailbox: store, profile: "personal",
      arrived: { rows in
        arrivals.withLock { $0 += rows.map(\.subject) }
      })
    try await worker.refresh(allowBackfill: { false })
    try await store.command("refill")
    try await worker.refresh(allowBackfill: { false })
    #expect(arrivals.withLock { $0 } == ["New arrival"])
  }

  @Test(.hangLimit) func graphLostMoveAndLateSearch() async throws {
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
    #expect(reader.attachments.map(\.name) == ["plan.pdf", "ordinary.png"])
    let reopenedReader = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(reopenedReader.attachments == reader.attachments)
    #expect(await store.bodyReads == 2)
    #expect(await store.fileReads == 0)
    #expect(try await reader.download(at: 1) == "ordinary.png")
    #expect(await store.fileReads == 1)
    #expect(try await reader.download(at: 0) == "plan.pdf")
    #expect(await store.bytes == Data([1, 2, 3]))
    try await store.command("replaceFile")
    await #expect(throws: MailboxFailure.invalidated) { try await reopenedReader.download(at: 0) }
    #expect(await store.fileReads == 2)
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
    await #expect(throws: MailboxFailure.invalidated) {
      try await worker.organize(.read, result, in: inbox)
    }
    try await store.command("lost")
    await store.raceRead("$search") {
      _ = try await worker.archive(row, in: inbox)
      await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
    }
    await #expect(throws: MailboxFailure.conflict) {
      try await worker.search("Itinerary", in: inbox)
    }
    let writes = await store.writes
    let next = MailboxWorker(mailbox: store, profile: "personal")
    let reopened = try await next.open(profile: "personal")
    try await next.reconnect()
    let settled = try await snapshot(reopened)
    #expect(settled.pending == 0 && !settled.rows.contains { $0.message.id == row.message.id })
    #expect(await store.writes == writes)
    #expect(
      try await next.search("Itinerary", in: reopened).first?.message.labels.first == "ARCHIVE")
    try await store.command("validate")
  }
#endif
