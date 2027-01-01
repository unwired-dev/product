import Foundation
import MailDomain
import Synchronization
import Testing

@testable import MailEngine

@Suite struct PrefetchTests {
  // The fixture's mail arrives one second apart from here.
  private static let first: Int64 = 1_797_242_400_000
  private static let day: Int64 = 86_400_000

  private struct NoImages: RemoteImages {
    func image(_ url: URL) async throws(MailboxFailure) -> Data? { nil }
  }

  private func worker(_ gmail: Gmail, days: Int64 = 1) -> MailboxWorker {
    MailboxWorker(
      mailbox: gmail, profile: "personal", now: { Self.first + days * Self.day })
  }

  // A new window lists the mailbox as it is now.
  private func previews(_ worker: MailboxWorker) async throws -> [String] {
    try await snapshot(worker.open(profile: "personal")).rows.map(\.preview)
  }

  @Test(.hangLimit) func unopenedMailListsTheTextItsReaderShows() async throws {
    let gmail = Gmail(count: 4)
    await gmail.supplyHTML(
      "4", #"<div style="display:none">Hidden</div><img src="cid:logo"><p>Big sale today</p>"#)
    await gmail.preview("4", as: "Hidden Big sale today")
    await gmail.preview("3", as: "Invoice")
    // The oldest message arrived before the last 30 days.
    await gmail.received("1", at: -40 * 86400)
    await gmail.preview("1", as: "Hidden offer")
    let worker = worker(gmail)
    // Nothing is read before the first synchronization.
    #expect(try await !worker.prefetchStep())
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    #expect(
      try await previews(worker) == ["Hidden Big sale today", "Invoice", "", "Hidden offer"])
    let checks = await gmail.deviceChecks
    while try await worker.prefetchStep() {}

    // Unwired's server hears of no single message, only of the read and the save at the end.
    #expect(await gmail.deviceChecks == checks + 2)
    #expect(await gmail.bodiesRead == ["4", "3", "2"])
    let shown = ["Big sale today", "Invoice", "Invoice 2", "Hidden offer"]
    #expect(try await snapshot(inbox).rows.map(\.preview) == shown)
    #expect(await gmail.prefetched == ["4", "3", "2"])
    // Reading ahead does not open the message.
    let read = try await snapshot(worker.open(profile: "personal")).rows
    #expect(read.allSatisfy { $0.message.unread })
    #expect(await gmail.requests == 0)

    // Neither a later synchronization nor a relaunch reads it again, also without its saved body.
    await gmail.evictBody("3")
    try await worker.refresh(allowBackfill: { false })
    #expect(try await !worker.prefetchStep())
    let relaunched = self.worker(gmail)
    let window = try await relaunched.open(profile: "personal")
    #expect(try await previews(relaunched) == shown)
    try await relaunched.refresh(allowBackfill: { false })
    #expect(try await !relaunched.prefetchStep())
    #expect(await gmail.bodiesRead == ["4", "3", "2"])

    // An open shows the saved text at once, and asks only for an image that was left out.
    let rows = try await snapshot(window).rows
    #expect(try await relaunched.reader(rows[2], in: window).plainText == "Invoice 2")
    #expect(await gmail.bodiesRead == ["4", "3", "2"])
    #expect(try await relaunched.reader(rows[0], in: window).rich != nil)
    #expect(await gmail.bodiesRead == ["4", "3", "2", "4"])
  }

