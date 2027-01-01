import Foundation
import ImageIO
import MailContent
import MailDomain
@testable import MailEngine
@testable import MailPresentation
import Testing
import UniformTypeIdentifiers

private let scope = MailboxScope(
  account: "account", connection: "one", epoch: "epoch", generation: "current", profile: "default")
private let id = IMAPMessageID(scope: scope, folder: "INBOX", uidValidity: 7, uid: 11)
let png =
  "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg=="

// Files whose name cannot be read, or only in part. The text in one must never become the body.
private let unreadableNames = [
  (type: "", disposition: "inline; filename=", name: "attachment"),
  (type: "", disposition: "inline; filename*=", name: "attachment"),
  (type: "", disposition: "inline; filename", name: "attachment"),
  (type: "", disposition: "inline; filename (name) =", name: "attachment"),
  (type: "", disposition: "inline; (file) filename=My File.pdf", name: "My File.pdf"),
  (type: "", disposition: #"inline; size="1; filename=plan.pdf"#, name: "plan.pdf"),
  (type: "", disposition: "inline; size=(1; filename=plan.pdf", name: "plan.pdf"),
  (type: "; name=", disposition: "inline", name: "attachment"),
  (type: "; filename=My File.txt", disposition: "inline", name: "My File.txt"),
  (type: "", disposition: "inline; name=My File.txt", name: "My File.txt"),
  (type: "; filename=plan.txt; size=", disposition: "inline", name: "plan.txt"),
  (type: "", disposition: "inline; name=plan.txt; size=", name: "plan.txt"),
]

private func mime(_ text: String) throws -> MIMEMessage {
  try MIMEMessage(MIMEInput(message: id, bytes: Data(text.utf8)))
}

@Test(arguments: ["interrupted", "unauthorized"])
func gmailSelectsOnlySanitizedInlineImages(failure: String) async throws {
  let store = Gmail(count: 1)
  try await store.worker().refresh()
  // An inbox that closes saves its previews, and a body that is read meanwhile is then not saved.
  var inboxes = [MailboxWorker.Inbox]()
  func open(offline: Bool) async throws -> ReaderBody.Rich {
    await store.useCache(offline)
    let worker = await store.worker()
    let inbox = try await worker.open(profile: "personal")
    inboxes.append(inbox)
    var snapshots = inbox.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first)
    return try #require(try await worker.reader(row, in: inbox).rich)
  }
  let html = Data(
    """
    <p>Hi</p><img src="cid:local"><img hidden src="cid:hidden"><img src="https://blocked.invalid/tracker">
    """.utf8)
  let size = try #require(Data(base64Encoded: png)).count
  let message = """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/related","parts":[
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
      {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<local>"}],
       "body":{"size":\(size),"data":"\(png)"}},
      {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<hidden>"}],
       "body":{"size":\(size),"attachmentId":"hidden"}},
      {"mimeType":"message/rfc822","parts":[{"mimeType":"text/plain","body":{"size":7,"attachmentId":"inner"}}]}
    ]}}
    """
  await store.supplyMessage(
    message.replacing(#""data":"\#(png)""#, with: #""attachmentId":"\#(failure)""#))
  for offline in [false, true] {
    let rich = try await open(offline: offline)
    #expect(rich.inlineImages.isEmpty && rich.document.contains("Hi"))
  }
  #expect(await store.bodyRequests == 2)
  await store.supplyMessage(message)
  for offline in [false, true] {
    let rich = try await open(offline: offline)
    #expect(
      rich.inlineImages.count == 1 && rich.remoteImages == ["https://blocked.invalid/tracker"])
    #expect(!rich.document.contains("blocked.invalid"))
  }
  #expect(await store.bodyRequests == 3)
}

@Test(arguments: ["limited", "unauthorized"])
func gmailStopsOptionalReadsAndKeepsText(failure: String) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let html = Data(#"<p>Hi</p><img src="cid:local">"#.utf8)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
      {"mimeType":"text/plain","filename":"attached.txt","body":{"attachmentId":"file","size":20}},
      {"mimeType":"text/calendar","body":{"size":12,"attachmentId":"\(failure)"}},
      {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<local>"}],
       "body":{"size":42,"attachmentId":"must-not-fetch"}}
    ]}}
    """)
  let live = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(live.body.plainText == "Hi" && live.attachmentFailure == .unavailable)
  // Only the invitation is missing, so the files are known.
  #expect(live.attachmentListFailure == nil && live.attachments.map(\.name) == ["attached.txt"])
  if failure == "limited" {
    await #expect(throws: MailboxFailure.gmailLimit(until: nil)) { try await worker.backfillStep() }
  }
  // The React Native apps share this copy. They read a message without this list again.
  let copy = try #require(await store.savedBodies["1"])
  let fields = try #require(
    JSONSerialization.jsonObject(with: Data(copy.utf8)) as? [String: Any])
  #expect(fields["headers"] != nil && fields["attachments"] == nil)
  await store.useCache(true)
  let saved = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(saved.body.plainText == "Hi" && saved.attachmentFailure == .unavailable)
  #expect(saved.attachmentListFailure == nil && !saved.attachmentInventoryComplete)
  #expect(await store.bodyRequests == 2)
}

@Test(.hangLimit) func gmailKeepsTheTextOfARefusedLayout() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let cells = String(repeating: "<tr><td colspan=1000>Total</tr>", count: 600)
  let html = Data("<div style=width:600px><table>\(cells)</table></div>".utf8)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}}}
    """)
  for offline in [false, true] {
    await store.useCache(offline)
    let body = try await worker.reader(row, in: inbox)
    #expect(body.rich == nil && body.plainText.hasPrefix("Total\nTotal"))
  }
}

@Test func gmailMissingAttachmentBodyKeepsTextAndBlocksForwardUntilRetry() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let message = """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"aGk"}},
      {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}},
      {"mimeType":"text/calendar","filename":"invite.ics"}
    ]}}
    """
  await store.supplyMessage(message)
  for offline in [false, true] {
    await store.useCache(offline)
    let reader = try await worker.presentation(row, in: inbox) { Transfer() }
    #expect(reader.body.plainText == "hi" && reader.attachmentFailure == .unavailable)
    #expect(reader.attachments.isEmpty)
  }
  #expect(await store.bodyRequests == 1)
  await store.supplyMessage(
    message.replacing(
      #""invite.ics""#,
      with: #""invite.ics","body":{"size":3,"data":"YWJj"}"#))
  for offline in [false, true] {
    await store.useCache(offline)
    let reader = try await worker.presentation(row, in: inbox) { Transfer() }
    #expect(reader.attachmentFailure == nil)
    #expect(reader.attachments.map(\.name) == ["plan.pdf", "invite.ics"])
  }
  #expect(await store.bodyRequests == 2)
}

// #4732: only a sign-in helps, before the mailbox itself finds out.
@Test(arguments: [true, false]) func gmailSaysThatMissingFilesNeedASignIn(saved: Bool) async throws
{
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  if saved {
    let earlier = #"{"version":2,"id":"1","text":"Hi","headers":{}}"#
    try await store.cache(earlier, id: "1", protectedIDs: [], revision: store.read().revision)
  }
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
      {"mimeType":"application/pdf","filename":"plan.pdf"},
      {"mimeType":"text/calendar","body":{"size":12,"attachmentId":"unauthorized"}}
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "Hi" && reader.attachmentListFailure == .authorizationRequired)
}

@Test func gmailListsFilesBesideAnOlderIncompleteCopy() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let earlier = #"{"version":2,"id":"1","text":"Hi","headers":{}}"#
  try await store.cache(earlier, id: "1", protectedIDs: [], revision: store.read().revision)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
      {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"attachmentId":"file"}},
      {"mimeType":"text/calendar","body":{"size":12,"attachmentId":"interrupted"}}
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "Hi" && reader.attachments.map(\.name) == ["plan.pdf"])
  // The invitation is still missing, so Forward waits.
  #expect(reader.attachmentListFailure == nil && !reader.attachmentInventoryComplete)
  let saved = try #require(CachedBody.decode(await store.savedBodies["1"], id: "1"))
  #expect(saved.attachments == nil && saved.listed?.map(\.name) == ["plan.pdf"])
}

