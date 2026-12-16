import Foundation
import MailContent
import MailDomain
@testable import MailEngine
import Testing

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

private let mailto = "<mailto:leave@example.org?cc=other@example.org&subject=Stop%20mail&body=token==>"

private actor Letters: CachedBodyStore, RemoteImages {
  let scope: MailboxScope
  var text: String
  var revision = 1
  var calendar: String?
  var header: String?
  let listID: String?
  var replaced = false

  init(_ provider: DeliveryProvider = .gmail, calendar: String? = nil, header: String? = nil,
    listID: String? = "News <List.Example.org>", epoch: String = "original") {
    self.listID = listID
    scope = .init(account: "account", connection: provider.rawValue, epoch: epoch, generation: "session", profile: "personal")
    self.calendar = calendar
    self.header = header
    text = """
      {"version":1,"checkpoint":{"kind":"current","historyId":"1"},"messages":[
      {"id":"m1","threadId":"t1","sender":"Pat","address":"pat@example.org","subject":"<plan>",
       "preview":"see attached","receivedAt":"1970-01-01T00:00:00.000Z","unread":true,"labels":["INBOX","UNREAD"]}]}
      """
  }

  func newerMessage() {
    text = text.replacingOccurrences(of: "m1", with: "m2")
      .replacingOccurrences(of: "1970-01-01", with: "1970-01-16")
  }
  func replace() { replaced = true }
  func image(_ url: URL) async throws(MailboxFailure) -> Data? {
    Issue.record("Printing loaded a remote resource")
    return nil
  }
  func read() throws(MailboxFailure) -> MailboxDocument {
    guard !replaced else { throw .invalidated }
    return MailboxDocument(revision: .init(scope: scope, number: revision), document: text, cacheOnly: false)
  }
  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure) -> MailboxRevision {
    guard expectedRevision == (try read()).revision else { throw .conflict }
    text = document
    revision += 1
    return try read().revision
  }
  func body(id: String, readOnly: Bool) throws -> String? {
    var values: [String: Any] = ["version": 2, "id": id, "text": "body <script>", "attachments": []]
    values["calendar"] = calendar
    var headers = ["messageId": "<meeting@example.org>", "from": "Pat <pat@example.org>",
      "listUnsubscribePost": "List-Unsubscribe=One-Click"]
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

@Test func weeklyInvitationsSkipMissingLocalTimes() throws {
  for (start, end, expected) in [
    ("Europe/Prague:20270321T023000", "UNTIL=20270328T020000Z", ["2027-03-21T01:30:00Z"]),
    ("Europe/Prague:20270321T023000", "COUNT=2", ["2027-03-21T01:30:00Z", "2027-04-04T00:30:00Z"]),
    ("Europe/Prague:20270328T023000", "COUNT=2", ["2027-03-28T01:30:00Z", "2027-04-04T00:30:00Z"]),
    ("Pacific/Apia:20111223T140000", "COUNT=2", ["2011-12-24T00:00:00Z", "2012-01-06T00:00:00Z"])
  ] {
    let source = invitation.replacingOccurrences(of: "Pacific Standard Time:20261103T120000", with: start)
      .replacingOccurrences(of: "DURATION:PT1H", with: "RRULE:FREQ=WEEKLY;" + end)
    let times = try expected.map { try Date.ISO8601FormatStyle().parse($0).timeIntervalSince1970 * 1000 }
    #expect(try Invitation(source).weeklyStarts == times)
  }
}

@Test @MainActor func unsupportedInvitationsHaveNoEffects() async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen()
  for malformed in ["no calendar", invitation + "\nBEGIN:VEVENT",
    invitation.replacingOccurrences(of: "VERSION:2.0", with: "VERSION:1.0"),
    invitation.replacingOccurrences(of: "SEQUENCE:1", with: "SEQUENCE:1\nUID:other"),
    invitation.replacingOccurrences(of: "Pacific Standard Time", with: "Unknown/Zone"),
    invitation.replacingOccurrences(of: "DURATION:PT1H", with: "RRULE:FREQ=DAILY;COUNT=4")] {
    let reader = try await Letters(calendar: malformed).open()
    #expect(reader.unreadableInvitation)
    #expect(try await outbox.respond(.accepted, to: reader) == .unavailable)
  }
  for unsupported in [
    invitation.replacingOccurrences(of: "REQUEST", with: "CANCEL"),
    invitation.replacingOccurrences(of: "from@", with: "other@"),
    invitation.replacingOccurrences(of: "DURATION:PT1H", with: "RRULE:FREQ=WEEKLY;COUNT=4\nRECURRENCE-ID:20261103T200000Z")
  ] {
    let reader = try await Letters(calendar: unsupported).open()
    #expect(reader.invitation != nil)
    #expect(try await outbox.respond(.accepted, to: reader) == .unavailable)
  }
  #expect(vault.submissions.isEmpty && vault.claims.isEmpty && vault.document == nil)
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
  #expect(calendar.contains("DTSTART:20261103T200000Z") && calendar.contains("DTEND:20261103T210000Z"))
  let reopened = try await letters.open()
  #expect(try await vault.reopen().respond(.accepted, to: reopened) == .unknown(answer))
  vault.evidence = [try #require(answer.boundary)]
  vault.graphPage = .init(status: 200, body: #"{"value":[{"id":"copy"}]}"#)
  let result = try await vault.reopen().checkResponse(reopened)
  guard case .sent = result else { Issue.record("Sent copy was ignored"); return }
  #expect(try await vault.reopen().respond(.tentative, to: reopened) == result)
  #expect(vault.submissions.count == 1 && vault.claims.isEmpty)
  #expect(vault.graphQueries.count == (provider == .microsoft ? 1 : 0))
}

@Test @MainActor func oneClickRequiresCurrentConfirmation() async throws {
  let vault = DeliveryFixture()
  let header = "(<https://hidden.example/>) \(mailto), <https://user@unsafe.example/>, <https://list.example/leave>"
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
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in Issue.record("Asked twice"); return true } == .sent)
  #expect(vault.clicks.count == 2 && vault.submissions.isEmpty)
  let stale = try await Letters(header: header).open()
  let other = DeliveryFixture()
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await other.reopen().unsubscribe(stale) { _, _ in await stale.close(); return true }
  }
  #expect(other.clicks.isEmpty)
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
  #expect(try await outbox.unsubscribe(letters.open()) { _, _ in Issue.record("Asked twice"); return true } == .sent)
  #expect(vault.submissions.count + vault.clicks.count == 1 && vault.requestsDocument == nil)
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in false } == .cancelled)
  await letters.newerMessage()
  #expect(try await outbox.unsubscribe(letters.open()) { _, _ in false } == .cancelled)
  vault.epoch = "replacement"
  let replacement = try await Letters(header: header, listID: "invalid", epoch: vault.epoch).open()
  #expect(try await outbox.unsubscribe(replacement) { _, _ in false } == .cancelled)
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
  await #expect(throws: DraftFailure.stale) { _ = try await outbox.undo(entry, profile: "personal") }
  try await vault.reopen().undoRequest(entry, profile: "personal")
  vault.time = entry.sendAt
  #expect(try await vault.run() == nil)
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
  #expect(try await outbox.repository.list(profile: "personal").isEmpty)
  _ = try await outbox.unsubscribe(reader) { _, _ in true }
  vault.time += 10_000
  vault.refuseReceipt = true
  #expect(try await vault.run()?.unsubscribe?.sentAt == vault.time)
  let later = Letters(header: mailto)
  await later.newerMessage()
  let fresh = try await outbox.unsubscribe(later.open()) { _, _ in true }
  guard case .waiting(let next) = fresh else { Issue.record("Expired receipt hid another offer"); return }
  #expect(next.unsubscribe?.message == "m2")
  #expect(try await outbox.unsubscribe(reader) { _, _ in true } == .sent)
  try await outbox.undoRequest(next, profile: "personal")
  vault.refuseReceipt = false
  #expect(try await vault.run() == nil)
  #expect(vault.claims.count == 1 && vault.submissions.count == 1)
  #expect(try await vault.reopen().unsubscribe(reader) { _, _ in true } == .sent)
}

