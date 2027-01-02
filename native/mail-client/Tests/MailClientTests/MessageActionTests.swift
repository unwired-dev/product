import Foundation
import MailContent
import MailDomain
import MailScenarios
@testable import MailEngine
@testable import MailPresentation
import Synchronization
import Testing
#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  @testable import MailPresentation
#endif

private let invitation = """
  BEGIN:VCALENDAR
  VERSION:2.0
  METHOD:REQUEST
  BEGIN:VEVENT
  UID:event-1
  SEQUENCE:1
  DTSTART;TZID=Pacific Standard Time:20261103T120000
  DURATION:PT1H
  ORGANIZER;CN=Pat:mailto:pat@example.org
  ATTENDEE;RSVP=TRUE;PARTSTAT=NEEDS-ACTION:mailto:from@example.org
  SUMMARY:Project review
  END:VEVENT
  END:VCALENDAR
  """

private let mailto =
  "<mailto:leave@example.org?cc=other@example.org&subject=Stop%20mail&body=token==>"

private actor Letters: WritableBodyStore, GmailSource, RemoteImages, MailExportSource {
  let scope: MailboxScope
  var text: String
  var revision = 1
  var calendar: String?
  var header: String?
  let listID: String?
  var replaced = false

  init(
    _ provider: DeliveryProvider = .gmail, calendar: String? = nil, header: String? = nil,
    listID: String? = "News <List.Example.org>", epoch: String = "original"
  ) {
    self.listID = listID
    scope = .init(
      account: "account", connection: .init(stringLiteral: provider.rawValue), epoch: epoch,
      generation: "session",
      profile: "personal")
    self.calendar = calendar
    self.header = header
    text = """
      {"version":1,"checkpoint":{"kind":"current","historyId":"1"},"messages":[
      {"id":"m1","threadId":"t1","sender":"Pat","address":"pat@example.org","subject":"<plan>",
       "preview":"see attached","receivedAt":"1970-01-01T00:00:00.000Z","unread":true,"labels":["INBOX","UNREAD"]}]}
      """
  }

  func newerMessage() {
    text = text.replacing("m1", with: "m2")
      .replacing("1970-01-01", with: "1970-01-16")
  }
  /// What the message itself has, which a mail list does not always tell.
  private var sender = "Pat <pat@example.org>"
  func nameSeveralSenders() { sender = "Pat <pat@example.org>, Sam <sam@example.org>" }
  func replace() { replaced = true }
  func commitUnrelated() { revision += 1 }
  func reviseInvitation() {
    calendar = calendar?.replacing("SEQUENCE:1", with: "SEQUENCE:2")
  }
  func reviseInvitation(_ text: String, to other: String) {
    calendar = calendar?.replacing(text, with: other)
  }
  func answered(_ record: String) {
    text = text.replacing(#""messages":["#, with: #""responses":[\#(record)],"messages":["#)
  }
  func takeBack(_ record: String) { text = text.replacing(record, with: "") }
  private var cacheOnly = false
  func offline() { cacheOnly = true }
  private var writes = Int.max
  func allowWrites(_ count: Int) { writes = count }
  private var lostReply: Int?
  /// The write after `count` others is saved, but its acknowledgement is lost.
  func loseReply(after count: Int) { lostReply = count }
  func image(_ url: URL) async throws(MailboxFailure) -> Data? {
    Issue.record("Printing loaded a remote resource")
    return nil
  }
  private var received: [String: String] = [:]
  private(set) var bodiesRead: [String] = []
  private var unavailable: Set<String> = []
  func setAvailable(_ available: Bool, day: Int) {
    if available { unavailable.remove("m\(day)") } else { unavailable.insert("m\(day)") }
  }
  func send(from address: String, junk: Bool, severalSenders: Bool) {
    text = text.replacing("pat@example.org", with: address)
    if severalSenders {
      text = text.replacing(#""labels":["#, with: #""severalSenders":true,"labels":["#)
    }
    guard junk else { return }
    text =
      text.replacing("INBOX", with: "SPAM").replacing(
        #""messages":["#, with: #""messages":[],"views":[{"label":"SPAM","messages":["#) + "]}"
  }
  /// The messages that were received leave the Inbox.
  func archive() throws {
    var fields = try #require(
      JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let messages = try #require(fields["messages"] as? [[String: Any]])
    fields["messages"] = messages.filter { $0["id"] as? String == "m1" }
    text = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
  }
  /// A newer message that carries `calendar` arrives beside the earlier ones.
  func receive(
    _ calendar: String, day: Int = 2, from address: String = "sam@example.org",
    severalSenders: Bool = false
  ) {
    received["m\(day)"] = calendar
    text = text.replacing(
      #""messages":["#,
      with: """
        "messages":[{"id":"m\(day)","threadId":"t\(day)","sender":"Sam","address":"\(address)",
        "subject":"Copy","preview":"","receivedAt":"1970-01-0\(day)T00:00:00.000Z","unread":true,
        "labels":["INBOX","UNREAD"]\(severalSenders ? #","severalSenders":true"# : "")},
        """)
  }
  /// Records saved by older versions do not name the message they answered.
  func forgetAnsweredMessage() {
    text = text.replacing(#""message":"m1","#, with: "").replacing(#","message":"m1""#, with: "")
  }
  /// Older builds of the React Native apps read a time in a named zone as UTC, and left no mark.
  func misreadAnsweredTimes() throws {
    var fields = try #require(
      JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    var responses = try #require(fields["responses"] as? [[String: Any]])
    responses[0]["zoned"] = nil
    for key in ["start", "end"] {
      var time = try #require(responses[0][key] as? [String: Any])
      time["at"] = try #require(time["at"] as? Double) - 8 * 3_600_000
      responses[0][key] = time
    }
    if let recurrence = responses[0]["recurrence"] as? Double {
      responses[0]["recurrence"] = recurrence - 8 * 3_600_000
    }
    fields["responses"] = responses
    text = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
  }
  // Runs while a read of the same task is under way, which then returns the document it started
  // with. The worker reads in tasks of its own.
  @TaskLocal static var duringRead: (@MainActor @Sendable () async -> Void)?
  // The first read after the next commit still returns the document before it.
  private var lags = false
  private var older: MailboxDocument?
  func lag() { lags = true }
  /// Set while the same task may read only what this device keeps. The open message reads in tasks
  /// of its own.
  @TaskLocal static var onlyLocally = false
  /// Runs while a local read of the same task is under way.
  @TaskLocal static var duringLocalRead: (@MainActor @Sendable () async -> Void)?
  func readLocally() async throws(MailboxFailure) -> MailboxDocument {
    let document = try current()
    if let hook = Self.duringLocalRead {
      await Self.$duringLocalRead.withValue(nil) { await hook() }
    }
    return document
  }
  func read() async throws(MailboxFailure) -> MailboxDocument {
    if Self.onlyLocally { Issue.record("The mailbox was read remotely") }
    if let older {
      self.older = nil
      return older
    }
    let document = try current()
    if let hook = Self.duringRead { await Self.$duringRead.withValue(nil) { await hook() } }
    return document
  }
  private func current() throws(MailboxFailure) -> MailboxDocument {
    guard !replaced else { throw .invalidated }
    return MailboxDocument(
      revision: .init(scope: scope, number: revision), document: text, cacheOnly: cacheOnly)
  }
  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  {
    guard expectedRevision == (try current()).revision else { throw .conflict }
    guard writes > 0 else { throw .unavailable }
    writes -= 1
    if lags { (lags, older) = (false, try current()) }
    text = document
    revision += 1
    if let left = lostReply {
      lostReply = left == 0 ? nil : left - 1
      if left == 0 { throw .unavailable }
    }
    return try current().revision
  }
  private var cached: String?
  private(set) var rawReads = 0

  func oldBody() {
    cached =
      #"{"version":2,"id":"m1","text":"old","attachments":[],"headers":{"from":"pat@example.org"}}"#
  }
  func alternativeBody() {
    cached = #"""
      {"version":2,"id":"m1","text":"fallback <script>","html":"<p>formatted body</p>",
      "attachments":[],"headers":{"from":"pat@example.org","to":"from@example.org"}}
      """#
  }
  func remoteImageBody() {
    cached = #"""
      {"version":2,"id":"m1","text":"Sale ends today","html":"<img src=\"https://images.example/map\">",
      "attachments":[],"headers":{"from":"pat@example.org","to":"from@example.org"}}
      """#
  }
  func malformedBody() {
    oldBody()
    rawSource = Data("Content-Type: text/plain\r\nContent-Type: text/html\r\n\r\nbody".utf8)
  }
  private var rawSource: Data?
  private static func letter(remote: Bool) -> String {
    "<p>Join us</p>" + (remote ? "<img src='https://images.example/map' alt='map'>" : "")
  }
  /// The text and the invitation are known, but the files cannot be listed until `findFiles`.
  func missFiles(remote: Bool) throws {
    malformedBody()
    let fields: [String: Any?] = [
      "version": 2, "id": "m1", "html": Self.letter(remote: remote), "calendar": calendar,
      "headers": ["messageId": "<meeting@example.org>", "from": "Pat <pat@example.org>"],
    ]
    cached = String(
      decoding: try JSONSerialization.data(withJSONObject: fields.compactMapValues(\.self)),
      as: UTF8.self)
  }
  func findFiles(remote: Bool) {
    rawSource = Data(
      """
      Message-ID: <meeting@example.org>
      From: Pat <pat@example.org>
      Content-Type: multipart/mixed; boundary=r

      --r
      Content-Type: text/html

      \(Self.letter(remote: remote))
      --r
      Content-Type: text/calendar; method=REQUEST

      \(calendar ?? "")
      --r
      Content-Type: application/pdf; name=plan.pdf
      Content-Disposition: attachment; filename=plan.pdf

      pdf
      --r--
      """.utf8)
  }
  func oldImageBody() {
    cached =
      #"{"version":2,"id":"m1","html":"<img src=\"cid:picture\"><img src=\"cid:missing\">","attachments":[]}"#
    rawSource = Data(
      """
      Content-Type: multipart/related; boundary=r

      --r
      Content-Type: text/html

      <img src="cid:picture"><img src="cid:missing">
      --r
      Content-Type: image/png
      Content-ID: <picture>
      Content-Transfer-Encoding: base64

      iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg==
      --r--
      """.utf8)
  }
  func source(id: String) throws -> Data {
    rawReads += 1
    if let rawSource { return rawSource }
    let field = header.map { "List-Unsubscribe: \($0)\r\n" } ?? ""
    return Data(
      "From: Pat <pat@example.org>\r\nReply-To: team@example.org\r\n\(field)Content-Type: text/plain\r\n\r\nold"
        .utf8)
  }
  @discardableResult func cache(
    _ document: String, id: String, preflight: Bool = true, protectedIDs: [String],
    revision: MailboxRevision
  ) throws(MailboxFailure) -> Bool {
    guard revision == (try current()).revision else { throw .conflict }
    cached = document
    return true
  }
  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    throws(MailboxFailure) -> String
  {
    throw .unavailable
  }
  func discard(_ file: String) {}

  func exportSnapshot() throws -> (address: String, snapshot: MailboxDocument) {
    ("from@example.org", try current())
  }
  func body(id: String, readOnly: Bool) throws -> String? {
    if Self.onlyLocally { Issue.record("The message was read remotely") }
    bodiesRead.append(id)
    if unavailable.contains(id) { throw MailboxFailure.unavailable }
    return try exportBody(id: id)
  }
  func exportBody(id: String) throws -> String? {
    if let cached { return cached }
    var values: [String: Any] = [
      "version": 2, "id": id, "text": "body <script>", "attachments": [],
    ]
    values["calendar"] = id == "m1" ? calendar : received[id]
    var headers = [
      "messageId": "<meeting@example.org>", "from": sender, "to": "from@example.org",
      "listUnsubscribePost": "List-Unsubscribe=One-Click",
    ]
    headers["listId"] = listID
    headers["listUnsubscribe"] = header
    values["headers"] = headers
    return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
  }

  func open() async throws -> MessageReader {
    let worker = MailboxWorker(mailbox: self, profile: "personal")
    let inbox = try await worker.open(profile: "personal")
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first)
    return try await worker.presentation(row, in: inbox) { self }
  }
}

@Test(arguments: [true, false]) func gmailFillsOlderActionCacheOnce(offered: Bool) async throws {
  let letters = Letters(header: offered ? mailto : nil)
  await letters.oldBody()
  for _ in 0..<2 {
    let reader = try await letters.open()
    #expect((reader.unsubscribe != nil) == offered)
    #expect(reader.correspondence?["reply-to"] == "team@example.org")
  }
  #expect(await letters.rawReads == 1)
}

extension Gmail: GmailSource {
  func source(id: String) throws -> Data { try readSource(id) }
  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    throws(MailboxFailure) -> String
  {
    throw .unavailable
  }
  func discard(_ file: String) {}
}

@Test func gmailOpensNewArrivalAndReopensOffline() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  await store.useCache(true)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reader(row, in: inbox) }
  #expect(await store.bodyRequests == 0)
  await store.useCache(false)
  #expect(try await worker.reader(row, in: inbox).plainText == "Invoice 1")
  await worker.close(inbox)

  await store.useCache(true)
  let restored = await store.worker()
  let window = try await restored.open(profile: "personal")
  var updates = window.snapshots.makeAsyncIterator()
  let saved = try #require(await updates.next()?.rows.first)
  let reader = try await restored.presentation(saved, in: window) { Letters() }
  #expect(reader.body.plainText == "Invoice 1")
  #expect(reader.attachments.map(\.name) == ["attached.txt"])
  #expect(await store.bodyRequests == 2)
}

@Test func gmailRefreshesLegacyAddressingWithoutLosingOfflineText() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let legacy =
    #"{"version":2,"id":"1","text":"old","attachments":[],"headers":{"from":"pat@example.org"}}"#
  try await store.cache(legacy, id: "1", protectedIDs: [], revision: store.read().revision)
  await store.useCache(true)
  let offline = try await worker.presentation(row, in: inbox) { Letters() }
  #expect(offline.body.plainText == "old" && offline.correspondence == nil)
  #expect(await store.bodyRequests == 0)

  await store.useCache(false)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"text/plain","headers":[
      {"name":"From","value":"pat@example.org"},{"name":"Reply-To","value":"team@example.org"},
      {"name":"Bcc","value":"private@example.org"}],"body":{"size":3,"data":"YWJj"}}}
    """)
  for offline in [false, true] {
    await store.useCache(offline)
    let reader = try await worker.presentation(row, in: inbox) { Letters() }
    #expect(reader.correspondence?["reply-to"] == "team@example.org")
    #expect(reader.correspondence?["bcc"] == nil)
  }
  #expect(await store.bodyRequests == 1)
}

@Test func gmailSearchOpensUnlistedMessageWithoutCaching() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  await store.change(["2"], to: ["INBOX"], event: "messagesAdded")
  let inbox = try await worker.open(profile: "personal")
  let hit = try #require(
    try await worker.search("invoice", in: inbox).first { $0.message.id == "2" })
  let reader = try await worker.presentation(hit, in: inbox) { Letters() }
  #expect(
    reader.body.plainText == "Invoice 2" && reader.attachments.map(\.name) == ["attached.txt"])
  #expect(await store.savedBodies.isEmpty)
}

@Test func gmailMalformedSourceKeepsCachedText() async throws {
  let letters = Letters()
  await letters.malformedBody()
  let reader = try await letters.open()
  #expect(reader.body.plainText == "old" && reader.unsubscribe == nil)
  #expect(await letters.rawReads == 1)
}

@Test func gmailReopensIncompleteImageCache() async throws {
  let letters = Letters()
  await letters.oldImageBody()
  let first = try await letters.open()
  let image = try #require(first.body.rich?.inlineImages[0])
  for offline in [false, true] {
    if offline { await letters.offline() }
    let reader = try await letters.open()
    #expect(reader.body.rich?.inlineImages[0]?.source == image.source)
    #expect(reader.body.rich?.inlineImages.count == 1)
  }
  #expect(await letters.rawReads == 1)
}

#if os(macOS)
  @Test(.hangLimit, arguments: [false, true])
  @MainActor func macForwardCannotDropResolvedInlineImages(cached: Bool) async throws {
    let letters = Letters()
    await letters.oldImageBody()
    if cached {
      let reader = try await letters.open()
      await reader.close()
      await letters.offline()
    }
    let worker = MailboxWorker(mailbox: letters, profile: "personal")
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    let subscription = Task { await inbox.observe() }
    defer { subscription.cancel() }
    for await ready in Observations({ inbox.model.snapshot != nil }) where ready { break }
    let id = try #require(inbox.model.snapshot?.rows.first?.id)
    inbox.model.select(id)
    for await ready in Observations({ inbox.model.body != nil }) where ready { break }
    // A legacy cache may resolve the image only when the response loads fresh headers.
    #expect(inbox.allows(.forward) == !cached)
    await #expect(throws: DraftFailure.unavailable) {
      _ = try await inbox.response(.forward, selection: id) { letters }
    }
    #expect(inbox.allows(.reply))
    let (reply, source) = try await inbox.response(.reply, selection: id) { letters }
    await source.close()
    #expect(source.body.rich?.inlineImages.count == 1 && source.attachments.isEmpty)
    #expect(reply.response?.kind == .reply)
  }

  @Test(.hangLimit) @MainActor func macAsksForImagesAgainInAnotherView() async throws {
    let letters = Letters()
    await letters.remoteImageBody()
    let worker = MailboxWorker(mailbox: letters, profile: "personal")
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    inbox.transfer = { letters }
    for view in [nil, home.id] {
      inbox.choose(view)
      let subscription = Task { await inbox.observe() }
      defer { subscription.cancel() }
      for await ready in Observations({ inbox.model.snapshot != nil }) where ready { break }
      inbox.model.select(try #require(inbox.model.snapshot?.rows.first?.id))
      for await ready in Observations({ inbox.model.body != nil }) where ready { break }
      let open = try #require(inbox.model.open), reader = try #require(open.presentation)
      #expect(inbox.model.asksForImages(open))
      #expect(inbox.printPage?.1.contains("Sale ends today") == true)
      inbox.model.loadImages(for: reader)
      #expect(!inbox.model.asksForImages(open))
    }
  }

  @Test(.hangLimit) @MainActor func macShowsASavedBodyWithoutAskingTheProvider() async throws {
    let letters = Letters()
    await letters.oldBody()
    let worker = MailboxWorker(mailbox: letters, profile: "personal")
    let home = InboxConnection(address: "home@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [home]))
    inbox.transfer = { letters }
    inbox.choose(home.id)
    let subscription = Task { await inbox.observe() }
    defer { subscription.cancel() }
    for await ready in Observations({ inbox.model.snapshot != nil }) where ready { break }
    let id = try #require(inbox.model.snapshot?.rows.first?.id)
    inbox.model.select(id)
    for await ready in Observations({ inbox.model.body != nil }) where ready { break }
    #expect(inbox.model.body?.plainText == "old")
    #expect(await letters.rawReads == 0)
    // Reply and Forward still read the addressing that the saved body lacks.
    let window = try #require(inbox.model.window)
    let reader = try await window.presentation(id) { letters }
    #expect(reader.correspondence?["reply-to"] == "team@example.org")
    #expect(await letters.rawReads == 1)
  }
#endif

@Test func allDayDurationAcceptsLeadingZeros() throws {
  let day = invitation.replacing(
    "DTSTART;TZID=Pacific Standard Time:20261103T120000",
    with: "DTSTART;VALUE=DATE:20261103")
  func event(_ duration: String) throws -> Invitation {
    try Invitation(day.replacing("PT1H", with: duration))
  }
  #expect(try event("P01D").end?.at == event("P1D").end?.at)
  #expect(try event("P01W").end?.at == event("P7D").end?.at)
  #expect(throws: (any Error).self) { try event("P0D") }
}

@Test func invitationReplyPreservesCalendarIdentifiers() throws {
  let source = invitation.replacing("UID:event-1", with: "UID: event-1 ")
    .replacing("from@", with: "from%2Btag@")
    .replacing("pat@", with: "pat%2Bguest@")
  let event = try Invitation(source)
  #expect(event.uid == " event-1 " && event.organizer == "pat+guest@example.org")
  let reply = try event.reply(
    .accepted, from: "from+tag@example.org", at: Date(timeIntervalSince1970: 0))
  #expect(reply.contains("UID: event-1 \r\n") && reply.contains("mailto:from%2Btag@example.org"))
  #expect(reply.contains("mailto:pat%2Bguest@example.org"))
}

@Test(arguments: ["?subject=pat@example.org", "pat?cc=sam@example.org", "pat#sam@example.org"])
func anOrganizerLinkWithMoreThanAnAddressIsRefused(link: String) throws {
  let named = { invitation.replacing("mailto:pat@example.org", with: "mailto:" + $0) }
  #expect(throws: (any Error).self) { try Invitation(named(link)) }
  let encoded = link.replacing("?", with: "%3F").replacing("#", with: "%23")
  #expect(try Invitation(named(encoded)).organizer == link)
}

@Test(.hangLimit) @MainActor func weeklyInvitationsSkipMissingLocalTimes() async throws {
  for (start, end, expected) in [
    ("Europe/Prague:20270321T023000", "UNTIL=20270328T020000Z", ["2027-03-21T01:30:00Z"]),
    ("Europe/Prague:20270321T023000", "COUNT=2", ["2027-03-21T01:30:00Z", "2027-04-04T00:30:00Z"]),
    ("Europe/Prague:20270328T023000", "COUNT=2", ["2027-03-28T01:30:00Z", "2027-04-04T00:30:00Z"]),
    ("Pacific/Apia:20111223T140000", "COUNT=2", ["2011-12-24T00:00:00Z", "2012-01-06T00:00:00Z"]),
  ] {
    let source = invitation.replacing(
      "Pacific Standard Time:20261103T120000", with: start
    )
    .replacing("DURATION:PT1H", with: "RRULE:FREQ=WEEKLY;" + end)
    let times = try expected.map {
      try Date.ISO8601FormatStyle().parse($0).timeIntervalSince1970 * 1000
    }
    #expect(try Invitation(source).weeklyStarts == times)

    // A weekly rule of a calendar would have other meetings than those.
    let (reader, _, _, observing) = try await openInvitation(source)
    defer { observing.cancel() }
    let device = ScenarioDeviceCalendars(.allowed)
    let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
    _ = try? await calendar.add(reader, titled: "Project review", to: "work")
    #expect(await device.events.count == (times.count == 1 ? 1 : 0))
  }
}

@Test @MainActor func invitationCardNamesTheMeetingsAResponseAnswers() throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let prague = try #require(TimeZone(identifier: "Europe/Prague"))
  let source = invitation.replacing("CN=Pat", with: "CN=\"Fischer, Lena\"")
    .replacing(
      "TZID=Pacific Standard Time:20261103T120000", with: "TZID=Europe/Lisbon:20261106T130000")
  let rule = "\nRRULE:FREQ=WEEKLY;COUNT="
  let one = "\nRECURRENCE-ID;TZID=Europe/Lisbon:20261106T130000"
  func summary(
    _ extra: String, method: String = "REQUEST", device: TimeZone? = nil
  ) throws -> (Invitation, InvitationSummary) {
    let event = try Invitation(
      source.replacing("DURATION:PT1H", with: "DURATION:PT1H" + extra)
        .replacing("REQUEST", with: method))
    return (event, InvitationSummary(event, catalog: catalog, device: device ?? prague))
  }
  func notice(_ shown: (event: Invitation, summary: InvitationSummary)) -> InvitationNotice? {
    InvitationResponse().notice(
      shown.event, summary: shown.summary, mailbox: "from@example.org", provider: "Gmail",
      catalog: catalog)
  }

  let (_, series) = try summary(rule + "7")
  #expect(series.time.when.hasPrefix("Fridays, "))
  #expect(series.repeats?.hasPrefix("Every week from ") == true)
  #expect(series.repeats?.contains("18") == true && series.repeats?.contains("2026") == true)
  #expect(series.scope == "Your response applies to every meeting in the series.")
  // Surname-first names still greet the organizer by the given name.
  #expect(series.organizer == "Fischer, Lena" && series.firstName == "Lena")
  #expect(series.time.organizerTime?.contains("For Lena in Lisbon") == true)
  // Denver and Lisbon change clocks on different dates, so later meetings move for the device.
  let denver = try #require(TimeZone(identifier: "America/Denver"))
  #expect(try summary(rule + "30", device: denver).1.time.when.contains("2026"))

  let (_, meeting) = try summary(one)
  #expect(meeting.heading == "Invitation from Fischer, Lena · one meeting")
  #expect(meeting.repeats == "One meeting in a series")
  #expect(meeting.time.when.contains("2026") && meeting.scope?.contains("6") == true)
  #expect(meeting.scope?.contains("2026") == false)

  let cancelled = try summary(one, method: "CANCEL")
  #expect(cancelled.1.cancelled && cancelled.1.repeats == "One meeting in a series")
  #expect(notice(cancelled)?.title == "This meeting was cancelled")

  // An update that names both a series and one meeting stays unanswerable, even as a cancellation.
  for method in ["REQUEST", "CANCEL"] {
    let shown = try summary(rule + "7" + one, method: method)
    #expect(!shown.1.cancelled && shown.1.repeats == nil && shown.1.scope == nil)
    #expect(shown.1.heading == "Invitation from Fischer, Lena")
    #expect(notice(shown)?.title == "Unwired can’t tell which meeting this is")
    #expect(notice(shown)?.detail.hasSuffix("Ask Lena to send it again.") == true)
    #expect(!shown.0.invites("from@example.org"))
  }

  // Britain writes 09:00. The card leaves the hour unpadded, in both time zones.
  let british = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: british, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: british) }
  try Data(#"[{"code":"en_GB","name":"Test"}]"#.utf8)
    .write(to: british.appending(path: "languages.json"))
  try FileManager.default.copyItem(
    at: directory.appending(path: "en.json"), to: british.appending(path: "en_GB.json"))
  let padding = InterfaceCatalog(directory: british, defaults: defaults)
  padding.override = "en_GB"
  func early(_ extra: String) throws -> (event: Invitation, summary: InvitationSummary) {
    let event = try Invitation(
      source.replacing("T130000", with: "T080000")
        .replacing("DURATION:PT1H", with: "DURATION:PT1H" + extra))
    return (event, InvitationSummary(event, catalog: padding, device: prague))
  }
  #expect(try early(rule + "7").summary.time.when == "Fridays, 9:00–10:00")
  let morning = try early("")
  #expect(morning.summary.time.when.hasSuffix(", 9:00–10:00"))
  #expect(morning.summary.time.organizerTime?.hasSuffix(" in Lisbon: 8:00–9:00.") == true)
  let sent = try #require(
    Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: .now))
  let answer = try JSONDecoder().decode(
    InvitationRecord.self,
    from: Data(
      #"{"uid":"u","sequence":0,"choice":"accepted","kind":"sent","at":\#(sent.timeIntervalSince1970 * 1000)}"#
        .utf8))
  let confirmed = InvitationResponse(status: .sent(answer), provider: .gmail).notice(
    morning.event, summary: morning.summary, mailbox: "from@example.org", provider: "Gmail",
    catalog: padding)
  #expect(confirmed?.detail.contains(" at 9:41.") == true)
}

@Test @MainActor func invitationCardReportsEachOutboxState() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let event = try #require(reader.invitation)
  #expect(vault.reopen().deliveryProvider(reader) == .imap)
  guard case .pending(let entry) = try await vault.reopen().respond(.accepted, to: reader) else {
    Issue.record("No IMAP response")
    return
  }
  let expected: [(OutboxEntry.State, DeliveryFailure?, title: String, detail: String, Bool)] = [
    (.waiting, nil, "In the Outbox", "Your Accept response is queued. Undo is available.", true),
    (.queued, .offline, "In the Outbox", "Waiting to send", true),
    (.sending, nil, "In the Outbox", "Sending your Accept", true),
    (.filing, nil, "In the Outbox", "Sending your Accept", true),
    (.unknown, nil, "Delivery unknown", "It may have been sent.", false),
    (.failed, .refused, "Not sent", "The mail server refused", false),
    (.failed, .authorization, "IMAP needs you to sign in again", "Nothing has been sent", false),
    (.failed, .mailbox, "Not sent", "was removed from Unwired", false),
    (.failed, .tooLarge, "Not sent", "Nothing was sent.", false),
    (.failed, .sentFolder, "Not sent", "one Sent folder for from@example.org", false),
  ]
  for (state, problem, title, detail, underWay) in expected {
    let response = InvitationResponse(
      status: .pending(entry.moving(to: state, problem)), provider: .imap)
    let notice = response.notice(
      event, summary: InvitationSummary(event, catalog: catalog), mailbox: "from@example.org",
      provider: "IMAP", catalog: catalog)
    #expect(notice?.title == title, "\(state)")
    #expect(notice?.detail.contains(detail) == true, "\(state)")
    #expect(response.underWay == underWay, "\(state)")
  }

  // A new password answers the refusal, and the response waits for another choice.
  let outbox = vault.reopen(), refusals = RefusedMail()
  outbox.refusals = refusals
  let failed = entry.moving(to: .failed, .authorization)
  refusals.update([failed])
  let outgoing = Outgoing(profile: "personal", outbox: outbox, catalog: catalog) { _ in }
  for (signedIn, detail, status) in [
    (false, "until you sign in", "Enter it again in Settings."),
    (true, "Nothing was sent. Choose a", "Nothing was sent. Choose a"),
  ] {
    if signedIn { refusals.answer(entry.draft.connection) }
    let notice = InvitationResponse(status: .pending(failed), provider: .imap).notice(
      event, summary: InvitationSummary(event, catalog: catalog), mailbox: "from@example.org",
      provider: "IMAP", outbox: outbox, catalog: catalog)
    #expect(notice?.detail.contains(detail) == true)
    #expect(outgoing.status(failed).contains(status))
  }
}

@MainActor private func openFirst(
  _ worker: MailboxWorker, vault: DeliveryFixture, catalog: InterfaceCatalog, query: String = "",
  view: MailboxSelection = .inboxes
) async throws -> (MobileScene, Task<Void, Never>) {
  let scene = MobileScene(
    connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
    drafts: DraftRepository(vault), outbox: vault.reopen(), catalog: catalog,
    transfer: { Letters() })
  return (scene, try await openFirst(in: scene.inbox, query: query, view: view))
}

@MainActor private func openFirst(
  in inbox: InboxModel, query: String = "", view: MailboxSelection = .inboxes
) async throws -> Task<Void, Never> {
  let observing = Task { await inbox.observe(profile: "personal", view: view, query: query) }
  try await waitUntil { inbox.snapshot != nil }
  inbox.select(inbox.snapshot?.rows.first?.id)
  try await waitUntil { inbox.presentation != nil || inbox.readerFailed }
  return observing
}

extension Letters {
  /// Commits, and waits until the open message has followed the published revision.
  @MainActor fileprivate func publish(
    _ worker: MailboxWorker, to reader: MessageReader, in scene: MobileScene
  ) async throws {
    await commitUnrelated()
    let revision = await revision
    _ = try await worker.open(profile: "personal")
    try await waitUntil { scene.inbox.snapshot?.coverage.first?.revision == revision }
    try await waitUntil { (try? await reader.requireCurrent()) != nil }
  }
}

@Test(.hangLimit) @MainActor
func followedInvitationReportsARefusedMailbox() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let event = try #require(reader.invitation)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  await response.update(reader: reader, in: scene, choice: .accepted)
  #expect(response.underWay && spoken.count == 1)
  // The server that sends says whose it is, whatever the address.
  for (address, host, name) in [
    ("a@b.org", "smtp.fastmail.com", "fastmail"), ("a@b.org", "smtp.mail.me.com", "icloud"),
    ("a@b.org", "smtp.b.org", nil), ("a@icloud.com", "smtp.b.org", nil),
  ] {
    let mailbox = InboxConnection(address: address, worker: worker, smtpHost: host) {}
    #expect(mailbox.reviewedProvider == name)
  }
  // An address at iCloud does not make other servers iCloud's.
  let moved = InboxConnection(
    address: "a@icloud.com", worker: worker, providerLabel: "iCloud Mail",
    imapHost: "imap.b.org", smtpHost: "smtp.b.org"
  ) {}
  #expect(moved.signInProvider(catalog) == "IMAP" && moved.invitationProvider(catalog) == "IMAP")
  // Either server can refuse the password, so one provider's name needs both.
  for (host, name) in [("imap.fastmail.com", "Fastmail"), ("imap.b.org", "IMAP")] {
    let mailbox = InboxConnection(
      address: "a@b.org", worker: worker, imapHost: host, smtpHost: "smtp.fastmail.com"
    ) {}
    #expect(mailbox.signInProvider(catalog) == name)
  }
  let following = Task { await response.follow(reader: reader, in: scene) }
  vault.access = .authorizationRequired
  vault.time += 10_000
  #expect(try await vault.run()?.problem == .authorization)
  await following.value
  let notice = response.notice(
    event, summary: InvitationSummary(event, catalog: catalog), mailbox: "from@example.org",
    provider: "IMAP", catalog: catalog)
  #expect(!response.underWay && notice?.title == "IMAP needs you to sign in again")
  #expect(try spoken.last?.hasSuffix(#require(notice?.detail)) == true)
}

#if os(macOS)
  /// The mailbox keeps one answer for both organizers, so the card calls this invitation older.
  @Test(.hangLimit) @MainActor func theCardOffersAnotherOrganizersMeeting() async throws {
    let (reader, scene, letters, observing) = try await openInvitation(invitation)
    defer { observing.cancel() }
    await letters.receive(invitation.replacing("pat@example.org", with: "sam@example.org"))
    await letters.answered(
      """
      {"kind":"sent","uid":"event-1","sequence":2,"zoned":true,"choice":"accepted",
      "at":1793613120000,"message":"m2"}
      """)
    let device = ScenarioDeviceCalendars(.undecided)
    let content = NSHostingView(
      rootView: InvitationCard(
        reader: reader, host: scene, mailbox: try #require(scene.readerMailbox), compact: false
      ).frame(width: 600).environment(
        \.invitationCalendar, InvitationCalendar(device, store: ScenarioInvitationEvents())))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = content
    window.orderFront(nil)
    // Only Add to Calendar… asks for access, and it ends the last row.
    try await waitUntil {
      content.layoutSubtreeIfNeeded()
      for y in stride(from: 4, to: content.bounds.height, by: 12) {
        try click(window, at: NSPoint(x: 540, y: y))
      }
      return await device.access() == .on
    }
  }

  @Test(.hangLimit, arguments: ["Work", String(repeating: "Engineering reviews ", count: 5)])
  @MainActor func theCalendarPickerStaysInItsPopover(title: String) async throws {
    let (reader, _, _, observing) = try await openInvitation(invitation)
    defer { observing.cancel() }
    let catalog = shippedCatalog(), event = try #require(reader.invitation)
    let calendar = DeviceCalendar(id: "work", title: title, account: .init(id: "a", name: "iCloud"))
    let content = NSHostingView(
      rootView: InvitationCalendarPrompt(
        choice: .constant(.init(calendars: [calendar], selected: "work")), event: event,
        summary: InvitationSummary(event, catalog: catalog), catalog: catalog, add: {}, cancel: {}))
    content.frame.size = content.fittingSize
    content.layoutSubtreeIfNeeded()
    func picker(in view: NSView) -> NSPopUpButton? {
      view as? NSPopUpButton ?? view.subviews.lazy.compactMap(picker).first
    }
    let button = try #require(picker(in: content))
    #expect(content.bounds.width == 300)
    #expect(content.convert(button.bounds, from: button).maxX <= 300 - MailSpacing.l)
    #expect(button.itemTitles.contains(title))
  }

  @Test(.hangLimit) @MainActor func aLongTitleScrollsInTheCalendarPopover() async throws {
    let (reader, _, _, observing) = try await openInvitation(
      invitation.replacing(
        "SUMMARY:Project review",
        with: "SUMMARY:" + String(repeating: "Agenda ", count: 400)))
    defer { observing.cancel() }
    let catalog = shippedCatalog(), event = try #require(reader.invitation)
    let content = NSHostingView(
      rootView: InvitationCalendarPrompt(
        choice: .constant(.init(calendars: ScenarioDeviceCalendars.calendars, selected: "work")),
        event: event, summary: InvitationSummary(event, catalog: catalog), catalog: catalog,
        add: {}, cancel: {}))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = content
    window.orderFront(nil)
    content.layoutSubtreeIfNeeded()
    func scroll(in view: NSView) -> NSScrollView? {
      view as? NSScrollView ?? view.subviews.lazy.compactMap(scroll).first
    }
    let view = try #require(scroll(in: content))
    #expect(view.frame.height == 600)
    try await waitUntil {
      content.layoutSubtreeIfNeeded()
      return (view.documentView?.frame.height ?? 0) > 1000
    }
  }

  @MainActor private func click(_ window: NSWindow, at point: NSPoint) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      window.sendEvent(
        try #require(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }
  }

  @Test(.hangLimit) @MainActor func refusedGmailCardOffersSignIn() async throws {
    let vault = DeliveryFixture()
    vault.access = .authorizationRequired
    let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
    let (scene, observing) = try await openFirst(worker, vault: vault, catalog: shippedCatalog())
    defer { observing.cancel() }
    var asked = [MailboxScope.Connection.ID]()
    scene.authorize = { asked.append($0) }
    let content = NSHostingView(
      rootView: InvitationCard(
        reader: try #require(scene.inbox.presentation), host: scene,
        mailbox: try #require(scene.readerMailbox), compact: false
      ).frame(width: 600))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = content
    window.orderFront(nil)
    // Only buttons take a click, and Sign In… leads the last row.
    try await waitUntil {
      content.layoutSubtreeIfNeeded()
      for y in stride(from: 4, to: content.bounds.height, by: 12) where asked.isEmpty {
        try click(window, at: NSPoint(x: 40, y: y))
      }
      return !asked.isEmpty
    }
    #expect(asked == [worker.scope.connection.id])
  }