// #4732: each client can miss files that the other one recognizes. Forward must not drop them.
@Test(arguments: ["interrupted", "missing"], [false, true])
func gmailKeepsFilesThatOnlyOneCopyLists(calendar: String, known: Bool) async throws {
  let invitation = calendar == "missing" ? [] : [interruptedInvitation]
  let (reader, saved) = try #require(
    await interruptedGmailReads(
      earlier: known ? savedNotes : "[]", reads: [[unnamedPDF(2)] + invitation]
    ).last)
  let names = known ? ["plan.pdf", "notes.pdf"] : ["plan.pdf"]
  #expect(reader.attachments.map(\.name) == names && reader.attachmentInventoryComplete)
  // The invitation is still missing, so the next open reads the message again.
  #expect(saved.images == nil && saved.files?.map(\.name) == names)
  #expect((saved.attachments == nil) == (calendar == "interrupted"))
}

// #4732: a saved copy opens again also when both lists together pass the limit of one read.
@Test func gmailKeepsTheTextBesideTheFilesOfTwoFullLists() async throws {
  let (reader, saved) = try #require(
    await interruptedGmailReads(earlier: savedNotes, reads: [(2...501).map(unnamedPDF)]).last)
  #expect(reader.attachments.count == 501 && reader.attachmentInventoryComplete)
  #expect(saved.html != nil && saved.attachments?.count == 501)
}

// #4732: an earlier list may lack files when the message has some that cannot be listed. The
// reader says so and Forward waits. A later read that lists them still adds the earlier ones.
// An older `listed` beside the complete list changes nothing.
@Test(arguments: [false, true], ["", #","listed":[]"#])
func gmailSaysThatFilesMayBeMissingFromAnEarlierList(known: Bool, stale: String) async throws {
  for completes in [false, true] {
    let reads = try await interruptedGmailReads(
      earlier: (known ? savedNotes : "[]") + stale,
      reads: [
        (2...502).map(unnamedPDF), [unnamedPDF(2)] + (completes ? [] : [interruptedInvitation]),
      ], completes: completes)
    let (reader, saved) = reads[0]
    #expect(reader.body.plainText.contains("Hi") && !reader.attachmentInventoryComplete)
    #expect(reader.attachments.isEmpty && reader.attachmentListFailure == .unavailable)
    #expect(saved.html != nil && saved.files == nil)
    let names = known ? ["plan.pdf", "notes.pdf"] : ["plan.pdf"]
    #expect(reads[1].0.attachments.map(\.name) == names, "completes: \(completes)")
    if completes { #expect(reads[1].1.attachments?.map(\.name) == names) }
  }
}

// #4732: another body can take the room of the saved copy while the message is read, and another
// window can save one that lists fewer files.
@Test(arguments: [nil, "[]", #"null,"listed":[]"#], [false, true])
func gmailKeepsTheFilesOfACopyEvictedDuringTheRead(
  replacement: String?, listable: Bool
) async throws {
  let (reader, saved) = try #require(
    await interruptedGmailReads(
      earlier: savedNotes,
      reads: (listable ? [] : [(2...502).map(unnamedPDF)]) + [[unnamedPDF(2)]], evicts: true,
      replacement: replacement
    ).last)
  #expect(reader.attachments.map(\.name) == ["plan.pdf", "notes.pdf"])
  #expect(saved.attachments?.map(\.name) == ["plan.pdf", "notes.pdf"])
}

// #4732: an earlier invitation can be out of date, so the next open still reads the one that did
// not load.
@Test(arguments: ["null", savedNotes], [false, true])
func gmailReadsAnInvitationThatDidNotLoadAgain(earlier: String, evicts: Bool) async throws {
  let current = Data("BEGIN:VCALENDAR\r\nMETHOD:CANCEL".utf8)
  let reads = try await interruptedGmailReads(
    earlier: earlier,
    reads: [
      [unnamedPDF(2), interruptedInvitation],
      [
        unnamedPDF(2),
        """
        {"partId":"3","mimeType":"text/calendar",
          "body":{"size":\(current.count),"data":"\(current.base64EncodedString())"}}
        """,
      ],
    ], completes: true, evicts: evicts)
  #expect(reads[0].1.attachments == nil && reads[0].1.listed?.isEmpty == false)
  #expect(reads[0].1.calendar == "BEGIN:VCALENDAR")
  #expect(reads[1].1.attachments != nil)
  #expect(reads[1].1.calendar == String(decoding: current, as: UTF8.self))
}

// #4732: files that an earlier copy kept while its invitation did not load do not count as all of
// them either, when a later read cannot list the message's files.
@Test func gmailSaysThatFilesMayBeMissingBesideAMissingInvitation() async throws {
  let reads = try await interruptedGmailReads(
    earlier: savedNotes,
    reads: [
      [unnamedPDF(2), interruptedInvitation], (2...502).map(unnamedPDF), [unnamedPDF(2)],
    ])
  #expect(reads[0].1.listed?.count == 2)
  #expect(reads[1].0.attachmentListFailure == .unavailable && reads[1].1.files == nil)
  #expect(reads[2].0.attachments.map(\.name) == ["plan.pdf", "notes.pdf"])
}

// #4732: a message outside the cached views keeps its saved copy, which is not saved again.
@Test func gmailKeepsTheFilesOfAnEarlierListInOlderMail() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  await store.change(["2"], to: ["INBOX"], event: "messagesAdded")
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(
    try await worker.search("invoice", in: inbox).first { $0.message.id == "2" })
  try await store.cache(
    #"{"version":2,"id":"2","html":"<p>Hi</p>","headers":{},"unconfirmed":\#(savedNotes)}"#,
    id: "2", protectedIDs: [], revision: store.read().revision)
  let copy = await store.savedBodies["2"]
  await store.supplyMessage(
    """
    {"id":"2","threadId":"2","payload":{"mimeType":"multipart/mixed","parts":[
      {"partId":"0","mimeType":"text/html","body":{"size":2,"data":"SGk"}},\(unnamedPDF(2))
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.attachments.map(\.name) == ["plan.pdf", "notes.pdf"])
  #expect(reader.attachmentInventoryComplete)
  #expect(await store.savedBodies["2"] == copy)
}

private let savedNotes =
  #"[{"locator":"999","name":"notes.pdf","mimeType":"application/pdf","size":3}]"#
private let interruptedInvitation =
  #"{"partId":"3","mimeType":"text/calendar","body":{"size":9,"attachmentId":"interrupted"}}"#

/// A file that only its MIME header names, which React Native misses.
private func unnamedPDF(_ part: Int) -> String {
  """
  {"partId":"\(part)","mimeType":"application/pdf",
    "headers":[{"name":"Content-Type","value":"application/pdf; name=plan.pdf"}],
    "body":{"size":3,"attachmentId":"file"}}
  """
}

/// Reads a message again because its image is missing, which fails each time. With `completes`, the
/// last read has no image, so that nothing is missing.
private func interruptedGmailReads(
  earlier: String, reads: [[String]], completes: Bool = false, evicts: Bool = false,
  replacement: String? = nil
) async throws -> [(MessageReader, CachedBody)] {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let revision = try await store.read().revision
  @Sendable func save(_ files: String) async throws {
    try await store.cache(
      """
      {"version":2,"id":"1","html":"<p>Hi</p><img src='cid:chart'>","attachments":\(files),
        "headers":{},"calendar":"BEGIN:VCALENDAR"}
      """, id: "1", protectedIDs: [], revision: revision)
  }
  try await save(earlier)
  var results = [(MessageReader, CachedBody)]()
  for (index, parts) in reads.enumerated() {
    let image = """
      {"partId":"1","mimeType":"image/png","headers":[{"name":"Content-ID","value":"<chart>"}],
        "body":{"size":12,"attachmentId":"interrupted"}}
      """
    let parts = completes && index == reads.count - 1 ? parts : [image] + parts
    await store.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
        {"partId":"0","mimeType":"text/html","body":{"size":2,"data":"SGk"}},
        \(parts.joined(separator: ","))
      ]}}
      """)
    if evicts, index == 0 {
      await store.beforeReply {
        await store.evictBody("1")
        if let replacement { try? await save(replacement) }
      }
    }
    let reader = try await worker.presentation(row, in: inbox) { Transfer() }
    let saved = CachedBody.decode(await store.savedBodies["1"], id: "1")
    results.append((reader, try #require(saved)))
  }
  return results
}

// #4732: a later picture that fails must not lose the invitation that this read did load.
// The one that the older copy had may be out of date.
@Test(arguments: [false, true])
func gmailShowsTheInvitationBesideAnOlderIncompleteCopy(known: Bool) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let event = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:project",
    "DTSTART:20261103T120000Z", "ORGANIZER:mailto:pat@example.org",
    "ATTENDEE:mailto:from@example.org", "END:VEVENT", "END:VCALENDAR",
  ].joined(separator: "\r\n")
  let earlier = CachedBody(
    version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil,
    calendar: known ? event : nil, headers: ActionHeaders([:]))
  try await store.cache(
    String(decoding: JSONEncoder().encode(earlier), as: UTF8.self), id: "1", protectedIDs: [],
    revision: store.read().revision)
  let latest = known ? event.replacing("METHOD:REQUEST", with: "METHOD:CANCEL") : event
  let html = #"<p>Hi</p><img src="cid:picture">"#
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/html","body":{"size":\(html.utf8.count),
       "data":"\(Data(html.utf8).base64EncodedString())"}},
      {"mimeType":"text/calendar","body":{"size":\(latest.utf8.count),
       "data":"\(Data(latest.utf8).base64EncodedString())"}},
      {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<picture>"}],
       "body":{"size":42,"attachmentId":"interrupted"}}
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "Hi" && reader.attachmentInventoryComplete)
  #expect(reader.invitation?.uid == "project" && reader.invitation?.cancelled == known)
}