  @Test(.hangLimit) func mailThatShowsOnlyAnImageListsNoText() async throws {
    let gmail = Gmail(count: 1)
    let html = Data(#"<img src="cid:logo">"#.utf8), text = Data("Plain offer".utf8)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/alternative","parts":[
        {"mimeType":"text/plain","body":{"size":\(text.count),"data":"\(text.base64EncodedString())"}},
        {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}}
      ]}}
      """)
    await gmail.preview("1", as: "Plain offer")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    while try await worker.prefetchStep() {}
    #expect(try await previews(worker) == [""])
    // Offline, the saved text can still be read.
    let saved = try #require(CachedBody.decode(try await gmail.exportBody(id: "1"), id: "1"))
    #expect(try await saved.presentation().body.plainText == "Plain offer")
  }

  @Test(.hangLimit) func mailOpenedBeforeAnUpdateNeedsNoDownload() async throws {
    let gmail = Gmail(count: 1)
    await gmail.preview("1", as: "Hidden Hello")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    try await gmail.cache(
      #"{"version":2,"id":"1","text":"Hello","attachments":[]}"#, id: "1", protectedIDs: [],
      revision: gmail.read().revision)
    while try await worker.prefetchStep() {}
    #expect(try await previews(worker) == ["Hello"])
    #expect(await gmail.bodyRequests == 0)
  }

  @Test(.hangLimit, arguments: [503, 401, 429])
  func aFailureWaitsForTheNextSynchronization(status: Int) async throws {
    let gmail = Gmail(count: 3)
    await gmail.preview("3", as: "Hidden")
    await gmail.failBody("3", .init(status: status, body: ""))
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    if status == 401 {
      // The rest of the lane would meet it too.
      await #expect(throws: MailboxFailure.authorizationRequired) {
        try await worker.prefetchStep()
      }
    } else {
      #expect(try await !worker.prefetchStep())
    }
    #expect(try await !worker.prefetchStep())
    #expect(await gmail.bodiesRead == ["3"])
    let window = try await snapshot(worker.open(profile: "personal"))
    #expect(window.rows.first?.preview == "Hidden" && window.coverage.failure == nil)
    // Every other request would meet these two as well.
    let refusals: [Int: MailboxFailure] = [
      401: .authorizationRequired, 429: .gmailLimit(until: nil),
    ]
    #expect(window.coverage.syncFailure == refusals[status])

    try await worker.refresh(allowBackfill: { false })
    #expect(await worker.reportedFailure == nil)
    while try await worker.prefetchStep() {}
    // A message that cannot be read lets the others go first.
    #expect(
      await gmail.bodiesRead == (status == 503 ? ["3", "2", "1", "3"] : ["3", "3", "2", "1"]))
    #expect(try await previews(worker) == ["Invoice 3", "Invoice 2", "Invoice 1"])
  }

  @Test(.hangLimit) func anOpenGoesFirstAndSharesTheReadUnderWay() async throws {
    let gmail = Gmail(count: 3)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let rows = try await snapshot(inbox).rows
    let gate = await gmail.holdBody("3")
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    // Another message does not wait for it.
    #expect(try await worker.reader(rows[2], in: inbox).plainText == "Invoice 1")
    let open = Task { try await worker.reader(rows[0], in: inbox).plainText }
    let other = await gmail.holdBody("2")
    gate.open()
    #expect(try await open.value == "Invoice 3")
    #expect(try await step.value)
    #expect(await gmail.bodiesRead == ["3", "1"])

    // While somebody waits for a body, no other one is read ahead.
    let waiting = Task { try await worker.reader(rows[1], in: inbox).plainText }
    await other.entered()
    await gmail.change(["4"], to: ["INBOX"], event: "messagesAdded")
    try await worker.refresh(allowBackfill: { false })
    let ahead = Task { while try await worker.prefetchStep() {} }
    // The fixed sleep only shows that nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await gmail.bodiesRead == ["3", "1", "2"])
    other.open()
    _ = await waiting.result
    try await ahead.value
    #expect(await gmail.bodiesRead == ["3", "1", "2", "4"])
  }

  #if os(macOS)
    @Test(.hangLimit) func microsoftsLimitStopsHistoryToo() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      let worker = MailboxWorker(
        mailbox: store, profile: "personal", now: { 1_788_220_800_000 + Self.day })
      try await worker.refresh(allowBackfill: { false })
      await store.throttleBody()
      await #expect(throws: MailboxFailure.unavailable) { try await worker.prefetchStep() }
      #expect(worker.historyStopped)
      #expect(await worker.reportedFailure == .unavailable)
      // The message is not to blame, and is read after the next synchronization.
      #expect(await worker.failedBodies.isEmpty)
      #expect(try await !worker.prefetchStep())
      let reads = await store.bodyReads
      try await worker.refresh(allowBackfill: { false })
      #expect(await worker.reportedFailure == nil)
      #expect(try await worker.prefetchStep())
      #expect(await store.bodyReads == reads + 1)
    }

    @Test(.hangLimit, arguments: ["Itinerary", "Huge"])
    func anOpenAsksMicrosoftOnlyForWhatWasLeftOut(subject: String) async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      // Its text is over the size limit.
      if subject == "Huge" { try await store.command("huge") }
      // The fixture's mail arrives early on this day, 1 September 2026.
      let worker = MailboxWorker(
        mailbox: store, profile: "personal", now: { 1_788_220_800_000 + Self.day })
      try await worker.refresh(allowBackfill: { false })
      let inbox = try await worker.open(profile: "personal")
      let row = try #require(
        try await snapshot(inbox).rows.first { $0.message.subject == subject })
      let gate = Gate()
      defer { gate.open() }
      await store.raceRead("messages/\(row.message.id)?") { try await gate.hold() }
      let steps = Task { while try await worker.prefetchStep() {} }
      await gate.entered()
      let open = Task { try await worker.reader(row, in: inbox).plainText }
      try await waitUntil { await worker.opening[row.message.id] != nil }
      gate.open()
      let shown = try? await open.value
      if subject == "Itinerary" {
        #expect(shown == "Synthetic body.")
        let saved = CachedBody.decode(
          await store.body(id: row.message.id, readOnly: true), id: row.message.id)
        #expect(saved?.attachments?.isEmpty == false)
      }
      try await steps.value
      let reads = await store.urls.filter { $0.contains("messages/\(row.message.id)?") }
      #expect(reads.count == 1)
    }

    // #4732: Microsoft says that this meeting has no files, so nothing is missing offline.
    @Test(.hangLimit) func aMeetingReadAheadHasNoMissingFiles() async throws {
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await store.command("bodies")
      let worker = MailboxWorker(
        mailbox: store, profile: "personal", now: { 1_788_220_800_000 + Self.day })
      try await worker.refresh(allowBackfill: { false })
      while try await worker.prefetchStep() {}
      let inbox = try await worker.open(profile: "personal")
      let rows = try await snapshot(inbox).rows
      await store.offline()
      for (subject, missing) in [("Photo", false), ("Meeting", true)] {
        let row = try #require(rows.first { $0.message.subject == subject })
        let reader = try await worker.presentation(row, in: inbox) { NoImages() }
        #expect((reader.attachmentListFailure != nil) == missing)
        // Forward waits for the invitation.
        #expect(!reader.attachmentInventoryComplete)
      }
    }
  #endif

  enum Ending: CaseIterable { case cancelled, archived, deviceRemoved }

  @Test(.hangLimit, arguments: Ending.allCases)
  func aLateReplyIsNotSaved(after ending: Ending) async throws {
    let gmail = Gmail(count: 1)
    await gmail.preview("1", as: "Hidden")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = Gate()
    // The reply still arrives after a cancellation.
    await gmail.beforeReply { await Task { try? await gate.hold() }.value }
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    switch ending {
    // Sign-out, a Profile change and suspension all end the lane this way.
    case .cancelled: step.cancel()
    case .archived: _ = try await worker.archive(row, in: inbox)
    case .deviceRemoved: await gmail.removeDevice()
    }
    gate.open()
    _ = await step.result
    #expect(await gmail.savedBodies.isEmpty)
    #expect(await worker.readerPreview("1") == nil)
  }

  @Test(.hangLimit) func aBodyThatCannotBeKeptLeavesTheProvidersPreview() async throws {
    let gmail = Gmail(count: 2)
    for id in ["1", "2"] { await gmail.preview(id, as: "Hidden \(id)") }
    let worker = worker(gmail)
    // The protected bodies fill the cache.
    await gmail.fillCache(true)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await !worker.prefetchStep())
    await gmail.fillCache(false)
    // Gmail holds text over the size limit back.
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"text/plain","body":{"attachmentId":"text",
        "size":300000}}}
      """)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await !worker.prefetchStep())
    #expect(await gmail.bodiesRead == ["2", "1"])
    #expect(await gmail.savedBodies.isEmpty)
    #expect(try await previews(worker) == ["Hidden 2", "Hidden 1"])
  }

  @Test(.hangLimit) func anOpenUsesTextThatCouldNotBeKept() async throws {
    let gmail = Gmail(count: 1)
    let worker = worker(gmail)
    await gmail.fillCache(true)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = await gmail.holdBody("1")
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    let open = Task { try await worker.reader(row, in: inbox).plainText }
    try await waitUntil { await worker.opening["1"] != nil }
    gate.open()
    #expect(try await open.value == "Invoice 1")
    #expect(try await !step.value)
    #expect(await gmail.bodiesRead == ["1"])
  }

  @Test(.hangLimit) func textsReadAheadAreListedTogether() async throws {
    let gmail = Gmail(count: 45)
    for id in 1...45 { await gmail.preview("\(id)", as: "Hidden") }
    // Equally new messages go by their ID.
    await gmail.received("44", at: 60)
    await gmail.received("45", at: 60)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    // A window dropped here could close late, and list the texts once more as it saves them.
    let inbox = try await worker.open(profile: "personal")
    let before = await worker.latest.publication
    while try await worker.prefetchStep() {}
    // Twice on the way, and once at the end.
    #expect(await worker.latest.publication == before + 3)
    #expect(await gmail.bodiesRead.count == 45)
    #expect(await gmail.bodiesRead.prefix(2) == ["44", "45"])
    _ = inbox
  }

  @Test(.hangLimit) func theSelectionKeepsTheTimeOfItsSynchronization() async throws {
    let gmail = Gmail(count: 1)
    // The message is one second from being 30 days old.
    let now = Mutex(Self.first + 30 * Self.day)
    let worker = MailboxWorker(
      mailbox: gmail, profile: "personal", now: { now.withLock { $0 } })
    try await worker.refresh(allowBackfill: { false })
    now.withLock { $0 += Self.day }
    #expect(try await worker.prefetchStep())
    #expect(await gmail.prefetched == ["1"])
    // An open protects the same mail.
    await gmail.evictBody("1")
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.reader(snapshot(inbox).rows[0], in: inbox)
    #expect(await gmail.admissions == [["1"], ["1"]])
  }

  @Test(.hangLimit) func anInterruptedOpenKeepsTheInvitationItRead() async throws {
    let gmail = Gmail(count: 1)
    let html = Data(#"<p>Hi</p><img src="cid:logo">"#.utf8)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/related","parts":[
        {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
        {"mimeType":"text/calendar","body":{"size":9,"attachmentId":"text"}},
        {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<logo>"}],
         "body":{"size":20,"attachmentId":"interrupted"}}
      ]}}
      """)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.prefetchStep())
    func saved() async throws -> CachedBody {
      try #require(CachedBody.decode(try await gmail.exportBody(id: "1"), id: "1"))
    }
    #expect(try await saved().calendar == nil)
    let inbox = try await worker.open(profile: "personal")
    _ = try await worker.reader(snapshot(inbox).rows[0], in: inbox)
    let body = try await saved()
    #expect(body.calendar == "Invoice 1")
    #expect(body.attachments != nil && body.images == nil)
  }

  // #4732: an invitation that was left out is not reported as missing files, also offline.
  @Test(.hangLimit) func filesReadAheadAreKnownBesideAnInvitationLeftOut() async throws {
    let gmail = Gmail(count: 1)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
        {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
        {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}},
        {"mimeType":"text/calendar","body":{"size":9,"attachmentId":"text"}}
      ]}}
      """)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.prefetchStep())
    let inbox = try await worker.open(profile: "personal")
    let row = try await snapshot(inbox).rows[0]
    await gmail.failRequests(.unavailable)
    let reader = try await worker.presentation(row, in: inbox) { NoImages() }
    #expect(reader.body.plainText == "Hi" && reader.attachments.map(\.name) == ["plan.pdf"])
    // Forward waits for the invitation.
    #expect(reader.attachmentListFailure == nil && !reader.attachmentInventoryComplete)
  }

  @Test(.hangLimit) func anOpenDownloadsOnlyWhatWasLeftOut() async throws {
    let gmail = Gmail(count: 1)
    let html = Data(#"<p>Hi</p><img src="cid:logo">"#.utf8)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/related","parts":[
        {"mimeType":"text/plain","body":{"size":9,"attachmentId":"text"}},
        {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
        {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<logo>"}],
         "body":{"size":20,"attachmentId":"interrupted"}}
      ]}}
      """)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await worker.prefetchStep())
    #expect(await gmail.bodyRequests == 2)
    let inbox = try await worker.open(profile: "personal")
    let body = try await worker.reader(snapshot(inbox).rows[0], in: inbox)
    #expect(body.plainText == "Invoice 1")
    // The message's structure and the image, but not its text.
    #expect(await gmail.bodyRequests == 4)
  }

  @Test(.hangLimit) func anOpenAsksGmailOnlyForWhatTheReadUnderWayLeftOut() async throws {
    let gmail = Gmail(count: 1)
    let html = Data(#"<p>Hi</p><img src="cid:logo">"#.utf8)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/related","parts":[
        {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
        {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<logo>"}],
         "body":{"size":20,"attachmentId":"interrupted"}}
      ]}}
      """)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = await gmail.holdBody("1")
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    let open = Task { try await worker.reader(row, in: inbox).rich != nil }
    try await waitUntil { await worker.opening["1"] != nil }
    gate.open()
    #expect(try await open.value)
    #expect(try await step.value)
    // The message once, and the image.
    #expect(await gmail.bodyRequests == 2)
  }

  @Test(.hangLimit) func anOpenAsksOnceForGmailTextOverTheLimit() async throws {
    let gmail = Gmail(count: 1)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"text/plain",
        "body":{"size":\(256 * 1024 + 1),"attachmentId":"text"}}}
      """)
    await gmail.preview("1", as: "Long letter")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = await gmail.holdBody("1")
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    let open = Task { try await worker.reader(row, in: inbox).plainText }
    try await waitUntil { await worker.opening["1"] != nil }
    gate.open()
    await #expect(throws: MailboxFailure.unavailable) { try await open.value }
    #expect(try await !step.value)
    #expect(await gmail.bodyRequests == 1)
    #expect(try await previews(worker) == ["Long letter"])
  }

  @Test(.hangLimit) func anOpenAsksAgainOnlyForGmailTextThatFailed() async throws {
    let gmail = Gmail(count: 1)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/alternative","parts":[
        {"mimeType":"text/plain","body":{"size":9,"attachmentId":"text"}},
        {"mimeType":"text/html","body":{"size":9,"attachmentId":"interrupted"}}
      ]}}
      """)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = await gmail.holdBody("1")
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    let open = Task { try await worker.reader(row, in: inbox).plainText }
    try await waitUntil { await worker.opening["1"] != nil }
    gate.open()
    // Not the plain alternative, as if it were the message.
    await #expect(throws: MailboxFailure.unavailable) { try await open.value }
    #expect(try await !step.value)
    // The message, its text, and its HTML twice.
    #expect(await gmail.bodyRequests == 4)
    #expect(await gmail.savedBodies.isEmpty)
  }

  @Test(.hangLimit) func gmailTextOverTheLimitIsNotEmptyText() async throws {
    let gmail = Gmail(count: 1)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/alternative","parts":[
        {"mimeType":"text/plain","body":{"size":1,"data":"IA"}},
        {"mimeType":"text/html","body":{"size":\(256 * 1024 + 1),"attachmentId":"text"}}
      ]}}
      """)
    await gmail.preview("1", as: "Newsletter")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    #expect(try await !worker.prefetchStep())
    #expect(try await previews(worker) == ["Newsletter"])
  }

  @Test(.hangLimit) func repeatedLimitsWaitLonger() async throws {
    let gmail = Gmail(count: 1), waits = GmailWaits()
    let now = Mutex(Self.first + Self.day)
    let worker = MailboxWorker(
      mailbox: gmail, profile: "personal", now: { now.withLock { $0 } }, waits: waits)
    // Every synchronization succeeds.
    for minutes in [1, 2, 4] {
      try await worker.scheduledRefresh()
      await gmail.failBody("1", .init(status: 429, body: ""))
      #expect(try await !worker.prefetchStep())
      #expect(waits[gmail.scope].delay == Int64(minutes) * 60_000)
      now.withLock { $0 += Int64(minutes) * 60_000 }
    }
    try await worker.scheduledRefresh()
    while try await worker.prefetchStep() {}
    #expect(waits[gmail.scope].delay == 0)
  }

  @Test(.hangLimit) func anOpenFailsWhenTheOnlyImageCannotBeRead() async throws {
    let gmail = Gmail(count: 1)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/related","parts":[
        {"mimeType":"text/html","body":{"size":20,"attachmentId":"photo"}},
        {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<logo>"}],
         "body":{"size":20,"attachmentId":"interrupted"}}
      ]}}
      """)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = await gmail.holdBody("1")
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    let open = Task { try await worker.reader(row, in: inbox).plainText }
    try await waitUntil { await worker.opening["1"] != nil }
    gate.open()
    await #expect(throws: MailboxFailure.unavailable) { try await open.value }
    _ = try await step.value
    // The message, its HTML and the image, once each.
    #expect(await gmail.bodyRequests == 3)
  }

  @Test(
    .hangLimit,
    arguments: [
      #"{"mimeType":"text/calendar","body":{"size":2,"data":"aGk"}}"#,
      #"{"partId":"1","mimeType":"application/pdf","filename":"a.pdf","body":{"size":2,"attachmentId":"file"}}"#,
    ])
  func mailWithoutTextKeepsItsInvitationAndFiles(part: String) async throws {
    let gmail = Gmail(count: 1)
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
        {"partId":"0","mimeType":"text/plain","body":{"size":0,"data":""}},\(part)
      ]}}
      """)
    await gmail.preview("1", as: "")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    while try await worker.prefetchStep() {}
    let saved = try #require(CachedBody.decode(try await gmail.exportBody(id: "1"), id: "1"))
    #expect(saved.calendar == "hi" || saved.attachments?.map(\.name) == ["a.pdf"])
  }

  @Test(.hangLimit) func anOpenSharesARefusedSignIn() async throws {
    let gmail = Gmail(count: 1)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    let row = try #require(try await snapshot(inbox).rows.first)
    let gate = await gmail.holdBody("1")
    await gmail.failBody("1", .init(status: 401, body: ""))
    let step = Task { try await worker.prefetchStep() }
    await gate.entered()
    let open = Task { try await worker.reader(row, in: inbox).plainText }
    try await waitUntil { await worker.opening["1"] != nil }
    gate.open()
    await #expect(throws: MailboxFailure.authorizationRequired) { try await open.value }
    await #expect(throws: MailboxFailure.authorizationRequired) { try await step.value }
    #expect(await gmail.bodiesRead == ["1"])
  }

  @MainActor private func runtime(
    _ worker: MailboxWorker, replacing previous: RefreshCoordinator? = nil
  ) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: DeliveryFixture().reopen(), workers: [worker], replacing: previous,
      hold: { _ in false }, release: {}, route: { _ in worker.scope.connection.id },
      reconcile: { _ in })
  }

  @Test(.hangLimit) @MainActor func aRefusedSignInEndsTheLane() async throws {
    let gmail = Gmail(count: 450)
    await gmail.failBody("450", .init(status: 401, body: ""))
    let worker = worker(gmail)
    let runtime = runtime(worker)
    defer { runtime.retire() }
    await runtime.takeOver()
    try await waitUntil { await worker.reportedFailure == .authorizationRequired }
    let pages = await gmail.pages
    // The fixed sleep only shows that nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await gmail.pages == pages)
    #expect(await gmail.bodiesRead == ["450"])
  }

  @Test(.hangLimit, arguments: [false, true])
  func aRefusedSignInOutlastsTheQueuedChanges(changeFails: Bool) async throws {
    let gmail = Gmail(count: 2)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    try await worker.organize(.star, try await snapshot(inbox).rows[1], in: inbox)
    let write = Gate()
    defer { write.open() }
    await gmail.duringWrite { try? await write.hold() }
    if changeFails { await gmail.failWrite(.init(status: 503, body: "")) }
    await gmail.failBody("2", .init(status: 401, body: ""))
    // The synchronization has ended, and its queued change is being sent.
    let pass = Task { try await worker.scheduledRefresh() }
    await write.entered()
    await #expect(throws: MailboxFailure.authorizationRequired) {
      try await worker.prefetchStep()
    }
    write.open()
    _ = await pass.result
    #expect(await worker.reportedFailure == .authorizationRequired)
  }

  @Test(.hangLimit) @MainActor func tryAgainResumesHistoryWhileBodiesAreRead() async throws {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    await gmail.failPage(.init(status: 503, body: ""))
    let gate = await gmail.holdBody("450")
    let runtime = runtime(worker)
    defer {
      runtime.retire()
      gate.open()
    }
    await runtime.takeOver()
    await gate.entered()
    #expect(await worker.reportedFailure == .unavailable)
    // The synchronization waits for the body under way, and the other bodies for it.
    let retry = Task { await runtime.retry(worker.scope.connection.id) }
    try await waitUntil { await worker.reads.requests != nil }
    gate.open()
    await retry.value
    try await waitUntil { await gmail.pages.last == 400 }
    #expect(await worker.reportedFailure == nil)
  }

  @Test(.hangLimit) @MainActor func tryAgainRestartsAnExpiredHistoryWhileBodiesAreRead()
    async throws
  {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    try await worker.backfillStep()
    await gmail.expireToken()
    let gate = await gmail.holdBody("450")
    let runtime = runtime(worker)
    defer {
      runtime.retire()
      gate.open()
    }
    await runtime.takeOver()
    await gate.entered()
    #expect(await worker.paused)
    let retry = Task { await runtime.retry(worker.scope.connection.id) }
    try await waitUntil { await worker.reads.requests != nil }
    gate.open()
    await retry.value
    try await waitUntil { await gmail.pages.last == 400 }
    #expect(await !worker.paused)
  }

  @Test(.hangLimit) @MainActor func aRefusedPushStartsNoHistory() async throws {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let pages = await gmail.pages
    let runtime = runtime(worker)
    defer { runtime.retire() }
    runtime.startDelivery()
    await gmail.failLabels(.init(status: 401, body: ""))
    #expect(await runtime.handleWake(.push("hint")) != .synchronized)
    // The fixed sleep only shows that nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await gmail.pages == pages)
  }

  @Test(.hangLimit, arguments: [false, true])
  @MainActor func newMailDuringTheLastStepIsNotMissed(asked: Bool) async throws {
    let gmail = Gmail(count: 150)
    // Only the newest message is recent.
    for id in 1..<150 { await gmail.received(String(id), at: -40 * 86400) }
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let runtime = runtime(worker)
    let reading = await gmail.holdBody("150")
    let saving = Gate(), page = Gate()
    defer {
      runtime.retire()
      for gate in [reading, saving, page] { gate.open() }
    }
    runtime.startDelivery()
    runtime.observe()
    await reading.entered()
    await gmail.duringCommit { try? await saving.hold() }
    await gmail.beforePage { try? await page.hold() }
    reading.open()
    // The push arrives while the read text is saved. The last page of history waits for it.
    await saving.entered()
    await gmail.change(["151"], to: ["INBOX"], event: "messagesAdded")
    let id = worker.scope.connection.id
    let wake = Task {
      if asked { await runtime.retry(id) } else { _ = await runtime.handleWake(.push("hint")) }
    }
    try await waitUntil { await worker.refreshing }
    saving.open()
    await wake.value
    page.open()
    try await waitUntil { await gmail.savedBodies["151"] != nil }
  }

  @Test(.hangLimit) @MainActor func anEarlierPushResumesNoStoppedHistory() async throws {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let runtime = runtime(worker)
    let reading = await gmail.holdBody("450")
    defer {
      runtime.retire()
      reading.open()
    }
    runtime.startDelivery()
    runtime.observe()
    await reading.entered()
    // The push arrives while a body is read, and a later page of history fails.
    let push = Task { await runtime.handleWake(.push("hint")) }
    try await waitUntil { await worker.reads.requests != nil }
    await gmail.failPage(.init(status: 503, body: ""))
    reading.open()
    #expect(await push.value == .synchronized)
    try await waitUntil { await worker.reportedFailure == .unavailable }
    let pages = await gmail.pages
    // The fixed sleep only shows that nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await gmail.pages == pages)
  }

  @Test(.hangLimit) @MainActor func aPollResumesHistoryWhileBodiesAreRead() async throws {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    await gmail.failPage(.init(status: 503, body: ""))
    let reading = await gmail.holdBody("450")
    let runtime = runtime(worker)
    defer {
      runtime.retire()
      reading.open()
    }
    await runtime.takeOver()
    await reading.entered()
    #expect(await worker.reportedFailure == .unavailable)
    runtime.observe()
    reading.open()
    try await waitUntil { await gmail.pages.last == 400 }
  }

  @Test(.hangLimit, arguments: [false, true])
  @MainActor func aPushAfterTheLastStepResumesNoStoppedHistory(replaced: Bool) async throws {
    let gmail = Gmail(count: 450)
    // Only the newest message is recent.
    for id in 1..<450 { await gmail.received(String(id), at: -40 * 86400) }
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    await gmail.failPage(.init(status: 503, body: ""))
    var runtime = runtime(worker)
    defer { runtime.retire() }
    await runtime.takeOver()
    try await waitUntil { await gmail.savedBodies["450"] != nil }
    // Long enough for the steps to end.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await worker.reportedFailure == .unavailable)
    if replaced {
      runtime = self.runtime(worker, replacing: runtime)
      await runtime.takeOver()
    }
    let pages = await gmail.pages
    await gmail.change(["451"], to: ["INBOX"], event: "messagesAdded")
    #expect(await runtime.handleWake(.push("hint")) == .synchronized)
    try await waitUntil { await gmail.savedBodies["451"] != nil }
    // The fixed sleep only shows that nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await gmail.pages == pages)
  }

  @Test(.hangLimit) @MainActor func theNextRuntimeReadsTheOtherBodies() async throws {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    await gmail.failPage(.init(status: 503, body: ""))
    let reading = await gmail.holdBody("450")
    var runtime = runtime(worker)
    defer {
      runtime.retire()
      reading.open()
    }
    await runtime.takeOver()
    await reading.entered()
    let pages = await gmail.pages
    runtime = self.runtime(worker, replacing: runtime)
    await runtime.takeOver()
    reading.open()
    try await waitUntil { await gmail.savedBodies["449"] != nil }
    // History that stopped still waits.
    #expect(await gmail.pages == pages)
  }

  @Test(.hangLimit) @MainActor func theNextRuntimeReadsTheMailOfAnEarlierPush() async throws {
    let gmail = Gmail(count: 450)
    // Only the newest message is recent.
    for id in 1..<450 { await gmail.received(String(id), at: -40 * 86400) }
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    await gmail.failPage(.init(status: 503, body: ""))
    var runtime = runtime(worker)
    let synchronizing = Gate()
    defer {
      runtime.retire()
      synchronizing.open()
    }
    await runtime.takeOver()
    try await waitUntil { await gmail.savedBodies["450"] != nil }
    // Long enough for the steps to end.
    try await Task.sleep(for: .milliseconds(100))
    let pages = await gmail.pages
    await gmail.change(["451"], to: ["INBOX"], event: "messagesAdded")
    await gmail.beforeHistory { try? await synchronizing.hold() }
    let earlier = runtime
    let push = Task { await earlier.handleWake(.push("hint")) }
    await synchronizing.entered()
    runtime = self.runtime(worker, replacing: runtime)
    await runtime.takeOver()
    synchronizing.open()
    _ = await push.value
    try await waitUntil { await gmail.savedBodies["451"] != nil }
    #expect(await gmail.pages == pages)
  }

  @Test(.hangLimit) @MainActor func theNextRuntimeResumesNoHistoryThatJustFailed() async throws {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    var runtime = runtime(worker)
    let failing = Gate()
    defer {
      runtime.retire()
      failing.open()
    }
    await gmail.failPage(.init(status: 503, body: ""))
    // The open window reads the mailbox again before the failure reaches the runtime.
    await gmail.beforePage { await gmail.duringRead { try? await failing.hold() } }
    await runtime.takeOver()
    await failing.entered()
    let pages = await gmail.pages
    runtime = self.runtime(worker, replacing: runtime)
    await runtime.takeOver()
    failing.open()
    try await waitUntil { await gmail.savedBodies["450"] != nil }
    // The fixed sleep only shows that nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await gmail.pages == pages)
    _ = inbox
  }

  @Test(.hangLimit) @MainActor func theNextRuntimeResumesNoHistoryAfterARefusedSignIn()
    async throws
  {
    let gmail = Gmail(count: 450)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let inbox = try await worker.open(profile: "personal")
    var runtime = runtime(worker)
    let body = await gmail.holdBody("450"), failing = Gate()
    defer {
      runtime.retire()
      body.open()
      failing.open()
    }
    await gmail.failBody("450", .init(status: 401, body: ""))
    await runtime.takeOver()
    await body.entered()
    // The open window reads the mailbox again before the refusal reaches the runtime. That read is
    // held also once the replaced runtime cancels it. A notification pass can read the mailbox
    // before the refusal.
    await gmail.beforeRead { [weak worker] in
      guard await worker?.reportedFailure == .authorizationRequired else { return }
      await Task { try? await failing.hold() }.value
    }
    body.open()
    await failing.entered()
    let pages = await gmail.pages
    runtime = self.runtime(worker, replacing: runtime)
    await runtime.takeOver()
    // Long enough for the next runtime's first step to reach the read ahead it waits for.
    try await Task.sleep(for: .milliseconds(100))
    failing.open()
    // It reports the mailbox once it has no more steps.
    try await waitUntil { runtime.progress[worker.scope.connection.id] != nil }
    #expect(await gmail.pages == pages)
    _ = inbox
  }

  @Test(.hangLimit) func aSynchronizationWaitsForNoOtherConnection() async throws {
    let gmail = Gmail(count: 1, account: "busy")
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    // Two other connections of the account read ahead.
    let gate = Gate()
    defer { gate.open() }
    for _ in 0..<2 {
      let scope = Gmail(count: 1, account: "busy").scope
      Task {
        try? await BodyReads.shared.loadAhead(scope) { try await gate.hold() }
      }
      await gate.entered()
    }
    let step = Task { try await worker.prefetchStep() }
    defer { step.cancel() }
    // Long enough for the step to reach the line it waits in.
    try await Task.sleep(for: .milliseconds(50))
    let answering = Gate(), opening = Gate()
    defer {
      answering.open()
      opening.open()
    }
    await gmail.beforeHistory { try? await answering.hold() }
    let pull = Task { try await worker.refresh(allowBackfill: { false }) }
    await answering.entered()
    // The step now waits for the synchronization, and leaves both of its connection's loads free.
    gate.open()
    try await Task.sleep(for: .milliseconds(50))
    let opens = (0..<2).map { _ in
      Task { try await BodyReads.shared.load(worker.scope) { try await opening.hold() } }
    }
    for _ in opens { await opening.entered() }
    answering.open()
    try await pull.value
    #expect(await gmail.bodiesRead.isEmpty)
    opening.open()
    for open in opens { try await open.value }
    #expect(try await step.value)
    #expect(await gmail.bodiesRead == ["1"])
  }

  @Test(.hangLimit) func mailThatAnotherProcessArchivedIsReadOnce() async throws {
    let gmail = Gmail(count: 1)
    let worker = worker(gmail)
    try await worker.refresh(allowBackfill: { false })
    let other = self.worker(gmail)
    let second = try await other.open(profile: "personal")
    let theirs = try #require(try await snapshot(second).rows.first)
    let reading = await gmail.holdBody("1")
    let step = Task { try await worker.prefetchStep() }
    await reading.entered()
    // Another process archives it, which this one did not publish.
    _ = try await other.archive(theirs, in: second)
    reading.open()
    #expect(try await step.value)
    #expect(try await !worker.prefetchStep())
    #expect(await gmail.bodiesRead == ["1"])
    #expect(await gmail.savedBodies.isEmpty)
  }

  @Test(.hangLimit) @MainActor func theRuntimeReadsNewMailAfterAPush() async throws {
    let gmail = Gmail(count: 150)
    let worker = worker(gmail)
    let runtime = runtime(worker)
    defer { runtime.retire() }
    await runtime.takeOver()
    try await waitUntil { await gmail.savedBodies.count == 150 }
    try await waitUntil { await gmail.pages.last == 100 }
    await gmail.change(["151"], to: ["INBOX"], event: "messagesAdded")
    #expect(await runtime.handleWake(.push("hint")) == .synchronized)
    try await waitUntil { await gmail.savedBodies["151"] != nil }
  }
}