#endif

@Test(.hangLimit) @MainActor
func undoTakesAWaitingInvitationResponseBackAndSaysWhenItCannot() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let outgoing = try #require(scene.outgoing)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  // Another window's card follows the answer without a commit to the mailbox. VoiceOver hears each
  // change from only one of them.
  let elsewhere = InvitationResponse { spoken.append($0) }
  let watching = Task { await elsewhere.refresh(reader: reader, in: scene) }
  defer { watching.cancel() }
  try await waitUntil { elsewhere.status == .unanswered }

  // A server that refuses the password leaves nothing in the Outbox, and the card offers sign-in.
  await vault.server.beforeRequest {
    if case .list = $0 { throw MailboxFailure.authorizationRequired }
  }
  await response.update(reader: reader, in: scene, choice: .accepted)
  await outgoing.reload()
  #expect(response.failure == .authorization && outgoing.entries.isEmpty)
  await vault.server.beforeRequest {
    if case .list = $0 { throw DeliveryFailure.sentFolder }
  }
  await response.update(reader: reader, in: scene, choice: .accepted)
  let refused = response.notice(reader: reader, in: scene)
  #expect(refused?.detail.contains("one Sent folder for from@example.org") == true)
  await vault.server.beforeRequest { _ in }

  await response.update(reader: reader, in: scene, choice: .accepted)
  await outgoing.reload()
  try await waitUntil { elsewhere.underWay }
  let entry = try #require(outgoing.entries.first)
  #expect(outgoing.title(entry) == "Project review")
  #expect(outgoing.status(entry) == "Undo available. Waiting to send.")
  #expect(outgoing.actions(entry) == [.undo, .open])

  // Storage that refuses leaves the response waiting, in the card and in the Outbox.
  vault.beforeCommit = { throw DraftFailure.unavailable }
  await response.undo(entry, reader: reader, in: scene)
  #expect(outgoing.undoRefused == [entry.id])
  #expect(outgoing.status(entry) == "Couldn’t undo. Still waiting to send.")
  #expect(response.notice(reader: reader, in: scene)?.title == "Couldn’t undo your response")
  #expect(spoken.last?.hasPrefix("Couldn’t undo your response.") == true)
  let other = Outgoing(profile: "personal", outbox: outgoing.outbox, catalog: catalog) { _ in }
  await other.reload()
  #expect(other.status(entry) == "Couldn’t undo. Still waiting to send.")
  // A card opened from the Outbox says so too.
  let reopened = InvitationResponse()
  await reopened.update(reader: reader, in: scene)
  #expect(reopened.notice(reader: reader, in: scene)?.title == "Couldn’t undo your response")

  vault.beforeCommit = nil
  await response.undo(entry, reader: reader, in: scene)
  #expect(outgoing.entries.isEmpty && outgoing.undoRefused.isEmpty)
  #expect(response.status == .unanswered && vault.submissions.isEmpty)
  try await waitUntil { elsewhere.status == .unanswered }
  #expect(zip(spoken, spoken.dropFirst()).allSatisfy { $0 != $1 })

  // The card offers Undo before this window's list has the response, and a newer read of the list
  // replaces any other.
  await response.update(reader: reader, in: scene, choice: .declined)
  guard case .pending(let next) = response.status else { Issue.record("Not queued"); return }
  #expect(outgoing.entries.isEmpty)
  // Storage that cannot even be read does not say whether it still waits.
  func refuseReads() {
    vault.beforeRead = {
      refuseReads()
      throw DraftFailure.unavailable
    }
  }
  refuseReads()
  await response.undo(next, reader: reader, in: scene)
  #expect(response.notice(reader: reader, in: scene)?.title == "Couldn’t check your response")
  let gate = AsyncStream.makeStream(of: Void.self)
  var newer: Task<Void, Never>?
  vault.beforeRead = {
    var reading = false
    vault.beforeRead = {
      reading = true
      for await _ in gate.stream {}
    }
    newer = Task { await outgoing.reload() }
    try await waitUntil { reading }
  }
  await response.undo(next, reader: reader, in: scene)
  gate.continuation.finish()
  await newer?.value
  #expect(response.status == .unanswered && outgoing.entries.isEmpty)
}

// Undo removes the response, and then its status cannot be read.
@Test(.hangLimit) @MainActor func undoneResponseLeavesTheCardWhenItsStatusCannotBeRead()
  async throws
{
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  await response.update(reader: reader, in: scene, choice: .accepted)
  guard case .pending(let entry) = response.status else { Issue.record("Not queued"); return }
  func refuseReads() {
    vault.beforeRead = {
      refuseReads()
      throw DraftFailure.unavailable
    }
  }
  vault.beforeCommit = { refuseReads() }
  await response.undo(entry, reader: reader, in: scene)
  #expect(response.status == nil)
  #expect(response.notice(reader: reader, in: scene)?.title == "Couldn’t check your response")
  #expect(
    spoken.last
      == "Project review was taken out of the Outbox and won’t be sent. "
      + "Couldn’t check your response. Choose Try Again.")
  vault.beforeRead = nil
  await response.update(reader: reader, in: scene)
  #expect(response.status == .unanswered && response.failure == nil)
}

enum UnseenUndo: CaseIterable {
  case saved, undoneElsewhere, sentMeanwhile, sentWithoutReceipt, refusedElsewhereToo
}

// The window's list still has the response, and only storage knows what became of it.
@Test(.hangLimit, arguments: UnseenUndo.allCases, [false, true]) @MainActor
func aFailedUndoReportsOnlyWhatStorageSays(_ cause: UnseenUndo, inOutbox: Bool) async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let outgoing = try #require(scene.outgoing)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  let watching = Task { await response.refresh(reader: reader, in: scene) }
  defer { watching.cancel() }
  await response.update(reader: reader, in: scene, choice: .accepted)
  await outgoing.reload()
  let entry = try #require(outgoing.entries.first)
  // An earlier refusal must not speak for this attempt.
  outgoing.outbox.undoRefused.insert(entry.id)

  func refuseReads() {
    vault.beforeRead = {
      refuseReads()
      throw DraftFailure.unavailable
    }
  }
  let gate = AsyncStream.makeStream(of: Void.self)
  var second: Task<Void, any Error>?
  switch cause {
  case .saved:
    vault.lostWrite = true
    vault.interrupt = { _ in
      refuseReads()
      return true
    }
  case .undoneElsewhere:
    vault.beforeRead = {
      try await outgoing.outbox.undoRequest(entry, profile: "personal")
      refuseReads()
      throw DraftFailure.unavailable
    }
  case .refusedElsewhereToo:
    // Another window's Undo begins while this one reads how its own ended.
    vault.beforeCommit = {
      vault.beforeRead = {
        vault.beforeRead = {
          var saving = false
          vault.beforeCommit = {
            saving = true
            for await _ in gate.stream {}
            throw DraftFailure.unavailable
          }
          second = Task { try await outgoing.outbox.undoRequest(entry, profile: "personal") }
          try await waitUntil { saving }
          refuseReads()
        }
      }
      throw DraftFailure.unavailable
    }
  case .sentMeanwhile, .sentWithoutReceipt:
    if cause == .sentWithoutReceipt {
      // The clock was corrected, so the Outbox keeps these in place of the new receipt.
      _ = try await outgoing.outbox.repository.update { document in
        for _ in 0..<20 {
          try document.replace(
            nil, with: nil,
            receipt: .init(
              id: .init(stringLiteral: UUID().uuidString.lowercased()), message: nil,
              sentAt: 1e13))
        }
      }
    }
    vault.answer = .response(.init(status: 200, body: ""))
    vault.beforeCommit = {
      vault.beforeRead = {
        vault.time = entry.sendAt
        await outgoing.outbox.resume()
        vault.time += 3_600_000
        await outgoing.outbox.resume()
        throw DraftFailure.unavailable
      }
      throw DraftFailure.unavailable
    }
  }
  if inOutbox {
    outgoing.folder = .outbox
    outgoing.announce = { spoken.append($0) }
    await outgoing.perform(.undo, on: entry)
  } else {
    await response.undo(entry, reader: reader, in: scene)
  }
  if cause == .refusedElsewhereToo {
    #expect(outgoing.undoRefused == [entry.id] && outgoing.outbox.handled == [entry.id])
    #expect(spoken.last?.hasPrefix("Couldn’t undo") == true)
    gate.continuation.finish()
    await #expect(throws: DraftFailure.unavailable) { try await second?.value }
    return
  }
  #expect(outgoing.undoRefused.isEmpty)
  guard cause == .saved || cause == .undoneElsewhere else {
    #expect(vault.submissions.count == 1 && !outgoing.failed)
    if inOutbox {
      #expect(
        spoken.last
          == (cause == .sentMeanwhile
            ? "Project review is in Sent." : catalog.text("outbox.invitation.unknown")))
    } else {
      guard case .sent = response.status else { Issue.record("Not sent"); return }
    }
    return
  }
  #expect(outgoing.failed)
  if inOutbox {
    #expect(spoken.last == catalog.text("outbox.listFailed"))
  } else {
    #expect(response.status == nil)
    #expect(spoken.last == "Couldn’t check your response. Choose Try Again.")
  }
  // The next read of the Outbox that succeeds settles the card. A window leaves the response for
  // its Outbox, which closes once empty.
  vault.interrupt = nil
  vault.beforeRead = nil
  await outgoing.reload()
  if !inOutbox {
    try await waitUntil { response.status == .unanswered && response.failure == nil }
  }
  #expect(outgoing.entries.isEmpty && vault.submissions.isEmpty)
}

// The time at which a response was found in Sent is not the time at which the server accepted it.
@Test(.hangLimit) @MainActor func aFailedReadAddsNoTimeToASentResponse() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let event = try #require(reader.invitation)
  let found = event.answer(.accepted, in: "7.3.INBOX").confirmed(1_000, accepted: false)
  let response = InvitationResponse(status: .sent(found), provider: .imap)
  let shown = response.notice(reader: reader, in: scene)
  var refused = 0
  vault.onSender = {
    refused += 1
    throw DraftFailure.unavailable
  }
  let watching = Task { await response.refresh(reader: reader, in: scene) }
  defer { watching.cancel() }
  try await waitUntil { refused > 1 }
  #expect(response.status == .sent(found))
  #expect(shown != nil && response.notice(reader: reader, in: scene) == shown)
  // A card that could not read the provider yet names no time either.
  let opened = InvitationResponse(status: .sent(found))
  #expect(opened.notice(reader: reader, in: scene) == shown)
}

// The window where the person acts says how that ends. A card in another window follows in silence.
@Test(.hangLimit) @MainActor
func outboxUndoIsHeardOnceAndEndsAtItsDeadline() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let outgoing = try #require(scene.outgoing)
  var spoken = [String](), card = [String]()
  let window = Outgoing(profile: "personal", outbox: outgoing.outbox, catalog: catalog) { _ in }
  window.announce = { spoken.append($0) }
  window.folder = .outbox
  let response = InvitationResponse { card.append($0) }
  await response.update(reader: reader, in: scene, choice: .accepted)
  await outgoing.reload()
  await window.reload()
  card = []
  let watching = Task { await response.refresh(reader: reader, in: scene) }
  defer { watching.cancel() }
  let following = Task { await response.follow(reader: reader, in: scene) }
  defer { following.cancel() }

  let entry = try #require(window.entries.first)
  vault.beforeCommit = { throw DraftFailure.unavailable }
  await window.perform(.undo, on: entry)
  #expect(spoken == ["Couldn’t undo. Still waiting to send."])
  // The card reads the response again each second.
  try await Task.sleep(for: .milliseconds(1_200))
  vault.beforeCommit = nil
  await window.perform(.undo, on: entry)
  #expect(spoken.last == "Project review was taken out of the Outbox and won’t be sent.")
  await outgoing.reload()
  try await waitUntil { response.status == .unanswered }
  #expect(spoken.count == 2 && card.isEmpty)

  // An earlier delivery can hold the pass beyond the deadline, and the saved row still waits.
  await response.update(reader: reader, in: scene, choice: .declined)
  await window.reload()
  // The window left its Outbox when that emptied.
  window.folder = .outbox
  let late = try #require(window.entries.first)
  vault.beforeCommit = { throw DraftFailure.unavailable }
  await window.perform(.undo, on: late)
  #expect(window.refusedUndo(late) && window.actions(late) == [.undo, .open])
  vault.beforeCommit = {
    vault.time += 10_000
    throw DraftFailure.unavailable
  }
  await window.perform(.undo, on: late)
  vault.beforeCommit = nil
  #expect(window.entries == [late] && late.state == .waiting)
  #expect(!window.refusedUndo(late) && window.actions(late) == [.open])
  #expect(spoken.last == "Waiting to send your response.")
  // The card says so before it reads the Outbox again.
  let read = InvitationResponse(status: .pending(late), provider: .imap)
  #expect(
    read.notice(reader: reader, in: scene)?.detail
      == "Waiting to send your Decline response from from@example.org.")
  await response.update(reader: reader, in: scene)
  guard case .pending(let shown) = response.status else { Issue.record("Not queued"); return }
  #expect(shown.state == .queued)
  #expect(
    response.notice(reader: reader, in: scene)?.detail
      == "Waiting to send your Decline response from from@example.org.")
}

// An invitation found only on the mail server opens again from the Outbox.
@Test(.hangLimit) @MainActor func outboxOpensAnInvitationThatWasNeverSaved() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let source = ICloudSource(vault.server, bytes: invitationMail)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let inbox = scene.inbox
  func reveal(_ id: String, online: Bool = true) async -> Bool {
    await inbox.reveal(
      id, thread: false, in: worker.scope, since: inbox.selections, online: online)
  }
  // A link or a notification opens saved mail only.
  #expect(await !reveal("7.3.Filed", online: false))
  // The same UID of another generation, or in a folder that is gone, is another message.
  #expect(await !reveal("8.3.Filed"))
  #expect(await !reveal("7.3.Gone"))
  #expect(await reveal("7.3.Filed"))
  #expect(inbox.selection?.message == "7.3.Filed")
  try await waitUntil { inbox.presentation?.invitation != nil }

  // It stays open through a later commit, and follows the saved copy once there is one.
  let session = try await worker.open(profile: "personal")
  let before = inbox.selected?.readerRevision
  _ = try await worker.folder("Saved", in: session)
  try await waitUntil { inbox.selected?.readerRevision != before }
  #expect(inbox.selection?.message == "7.3.Filed" && inbox.selected?.found == true)
  _ = try await worker.folder("Filed", in: session)
  try await waitUntil { inbox.selected?.found != true }
  #expect(inbox.selection?.message == "7.3.Filed" && inbox.selected != nil)
  await worker.close(session)
}

// Only Open Invitation asks the mail server. Search beside the list then gives the message back.
@Test(.hangLimit) @MainActor func onlyOpenInvitationLooksOnTheMailServer() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let scene = MobileScene(
    connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
    drafts: DraftRepository(vault), outbox: vault.reopen(), catalog: InterfaceCatalog(),
    transfer: { Letters() })
  scene.compact = false
  scene.navigate(.list(.mailbox(worker.scope, folder: nil)))
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot != nil }

  let connection = worker.scope.connection.id
  let link = "unwired-mail://message/7.3.Filed?mailbox=\(connection.rawValue)"
  let profile = "&profileId=\(scene.connection.profile)"
  scene.receive(.link(try #require(URL(string: link + profile))))
  #expect(!scene.failure)
  scene.loaded()
  try await #require(scene.revealTask).value
  #expect(scene.inbox === inbox && inbox.selection == nil && scene.failure)

  let draft = Draft(connection: connection, from: "", updatedAt: 0)
  let response = OutboxEntry(
    id: draft.id, draft: draft, message: .init(segments: [], size: 0, threadId: nil),
    sendAt: 0, epoch: "original", state: .failed)
  try #require(scene.outgoing).openInvitation(response, "7.3.Filed")
  scene.loaded()
  await scene.revealTask?.value
  #expect(inbox.selection?.message == "7.3.Filed" && !scene.failure)

  scene.searching = true
  #expect(inbox.selection == nil)
  scene.searching = false
  await scene.revealTask?.value
  #expect(inbox.selection?.message == "7.3.Filed")
}

// Each window's own check is heard, also when both leave delivery unknown.
@Test(.hangLimit) @MainActor func overlappingChecksAreEachHeard() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  var spoken = [String]()
  let windows = [0, 1].map { _ in InvitationResponse { spoken.append($0) } }
  await windows[0].update(reader: reader, in: scene, choice: .accepted)
  #expect(spoken.count == 1)
  async let first: Void = windows[0].update(reader: reader, in: scene, check: true)
  async let second: Void = windows[1].update(reader: reader, in: scene, check: true)
  _ = await (first, second)
  #expect(spoken.count == 3 && Set(spoken).count == 1)
}

@Test(.hangLimit) @MainActor
func checkAgainAnswersForItselfAndOnceAcrossWindows() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.provider = .imap
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let outgoing = try #require(scene.outgoing)
  let reader = try #require(scene.inbox.presentation)
  await InvitationResponse { _ in }.update(reader: reader, in: scene, choice: .accepted)
  vault.time += 10_000
  await outgoing.outbox.resume()
  defer { outgoing.outbox.pause() }
  await outgoing.reload()
  let entry = try #require(outgoing.entries.first)
  let unknown = outgoing.status(entry)
  await outgoing.perform(.check, on: entry)
  #expect(entry.state == .unknown && outgoing.status(entry) != unknown)

  // Sent cannot be read, so the last answer no longer stands.
  let gate = AsyncStream.makeStream(of: Void.self)
  await vault.server.beforeRequest { _ in
    for await _ in gate.stream {}
    throw MailboxFailure.unavailable
  }
  let other = Outgoing(profile: "personal", outbox: outgoing.outbox, catalog: catalog) { _ in }
  await other.reload()
  let checking = Task { await outgoing.perform(.check, on: entry) }
  try await waitUntil { other.busy(entry) }
  await other.perform(.check, on: entry)
  #expect(other.busy(entry))
  gate.continuation.finish()
  _ = await checking.value
  #expect(!other.busy(entry) && outgoing.status(entry) == unknown)
  #expect(vault.submissions.count == 1)

  // This window is still reading the list after its check when the other one's check starts.
  await vault.server.beforeRequest { _ in }
  let list = AsyncStream.makeStream(of: Void.self)
  var held = false, reading = false
  let slow = Outgoing(
    profile: "personal", outbox: outgoing.outbox,
    notificationsAllowed: {
      if held {
        reading = true
        for await _ in list.stream {}
      }
      return true
    }, catalog: catalog
  ) { _ in }
  var spoken = [String]()
  slow.announce = { spoken.append("slow: " + $0) }
  other.announce = { spoken.append("other: " + $0) }
  await slow.reload()
  held = true
  let first = Task { await slow.perform(.check, on: entry) }
  try await waitUntil { reading }
  #expect(!outgoing.busy(entry) && outgoing.status(entry) != unknown)
  await vault.server.beforeRequest { _ in throw MailboxFailure.unavailable }
  await other.perform(.check, on: entry)
  #expect(outgoing.status(entry) == unknown)
  held = false
  list.continuation.finish()
  _ = await first.value
  // Each window says what its own check found.
  #expect(
    spoken == [
      "other: " + unknown,
      "slow: Your Sent folder did not confirm this message. Check it on the mail server.",
    ])
  #expect(outgoing.status(entry) == unknown)

  // The list can't be read after the check, which still answers.
  await vault.server.beforeRequest { _ in
    await MainActor.run { vault.profileFailure = .unavailable }
    throw MailboxFailure.unavailable
  }
  await other.perform(.check, on: entry)
  #expect(other.failed && spoken.count == 3 && spoken.last == "other: " + unknown)

  // Sent has the message, and its saved receipt cannot be read back.
  vault.profileFailure = nil
  await vault.server.beforeRequest { _ in }
  await vault.server.copies(1)
  await other.reload()
  vault.beforeCommit = { vault.beforeRead = { throw DraftFailure.unavailable } }
  await other.perform(.check, on: entry)
  #expect(vault.beforeRead == nil && other.entries.isEmpty)
  #expect(spoken.last == "other: Project review is in Sent.")

  // A card whose read failed when the response left keeps reading until it has the answer.
  let card = InvitationResponse(status: .pending(entry), provider: .imap) { _ in }
  #expect(!card.follows(outgoing))
  await outgoing.reload()
  #expect(outgoing.entries.isEmpty && card.follows(outgoing))
  await card.follow(reader: reader, in: scene)
  guard case .sent = card.status else { Issue.record("Still \(card.status as Any)"); return }
  #expect(card.failure == nil && !card.follows(outgoing))
}

// A mailbox change during Check Again leaves only the replacement able to save what it found.
@Test(.hangLimit) @MainActor func aCheckHearsWhatTheReplacementFound() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  await InvitationResponse { _ in }.update(reader: reader, in: scene, choice: .accepted)
  vault.time += 10_000
  let first = try #require(scene.outbox)
  await first.resume()
  let unknown = try #require(try await first.list(profile: "personal").first)
  let (looked, look) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  defer { answer.finish() }
  await vault.server.beforeRequest { _ in
    look.finish()
    for await _ in answered {}
  }
  let check = Task { await first.check(unknown) }
  for await _ in looked {}

  let next = vault.changeMailboxes()
  next.time = vault.time
  let server = MailboxWorker(mailbox: next.server, profile: "personal")
  try await server.refresh(allowBackfill: { false })
  await next.server.copies(1)
  first.pause()
  let outbox = next.reopen()
  outbox.keepAnswers(of: first)
  defer { outbox.pause() }
  await outbox.resume()
  #expect(try await outbox.list(profile: "personal").isEmpty)
  answer.finish()
  #expect(await check.value == .confirmed)
  #expect(outbox.handled.contains(unknown.id) && outbox.live.receipted.isEmpty)
}

@Test(.hangLimit) @MainActor
func failedFirstAliasReadStillAllowsReplies() async throws {
  let letters = Letters()
  await letters.oldBody()
  let vault = DeliveryFixture()
  vault.aliasError = .unavailable
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  #expect(scene.inbox.presentation?.correspondence != nil)
  #expect(!scene.canRespond)
  await scene.refreshSenders()
  #expect(scene.canRespond)
}

@Test(.hangLimit) @MainActor
func imageConsentBelongsToTheMessageThatAsked() async throws {
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let settings = RemoteContentSettings(defaults: defaults)
  let letters = Letters()
  await letters.remoteImageBody()
  let inbox = InboxModel(
    workers: [MailboxWorker(mailbox: letters, profile: "personal")], remoteContent: settings)
  inbox.transfer = { Letters() }
  let observing = try await openFirst(in: inbox)
  defer { observing.cancel() }
  let reader = try #require(inbox.presentation)
  inbox.loadImages(for: try await Letters().open())
  #expect(inbox.remoteImages?.consent == false)
  inbox.loadImages(for: reader)
  #expect(inbox.remoteImages?.consent == true)
  // Never ends that consent. Asking again is new access.
  let before = inbox.remoteImages
  settings.choose(.never)
  settings.choose(.ask)
  #expect(inbox.remoteImages != before && inbox.remoteImages?.consent == false)
  #expect(before?.current() == false)
  settings.choose(.always)
  let always = inbox.remoteImages
  settings.choose(.never)
  settings.choose(.always)
  #expect(inbox.remoteImages != always)
}

// Storage that fails before the request proves nothing was sent. Failing afterwards does not.
@Test(
  .hangLimit,
  arguments: [
    (0, "Not sent", "Nothing was sent."), (1, "Delivery unknown", "may have sent"),
  ]) @MainActor
func invitationCardSaysNotSentOnlyWhenNothingLeft(
  writes: Int, title: String, detail: String
) async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let event = try #require(reader.invitation)
  await letters.allowWrites(writes)
  let response = InvitationResponse()
  await response.update(reader: reader, in: scene, choice: .accepted)
  let notice = response.notice(
    event, summary: InvitationSummary(event, catalog: catalog), mailbox: "from@example.org",
    provider: "Gmail", catalog: catalog)
  #expect(notice?.title == title && notice?.detail.contains(detail) == true)
  #expect(vault.submissions.count == writes)
  if writes == 1 {
    // A check that cannot save what it found still leaves delivery unknown.
    guard case .unknown(let answer) = response.status else {
      Issue.record("No recorded response"); return
    }
    vault.evidence = [try #require(answer.boundary)]
    await response.update(reader: reader, in: scene, check: true)
    #expect(vault.checks == 1 && response.failure == nil && response.status == .unknown(answer))
  }
  // A status that cannot be read claims nothing about delivery.
  await letters.replace()
  await response.update(reader: reader, in: scene, choice: .accepted)
  let unchecked = response.notice(
    event, summary: InvitationSummary(event, catalog: catalog), mailbox: "from@example.org",
    provider: "Gmail", catalog: catalog)
  #expect(unchecked?.title == "Couldn’t check your response")
}

@Test(.hangLimit, arguments: [DeliveryProvider.gmail, .microsoft]) @MainActor
func respondingAgainAfterUnknownDeliveryNeedsConsent(provider: DeliveryProvider) async throws {
  let vault = DeliveryFixture()
  vault.provider = provider
  vault.answer = .unknown
  let worker = MailboxWorker(
    mailbox: Letters(provider, calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let response = InvitationResponse()
  await response.update(reader: reader, in: scene, choice: .accepted)
  let unknown = try #require(response.status)
  guard case .unknown(let first) = unknown else { Issue.record("Delivery is known"); return }

  await response.update(reader: reader, in: scene, choice: .accepted)
  #expect(vault.submissions.count == 1 && response.status == unknown)

  // Nothing is known about the first response when the second one fails.
  vault.access = .authorizationRequired
  await response.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(vault.submissions.count == 1)
  #expect(response.status == unknown && response.failure == nil)
  vault.access = .verified
  vault.answer = .response(GmailReply(status: 400, body: ""))
  await response.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(vault.submissions.count == 2)
  #expect(response.status == unknown && response.failure == nil)

  vault.answer = .response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
  await response.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(vault.submissions.count == 3)
  guard case .sent = response.status else { Issue.record("The second response failed"); return }
  // Consent to an alert that is out of date repeats nothing.
  await response.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(vault.submissions.count == 3)
}

// #4732: the reader that sends a response gives way to the one that brings the missing files.
@Test(.hangLimit, arguments: [true, false], [true, false]) @MainActor
func aResponseEndsWhenMissingFilesLoadMeanwhile(remote: Bool, sent: Bool) async throws {
  let vault = DeliveryFixture()
  if !sent { vault.answer = .response(GmailReply(status: 400, body: "")) }
  let letters = Letters(calendar: invitation)
  try await letters.missFiles(remote: remote)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let inbox = scene.inbox, open = try #require(inbox.open)
  let reader = try #require(inbox.presentation)
  await open.reading?.value
  #expect(inbox.attachmentFailure(of: open) != nil && reader.invitation != nil)
  vault.duringSubmit = {
    await letters.findFiles(remote: remote)
    inbox.loadAttachments(of: open)
    do { try await waitUntil { inbox.attachmentFailure(of: open) == nil } } catch {
      Issue.record(error)
    }
  }
  let response = InvitationResponse()
  await response.update(reader: reader, in: scene, choice: .accepted)
  let next = try #require(inbox.presentation)
  #expect(next !== reader && next.attachments.map(\.name) == ["plan.pdf"])
  #expect(vault.submissions.count == 1)
  let status = try await scene.outbox?.invitationStatus(next)
  if sent { #expect(response.status == status) }
  // The card stays, and reading the record through the new reader changes nothing on it.
  let refreshing = Task { await response.refresh(reader: next, in: scene) }
  defer { refreshing.cancel() }
  if sent {
    guard case .sent = status else { Issue.record("The confirmation is missing"); return }
    // A card that began with another status shows that the new reader's read arrives.
    let card = InvitationResponse(status: .unanswered)
    let reading = Task { await card.refresh(reader: next, in: scene) }
    defer { reading.cancel() }
    try await waitUntil { card.status == status }
    #expect(response.status == status && response.failure == nil)
  } else {
    // A refused response keeps its outcome, so nothing changes.
    try await Task.sleep(for: .milliseconds(100))
    #expect(status == .unanswered && response.failure == .refused && response.choice == .accepted)
  }
  inbox.select(nil)
  try await waitUntil { (try? await reader.requireCurrent()) == nil }
}

// #4732: the reader hands over while its own check is under way. Only the next one decides then.
@Test(arguments: [true, false]) func aCheckFollowsTheReaderThatTakesOver(closed: Bool) async throws
{
  let body = ReaderBody(plainText: "Join us", rich: nil)
  let next = MessageReader(body: body, sender: nil, transfer: { Letters() }, validate: {})
  let checked = Mutex<MessageReader?>(nil)
  let reader = MessageReader(
    body: body, sender: nil, transfer: { Letters() },
    validate: {
      checked.withLock(\.self)?.handOver(to: next)
      if closed { await next.close() } else { throw MailboxFailure.invalidated }
    })
  checked.withLock { $0 = reader }
  if closed {
    await #expect(throws: MailboxFailure.invalidated) { try await reader.requireCurrent() }
  } else {
    try await reader.requireCurrent()
  }
}

// #4732: a search result is pinned to a revision, which the response's own first save advances.
// It is not sent when the files show another meeting, a cancelled one or one without this guest.
@Test(
  .hangLimit,
  arguments: [
    nil, ("UID:event-1", "UID:another"), ("METHOD:REQUEST", "METHOD:CANCEL"),
    ("from@example.org", "sam@example.org"),
  ])
@MainActor
func aSearchedResponseIsSentWhenMissingFilesLoadBeforeItsSave(revision: (String, String)?)
  async throws
{
  let vault = DeliveryFixture()
  let letters = Letters(calendar: invitation)
  try await letters.missFiles(remote: false)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: vault, catalog: InterfaceCatalog(), query: "pat")
  defer { observing.cancel() }
  let inbox = scene.inbox, open = try #require(inbox.open)
  let reader = try #require(inbox.presentation)
  await open.reading?.value
  let response = InvitationResponse()
  var loaded = false
  await Letters.$duringRead.withValue({
    guard !loaded else { return }
    loaded = true
    if let (text, other) = revision { await letters.reviseInvitation(text, to: other) }
    await letters.findFiles(remote: false)
    inbox.loadAttachments(of: open)
    do { try await waitUntil { inbox.attachmentFailure(of: open) == nil } } catch {
      Issue.record(error)
    }
  }) {
    await response.update(reader: reader, in: scene, choice: .accepted)
  }
  #expect(loaded && inbox.presentation !== reader)
  if revision != nil {
    #expect(vault.submissions.isEmpty)
    #expect(inbox.presentation?.invitation != nil)
    return
  }
  #expect(response.failure == nil && vault.submissions.count == 1)
  guard case .sent = response.status else { Issue.record("The confirmation is missing"); return }
}

@Test(.hangLimit) @MainActor func voiceOverHearsEachInvitationOutcomeOnce() async throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: catalog)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }

  // The card opens in silence.
  let refreshing = Task { await response.refresh(reader: reader, in: scene) }
  defer { refreshing.cancel() }
  try await waitUntil { response.status == .unanswered && !response.busy }
  #expect(spoken.isEmpty)

  await response.update(reader: reader, in: scene, choice: .accepted)
  guard case .unknown(let first) = response.status else {
    Issue.record("Delivery is known"); return
  }
  #expect(spoken.count == 1 && spoken[0].hasPrefix("Delivery unknown. "))
  // A read that changes nothing is silent. A check or a repeat that ends the same way is not.
  await response.update(reader: reader, in: scene, check: true)
  #expect(spoken == [spoken[0], spoken[0]])
  vault.answer = .response(GmailReply(status: 400, body: ""))
  await response.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(spoken == [spoken[0], spoken[0], spoken[0]])

  // Another window finds the response, and this one hears of it once.
  vault.evidence = [try #require(first.boundary)]
  _ = try await scene.outbox?.checkResponse(reader)
  response.cancelRepeat()
  try await waitUntil { response.status != .unknown(first) }
  #expect(spoken.count == 4 && spoken[3].hasPrefix("Accepted. "))
}

@Test(.hangLimit, arguments: ["", "pat"]) @MainActor
func mailboxChangesDoNotDisturbAnInvitationResponse(query: String) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: vault, catalog: InterfaceCatalog(), query: query)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  let refreshing = Task { await response.refresh(reader: reader, in: scene) }
  defer { refreshing.cancel() }
  try await waitUntil { response.status == .unanswered }
  func publish() async throws { try await letters.publish(worker, to: reader, in: scene) }

  // Nothing about the invitation changed.
  try await publish()
  #expect(spoken.isEmpty && response.status == .unanswered && response.failure == nil)

  // Another window's response is known before the person confirms the repeat.
  let first = try #require(
    await {
      await response.update(reader: reader, in: scene, choice: .accepted)
      if case .unknown(let answer) = response.status { return answer }
      return nil
    }())
  #expect(spoken.count == 1)
  response.asking = first
  vault.evidence = [try #require(first.boundary)]
  _ = try await scene.outbox?.checkResponse(reader)
  try await publish()
  #expect(response.asking == first && response.status == .unknown(first) && spoken.count == 1)
  response.cancelRepeat()
  try await waitUntil { response.status != .unknown(first) }
  guard case .sent = response.status else { Issue.record("The confirmation is missing"); return }
  #expect(spoken.count == 2)

  // The mailbox changes while a response is on its way.
  vault.duringSubmit = {
    do { try await publish() } catch { Issue.record(error) }
    #expect(response.busy && response.choice == .declined && spoken.count == 2)
  }
  vault.answer = .response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
  await response.update(reader: reader, in: scene, choice: .declined)
  guard case .sent(let answer) = response.status else {
    Issue.record("Nothing was sent"); return
  }
  #expect(answer.choice == .declined && vault.submissions.count == 2 && spoken.count == 3)
}