// #4732: Try Again loads the invitation, but still not the files beside it. The text stays, also
// when the message now has an HTML one.
@Test(.hangLimit) @MainActor func anInvitationComesBesideFilesThatAreStillMissing() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  var event = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:project",
    "DTSTART:20261103T120000Z", "ORGANIZER:mailto:pat@example.org",
    "ATTENDEE:mailto:from@example.org", "END:VEVENT", "END:VCALENDAR",
  ].joined(separator: "\r\n")
  func message(_ calendar: String, html: String = "") -> String {
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},\(html)
      {"mimeType":"application/pdf","filename":"plan.pdf"},
      {"mimeType":"text/calendar","body":{"size":\(event.utf8.count),\(calendar)}}
    ]}}
    """
  }
  await store.supplyMessage(message(#""attachmentId":"interrupted""#))
  let model = InboxModel(workers: [worker])
  model.transfer = { Transfer() }
  let observing = Task { await model.observe(profile: "personal", query: "") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.isEmpty == false }
  model.select(model.snapshot?.rows.first?.id)
  let open = try #require(model.open)
  try await waitUntil { open.presentation != nil }
  let first = open.presentation
  #expect(model.attachmentFailure(of: open) == .unavailable && first?.invitation == nil)
  let preview = await worker.readerPreview("1")
  let html = Data("<p>Another text</p>".utf8).base64EncodedString()
  await store.supplyMessage(
    message(
      #""data":"\#(Data(event.utf8).base64EncodedString())""#,
      html: #"{"mimeType":"text/html","body":{"size":19,"data":"\#(html)"}},"#))
  model.loadAttachments(of: open)
  try await waitUntil { !open.loadingAttachments }
  #expect(open.presentation?.invitation?.uid == "project")
  #expect(open.body?.rich == nil && open.presentation?.body.rich == nil)
  #expect(await worker.readerPreview("1") == preview)
  #expect(model.attachmentFailure(of: open) == .unavailable && open.body?.plainText == "Hi")
  // Nothing new came, so the reader stays.
  let second = open.presentation
  model.loadAttachments(of: open)
  try await waitUntil { !open.loadingAttachments }
  #expect(open.presentation === second && second !== first)
  // A calendar that loads but is no valid invitation leaves nothing to answer.
  event = event.replacing("END:VEVENT", with: "STATUS:CANCELLED\r\nEND:VEVENT")
  await store.supplyMessage(message(#""data":"\#(Data(event.utf8).base64EncodedString())""#))
  model.loadAttachments(of: open)
  try await waitUntil { !open.loadingAttachments }
  #expect(open.presentation !== second && open.presentation?.invitation == nil)
  #expect(open.presentation?.unreadableInvitation == true && open.body?.plainText == "Hi")
}

// #4732: Try Again brings the files, but not the text that only the reader still has. Without a text
// on the screen, the one that Try Again brings shows, also beside files that are still missing. An
// HTML alternative with only an image, also a described one or in a layout that the reader refuses,
// and no plain one, does not replace a text either.
@Test(
  .hangLimit, arguments: ["text", "files", "image", "described", "refused"], [false, true])
@MainActor
func aRetryNeverShowsLessText(brings: String, actions: Bool) async throws {
  let empty = brings == "text"
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  func message(text: Bool, file: String = "") -> String {
    let body = text ? #","body":{"size":2,"data":"SGk"}"# : ""
    return """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
        {"mimeType":"text/plain"\(body)},
        {"mimeType":"application/pdf","filename":"plan.pdf"\(file)}
      ]}}
      """
  }
  if empty {
    try await store.cache(
      #"{"version":2,"id":"1","headers":{},"listed":\#(savedNotes)}"#, id: "1", protectedIDs: [],
      revision: store.read().revision)
  }
  await store.supplyMessage(message(text: !empty))
  let model = InboxModel(workers: [worker])
  if actions { model.transfer = { Transfer() } }
  let observing = Task { await model.observe(profile: "personal", query: "") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.isEmpty == false }
  model.select(model.snapshot?.rows.first?.id)
  let open = try #require(model.open)
  try await waitUntil { open.body != nil }
  await open.reading?.value
  #expect(model.attachmentFailure(of: open) == .unavailable)
  #expect(open.body?.plainText == (empty ? "" : "Hi"))
  let alt = ["described", "refused"].contains(brings) ? #" alt="Logo""# : ""
  let wide = String(repeating: "<tr><td colspan=1000><td colspan=1000></tr>", count: 200)
  let table = brings == "refused" ? "<div style=width:600px><table>\(wide)</table></div>" : ""
  let html = Data(#"<img src="cid:logo"\#(alt)>\#(table)"#.utf8)
  let size = try #require(Data(base64Encoded: png)).count
  let image = """
    },{"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
    {"mimeType":"image/png","headers":[{"name":"Content-ID","value":"<logo>"}],
      "body":{"size":\(size),"data":"\(png)"}
    """
  await store.evictBody("1")
  await store.supplyMessage(
    empty
      ? message(text: true)
      : message(
        text: false,
        file: #","body":{"size":3,"attachmentId":"plan"}"#
          + (brings == "files" ? "" : image)))
  model.loadAttachments(of: open)
  try await waitUntil { !open.loadingAttachments }
  #expect(open.body?.plainText == "Hi" && open.body?.rich == nil)
  #expect(model.attachmentFailure(of: open) == (empty ? .unavailable : nil))
  #expect(await worker.readerPreview("1") == "Hi")
}

// #4732: the reader shows the plain alternative when a document cannot be shown. An answer with the
// same document and the files, but without that text, does not replace it, also when the document
// fails while the answer is on its way.
@Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
func aRetryKeepsThePlainTextOfADocumentThatFailed(meanwhile: Bool, actions: Bool) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let html = Data(#"<img src="https://images.example/a">"#.utf8)
  func message(text: String, file: String) -> String {
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain"\(text)},
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
      {"mimeType":"application/pdf","filename":"plan.pdf"\(file)}
    ]}}
    """
  }
  await store.supplyMessage(message(text: #","body":{"size":2,"data":"SGk"}"#, file: ""))
  let model = InboxModel(workers: [worker])
  if actions { model.transfer = { Transfer() } }
  let observing = Task { await model.observe(profile: "personal", query: "") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.isEmpty == false }
  model.select(model.snapshot?.rows.first?.id)
  let open = try #require(model.open)
  try await waitUntil { open.body != nil }
  await open.reading?.value
  #expect(model.attachmentFailure(of: open) == .unavailable && open.body?.rich != nil)
  open.fallback = !meanwhile
  await store.evictBody("1")
  await store.supplyMessage(
    message(text: "", file: #","body":{"size":3,"attachmentId":"plan"}"#))
  let gate = await store.holdBody("1")
  defer { gate.open() }
  model.loadAttachments(of: open)
  await gate.entered()
  open.fallback = true
  gate.open()
  try await waitUntil { !open.loadingAttachments }
  #expect(open.body?.plainText == "Hi" && model.attachmentFailure(of: open) == nil)
}

// #4732: when no image fits, a message with only images shows its plain alternative. An answer
// without that one does not replace it.
@Test func aPlainAlternativeInPlaceOfImagesCountsAsText() {
  let images = ReaderBody.Rich(
    document: "", links: [], remoteImages: [], inlineImages: [:], text: "", hasText: false)
  let shown = ReaderBody(plainText: "Hi", rich: images)
  let without = ReaderBody(plainText: "", rich: images)
  #expect(shown.stays(insteadOf: without, listed: true))
  #expect(!without.stays(insteadOf: shown, listed: true))
  #expect(!shown.stays(insteadOf: shown, listed: true))
}

// #4858: Microsoft can have changed the text of a draft, or of a copy that does not say, so a retry
// shows the text that it answered, also without the files.
@Test(arguments: [true, nil, false]) func aRetryShowsWhatADraftBecame(draft: Bool?) {
  var shown = ReaderBody(plainText: "Draft", rich: nil)
  shown.isDraft = draft
  var sent = ReaderBody(plainText: "Sent", rich: nil)
  sent.isDraft = false
  #expect(shown.stays(insteadOf: sent, listed: false) == (draft == false))
}

// #4732: a partial read found a cancellation, but did not replace the incomplete copy. Try Again
// must not bring back the older invitation of that copy, or show none: the calendar cannot be
// fetched, comes without its body, or the whole read fails.
@Test(
  .hangLimit,
  arguments: [#","body":{"size":12,"attachmentId":"interrupted"}"#, "", nil]) @MainActor
func aCancellationOnTheScreenOutlivesAnOlderIncompleteCopy(calendar: String?) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let event = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:project",
    "DTSTART:20261103T120000Z", "ORGANIZER:mailto:pat@example.org",
    "ATTENDEE:mailto:from@example.org", "END:VEVENT", "END:VCALENDAR",
  ].joined(separator: "\r\n")
  let cancelled = event.replacing("METHOD:REQUEST", with: "METHOD:CANCEL")
  let earlier = CachedBody(
    version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil,
    calendar: event, headers: ActionHeaders([:]))
  try await store.cache(
    String(decoding: JSONEncoder().encode(earlier), as: UTF8.self), id: "1", protectedIDs: [],
    revision: store.read().revision)
  func message(file: String, calendar: String) -> String {
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
      {"mimeType":"application/pdf","filename":"plan.pdf"\(file)},
      {"mimeType":"text/calendar"\(calendar)}
    ]}}
    """
  }
  let data = Data(cancelled.utf8).base64EncodedString()
  await store.supplyMessage(
    message(
      file: "", calendar: #","body":{"size":\#(cancelled.utf8.count),"data":"\#(data)"}"#))
  let model = InboxModel(workers: [worker])
  model.transfer = { Transfer() }
  let observing = Task { await model.observe(profile: "personal", query: "") }
  defer { observing.cancel() }
  try await waitUntil { model.snapshot?.rows.isEmpty == false }
  model.select(model.snapshot?.rows.first?.id)
  let open = try #require(model.open)
  try await waitUntil { open.presentation != nil }
  #expect(model.attachmentFailure(of: open) == .unavailable)
  #expect(open.presentation?.invitation?.cancelled == true)
  if let calendar {
    await store.supplyMessage(
      message(file: #","body":{"size":3,"attachmentId":"plan"}"#, calendar: calendar))
  } else {
    await store.failRequests(.unavailable)
  }
  model.loadAttachments(of: open)
  try await waitUntil { !open.loadingAttachments }
  #expect((model.attachmentFailure(of: open) == nil) == (calendar != nil))
  #expect(open.presentation?.attachments.count == (calendar == nil ? 0 : 1))
  #expect(open.presentation?.invitation?.cancelled == true)
}

// #4732: a message with only files opens with all of them when its invitation does not load.
@Test(arguments: [#","body":{"size":12,"attachmentId":"interrupted"}"#, ""])
func gmailOpensFilesBesideAnInvitationThatDoesNotLoad(calendar: String) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"application/pdf","filename":"plan.pdf",
       "body":{"size":3,"attachmentId":"plan"}},
      {"mimeType":"text/calendar"\(calendar)}
    ]}}
    """)
  for _ in 1...2 {
    let reader = try await worker.presentation(row, in: inbox) { Transfer() }
    #expect(reader.attachments.map(\.name) == ["plan.pdf"] && reader.invitation == nil)
    #expect(reader.attachmentListFailure == nil)
  }
  // Once Gmail leaves out the file's body, the saved list no longer counts as complete, although
  // the message has nothing else to show.
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"application/pdf","filename":"plan.pdf"},{"mimeType":"text/calendar"\(calendar)}
    ]}}
    """)
  for offline in [false, true] {
    await store.useCache(offline)
    let reader = try await worker.presentation(row, in: inbox) { Transfer() }
    #expect(reader.attachments.isEmpty && reader.attachmentListFailure == .unavailable)
  }
  let saved = try #require(CachedBody.decode(await store.savedBodies["1"], id: "1"))
  #expect(saved.files == nil && saved.unconfirmed?.map(\.name) == ["plan.pdf"])
}

// #4732: a saved list, also an empty one, stops counting as complete when Gmail cannot list the
// files, even if the message has no text or its other text does not load.
@Test(
  arguments: [("", "[]"), ("", savedNotes), (#""text":"Hi","#, savedNotes)],
  ["interrupted", "unauthorized"])
func gmailSaysThatFilesMayBeMissingWhenNothingElseLoads(
  copy: (text: String, listed: String), failure: String
) async throws {
  let (text, listed) = copy
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  try await store.cache(
    #"{"version":2,"id":"1",\#(text)"headers":{},"listed":\#(listed)}"#, id: "1",
    protectedIDs: [], revision: store.read().revision)
  let html = #"{"mimeType":"text/html","body":{"size":9,"attachmentId":"\#(failure)"}},"#
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      \(text.isEmpty ? "" : html){"mimeType":"application/pdf","filename":"plan.pdf"},
      {"mimeType":"text/calendar","body":{"size":9,"attachmentId":"\(failure)"}}
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == (text.isEmpty ? "" : "Hi") && reader.attachments.isEmpty)
  #expect(
    reader.attachmentListFailure
      == (failure == "interrupted" ? .unavailable : .authorizationRequired))
  let saved = try #require(CachedBody.decode(await store.savedBodies["1"], id: "1"))
  #expect(saved.files == nil && saved.unconfirmed != nil)
}

// #4732: a retry that cannot list the files says nothing about the invitation, so the next open
// reads the message again.
@Test func gmailKeepsAnInvitationPendingWhenTheFilesCannotBeListed() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let earlier = CachedBody(
    version: 2, id: "1", text: "Hi", html: nil, excluded: nil, images: nil,
    attachments: nil, headers: ActionHeaders([:]),
    listed: [.init(locator: "2", name: "invite.ics", mimeType: "text/calendar", size: 12)])
  try await store.cache(
    String(decoding: JSONEncoder().encode(earlier), as: UTF8.self), id: "1", protectedIDs: [],
    revision: store.read().revision)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
      {"mimeType":"text/calendar","filename":"invite.ics"}
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.attachments.isEmpty && reader.attachmentListFailure == .unavailable)
  let saved = try #require(CachedBody.decode(await store.savedBodies["1"], id: "1"))
  #expect(saved.files == nil && saved.unconfirmed?.map(\.name) == ["invite.ics"])
  _ = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(await store.bodyRequests == 2)
}

@Test func gmailKeepsTextBesideTooManyFiles() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let file = #"{"mimeType":"application/pdf","filename":"a.pdf","body":{"size":3,"data":"YWJj"}}"#
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"SGk"}},
      \(Array(repeating: file, count: 501).joined(separator: ","))
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "Hi" && reader.attachmentListFailure == .unavailable)
}

@Test func gmailDownloadRechecksOnlyTheRequestedFileWhenASiblingBodyDisappears() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let message = """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"application/pdf","filename":"plan.pdf","body":{"size":3,"data":"YWJj"}},
      {"mimeType":"text/calendar","filename":"invite.ics","body":{"size":2,"data":"aGk"}}
    ]}}
    """
  await store.supplyMessage(message)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  let plan = reader.forwardedFile(try #require(reader.attachments.first))
  let invite = reader.forwardedFile(try #require(reader.attachments.last))
  let partial = message.replacing(#","body":{"size":2,"data":"aGk"}"#, with: "")
  await store.supplyMessage(partial)
  #expect(try await plan() == Data("abc".utf8))
  await #expect(throws: MailboxFailure.unavailable) { try await invite() }
  await store.supplyMessage(partial.replacing("plan.pdf", with: "changed.pdf"))
  await #expect(throws: MailboxFailure.unavailable) { try await plan() }
}

@Test(arguments: [false, true])
func gmailRequiredReadsPauseBackfillOnQuota(download: Bool) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let part =
    download
    ? #""mimeType":"application/pdf","filename":"report.pdf""# : #""mimeType":"text/plain""#
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{\(part),"body":{"size":4,"attachmentId":"limited"}}}
    """)
  let limit = MailboxFailure.gmailLimit(until: nil)
  if download {
    let reader = try await worker.presentation(row, in: inbox) { Transfer() }
    await #expect(throws: limit) { try await reader.download(at: 0) }
  } else {
    await #expect(throws: limit) { try await worker.reader(row, in: inbox) }
  }
  await #expect(throws: limit) { try await worker.backfillStep() }
}