@Test(arguments: [false, true]) @MainActor func liveConfirmationKeepsItsTimeWhileStorageRefusesIt(retried: Bool) async throws {
  let vault = DeliveryFixture()
  let reader = try await Letters(header: mailto).open()
  let outbox = vault.reopen()
  _ = try await outbox.unsubscribe(reader) { _, _ in true }
  vault.time = 10_000
  var originalBoundary: String?
  if retried {
    vault.answer = .unknown
    let original = try #require(try await vault.run())
    originalBoundary = try #require(original.boundary)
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
  #expect(try await outbox.unsubscribe(reader) { _, _ in Issue.record("Duplicate confirmation"); return true } == .sent)
  let later = Letters(header: "<mailto:changed@example.org>")
  await later.newerMessage()
  let fresh = try await later.open()
  guard case .waiting(let entry) = try await outbox.unsubscribe(fresh, confirm: { _, _ in true }) else {
    Issue.record("Live receipt blocked a fresh request")
    return
  }
  #expect(entry.unsubscribe?.message == "m2" && entry.draft.to.first?.address == "changed@example.org")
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
    let event = invitation.replacingOccurrences(of: "SEQUENCE:1", with: "SEQUENCE:\(invitationSequence)")
    let values = ["id": id, "version": 2, "text": "meeting", "calendar": event] as [String: Any]
    return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
  }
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
  await #expect(throws: DeliveryFailure.mailbox) { _ = try await vault.reopen().respond(.accepted, to: reader) }
  vault.removed = false
  vault.receiveOnly = true
  #expect(try await vault.reopen().respond(.accepted, to: reader) == .receiveOnly)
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
    case .older = try await vault.reopen().respond(.declined, to: reader) else {
    Issue.record("A newer queued response must block the earlier revision")
    return
  }
  try await vault.reopen().undoRequest(newer, profile: "personal")
  await vault.server.duplicateRole()
  await #expect(throws: DeliveryFailure.sentFolder) { _ = try await vault.reopen().respond(.declined, to: reader) }
  #expect(vault.claims.count == 2 && vault.submissions.count == 2 && vault.appended.count == 1)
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
    _ = try await vault.reopen().unsubscribe(reader) { _, _ in vault.epoch = "replacement"; return true }
  }
  await letters.replace()
  await #expect(throws: MailboxFailure.invalidated) { _ = try await reader.organize(.archive) }
  await #expect(throws: MailboxFailure.invalidated) { _ = try await vault.reopen().respond(.accepted, to: reader) }
  await #expect(throws: MailboxFailure.invalidated) {
    _ = try await reader.printMessage { _, _ in Issue.record("Stale panel"); return true }
  }
  #expect(vault.document == nil && vault.submissions.isEmpty)
}