@Test(.hangLimit) @MainActor func choiceDuringAReadOutlivesItsOlderStatus() async throws {
  let vault = DeliveryFixture()
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  var chosen: InvitationStatus?
  var next = false
  let refreshing = Letters.$duringRead.withValue({
    // The next read begins once the older one has ended.
    guard chosen == nil else { next = true; return }
    await response.update(reader: reader, in: scene, choice: .accepted)
    chosen = response.status
  }) {
    Task { await response.refresh(reader: reader, in: scene) }
  }
  defer { refreshing.cancel() }
  try await waitUntil { next }
  guard case .sent = chosen else { Issue.record("The choice was lost"); return }
  #expect(response.status == chosen && vault.submissions.count == 1 && spoken.count == 1)
}

// Another reader of the mailbox can publish the saved response before a search follows it.
@Test(.hangLimit) @MainActor func searchedInvitationIsAnsweredWhenItsOwnSaveIsPublished()
  async throws
{
  let vault = DeliveryFixture()
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: vault, catalog: InterfaceCatalog(), query: "pat")
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let response = InvitationResponse { _ in }
  let opened = await letters.revision
  var published = false
  await Letters.$duringRead.withValue({
    guard !published, await letters.revision > opened else { return }
    published = (try? await worker.open(profile: "personal")) != nil
  }) {
    await response.update(reader: reader, in: scene, choice: .accepted)
  }
  #expect(published)
  #expect(response.failure == nil && vault.submissions.count == 1)
}

// A list can publish or follow one of the reader's saves after the reader saved again.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func searchedReaderKeepsItsLaterSave(followsEarlier: Bool) async throws {
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  var row = try #require(await snapshots.next()?.rows.first)
  row.searchRevision = await letters.revision
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let event = try #require(reader.invitation)
  let answers = ["=_first_a", "=_second_a"].map {
    var answer = event.answer(.accepted, in: "m1")
    answer.kind = "unknown"
    answer.boundary = $0
    return answer
  }
  let (first, second) = (answers[0], answers[1])
  try await reader.saveResponse(first, replacing: nil, revision: first)
  _ = try await worker.open(profile: "personal")
  // The worker has not seen the second save when the list follows the first one.
  await letters.lag()
  if followsEarlier {
    row.searchRevision = await letters.revision
    try await Letters.$duringRead.withValue({
      do {
        try await reader.saveResponse(second, replacing: first, revision: second)
      } catch { Issue.record(error) }
    }) { try await reader.follow(row, in: inbox) }
  } else {
    try await reader.saveResponse(second, replacing: first, revision: second)
  }
  #expect(await letters.revision == 3)
  #expect(await worker.savedRevision == 2)
  try await reader.requireCurrent()
  // A change by anyone else still withdraws the row.
  await letters.commitUnrelated()
  await #expect(throws: MailboxFailure.invalidated) { try await reader.requireCurrent() }
}

// Another window confirms the response while this one repeats or checks it.
@Test(.hangLimit, arguments: ["", "pat"], [true, false]) @MainActor
func unknownDeliveryFollowsAnotherWindow(query: String, checking: Bool) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: vault, catalog: InterfaceCatalog(), query: query)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  var spoken = [String]()
  let response = InvitationResponse { spoken.append($0) }
  let refreshing = Task { await response.refresh(reader: reader, in: scene) }
  defer { refreshing.cancel() }
  try await waitUntil { response.status == .unanswered }
  await response.update(reader: reader, in: scene, choice: .accepted)
  guard case .unknown(var latest) = response.status else {
    Issue.record("Delivery is known"); return
  }
  func confirmElsewhere() async throws {
    vault.evidence = [try #require(latest.boundary)]
    _ = try await scene.outbox?.checkResponse(reader)
    vault.evidence = []
    try await letters.publish(worker, to: reader, in: scene)
  }
  if checking {
    vault.duringCheck = { try await confirmElsewhere() }
    await response.update(reader: reader, in: scene, check: true)
  } else {
    await response.update(reader: reader, in: scene, choice: .accepted, again: latest)
    guard case .unknown(let second) = response.status, second != latest else {
      Issue.record("Nothing was repeated"); return
    }
    latest = second
    try await confirmElsewhere()
  }
  try await waitUntil {
    if case .sent = response.status { true } else { false }
  }
  // The first response, the action, and what the other window found.
  #expect(spoken.count == 3 && vault.submissions.count == (checking ? 1 : 2))
}

private enum SavedAnswer { case current, withoutMessage, misread }

// Another organizer can use the same UID, and the record names only the message it answered.
@Test(
  .hangLimit,
  arguments: [
    ("ATTENDEE;RSVP=TRUE", "ATTENDEE", .current, true),
    ("pat@example.org", "PAT@example.org", .current, true),
    ("mailto:pat@example.org", "mailto:sam@example.org", .current, false),
    ("20261103T120000", "20261104T120000", .current, false),
    ("PT1H", "PT2H", .current, false),
    ("DURATION:PT1H", "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=4", .current, false),
    ("ATTENDEE;RSVP=TRUE", "ATTENDEE", .withoutMessage, false),
    ("ATTENDEE;RSVP=TRUE", "ATTENDEE", .misread, true),
    // Another meeting, at the time that the record wrongly holds.
    (
      "DTSTART;TZID=Pacific Standard Time:20261103T120000", "DTSTART:20261103T120000Z", .misread,
      false
    ),
  ] as [(String, String, SavedAnswer, Bool)]) @MainActor
private func consentRepeatsOnlyTheSameMeeting(
  part: String, replacement: String, saved: SavedAnswer, same: Bool
) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let letters = Letters(calendar: invitation)
  let outbox = vault.reopen()
  _ = try await outbox.respond(.accepted, to: letters.open())
  await letters.receive(invitation.replacing(part, with: replacement))
  switch saved {
  case .current: break
  case .withoutMessage: await letters.forgetAnsweredMessage()
  case .misread: try await letters.misreadAnsweredTimes()
  }
  let record = try #require(try await letters.invitationHistory().1.first)
  #expect((record.message == nil) == (saved == .withoutMessage))

  let copy = try await letters.open()
  #expect(copy.context?.row.message.id == "m2")
  #expect((try await outbox.invitationStatus(copy) == .unknown(record)) == same)
  _ = try await outbox.respond(.accepted, to: copy, again: record)
  #expect(vault.submissions.count == (same ? 2 : 1))
}

// The time that the record wrongly holds names another meeting of the series, moved to the same
// start.
@Test(.hangLimit) @MainActor func consentDoesNotCoverAnotherMeetingOfTheSeries() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  func meeting(_ recurrence: String) -> String {
    invitation.replacing("SEQUENCE:1", with: "SEQUENCE:1\n" + recurrence)
  }
  let letters = Letters(
    calendar: meeting("RECURRENCE-ID;TZID=Pacific Standard Time:20261103T100000"))
  let outbox = vault.reopen()
  _ = try await outbox.respond(.accepted, to: letters.open())
  await letters.receive(meeting("RECURRENCE-ID:20261103T100000Z"))
  try await letters.misreadAnsweredTimes()
  let record = try #require(try await letters.invitationHistory().1.first)

  let other = try await letters.open()
  #expect(try await outbox.invitationStatus(other) == .unknownElsewhere(record))
  _ = try await outbox.respond(.accepted, to: other, again: record)
  #expect(vault.submissions.count == 1)
}

@Test(.hangLimit) @MainActor func closedMessageDoesNotRespondAgain() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let response = InvitationResponse()
  await response.update(reader: reader, in: scene, choice: .accepted)
  guard case .unknown(let first) = response.status else {
    Issue.record("Delivery is known"); return
  }
  scene.inbox.select(nil)
  await response.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(vault.submissions.count == 1)
}

@Test(.hangLimit) @MainActor func consentRepeatsOnlyTheResponseItWasGivenFor() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let asked = InvitationResponse()
  let other = InvitationResponse()
  await asked.update(reader: reader, in: scene, choice: .accepted)
  guard case .unknown(let first) = asked.status else {
    Issue.record("Delivery is known"); return
  }

  // Another window repeats the response, and that delivery is unknown too.
  await other.update(reader: reader, in: scene, choice: .accepted, again: first)
  guard case .unknown(let second) = other.status else {
    Issue.record("Delivery is known"); return
  }
  #expect(vault.submissions.count == 2 && second != first)
  await asked.update(reader: reader, in: scene, choice: .accepted, again: first)
  #expect(vault.submissions.count == 2 && asked.status == other.status)

  // Another window finds that response, and the person changes it there.
  vault.evidence = [try #require(second.boundary)]
  await other.update(reader: reader, in: scene, check: true)
  vault.answer = .response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
  await other.update(reader: reader, in: scene, choice: .declined)
  #expect(vault.submissions.count == 3)
  await asked.update(reader: reader, in: scene, choice: .accepted, again: second)
  #expect(vault.submissions.count == 3 && asked.status == other.status)
  guard case .sent(let answer) = asked.status else { Issue.record("Nothing was sent"); return }
  #expect(answer.choice == .declined)
}

@Test(.hangLimit) @MainActor func cancellingARepeatShowsWhatChangedMeanwhile() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let asked = InvitationResponse()
  let other = InvitationResponse()
  await asked.update(reader: reader, in: scene, choice: .accepted)
  guard case .unknown(let first) = asked.status else {
    Issue.record("Delivery is known"); return
  }
  let refreshing = Task { await asked.refresh(reader: reader, in: scene) }
  defer { refreshing.cancel() }
  asked.asking = first
  vault.evidence = [try #require(first.boundary)]
  await other.update(reader: reader, in: scene, check: true)
  asked.cancelRepeat()
  try await waitUntil { asked.status != .unknown(first) }
  guard case .sent = asked.status else { Issue.record("The confirmation is missing"); return }
  #expect(asked.status == other.status && asked.asking == nil)
  #expect(vault.submissions.count == 1)
}

// The read that Cancel makes due can end after another window's confirmation, whose own read must
// follow it.
@Test(.hangLimit) @MainActor func confirmationDuringTheReadAfterCancelIsShown() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: InterfaceCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  guard case .unknown(let first) = try await scene.outbox?.respond(.accepted, to: reader) else {
    Issue.record("Delivery is known"); return
  }
  // The card reads again once the Inbox follows this save, which must not be the held read.
  let saved = await letters.revision
  try await waitUntil { scene.inbox.snapshot?.coverage.first?.revision == saved }
  let response = InvitationResponse()
  var held = false
  let (gate, release) = AsyncStream.makeStream(of: Void.self)
  defer { release.finish() }
  let refreshing = Letters.$duringRead.withValue({
    guard response.status != nil else { return }
    held = true
    for await _ in gate {}
  }) {
    Task { await response.refresh(reader: reader, in: scene) }
  }
  defer { refreshing.cancel() }
  // The card's first read ends before the alert opens, so only Cancel can start the held one.
  try await waitUntil { response.status == .unknown(first) }
  response.asking = first
  #expect(!held)
  response.cancelRepeat()
  try await waitUntil { held }
  vault.evidence = [try #require(first.boundary)]
  _ = try await scene.outbox?.checkResponse(reader)
  try await letters.publish(worker, to: reader, in: scene)
  #expect(response.status == .unknown(first))
  release.finish()
  try await waitUntil {
    if case .sent = response.status { true } else { false }
  }
}

// The Inbox's first page lists a row without a revision, whose reader follows no commit. A search
// result has one.
@Test(.hangLimit, arguments: ["", "pat"]) @MainActor
func repeatDuringANewerResponseFollowsItsOutcome(query: String) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let letters = Letters(calendar: invitation)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: vault, catalog: InterfaceCatalog(), query: query)
  #expect((scene.inbox.selected?.readerRevision == nil) == query.isEmpty)
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let asked = InvitationResponse()
  await asked.update(reader: reader, in: scene, choice: .accepted)
  guard case .unknown(let first) = asked.status else {
    Issue.record("Delivery is known"); return
  }

  // Another window answers the changed meeting. The repeat is confirmed before the provider replies.
  await letters.reviseInvitation()
  let revised = try await letters.open()
  #expect(revised.invitation?.sequence == 2)
  let refreshing = Task { await asked.refresh(reader: reader, in: scene) }
  defer { refreshing.cancel() }
  var meanwhile: InvitationStatus?
  vault.duringSubmit = {
    await asked.update(reader: reader, in: scene, choice: .accepted, again: first)
    #expect(asked.failure == nil)
    meanwhile = asked.status
  }
  vault.answer = .response(GmailReply(status: 400, body: ""))
  await #expect(throws: DeliveryFailure.refused) {
    try await scene.outbox?.respond(.declined, to: revised)
  }
  #expect(vault.submissions.count == 2)
  guard case .older(let newer) = meanwhile else {
    Issue.record("The newer response is missing"); return
  }
  #expect(newer.sequence == 2 && newer.choice == .declined)

  // The provider refused the newer response, so the first one stands alone again.
  _ = try await worker.open(profile: "personal")
  try await waitUntil { asked.status == .unknown(first) }
  #expect(asked.failure == nil)
}

@Test @MainActor func invitationListsGuestsWithoutTheOrganizer() throws {
  let event = try Invitation(invitation)
  let organizer = event.organizer.uppercased()
  let listed = try Invitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nATTENDEE:mailto:" + organizer))
  #expect(listed.attendees.count == event.attendees.count + 1)
  #expect(listed.guests == event.attendees)
}

@Test @MainActor func unsupportedInvitationsHaveNoEffects() async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen()
  for malformed in [
    "no calendar", invitation + "\nBEGIN:VEVENT",
    invitation.replacing("REQUEST", with: "CANCEL")
      .replacing("DTSTART;TZID=Pacific Standard Time:20261103T120000\n", with: ""),
    invitation.replacing("VERSION:2.0", with: "VERSION:1.0"),
    invitation.replacing("SEQUENCE:1", with: "SEQUENCE:1\nUID:other"),
    invitation.replacing("Pacific Standard Time", with: "Unknown/Zone"),
    invitation.replacing("DURATION:PT1H", with: "RRULE:FREQ=DAILY;COUNT=4"),
  ] {
    let reader = try await Letters(calendar: malformed).open()
    #expect(reader.unreadableInvitation)
    #expect(try await outbox.respond(.accepted, to: reader) == .unavailable)
  }
  for unsupported in [
    invitation.replacing("REQUEST", with: "CANCEL"),
    invitation.replacing("from@", with: "other@"),
    invitation.replacing(
      "DURATION:PT1H", with: "RRULE:FREQ=WEEKLY;COUNT=4\nRECURRENCE-ID:20261103T200000Z"),
  ] {
    let reader = try await Letters(calendar: unsupported).open()
    #expect(reader.invitation != nil)
    #expect(try await outbox.respond(.accepted, to: reader) == .unavailable)
  }
  // The copy in Sent of a response is no invitation, but Unwired can read it.
  let reply = try Invitation(invitation).reply(
    .accepted, from: "from@example.org", at: Date(timeIntervalSince1970: 0))
  let sent = try await Letters(calendar: reply).open()
  #expect(sent.invitation == nil && !sent.unreadableInvitation)
  for damaged in [
    "METHOD:REQUEST\r\nMETHOD:REPLY", "METHOD:REP\r\n LY\r\nMETHOD:REPLY", "VERSION:2.0",
  ] {
    #expect(
      !Invitation.isReply(
        "BEGIN:VCALENDAR\r\n\(damaged)\r\nBEGIN:VEVENT\r\nMETHOD:REPLY\r\nEND:VEVENT\r\nEND:VCALENDAR"
      ))
  }
  #expect(!Invitation.isReply("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\nMETHOD:REPLY"))
  for event in ["BEGIN:VEVENT", "BEGIN;X-VENDOR=1:VEVENT"] {
    let calendar = "BEGIN:VCALENDAR\n\(event)\nMETHOD:REPLY\nEND:VEVENT\nEND:VCALENDAR"
    #expect(!Invitation.isReply(calendar))
    #expect(try await Letters(calendar: calendar).open().unreadableInvitation)
  }
  #expect(
    !Invitation.isReply(reply.replacing("METHOD:REPLY", with: "METHOD:REPLY\r\nMETHOD;X:REQUEST")))
  // Damaged mail can nest components without end, so only so many levels are read.
  for (depth, understood) in [(15, true), (16, false)] {
    let parts =
      String(repeating: "BEGIN:X\n", count: depth) + String(repeating: "END:X\n", count: depth)
    let calendars = [reply, invitation].map {
      $0.replacing("END:VEVENT", with: parts + "END:VEVENT")
    }
    #expect(Invitation.isReply(calendars[0]) == understood)
    #expect((Invitation.organizer(calendars[1]) != nil) == understood)
  }
  #expect(vault.submissions.isEmpty && vault.claims.isEmpty && vault.document == nil)
}

@Test func answersSavedByTheReactNativeAppsStayReadable() throws {
  let saved = """
    [{"kind":"sent","uid":"event-1","sequence":1,"recurrence":1794574800000,
    "recurrenceWallClock":1794578400000,"zoned":true,"choice":"accepted","at":1793613120000,
    "start":{"at":1794574800000,"allDay":false},"message":"m1"}]
    """
  let records = try decodeDraftValue([InvitationRecord].self, Data(saved.utf8))
  let record = try #require(records.first)
  #expect(record.recurrence == 1_794_574_800_000)
  #expect(record.recurrenceWallClock == 1_794_578_400_000 && record.zoned == true)
  #expect(
    try JSONDecoder().decode(InvitationRecord.self, from: JSONEncoder().encode(record)) == record)
}

// The React Native apps saved 14:00 in Prague as 14:00 UTC before they marked their records.
// 14:00 UTC is the time of the series' 15:00 meeting.
@Test(
  .hangLimit,
  arguments: [
    ("140000", 14, "", "old", true),
    ("150000", 14, "", "old", false),
    ("140000", 14, #""zoned":true,"#, "old", false),
    ("140000", 13, #""zoned":true,"#, "old", true),
    // An earlier Swift build saved the right time without the mark.
    ("140000", 13, "", "m1", true),
  ]) @MainActor
func misreadAnswerCountsOnlyForItsOwnMeeting(
  opened: String, savedHour: Double, mark: String, message: String, same: Bool
) async throws {
  let vault = DeliveryFixture()
  let letters = Letters(
    calendar: invitation.replacing(
      "SEQUENCE:1", with: "SEQUENCE:1\nRECURRENCE-ID;TZID=Europe/Prague:20261113T" + opened))
  // Midnight UTC on 13 November 2026.
  let saved = 1_794_528_000_000 + savedHour * 3_600_000
  await letters.answered(
    """
    {"kind":"sent","uid":"event-1","sequence":1,"recurrence":\(saved),\(mark)
    "choice":"accepted","at":1793613120000,"message":"\(message)"}
    """)
  let record = try #require(try await letters.invitationHistory().1.first)
  let outbox = vault.reopen()
  let reader = try await letters.open()
  #expect(try await outbox.invitationStatus(reader) == (same ? .sent(record) : .unanswered))

  // The same choice is not sent twice. Another one replaces only this meeting's record.
  _ = try await outbox.respond(.accepted, to: reader)
  #expect(vault.submissions.count == (same ? 0 : 1))
  _ = try await outbox.respond(.declined, to: reader)
  let history = try await letters.invitationHistory().1
  #expect(history.count == (same ? 1 : 2) && history[0].choice == .declined)
  #expect(history.contains(record) == !same)
}

// The React Native apps misread some times before they marked them, so only a time that is
// marked or all day can say that the meeting moved.
@Test(arguments: [("", false, false), (#""zoned":true,"#, false, true), ("", true, true)])
@MainActor func onlyATrustedEarlierTimeSaysTheMeetingMoved(
  mark: String, allDay: Bool, moved: Bool
) async throws {
  let vault = DeliveryFixture()
  let letters = Letters(calendar: invitation)
  await letters.answered(
    """
    {"kind":"sent","uid":"event-1","sequence":0,\(mark)"choice":"accepted","at":1793613120000,
    "start":{"at":1793736000000,"allDay":\(allDay)},"message":"m1"}
    """)
  let status = try await vault.reopen().invitationStatus(letters.open())
  if case .updated = status { #expect(moved) } else { #expect(!moved && status == .unanswered) }
}

@Test(arguments: [DeliveryProvider.gmail, .microsoft]) @MainActor
func interruptedInvitationOnlyChecksSent(provider: DeliveryProvider) async throws {
  let vault = DeliveryFixture()
  vault.provider = provider
  vault.answer = .unknown
  let letters = Letters(provider, calendar: invitation)
  let reader = try await letters.open()
  guard case .unknown(let answer) = try await vault.reopen().respond(.tentative, to: reader) else {
    Issue.record("Missing durable unknown")
    return
  }
  let frozen = try #require(vault.submissions.first)
  let text = try #require(frozen.segments.first?.text)
  #expect(frozen.threadId == (provider == .gmail ? "t1" : nil))
  #expect(text.contains("In-Reply-To: <meeting@example.org>"))
  let calendar = try #require(try MIMEMessage(bytes: Data(text.utf8)).calendar())
  #expect(calendar.contains("METHOD:REPLY") && calendar.contains("PARTSTAT=TENTATIVE"))
  #expect(
    calendar.contains("DTSTART:20261103T200000Z") && calendar.contains("DTEND:20261103T210000Z"))
  let reopened = try await letters.open()
  // A mailbox that needs signing in again must not hide what may have been sent.
  vault.access = .authorizationRequired
  #expect(try await vault.reopen().invitationStatus(reopened) == .unknown(answer))
  #expect(try await vault.reopen().checkResponse(reopened) == .unknown(answer))
  vault.access = .verified
  #expect(try await vault.reopen().respond(.accepted, to: reopened) == .unknown(answer))
  vault.evidence = [try #require(answer.boundary)]
  vault.graphPage = .init(status: 200, body: "<html>")
  vault.gmailSent = (true, "<html>")
  #expect(try await vault.reopen().checkResponse(reopened) == .unknown(answer))
  vault.graphPage = .init(status: 200, body: #"{"value":[{"id":"copy"}]}"#)
  vault.gmailSent = nil
  let result = try await vault.reopen().checkResponse(reopened)
  guard case .sent = result else { Issue.record("Sent copy was ignored"); return }
  #expect(try await vault.reopen().respond(.tentative, to: reopened) == result)
  #expect(vault.submissions.count == 1 && vault.claims.isEmpty)
  #expect(vault.graphQueries.count == (provider == .microsoft ? 2 : 0))
}

@Test @MainActor func oneClickRequiresCurrentConfirmation() async throws {
  let vault = DeliveryFixture()
  let header =
    "(<https://hidden.example/>) \(mailto), <https://user@unsafe.example/>, <https://list.example/leave>"
  let letters = Letters(header: header)
  let reader = try await letters.open()
  let outbox = vault.reopen()
  let cancelled = try await outbox.unsubscribe(reader) { offer, recipient in
    #expect(recipient == "from@example.org" && offer.identity == "list.example.org")
    return false
  }
  #expect(cancelled == .cancelled)
  #expect(vault.clicks.isEmpty)
  vault.clickResult = .uncertain
  #expect(try await outbox.unsubscribe(reader) { _, _ in true } == .uncertain)
  #expect(vault.clicks.map(\.absoluteString) == ["https://list.example/leave"])
  #expect(vault.requestsDocument == nil && vault.document == nil)
  vault.clickResult = .sent
  #expect(try await outbox.unsubscribe(reader) { _, _ in true } == .sent)
  #expect(
    try await vault.reopen().unsubscribe(reader) { _, _ in
      Issue.record("Asked twice"); return true
    } == .sent)
  #expect(vault.clicks.count == 2 && vault.submissions.isEmpty)
  let stale = try await Letters(header: header).open()
  let other = DeliveryFixture()
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await other.reopen().unsubscribe(stale) { _, _ in
      await stale.close(); return true
    }
  }
  let changed = try await Letters(header: header).open()
  await #expect(throws: DeliveryFailure.mailbox) {
    _ = try await other.reopen().unsubscribe(changed) { _, _ in
      other.generation = "reconnected"; return true
    }
  }
  #expect(other.clicks.isEmpty && other.submissions.isEmpty)
}

@Test(arguments: [mailto, "<https://list.example/leave>"]) @MainActor
func sessionConfirmationWithoutListIDStaysWithTheMessage(header: String) async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen()
  let letters = Letters(header: header, listID: nil)
  let reader = try await letters.open()
  _ = try await outbox.unsubscribe(reader) { _, _ in true }
  vault.time += 10_000
  await outbox.resume()
  outbox.pause()
  #expect(try await outbox.list(profile: "personal").isEmpty)
  #expect(
    try await outbox.unsubscribe(letters.open()) { _, _ in
      Issue.record("Asked twice"); return true
    } == .sent)
  #expect(vault.submissions.count + vault.clicks.count == 1 && vault.requestsDocument == nil)
  // A mailbox change replaces the Outbox within the session.
  let next = vault.reopen()
  next.keepAnswers(of: outbox)
  #expect(try await next.unsubscribe(reader) { _, _ in false } == .sent)
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in false } == .cancelled)
  await letters.newerMessage()
  #expect(try await outbox.unsubscribe(letters.open()) { _, _ in false } == .cancelled)
  vault.epoch = "replacement"
  let replacement = try await Letters(header: header, listID: "invalid", epoch: vault.epoch).open()
  #expect(try await outbox.unsubscribe(replacement) { _, _ in false } == .cancelled)
}

// A mailbox change replaces the Outbox before the first request has its answer.
@Test @MainActor func aReplacedOutboxStillGuardsAnUnansweredRequest() async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen(), next = vault.reopen()
  let click = try await Letters(header: "<https://list.example/leave>", listID: nil).open()
  vault.duringClick = {
    next.keepAnswers(of: outbox)
    await #expect(throws: DraftFailure.busy) {
      _ = try await next.unsubscribe(click) { _, _ in true }
    }
  }
  #expect(try await outbox.unsubscribe(click) { _, _ in true } == .sent)
  #expect(try await next.unsubscribe(click) { _, _ in true } == .sent)
  #expect(vault.clicks.count == 1)

  let letters = Letters(calendar: invitation)
  let reader = try await letters.open()
  vault.duringSubmit = {
    await #expect(throws: Never.self) {
      let record = try #require(try await letters.invitationHistory().1.first)
      let status = try await next.respond(.accepted, to: letters.open(), again: record)
      #expect(status == .unknown(record))
    }
  }
  _ = try await outbox.respond(.accepted, to: reader)
  #expect(vault.duringSubmit == nil && vault.submissions.count == 1)
}

@Test @MainActor func pendingEmailWinsDuringOneClickConfirmation() async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen()
  let click = try await Letters(header: "<https://list.example/leave>").open()
  let letters = Letters(header: mailto)
  await letters.newerMessage()
  let email = try await letters.open()
  vault.lostWrite = true
  vault.interrupt = { $0.contains("waiting") }
  var queued: UnsubscribeResult?
  let result = try await outbox.unsubscribe(click) { _, _ in
    queued = try? await outbox.unsubscribe(email) { _, _ in true }
    return true
  }
  guard case .waiting(let entry) = result else { Issue.record("Lost email admission"); return }
  #expect(result == queued && vault.clicks.isEmpty)
  vault.interrupt = nil
  vault.time = entry.sendAt
  await #expect(throws: DraftFailure.stale) {
    try await outbox.undoRequest(entry, profile: "personal")
  }
  // Another recovery pass can conservatively classify the in-flight delivery.
  vault.onRequest = {
    #expect(vault.document?.contains("sending") == true)
    vault.document = vault.document?.replacing("sending", with: "unknown")
    vault.revision += 1
  }
  #expect(try await vault.run() == nil)
  #expect(vault.submissions.count == 1 && vault.requestsDocument != nil)
}

@Test(arguments: [false, true]) @MainActor func closingReaderDuringAdmissionStopsSend(onRetry: Bool)
  async throws
{
  let vault = DeliveryFixture()
  let reader = try await Letters(header: mailto).open()
  let processor = vault.reopen()
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await processor.unsubscribe(reader) { _, _ in
      if onRetry {
        vault.stale = true
        vault.beforeCommit = { vault.beforeRead = { await reader.close() } }
      } else {
        vault.beforeRead = { await reader.close() }
      }
      return true
    }
  }
  #expect(try await processor.list(profile: "personal").isEmpty)
}

@Test @MainActor func unreadableHistoryDoesNotBlockConfirmation() async throws {
  let vault = DeliveryFixture()
  vault.requestsDocument = "{"
  let reader = try await Letters(header: "<https://list.example/leave>").open()
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in true } == .sent)
  #expect(vault.clicks.count == 1 && vault.requestsDocument == "{")
}

@Test @MainActor func concurrentReceiptSurvivesMailConfirmation() async throws {
  let vault = DeliveryFixture()
  let reader = try await Letters(header: mailto).open()
  _ = try await vault.reopen().unsubscribe(reader) { _, _ in true }
  vault.time = 10_000
  vault.beforeSaveRequests = {
    vault.requestsDocument =
      #"{"requests":[{"profile":"personal","identity":"other.example.org","list":"Other","sentAt":1}]}"#
    vault.requestsRevision += 1
  }
  #expect(try await vault.run() == nil)
  #expect(vault.requestsDocument?.contains("other.example.org") == true)
  #expect(vault.requestsDocument?.contains("list.example.org") == true)
  #expect(vault.requestsRevision == 2 && vault.submissions.count == 1)
}

@Test @MainActor func mailtoUndoAndReceiptDoNotCreateDrafts() async throws {
  let vault = DeliveryFixture()
  let reader = try await Letters(header: mailto).open()
  let outbox = vault.reopen()
  let result = try await outbox.unsubscribe(reader) { _, _ in true }
  guard case .waiting(let entry) = result else { Issue.record("No Undo window"); return }
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in true } == result)
  #expect(entry.draft.to.map(\.address) == ["leave@example.org"] && entry.draft.cc.isEmpty)
  #expect(entry.draft.subject == "Stop mail" && entry.draft.body == Draft.paragraphs("token=="))
  await #expect(throws: DraftFailure.stale) {
    _ = try await outbox.undo(entry, profile: "personal")
  }
  try await vault.reopen().undoRequest(entry, profile: "personal")
  vault.time = entry.sendAt
  #expect(try await vault.run() == nil)
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
  #expect(try await outbox.repository.list(profile: "personal").isEmpty)
  _ = try await outbox.unsubscribe(reader) { _, _ in true }
  vault.time += 10_000
  vault.refuseReceipt = true
  // No Profile lists the request while its mailbox is quarantined, but it is still sent.
  vault.quarantined = [entry.draft.connection]
  #expect(try await vault.run() == nil && vault.submissions.count == 1)
  vault.quarantined = []
  #expect(try await vault.run()?.unsubscribe?.sentAt == vault.time)
  #expect(
    try await outbox.repository.unsent(of: entry.draft.connection).messages.map(\.outcome)
      == [.unfiled])
  let later = Letters(header: mailto)
  await later.newerMessage()
  let fresh = try await outbox.unsubscribe(later.open()) { _, _ in true }
  guard case .waiting(let next) = fresh else {
    Issue.record("Expired receipt hid another offer"); return
  }
  #expect(next.unsubscribe?.message == "m2")
  #expect(try await outbox.unsubscribe(reader) { _, _ in true } == .sent)
  try await outbox.undoRequest(next, profile: "personal")
  vault.refuseReceipt = false
  #expect(try await vault.run() == nil)
  #expect(vault.claims.count == 1 && vault.submissions.count == 1)
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in true } == .sent)
}

@Test(arguments: [false, true]) @MainActor func liveConfirmationKeepsItsTimeWhileStorageRefusesIt(
  retried: Bool
) async throws {
  let vault = DeliveryFixture()
  let reader = try await Letters(header: mailto).open()
  let outbox = vault.reopen()
  _ = try await outbox.unsubscribe(reader) { _, _ in true }
  vault.time = 10_000
  var originalBoundary: String?
  if retried {
    vault.answer = .unknown
    let original = try #require(try await vault.run())
    let boundary = try #require(original.boundary)
    originalBoundary = boundary
    _ = try await outbox.unsubscribe(reader, retrying: original) { _, _ in true }
    vault.answer = .response(.init(status: 200, body: #"{"id":"sent"}"#))
    vault.time += 10_000
  }
  let submissions = retried ? 2 : 1
  vault.interrupt = { $0.contains("sentAt") }
  await outbox.resume()
  outbox.pause()
  #expect(vault.submissions.count == submissions && vault.requestsDocument == nil)
  vault.time += 15 * 86400_000
  #expect(
    try await outbox.unsubscribe(reader) { _, _ in
      Issue.record("Duplicate confirmation"); return true
    } == .sent)
  let later = Letters(header: "<mailto:changed@example.org>")
  await later.newerMessage()
  let fresh = try await later.open()
  guard case .waiting(let entry) = try await outbox.unsubscribe(fresh, confirm: { _, _ in true })
  else {
    Issue.record("Live receipt blocked a fresh request")
    return
  }
  #expect(
    entry.unsubscribe?.message == "m2" && entry.draft.to.first?.address == "changed@example.org")
  #expect(entry.unsubscribe?.retries == nil)
  try await outbox.undoRequest(entry, profile: "personal")
  vault.interrupt = nil
  if let originalBoundary { vault.evidence = [originalBoundary] }
  await outbox.resume()
  outbox.pause()
  vault.evidence = []
  #expect(try await vault.run() == nil)
  #expect(vault.requestsDocument != nil && vault.submissions.count == submissions)
  #expect(try await vault.reopen().unsubscribe(fresh) { _, _ in false } == .cancelled)
}

@Test @MainActor func smtpAcceptanceSurvivesAnAnsweredOriginal() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let reader = try await Letters(.imap, header: mailto).open()
  let sender = vault.reopen()
  _ = try await sender.unsubscribe(reader) { _, _ in true }
  vault.time = 10_000
  // Hold the original SMTP acceptance in memory while another processor recovers it.
  vault.interrupt = { $0.contains("\"filing\"") }
  await sender.resume()
  sender.pause()
  vault.interrupt = nil
  let original = try #require(try await vault.run())
  #expect(original.state == .unknown)
  let peer = vault.reopen()
  guard
    case .waiting(let retry) = try await peer.unsubscribe(
      reader, retrying: original, confirm: { _, _ in true })
  else { Issue.record("Missing retry"); return }
  await vault.server.autoFile(try #require(retry.messageId))
  vault.time = retry.sendAt
  #expect(try await vault.run()?.unsubscribe?.answered == true)
  #expect(vault.requestsRevision == 1 && vault.appended.isEmpty)
  vault.time += 15 * 86400_000
  await sender.resume()
  sender.pause()
  let filing = try #require(try await sender.list(profile: "personal").first)
  #expect(filing.state == .filing && filing.unsubscribe?.answered == true)
  #expect(try await vault.run() == nil)
  #expect(vault.appended == [original.message] && vault.submissions.count == 2)
  #expect(vault.requestsRevision == 1)
}