@Test func gmailStyledMessageResolvesItsImages() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let html = Data(#"<p style="color:red">Readable</p><img src="cid:local">"#.utf8)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/alternative","parts":[
      {"mimeType":"text/plain","body":{"size":1,"data":"IA=="}},
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}}
    ]}}
    """)
  let body = try await worker.reader(row, in: inbox)
  #expect(body.plainText == "Readable")
  #expect(body.rich != nil)
  let cached = try #require(await store.savedBodies["1"])
  #expect(cached.contains(#""refused":["local"]"#))
}

@Test func gmailConflictingTypesKeepOuterMailAndNeutralFiles() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  await store.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/plain","body":{"size":2,"data":"aGk"}},
      {"mimeType":"multipart/mixed","headers":[{"name":"Content-Type","value":"multipart/alternative"}],
       "parts":[{"mimeType":"application/pdf","filename":"nested.pdf","body":{"size":3}}]},
      {"mimeType":"application/pdf","filename":"message.eml","body":{"size":1},
       "headers":[{"name":"Content-Type","value":"(attached) MESSAGE/RFC822"}]},
      {"mimeType":"application/pdf","filename":"forwarded.eml","body":{"size":1},
       "headers":[{"name":"Content-Type","value":"message/rfc822; name=\\\"broken"}]},
      {"mimeType":"application/pdf","filename":"outer.pdf","body":{"size":5},
       "headers":[{"name":"Content-Type","value":"application/pdf"},{"name":"Content-Type","value":"text/plain"}]}
    ]}}
    """)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "hi")
  #expect(reader.attachments.map(\.name) == ["outer.pdf"])
  #expect(reader.attachments.first?.mimeType == "application/octet-stream")
}

@Test(arguments: [
  ("text/html;\r\n charset=\"windows-1250\";", "attachment;\r\n\tfilename=My File.pdf"),
  ("text/html;; charset=windows-1250; charset=utf-8", "attachment; filename=scan(1).pdf;"),
])
func gmailMalformedParametersKeepTheBodyAndFile(type: String, disposition: String) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let html = Data("<p>P".utf8) + [0xF8] + Data("ehled</p>".utf8)
  let message: [String: Any] = [
    "id": "1", "threadId": "1",
    "payload": [
      "mimeType": "multipart/mixed",
      "headers": [["name": "Content-Type", "value": "multipart/mixed; boundary=b;"]],
      "parts": [
        [
          "mimeType": "text/html", "headers": [["name": "Content-Type", "value": type]],
          "body": ["size": html.count, "data": html.base64EncodedString()],
        ],
        [
          "mimeType": "application/pdf", "body": ["size": 3, "attachmentId": "file"],
          "headers": [["name": "Content-Disposition", "value": disposition]],
        ],
      ],
    ],
  ]
  await store.supplyMessage(
    String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self))
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.rich != nil && reader.body.plainText == "Přehled")
  let name = disposition.contains("scan") ? "scan(1).pdf" : "My File.pdf"
  #expect(reader.attachments.map(\.name) == [name])
  #expect(reader.attachments.first?.mimeType == "application/pdf")
}

@Test(arguments: unreadableNames, ["text/html", "text/plain"])
func gmailFilesBeforeTheBodyStayFiles(
  file: (type: String, disposition: String, name: String), type: String
) async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  func part(_ text: String, _ headers: [String: String]) -> [String: Any] {
    [
      "mimeType": type, "headers": headers.map { ["name": $0.key, "value": $0.value] },
      "body": ["size": text.utf8.count, "data": Data(text.utf8).base64EncodedString()],
    ]
  }
  let message: [String: Any] = [
    "id": "1", "threadId": "1",
    "payload": [
      "mimeType": "multipart/mixed",
      "parts": [
        part("FILE", ["Content-Type": type + file.type, "Content-Disposition": file.disposition]),
        part("BODY", ["Content-Type": type]),
      ],
    ],
  ]
  await store.supplyMessage(
    String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self))
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "BODY")
  #expect(reader.attachments.map(\.name) == [file.name])
}