@Test @MainActor func anotherMailboxReceiptCannotExpireAnUnconfirmedRetry() async throws {
  let vault = DeliveryFixture()
  let reader = try await Letters(header: mailto).open()
  vault.answer = .response(.init(status: 400, body: "{}"))
  _ = try await vault.reopen().unsubscribe(reader) { _, _ in true }
  vault.time += 10_000
  let refused = try #require(try await vault.run())
  #expect(refused.state == .failed)
  vault.answer = .unknown
  _ = try await vault.reopen().unsubscribe(reader, retrying: refused) { _, _ in true }
  vault.time += 10_000
  let retry = try #require(try await vault.run())
  #expect(retry.state == .unknown)
  let other = try await Letters(.microsoft, header: mailto).open()
  vault.answer = .response(.init(status: 200, body: #"{"id":"sent"}"#))
  _ = try await vault.reopen().unsubscribe(other) { _, _ in true }
  vault.time += 10_000
  _ = try await vault.run()
  #expect(vault.requestsDocument != nil)
  let later = Letters(header: "<mailto:changed@example.org>")
  await later.newerMessage()
  let result = try await vault.reopen().unsubscribe(later.open()) { _, _ in true }
  #expect(result == .waiting(retry))
}

@Test(arguments: [false, true]) @MainActor
func unknownRetryExpiresAfterOriginalLeavesSentHistory(interrupted: Bool) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let reader = try await Letters(header: mailto).open()
  _ = try await vault.reopen().unsubscribe(reader) { _, _ in true }
  vault.time += 10_000
  let original = try #require(try await vault.run())
  _ = try await vault.reopen().unsubscribe(reader, retrying: original) { _, _ in true }
  vault.time += 10_000
  if interrupted { vault.interrupt = { _ in vault.submissions.count == 2 } }
  _ = try await vault.run()
  vault.interrupt = nil
  let pending = try await vault.reopen().list(profile: "personal")
  #expect(pending.first { $0.id != original.id }?.state == (interrupted ? .sending : .unknown))
  vault.evidence = [try #require(original.boundary)]
  let retry = try #require(try await vault.run())
  #expect(retry.state == .unknown && retry.id != original.id)
  #expect(retry.unsubscribe?.predecessorSentAt == vault.time)
  let processor = vault.reopen()
  _ = try await processor.repository.update { document in
    for i in 1...20 {
      try document.replace(
        nil, with: nil,
        receipt: .init(
          id: .init(stringLiteral: "new-\(i)"), message: nil, sentAt: vault.time + Double(i))
      )
    }
    #expect(try !document.sent.contains { $0.id == original.id })
  }
  let later = Letters(header: "<mailto:changed@example.org>")
  await later.newerMessage()
  guard
    case .waiting(let fresh) = try await processor.unsubscribe(
      later.open(), confirm: { _, _ in true })
  else {
    Issue.record("Missing fresh offer")
    return
  }
  #expect(
    fresh.draft.to.first?.address == "changed@example.org" && fresh.unsubscribe?.retries == nil)
  #expect(try await processor.list(profile: "personal").contains(retry))
  try await processor.undoRequest(fresh, profile: "personal")
  vault.evidence = [try #require(retry.boundary)]
  #expect(try await vault.run() == nil)
  #expect(vault.submissions.count == 2)
}

@Test @MainActor func confirmedOriginalCancelsUnsubscribeRetry() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  let reader = try await Letters(header: mailto).open()
  _ = try await vault.reopen().unsubscribe(reader) { _, _ in true }
  vault.time += 10_000
  let original = try #require(try await vault.run())
  #expect(original.state == .unknown)
  let later = try await Letters(header: "<mailto:changed@example.org>").open()
  let result = try await vault.reopen().unsubscribe(later, retrying: original) { offer, _ in
    #expect(offer == reader.unsubscribe)
    return true
  }
  guard case .waiting(let retry) = result else { Issue.record("Missing retry"); return }
  #expect(retry.unsubscribe?.retries == [original.id] && retry.draft.to == original.draft.to)
  vault.evidence = [try #require(original.boundary)]
  vault.time = retry.sendAt
  vault.interrupt = { $0.contains("sentAt") }
  let processor = vault.reopen()
  await processor.resume()
  #expect(vault.submissions.count == 1 && vault.claims.count == 1)
  vault.interrupt = nil
  vault.evidence = []
  await processor.resume()
  processor.pause()
  #expect(try await processor.list(profile: "personal").isEmpty)
  #expect(vault.submissions.count == 1 && vault.claims.count == 1)
}

extension IMAPFixture: CachedBodyStore {
  func body(id: String, readOnly: Bool) throws -> String? {
    guard id != "gone message" else { return nil }
    var event = invitation.replacing("SEQUENCE:1", with: "SEQUENCE:\(invitationSequence)")
    if let invitationOrganizer {
      event.replace("mailto:pat@example.org", with: "mailto:" + invitationOrganizer)
    }
    // A task or an alarm can have an organizer of its own.
    if id == "another message" {
      event.replace(
        "BEGIN:VEVENT",
        with: "BEGIN:VTODO\nORGANIZER:mailto:task@example.org\nEND:VTODO\nBEGIN:VEVENT\n"
          + "BEGIN;X-VENDOR=1:VALARM\nORGANIZER:mailto:alarm@example.org\nEND:VALARM")
    }
    let values = ["id": id, "version": 2, "text": "meeting", "calendar": event] as [String: Any]
    return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
  }
}

@Test(arguments: [false, true]) @MainActor
func newerIMAPReplySupersedesAnOlderUnsentRevision(refused: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  _ = try await vault.reopen().respond(.declined, to: reader)
  vault.answer = refused ? .response(.init(status: 400, body: "")) : .unavailable
  vault.time += 10_000
  #expect(try await vault.run()?.state == (refused ? .failed : .queued))
  await vault.server.reviseInvitation()
  let updated = try await worker.presentation(row, in: inbox) { Letters() }
  _ = try await vault.reopen().respond(.accepted, to: updated)
  let entries = try await vault.reopen().list(profile: "personal")
  #expect(entries.count == 1 && entries.first?.invitation?.sequence == 2)
  vault.answer = .response(.init(status: 200, body: ""))
  vault.time += 40_000
  _ = try await vault.run()
  #expect(try await vault.run() == nil)
  #expect(vault.submissions.count == 2 && vault.appended.count == 1)
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func anotherOrganizersMeetingLeavesAResponseInTheOutbox(newerAfterRefusal: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  _ = try await outbox.respond(.accepted, to: reader)
  if newerAfterRefusal {
    vault.answer = .response(.init(status: 400, body: ""))
    vault.time += 10_000
    #expect(try await vault.run()?.state == .failed)
    await vault.server.reviseInvitation()
  }
  let first = try #require(try await outbox.list(profile: "personal").first)
  // The same UID from another organizer.
  await vault.server.reviseInvitation(organizer: "sam@example.org")
  let other = try await worker.presentation(row, in: inbox) { Letters() }
  #expect(try await outbox.invitationStatus(other) == .unanswered)
  guard case .pending(let second) = try await outbox.respond(.declined, to: other) else {
    Issue.record("No response to the other organizer"); return
  }
  #expect(second.draft.to.first?.address == "sam@example.org")
  #expect(try await outbox.list(profile: "personal") == [first, second])
  // VoiceOver hears of each meeting, also when both changes read alike.
  #expect(outbox.claim(announcement: ["Waiting"], about: reader, acted: false))
  #expect(outbox.claim(announcement: ["Waiting"], about: other, acted: false))
  #expect(!outbox.claim(announcement: ["Waiting"], about: other, acted: false))
  await worker.close(inbox)
}

// A saved record names no organizer, so only the message that it answered proves whose it is.
enum AnsweredMessage: CaseIterable { case own, copy, otherOrganizer }

@Test(.hangLimit, arguments: AnsweredMessage.allCases) @MainActor
func aRefusedResponseIsSentAgainUnlessItsOwnRecordSaysItWasSent(_ answered: AnsweredMessage)
  async throws
{
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  _ = try await outbox.respond(.accepted, to: reader)
  vault.answer = .response(.init(status: 400, body: ""))
  vault.time += 10_000
  let refused = try #require(try await vault.run())
  #expect(refused.state == .failed)
  let event = try #require(reader.invitation)
  let sent = event.answer(.accepted, in: answered == .own ? row.message.id : "another message")
    .confirmed(1_000, accepted: true)
  _ = try await vault.server.saveResponse(sent, replacing: nil, revision: sent)
  // The other message has the same UID from another organizer.
  if answered == .otherOrganizer {
    await vault.server.reviseInvitation(organizer: "sam@example.org")
  }
  let status = try await outbox.respond(.accepted, to: reader)
  let held = try await outbox.list(profile: "personal")
  if answered != .otherOrganizer {
    #expect(status == .sent(sent) && held.isEmpty)
  } else {
    #expect(held.map(\.state) == [.waiting] && status == held.first.map { .pending($0) })
    // After Undo, the card does not show the answer to the other organizer as this one's.
    try await outbox.undoRequest(try #require(held.first), profile: "personal")
    #expect(try await outbox.invitationStatus(reader) == .unanswered)
    _ = try await outbox.respond(.accepted, to: reader)
    // Both answers are kept, so a refused change sends neither organizer theirs again.
    vault.answer = .response(.init(status: 200, body: ""))
    vault.time += 10_000
    let accepted = vault.time
    await outbox.resume()
    #expect(try await outbox.list(profile: "personal").map(\.state) == [.filing])
    vault.time += 3_600_000
    await outbox.resume()
    outbox.pause()
    #expect(try await outbox.list(profile: "personal").isEmpty)
    let records = try await vault.server.invitationHistory().1
    let record = try #require(records.first)
    #expect(record.message == row.message.id && record.acceptedAt == accepted + 0.5)
    #expect(records == [record, sent])
    // The delivery tells whose answer it is, also once its message is gone.
    #expect(try await outbox.organizer(of: record, in: vault.server) == "pat@example.org")
    _ = try await outbox.respond(.declined, to: reader)
    vault.answer = .response(.init(status: 400, body: ""))
    vault.time += 10_000
    #expect(try await vault.run()?.state == .failed)
    #expect(try await outbox.respond(.accepted, to: reader) == .sent(record))
    #expect(try await outbox.list(profile: "personal").isEmpty)
  }
  await worker.close(inbox)
}

// Another organizer's newer answer, whose message is gone, does not hide this meeting's own.
@Test(.hangLimit) @MainActor func anAnswerOfUnknownOrganizerCountsOnlyAlone() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen(), event = try #require(reader.invitation)
  let gone = event.answer(.declined, in: "gone message").confirmed(2_000, accepted: true)
  try await vault.server.saveResponse(gone, replacing: nil, revision: gone)
  #expect(try await outbox.invitationStatus(reader) == .sent(gone))
  for message in ["another message", row.message.id] {
    let own = event.answer(.accepted, in: message).confirmed(1_000, accepted: true)
    try await vault.server.saveResponse(own, replacing: nil, revision: own, beside: [gone])
    try await vault.server.saveResponse(gone, replacing: gone, revision: gone, beside: [own])
    #expect(try await vault.server.invitationHistory().1 == [gone, own])
    #expect(try await outbox.invitationStatus(reader) == .sent(own))
    try await vault.server.saveResponse(nil, replacing: own, revision: own, beside: [gone])
  }
  await worker.close(inbox)
}

// IMAP keeps no message bodies, so the message that an answer names is read from the server.
@Test(
  .hangLimit, arguments: [nil, MailboxFailure.unavailable, .invalidated], ["Saved", "Renamed"])
@MainActor
func anIMAPAnswersOrganizerIsReadFromItsMessage(failure: MailboxFailure?, folder: String)
  async throws
{
  // Swift cannot read this invitation, which another app may have answered.
  let long =
    "DESCRIPTION:" + String(repeating: "\r\n " + String(repeating: "a", count: 70), count: 120)
  let event = invitation.replacing("\n", with: "\r\n").replacing("SEQUENCE:1", with: long)
  #expect(throws: (any Error).self) { try Invitation(event) }
  let mime = "From: pat@example.org\r\nContent-Type: text/calendar; method=REQUEST\r\n\r\n"
  let source = ICloudSource(
    IMAPFixture(), bytes: Data((mime + event).utf8), firstFailure: failure)
  let outbox = DeliveryFixture().reopen()
  let answer = try Invitation(invitation).answer(.accepted, in: "7.3." + folder)
  let gone = failure == .invalidated || failure == .unavailable && folder == "Renamed"
  if failure == .unavailable, !gone {
    await #expect(throws: MailboxFailure.unavailable) {
      try await outbox.organizer(of: answer, in: source)
    }
  }
  for _ in 0..<2 {
    #expect(try await outbox.organizer(of: answer, in: source) == (gone ? nil : "pat@example.org"))
  }
  let reads = await source.reads
  #expect(reads.count == (failure == .unavailable && !gone ? 2 : 1))
  #expect(reads.first?.folder == folder && reads.first?.uid == 3)

  // The mailbox was removed before its server answered.
  let removed = DeliveryFixture()
  removed.removed = true
  let late = removed.reopen()
  #expect(try await late.organizer(of: answer, in: source) == "pat@example.org")
  #expect(late.live.organizers.isEmpty)
}

// A change of the device's calendars can ask during the download. The message can be large.
@Test(.hangLimit, arguments: [nil, MailboxFailure.unavailable], [false, true]) @MainActor
func twoReadsOfAnOrganizerShareTheDownload(failure: MailboxFailure?, leaves: Bool) async throws {
  let mime = "From: pat@example.org\r\nContent-Type: text/calendar; method=REQUEST\r\n\r\n"
  let source = ICloudSource(
    IMAPFixture(), bytes: Data((mime + invitation.replacing("\n", with: "\r\n")).utf8),
    firstFailure: failure)
  let outbox = DeliveryFixture().reopen(), download = Gate()
  defer { download.open() }
  await source.duringFirstRead { try? await download.hold() }
  let answer = try Invitation(invitation).answer(.accepted, in: "7.3.Saved")
  let first = Task { try await outbox.organizer(of: answer, in: source) }
  await download.entered()
  let second = Task { try await outbox.organizer(of: answer, in: source) }
  await Task {}.value
  // The card that asked first closes.
  if leaves { first.cancel() }
  download.open()
  for reading in leaves ? [second] : [first, second] {
    if let failure {
      await #expect(throws: failure) { try await reading.value }
    } else {
      #expect(try await reading.value == "pat@example.org")
    }
  }
  #expect(await source.reads.count == 1)
  // A failed download is not kept.
  _ = await first.result
  #expect(try await outbox.organizer(of: answer, in: source) == "pat@example.org")
  #expect(await source.reads.count == (failure == nil ? 1 : 2))
}

// Each window lists the Outbox again only when it hears of a write.
@Test(.hangLimit) @MainActor func windowsHearOfAResponseWriteWithALostReply() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  var listed: [Draft.ID]?
  outbox.repository.committed = { _, document, _ in listed = try? document.entries.map(\.id) }
  vault.lostWrite = true
  vault.interrupt = { _ in true }
  guard case .pending(let entry) = try await outbox.respond(.accepted, to: reader) else {
    Issue.record("No IMAP response"); return
  }
  #expect(listed == [entry.id])
  try await outbox.undoRequest(entry, profile: "personal")
  #expect(listed == [])

  // Check Again finds the copy, and only the reply to removing the row is lost.
  vault.interrupt = nil
  vault.answer = .unknown
  _ = try await outbox.respond(.accepted, to: reader)
  vault.time += 10_000
  await outbox.resume()
  let unknown = try #require(try await outbox.list(profile: "personal").first)
  #expect(unknown.state == .unknown && listed == [unknown.id])
  await vault.server.copies(1)
  vault.interrupt = { !$0.contains("\"unknown\"") }
  #expect(await outbox.check(unknown) == .confirmed)
  #expect(listed == [])
  outbox.pause()
  await worker.close(inbox)
}

// Nothing else wakes an idle Outbox while the app stays open.
@Test(.hangLimit) @MainActor func aResponseSavedUnseenIsSentOnce() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  await outbox.resume()
  // The reply to the write is lost, and storage cannot be read right after it.
  vault.lostWrite = true
  vault.interrupt = { _ in
    vault.interrupt = nil
    vault.beforeRead = { throw DraftFailure.unavailable }
    vault.time += 10_000
    return true
  }
  await #expect(throws: DraftFailure.unavailable) {
    try await outbox.respond(.accepted, to: reader)
  }
  #expect(vault.submissions.isEmpty)
  try await waitUntil { vault.submissions.count == 1 }
  await outbox.finishPass()
  await outbox.resume()
  #expect(vault.submissions.count == 1)
  outbox.pause()
  await worker.close(inbox)
}

/// How the mail server's acceptance reaches the saved answer.
enum AcceptedAnswer: CaseIterable { case filedLater, storedLater, foundInSent }

@Test(.hangLimit, arguments: AcceptedAnswer.allCases) @MainActor
func aSentIMAPAnswerNamesOnlyAKnownAcceptanceTime(_ path: AcceptedAnswer) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let catalog = InterfaceCatalog(directory: directory)
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  _ = try await outbox.respond(.accepted, to: reader)
  vault.answer = path == .foundInSent ? .unknown : .response(.init(status: 200, body: ""))
  vault.time += 10_000
  let accepted = vault.time
  if path == .storedLater { vault.interrupt = { $0.contains(#""filing""#) } }
  await outbox.resume()
  outbox.pause()
  vault.interrupt = nil
  let state = try await outbox.list(profile: "personal").first?.state
  #expect(state == [.filedLater: .filing, .storedLater: .sending, .foundInSent: .unknown][path])
  if path == .filedLater {
    // Older Swift builds skip a filing row that has the time, and could send the answer again.
    let stored = try DraftDocument(vault.document)
    #expect(try stored.entries.first?.invitation?.at == nil && stored.accepted.count == 1)
  }
  if path == .foundInSent { await vault.server.copies(1) }
  // Two hours later, in the same process only where nothing else could know the time.
  let later = path == .storedLater ? outbox : vault.reopen()
  for _ in 0..<2 {
    vault.time += 3_600_000
    await later.resume()
    later.pause()
  }
  #expect(vault.submissions.count == 1)
  let answer = try #require(try await vault.server.invitationHistory().1.first)
  // The Expo and React Native apps refuse a mailbox with a sent record that has no time.
  #expect(
    answer.sent && answer.at == (path == .foundInSent ? vault.time - 3_600_000 : accepted + 0.5))
  #expect(try DraftDocument(vault.document).accepted.isEmpty)
  #expect(answer.acceptedAt == (path == .foundInSent ? nil : accepted + 0.5))
  let status = try await later.invitationStatus(reader)
  #expect(status == .sent(answer))
  let event = try #require(reader.invitation)
  let notice = InvitationResponse(status: status, provider: .imap).notice(
    event, summary: InvitationSummary(event, catalog: catalog), mailbox: "from@example.org",
    provider: "IMAP", catalog: catalog)
  let time = catalog.clock(Date(timeIntervalSince1970: accepted / 1000))
  #expect(
    notice?.detail == "The mail server accepted your response"
      + (path == .foundInSent ? "" : " at \(time)") + ". Choose another response to change it.")
  await worker.close(inbox)
}

// The windows follow the saved answer without a refresh, so links in the Thread keep working.
@Test(.hangLimit) @MainActor func aSentIMAPAnswerIsPublished() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  outbox.activeMailbox = { _ in worker }
  _ = try await outbox.respond(.accepted, to: reader)
  vault.answer = .response(.init(status: 200, body: ""))
  vault.time += 10_000
  // The first pass sends the answer and the second files its copy.
  for _ in 0..<2 {
    await outbox.resume()
    outbox.pause()
  }
  #expect(try await outbox.list(profile: "personal").isEmpty)
  #expect(try await vault.server.invitationHistory().1.first?.choice == .accepted)
  #expect(await worker.savedRevision == vault.server.read().revision.number)
  await worker.close(inbox)
}

@Test @MainActor func refusedIMAPResponseStaysVisibleInAStaleReader() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  _ = try await vault.reopen().respond(.accepted, to: reader)
  vault.answer = .response(.init(status: 400, body: ""))
  vault.time += 10_000
  let failed = try #require(try await vault.run())
  #expect(failed.state == .failed)
  await worker.close(inbox)
  await #expect(throws: MailboxFailure.invalidated) { try await reader.requireCurrent() }
  #expect(try await vault.reopen().invitationStatus(reader) == .pending(failed))
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await vault.reopen().respond(.accepted, to: reader)
  }
  #expect(try await vault.reopen().list(profile: "personal") == [failed])
}

@Test @MainActor func imapResponseNeedsSendingAndSentFolder() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  vault.removed = true
  await #expect(throws: DeliveryFailure.mailbox) {
    _ = try await vault.reopen().respond(.accepted, to: reader)
  }
  vault.removed = false
  vault.receiveOnly = true
  #expect(try await vault.reopen().respond(.accepted, to: reader) == .receiveOnly)
  // Sending would not help an address that was not invited.
  vault.primaryAddress = "forwarded@example.org"
  #expect(try await vault.reopen().respond(.accepted, to: reader) == .unavailable)
  vault.primaryAddress = "from@example.org"
  vault.receiveOnly = false
  vault.preflightDelay = 15_000
  let result = try await vault.reopen().respond(.accepted, to: reader)
  guard case .pending(let entry) = result else { Issue.record("No IMAP response"); return }
  #expect(entry.sendAt == vault.time + 10_000)
  #expect(!entry.editable && entry.invitation?.summary == "Project review")
  try await vault.reopen().undoRequest(entry, profile: "personal")
  #expect(try await vault.reopen().repository.list(profile: "personal").isEmpty)
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
  _ = try await vault.reopen().respond(.accepted, to: reader)
  vault.time = entry.sendAt
  #expect(try await vault.run()?.state == .filing)
  #expect(try await vault.run() == nil)
  guard case .sent = try await vault.reopen().respond(.accepted, to: reader) else {
    Issue.record("Lost IMAP response after filing")
    return
  }
  vault.answer = .response(.init(status: 400, body: ""))
  _ = try await vault.reopen().respond(.declined, to: reader)
  vault.time += 10_000
  #expect(try await vault.run()?.state == .failed)
  guard case .sent = try await vault.reopen().respond(.accepted, to: reader) else {
    Issue.record("Requeued an already confirmed choice")
    return
  }
  #expect(try await vault.run() == nil)
  await vault.server.reviseInvitation()
  let updated = try await worker.presentation(row, in: inbox) { Letters() }
  guard case .pending(let newer) = try await vault.reopen().respond(.accepted, to: updated),
    case .older = try await vault.reopen().respond(.declined, to: reader)
  else {
    Issue.record("A newer queued response must block the earlier revision")
    return
  }
  try await vault.reopen().undoRequest(newer, profile: "personal")
  await vault.server.duplicateRole()
  await #expect(throws: DeliveryFailure.sentFolder) {
    _ = try await vault.reopen().respond(.declined, to: reader)
  }
  #expect(vault.claims.count == 2 && vault.submissions.count == 2 && vault.appended.count == 1)
}

/// How the response of the first of two windows ends.
enum FirstResponse: CaseIterable { case done, undone, unseen, failed }

// Two windows can choose before the Outbox has either response.
@Test(.hangLimit, arguments: [FirstResponse.done, .undone, .failed]) @MainActor
func aChoiceDuringAnotherWindowsFollowsIt(_ end: FirstResponse) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: shippedCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let outbox = try #require(scene.outbox)
  let (held, release) = AsyncStream<Void>.makeStream()
  let (asked, ask) = AsyncStream<Void>.makeStream()
  await vault.server.beforeRequest { request in
    guard case .list = request else { return }
    ask.yield()
    for await _ in held {}
    if end == .failed { throw MailboxFailure.invalidated }
  }
  let first = Task { try await outbox.respond(.accepted, to: reader) }
  for await _ in asked { break }
  var spoken = [String]()
  let window = InvitationResponse { spoken.append($0) }
  let second = Task { await window.update(reader: reader, in: scene, choice: .accepted) }
  try await waitUntil { window.choice != nil }
  try await Task.sleep(for: .milliseconds(50))
  #expect(window.busy && window.failure == nil && spoken.isEmpty)
  await vault.server.beforeRequest { _ in }
  release.finish()
  let status = try? await first.value
  if end == .undone, case .pending(let entry) = status {
    try await outbox.undoRequest(entry, profile: "personal")
  }
  await second.value
  let entries = try await outbox.list(profile: "personal")
  #expect(entries.count == (end == .done ? 1 : 0) && spoken.count == 1)
  #expect((window.failure != nil) == (end == .failed))
  if end == .done {
    #expect(status == entries.first.map { .pending($0) } && window.status == status)
  }
}

@Test(.hangLimit, arguments: [FirstResponse.done, .unseen, .failed]) @MainActor
func theOrganizerGetsOneOfTwoAnswersChosenAtOnce(_ end: FirstResponse) async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen()
  let letters = Letters(calendar: invitation)
  let reader = try await letters.open()
  if end == .unseen { await letters.loseReply(after: 1) }
  if end == .failed { vault.answer = .response(GmailReply(status: 400, body: "")) }
  // The first choice is saved as unknown by now.
  var second: Task<InvitationStatus, any Error>?
  vault.duringSubmit = {
    second = Task { try await outbox.respond(.declined, to: reader) }
    await Task.yield()
  }
  let first = try? await outbox.respond(.accepted, to: reader)
  let other = try #require(await second?.result)
  #expect(vault.submissions.count == 1)
  guard end != .failed else {
    #expect(throws: DraftFailure.busy) { try other.get() }
    return
  }
  guard case .sent(let answer) = try other.get() else { Issue.record("Nothing sent"); return }
  #expect(answer.choice == .accepted && first == (end == .unseen ? nil : .sent(answer)))
}

// The provider refused the other window's choice, and never got this one.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aRefusalNamesOnlyTheChoiceThatWasSent(declinedBefore: Bool) async throws {
  let vault = DeliveryFixture()
  let worker = MailboxWorker(mailbox: Letters(calendar: invitation), profile: "personal")
  let (scene, observing) = try await openFirst(worker, vault: vault, catalog: shippedCatalog())
  defer { observing.cancel() }
  let reader = try #require(scene.inbox.presentation)
  let first = InvitationResponse { _ in }, second = InvitationResponse { _ in }
  if declinedBefore {
    await first.update(reader: reader, in: scene, choice: .declined)
  }
  vault.answer = .response(GmailReply(status: 400, body: ""))
  var waiting: Task<Void, Never>?
  vault.duringSubmit = {
    waiting = Task { await second.update(reader: reader, in: scene, choice: .declined) }
    await Task.yield()
  }
  await first.update(reader: reader, in: scene, choice: .accepted)
  await waiting?.value
  let refused = try #require(first.notice(reader: reader, in: scene))
  #expect(first.failure == .refused && refused.detail.contains("Accept"))
  let notice = try #require(second.notice(reader: reader, in: scene))
  #expect(notice.title == (declinedBefore ? "Declined" : "Not sent"))
  #expect(declinedBefore || notice.detail.hasPrefix("Nothing was sent."))
  #expect(vault.submissions.count == (declinedBefore ? 2 : 1))
}

// Another message's delivery can hold the saved Outbox until the time to undo is over.
@Test @MainActor func anUndoThatStartsInTimeKeepsTheResponseBack() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let outbox = vault.reopen()
  let reader = try await imapReader(vault)
  guard case .pending(let entry) = try await outbox.respond(.accepted, to: reader) else {
    Issue.record("No IMAP response"); return
  }
  vault.time = entry.sendAt - 1
  vault.beforeRead = { vault.time = entry.sendAt }
  try await outbox.undoRequest(entry, profile: "personal")
  #expect(vault.time == entry.sendAt)
  #expect(try await vault.run() == nil && vault.submissions.isEmpty)
}

// SMTP refuses such a name before the mail server sees it, so the Outbox could never send it.
@Test(arguments: [false, true]) @MainActor
func aResponseWithAnAddressThatSMTPCannotCarryIsNotQueued(own: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let long = String(repeating: "a", count: 65) + "@example.org"
  vault.uncarried = [own ? "from@example.org" : long]
  if !own {
    await vault.server.reviseInvitation(organizer: long)
  }
  let reader = try await imapReader(vault)
  #expect(reader.invitation?.organizer == (own ? "pat@example.org" : long))
  await #expect(throws: DraftFailure.invalid) {
    try await vault.reopen().respond(.accepted, to: reader)
  }
  #expect(try await vault.reopen().list(profile: "personal").isEmpty)
}

@MainActor private func imapReader(_ vault: DeliveryFixture) async throws -> MessageReader {
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  return try await worker.presentation(row, in: inbox) { Letters() }
}

// The connection can drop between opening the invitation and choosing.
@Test(arguments: [false, true]) @MainActor
func anIMAPResponseChosenOfflineWaitsInTheOutbox(hasSent: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  if !hasSent { await vault.server.duplicateRole() }
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  await vault.server.beforeRequest { _ in throw MailboxFailure.unavailable }
  guard hasSent else {
    await #expect(throws: DeliveryFailure.sentFolder) {
      try await vault.reopen().respond(.accepted, to: reader)
    }
    return
  }
  guard case .pending = try await vault.reopen().respond(.accepted, to: reader) else {
    Issue.record("No response in the Outbox"); return
  }
  vault.time += 10_000
  #expect(try await vault.run() != nil && vault.submissions.isEmpty)
  await vault.server.beforeRequest { _ in }
  vault.time += 3_600_000
  _ = try await vault.run()
  #expect(vault.submissions.count == 1)
  await worker.close(inbox)
}

private let invitationMail = Data(
  """
  Message-ID: <review@example.org>
  From: Pat <pat@example.org>
  To: Sam <from@example.org>
  Subject: Project review
  Content-Type: multipart/mixed; boundary=b

  --b
  Content-Type: text/plain

  See you there.
  --b
  Content-Type: text/calendar; method=REQUEST

  \(invitation)
  --b
  Content-Type: application/pdf
  Content-Disposition: attachment; filename="\(String(repeating: "a", count: 119)) plan"

  plan
  --b--
  """.replacing("\n", with: "\r\n").utf8)

private func inboxRow(_ worker: MailboxWorker) async throws -> (
  MailboxWorker.Row, MailboxWorker.Inbox
) {
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  return (try #require(await snapshots.next()?.rows.first), inbox)
}

// #4936: what was opened once opens from this device after a relaunch, and can be answered there.
// The saved mail is all there is, or the mailbox is verified but its server cannot be reached.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anOpenedIMAPInvitationIsAnsweredOfflineAfterARelaunch(verified: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let source = ICloudSource(vault.server, bytes: invitationMail)
  func open() async throws -> MessageReader {
    let worker = MailboxWorker(mailbox: source, profile: "personal")
    let (row, inbox) = try await inboxRow(worker)
    return try await worker.presentation(row, in: inbox) { Letters() }
  }
  try await MailboxWorker(mailbox: source, profile: "personal").refresh(allowBackfill: { false })
  let online = try await open()
  // The message never changes, so its server is asked for it once.
  #expect(try await open().body.plainText == online.body.plainText)
  #expect(await source.reads.count == 1)

  await source.disconnect()
  if !verified {
    await vault.server.useCache(true)
    vault.access = .cached
  }
  await vault.server.beforeRequest { _ in throw MailboxFailure.unavailable }
  let reader = try await open()
  #expect(reader.body.plainText == "See you there.")
  #expect(reader.invitation != nil && reader.invitation == online.invitation)
  #expect(reader.correspondence == online.correspondence)
  #expect(reader.attachments == online.attachments && reader.attachmentListFailure == nil)
  guard case .pending = try await vault.reopen().respond(.accepted, to: reader) else {
    Issue.record("No response in the Outbox"); return
  }
  #expect(try await vault.reopen().list(profile: "personal").first?.invitation?.choice == .accepted)
}

// #4936: only its message tells whose meeting an answer is about. Offline, an answer to an earlier
// revision does not keep this one from being answered, but one to the same revision does.
@Test(.hangLimit, arguments: [false, true], [0, 1]) @MainActor
func anOfflineAnswerDoesNotWaitForAnEarlierOne(verified: Bool, sequence: Int) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let source = ICloudSource(vault.server, bytes: invitationMail)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let earlier = try Invitation(
    invitation.replacing("SEQUENCE:1", with: "SEQUENCE:\(sequence)")
  ).answer(.accepted, in: "7.2.INBOX").confirmed(1_000, accepted: true)
  _ = try await source.saveResponse(earlier, replacing: nil, revision: earlier)
  let (row, inbox) = try await inboxRow(worker)
  _ = try await worker.presentation(row, in: inbox) { Letters() }
  await source.disconnect()
  await vault.server.beforeRequest { _ in throw MailboxFailure.unavailable }
  if !verified {
    await vault.server.useCache(true)
    vault.access = .cached
  }
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  let outbox = vault.reopen()
  if sequence == 0 {
    #expect(try await outbox.invitationStatus(reader) == .unanswered)
    guard case .pending = try await outbox.respond(.declined, to: reader) else {
      Issue.record("No response in the Outbox"); return
    }
  } else {
    await #expect(throws: verified ? MailboxFailure.unavailable : .invalidated) {
      try await outbox.respond(.declined, to: reader)
    }
  }
  await worker.close(inbox)
}

private func letter(_ uid: UInt32, validity: UInt32 = 7, folder: String = "INBOX")
  -> IMAPState.Message
{
  .init(
    id: "\(validity).\(uid).\(folder)", folder: folder, uidValidity: validity, uid: uid,
    sender: "Pat",
    address: "pat@example.org", subject: "status", preview: "",
    receivedAt: "2026-01-01T00:00:00.000Z", unread: false)
}

// #4936: saving a body must not wait for a second of the connection's two slots.
@Test(.hangLimit) func twoIMAPMessagesOpenedAtOnceAreBothSaved() async throws {
  let source = ICloudSource(IMAPFixture(account: UUID().uuidString))
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let base = await source.read()
  var state = try IMAPState.decode(base.document)
  state.mailboxes[0].cache.messages.append(letter(2))
  _ = try await source.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let rows = try #require(await snapshots.next()?.rows)
  try #require(rows.count == 2)
  let server = Gate()
  defer { server.open() }
  await source.duringRead { try? await server.hold() }
  async let first = worker.presentation(rows[0], in: inbox) { Letters() }
  async let second = worker.reader(rows[1], in: inbox)
  for _ in 0..<2 { await server.entered() }
  server.open()
  #expect(try await first.body.plainText == second.plainText)
  #expect(await Set(source.saved.keys) == ["7.3.INBOX", "7.2.INBOX"])
  await worker.close(inbox)
}

// #4936: a body stays only while the saved mail names its message. Some servers keep a message's
// UID when it moves, so one can be missing from a history that has read its place.
@Test func anIMAPBodyStaysWhileTheSavedMailNamesItsMessage() async throws {
  let store = ICloudSource(IMAPFixture())
  var files = [String: String]()
  let parts = try [[letter(9), letter(8)], [letter(5), letter(4)]].map {
    try IMAPState.History.segment($0, files: &files)
  }
  func state(_ window: [UInt32], _ parts: [IMAPState.History.Segment], top: UInt32 = 10)
    -> IMAPState
  {
    IMAPState(
      mailboxes: [
        .init(
          name: "INBOX",
          cache: .init(
            uidValidity: 7, uidNext: 10, messages: window.map { letter($0) }, whole: nil,
            synchronizedAt: nil))
      ],
      history: [
        .init(
          folder: "INBOX", uidValidity: 7, top: top, above: 1, below: 1, total: 4, segments: parts)
      ])
  }
  func left(
    _ next: IMAPState, since earlier: IMAPState, expunged: Set<String>, files: [String: String],
    store: ICloudSource
  ) async -> Set<String> {
    var next = next
    return await next.left(since: earlier, expunged: expunged, files: files, store: store)
  }
  let earlier = state([9, 7], parts)
  _ = try await store.commit(
    document: earlier.encoded(over: nil), expectedRevision: store.read().revision, segments: files,
    keep: earlier.names)
  // The window drops 9, which history names, and 7, which moved into a place that it had read.
  #expect(
    await left(state([], parts), since: earlier, expunged: [], files: [:], store: store)
      == ["7.7.INBOX"])
  // A history that starts again names only what it has read, and the window the rest.
  var next = [String: String]()
  let fresh = try IMAPState.History.segment([letter(9)], files: &next)
  #expect(
    await left(state([8], [fresh]), since: earlier, expunged: [], files: next, store: store)
      == ["7.7.INBOX", "7.5.INBOX", "7.4.INBOX"])
  // A part that cannot be read is no proof that it names any.
  let unread = state([], [fresh])
  #expect(
    await left(unread, since: earlier, expunged: [], files: [:], store: store)
      == ["7.9.INBOX", "7.8.INBOX", "7.7.INBOX", "7.5.INBOX", "7.4.INBOX"])
  #expect(await unread.listed(["7.9.INBOX"], store: store).isEmpty)
  // A folder's name can begin with a character that combines with the one before it.
  let marked = letter(9, folder: "\u{301}A")
  var named = [String: String]()
  let other = IMAPState(
    mailboxes: [],
    history: [
      .init(
        folder: marked.folder, uidValidity: 7, top: 10, above: 1, below: 1, total: 1,
        segments: [try IMAPState.History.segment([marked], files: &named)])
    ])
  #expect(await other.listed([marked.id], files: named, store: store) == [marked.id])
  // No part is read for a message that is newer than the history.
  let reads = await store.segmentReads
  #expect(
    await left(state([], parts), since: state([12], parts), expunged: [], files: [:], store: store)
      == ["7.12.INBOX"])
  #expect(await store.segmentReads == reads)
  // Nor for one that the server no longer has.
  #expect(
    await left(
      state([], parts), since: state([9], parts), expunged: ["7.9.INBOX"], files: [:], store: store)
      == ["7.9.INBOX"])
  #expect(await store.segmentReads == reads)
  // Nor for one that had left before, when its part is saved again.
  var gone = letter(9)
  gone.left = true
  var saved = [String: String]()
  let old = try IMAPState.History.segment([gone, letter(8)], files: &saved)
  let before = state([8], [old, parts[1]])
  files.merge(saved) { $1 }
  _ = try await store.commit(
    document: before.encoded(over: nil), expectedRevision: store.read().revision, segments: files,
    keep: before.names)
  var rest = letter(8)
  rest.left = true
  var replaced = [String: String]()
  let new = try IMAPState.History.segment([gone, rest], files: &replaced)
  #expect(
    await left(
      state([], [new, parts[1]]), since: before, expunged: ["7.8.INBOX"], files: replaced,
      store: store) == ["7.8.INBOX"])
  #expect(await store.segmentReads == reads + 1)
  // The React Native app names the bodies of older mail, also of a part that cannot be read.
  var native = unread
  native.history?[0].bodies = ["7.5.INBOX"]
  #expect(
    await left(IMAPState(mailboxes: []), since: native, expunged: [], files: [:], store: store)
      == ["7.5.INBOX"])
  #expect(await left(native, since: native, expunged: [], files: [:], store: store).isEmpty)
}

// #4936: the React Native app can download a folder again under a new UIDVALIDITY and keep the
// list from before it.
@Test(.hangLimit) func aSavedIMAPBodyIsNotReadOnceItsFolderWasRenumbered() async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (row, inbox) = try await inboxRow(worker)
  _ = try await worker.presentation(row, in: inbox) { Letters() }
  await worker.close(inbox)
  // What a search and an export of this device read.
  func listed(_ worker: MailboxWorker) async throws -> [[String]] {
    let window = try SearchCoordinator(
      account: source.scope.account, profile: "personal", workers: [worker])
    return [
      try await window.savedMail(.inboxes).rows.map(\.message.id),
      try await CachedMailExport.mailboxes(in: [worker]).flatMap(\.messageIDs),
    ]
  }
  #expect(try await listed(worker) == [["7.3.INBOX"], ["7.3.INBOX"]])
  let base = await source.read()
  var state = try IMAPState.decode(base.document)
  var files = [String: String]()
  let part = try IMAPState.History.segment([letter(3, validity: 8)], files: &files)
  state.history = [
    .init(folder: "INBOX", uidValidity: 8, top: 4, above: 4, below: 4, total: 1, segments: [part])
  ]
  _ = try await source.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision, segments: files,
    keep: state.names)
  await server.reset()
  let reopened = MailboxWorker(mailbox: source, profile: "personal")
  #expect(try await listed(reopened) == [["8.3.INBOX"], ["8.3.INBOX"]])
  #expect(await source.saved.keys.elementsEqual(["7.3.INBOX"]))
  try await reopened.refresh(allowBackfill: { false })
  #expect(await source.saved.isEmpty)
  #expect(try await listed(reopened) == [["8.3.INBOX"], ["8.3.INBOX"]])
}

// #4936: an older app can have kept the history from before its folder was renumbered. It does not
// count again once the folder's newer list gives up its place.
@Test(.hangLimit) func aRenumberedIMAPHistoryLeavesBeforeItsList() async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  await server.find(2)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let base = await source.read()
  var state = try IMAPState.decode(base.document)
  for number in 1...9 {
    state.mailboxes.append(
      .init(
        name: "Extra \(number)",
        cache: .init(uidValidity: 7, uidNext: 4, messages: [], whole: nil, synchronizedAt: nil)))
  }
  var files = [String: String]()
  let old = letter(3, validity: 6, folder: "Extra 9")
  let part = try IMAPState.History.segment([old], files: &files)
  state.history = [
    .init(
      folder: old.folder, uidValidity: 6, top: 4, above: 1, below: 1, total: 1, segments: [part])
  ]
  let revision = try await source.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision, segments: files,
    keep: state.names)
  _ = try await source.cache(
    "body", id: old.id, preflight: true, protectedIDs: [], revision: revision)
  try await worker.refresh(allowBackfill: { false })
  let next = try await IMAPState.decode(source.read().document)
  #expect(next.cache(old.folder) == nil && next.pass(old.folder) == nil)
  #expect(await source.saved.isEmpty)
  await #expect(throws: MailboxFailure.unavailable) { try await source.segment(part.name) }
}

// #4936: a list of downloaded mail names its messages, so an open does not look for them again.
@Test(.hangLimit) func openingDownloadedIMAPMailReadsNoHistory() async throws {
  let source = ICloudSource(IMAPFixture(account: UUID().uuidString))
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  try await worker.backfillStep()
  let base = await source.read()
  var state = try IMAPState.decode(base.document)
  state.mailboxes[0].cache.messages = []
  _ = try await source.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(await worker.historyPage(0, in: inbox).first)
  let reads = await source.segmentReads
  _ = try await worker.presentation(row, in: inbox) { Letters() }
  #expect(await source.saved.keys.contains(row.message.id))
  #expect(await source.segmentReads == reads)
  await worker.close(inbox)
}

// #4936: a history that cannot be read while its folder is renumbered still tells later what goes.
@Test(.hangLimit) func aBodyOfARenumberedHistoryLeavesOnceItCanBeRead() async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  try await worker.backfillStep()
  let base = await source.read()
  var state = try IMAPState.decode(base.document)
  state.mailboxes[0].cache.messages = []
  let revision = try await source.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  _ = try await source.cache(
    "body", id: "7.3.INBOX", preflight: true, protectedIDs: [], revision: revision)
  await server.reset()
  await server.interruptSegment()
  let reopened = MailboxWorker(mailbox: source, profile: "personal")
  try await reopened.refresh(allowBackfill: { false })
  #expect(await source.saved.count == 1)
  try await reopened.refresh(allowBackfill: { false })
  #expect(await source.saved.isEmpty)
  let part = try #require(state.names.first)
  await #expect(throws: MailboxFailure.unavailable) { try await source.segment(part) }
}

// #4936: a body can outlast a history that could not be read. The server's search can still find its
// message, and a reader can show it or be about to.
@Test(.hangLimit) func aSavedIMAPBodyIsNotShownForMailThatIsNoLongerSaved() async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  await server.find(1, newest: 3)
  func match() async throws -> MailboxWorker.Row {
    try #require(
      try await worker.search("status", in: inbox).first { $0.message.id == "7.3.INBOX" })
  }
  /// Whether the search says that the message is saved on this device.
  func saysSaved() async throws -> Bool? {
    try await worker.list(worker.find("status", in: inbox), in: inbox).bodies["7.3.INBOX"]
  }
  // Another writer replaces the folder's list with this history.
  let save: @Sendable (UInt32?) async throws -> Void = { validity in
    let base = await source.read()
    var state = try IMAPState.decode(base.document)
    state.mailboxes = []
    state.history = validity.map {
      [.init(folder: "INBOX", uidValidity: $0, top: 4, above: 1, below: 1, total: 0)]
    }
    _ = try await source.commit(
      document: state.encoded(over: base.document), expectedRevision: base.revision)
  }
  var row = try await match()
  _ = try await worker.presentation(row, in: inbox) { Letters() }
  await source.disconnect()
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  #expect(await source.saved.keys.elementsEqual(["7.3.INBOX"]))
  #expect(try await saysSaved() == true)

  await source.duringBody { try await save(8) }
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.presentation(row, in: inbox) { Letters() }
  }
  await source.duringBody(nil)
  try await worker.reconnect()
  // The reader that is open does not follow its message into the renumbered folder.
  row.searchRevision = await source.read().revision.number
  await #expect(throws: MailboxFailure.invalidated) { try await reader.follow(row, in: inbox) }
  await #expect(throws: MailboxFailure.invalidated) { try await reader.requireCurrent() }
  #expect(try await worker.search("status", in: inbox).isEmpty)

  // No history, and one that was downloaded again once its server no longer had the message.
  for validity: UInt32? in [nil, 7] {
    try await save(validity)
    try await worker.reconnect()
    row = try await match()
    #expect(try await saysSaved() == false)
    await #expect(throws: MailboxFailure.unavailable) {
      try await worker.presentation(row, in: inbox) { Letters() }
    }
  }
  await worker.close(inbox)
}

// #4936: the first step that finds a folder renumbered can be the last one for a while.
@Test(.hangLimit) func anOpenIMAPMessageClosesOnceTheDownloadFindsItsFolderRenumbered() async throws
{
  let server = IMAPFixture(account: UUID().uuidString)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  await server.find(1, newest: 3)
  var row = try #require(
    try await worker.search("status", in: inbox).first { $0.message.id == "7.3.INBOX" })
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  // Another writer saves a history of the folder and no list.
  let base = await source.read()
  var state = try IMAPState.decode(base.document)
  state.mailboxes.removeAll { $0.name == "INBOX" }
  state.history = [.init(folder: "INBOX", uidValidity: 7, top: 4, above: 1, below: 4, total: 1)]
  _ = try await source.commit(
    document: state.encoded(over: base.document), expectedRevision: base.revision)
  await server.reset()
  #expect(try await worker.backfillStep())

  let found = try IMAPState.decode(await source.read().document)
  #expect(found.cache("INBOX") == nil)
  let pass = found.pass("INBOX")
  #expect(pass?.uidValidity == 8 && pass?.segments.isEmpty == true && pass?.complete != true)
  row.searchRevision = await source.read().revision.number
  await #expect(throws: MailboxFailure.invalidated) { try await reader.follow(row, in: inbox) }
  await #expect(throws: MailboxFailure.invalidated) { try await reader.requireCurrent() }
  // The next steps download the folder from its start.
  while try await worker.backfillStep() {}
  #expect(try await worker.historyPage(0, in: inbox).contains { $0.message.id == "8.3.INBOX" })
  await worker.close(inbox)
}

// #4936: nothing would remove the body of a message that only the server's search names.
// An older app saved its window without the Message-IDs that the search finds.
@Test(.hangLimit, arguments: [false, true])
func aBodyFoundOnlyByTheServerIsNotSaved(olderWindow: Bool) async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  if olderWindow {
    let base = await source.read()
    var state = try IMAPState.decode(base.document)
    state.mailboxes[0].cache.messages[0].messageID = nil
    state.mailboxes[0].cache.messages[0].thread = nil
    _ = try await source.commit(
      document: state.encoded(over: base.document), expectedRevision: base.revision)
  } else {
    try await worker.backfillStep()
  }
  let inbox = try await worker.open(profile: "personal")
  await server.find(2, newest: 3)
  let rows = try await worker.search("status", in: inbox)
  for uid: UInt32 in [2, 3] {
    let row = try #require(rows.first { $0.message.id == "7.\(uid).INBOX" })
    _ = try await worker.presentation(row, in: inbox) { Letters() }
  }
  #expect(await source.saved.keys.elementsEqual(["7.3.INBOX"]))
  await worker.close(inbox)
}

enum IMAPDeparture: CaseIterable { case expunged, archived, renumbered, downloadedThenRenumbered }

// #4936: nothing of a message stays on this device once its folder no longer has it.
@Test(.hangLimit, arguments: IMAPDeparture.allCases)
func aSavedIMAPBodyLeavesWithItsMessage(_ departure: IMAPDeparture) async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  await server.allowMoves()
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  if departure == .downloadedThenRenumbered { try await worker.backfillStep() }
  let (row, inbox) = try await inboxRow(worker)
  _ = try await worker.presentation(row, in: inbox) { Letters() }
  #expect(await source.saved.keys.elementsEqual([row.message.id]))
  try await worker.refresh(allowBackfill: { false })
  #expect(await source.saved.count == 1)
  switch departure {
  case .expunged: await server.expungeSource()
  case .archived:
    _ = try await worker.archive(row, in: inbox)
    try await worker.reconnect()
  case .renumbered, .downloadedThenRenumbered: await server.reset()
  }
  try await worker.refresh(allowBackfill: { false })
  #expect(await source.saved.isEmpty)
  await worker.close(inbox)
  guard departure == .renumbered else { return }
  // The same UID now names another message, which was never opened.
  await source.disconnect()
  let reopened = MailboxWorker(mailbox: source, profile: "personal")
  let (renumbered, window) = try await inboxRow(reopened)
  #expect(renumbered.message.id != row.message.id)
  await #expect(throws: MailboxFailure.unavailable) {
    try await reopened.presentation(renumbered, in: window) { Letters() }
  }
  await reopened.close(window)
}

// #4936: a message can be opened while the commit that forgets it is under way.
@Test(.hangLimit) func anIMAPBodySavedWhileItsMessageLeavesGoesWithIt() async throws {
  let server = IMAPFixture(account: UUID().uuidString)
  let source = ICloudSource(server)
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (row, inbox) = try await inboxRow(worker)
  await server.expungeSource()
  await source.beforeRemoval {
    _ = try? await worker.presentation(row, in: inbox) { Letters() }
    #expect(await source.saved.keys.contains(row.message.id))
  }
  try await worker.refresh(allowBackfill: { false })
  #expect(await source.saved.isEmpty)
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.presentation(row, in: inbox) { Letters() }
  }
  await worker.close(inbox)
}

// #4936: a sender that the message leaves ambiguous stays so in its saved copy.
@Test(.hangLimit) func aSavedIMAPMessageKeepsItsSenderAmbiguous() async throws {
  let source = ICloudSource(
    IMAPFixture(account: UUID().uuidString),
    bytes: Data("From: a@example.org\r\nFrom: b@example.org\r\n\r\nHello".utf8))
  let worker = MailboxWorker(mailbox: source, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let (row, inbox) = try await inboxRow(worker)
  let online = try await worker.presentation(row, in: inbox) { Letters() }
  // The React Native app can have read the repeated header differently.
  var copy = try #require(
    await CachedBody.decode(source.saved[row.message.id], id: row.message.id))
  copy.headers?.from = "a@example.org"
  let text = String(decoding: try JSONEncoder().encode(copy), as: UTF8.self)
  _ = try await source.cache(
    text.replacing(#""correspondenceRead":true"#, with: #""to":"sam@example.org""#),
    id: row.message.id,
    preflight: true, protectedIDs: [], revision: source.read().revision)
  _ = try await worker.presentation(row, in: inbox) { Letters() }
  await source.disconnect()
  let saved = try await worker.presentation(row, in: inbox) { Letters() }
  #expect(!row.message.address.isEmpty)
  #expect(saved.body.plainText == "Hello" && saved.correspondence?["from"] == nil)
  #expect(saved.correspondence == online.correspondence)
  await worker.close(inbox)
}

// #1279: the response goes out once, from the invited mailbox, or not at all.
@Test(arguments: [false, true]) @MainActor
func removingTheMailboxNeverSendsItsResponseAgain(handedOver: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let reader = try await worker.presentation(row, in: inbox) { Letters() }
  guard case .pending(let entry) = try await vault.reopen().respond(.accepted, to: reader) else {
    Issue.record("No IMAP response"); return
  }
  vault.answer = .unknown
  vault.duringSubmit = { vault.removed = true }
  vault.removed = !handedOver
  vault.time = entry.sendAt
  let left = try #require(try await vault.run())
  #expect(left.state == (handedOver ? .unknown : .failed))
  #expect(left.problem == (handedOver ? nil : .mailbox))
  // The same address connected again is another mailbox.
  vault.removed = false
  vault.epoch = "replacement"
  let processor = vault.reopen()
  await processor.resume()
  defer { processor.pause() }
  #expect(await processor.check(left) == .deferred)
  #expect(try await processor.list(profile: "personal").map(\.state) == [left.state])
  #expect(vault.submissions.count == (handedOver ? 1 : 0) && vault.appended.isEmpty)
}

@Test @MainActor func messageOutputTracksFallbackAndExcludesOtherWindows() async throws {
  let letters = Letters()
  await letters.alternativeBody()
  let reader = try await letters.open()
  let other = try await Letters().open()
  let output = MessageOutput()
  let printer = MessageOutput.Destination.printer { page in
    #expect(page.contains("fallback &lt;script&gt;") && !page.contains("formatted body"))
    return true
  }
  let pdf = MessageOutput.Destination.pdf(
    render: { page in
      #expect(page.contains("fallback &lt;script&gt;") && !page.contains("formatted body"))
      return Data(page.utf8)
    },
    save: { _, _, present in try await present(URL(filePath: "/synthetic.pdf")) },
    present: { _ in
      let duplicate = try await output.present(printer, reader: other, plainTextOnly: true) { true }
      #expect(!duplicate)
      throw CancellationError()
    })
  let saved = try await output.present(pdf, reader: reader, plainTextOnly: true) { true }
  #expect(!saved)
  let printed = try await output.present(printer, reader: reader, plainTextOnly: true) { true }
  #expect(printed)

  var fallback = false
  let changing = MessageOutput.Destination.pdf(
    render: { page in
      #expect(page.contains("formatted body"))
      fallback = true
      return Data(page.utf8)
    },
    save: { _, _, _ in
      Issue.record("Staged an obsolete presentation"); return true
    },
    present: { _ in
      Issue.record("Opened an obsolete document"); return true
    })
  let changed = try await output.present(changing, reader: reader, plainTextOnly: false) {
    !fallback
  }
  #expect(fallback && !changed && !output.busy)
}

@Test @MainActor func printAndPDFSharePresentationUntilThePickerCloses() async throws {
  let letters = Letters()
  let reader = try await letters.open()
  let saved = try await reader.printMessage { _, _ in
    do {
      _ = try await reader.printMessage { _, _ in
        Issue.record("Duplicate print panel"); return true
      }
      Issue.record("Accepted a second presentation")
    } catch MailboxFailure.unavailable {}
    throw CancellationError()
  }
  #expect(!saved)
  let reopened = try await reader.printMessage { _, _ in true }
  #expect(reopened)
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await reader.printMessage { _, _ in
      await letters.replace()
      try await reader.requireCurrent()
      Issue.record("Presented a PDF after its mailbox changed")
      return true
    }
  }
}

@Test @MainActor func readerActionsRejectReplacement() async throws {
  let letters = Letters(calendar: invitation, header: mailto)
  let reader = try await letters.open()
  let vault = DeliveryFixture()
  let printed = try await reader.printMessage { page, _ in
    #expect(page.contains("&lt;plan&gt;") && page.contains("body &lt;script&gt;"))
    return true
  }
  #expect(printed)
  await #expect(throws: DeliveryFailure.mailbox) {
    _ = try await vault.reopen().unsubscribe(reader) { _, _ in
      vault.epoch = "replacement"; return true
    }
  }
  await letters.replace()
  await #expect(throws: MailboxFailure.invalidated) { _ = try await reader.organize(.archive) }
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await vault.reopen().respond(.accepted, to: reader)
  }
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await reader.printMessage { _, _ in
      Issue.record("Stale panel"); return true
    }
  }
  #expect(vault.document == nil && vault.submissions.isEmpty)
}

@Test(
  .hangLimit, arguments: [MailboxSelection.Role.spam, .trash], [false, true]
) @MainActor
func aNotifiedMessageLeavesTrashAndSpam(
  role: MailboxSelection.Role, compact: Bool
) async throws {
  let store = Gmail(count: 2)
  let worker = await store.worker()
  try await worker.refresh()
  await store.change(["1"], to: [role.rawValue], event: "labelsAdded")
  let window = try await worker.open(profile: "personal")
  _ = try await worker.folder(role.rawValue, in: window)
  await worker.close(window)
  try await worker.refresh()
  let vault = DeliveryFixture()
  vault.generation = store.scope.generation
  vault.epoch = try #require(store.scope.connection.epoch)
  let scene = MobileScene(
    connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
    drafts: DraftRepository(vault), outbox: nil, catalog: InterfaceCatalog(),
    transfer: { Letters() })
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot != nil }
  scene.receive(
    .message(account: "account", connection: store.scope.connection.id, epoch: "1", message: "1"))
  try await waitUntil { inbox.selected != nil || scene.failure }
  let row = try #require(inbox.selected)
  #expect(inbox.snapshot?.removed(row) == role && inbox.canRestore(row))
  #expect(!inbox.canArchive && !inbox.canSpam(row) && inbox.snapshot?.canTrash(row) == false)
  scene.compact = compact
  // A menu opened before the message changed folders reports that its command no longer applies.
  scene.moveToInbox(row.id, from: role == .spam ? .trash : .spam)
  #expect(inbox.actionFailed && !inbox.saving)
  // A refresh that moves the reader on does not drop the command of its open menu.
  try await waitUntil { inbox.presentation != nil }
  let readings = inbox.readings
  await store.change(["1"], to: [role.rawValue, "UNREAD"], event: "labelsAdded")
  try await worker.refresh()
  try await waitUntil { inbox.presentation != nil && inbox.readings != readings }
  scene.moveToInbox(row.id, from: role)
  try await waitUntil { await store.state("1") == ["UNREAD", "INBOX"] }
  try await waitUntil { inbox.snapshot?.rows.contains { $0.message.id == "1" } == true }
  // iPhone shows the toast with Undo only once the reader closes.
  try await waitUntil { inbox.canUndo == (role == .spam) && !inbox.saving }
  #expect((inbox.selection == nil) == compact)
}

// #4732: reading one message can find the refusal before the mailbox does. Settings asks for the
// password only once the mailbox knows.
@Test(.hangLimit) @MainActor func enteringThePasswordChecksTheMailbox() async throws {
  let vault = DeliveryFixture()
  let store = IMAPFixture(account: vault.accountID)
  let worker = MailboxWorker(mailbox: store, profile: "personal")
  let mailbox = SessionMailbox(id: store.scope.connection.id, consent: nil, access: .verified)
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker],
    hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  await runtime.retry(mailbox.id)
  #expect(runtime.access(mailbox) == .verified)
  var checks = 0
  let connection = InboxConnection(address: "a@example.org", worker: worker) {
    checks += 1
    await runtime.retry(mailbox.id)
  }
  let scene = MobileScene(
    connections: [connection], drafts: DraftRepository(vault), outbox: nil,
    catalog: InterfaceCatalog(), transfer: { Letters() })
  await store.beforeRequest { _ in throw MailboxFailure.authorizationRequired }
  scene.signIn(to: connection)
  #expect(scene.showSendingIdentities && scene.account && scene.settingsMailbox == mailbox.id)
  try await waitUntil { runtime.access(mailbox) == .authorizationRequired }

  // A check without a connection would hide a refusal that is already known.
  let observing = Task { await scene.inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { scene.inbox.snapshot?.coverage.first?.sync == .refused }
  await store.beforeRequest { _ in throw MailboxFailure.unavailable }
  scene.signIn(to: connection)
  await Task {}.value
  #expect(checks == 1 && runtime.access(mailbox) == .authorizationRequired)
}

// #4732: the notice of missing files offers what can help.
@Test @MainActor func signingInIsOfferedOnlyWhereItCanHelp() async {
  let vault = DeliveryFixture()
  func offers(_ store: any MailboxStore, canSend: Bool, settings: Bool, _ failure: MailboxFailure)
    -> Bool
  {
    let mailbox = InboxConnection(
      address: "a@example.org", worker: MailboxWorker(mailbox: store, profile: "personal"),
      canSend: canSend
    ) {}
    let scene = MobileScene(
      connections: [mailbox], drafts: DraftRepository(vault), outbox: nil,
      catalog: InterfaceCatalog(), settings: settings)
    #expect(!scene.offersSignIn(after: failure, to: nil))
    return scene.offersSignIn(after: failure, to: mailbox)
  }
  let gmail = Gmail(count: 1), imap = IMAPFixture(account: vault.accountID)
  #expect(offers(gmail, canSend: false, settings: true, .authorizationRequired))
  #expect(offers(imap, canSend: true, settings: true, .authorizationRequired))
  #expect(!offers(imap, canSend: false, settings: true, .authorizationRequired))
  #expect(!offers(gmail, canSend: true, settings: false, .authorizationRequired))
  #expect(!offers(gmail, canSend: true, settings: true, .unavailable))
}

#if os(macOS)
  // #4859: a mailbox that signing in cannot repair, such as one without a server for sending, and
  // other failures keep Try Again.
  @Test(arguments: [true, false]) @MainActor
  func theMacOffersSignInOnlyWhereItCanHelp(repairable: Bool) async throws {
    let worker = await Gmail(count: 1).worker()
    let mailbox = InboxConnection(address: "a@example.org", worker: worker) {}
    let inbox = try #require(MacInbox(profile: "personal", connections: [mailbox]))
    let refused = worker.scope.connection.id
    #expect(!inbox.offersSignIn(after: .authorizationRequired, to: mailbox))
    inbox.signIn = MacSignIn(
      offers: { repairable && $0 == refused }, running: { nil }, start: { _ in })
    #expect(inbox.offersSignIn(after: .authorizationRequired, to: mailbox) == repairable)
    #expect(!inbox.offersSignIn(after: .unavailable, to: mailbox))
  }
#endif

@Test(.hangLimit) @MainActor func refusedFilesLoadOnceSettingsCloses() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let body = CachedBody(
    version: 2, id: "1", text: "hi", html: nil, excluded: nil, images: nil, attachments: nil,
    headers: ActionHeaders([:]))
  try await store.cache(
    String(decoding: JSONEncoder().encode(body), as: UTF8.self), id: "1", protectedIDs: [],
    revision: store.read().revision)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"aGk"}},
      {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}}
    ]}}
    """)
  await store.failRequests(.authorizationRequired)
  let scene = MobileScene(
    connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
    drafts: DraftRepository(DeliveryFixture()), outbox: nil, catalog: InterfaceCatalog(),
    settings: true, transfer: { Letters() })
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot?.rows.isEmpty == false }
  inbox.select(try #require(inbox.snapshot?.rows.first).id)
  let open = try #require(inbox.open)
  try await waitUntil { inbox.attachmentFailure(of: open) == .authorizationRequired }
  await open.reading?.value
  await store.failRequests(nil)
  scene.account = true
  #expect(!open.loadingAttachments)
  scene.account = false
  #expect(open.loadingAttachments)
  try await waitUntil { inbox.attachmentFailure(of: open) == nil }
  #expect(open.presentation?.attachments.map(\.name) == ["plan.pdf"])
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func heldReaderFollowsMailboxCommits(pageIntoList: Bool) async throws {
  let store = Gmail(count: 310)
  let worker = await store.worker()
  try await worker.refresh()
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","headers":[
      {"name":"From","value":"news@example.org"},
      {"name":"List-Unsubscribe","value":"<mailto:leave@example.org>"}],"parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"aGk"}},
      {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"data":"YWJj"}}
    ]}}
    """)
  let vault = DeliveryFixture()
  vault.generation = store.scope.generation
  vault.epoch = try #require(store.scope.connection.epoch)
  let scene = MobileScene(
    connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
    drafts: DraftRepository(vault), outbox: nil, catalog: InterfaceCatalog(),
    transfer: { Letters() })
  let inbox = scene.inbox
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  try await waitUntil { inbox.snapshot != nil }
  scene.receive(
    .message(account: "account", connection: store.scope.connection.id, epoch: "1", message: "1"))
  try await waitUntil { inbox.presentation != nil || inbox.readerFailed || scene.failure }
  try #require(inbox.snapshot?.held.first?.message.id == "1")
  if pageIntoList {
    while let page = inbox.snapshot?.nextPage {
      await inbox.showOlder(page)
      try await waitUntil { inbox.snapshot?.nextPage != page }
    }
    try #require(inbox.snapshot?.rows.contains { $0.message.id == "1" } == true)
  }
  let reader = try #require(inbox.presentation)
  let readings = inbox.readings

  // An unrelated read on this connection advances the row behind the open reader.
  await store.change(["310"], to: ["INBOX"], event: "labelsRemoved")
  try await worker.refresh()
  try await waitUntil { inbox.snapshot?.rows.first?.message.unread == false }
  try await waitUntil {
    try #require(inbox.body?.plainText == "hi" && inbox.presentation != nil)
    guard inbox.readings != readings else { return false }
    return (try? await inbox.presentation?.requireCurrent()) != nil
  }
  #expect(inbox.presentation === reader)
  #expect(await store.bodyRequests == 1)
  let output = MessageOutput()
  let pdf = MessageOutput.Destination.pdf(
    render: { Data($0.utf8) },
    save: { _, _, present in try await present(URL(filePath: "/synthetic.pdf")) },
    present: { _ in true })
  for destination in [MessageOutput.Destination.printer { $0.contains("hi") }, pdf] {
    let presented = try await output.present(destination, reader: reader, plainTextOnly: true) {
      inbox.presentation === reader
    }
    #expect(presented)
  }
  #expect(try await reader.attachmentBytes(at: 0) == Data("abc".utf8))
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in false } == .cancelled)
}

/// Opens the one message of a synthetic mailbox.
@MainActor private func openInvitation(
  _ calendar: String, in provider: DeliveryProvider = .gmail,
  from sender: String = "pat@example.org", junk: Bool = false, severalSenders: Bool = false
) async throws -> (MessageReader, MobileScene, Letters, Task<Void, Never>) {
  try await openInvitation(
    Letters(provider, calendar: calendar), from: sender, junk: junk, severalSenders: severalSenders)
}

@MainActor private func openInvitation(
  _ letters: Letters, from sender: String = "pat@example.org", junk: Bool = false,
  severalSenders: Bool = false
) async throws -> (MessageReader, MobileScene, Letters, Task<Void, Never>) {
  await letters.send(from: sender, junk: junk, severalSenders: severalSenders)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: DeliveryFixture(), catalog: shippedCatalog(),
    view: junk ? .unified(.spam) : .inboxes)
  return (try #require(scene.inbox.presentation), scene, letters, observing)
}

@Test(.hangLimit) @MainActor
func anInvitationIsAddedToOneCalendarOnceForAllItsCopies() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  // Another organizer can use the same UID.
  let (other, _, _, waiting) = try await openInvitation(
    invitation.replacing("pat@example.org", with: "sam@example.org"), in: .microsoft)
  defer { for task in [observing, watching, waiting] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  #expect(try await calendar.place(of: reader) == .nowhere)

  // Two windows can add at the same time.
  async let first = calendar.add(reader, titled: "Project review", to: "work")
  async let second = calendar.add(copy, titled: "Project review", to: "home")
  let places = try await [first, second]
  let event = try #require(await device.events.first)
  #expect(await device.events.count == 1)
  let added = places.compactMap { place -> Bool? in
    guard case .added(_, event.key, _, let here) = place else { return nil }
    return here
  }
  #expect(added.count == 2 && added.contains(false))
  #expect(event.value.event.timeZone == "America/Los_Angeles")
  #expect(
    try #require(event.value.event.end?.at) - event.value.event.start.at == 3_600_000)

  // The record outlives the app, and each copy tells where the event came from.
  let relaunched = InvitationCalendar(device, store: store)
  var here = [Bool]()
  for message in [reader, copy] {
    guard case .added(_, event.key, _, let own) = try await relaunched.place(of: message) else {
      Issue.record("The added event was not found")
      continue
    }
    here.append(own)
  }
  #expect(here.count { $0 } == 1)
  #expect(try await relaunched.place(of: other) == .nowhere)

  // Whoever deletes the event in Calendar can add it again.
  try await device.remove(event.key)
  #expect(try await relaunched.place(of: reader) == .nowhere)
  _ = try await relaunched.add(reader, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["home"])

  // A record of an event that cannot be looked for hides no event that is there.
  let again = try #require(await device.events.first?.key)
  try await device.remove(again)
  _ = try await relaunched.add(copy, titled: "Project review", to: "work")
  let stale = try #require(await device.events.first?.key)
  try await device.remove(stale)
  _ = try await relaunched.add(reader, titled: "Project review", to: "work")
  await device.lose(stale)
  #expect(try await relaunched.place(of: copy) != .nowhere)
}

/// The person can move an added event to another account in Calendar, and then turn that one off.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aMovedEventIsNotAddedAgainOnceItsAccountIsOff(fromCopy: Bool) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let moved = await device.move(try #require(await device.events.first?.key), to: "shared")
  let open = fromCopy ? copy : reader
  let place = InvitationCalendar.Place.added(
    to: ScenarioDeviceCalendars.calendars[2], event: moved, meeting: nil, here: !fromCopy)
  for _ in 0..<2 { #expect(try await calendar.place(of: open) == place) }
  await device.lose(moved)
  for message in [reader, copy] {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.add(message, titled: "Project review", to: "work")
    }
  }
  #expect(await device.events.count == 1)
}

/// A mailbox takes its records along when it is removed.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aCopyKeepsTheEventOnceTheFirstMailboxIsRemoved(seen: Bool) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  if seen { _ = try await calendar.place(of: copy) }
  let moved = await device.move(try #require(await device.events.first?.key), to: "shared")
  for message in seen ? [reader] : [reader, copy, copy] {
    _ = try await calendar.place(of: message)
  }
  let scope = try #require(reader.context).scope
  var left = await store.invitationEvents(beside: scope)
  left[scope.connection.id.rawValue] = nil
  #expect(left.values.map(\.revision) == [seen ? 2 : 1])
  let later = InvitationCalendar(
    device, store: ScenarioInvitationEvents(left.mapValues { ($0.revision, $0.document) }))
  let place = try await later.add(copy, titled: "Project review", to: "home")
  #expect(
    place
      == .added(
        to: ScenarioDeviceCalendars.calendars[2], event: moved, meeting: nil, here: false))
  await device.lose(moved)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await later.add(copy, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

/// What could not be recorded for the open mailbox would be forgotten with the other one.
@Test(.hangLimit) @MainActor
func anEventIsNotShownUntilItsCopyIsRecorded() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, scene, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let addition = InvitationAddition { _ in }
  await store.refuse(after: 0)
  await addition.refresh(copy, in: calendar, for: scene)
  #expect(addition.state == nil)
  await addition.refresh(copy, in: calendar, for: scene)
  guard case .place(.added(_, _, _, here: false)) = addition.state else {
    Issue.record("The event was not found again")
    return
  }
  #expect(await store.invitationEvents(beside: try #require(copy.context).scope).count == 2)
}