@Test func gmailRejectsStaleAndDamagedBodiesBeforeAdmission() async throws {
  let store = Gmail(count: 1)
  let worker = await store.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  for (date, body, failure) in [
    ("1", #"{"size":3,"data":"YWJj"}"#, MailboxFailure.invalidated),
    ("1797242401000", #"{"size":4,"data":"YWJj"}"#, .unavailable),
    ("1797242401000", #"{"size":262145,"attachmentId":"large"}"#, .unavailable),
  ] {
    await store.supplyMessage(
      """
      {"id":"1","threadId":"1","internalDate":"\(date)","payload":{"mimeType":"text/plain","body":\(body)}}
      """)
    await #expect(throws: failure) { try await worker.reader(row, in: inbox) }
  }
  #expect(await store.bodyRequests == 3)
  #expect(await store.savedBodies.isEmpty)
}

@Test func originalBytesAndMIMELimits() async throws {
  let cap = 40 * 1024 * 1024
  var bytes = Data(repeating: 0, count: cap)
  _ = try MIMEInput(message: id, bytes: bytes)
  bytes.append(0)
  #expect(throws: MailboxFailure.unavailable) { _ = try MIMEInput(message: id, bytes: bytes) }
  let nested = (0...32).map { "Content-Type: multipart/mixed; boundary=b\($0)\n\n--b\($0)\n" }
    .joined()
  let many =
    "Content-Type: multipart/mixed; boundary=p\n\n" + String(repeating: "--p\n\nx\n", count: 10_000)
    + "--p--"
  for bad in [
    nested + "\nBody", many, "X: " + String(repeating: "a", count: 256 * 1024) + "\n\nBody",
    "Content-Type: multipart/mixed\n\nbody", "No colon\n\nbody",
    "Content-Type: text/plain\nContent-Type: text/html\n\nsecret",
    "Content-Type: multipart/mixed; boundary=a\nContent-Type: multipart/mixed; boundary=b\n\n--a\n\nx",
    "Content-Type: multipart/mixed; boundary=\n\n--\n\nx", "Content-Type: text/plain (open\n\nx",
    "Content-Transfer-Encoding: base64\n\nYWJj!=",
    "Content-Transfer-Encoding: quoted-printable\n\n=x",
  ] {
    await #expect(throws: (any Error).self) { _ = try await mime(bad).presentation() }
  }
  let binary = Data((0...255).map(UInt8.init))
  var source = Data(
    "Content-Type: application/octet-stream\r\nContent-Disposition: attachment\r\n\r\n".utf8)
  source.append(binary)
  let parsed = try MIMEMessage(MIMEInput(message: id, bytes: source))
  let descriptor = try #require(try parsed.attachments().first)
  #expect(try parsed.download(descriptor) == binary)
}

// Mailers send these. As in mail-core, a parameter that cannot be read costs only itself.
@Test(arguments: [
  ("text/plain; charset=windows-1250;", "attachment; filename=plan.pdf;", "plan.pdf"),
  (#"text/plain; charset="windows-1250"; "#, "attachment; filename=My File.pdf", "My File.pdf"),
  ("text/plain;; charset=windows-1250", "attachment; filename=scan(1).pdf", "scan(1).pdf"),
  (
    "text/plain; charset=windows-1250; charset=utf-8",
    "attachment; filename=first.pdf; filename=second.pdf", "first.pdf"
  ),
  (
    "text/plain; charset=windows-1250; format=", #"attachment; filename="plan.pdf; size=3"#,
    "plan.pdf"
  ),
  (
    "text/plain; charset=windows-1250; flowed", "inline; size; filename*=UTF-8''My%20 File.pdf",
    "My File.pdf"
  ),
  ("text/plain; charset=windows-1250; flowed", "attachment; filename=", "attachment"),
])
func malformedParametersKeepTheBodyAndFile(type: String, disposition: String, name: String)
  async throws
{
  let parsed = try mime(
    """
    Content-Type: multipart/mixed; charset=; boundary="b"; boundary=other;

    --b
    Content-Type: \(type)
    Content-Transfer-Encoding: quoted-printable

    P=F8ehled
    --b
    Content-Type: application/pdf
    Content-Disposition: \(disposition)

    PDF
    --b
    Content-Type: text/plain; name=Meeting notes (final).txt

    Never the body
    --b--
    """)
  #expect(try await parsed.presentation().plainText == "Přehled")
  #expect(try parsed.attachments().map(\.name) == [name, "Meeting notes (final).txt"])
}

@Test(arguments: unreadableNames, ["text/html", "text/plain"])
func filesBeforeTheBodyStayFiles(
  file: (type: String, disposition: String, name: String), type: String
) async throws {
  let parsed = try mime(
    """
    Content-Type: multipart/mixed; boundary=b

    --b
    Content-Type: \(type)\(file.type)
    Content-Disposition: \(file.disposition)

    FILE
    --b
    Content-Type: \(type)

    BODY
    --b--
    """)
  #expect(try await parsed.presentation().plainText == "BODY")
  #expect(try parsed.attachments().map(\.name) == [file.name])
}

// A name on the wrong header marks a file only when a parameter cannot be read.
@Test(arguments: [
  "inline; name=body", "inline; name=body;; size=3;", "inline; name=body; x-{id}=1",
  "inline; name=body; size=1; size=1",
])
func readableHeadersIgnoreANameOnTheWrongOne(disposition: String) async throws {
  let parsed = try mime("Content-Disposition: \(disposition)\n\nBODY")
  #expect(try await parsed.presentation().plainText == "BODY")
  #expect(try parsed.attachments().isEmpty)
}

@Test func charsetAfterAMalformedParameterIsNotRead() async throws {
  let parsed = try mime("Content-Type: text/plain; format=; charset=windows-1250\n\nPřehled")
  #expect(try await parsed.presentation().plainText == "Přehled")
}

@Test func responsesUseOnlyVisibleCorrespondenceFromTheBodyCache() throws {
  let parsed = try mime(
    """
    From: me@example.org
    To: guest@example.org, alias@example.org
    Reply-To: team@example.org
    Cc: copy@example.org
    Bcc: secret@example.org
    Message-ID: <mail@example.org>
    References: <parent@example.org>

    Body
    """)
  let cached = try JSONEncoder().encode(parsed.headers)
  let fields = try #require(JSONDecoder().decode(ActionHeaders.self, from: cached).correspondence)
  #expect(!String(decoding: cached, as: UTF8.self).contains("secret"))
  let sender = Draft.Sender(connection: "home", address: "me@example.org")
  let reply = sender.response(
    .replyAll, message: "one", subject: "Plan", headers: fields,
    received: "Sunday", readable: "Body", identities: ["alias@example.org"])
  #expect(reply.to.map(\.address) == ["team@example.org", "guest@example.org"])
  #expect(reply.cc.map(\.address) == ["copy@example.org"])
  #expect(reply.response?.references == ["<parent@example.org>", "<mail@example.org>"])
  let forward = sender.response(
    .forward, message: "one", subject: "Plan", headers: fields,
    received: "Sunday", readable: "Body")
  #expect(forward.quoted?.text.contains("secret") == false)
}

@Test func repeatedHeadersLegacyTextAndSelectiveCalendar() async throws {
  for (charset, text) in [
    ("windows-1250", "P=F8=EDli=9A =9Elu=9Dou=E8k=FD"),
    ("iso-8859-2", "P=F8=EDli=B9 =BElu=BBou=E8k=FD"),
  ] {
    let source = """
      Content-Type: multipart/mixed; boundary="b"

      --b
      Content-Type: text/plain
      Content-Disposition: attachment
      Content-Disposition: inline

      Never the body
      --b
      Content-Type: text/plain; note=";charset=utf-8";
       (charset=us-ascii) charset="\(charset)"
      Content-Transfer-Encoding: quoted-printable

      \(text)=
      !
      --b
      Content-Type: application/octet-stream
      Content-Disposition: attachment; filename=large
      Content-Transfer-Encoding: base64

      !deliberately-not-base64!
      --b
      Content-Type: text/calendar

      BEGIN:VCALENDAR
      --b--
      """
    let parsed = try mime(source)
    #expect(try await parsed.presentation().plainText == "Příliš žluťoučký!")
    #expect(try parsed.calendar() == "BEGIN:VCALENDAR")
    #expect(throws: (any Error).self) { _ = try parsed.attachments() }
  }
}

// #4732: a file that cannot be decoded must not hide the text, nor look like a message without files.
@Test func anUnreadableFileKeepsTheTextAndIsMissing() async throws {
  let message = """
    Content-Type: multipart/mixed; boundary=b

    --b
    Content-Type: text/plain

    Hello
    --b
    Content-Type: application/pdf
    Content-Disposition: attachment; filename=plan.pdf
    Content-Transfer-Encoding: base64

    !not-base64!
    --b--
    """
  let mailbox = ICloudSource(IMAPFixture(account: UUID().uuidString), bytes: Data(message.utf8))
  let worker = MailboxWorker(mailbox: mailbox, profile: "personal")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var snapshots = inbox.snapshots.makeAsyncIterator()
  let row = try #require(await snapshots.next()?.rows.first)
  let text = try await worker.text(row, in: inbox)
  #expect(text.body.plainText == "Hello" && text.listFailure == .unavailable)
  let reader = try await worker.presentation(row, in: inbox) { Transfer() }
  #expect(reader.body.plainText == "Hello" && reader.attachmentListFailure == .unavailable)
}

@Test func inlineImagesFollowOnlyTheSelectedBranch() async throws {
  let message = """
    Content-Type: multipart/alternative; boundary=a

    --a
    Content-Type: multipart/related; boundary=r

    --r
    Content-Type: text/html

    <a href="https://elsewhere.example"><img src="cid:local%40id" alt="Visit">bank.example</a><img src="cid:other"><img hidden src="cid:hidden"><img src="cid:conflict">
    --r
    Content-Type: image/png
    Content-ID: (comment) <local@id>
    Content-Disposition: inline; filename="local.png"
    Content-Transfer-Encoding: base64

    \(png)
    --r
    Content-Type: image/png
    Content-ID: <conflict>
    Content-ID: <another>
    Content-Transfer-Encoding: base64

    \(png)
    --r--
    --a
    Content-Type: image/png
    Content-ID: <other>
    Content-Transfer-Encoding: base64

    \(png)
    --a--
    """
  let parsed = try mime(message)
  let rich = try #require(try await parsed.presentation().rich)
  #expect(rich.links.first?.text == "bank.example")
  #expect(rich.inlineImages.count == 1)
  #expect(rich.inlineImages[0]?.source == "data:image/png;base64," + png)
  #expect(rich.document.contains("<img src=\"data:image/png;base64,"))
  #expect(!rich.document.contains("cid:"))
  #expect(!rich.document.contains("hidden"))
  #expect(try parsed.attachments().isEmpty)
  var budget = ImageBudget()
  let data = try #require(Data(base64Encoded: png))
  var corrupt = data
  corrupt[corrupt.endIndex - 1] ^= 1
  #expect(budget.admit(corrupt) == nil)
  #expect(budget.admit(data.dropLast()) == nil)
  #expect(budget.admit(data, declared: "image/gif") == nil)
  let pixel = try #require(
    Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
    ))
  #expect(budget.admit(pixel, remote: true) == nil)
}

private let sourceText = """
  From: Sender <sender@example.org>
  X-Private: raw-header-secret
  List-Id: News <news.example.org>
  List-Unsubscribe: <mailto:leave@example.org>
  Content-Type: multipart/mixed; boundary=b

  --b
  Content-Type: text/html

  <a href="http://user@192.0.2.3/?url=https%3A%2F%2Fother.example">https://bank.example</a>
  <img src="https://tracker.example/" height="1" width="1">
  <a href="https://other.example"><img src="https://images.example/photo" alt="bank.example"> Visit</a>
  --b
  Content-Type: application/octet-stream
  Content-Disposition: attachment; filename="../bad:na\u{202e}me.bin"
  Content-Transfer-Encoding: base64

  AQD/
  --b--
  """

private actor Source: MessageSource, AttachmentExport {
  func exportURL(_ file: String) -> URL { URL(filePath: "/tmp/" + file) }
  nonisolated let scope = id.scope
  var value: MIMEInput
  var saved: Data?
  let writes = AsyncStream<Void>.makeStream()
  let reads = AsyncStream<Void>.makeStream()
  private var stalled = false
  func stallRead() { stalled = true }
  private var hold = false
  private var release: CheckedContinuation<Void, Never>?
  func holdSave() { hold = true }
  func finishSave() {
    release?.resume()
    release = nil
  }
  init(_ value: MIMEInput) { self.value = value }
  func replace(_ value: MIMEInput) { self.value = value }
  func validate() throws(MailboxFailure) {}
  func read(_ message: IMAPMessageID) async throws(MailboxFailure) -> MIMEInput {
    if stalled {
      reads.continuation.yield(())
      do { try await Task.sleep(for: .seconds(10)) } catch { throw .cancelled }
    }
    return value
  }
  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    async throws(MailboxFailure)
    -> String
  {
    saved = bytes
    if hold {
      await withCheckedContinuation {
        release = $0
        writes.continuation.yield(())
      }
    }
    return "file"
  }
  func discard(_ file: String) throws(MailboxFailure) { saved = nil }
}

private actor Transfer: RemoteImages {
  let requests = AsyncStream<URL>.makeStream()
  private var reply: CheckedContinuation<Data, Never>?
  private var subsequent: Data?
  private(set) var count = 0

  func image(_ url: URL) async throws(MailboxFailure) -> Data? {
    count += 1
    if let subsequent { return subsequent }
    return await withCheckedContinuation {
      reply = $0
      requests.continuation.yield(url)
    }
  }

  func respond(_ bytes: Data, then subsequent: Data? = nil) {
    self.subsequent = subsequent
    reply?.resume(returning: bytes)
    reply = nil
  }
}

@Test func savedBodyRefusesTwoAttachmentsAtOneLocator() throws {
  func saved(_ locators: String...) throws -> CachedBody? {
    let body = CachedBody(
      version: 2, id: "1", text: "hi", html: nil, excluded: nil, images: nil,
      attachments: locators.map {
        ReceivedAttachment(
          locator: $0, name: "plan.pdf", mimeType: "application/pdf", size: 3)
      })
    return CachedBody.decode(
      String(decoding: try JSONEncoder().encode(body), as: UTF8.self), id: "1")
  }
  #expect(try saved("0.1", "0.2")?.attachments?.count == 2)
  #expect(try saved("0.1", "0.1") == nil)
}

@Test(.hangLimit) @MainActor func attachmentsWithOneNameDifferAndExportTheirOwnFiles()
  async throws
{
  let files = [
    ("Invoice.pdf", 1280), ("Invoice.pdf", 8704), ("Scan.tiff", 3),
    ("plan.pdf", 1), ("plan.pdf", 1),
  ]
  let parts = files.enumerated().map { index, file in
    """
    --b
    Content-Type: application/octet-stream
    Content-Disposition: attachment; filename="\(file.0)"
    Content-Transfer-Encoding: base64

    \(Data(repeating: UInt8(index), count: file.1).base64EncodedString())

    """
  }
  let message =
    "From: a@example.org\nContent-Type: multipart/mixed; boundary=b\n\n"
    + "--b\nContent-Type: text/plain\n\nhi\n" + parts.joined() + "--b--"
  let source = Source(try MIMEInput(message: id, bytes: Data(message.utf8)))
  let reader = try await MessageReader.open(id, from: source, transfer: { Transfer() })
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let catalog = InterfaceCatalog(
    directory: URL(filePath: #filePath).appending(
      path: "../../../../../packages/localization/catalogs.bundle"
    ).standardized, defaults: defaults)
  catalog.override = "en"
  #expect(
    catalog.details(of: reader.attachments)
      == ["1.3 KB · 1 of 2", "8.5 KB · 2 of 2", nil, "1 byte · 1 of 2", "1 byte · 2 of 2"])
  for (index, file) in files.enumerated() {
    _ = try await reader.exportAttachment(at: index) { _, name in
      #expect(name == file.0)
      #expect(await source.saved == Data(repeating: UInt8(index), count: file.1))
      return true
    }
  }
}

@Test(.hangLimit) func explicitDownloadRechecksSourceAndNeverPublishesRawMIME()
  async throws
{
  let input = try MIMEInput(message: id, bytes: Data(sourceText.utf8))
  let source = Source(input)
  let reader = try await MessageReader.open(id, from: source, transfer: { Transfer() })
  let descriptor = try #require(reader.attachments.first)
  #expect(reader.unsubscribe?.identity == "news.example.org")
  #expect(descriptor.name == "_bad_name.bin")
  #expect(descriptor.size == 3)
  #expect(await source.saved == nil)
  for snapshot in [
    String(reflecting: input), String(reflecting: reader.body), String(reflecting: descriptor),
  ] {
    #expect(!snapshot.contains("raw-header-secret") && !snapshot.contains("AQD/"))
  }
  let exported = try await reader.exportAttachment(at: 0) { file, name in
    #expect(file.lastPathComponent == "file" && name == "_bad_name.bin")
    return false
  }
  #expect(!exported)
  #expect(await source.saved == nil)
  let other = sourceText.replacing("me.bin", with: "else.bin")
  await source.replace(try MIMEInput(message: id, bytes: Data(other.utf8)))
  await #expect(throws: (any Error).self) { _ = try await reader.download(at: 0) }
  #expect(await source.saved == nil)
  await source.replace(input)
  #expect(try await reader.download(at: 0) == "file")
  #expect(await source.saved == Data([1, 0, 255]))
  let forwarded = reader.forwardedFile(descriptor)
  await source.holdSave()
  let saving = Task { try await reader.download(at: 0) }
  var writes = source.writes.stream.makeAsyncIterator()
  _ = await writes.next()
  await reader.close()
  await source.finishSave()
  await #expect(throws: MailboxFailure.invalidated) { _ = try await saving.value }
  #expect(await source.saved == nil)
  #expect(try await forwarded() == Data([1, 0, 255]))
  await source.replace(try MIMEInput(message: id, bytes: Data(other.utf8)))
  await #expect(throws: (any Error).self) { _ = try await forwarded() }
  await source.replace(input)
  let stale = IMAPMessageID(scope: scope, folder: "INBOX", uidValidity: 6, uid: 11)
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await MessageReader.open(stale, from: source, transfer: { Transfer() })
  }
  let reopened = try await MessageReader.open(id, from: source, transfer: { Transfer() })
  await source.stallRead()
  let stalled = Task { try await reopened.download(at: 0) }
  var reads = source.reads.stream.makeAsyncIterator()
  _ = await reads.next()
  await reopened.close()
  await #expect(throws: MailboxFailure.cancelled) { _ = try await stalled.value }
}