@Test(.hangLimit) @MainActor func aRemovedMailboxLeavesNoEventToRecord() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(ScenarioDeviceCalendars(.allowed), store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  await store.refuse(after: 0)
  await #expect(throws: MailboxFailure.self) { try await calendar.place(of: copy) }
  func keeps() -> Bool {
    // The store has the event of the other mailbox.
    var kept = ""
    dump(Mirror(reflecting: calendar).descendant("pending") as Any, to: &kept)
    return kept.contains("event-1")
  }
  #expect(keeps())
  await calendar.forget(try #require(copy.context).scope.connection.id)
  #expect(!keeps())
}

/// The record would stay with the mailbox when the other one is removed.
@Test(.hangLimit) @MainActor
func aMailboxRecordsOnlyTheEventsOfItsMeetings() async throws {
  let series = invitation.replacing(
    "DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3")
  let meeting = invitation.replacing("20261103T120000", with: "20261110T120000").replacing(
    "DURATION:PT1H",
    with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000")
  let later = meeting.replacing("20261110", with: "20261117")
  let device = ScenarioDeviceCalendars(.allowed)
  /// How many mailboxes have a record once `added` is in a calendar and `opened` is open in another
  /// mailbox.
  func mailboxes(added: [String], opened: String) async throws -> Int {
    let store = ScenarioInvitationEvents()
    let calendar = InvitationCalendar(device, store: store)
    for event in added {
      let (reader, _, _, observing) = try await openInvitation(event)
      defer { observing.cancel() }
      _ = try await calendar.add(reader, titled: "Project review", to: "work")
    }
    let (copy, _, _, watching) = try await openInvitation(opened, in: .microsoft)
    defer { watching.cancel() }
    _ = try await calendar.place(of: copy)
    return await store.invitationEvents(beside: try #require(copy.context).scope).count
  }
  #expect(try await mailboxes(added: [meeting], opened: later) == 1)
  #expect(try await mailboxes(added: [meeting], opened: meeting) == 2)
  #expect(try await mailboxes(added: [meeting], opened: series) == 2)
  #expect(try await mailboxes(added: [series], opened: later) == 2)
  // A series that is also one of its meetings does not tell which ones it is for.
  let ambiguous = meeting.replacing("20261110", with: "20261103").replacing(
    "DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3")
  #expect(try await mailboxes(added: [meeting], opened: ambiguous) == 1)
  // The series never had these.
  for day in ["20261027", "20261111"] {
    let other = meeting.replacing("20261110", with: day)
    #expect(try await mailboxes(added: [series], opened: other) == 1)
  }
}

@Test(.hangLimit) @MainActor
func aSeriesKeepsTheRecordOfManyMissingMeetings() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=2"))
  defer { observing.cancel() }
  let calendar = InvitationCalendar(
    ScenarioDeviceCalendars(.allowed), store: ScenarioInvitationEvents())
  let added = try await calendar.add(whole, titled: "Project review", to: "work")
  // The series ends before these.
  for day in 20_261_118...20_261_125 {
    let (meeting, _, _, watching) = try await openInvitation(
      invitation.replacing(
        "DURATION:PT1H",
        with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:\(day)T120000"))
    defer { watching.cancel() }
    #expect(try await calendar.place(of: meeting) == .nowhere)
  }
  #expect(try await calendar.place(of: whole) == added)
}

/// A calendar account that was just turned on gets its events back later.
@Test(.hangLimit) @MainActor
func aFailedAdditionForgetsNoEarlierEvent() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  let added = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  await store.refuse(after: 1)
  await #expect(throws: MailboxFailure.self) {
    try await calendar.add(reader, titled: "Project review", to: "home")
  }
  #expect(await device.events.isEmpty)
  await device.restore(event, as: saved)
  #expect(try await calendar.place(of: reader) == added)
}

/// A calendar account can bring an event back while the person adds the meeting again.
@Test(.hangLimit) @MainActor
func anEventThatReturnsDuringAnAdditionIsNotDoubled() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let scope = try #require(reader.context).scope
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  let place = try await calendar.add(copy, titled: "Project review", to: "home") {
    await device.restore(event, as: saved)
  }
  #expect(await device.events.count == 1)

  // The copy's mailbox has recorded the event, so the other one can be removed.
  var left = await store.invitationEvents(beside: scope)
  left[scope.connection.id.rawValue] = nil
  let later = InvitationCalendar(
    device, store: ScenarioInvitationEvents(left.mapValues { ($0.revision, $0.document) }))
  #expect(try await later.place(of: copy) == place && place != .nowhere)
}

/// The last check can wait for a mail server.
@Test(.hangLimit) @MainActor
func anEventThatReturnsDuringTheLastCheckIsNotDoubled() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let first = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  let checks = Mutex(0)
  let place = try await calendar.add(reader, titled: "Project review", to: "home") {
    let last = checks.withLock {
      $0 += 1; return $0 == 2
    }
    if last { await device.restore(event, as: saved) }
  }
  #expect(place == first)
  #expect(await device.events.count == 1)
}

/// The record still says that the event is gone, and its calendar account is turned off again.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anEventWhoseReturnIsNotRecordedIsNotDoubled(adding: Bool) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  await #expect(throws: MailboxFailure.self) {
    if adding {
      await store.refuse(after: 1)
      _ = try await calendar.add(reader, titled: "Project review", to: "home") {
        await device.restore(event, as: saved)
      }
    } else {
      await device.restore(event, as: saved)
      await store.refuse(after: 0)
      _ = try await calendar.place(of: reader)
    }
  }
  await device.lose(event)
  for _ in 0..<2 {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.add(reader, titled: "Project review", to: "home")
    }
  }
  #expect(await device.events.count == 1)
  // Once the person deletes it, it can be added again.
  await device.find(event)
  try await device.remove(event)
  _ = try await calendar.add(reader, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["home"])
}

/// Two mailboxes of one Mail Profile, until one of them moves to another.
private actor ProfileInvitationEvents: InvitationEventStore {
  let saved = ScenarioInvitationEvents()
  private var moved: String?
  private var moving: (mailbox: String, left: Int)?
  private var failing: Int?

  /// The mailbox moves before the read that follows `reads` others.
  func move(_ mailbox: String, after reads: Int = 0) { moving = (mailbox, reads) }
  /// The mailbox that moved comes back.
  func join() { moved = nil }
  /// Connects the mailbox, again when it was removed.
  func connect(_ mailbox: String) { files[mailbox] = UUID() }
  private var files: [String: UUID] = [:]
  /// The mailbox is removed and connected again right after the next read.
  func reconnect(_ mailbox: String) { leaving = mailbox }
  private var leaving: String?
  /// The read that follows `reads` others fails.
  func fail(after reads: Int) { failing = reads }

  func invitationEvents(
    beside mailbox: MailboxScope
  ) async throws -> [String: StoredInvitationEvents] {
    let fails = failing == 0
    failing = failing.flatMap { $0 == 0 ? nil : $0 - 1 }
    guard !fails else { throw MailboxFailure.invalidated }
    if let (next, left) = moving {
      if left == 0 { (moved, moving) = (next, nil) } else { moving?.left = left - 1 }
    }
    let apart = mailbox.connection.id.rawValue == moved
    var found = await saved.invitationEvents(beside: mailbox)
    for (id, files) in files {
      found[id] = (files, [], found[id]?.revision ?? 0, found[id]?.document)
    }
    leaving.map(connect)
    leaving = nil
    return found.filter { ($0.key == moved) == apart }
  }

  func saveInvitationEvents(
    _ document: String, of id: String, files: UUID?, beside mailbox: MailboxScope, expected: Int
  ) async throws -> Int {
    guard files == self.files[id] else { throw MailboxFailure.invalidated }
    return try await saved.saveInvitationEvents(
      document, of: id, files: files, beside: mailbox, expected: expected)
  }
}

/// What could not be recorded for one mailbox is neither older than its record nor lost when
/// another mailbox records it.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func eachMailboxKeepsWhatItCouldNotRecord(moving: Bool) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  let added = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  if moving { #expect(try await calendar.place(of: copy) != .nowhere) }
  try await device.remove(event)
  if moving {
    #expect(try await calendar.place(of: reader) == .nowhere)
  } else {
    await store.saved.refuse(after: 0)
    await #expect(throws: MailboxFailure.self) { try await calendar.place(of: reader) }
  }
  await device.restore(event, as: saved)
  await store.saved.refuse(after: 0)
  await #expect(throws: MailboxFailure.self) { try await calendar.place(of: copy) }
  if moving {
    await store.move(try #require(copy.context).scope.connection.id.rawValue)
    #expect(try await calendar.place(of: reader) == added)
  }
  await device.lose(event)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(copy, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

/// The mailbox leaves the Mail Profile after the calendars brought its event back.
@Test(.hangLimit) @MainActor
func aMailboxThatLeavesTheProfileKnowsThatItsEventIsBack() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(copy, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: copy) == .nowhere)
  // One read finds the record, and one follows each check.
  await store.move(try #require(copy.context).scope.connection.id.rawValue, after: 3)
  guard
    case .added(_, event, meeting: nil, here: false) =
      try await calendar.add(
        reader, titled: "Project review", to: "home",
        check: { await device.restore(event, as: saved) })
  else {
    Issue.record("The calendar has the event.")
    return
  }
  await device.lose(event)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(copy, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func aMailboxKeepsACopyThatItCouldNotRecord(reconnecting: Bool) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let mailbox = try #require(copy.context).scope.connection.id.rawValue
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  await store.connect(mailbox)
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  await store.saved.refuse(after: 0)
  await #expect(throws: MailboxFailure.self) { try await calendar.place(of: copy) }
  if reconnecting {
    // Another Mail Profile learns nothing of what was added.
    await store.connect(mailbox)
    await store.move(mailbox)
    #expect(try await calendar.place(of: copy) == .nowhere)
    return
  }
  await store.move(try #require(reader.context).scope.connection.id.rawValue)
  _ = try await calendar.add(copy, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["work"])
}

@Test(.hangLimit) @MainActor
func aMailboxThatIsConnectedAgainGetsNoEarlierRecords() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let mailbox = try #require(copy.context).scope.connection.id.rawValue
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  await store.connect(mailbox)
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  await store.saved.refuse(after: 0)
  await #expect(throws: MailboxFailure.self) { try await calendar.place(of: copy) }
  // The other mailbox read what this one was still to write.
  await store.reconnect(mailbox)
  await #expect(throws: MailboxFailure.self) { try await calendar.place(of: reader) }
  await store.move(try #require(reader.context).scope.connection.id.rawValue)
  #expect(try await calendar.place(of: copy) == .nowhere)
}

/// Each mailbox was in its own Mail Profile while the event was moved to another calendar.
@Test(.hangLimit, arguments: [ScenarioDeviceCalendars.Lookup.unknown, .absent]) @MainActor
func anEventFoundByAnOlderNameIsBackForEachMailbox(telling lookup: ScenarioDeviceCalendars.Lookup)
  async throws
{
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let other = try #require(copy.context).scope.connection.id.rawValue
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  #expect(try await calendar.place(of: copy) != .nowhere)
  await store.move(other)
  let event = try #require(await device.events.keys.first)
  let moved = await device.move(event, to: "shared")
  #expect(try await calendar.place(of: reader) != .nowhere)
  await device.answer([.absent])
  #expect(try await calendar.place(of: reader) == .nowhere)
  await store.join()
  await device.answer(lookup, to: moved)
  guard case .added(_, moved, meeting: nil, here: _) = try await calendar.place(of: reader)
  else {
    Issue.record("The calendar has the event.")
    return
  }
  // The other mailbox leaves while the calendar account is turned off.
  await device.answer(.unknown, to: moved)
  await store.move(other)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(reader, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

@Test(.hangLimit) @MainActor
func anEventThatStoppedAnAdditionStaysKnownToItsMailbox() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  await store.fail(after: 3)
  await #expect(throws: MailboxFailure.self) {
    try await calendar.add(copy, titled: "Project review", to: "home") {
      await device.restore(event, as: saved)
    }
  }
  // The mailbox that added the event leaves before the next look.
  await store.move(try #require(reader.context).scope.connection.id.rawValue)
  _ = try await calendar.add(copy, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["work"])
}

/// The calendar account is turned off before the app can record that it does not have the event.
@Test(.hangLimit) @MainActor
func aDeletionThatIsNotRecordedBlocksNoSeries() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=2"))
  let (first, _, _, watching) = try await openInvitation(
    invitation.replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261103T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(first, titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  await store.fail(after: 3)
  let checks = Mutex(0)
  await #expect(throws: MailboxFailure.self) {
    try await calendar.add(whole, titled: "Project review", to: "home") {
      if checks.withLock({
        $0 += 1; return $0 == 1
      }) {
        try await device.remove(event)
      }
    }
  }
  await device.lose(event)
  _ = try await calendar.add(whole, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["home"])
}

@Test(.hangLimit) @MainActor
func anAdditionThatWasStoppedBlocksNoOther() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  // The mailbox moves to another Mail Profile, so that the record cannot be taken back either.
  await store.fail(after: 1)
  await #expect(throws: MailboxFailure.self) {
    try await calendar.add(reader, titled: "Project review", to: "work") {
      throw MailboxFailure.invalidated
    }
  }
  #expect(await device.events.isEmpty)
  await device.lose(.init(local: "event-1", calendar: "work", account: "", shared: nil))
  _ = try await calendar.add(reader, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["home"])
}

/// The record keeps the old name, which tells nothing once the event's new account is turned off.
@Test(.hangLimit) @MainActor
func anEventWhoseNewNameIsNotRecordedIsNotDoubled() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  await device.moveNext(to: "shared")
  await store.refuse(after: 2)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  await device.lose(try #require(await device.events.keys.first))
  for _ in 0..<2 {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.add(reader, titled: "Project review", to: "home")
    }
  }
  #expect(await device.events.count == 1)
}

@Test(.hangLimit) @MainActor
func anEventThatReturnsOnlyForTheLastCheckIsNotDoubled() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let first = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  // The account of the event is turned on for one lookup.
  let place = try await calendar.add(reader, titled: "Project review", to: "home") {
    await device.restore(event, as: saved)
    await device.answer([.found, .unknown])
  }
  #expect(place == first)
  await device.lose(event)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(reader, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

@Test(.hangLimit) @MainActor
func aMeetingThatReturnsWhileItsSeriesIsAddedIsNotDoubled() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=2"))
  defer { observing.cancel() }
  let starts = try #require(whole.invitation?.weeklyStarts)
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  var events: [(DeviceEvent.ID, (event: DeviceEvent, calendar: String))] = []
  for day in ["20261103", "20261110"] {
    let (meeting, _, _, watching) = try await openInvitation(
      invitation.replacing("20261103", with: day).replacing(
        "DURATION:PT1H",
        with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:\(day)T120000"))
    defer { watching.cancel() }
    _ = try await calendar.add(meeting, titled: "Project review", to: "work")
    let (event, saved) = try #require(await device.events.first)
    try await device.remove(event)
    #expect(try await calendar.place(of: meeting) == .nowhere)
    events.append((event, saved))
  }
  // The account of the first meeting is turned off, and the second one's brings it back.
  await device.lose(events[0].0)
  let (event, saved) = events[1]
  await #expect(throws: DeviceCalendarFailure.notSaved) {
    try await calendar.add(whole, titled: "Project review", to: "home") {
      await device.restore(event, as: saved)
    }
  }
  #expect(await device.events.count == 1)
  // Trying again leaves out the meeting that returned.
  _ = try await calendar.add(whole, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.event.skipped).contains([starts[1]]))
}

@Test(.hangLimit) @MainActor
func aSeriesHasAMeetingThatIsDeletedWhileItIsAdded() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=2"))
  let (first, _, _, watching) = try await openInvitation(
    invitation.replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261103T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(first, titled: "Project review", to: "work")
  let event = try #require(await device.events.first?.key)
  await #expect(throws: DeviceCalendarFailure.notSaved) {
    try await calendar.add(whole, titled: "Project review", to: "home") {
      // The second check finds it deleted already.
      try? await device.remove(event)
    }
  }
  _ = try await calendar.add(whole, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.event.skipped) == [[]])
}

/// Lookups can tell different things while a calendar account is synchronized.
@Test(
  .hangLimit,
  arguments: [[.found, .absent], [.found, .unknown], [.unknown]]
    as [[ScenarioDeviceCalendars.Lookup]]) @MainActor
func aMeetingThatALookupMissesIsNotDoubledByItsSeries(
  lookups: [ScenarioDeviceCalendars.Lookup]
) async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=2"),
    in: .microsoft)
  let (first, _, _, watching) = try await openInvitation(
    invitation.replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261103T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(first, titled: "Project review", to: "work")
  await device.answer(lookups)
  await #expect(throws: DeviceCalendarFailure.self) {
    try await calendar.add(whole, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

/// The mailbox that recorded the event can be removed, so a copy shows it only once its own
/// mailbox has recorded it too.
@Test(
  .hangLimit, arguments: [[.unknown], [.absent, .unknown]] as [[ScenarioDeviceCalendars.Lookup]])
@MainActor
func aCopyShowsOnlyAnEventThatItsMailboxRecorded(
  lookups: [ScenarioDeviceCalendars.Lookup]
) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let scope = try #require(copy.context).scope
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  await device.answer(lookups)
  let place = try? await calendar.add(copy, titled: "Project review", to: "home")
  #expect(await device.events.count == 1)
  let recorded = await store.invitationEvents(beside: scope)[scope.connection.id.rawValue]
  #expect((place == nil) == (recorded == nil))
  #expect(try await calendar.place(of: copy) != .nowhere)
  #expect(await store.invitationEvents(beside: scope)[scope.connection.id.rawValue] != nil)
}

/// A calendar that saved the event can miss it for a moment.
@Test(.hangLimit) @MainActor
func aSavedEventThatALookupMissesIsNotCalledUnsaved() async throws {
  let (reader, scene, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  var spoken = [String]()
  let addition = InvitationAddition { spoken.append($0) }
  await addition.begin(reader, in: calendar, for: scene)
  // Two other windows are about to add it, and one of them failed before.
  let other = InvitationAddition { spoken.append($0) }
  await other.begin(reader, in: calendar, for: scene)
  let failed = InvitationAddition { _ in }
  await device.setWritable(false)
  await failed.begin(reader, in: calendar, for: scene)
  #expect(failed.state == .failed(.noCalendar))
  await device.setWritable(true)
  await device.answer(Array(repeating: .absent, count: 20))
  await addition.add(reader, in: calendar, for: scene)
  #expect(addition.state == nil)
  await other.add(reader, in: calendar, for: scene)
  await failed.refresh(reader, in: calendar, for: scene)
  #expect(other.state == nil && failed.state == nil)
  // Then its account is turned off.
  await device.answer([])
  let event = try #require(await device.events.first?.key)
  await device.lose(event)
  await other.begin(reader, in: calendar, for: scene)
  #expect(other.choice == nil && other.state == nil)
  #expect(spoken.isEmpty)
  #expect(await device.events.count == 1)
  await device.find(event)
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(addition.state == .place(try await calendar.place(of: reader)))
  #expect(addition.state != .place(.nowhere))
}

/// Both mailboxes have recorded the event.
@Test(.hangLimit) @MainActor
func anUnknownEventOfTwoMailboxesIsNotDoubled() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  _ = try await calendar.place(of: copy)
  await device.answer([.absent, .unknown, .absent])
  _ = try? await calendar.add(copy, titled: "Project review", to: "home")
  #expect(await device.events.count == 1)
}

/// The answers can be read more slowly than the person acts.
@Test(.hangLimit) @MainActor
func anEarlierReadDoesNotReplaceWhatAnActionFound() async throws {
  let (reader, scene, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let place = try await calendar.add(reader, titled: "Project review", to: "work")
  let addition = InvitationAddition { _ in }
  await device.answer([.absent])
  var acted = false
  await Letters.$duringLocalRead.withValue({
    await addition.begin(reader, in: calendar, for: scene)
    acted = true
  }) { await addition.refresh(reader, in: calendar, for: scene) }
  #expect(acted && addition.state == .place(place))
}

/// Recording the event can take long enough for the calendar to change.
@Test(.hangLimit) @MainActor
func aCalendarThatIsLostDuringAnAdditionIsNamed() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  await #expect(throws: DeviceCalendarFailure.calendarUnavailable) {
    try await calendar.add(reader, titled: "Project review", to: "work") {
      await device.setWritable(false)
    }
  }
  await device.setWritable(true)
  await #expect(throws: DeviceCalendarFailure.accessOff) {
    try await calendar.add(reader, titled: "Project review", to: "work") {
      await device.set(.off)
    }
  }
  await device.set(.on)
  #expect(try await calendar.place(of: reader) == .nowhere)
}

/// A calendar account tells nothing of its events once it is turned off.
@Test(.hangLimit) @MainActor
func aDeletedEventCanBeAddedAgainAfterItsAccountIsOff() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  _ = try await calendar.place(of: copy)
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)

  // An account that was just turned on can bring the event back.
  await device.restore(event, as: saved)
  guard case .added = try await calendar.place(of: copy) else {
    Issue.record("The event was not found again")
    return
  }
  await device.lose(event)
  for message in [reader, copy] {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: message)
    }
  }

  await device.find(event)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  await device.lose(event)
  #expect(try await calendar.place(of: copy) == .nowhere)
  _ = try await calendar.add(copy, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar) == ["home"])
}

@Test(.hangLimit) @MainActor
func aSeriesLeavesOutTheMeetingsThatWereAddedOnTheirOwn() async throws {
  let series = invitation.replacing(
    "DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3")
  // The second week, moved by an hour.
  let meeting = invitation.replacing("20261103T120000", with: "20261110T130000").replacing(
    "DURATION:PT1H",
    with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000")
  let later = meeting.replacing("20261110", with: "20261117")
  let (whole, _, _, observing) = try await openInvitation(series)
  let (second, _, _, watching) = try await openInvitation(meeting)
  let (third, _, _, waiting) = try await openInvitation(later)
  defer { for task in [observing, watching, waiting] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(second, titled: "Project review", to: "work")
  #expect(try await calendar.place(of: whole) == .nowhere)
  #expect(try await calendar.place(of: third) == .nowhere)
  _ = try await calendar.add(whole, titled: "Project review", to: "work")
  let starts = try #require(whole.invitation?.weeklyStarts)
  let added = await device.events.values.map(\.event).first { $0.lastStart != nil }
  #expect(added?.lastStart == starts[2] && added?.skipped == [starts[1]])
  // The series never had the second week, so its account need not tell.
  let (weeks, _) = try #require(await device.events.first { $0.value.event.lastStart != nil })
  let (week, alone) = try #require(await device.events.first { $0.value.event.lastStart == nil })
  await device.lose(weeks)
  try await device.remove(week)
  #expect(try await calendar.place(of: second) == .nowhere)
  await device.find(weeks)
  await device.restore(week, as: alone)
  // The series has the third week. The calendar has the second one only on its own.
  let place = try await calendar.add(third, titled: "Project review", to: "work")
  guard case .added(_, _, starts[2], _) = place else {
    Issue.record("The third week was not found in the series")
    return
  }
  #expect(await device.events.count == 2)
  let own = try #require(await device.events.first { $0.value.event.lastStart == nil }?.key)
  try await device.remove(own)
  #expect(try await calendar.place(of: second) == .nowhere)
  // The account of the series is turned off, but the series did not have this meeting.
  await device.lose(try #require(await device.events.first?.key))
  #expect(try await calendar.place(of: second) == .nowhere)
  _ = try await calendar.add(second, titled: "Project review", to: "home")
  #expect(await device.events.values.map(\.calendar).sorted() == ["home", "work"])
}

@Test(.hangLimit) @MainActor
func aSeriesThatKeptAMeetingIsNotSaidToLackIt() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3"))
  let (second, _, _, watching) = try await openInvitation(
    invitation.replacing("20261103T120000", with: "20261110T120000").replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(second, titled: "Project review", to: "home")
  let week = try #require(await device.events.keys.first)
  await device.keepSkipped()
  _ = try await calendar.add(whole, titled: "Project review", to: "work")
  let weeks = try #require(await device.events.keys.first { $0 != week })
  // The account of the series is turned off, and the person deletes the other event.
  await device.lose(weeks)
  try await device.remove(week)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(second, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

/// Waits before one of its writes, or before a read that follows it. Before the second write, an
/// addition cannot tell this from the end of the app.
private actor EndingInvitationEvents: InvitationEventStore {
  let saved = ScenarioInvitationEvents()
  private let last: Int
  private var reading: Int
  /// Changes with the mailbox, as the file that has it does.
  private var mail: [String] = []
  private(set) var writes = 0
  private var ended = false
  private var ending: CheckedContinuation<Void, Never>?

  init(at last: Int = 2, reading: Int = 0) { (self.last, self.reading) = (last, reading) }

  var waits: Bool { ending != nil }

  func end(mail: [String] = []) {
    ended = true
    self.mail = mail
    ending?.resume()
    ending = nil
  }

  func invitationEvents(beside mailbox: MailboxScope) async -> [String: StoredInvitationEvents] {
    if reading > 0, writes == last, !ended {
      reading -= 1
      if reading == 0 { await withCheckedContinuation { ending = $0 } }
    }
    return await saved.invitationEvents(beside: mailbox).mapValues {
      ($0.files, mail, $0.revision, $0.document)
    }
  }

  func saveInvitationEvents(
    _ document: String, of id: String, files: UUID?, beside mailbox: MailboxScope, expected: Int
  ) async throws -> Int {
    writes += 1
    if reading == 0, writes == last, !ended { await withCheckedContinuation { ending = $0 } }
    return try await saved.saveInvitationEvents(
      document, of: id, files: files, beside: mailbox, expected: expected)
  }
}

@Test(.hangLimit) @MainActor
func anInterruptedAdditionIsNotRepeated() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let scope = try #require(reader.context).scope
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents()
  let ended = InvitationCalendar(device, store: store)
  let adding = Task { try await ended.add(reader, titled: "Project review", to: "home") }
  defer { Task { await store.end() } }
  try await waitUntil { await !device.events.isEmpty }
  let event = try #require(await device.events.first?.key)

  let relaunched = InvitationCalendar(device, store: store.saved)
  let place = try await relaunched.add(reader, titled: "Project review", to: "work")
  #expect(
    place
      == .added(
        to: ScenarioDeviceCalendars.calendars[1], event: event, meeting: nil, here: true))
  #expect(await device.events.count == 1)

  // Without the event, such as when the app ended before the calendar saved it, it can be added.
  try await device.remove(event)
  #expect(await store.saved.invitationEvents(beside: scope).count == 1)
  #expect(try await relaunched.place(of: reader) == .nowhere)
  _ = try await relaunched.add(reader, titled: "Project review", to: "work")
  #expect(await device.events.values.map(\.calendar) == ["work"])
  await store.end()
  _ = await adding.result
}

@Test(.hangLimit) @MainActor
func anAdditionSaysNothingOnceAnotherMessageIsOpen() async throws {
  let (reader, scene, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  var spoken = [String]()
  let addition = InvitationAddition { spoken.append($0) }
  await addition.begin(reader, in: calendar, for: scene)
  let adding = Task { await addition.add(reader, in: calendar, for: scene) }
  defer { Task { await store.end() } }
  try await waitUntil { await !device.events.isEmpty }
  scene.inbox.select(nil)
  #expect(scene.inbox.presentation == nil)
  await store.end()
  await adding.value
  #expect(await device.events.count == 1 && spoken.isEmpty)
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && spoken.isEmpty)
}

/// The calendar account can be turned off after the calendar saved the event.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aSavedEventThatCannotBeFoundIsNotCalledUnsaved(refused: Bool) async throws {
  let (reader, scene, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  var spoken = [String]()
  let addition = InvitationAddition { spoken.append($0) }
  await addition.begin(reader, in: calendar, for: scene)
  let adding = Task { await addition.add(reader, in: calendar, for: scene) }
  defer { Task { await store.end() } }
  try await waitUntil { await !device.events.isEmpty }
  let event = try #require(await device.events.first?.key)
  await device.lose(event)
  if refused { await store.saved.refuse(after: 0) }
  await store.end()
  await adding.value
  #expect(addition.state == nil && !addition.busy && spoken.isEmpty)

  await device.find(event)
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(addition.state == .place(try await calendar.place(of: reader)))
  #expect(addition.state != .place(.nowhere))
  #expect(await device.events.count == 1)
}

/// The calendar account can be turned off right after the person deleted the series.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aSeriesDeletedWhileItIsRecordedCanBeAddedAgain(off: Bool) async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3"))
  let (second, _, _, watching) = try await openInvitation(
    invitation.replacing("20261103T120000", with: "20261110T120000").replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents(at: 4)
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(second, titled: "Project review", to: "home")
  let week = try #require(await device.events.keys.first)
  let adding = Task { try await calendar.add(whole, titled: "Project review", to: "work") }
  defer { Task { await store.end() } }
  try await waitUntil { await store.writes == 4 }
  let weeks = try #require(await device.events.keys.first { $0 != week })
  try await device.remove(weeks)
  await store.end()
  await #expect(throws: InvitationCalendar.Unverified.self) { try await adding.value }
  if off { await device.lose(weeks) }
  _ = try await calendar.add(whole, titled: "Project review", to: "work")
  #expect(await device.events.values.map(\.calendar).sorted() == ["home", "work"])
}

@Test(.hangLimit) @MainActor
func anEventMovedWhileItIsRecordedIsNotAddedAgain() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  let adding = Task { try await calendar.add(reader, titled: "Project review", to: "work") }
  defer { Task { await store.end() } }
  try await waitUntil { await store.writes == 2 }
  let moved = await device.move(try #require(await device.events.first?.key), to: "shared")
  await store.end()
  #expect(
    try await adding.value
      == .added(
        to: ScenarioDeviceCalendars.calendars[2], event: moved, meeting: nil, here: true))
  // Without the account that it is in now, only its new name tells that it can still be there.
  let scope = try #require(reader.context).scope
  let saved = await store.saved.invitationEvents(beside: scope).values.compactMap(\.document)
  #expect(saved.count == 1 && saved[0].contains(moved.local))
  await device.lose(moved)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(reader, titled: "Project review", to: "work")
  }
  #expect(await device.events.count == 1)
}

@Test(.hangLimit) @MainActor
func aSeriesMovedBeforeItIsRecordedIsNotAddedAgain() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3"))
  let (second, _, _, watching) = try await openInvitation(
    invitation.replacing("20261103T120000", with: "20261110T120000").replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents(at: 4)
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(second, titled: "Project review", to: "home")
  let week = try #require(await device.events.keys.first)
  await device.moveNext(to: "shared")
  let adding = Task { try await calendar.add(whole, titled: "Project review", to: "work") }
  defer { Task { await store.end() } }
  try await waitUntil { await store.writes == 4 }
  // The account that it was moved to is turned off before it is recorded.
  await device.lose(try #require(await device.events.keys.first { $0 != week }))
  await store.end()
  await #expect(throws: InvitationCalendar.Unverified.self) { try await adding.value }
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(whole, titled: "Project review", to: "work")
  }
  #expect(await device.events.count == 2)
}

/// The calendar that the series was added to is gone, and another one has a copy of it.
@Test(.hangLimit) @MainActor
func aSeriesThatIsNotRecordedKeepsItsCopyInAnotherCalendar() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3"))
  let (second, _, _, watching) = try await openInvitation(
    invitation.replacing("20261103T120000", with: "20261110T120000").replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(second, titled: "Project review", to: "home")
  await device.moveNext(to: "shared")
  await store.refuse(after: 1)
  let place = try await calendar.add(whole, titled: "Project review", to: "work")
  #expect(await device.events.values.map(\.calendar).sorted() == ["home", "shared"])
  #expect(try await calendar.place(of: whole) == place)
}

/// Another calendar has a copy of the series with the meeting that was deleted from this one.
@Test(.hangLimit) @MainActor
func aCopyOfASeriesIsNotSaidToLackTheMeetingsOfTheFirst() async throws {
  let (whole, _, _, observing) = try await openInvitation(
    invitation.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3"))
  let (second, _, _, watching) = try await openInvitation(
    invitation.replacing("20261103T120000", with: "20261110T120000").replacing(
      "DURATION:PT1H",
      with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000"))
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(whole, titled: "Project review", to: "work")
  let (weeks, saved) = try #require(await device.events.first)
  let starts = try #require(whole.invitation?.weeklyStarts)
  let event = saved.event
  let without = DeviceEvent(
    title: event.title, location: event.location, start: event.start, end: event.end,
    timeZone: event.timeZone, lastStart: event.lastStart, skipped: [starts[1]])
  await device.restore(weeks, as: (without, saved.calendar))
  #expect(try await calendar.place(of: second) == .nowhere)
  // The first series is deleted, so its name finds the copy.
  let copy = await device.move(weeks, to: "shared")
  await device.restore(copy, as: (event, "shared"))
  #expect(try await calendar.place(of: whole) != .nowhere)
  await device.lose(copy)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(second, titled: "Project review", to: "home")
  }
  #expect(await device.events.count == 1)
}

/// A mailbox of another Mail Profile can join this one while an addition is checked.
@Test(.hangLimit, arguments: [1, 2]) @MainActor
func aMailboxThatJoinsTheProfileBringsItsEvent(during last: Int) async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents(), joining = ScenarioInvitationEvents()
  _ = try await InvitationCalendar(device, store: joining)
    .add(copy, titled: "Project review", to: "home")
  let event = try #require(await device.events.keys.first)
  let scope = try #require(copy.context).scope
  let saved = try #require(
    await joining.invitationEvents(beside: scope)[scope.connection.id.rawValue]?.document)
  let checks = Mutex(0)
  let place = try await InvitationCalendar(device, store: store)
    .add(reader, titled: "Project review", to: "work") {
      guard
        checks.withLock({
          $0 += 1; return $0 == last
        })
      else { return }
      _ = try await store.saveInvitationEvents(
        saved, of: scope.connection.id.rawValue, files: nil, beside: scope, expected: 0)
    }
  #expect(
    place
      == .added(
        to: ScenarioDeviceCalendars.calendars[1], event: event, meeting: nil, here: false))
  #expect(await device.events.count == 1)
}

/// It can also know that an event is back that this profile found gone.
@Test(.hangLimit) @MainActor
func aMailboxThatJoinsTheProfileKnowsThatItsEventIsBack() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  let (copy, _, _, watching) = try await openInvitation(invitation, in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let scope = try #require(copy.context).scope
  let known = try #require(
    await store.invitationEvents(beside: scope).values.compactMap(\.document).first)
  let (event, saved) = try #require(await device.events.first)
  try await device.remove(event)
  #expect(try await calendar.place(of: reader) == .nowhere)
  await device.restore(event, as: saved)
  await device.lose(event)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.add(reader, titled: "Project review", to: "home") {
      _ = try await store.saveInvitationEvents(
        known, of: scope.connection.id.rawValue, files: nil, beside: scope, expected: 0)
    }
  }
  #expect(await device.events.count == 1)
}

/// The card can be read before another device's answer to a newer version arrives. An answer that
/// cannot be read can be one.
@Test(
  .hangLimit,
  arguments: [
    """
    {"kind":"sent","uid":"event-1","sequence":2,"zoned":true,"choice":"accepted",
    "at":1793613120000,"message":"m2"}
    """, #"{"kind":"sent","uid":"event-1"}"#,
  ]) @MainActor
func anOlderInvitationIsNotAdded(answer: String) async throws {
  let (reader, scene, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let addition = InvitationAddition { _ in }
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice != nil)
  await letters.answered(answer)
  await addition.add(reader, in: calendar, for: scene)
  let readable = answer.contains("sequence")
  #expect(addition.state == (readable ? .older : .failed(.unfinished)))
  #expect(addition.choice == nil && !addition.busy)
  #expect(await device.events.isEmpty)
  // A card that was read before the answer asks for no calendar.
  let earlier = InvitationAddition { _ in }
  await earlier.begin(reader, in: calendar, for: scene)
  #expect(earlier.choice == nil && earlier.state == addition.state)
  // An answer that can no longer be read does not say that it is gone.
  await letters.takeBack(#""sequence":2,"zoned":true,"choice":"accepted","#)
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(addition.state == (readable ? .older : .failed(.unfinished)))
}

/// The addition can wait for the calendar or the mailbox after it was checked, also for the last
/// read of what was added.
@Test(.hangLimit, arguments: [0, 1, 2]) @MainActor
func anAnswerDuringTheAdditionStopsIt(reading: Int) async throws {
  let (reader, scene, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents(at: 1, reading: reading)
  let calendar = InvitationCalendar(device, store: store)
  let addition = InvitationAddition { _ in }
  await addition.begin(reader, in: calendar, for: scene)
  let adding = Task { await addition.add(reader, in: calendar, for: scene) }
  try await waitUntil { await store.waits }
  await letters.answered(
    """
    {"kind":"sent","uid":"event-1","sequence":2,"zoned":true,"choice":"accepted",
    "at":1793613120000,"message":"m2"}
    """)
  await store.end(mail: ["answered"])
  await adding.value
  #expect(addition.state == .older)
  #expect(await device.events.isEmpty)
  let scope = try #require(reader.context).scope
  #expect(await store.saved.invitationEvents(beside: scope).values.map(\.document) == ["[]"])
}

/// Looking up who organized an answered meeting can take as long as a mail server needs.
@Test(.hangLimit) @MainActor
func openingAnotherMessageDuringTheLastCheckStopsTheAddition() async throws {
  let (reader, scene, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  await #expect(throws: (any Error).self) {
    try await calendar.add(reader, titled: "Project review", to: "work") {
      await scene.inbox.select(nil)
      try await waitUntil { (try? await reader.requireOpen()) == nil }
    }
  }
  #expect(await device.events.isEmpty)
}

/// The status of a forwarded copy only says that another address was invited. Another window or
/// device can answer the newer version, and take the answer back, while this copy is open.
@Test(.hangLimit) @MainActor
func aForwardedInvitationIsOfferedUntilANewerOneIsAnswered() async throws {
  let letters = Letters(
    calendar: invitation.replacing("from@example.org", with: "lee@example.org"))
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: DeliveryFixture(), catalog: shippedCatalog())
  let reader = try #require(scene.inbox.presentation)
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let response = InvitationResponse { _ in }, addition = InvitationAddition { _ in }
  let following = Task {
    await addition.follow(reader, in: calendar, for: scene, after: response)
  }
  let watching = Task {
    await addition.followChanges(reader, in: calendar, for: scene, after: response)
  }
  // Reading the answers beside the status would load the same message from the mail server twice.
  for _ in 0..<2 {
    try await Task.sleep(for: .milliseconds(200))
    // Another app changes the calendars.
    await device.set(.on)
  }
  #expect(addition.state == nil)
  let reading = Task { await response.refresh(reader: reader, in: scene) }
  defer { for task in [observing, reading, following, watching] { task.cancel() } }
  try await waitUntil { addition.state == .place(.nowhere) }
  let answer = """
    {"kind":"sent","uid":"event-1","sequence":2,"zoned":true,"choice":"accepted",
    "at":1793613120000,"message":"m2"}
    """
  await letters.answered(answer)
  try await letters.publish(worker, to: reader, in: scene)
  try await waitUntil { addition.state == .older }
  #expect(
    addition.notice(for: try #require(reader.invitation), mailbox: "", catalog: shippedCatalog())
      == nil)
  await letters.takeBack(answer)
  try await letters.publish(worker, to: reader, in: scene)
  try await waitUntil { addition.state == .place(.nowhere) }
}

/// Finding out what was answered can download a message, and these show no calendar section.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anInvitationThatFitsNoCalendarReadsNoAnswers(cancelled: Bool) async throws {
  let event =
    cancelled
    ? invitation.replacing("METHOD:REQUEST", with: "METHOD:CANCEL")
    : invitation.replacing(
      "DURATION:PT1H",
      with: """
        DURATION:PT1H
        RECURRENCE-ID;TZID=Pacific Standard Time:20261103T120000
        RRULE:FREQ=WEEKLY;COUNT=3
        """)
  let (reader, scene, _, observing) = try await openInvitation(event)
  defer { observing.cancel() }
  #expect(reader.invitation?.fitsCalendar == false)
  let calendar = InvitationCalendar(
    ScenarioDeviceCalendars(.allowed), store: ScenarioInvitationEvents())
  await Letters.$duringLocalRead.withValue({ Issue.record("The answers were read") }) {
    await InvitationAddition { _ in }.refresh(reader, in: calendar, for: scene)
  }
}

/// Another organizer can use the same UID. The answered message tells whose meeting it was.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anAnswerToAnotherOrganizerKeepsTheOffer(another: Bool) async throws {
  let (reader, scene, letters, observing) = try await openInvitation(
    invitation.replacing("from@example.org", with: "lee@example.org"))
  defer { observing.cancel() }
  await letters.receive(
    another ? invitation.replacing("pat@example.org", with: "sam@example.org") : invitation)
  await letters.answered(
    """
    {"kind":"sent","uid":"event-1","sequence":2,"zoned":true,"choice":"accepted",
    "at":1793613120000,"message":"m2"}
    """)
  let calendar = InvitationCalendar(
    ScenarioDeviceCalendars(.allowed), store: ScenarioInvitationEvents())
  let addition = InvitationAddition { _ in }
  // The calendars can change often, also without a connection.
  await Letters.$onlyLocally.withValue(true) {
    await addition.refresh(reader, in: calendar, for: scene)
  }
  #expect(addition.state == (another ? .place(.nowhere) : .older))
}

/// A newer version of the app can record more. Losing that would lose what was added.
@Test(.hangLimit, arguments: ["damaged", #"{"version":2}"#, "newer"]) @MainActor
func recordsThatCannotBeReadAddNothing(_ kind: String) async throws {
  let (reader, scene, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let scope = try #require(reader.context).scope, id = scope.connection.id.rawValue
  var document = kind
  if kind == "newer" {
    let copied = await ScenarioInvitationEvents.copied.invitationEvents(beside: scope)["copy"]
    document = try #require(copied?.document).replacing(
      #""sequence":0"#, with: #""sequence":0,"new":1"#)
  }
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents([id: (1, document)])
  let calendar = InvitationCalendar(device, store: store)
  let addition = InvitationAddition { _ in }
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(addition.state == nil)
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && addition.state == .failed(.unfinished))
  await #expect(throws: (any Error).self) {
    try await calendar.add(reader, titled: "Project review", to: "work")
  }
  #expect(await device.events.isEmpty)
  #expect(await store.invitationEvents(beside: scope)[id]?.document == document)
}

/// The files that were missing can show another meeting than the one the person saw.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anInvitationIsNotAddedOnceItsFilesShowAnother(another: Bool) async throws {
  let letters = Letters(calendar: invitation)
  try await letters.missFiles(remote: false)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: DeliveryFixture(), catalog: shippedCatalog())
  defer { observing.cancel() }
  let inbox = scene.inbox, open = try #require(inbox.open)
  let reader = try #require(inbox.presentation)
  await open.reading?.value
  if another { await letters.reviseInvitation("UID:event-1", to: "UID:another") }
  await letters.findFiles(remote: false)
  inbox.loadAttachments(of: open)
  try await waitUntil { inbox.attachmentFailure(of: open) == nil }
  #expect(inbox.presentation !== reader)
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try? await calendar.add(reader, titled: "Project review", to: "work")
  #expect(await device.events.isEmpty == another)
}

/// The files can also show another meeting while the added event is recorded.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anAdditionSpeaksOnlyOfTheMeetingOnTheScreen(another: Bool) async throws {
  let letters = Letters(calendar: invitation)
  try await letters.missFiles(remote: false)
  let worker = MailboxWorker(mailbox: letters, profile: "personal")
  let (scene, observing) = try await openFirst(
    worker, vault: DeliveryFixture(), catalog: shippedCatalog())
  defer { observing.cancel() }
  let inbox = scene.inbox, open = try #require(inbox.open)
  let reader = try #require(inbox.presentation)
  await open.reading?.value
  let device = ScenarioDeviceCalendars(.allowed)
  let store = EndingInvitationEvents()
  defer { Task { await store.end() } }
  let calendar = InvitationCalendar(device, store: store)
  var spoken = [String]()
  let addition = InvitationAddition { spoken.append($0) }
  await addition.begin(reader, in: calendar, for: scene)
  let adding = Task { await addition.add(reader, in: calendar, for: scene) }
  try await waitUntil { await !device.events.isEmpty }
  if another { await letters.reviseInvitation("UID:event-1", to: "UID:another") }
  await letters.findFiles(remote: false)
  inbox.loadAttachments(of: open)
  try await waitUntil { inbox.attachmentFailure(of: open) == nil }
  #expect(inbox.presentation !== reader)
  await store.end()
  await adding.value
  #expect(await device.events.count == 1)
  #expect(spoken.isEmpty == another && (addition.state == nil) == another)
}

@Test(.hangLimit) @MainActor
func addingToACalendarNeverClaimsAnEventThatIsNotThere() async throws {
  let (reader, scene, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let catalog = shippedCatalog()
  let store = ScenarioInvitationEvents()
  var spoken = [String]()
  let event = try #require(reader.invitation)
  func title(_ addition: InvitationAddition) -> String? {
    addition.notice(for: event, mailbox: "", catalog: catalog)?.title
  }

  // Opening the message asks for nothing. The refusal stays until Settings allows access.
  let refusing = ScenarioDeviceCalendars(.refused)
  var calendar = InvitationCalendar(refusing, store: store)
  var addition = InvitationAddition { spoken.append($0) }
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(await refusing.access() == .undecided)
  #expect(title(addition) == "Not in your calendars")
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && title(addition) == "Unwired can’t use your calendars")
  #expect(spoken.last?.hasPrefix("Unwired can’t use your calendars") == true)
  await refusing.set(.on)
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(title(addition) == "Not in your calendars")

  // Cancel adds nothing. Two calendars have the same title, so the account tells them apart.
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice?.selected == "work")
  addition.choice = nil
  await addition.add(reader, in: calendar, for: scene)
  #expect(await refusing.events.isEmpty)
  // Settings can take the access away while the calendars are on the screen.
  await addition.begin(reader, in: calendar, for: scene)
  await refusing.set(.off)
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && title(addition) == "Unwired can’t use your calendars")

  // Without a calendar that takes events, none failed to save one. Try Again looks again.
  let locked = ScenarioDeviceCalendars(.allowed)
  await locked.setWritable(false)
  calendar = InvitationCalendar(locked, store: store)
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && addition.state == .failed(.noCalendar))
  await locked.setWritable(true)
  await addition.retry(reader, in: calendar, for: scene)
  #expect(addition.choice?.selected == "work")

  let removed = ScenarioDeviceCalendars(.readOnly)
  calendar = InvitationCalendar(removed, store: store)
  await addition.begin(reader, in: calendar, for: scene)
  await addition.add(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add to “Work”")
  #expect(await removed.events.isEmpty)

  // The calendar that did not save the event can be gone by the time of Try Again.
  let leaving = ScenarioDeviceCalendars(.unsaved)
  calendar = InvitationCalendar(leaving, store: store)
  await addition.begin(reader, in: calendar, for: scene)
  await addition.add(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add the event")
  // Without an event there is no record that could hide the offer later.
  let scope = try #require(reader.context).scope
  #expect(await store.invitationEvents(beside: scope).values.map(\.document) == ["[]"])
  await leaving.setWritable(false)
  await addition.retry(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add to “Work”")

  // After a new start, Try Again asks for the calendar instead of taking the one that failed before.
  let restarted = ScenarioDeviceCalendars(.unsaved)
  calendar = InvitationCalendar(restarted, store: store)
  await addition.begin(reader, in: calendar, for: scene)
  await addition.add(reader, in: calendar, for: scene)
  await restarted.setWritable(false)
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.state == .failed(.noCalendar))
  await restarted.setWritable(true)
  await addition.retry(reader, in: calendar, for: scene)
  #expect(addition.choice != nil)
  #expect(await restarted.events.isEmpty)

  // Try Again adds to the calendar that was chosen, without asking once more.
  let failing = ScenarioDeviceCalendars(.unsaved)
  calendar = InvitationCalendar(failing, store: store)
  addition = InvitationAddition { spoken.append($0) }
  await addition.begin(reader, in: calendar, for: scene)
  addition.choice?.selected = "home"
  await addition.add(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add the event")
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add the event")
  // An event that cannot be recorded would be added twice, so it is taken back.
  await store.refuse(after: 1)
  await addition.retry(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add the event")
  #expect(await failing.events.isEmpty)
  await addition.retry(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && title(addition) == "In your Home calendar")
  #expect(spoken.last?.hasPrefix("In your Home calendar") == true)
  // Once the record cannot be read, nothing tells that the event is still there.
  let mailbox = try #require(reader.context).scope.connection.id.rawValue
  let unreadable = ScenarioInvitationEvents([mailbox: (1, "damaged")])
  await addition.refresh(reader, in: InvitationCalendar(failing, store: unreadable), for: scene)
  #expect(title(addition) == nil)
  // While its account is turned off the event can be there, so none is claimed and none is added.
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(title(addition) == "In your Home calendar")
  await failing.lose(try #require(await failing.events.first?.key))
  await addition.refresh(reader, in: calendar, for: scene)
  #expect(title(addition) == nil)
  await addition.begin(reader, in: calendar, for: scene)
  #expect(addition.choice == nil && title(addition) == "Couldn’t add the event")

  // A mailbox that is gone adds nothing.
  await letters.replace()
  let empty = ScenarioDeviceCalendars(.allowed)
  calendar = InvitationCalendar(empty, store: ScenarioInvitationEvents())
  addition = InvitationAddition { spoken.append($0) }
  await addition.begin(reader, in: calendar, for: scene)
  await addition.add(reader, in: calendar, for: scene)
  #expect(title(addition) == "Couldn’t add the event")
  #expect(await empty.events.isEmpty)
}

/// Opens messages in the test's mailboxes, and closes them with it.
@MainActor private final class OpenedInvitations {
  private var observing: [Task<Void, Never>] = []
  deinit { for task in observing { task.cancel() } }

  func open(
    _ calendar: String, in provider: DeliveryProvider = .gmail,
    from sender: String = "pat@example.org", junk: Bool = false, severalSenders: Bool = false
  ) async throws -> MessageReader {
    let (reader, _, _, task) = try await openInvitation(
      calendar, in: provider, from: sender, junk: junk, severalSenders: severalSenders)
    observing.append(task)
    return reader
  }
}

private func revised(
  _ calendar: String, sequence: Int = 2, to time: String = "20261104T150000"
) -> String {
  calendar.replacing("SEQUENCE:1", with: "SEQUENCE:\(sequence)")
    .replacing(
      "DTSTART;TZID=Pacific Standard Time:20261103T120000",
      with: "DTSTART;TZID=Pacific Standard Time:\(time)")
}

private func cancelled(_ calendar: String, sequence: Int = 2) -> String {
  calendar.replacing("METHOD:REQUEST", with: "METHOD:CANCEL")
    .replacing("SEQUENCE:1", with: "SEQUENCE:\(sequence)")
}

private func stamped(_ calendar: String, _ minute: Int) -> String {
  calendar.replacing("UID:event-1", with: "UID:event-1\nDTSTAMP:20261001T10\(10 + minute)00Z")
}

private let weekly = invitation.replacing(
  "DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3")
/// The second meeting of `weekly`, at another time of its day.
private let movedMeeting = invitation.replacing("20261103T120000", with: "20261110T150000")
  .replacing("SEQUENCE:1", with: "SEQUENCE:2").replacing(
    "DURATION:PT1H",
    with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:20261110T120000")

/// One meeting of `weekly`, as the series has it.
private func meeting(_ start: String) -> String {
  invitation.replacing("20261103T120000", with: start).replacing(
    "DURATION:PT1H",
    with: "DURATION:PT1H\nRECURRENCE-ID;TZID=Pacific Standard Time:\(start)")
}

private let hour = 3_600_000.0

@Test(.hangLimit) @MainActor
func anOrganizersChangeMovesTheAddedEventOnce() async throws {
  let mail = OpenedInvitations()
  let original = try await mail.open(invitation)
  let changed = try await mail.open(revised(invitation), in: .microsoft)
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)

  // Opening the change applies it, also from another mailbox. Later reads and a relaunch only tell.
  for calendar in [calendar, calendar, InvitationCalendar(device, store: store)] {
    guard
      case .update(.moved(let moved, let was, offline: false)) = try await calendar.place(
        of: changed)
    else {
      Issue.record("The change was not applied")
      return
    }
    #expect(moved.id == event && moved.meeting == nil && was == before.event)
  }
  let now = try #require(await device.events[event]?.event)
  #expect(now.start.at - before.event.start.at == 27 * hour)
  #expect(await device.saves == 1)
  #expect(await device.events.count == 1)

  // The invitation that was added is the older one now, and adds no second event.
  guard case .update(.older) = try await calendar.place(of: original) else {
    Issue.record("The older version was not told apart")
    return
  }
  _ = try await calendar.add(original, titled: "Project review", to: "home")
  #expect(await device.saves == 1)
  #expect(await device.events.count == 1)
}

@Test(.hangLimit) @MainActor
func aCancellationRemovesTheAddedEvent() async throws {
  let mail = OpenedInvitations()
  let original = try await mail.open(invitation)
  let cancellation = try await mail.open(cancelled(invitation))
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  // Nothing was added, so there is nothing to remove and nothing to say.
  #expect(try await calendar.place(of: cancellation) == .cancelled)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  for calendar in [calendar, calendar, InvitationCalendar(device, store: store)] {
    #expect(try await calendar.place(of: cancellation) == .update(.removed(calendar: "Work")))
  }
  #expect(await device.events.isEmpty)
  #expect(await device.saves == 1)
  // The cancelled meeting is not offered again, but one that the organizer sends after that is.
  #expect(try await calendar.place(of: original) == .cancelled)
  #expect(try await calendar.add(original, titled: "Project review", to: "work") == .cancelled)
  let again = try await mail.open(revised(invitation, sequence: 3))
  #expect(try await calendar.place(of: again) == .nowhere)
}

/// Some organizers send a cancellation or another time without counting the version.
@Test(.hangLimit) @MainActor
func aVersionThatWasNotCountedIsToldApartByItsTime() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let original = try await mail.open(stamped(invitation, 1))
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let added = try await calendar.place(of: original)
  // The same version again, and one that was written before.
  #expect(try await calendar.place(of: mail.open(stamped(invitation, 3))) == added)
  for minute in [0, 2] {
    guard
      case .update(.older) = try await calendar.place(
        of: mail.open(stamped(revised(invitation, sequence: 1), minute)))
    else {
      Issue.record("The earlier version was not told apart")
      return
    }
  }
  // Cancellations that contradict the version or themselves.
  for cancellation in [
    stamped(cancelled(invitation, sequence: 1), 3),
    stamped(stamped(cancelled(invitation, sequence: 1), 5), 6),
  ] { #expect(try await calendar.place(of: mail.open(cancellation)) == .cancelled) }
  #expect(await device.saves == 0)
  _ = try await calendar.place(of: mail.open(stamped(revised(invitation, sequence: 1), 4)))
  #expect(await device.saves == 1)
  #expect(
    try await calendar.place(of: mail.open(stamped(cancelled(invitation, sequence: 1), 5)))
      == .update(.removed(calendar: "Work")))
}

@Test(.hangLimit) @MainActor
func aChangeOfOneMeetingLeavesTheRestOfItsSeries() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let original = try await mail.open(weekly)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let second = before.event.start.at + 168 * hour
  for _ in 0..<2 {
    guard
      case .update(.moved(let moved, let was, _)) = try await calendar.place(
        of: mail.open(movedMeeting))
    else {
      Issue.record("The meeting was not moved")
      return
    }
    #expect(moved.meeting == second && was.start.at == second)
  }
  #expect(await device.events[event]?.event == before.event)
  #expect(await device.meetings[event]?.mapValues(\.start.at) == [second: second + 3 * hour])

  // The organizer cancels another meeting, and then moves what is left of the series.
  let third = movedMeeting.replacing("20261110", with: "20261117")
    .replacing("T150000", with: "T120000")
  #expect(
    try await calendar.place(of: mail.open(cancelled(third)))
      == .update(.removed(calendar: "Work")))
  #expect(await device.events[event]?.event.skipped == [second + 168 * hour])
  _ = try await calendar.place(
    of: mail.open(revised(weekly, sequence: 3, to: "20261104T120000")))
  let now = try #require(await device.events[event]?.event)
  #expect(now.start.at == before.event.start.at + 24 * hour)
  #expect(now.skipped == [second + 192 * hour])
  #expect(await device.events.count == 1)
}

/// A meeting that was added on its own learns from its series only that all of it was cancelled.
@Test(.hangLimit) @MainActor
func aSeriesChangesNoMeetingThatWasAddedAlone() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(movedMeeting), titled: "Project review", to: "work")
  _ = try await calendar.place(of: mail.open(revised(weekly, sequence: 3)))
  #expect(await device.saves == 0)
  // A cancellation need not repeat when the series was.
  _ = try await calendar.place(of: mail.open(cancelled(invitation, sequence: 4)))
  #expect(await device.events.isEmpty)
}

enum Refused: CaseIterable { case stranger, otherOrganizer, otherMeeting, older, junk, ambiguous }

@Test(.hangLimit, arguments: Refused.allCases) @MainActor
func aChangeThatIsNotTheOrganizersLatestIsNotApplied(_ refused: Refused) async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let original = try await mail.open(refused == .ambiguous ? weekly : invitation)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let before = try #require(await device.events.first?.value.event)
  let change = revised(invitation)
  switch refused {
  case .stranger:
    guard
      case .update(.stranger(_, sender: "sam@example.org")) = try await calendar.place(
        of: mail.open(change, from: "sam@example.org"))
    else {
      Issue.record("The sender was not told apart")
      return
    }
    _ = try await calendar.place(of: mail.open(cancelled(invitation), from: "sam@example.org"))
  case .otherOrganizer:
    let other = change.replacing("mailto:pat@example.org", with: "mailto:sam@example.org")
    #expect(try await calendar.place(of: mail.open(other, from: "sam@example.org")) == .nowhere)
  case .otherMeeting:
    let other = change.replacing("UID:event-1", with: "UID:event-2")
    #expect(try await calendar.place(of: mail.open(other)) == .nowhere)
  case .older:
    guard
      case .update(.older) = try await calendar.place(
        of: mail.open(revised(invitation, sequence: 0)))
    else {
      Issue.record("The older version was not told apart")
      return
    }
  case .junk:
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: mail.open(change, junk: true))
    }
  case .ambiguous:
    let ambiguous = movedMeeting.replacing(
      "DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=3")
    #expect(try await calendar.place(of: mail.open(ambiguous)) == .nowhere)
  }
  #expect(await device.saves == 0)
  #expect(await device.events.values.map(\.event) == [before])
}

@Test(.hangLimit) @MainActor
func aChangeDoesNotBringBackWhatThePersonDeleted() async throws {
  let mail = OpenedInvitations()
  let original = try await mail.open(invitation)
  let changed = try await mail.open(revised(invitation))
  for calendarToo in [false, true] {
    let device = ScenarioDeviceCalendars(.allowed)
    let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
    _ = try await calendar.add(original, titled: "Project review", to: "work")
    let (event, before) = try #require(await device.events.first)
    if calendarToo { await device.delete("work") } else { try await device.remove(event) }
    for _ in 0..<2 {
      #expect(
        try await calendar.place(of: changed)
          == .update(
            calendarToo
              ? .calendarGone("Work", was: before.event) : .deleted(was: before.event)))
    }
    #expect(await device.events.isEmpty)
    #expect(await device.saves == 0)
    // The person can add the new version, which the organizer's next change then follows.
    _ = try await calendar.add(changed, titled: "Project review", to: "home")
    #expect(await device.events.count == 1)
    _ = try await calendar.place(
      of: mail.open(revised(invitation, sequence: 3, to: "20261105T120000")))
    #expect(await device.saves == 1)
    #expect(await device.events.count == 1)
  }
}

@Test(.hangLimit) @MainActor
func aChangeWaitsForAccessAndForTheCalendarToSaveIt() async throws {
  let mail = OpenedInvitations()
  let original = try await mail.open(invitation)
  let (changed, scene, _, observing) = try await openInvitation(revised(invitation))
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await device.set(.off)
  #expect(
    try await calendar.place(of: changed)
      == .update(.accessOff(calendar: "Work", was: before.event)))
  await device.set(.on)
  await device.setWritable(false)
  let addition = InvitationAddition { _ in }
  await addition.refresh(changed, in: calendar, for: scene)
  guard case .unsaved(let kept, was: before.event) = addition.update, kept.id == event else {
    Issue.record("The card does not say that the calendar did not save the change")
    return
  }
  #expect(await device.events[event]?.event == before.event)
  await device.setWritable(true)
  await addition.refresh(changed, in: calendar, for: scene)
  guard case .moved(_, was: before.event, _) = addition.update else {
    Issue.record("The change was not applied later")
    return
  }
  #expect(await device.saves == 1)
}

/// The app can end, or the mailbox refuse a write, while a change is made.
@Test(.hangLimit, arguments: [false, true], [0, 1]) @MainActor
func anInterruptedChangeIsFinishedOnce(cancels: Bool, writes: Int) async throws {
  let mail = OpenedInvitations()
  let original = try await mail.open(invitation)
  let changed = try await mail.open(cancels ? cancelled(invitation) : revised(invitation))
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let before = try #require(await device.events.first?.value.event)
  await store.refuse(after: writes)
  // Without its record a change is not made.
  _ = try? await calendar.place(of: changed)
  #expect(await device.saves == writes)
  let relaunched = InvitationCalendar(device, store: store)
  for _ in 0..<2 {
    switch try await relaunched.place(of: changed) {
    case .update(.moved(_, was: before, _)) where !cancels: break
    case .update(.removed(calendar: "Work")) where cancels: break
    case let place: Issue.record("The change ended as \(place)")
    }
  }
  #expect(await device.events.count == (cancels ? 0 : 1))
}

@Test(.hangLimit) @MainActor
func aChangeKeepsWhatThePersonEdited() async throws {
  let mail = OpenedInvitations()
  let original = try await mail.open(weekly)
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let third = before.event.start.at + 336 * hour
  await device.edit(
    event,
    to: DeviceEvent(
      title: "With Pat", location: "Desk", start: before.event.start, end: before.event.end,
      timeZone: before.event.timeZone, lastStart: before.event.lastStart))
  await device.delete(third, of: event)
  _ = try await calendar.place(
    of: mail.open(revised(weekly, to: "20261104T120000")))
  let now = try #require(await device.events[event]?.event)
  #expect(now.title == "With Pat" && now.location == "Desk")
  #expect(now.start.at == before.event.start.at + 24 * hour)
  #expect(now.skipped == [third + 24 * hour])
}

/// An older version of the app recorded only which event it added.
@Test(.hangLimit) @MainActor
func aChangeKeepsWhatWasEditedInAnEventOfAnOlderVersion() async throws {
  let mail = OpenedInvitations()
  let scratch = ScenarioDeviceCalendars(.allowed)
  _ = try await InvitationCalendar(scratch, store: ScenarioInvitationEvents())
    .add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await scratch.events.first)
  let third = before.event.start.at + 336 * hour
  let device = ScenarioDeviceCalendars(.allowed)
  await device.restore(
    event,
    as: (
      DeviceEvent(
        title: "With Pat", location: "Desk", start: before.event.start, end: before.event.end,
        timeZone: before.event.timeZone, lastStart: before.event.lastStart, skipped: [third]),
      "work"
    ))
  let record =
    #"[{"uid":"event-1","organizer":"pat@example.org","sequence":1,"message":["m"],"event":{"local":"\#(event.local)","calendar":"work","account":""}}]"#
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents(["old": (1, record)]))
  let changed = try await mail.open(revised(weekly, to: "20261104T120000"))
  _ = try await calendar.place(of: changed)
  let now = try #require(await device.events[event]?.event)
  #expect(now.title == "With Pat" && now.location == "Desk")
  #expect(now.start.at == before.event.start.at + 24 * hour)
  #expect(now.skipped == [third + 24 * hour])
  try await device.remove(event)
  guard case .update(.deleted) = try await calendar.place(of: changed) else {
    Issue.record("The card does not tell that the event was deleted")
    return
  }
}

/// The calendar has the interrupted version, which its record does not tell.
@Test(.hangLimit) @MainActor
func aNewerVersionReplacesAnInterruptedOne() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await store.refuse(after: 1)
  _ = try? await calendar.place(of: mail.open(revised(invitation)))
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 27 * hour)

  let back = try await mail.open(revised(invitation, sequence: 3, to: "20261103T120000"))
  let relaunched = InvitationCalendar(device, store: store)
  await device.setWritable(false)
  _ = try await relaunched.place(of: back)
  await device.setWritable(true)
  _ = try await relaunched.place(of: back)
  #expect(await device.events[event]?.event == before.event)
  // In one step, so that nothing is left between two versions.
  #expect(await device.saves == 2)
}

/// The organizer takes back a name that the calendar got without a record of it.
@Test(.hangLimit) @MainActor
func aChangeKnowsEveryVersionThatWasTried() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  let renamed = try await mail.open(
    revised(invitation, sequence: 3).replacing("SUMMARY:Project review", with: "SUMMARY:Retro"))
  await device.set(.off)
  _ = try await calendar.place(of: mail.open(revised(invitation)))
  _ = try await calendar.place(of: renamed)
  await device.set(.on)
  await store.saved.refuse(after: 1)
  await store.fail(after: 2)
  _ = try? await calendar.place(of: renamed)
  #expect(await device.events[event]?.event.title == "Retro")

  let relaunched = InvitationCalendar(device, store: store)
  let last = try await mail.open(revised(invitation, sequence: 4))
  await device.set(.off)
  _ = try await relaunched.place(of: last)
  await device.set(.on)
  _ = try await relaunched.place(of: last)
  #expect(await device.events[event]?.event.title == "Project review")
}

/// The mailbox is removed between the two changes that wait for access.
@Test(.hangLimit) @MainActor
func aWaitingChangeOfAMeetingOutlivesThatOfItsSeries() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let second = before.event.start.at + 168 * hour
  let meeting = try await mail.open(movedMeeting.replacing("SEQUENCE:2", with: "SEQUENCE:3"))
  await device.set(.off)
  _ = try await calendar.place(
    of: mail.open(
      weekly.replacing("DURATION:PT1H", with: "DURATION:PT2H")
        .replacing("SEQUENCE:1", with: "SEQUENCE:2")))
  _ = try await calendar.place(of: meeting)
  await device.set(.on)
  await store.fail(after: 2)
  await #expect(throws: MailboxFailure.invalidated) { try await calendar.place(of: meeting) }
  #expect(await device.saves == 1)
  #expect(await device.meetings[event] == nil)

  _ = try await calendar.place(of: meeting)
  #expect(await device.events[event]?.event.end?.at == before.event.start.at + 2 * hour)
  #expect(await device.meetings[event]?.mapValues(\.start.at) == [second: second + 3 * hour])
}

/// The meetings of a series that only gets longer are the same ones.
@Test(.hangLimit) @MainActor
func aLongerSeriesKeepsTheMeetingThatMoved() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let second = before.event.start.at + 168 * hour
  _ = try await calendar.place(of: mail.open(movedMeeting))
  _ = try await calendar.place(
    of: mail.open(
      weekly.replacing("COUNT=3", with: "COUNT=4").replacing("SEQUENCE:1", with: "SEQUENCE:3")))
  #expect(await device.events[event]?.event.starts?.count == 4)
  // Sent before the series got longer, with the number of the change that was made.
  guard case .update(.older) = try await calendar.place(of: mail.open(cancelled(movedMeeting)))
  else {
    Issue.record("The earlier cancellation was not told apart")
    return
  }
  #expect(await device.meetings[event]?.mapValues(\.start.at) == [second: second + 3 * hour])
  let back = movedMeeting.replacing("T150000", with: "T120000")
    .replacing("SEQUENCE:2", with: "SEQUENCE:4")
  _ = try await calendar.place(of: mail.open(back))
  #expect(await device.meetings[event]?.mapValues(\.start.at) == [second: second])
}

/// Both changes have left the Inbox by the time the calendar account is turned on again.
@Test(.hangLimit) @MainActor
func aChangeOfAMeetingWaitsForItsSeriesAndTheAccount() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let original = try await mail.open(weekly)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await device.lose(event)
  for change in [
    revised(weekly, to: "20261104T120000"),
    movedMeeting.replacing("20261110", with: "20261111").replacing(
      "SEQUENCE:2", with: "SEQUENCE:3"),
  ] {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: mail.open(change))
    }
  }
  await device.find(event)
  _ = try await calendar.place(of: original)
  let second = before.event.start.at + 192 * hour
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 24 * hour)
  #expect(await device.meetings[event]?.mapValues(\.start.at) == [second: second + 3 * hour])
}

/// The organizer extends a series to a meeting that the person added on its own, and maybe deleted.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aLongerSeriesLeavesOutTheMeetingThatWasAddedAlone(deleted: Bool) async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let third = movedMeeting.replacing("20261110", with: "20261117")
    .replacing("SEQUENCE:2", with: "SEQUENCE:1")
  _ = try await calendar.add(mail.open(third), titled: "Project review", to: "work")
  let alone = try #require(await device.events.keys.first)
  _ = try await calendar.add(
    mail.open(weekly.replacing("COUNT=3", with: "COUNT=2")), titled: "Project review", to: "home")
  let (event, before) = try #require(await device.events.first { $0.key != alone })
  if deleted {
    try await device.remove(alone)
    _ = try await calendar.place(of: mail.open(third))
  }
  _ = try await calendar.place(
    of: mail.open(weekly.replacing("SEQUENCE:1", with: "SEQUENCE:2")))
  let now = try #require(await device.events[event]?.event)
  #expect(now.starts?.count == 3 && now.skipped == [before.event.start.at + 336 * hour])
}

/// The person deletes an event after the organizer's change was made.
@Test(.hangLimit) @MainActor
func aChangedEventThatWasDeletedIsNotAddedAgain() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let changed = try await mail.open(revised(invitation))
  _ = try await calendar.place(of: changed)
  try await device.remove(event)
  guard case .update(.deleted(let was)) = try await calendar.place(of: changed) else {
    Issue.record("The card does not tell that the event was deleted")
    return
  }
  #expect(was?.start.at == before.event.start.at + 27 * hour)
  #expect(await device.events.isEmpty)
}

/// The cancellation has left the Inbox by the time the calendar account is turned on again.
@Test(.hangLimit) @MainActor
func aCancellationWaitsForTheCalendarAccount() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  let original = try await mail.open(invitation)
  _ = try await calendar.add(original, titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  await device.lose(event)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.place(of: mail.open(cancelled(invitation)))
  }
  await device.find(event)
  #expect(try await calendar.place(of: original) == .cancelled)
  #expect(await device.events.isEmpty)
}

/// Nothing tells two versions apart that have one number and time stamp, or two time stamps.
@Test(.hangLimit) @MainActor
func aVersionThatCannotBeToldApartChangesNothing() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let changed = revised(invitation)
  _ = try await calendar.place(of: mail.open(changed))
  for refused in [
    revised(invitation, to: "20261105T120000"),
    stamped(stamped(changed, 1), 2),
    stamped(stamped(cancelled(invitation, sequence: 3), 1), 2),
  ] {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: mail.open(refused))
    }
  }
  // A copy of the change that looks like junk or comes from someone else tells of no change.
  for (sender, junk) in [("pat@example.org", true), ("sam@example.org", false)] {
    guard
      case .added = try await calendar.place(of: mail.open(changed, from: sender, junk: junk))
    else {
      Issue.record("The copy told of a change")
      return
    }
  }
  #expect(await device.saves == 1)
}