@Test func anUnreadableAttachmentKeepsTheTextAndBlocksForward() async throws {
  let message = sourceText.replacing("AQD/", with: "AQD*")
  let source = Source(try MIMEInput(message: id, bytes: Data(message.utf8)))
  let reader = try await MessageReader.open(id, from: source, transfer: { Transfer() })
  #expect(reader.body.plainText.contains("bank.example"))
  #expect(reader.attachments.isEmpty && reader.attachmentFailure == .unavailable)
  #expect(!reader.attachmentInventoryComplete)
}

@Test(.hangLimit) func consentAndCancellationBelongToOneOpenMessage() async throws {
  let source = Source(try MIMEInput(message: id, bytes: Data(sourceText.utf8)))
  let transport = Transfer()
  let reader = try await MessageReader.open(id, from: source, transfer: { transport })
  let link = try await reader.inspectLink(at: 0)
  #expect(link.warnings == [.credentials, .numeric, .text, .insecure, .forwards])
  #expect(reader.body.rich?.remoteImages == ["https://images.example/photo"])
  await reader.visibleImages([0])
  await reader.loadImages()
  #expect(try await reader.remoteImage(at: 0) == nil)
  await reader.configure(device: .ask)
  #expect(try await reader.remoteImage(at: 0) == nil)
  await reader.loadImages()
  await reader.visibleImages([])
  #expect(try await reader.remoteImage(at: 0) == nil)
  #expect(await transport.count == 0)
  var requests = transport.requests.stream.makeAsyncIterator()
  await reader.visibleImages([0])
  let pending = Task { try await reader.remoteImage(at: 0) }
  #expect(await requests.next()?.host() == "images.example")
  await reader.configure(device: .always, connection: .never)
  await reader.configure(device: .ask)
  let data = try #require(Data(base64Encoded: png))
  await transport.respond(data)
  #expect(try await pending.value == nil)
  #expect(try await reader.remoteImage(at: 0) == nil)
  await reader.configure(device: .ask, allowedSenders: ["other@example.org"])
  #expect(try await reader.remoteImage(at: 0) == nil)
  await reader.configure(device: .ask, allowedSenders: ["sender@example.org"])
  let retry = Task { try await reader.remoteImage(at: 0) }
  _ = await requests.next()
  await transport.respond(data)
  #expect(try await retry.value?.width == 2)
  // An image that was handed over can still be decoding, with its description on the screen.
  #expect(try await reader.inspectLink(at: 1).warnings == [.text])
  #expect(try await reader.inspectLink(at: 1, displaying: [0]).warnings.isEmpty)
  await reader.configure(device: .never)
  await reader.close()
  await #expect(throws: MailboxFailure.invalidated) { _ = try await reader.inspectLink(at: 0) }
}

@Test(.hangLimit) func anImageOverTheDisplayLimitIsNotKept() async throws {
  // Two of these fill the limit of 32 million pixels.
  let context = try #require(
    CGContext(
      data: nil, width: 4096, height: 4096, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
  let png = NSMutableData()
  let output = try #require(
    CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
  try #require(CGImageDestinationFinalize(output))
  let images = ["a", "b", "c"].map { "<img src='https://images.example/\($0)'>" }.joined()
  let source = Source(
    try MIMEInput(message: id, bytes: Data(("Content-Type: text/html\n\n" + images).utf8)))
  let transport = Transfer()
  await transport.respond(Data(), then: png as Data)
  let reader = try await MessageReader.open(id, from: source, transfer: { transport })
  await reader.visibleImages([0, 1, 2])
  await reader.configure(device: .always)
  #expect(try await reader.remoteImage(at: 0) != nil)
  #expect(try await reader.remoteImage(at: 1) != nil)
  #expect(try await reader.remoteImage(at: 2) == nil)
  #expect(try await reader.remoteImage(at: 1) != nil)
  #expect(await transport.count == 3)
  // The refused image was not kept, so it is requested again.
  #expect(try await reader.remoteImage(at: 2) == nil)
  #expect(await transport.count == 4)
}

@Test func rejectedAlternativesPreserveReadableText() async throws {
  for html in ["<img src='cid:missing'>", String(repeating: "x", count: 256 * 1024 + 1)] {
    let source = """
      Content-Type: multipart/alternative; boundary=a

      --a
      Content-Type: text/plain

      Fallback
      --a
      Content-Type: text/html

      \(html)
      --a--
      """
    let body = try await mime(source).presentation()
    #expect(body.plainText == "Fallback" && body.rich == nil)
  }
}

@Test(.hangLimit) func refusedSourcesCannotReturnAsImages() async throws {
  let image = "<img src='https://images.example/photo'>"
  let html = "Content-Type: text/html\n\n" + image + image
  let source = Source(try MIMEInput(message: id, bytes: Data(html.utf8)))
  let transport = Transfer()
  let reader = try await MessageReader.open(id, from: source, transfer: { transport })
  await reader.visibleImages([0])
  await reader.configure(device: .always)
  var requests = transport.requests.stream.makeAsyncIterator()
  let request = Task { try await reader.remoteImage(at: 0) }
  _ = await requests.next()
  await reader.visibleImages([1])
  let bytes = try #require(Data(base64Encoded: png))
  await transport.respond(Data([0]), then: bytes)
  #expect(try await request.value == nil)
  #expect(try await reader.remoteImage(at: 1) == nil)
  #expect(await transport.count == 1)
}