@Test(.hangLimit, arguments: [(1, 3), (4, 1)]) @MainActor
func aMeetingSentAgainUnchangedKeepsOutItsEarlierVersions(series: Int, meeting: Int) async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(
    mail.open(stamped(weekly, series)), titled: "Project review", to: "work")
  let moved = movedMeeting.replacing("SEQUENCE:2", with: "SEQUENCE:1")
  let same = moved.replacing("T150000", with: "T120000")
  _ = try await calendar.place(of: mail.open(stamped(same, meeting)))
  // The series is also sent once more, after its meeting.
  for (again, earlier) in [(nil, 2), (6, 5)] as [(Int?, Int)] {
    if let again { _ = try await calendar.place(of: mail.open(stamped(weekly, again))) }
    guard
      case .update(.older) = try await calendar.place(of: mail.open(stamped(moved, earlier)))
    else {
      Issue.record("The earlier version was not told apart")
      return
    }
  }
  #expect(await device.saves == 0)
}

/// One calendar account is turned off when the organizer cancels the series.
@Test(.hangLimit) @MainActor
func aCancellationWaitsForEachMeetingThatWasAddedAlone() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(movedMeeting), titled: "Project review", to: "work")
  let first = try #require(await device.events.keys.first)
  let third = movedMeeting.replacing("20261110", with: "20261117")
  _ = try await calendar.add(mail.open(third), titled: "Project review", to: "shared")
  let second = try #require(await device.events.keys.first { $0 != first })
  await device.lose(second)
  _ = try await calendar.place(of: mail.open(cancelled(weekly, sequence: 3)))
  #expect(await device.events.map(\.key) == [second])
  await device.find(second)
  #expect(try await calendar.place(of: mail.open(third)) == .cancelled)
  #expect(await device.events.isEmpty)
}

/// The meetings of a series have other names once it has moved.
@Test(.hangLimit) @MainActor
func aWaitingChangeOfASeriesIsMadeBeforeThatOfItsMeeting() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await device.setWritable(false)
  _ = try await calendar.place(of: mail.open(revised(weekly, to: "20261104T120000")))
  let meeting = try await mail.open(
    movedMeeting.replacing("20261110", with: "20261111")
      .replacing("SEQUENCE:2", with: "SEQUENCE:3"))
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.place(of: meeting)
  }
  await device.setWritable(true)
  _ = try await calendar.place(of: meeting)
  let second = before.event.start.at + 192 * hour
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 24 * hour)
  #expect(await device.meetings[event]?.mapValues(\.start.at) == [second: second + 3 * hour])
}

/// Catching up opens no message and asks only for what organizers of added events sent.
@Test(.hangLimit) @MainActor
func catchingUpAppliesOnlyTheLastVersion() async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  func receive() async throws {
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
  }
  await letters.receive(revised(invitation), day: 2, from: "sam@example.org")
  try await receive()
  let opened = await letters.bodiesRead
  await calendar.catchUp(worker, offline: false)
  // Nothing was added, so no invitation is looked for.
  #expect(await letters.bodiesRead == opened)
  #expect(await device.saves == 0)

  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let before = try #require(await device.events.first?.value.event)
  await letters.receive(revised(invitation, sequence: 3), day: 4, from: "pat@example.org")
  await letters.receive(
    revised(invitation, to: "20261105T120000"), day: 3, from: "pat@example.org")
  let ambiguous = movedMeeting.replacing("DURATION:PT1H", with: "DURATION:PT1H\nRRULE:FREQ=WEEKLY")
  await letters.receive(
    ambiguous.replacing("SEQUENCE:2", with: "SEQUENCE:9"), day: 5, from: "pat@example.org")
  try await receive()
  let waiting = await letters.bodiesRead
  await calendar.catchUp(worker, offline: true)
  #expect(await !letters.bodiesRead.dropFirst(waiting.count).contains("m2"))
  let now = try #require(await device.events.first?.value.event)
  #expect(now.start.at == before.start.at + 27 * hour)
  #expect(await device.saves == 1)

  // Neither the next synchronization nor the next start applies it again.
  let read = await letters.bodiesRead.count
  await calendar.catchUp(worker, offline: false)
  #expect(await letters.bodiesRead.count == read)
  await InvitationCalendar(device, store: store).catchUp(worker, offline: false)
  #expect(await device.saves == 1)
  #expect(await device.events.count == 1)
  let latest = try await OpenedInvitations().open(revised(invitation, sequence: 3))
  guard
    case .update(.moved(_, was: before, offline: true)) = try await calendar.place(of: latest)
  else {
    Issue.record("The card does not tell what was applied")
    return
  }
}

/// The calendar keeps its time until the organizer sends a version that is the last one.
@Test(
  .hangLimit,
  arguments: [
    revised(invitation, to: "20261105T120000"),
    revised(invitation).replacing("SUMMARY:Project review", with: "SUMMARY:Retro"),
    cancelled(invitation),
  ]) @MainActor
func catchingUpAppliesNoneOfTwoVersionsThatNothingTellsApart(other: String) async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  func receive(_ calendar: String, day: Int) async throws {
    await letters.receive(stamped(calendar, 1), day: day, from: "pat@example.org")
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
  }
  // The first one waits already when the other one arrives.
  await device.setWritable(false)
  try await receive(revised(invitation), day: 2)
  await calendar.catchUp(worker, offline: false)
  try await receive(other, day: 3)
  await calendar.catchUp(worker, offline: false)
  await device.setWritable(true)
  for _ in 0..<2 { await calendar.catchUp(worker, offline: false) }
  #expect(await device.saves == 0)
  try await receive(revised(invitation, sequence: 3), day: 4)
  await calendar.catchUp(worker, offline: false)
  #expect(await device.saves == 1)
}

/// A cancellation waits when a change that contradicts it and a newer one arrive together.
@Test(.hangLimit) @MainActor
func catchingUpMakesNoCancellationThatAnEarlierVersionContradicts() async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await device.setWritable(false)
  for (day, changes) in [
    [cancelled(invitation)], [revised(invitation), revised(invitation, sequence: 3)],
  ]
  .enumerated() {
    for (index, change) in changes.enumerated() {
      await letters.receive(
        stamped(change, 1), day: 2 + day + index, from: "pat@example.org")
    }
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
    if day == 1 { await device.setWritable(true) }
    await calendar.catchUp(worker, offline: false)
  }
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 27 * hour)
}

/// Opening a cancellation again does not decide between it and the change that contradicts it.
@Test(.hangLimit) @MainActor
func aContradictedCancellationIsNotMadeWhenItIsOpenedAgain() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let cancellation = try await mail.open(stamped(cancelled(invitation), 1))
  await device.setWritable(false)
  _ = try await calendar.place(of: cancellation)
  _ = try? await calendar.place(of: mail.open(stamped(revised(invitation), 1)))
  await device.setWritable(true)
  await #expect(throws: DeviceCalendarFailure.unknownPlace) {
    try await calendar.place(of: cancellation)
  }
  #expect(await device.events.count == 1)
  await device.set(.off)
  #expect(try await calendar.place(of: cancellation) == .cancelled)
}

/// The app saw both versions before the person opens one of them.
@Test(
  .hangLimit,
  arguments: [
    [cancelled(invitation), revised(invitation)], [cancelled(invitation, sequence: 1), invitation],
  ]) @MainActor
func openingOneOfTwoVersionsThatArrivedTogetherMakesNeither(sent: [String]) async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let versions = sent.map { stamped($0, 1) }
  for (index, version) in versions.enumerated() {
    await letters.receive(version, day: 2 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  await calendar.catchUp(worker, offline: false)
  let mail = OpenedInvitations()
  for version in versions {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: mail.open(version))
    }
  }
  #expect(await device.saves == 0)
  _ = try await calendar.place(of: mail.open(revised(invitation, sequence: 3)))
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 27 * hour)
}

/// The organizer's last version has the title that was added, and only another one was never made.
@Test(.hangLimit, arguments: ["Retro", "Mine"], [false, true]) @MainActor
func aTitleThatWasNeverMadeDoesNotReplaceTheOneOfThePerson(
  sent: String, readOnly: Bool
) async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await device.edit(
    event,
    to: DeviceEvent(
      title: "Mine", location: before.event.location, start: before.event.start,
      end: before.event.end, timeZone: before.event.timeZone))
  if readOnly { await device.setWritable(false) } else { await device.set(.off) }
  for title in [sent, "Planning"] {
    _ = try? await calendar.place(
      of: mail.open(
        stamped(revised(invitation), 1)
          .replacing("SUMMARY:Project review", with: "SUMMARY:\(title)")))
  }
  await device.set(.on)
  await device.setWritable(true)
  _ = try await calendar.place(of: mail.open(revised(invitation, sequence: 3)))
  let now = try #require(await device.events[event]?.event)
  #expect(now.title == "Mine")
  #expect(now.start.at == before.event.start.at + 27 * hour)
}

/// The message that could not be read can have the last version, also once it is not asked for anymore.
@Test(.hangLimit, arguments: [1, 5]) @MainActor
func catchingUpWaitsForAMessageThatCouldNotBeRead(times: Int) async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await letters.receive(cancelled(invitation), day: 2, from: "pat@example.org")
  await letters.receive(revised(invitation, sequence: 3), day: 3, from: "pat@example.org")
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  await letters.setAvailable(false, day: 3)
  for _ in 0..<times { await calendar.catchUp(worker, offline: false) }
  #expect(await device.events[event]?.event == before.event)
  await letters.setAvailable(true, day: 3)
  let later = times == 1 ? calendar : InvitationCalendar(device, store: store)
  await later.catchUp(worker, offline: false)
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 27 * hour)
}

/// Both versions are still looked at once the other message can be read.
@Test(.hangLimit) @MainActor
func aContradictionOutlivesAMessageThatCouldNotBeRead() async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  _ = try await InvitationCalendar(device, store: store)
    .add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let sent = [stamped(revised(invitation), 1), stamped(cancelled(invitation), 1), invitation]
  for (index, version) in sent.enumerated() {
    await letters.receive(version, day: 2 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  for available in [false, true] {
    await letters.setAvailable(available, day: 4)
    await InvitationCalendar(device, store: store).catchUp(worker, offline: false)
  }
  #expect(await device.events[event]?.event == before.event)
}

/// A later message of the organizer that could not be read can contradict the change that waits.
@Test(.hangLimit) @MainActor
func aWaitingChangeIsNotMadeBeforeEveryMessageIsRead() async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  for (index, version) in [cancelled(invitation), revised(invitation)].enumerated() {
    await letters.receive(stamped(version, 1), day: 2 + index, from: "pat@example.org")
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
    await device.setWritable(index == 1)
    await letters.setAvailable(false, day: 3)
    await calendar.catchUp(worker, offline: false)
  }
  await letters.setAvailable(true, day: 3)
  await calendar.catchUp(worker, offline: false)
  #expect(await device.events[event]?.event == before.event)
}

/// The mailbox beside it has the event too, or another event of the organizer after a relaunch.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anotherMailboxDoesNotMakeAChangeBeforeEveryMessageIsRead(shared: Bool) async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  let (beside, _, _, watching) = try await openInvitation(
    shared ? invitation : invitation.replacing("UID:event-1", with: "UID:event-2"), in: .microsoft)
  defer { for task in [observing, watching] { task.cancel() } }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  if shared {
    _ = try await calendar.place(of: beside)
  } else {
    _ = try await calendar.add(beside, titled: "Project review", to: "work")
  }
  await device.setWritable(false)
  for (index, version) in [cancelled(invitation), revised(invitation)].enumerated() {
    await letters.receive(stamped(version, 1), day: 2 + index, from: "pat@example.org")
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
    await letters.setAvailable(false, day: 3)
    await calendar.catchUp(worker, offline: false)
  }
  await device.setWritable(true)
  let later = shared ? calendar : InvitationCalendar(device, store: store)
  await later.catchUp(try #require(beside.context).worker, offline: false)
  #expect(await device.events[event]?.event == before.event)
}

/// The mailbox beside it has another meeting of the series, or one while this one has the series.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func anUpdateInAnotherMailboxMakesNoChangeThatWaits(series: Bool) async throws {
  let (beside, _, letters, observing) = try await openInvitation(
    meeting("20261117T120000"), in: .microsoft)
  defer { observing.cancel() }
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(beside, titled: "Project review", to: "work")
  let other = try #require(await device.events.keys.first)
  let added = series ? weekly : meeting("20261110T120000")
  _ = try await calendar.add(mail.open(added), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first { $0.key != other })
  await device.setWritable(false)
  let change =
    series
    ? weekly.replacing("SEQUENCE:1", with: "SEQUENCE:2")
      .replacing("SUMMARY:Project review", with: "SUMMARY:Retro") : cancelled(added)
  _ = try await calendar.place(of: mail.open(change))
  await device.setWritable(true)
  let worker = try #require(beside.context).worker
  await letters.receive(
    meeting("20261117T120000").replacing("SEQUENCE:1", with: "SEQUENCE:3")
      .replacing("SUMMARY:Project review", with: "SUMMARY:Planning"), from: "pat@example.org")
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  await InvitationCalendar(device, store: store).catchUp(worker, offline: false)
  #expect(await device.events[event]?.event == before.event)
  #expect(await device.events[other]?.event.title == "Planning")
}

/// The app read both versions, maybe also a later one, and only another message is missing.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func openingOneOfTwoVersionsMakesNeitherWhileAnotherCouldNotBeRead(later: Bool) async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let versions = [stamped(cancelled(invitation), 1), stamped(revised(invitation), 1)]
  let others = [invitation] + (later ? [revised(invitation, sequence: 3)] : [])
  for (index, version) in (versions + others).enumerated() {
    await letters.receive(version, day: 2 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  await letters.setAvailable(false, day: 4)
  await calendar.catchUp(worker, offline: false)
  let mail = OpenedInvitations()
  for version in versions {
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: mail.open(version))
    }
  }
  #expect(await device.saves == 0)
}

/// One mailbox recorded that the change is about to be saved, and the one beside it could not. That
/// one leaves the Mail Profile.
@Test(.hangLimit) @MainActor
func aTitleThatOnlyOneMailboxRecordedDoesNotReplaceTheOneOfThePerson() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  _ = try await calendar.place(of: mail.open(invitation, in: .microsoft))
  let (event, before) = try #require(await device.events.first)
  await device.edit(
    event,
    to: DeviceEvent(
      title: "Mine", location: before.event.location, start: before.event.start,
      end: before.event.end, timeZone: before.event.timeZone))
  let renamed = try await mail.open(
    revised(invitation).replacing("SUMMARY:Project review", with: "SUMMARY:Mine"))
  await device.set(.off)
  _ = try? await calendar.place(of: renamed)
  await device.set(.on)
  await store.saved.refuse(after: 1)
  await store.fail(after: 2)
  _ = try? await calendar.place(of: renamed)
  #expect(await device.saves == 0)
  let scope = try #require(renamed.context).scope
  let held = try await store.invitationEvents(beside: scope)
    .filter { $0.value.document?.contains(#""held""#) == true }.keys
  #expect(held.count == 1)
  let left = try #require(held.first)
  await store.move(left)
  let last = try await mail.open(
    revised(invitation, sequence: 3), in: left == "gmail" ? .microsoft : .gmail)
  await device.set(.off)
  _ = try? await calendar.place(of: last)
  await device.set(.on)
  _ = try await calendar.place(of: last)
  let now = try #require(await device.events[event]?.event)
  #expect(now.title == "Mine")
  #expect(now.start.at == before.event.start.at + 27 * hour)
}

/// Opening the earlier message of a meeting again does not make it as new as its series.
@Test(.hangLimit) @MainActor
func aMeetingIsCancelledWithItsSeriesAfterItsEarlierChangeIsOpenedAgain() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let moved = stamped(movedMeeting, 1)
  let longer = stamped(
    weekly.replacing("SEQUENCE:1", with: "SEQUENCE:2").replacing("COUNT=3", with: "COUNT=4"), 3)
  for version in [moved, longer, moved] { _ = try await calendar.place(of: mail.open(version)) }
  #expect(await device.saves == 2)
  _ = try await calendar.place(of: mail.open(stamped(cancelled(movedMeeting), 3)))
  #expect(
    await device.events[event]?.event.skipped == [before.event.start.at + 168 * hour])
}

/// The organizer sent the meeting before its series, and cancels it in the version of the series.
@Test(.hangLimit) @MainActor
func aMeetingIsCancelledWithItsSeriesAfterAnEarlierCopyIsOpened() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(stamped(weekly, 4)), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let second = meeting("20261110T120000")
  _ = try await calendar.place(of: mail.open(stamped(second, 1)))
  #expect(await device.saves == 0)
  _ = try await calendar.place(of: mail.open(stamped(cancelled(second, sequence: 1), 4)))
  #expect(
    await device.events[event]?.event.skipped == [before.event.start.at + 168 * hour])
}

/// Its record does not tell what the card shows, but the cancellation must not be lost.
@Test(.hangLimit) @MainActor
func aCancellationWithoutAccessWaitsForAnEventOfAnOlderVersion() async throws {
  let (reader, _, _, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  _ = try await InvitationCalendar(device, store: ScenarioInvitationEvents())
    .add(reader, titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  let record =
    #"[{"uid":"event-1","organizer":"pat@example.org","sequence":1,"message":["m"],"event":{"local":"\#(event.local)","calendar":"work","account":""}}]"#
  let calendar = InvitationCalendar(
    device, store: ScenarioInvitationEvents(["gmail": (1, record)]))
  await device.set(.off)
  #expect(try await calendar.place(of: mail.open(cancelled(invitation))) == .cancelled)
  await device.set(.on)
  await calendar.catchUp(try #require(reader.context).worker, offline: false)
  #expect(await device.events.isEmpty)
}

/// Its record does not tell which meetings the series has. Two versions that nothing tells apart
/// change nothing, also when one of them is opened later.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aMeetingOfASeriesOfAnOlderVersionIsNotForgotten(contradicted: Bool) async throws {
  let (reader, _, letters, observing) = try await openInvitation(weekly)
  defer { observing.cancel() }
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  _ = try await InvitationCalendar(device, store: ScenarioInvitationEvents())
    .add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let record =
    #"[{"uid":"event-1","organizer":"pat@example.org","sequence":1,"message":["m"],"event":{"local":"\#(event.local)","calendar":"work","account":""}}]"#
  let calendar = InvitationCalendar(
    device, store: ScenarioInvitationEvents(["gmail": (1, record)]))
  let worker = try #require(reader.context).worker
  if contradicted {
    let other = movedMeeting.replacing("T150000", with: "T170000")
    for (index, version) in [movedMeeting, other].enumerated() {
      await letters.receive(version, day: 2 + index, from: "pat@example.org")
    }
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
    await calendar.catchUp(worker, offline: false)
    _ = try? await calendar.place(of: mail.open(movedMeeting))
    #expect(await device.saves == 0)
  } else {
    await device.set(.off)
    _ = try await calendar.place(of: mail.open(cancelled(movedMeeting)))
    await device.set(.on)
    await calendar.catchUp(worker, offline: false)
    #expect(
      await device.events[event]?.event.skipped == [before.event.start.at + 168 * hour])
  }
}

/// A copy tells when it was written, and nothing else is known of the event.
@Test(.hangLimit) @MainActor
func anEventOfAnOlderVersionFollowsALaterChangeOfItsVersion() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  _ = try await InvitationCalendar(device, store: ScenarioInvitationEvents())
    .add(mail.open(invitation), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let record =
    #"[{"uid":"event-1","organizer":"pat@example.org","sequence":1,"message":["m"],"event":{"local":"\#(event.local)","calendar":"work","account":""}}]"#
  let calendar = InvitationCalendar(
    device, store: ScenarioInvitationEvents(["gmail": (1, record)]))
  _ = try await calendar.place(of: mail.open(stamped(invitation, 2)))
  #expect(await device.saves == 0)
  let moved = invitation.replacing("20261103T120000", with: "20261103T150000")
  _ = try await calendar.place(of: mail.open(stamped(moved, 3)))
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 3 * hour)
}

/// A copy of the series tells when it was written, and nothing else is known of it.
@Test(.hangLimit) @MainActor
func aMeetingOlderThanItsSeriesOfAnOlderVersionChangesNothing() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  _ = try await InvitationCalendar(device, store: ScenarioInvitationEvents())
    .add(mail.open(weekly), titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  let record =
    #"[{"uid":"event-1","organizer":"pat@example.org","sequence":1,"message":["m"],"event":{"local":"\#(event.local)","calendar":"work","account":""}}]"#
  let calendar = InvitationCalendar(
    device, store: ScenarioInvitationEvents(["gmail": (1, record)]))
  _ = try await calendar.place(of: mail.open(stamped(weekly, 3)))
  let moved = movedMeeting.replacing("SEQUENCE:2", with: "SEQUENCE:1")
  _ = try await calendar.place(of: mail.open(stamped(moved, 2)))
  #expect(await device.saves == 0)
  // A later version that only makes the meeting longer counts, also against what came before it.
  let longer = meeting("20261110T120000").replacing("DURATION:PT1H", with: "DURATION:PT2H")
  _ = try await calendar.place(of: mail.open(stamped(longer, 5)))
  _ = try await calendar.place(of: mail.open(stamped(moved, 4)))
  let changed = try #require(await device.meetings[event]?.values.first)
  #expect(await device.saves == 1)
  #expect(changed.end?.at == changed.start.at + 2 * hour)
}

/// The organizer extends a series after two changes of one meeting that nothing tells apart.
@Test(.hangLimit) @MainActor
func aLaterSeriesLeavesAContradictedChangeOfItsMeetingUnmade() async throws {
  let (reader, _, letters, observing) = try await openInvitation(weekly)
  defer { observing.cancel() }
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  let versions = [movedMeeting, movedMeeting.replacing("T150000", with: "T170000")]
  for (index, version) in versions.enumerated() {
    await letters.receive(version, day: 2 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  let worker = try #require(reader.context).worker
  _ = try await worker.open(profile: "personal")
  await calendar.catchUp(worker, offline: false)
  let longer = weekly.replacing("COUNT=3", with: "COUNT=4")
    .replacing("SEQUENCE:1", with: "SEQUENCE:3")
  _ = try await calendar.place(of: mail.open(longer))
  for version in versions { _ = try? await calendar.place(of: mail.open(version)) }
  #expect(await device.saves == 1)
  #expect(await device.meetings[event]?.isEmpty != false)
}

/// Two changes of one meeting that nothing tells apart, also not from the series, which has a time
/// stamp.
@Test(.hangLimit) @MainActor
func aContradictedChangeWithoutATimeStampStaysUnmade() async throws {
  let (reader, _, letters, observing) = try await openInvitation(stamped(weekly, 1))
  defer { observing.cancel() }
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let moved = movedMeeting.replacing("SEQUENCE:2", with: "SEQUENCE:1")
  let versions = [moved, moved.replacing("T150000", with: "T170000")]
  for (index, version) in versions.enumerated() {
    await letters.receive(version, day: 2 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  let worker = try #require(reader.context).worker
  _ = try await worker.open(profile: "personal")
  await calendar.catchUp(worker, offline: false)
  for version in versions { _ = try? await calendar.place(of: mail.open(version)) }
  #expect(await device.saves == 0)
  _ = try await calendar.place(
    of: mail.open(moved.replacing("SEQUENCE:1", with: "SEQUENCE:2")))
  #expect(await device.saves == 1)
}

/// Two changes of a meeting that only comes with a longer series of the same version.
@Test(.hangLimit) @MainActor
func aContradictedChangeOfAMeetingThatItsSeriesAddsStaysUnmade() async throws {
  let (reader, _, letters, observing) = try await openInvitation(stamped(weekly, 1))
  defer { observing.cancel() }
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let moved = movedMeeting.replacing("20261110", with: "20261124")
  let moves = [moved, moved.replacing("T150000", with: "T170000")]
  let longer = stamped(
    weekly.replacing("SEQUENCE:1", with: "SEQUENCE:2").replacing("COUNT=3", with: "COUNT=4"), 2)
  for (index, version) in (moves + [longer]).enumerated() {
    await letters.receive(version, day: 2 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  let worker = try #require(reader.context).worker
  _ = try await worker.open(profile: "personal")
  await calendar.catchUp(worker, offline: false)
  let (event, now) = try #require(await device.events.first)
  #expect(now.event.starts?.count == 4)
  for version in moves { _ = try? await calendar.place(of: mail.open(version)) }
  #expect(await device.meetings[event]?.isEmpty != false)
}

/// Each meeting that was added alone has its own version, which can be newer than the cancellation.
@Test(.hangLimit) @MainActor
func aSeriesIsCancelledOnlyForTheMeetingsThatAreOlder() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(
    mail.open(meeting("20261110T120000")), titled: "Project review", to: "work")
  let first = try #require(await device.events.keys.first)
  let third = meeting("20261117T120000").replacing("SEQUENCE:1", with: "SEQUENCE:3")
  _ = try await calendar.add(mail.open(third), titled: "Project review", to: "work")
  for _ in 0..<2 {
    guard case .update(.removed) = try await calendar.place(of: mail.open(cancelled(weekly)))
    else {
      Issue.record("The card does not say that the meeting was removed")
      return
    }
    #expect(await device.events.count == 1)
    #expect(await device.events[first] == nil)
  }
}

/// The calendar did not save the shorter series, and the person deletes its last meeting before the
/// next try.
@Test(.hangLimit) @MainActor
func aMeetingDeletedBeforeTheNextTryStaysDeleted() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let shorter = weekly.replacing("COUNT=3", with: "COUNT=2")
    .replacing("SEQUENCE:1", with: "SEQUENCE:2")
  await device.refuseNext()
  _ = try await calendar.place(of: mail.open(shorter))
  #expect(await device.events[event]?.event.starts?.count == 3)
  let third = before.event.start.at + 336 * hour
  await device.delete(third, of: event)
  _ = try await calendar.place(of: mail.open(shorter))
  _ = try await calendar.place(of: mail.open(weekly.replacing("SEQUENCE:1", with: "SEQUENCE:3")))
  let now = try #require(await device.events[event]?.event)
  #expect(now.starts?.count == 3 && now.skipped == [third])
}

/// The person deletes the last meeting of a series, which the organizer then leaves out and brings
/// back, maybe at another time.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aDeletedMeetingStaysDeletedOnceItsSeriesIsLongerAgain(moved: Bool) async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let third = before.event.start.at + 336 * hour
  await device.delete(third, of: event)
  let shorter = weekly.replacing("COUNT=3", with: "COUNT=2")
  _ = try await calendar.place(of: mail.open(shorter.replacing("SEQUENCE:1", with: "SEQUENCE:2")))
  #expect(await device.events[event]?.event.skipped == [])
  if moved {
    _ = try await calendar.place(
      of: mail.open(revised(shorter, sequence: 3, to: "20261104T120000")))
  }
  _ = try await calendar.place(
    of: mail.open(
      moved
        ? revised(weekly, sequence: 4, to: "20261104T120000")
        : weekly.replacing("SEQUENCE:1", with: "SEQUENCE:4")))
  let now = try #require(await device.events[event]?.event)
  #expect(now.starts?.count == 3 && now.skipped == [third + (moved ? 24 : 0) * hour])
}

/// The app ends between the calendar's change and its record. Nobody deleted the meeting that the
/// shorter series does not have.
@Test(.hangLimit) @MainActor
func aSeriesThatWasInterruptedGetsItsMeetingBack() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  let shorter = weekly.replacing("COUNT=3", with: "COUNT=2")
    .replacing("SEQUENCE:1", with: "SEQUENCE:2")
  await store.refuse(after: 2)
  _ = try? await calendar.place(of: mail.open(shorter))
  #expect(await device.events[event]?.event.starts?.count == 2)
  let next = InvitationCalendar(device, store: store)
  _ = try await next.place(of: mail.open(shorter))
  _ = try await next.place(of: mail.open(weekly.replacing("SEQUENCE:1", with: "SEQUENCE:3")))
  let now = try #require(await device.events[event]?.event)
  #expect(now.starts?.count == 3 && now.skipped.isEmpty)
}

/// An IMAP message keeps only the first address of its From header. Microsoft's list does not tell
/// of several ones outside the Inbox, but the message does.
@Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
func aMessageOfSeveralSendersChangesNoCalendar(opened: Bool, listed: Bool) async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  if opened {
    let mail = Letters(calendar: cancelled(invitation))
    if !listed { await mail.nameSeveralSenders() }
    let (update, _, _, watching) = try await openInvitation(mail, severalSenders: listed)
    defer { watching.cancel() }
    await #expect(throws: DeviceCalendarFailure.unknownPlace) {
      try await calendar.place(of: update)
    }
  } else {
    if !listed { await letters.nameSeveralSenders() }
    await letters.receive(
      cancelled(invitation), day: 3, from: "pat@example.org", severalSenders: listed)
    await letters.commitUnrelated()
    let worker = try #require(reader.context).worker
    _ = try await worker.open(profile: "personal")
    await calendar.catchUp(worker, offline: false)
  }
  #expect(await device.events.count == 1)
}

/// The copy can have left the Inbox once the calendar can be changed again.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aCopyKeepsOutAnEarlierCancellationWhileTheCalendarIsOff(account: Bool) async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(
    mail.open(stamped(invitation, 1)), titled: "Project review", to: "work")
  let event = try #require(await device.events.keys.first)
  if account { await device.lose(event) } else { await device.set(.off) }
  _ = try? await calendar.place(of: mail.open(stamped(invitation, 3)))
  if account { await device.find(event) } else { await device.set(.on) }
  _ = try await calendar.place(of: mail.open(stamped(cancelled(invitation, sequence: 1), 2)))
  #expect(await device.events[event] != nil)
}

/// The app could not record that it was about to save the first change, so it did not.
@Test(.hangLimit) @MainActor
func aTitleThatCouldNotBeRecordedDoesNotReplaceTheOneOfThePerson() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ProfileInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  await device.edit(
    event,
    to: DeviceEvent(
      title: "Mine", location: before.event.location, start: before.event.start,
      end: before.event.end, timeZone: before.event.timeZone))
  let renamed = try await mail.open(
    revised(invitation).replacing("SUMMARY:Project review", with: "SUMMARY:Mine"))
  let last = try await mail.open(revised(invitation, sequence: 3))
  await device.set(.off)
  _ = try? await calendar.place(of: renamed)
  await device.set(.on)
  await store.saved.refuse(after: 0)
  await store.fail(after: 2)
  _ = try? await calendar.place(of: renamed)
  #expect(await device.saves == 0)
  await device.set(.off)
  _ = try? await calendar.place(of: last)
  await device.set(.on)
  _ = try await calendar.place(of: last)
  let now = try #require(await device.events[event]?.event)
  #expect(now.title == "Mine")
  #expect(now.start.at == before.event.start.at + 27 * hour)
}

/// The organizer sends the series and the meeting that it loses as one version.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aMeetingIsCancelledInTheVersionThatChangesItsSeries(moved: Bool) async throws {
  let (reader, _, letters, observing) = try await openInvitation(weekly)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  if moved {
    await letters.receive(movedMeeting, day: 2, from: "pat@example.org")
    await letters.commitUnrelated()
    _ = try await worker.open(profile: "personal")
    await calendar.catchUp(worker, offline: false)
    #expect(await device.saves == 1)
  }
  let renamed = weekly.replacing("SEQUENCE:1", with: "SEQUENCE:3")
    .replacing("SUMMARY:Project review", with: "SUMMARY:Retro")
  for (index, change) in [
    renamed, cancelled(movedMeeting).replacing("SEQUENCE:2", with: "SEQUENCE:3"),
  ].enumerated() {
    await letters.receive(stamped(change, 1), day: 3 + index, from: "pat@example.org")
  }
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  for _ in 0..<2 { await calendar.catchUp(worker, offline: false) }
  let now = try #require(await device.events[event]?.event)
  #expect(now.title == "Retro")
  #expect(now.skipped == [before.event.start.at + 168 * hour])
  #expect(await device.saves == (moved ? 3 : 2))
}

/// A copy of a waiting change that was written earlier does not let an older cancellation pass.
@Test(.hangLimit) @MainActor
func aWaitingChangeKeepsItsTimeWhenAnEarlierCopyIsOpened() async throws {
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(invitation), titled: "Project review", to: "work")
  let (event, before) = try #require(await device.events.first)
  let changed = try await mail.open(stamped(revised(invitation), 3))
  await device.set(.off)
  for version in [
    changed, try await mail.open(stamped(revised(invitation), 1)),
    try await mail.open(stamped(cancelled(invitation), 2)),
  ] {
    _ = try await calendar.place(of: version)
  }
  await device.set(.on)
  _ = try await calendar.place(of: changed)
  #expect(await device.events[event]?.event.start.at == before.event.start.at + 27 * hour)
}

/// Without access the change waits for a later synchronization, also once its message is archived.
@Test(.hangLimit) @MainActor
func catchingUpTriesAgainWhatFailed() async throws {
  let (reader, _, letters, observing) = try await openInvitation(invitation)
  defer { observing.cancel() }
  let worker = try #require(reader.context).worker
  let device = ScenarioDeviceCalendars(.allowed)
  let store = ScenarioInvitationEvents()
  let calendar = InvitationCalendar(device, store: store)
  _ = try await calendar.add(reader, titled: "Project review", to: "work")
  // Without a time stamp, a cancellation ends what was sent with its number.
  await letters.receive(cancelled(invitation), day: 2, from: "pat@example.org")
  await letters.receive(
    revised(invitation).replacing("UID:event-1", with: "UID:event-1\nDTSTAMP:20261001T101000Z"),
    day: 3, from: "pat@example.org")
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  await device.set(.off)
  await calendar.catchUp(worker, offline: false)
  await device.set(.on)
  await device.setWritable(false)
  await calendar.catchUp(worker, offline: false)
  #expect(await device.events.count == 1)
  try await letters.archive()
  await letters.commitUnrelated()
  _ = try await worker.open(profile: "personal")
  await device.setWritable(true)
  await InvitationCalendar(device, store: store).catchUp(worker, offline: false)
  #expect(await device.events.isEmpty)
}

@Test(.hangLimit) @MainActor
func theCardTellsWhatBecameOfAChange() async throws {
  let catalog = shippedCatalog()
  let mail = OpenedInvitations()
  let device = ScenarioDeviceCalendars(.allowed)
  let calendar = InvitationCalendar(device, store: ScenarioInvitationEvents())
  _ = try await calendar.add(mail.open(weekly), titled: "Project review", to: "work")
  func notice(_ reader: MessageReader, _ scene: MobileScene) async throws -> InvitationNotice? {
    let addition = InvitationAddition { _ in }
    await addition.refresh(reader, in: calendar, for: scene)
    return addition.notice(
      for: try #require(reader.invitation), mailbox: "from@example.org", catalog: catalog)
  }
  let (moved, scene, _, observing) = try await openInvitation(movedMeeting)
  defer { observing.cancel() }
  #expect(
    try await notice(moved, scene)
      == .init(
        "calendar", .accent, "One meeting moved in your Work calendar",
        "The rest of the series is unchanged."))
  let (gone, other, _, watching) = try await openInvitation(cancelled(weekly, sequence: 3))
  defer { watching.cancel() }
  #expect(
    try await notice(gone, other)
      == .init(
        "minus.circle", .quiet, "Removed from your Work calendar",
        "Unwired applied Pat’s cancellation."))
}
