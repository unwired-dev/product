@testable import AppleAdapters
import Foundation
import MailContent
import MailDomain
@testable import MailEngine
@testable import MailPresentation
@testable import MessageEditor
@testable import PrivateInbox
import Testing
#if os(macOS)
  import AppKit
#endif

// Only storage, time, Convex and providers are synthetic. Each restart discards
// every engine object. The provider accepts duplicates so the trace exposes them.
@MainActor final class DeliveryFixture: DraftFixture, SMTPDelivery, UnsubscribeOperations {
  var isCurrent = true
  func assignment(_ connection: MailboxScope.Connection.ID) -> String { "personal" }
  var generation = "session"
  var requestsDocument: String?
  var requestsRevision = 0
  var clicks = [URL]()
  var clickResult = UnsubscribeOutcome.sent
  var duringClick: (() async -> Void)?
  var refuseReceipt = false
  private func current(_ scope: MailboxScope) -> Bool {
    !removed && scope.connection.epoch == epoch && scope.generation == generation
  }
  func receivingAddress(_ scope: MailboxScope) throws -> String {
    guard current(scope) else { throw DeliveryFailure.mailbox }
    return primaryAddress
  }
  func requests() -> (revision: Int, document: String?) { (requestsRevision, requestsDocument) }
  var beforeSaveRequests: (() -> Void)?
  func saveRequests(_ document: String, expected: Int) throws {
    let race = beforeSaveRequests
    beforeSaveRequests = nil
    race?()
    guard !refuseReceipt else { throw DraftFailure.unavailable }
    guard requestsRevision == expected else { throw DraftFailure.stale }
    requestsDocument = document
    requestsRevision += 1
  }
  func oneClick(_ url: URL, scope: MailboxScope) async -> UnsubscribeOutcome {
    guard current(scope) else { return .failed }
    clicks.append(url)
    let hook = duringClick
    duringClick = nil
    await hook?()
    return clickResult
  }

  let server = IMAPFixture(account: "account")
  var recipients = [String]()
  var appended = [FrozenMessage]()
  var uncarried = Set<String>()
  func carries(_ address: String) -> Bool { !uncarried.contains(address) }

  func smtp(
    _ message: FrozenMessage, recipients: [String], from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission {
    self.recipients = recipients
    return await submit(message, prepared: nil, from: mailbox, permitted: permitted)
  }

  var preflightDelay = 0.0
  func imap(_ mailbox: DeliveryMailbox) throws -> any IMAPTransport {
    guard access == .verified else { throw MailboxFailure.invalidated }
    time += preflightDelay
    preflightDelay = 0
    return server
  }

  func append(
    _ message: FrozenMessage, folder: String, session: IMAPSession.ID,
    from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    #expect(permitted() && folder == "Filed")
    let state = try await reopen().list(profile: "personal").first?.state
    #expect(state == .filing)
    appended.append(message)
    await server.copies(1)
    throw MailboxFailure.unavailable
  }

  var time = 0.0
  var provider = DeliveryProvider.gmail
  var graphPage = GmailReply(status: 200, body: #"{"value":[]}"#)
  var graphQueries = [String]()
  var preparations = [String]()
  var files = [GraphDraftFile]()
  var onPrepare: (() async -> Void)?
  var preparation = Submission.response(GmailReply(status: 201, body: #"{"id":"outlook-draft="}"#))
  var sentDrafts = [String]()
  var discards = [String]()
  var discarded = true
  var duringDiscard: (() async -> Void)?
  var access = SessionMailbox.Access.verified
  var epoch = "original"
  var firstEpoch: String?
  var removed = false
  var receiveOnly = false
  var verifications = 0
  var claims = [Draft.ID]()
  var claimedElsewhere = false
  var afterClaim: (() throws -> Void)?
  var onRequest: (() -> Void)?
  // Holds the provider's reply to one submission.
  var duringSubmit: (() async -> Void)?
  var submissions = [FrozenMessage]()
  var answer = Submission.response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
  var evidence = [String]()
  // Replaces Gmail's Sent list, or one message's metadata.
  var gmailSent: (list: Bool, body: String)?
  var checks = 0
  var duringCheck: (() async throws -> Void)?
  var interrupt: ((String) -> Bool)?
  var lostWrite = false
  var beforePush: (() async throws -> Void)?

  override func push(id: Draft.ID, version: Int, draft: String?, expected: Double?) async throws
    -> Double?
  {
    let hook = beforePush
    beforePush = nil
    try await hook?()
    return try await super.push(id: id, version: version, draft: draft, expected: expected)
  }

  override func commit(
    _ text: String, expected: Int, keep: [String], consuming: Set<String>,
    closingEmpty: EmptyDraftClose?
  ) async throws -> Int {
    let stop = interrupt?(text) == true
    if stop && !lostWrite { throw DraftFailure.unavailable }
    let revision = try await super.commit(
      text, expected: expected, keep: keep, consuming: consuming,
      closingEmpty: closingEmpty)
    if stop { throw DraftFailure.unavailable }
    return revision
  }

  var primaryAddress = "from@example.org"
  // The provider of each connection that is not at `provider`.
  var providers = [MailboxScope.Connection.ID: DeliveryProvider]()
  var onSender: (() throws -> Void)?
  func sender(_ connection: MailboxScope.Connection.ID) throws -> DeliveryMailbox? {
    try onSender?()
    guard !removed, !receiveOnly else { return nil }
    return DeliveryMailbox(
      connection: connection, address: primaryAddress, epoch: epoch, firstEpoch: firstEpoch,
      generation: generation, provider: providers[connection] ?? provider, access: access)
  }

  var verifiedAliases = [String]()
  var aliasError: MailboxFailure?
  var onAliases: (() async -> Void)?
  func aliases(_ mailbox: DeliveryMailbox) async throws -> [String] {
    let verifiedAliases = verifiedAliases
    await onAliases?()
    if let aliasError { throw aliasError }
    return verifiedAliases
  }
  func rememberAliases(_ current: [String], for mailbox: DeliveryMailbox) async throws -> [String] {
    current + ["withdrawn@example.org"]
  }

  func verify(_ mailbox: DeliveryMailbox) async throws { verifications += 1 }

  func claim(_ id: Draft.ID, from mailbox: DeliveryMailbox) async throws -> Bool {
    claims.append(id)
    try afterClaim?()
    return !claimedElsewhere
  }

  func prepare(
    _ message: FrozenMessage, messageId: String, files: [GraphDraftFile],
    from mailbox: DeliveryMailbox
  ) async -> Submission {
    preparations.append(messageId)
    self.files = files
    let hook = onPrepare
    onPrepare = nil
    await hook?()
    return preparation
  }

  func discard(_ messageId: String, from mailbox: DeliveryMailbox) async throws -> Bool {
    discards.append(messageId)
    await duringDiscard?()
    return discarded
  }

  func graphSent(_ mailbox: DeliveryMailbox, url: String) async throws -> GmailReply {
    graphQueries.append(url)
    return graphPage
  }

  func submit(
    _ message: FrozenMessage, prepared: String?, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission {
    guard permitted() else { return .unavailable }
    if let prepared { sentDrafts.append(prepared) }
    submissions.append(message)
    onRequest?()
    let hook = duringSubmit
    duringSubmit = nil
    await hook?()
    return answer
  }

  func sent(_ mailbox: DeliveryMailbox, message: String?) async throws -> GmailReply {
    if let message {
      if let gmailSent, !gmailSent.list { return GmailReply(status: 200, body: gmailSent.body) }
      let type = "multipart/mixed; boundary=\"\(evidence[Int(message) ?? 0])\""
      let fields: [String: Any] = [
        "id": message, "payload": ["headers": [["name": "Content-Type", "value": type]]],
      ]
      return GmailReply(
        status: 200,
        body: String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self))
    }
    checks += 1
    onRequest?()
    let hook = duringCheck
    duringCheck = nil
    try await hook?()
    if let gmailSent, gmailSent.list { return GmailReply(status: 200, body: gmailSent.body) }
    let ids = evidence.indices.map { ["id": String($0)] }
    return GmailReply(
      status: 200,
      body: String(decoding: try JSONEncoder().encode(["messages": ids]), as: UTF8.self))
  }

  func reopen() -> OutboxProcessor {
    OutboxProcessor(DraftRepository(self), delivery: self, now: { self.time })
  }

  /// Another access to the same stored Drafts and Outbox, as after a relaunch.
  func reopenedStore() -> DeliveryFixture {
    let next = DeliveryFixture()
    next.provider = provider
    (next.revision, next.document) = (revision, document)
    return next
  }

  /// Adding, removing or moving a mailbox ends this access. The next one opens the same store.
  func changeMailboxes() -> DeliveryFixture {
    isCurrent = false
    invalidated = true
    removed = true
    interrupt = { _ in true }
    return reopenedStore()
  }

  func draft() throws -> Draft {
    var draft = Draft(
      connection: .init(stringLiteral: provider.rawValue), from: "from@example.org", updatedAt: 1)
    draft.to = try JSONDecoder().decode(
      [Draft.Recipient].self, from: Data(#"[{"address":"to@example.org"}]"#.utf8))
    return draft
  }

  func largeGraphDraft() throws -> Draft {
    provider = .microsoft
    var draft = try draft()
    var file = DraftAsset(name: "plan.pdf", type: "application/pdf")
    let bytes = Data(repeating: 42, count: 3_100_000)
    stored[file.id] = bytes
    file.digest = String(repeating: "a", count: 64)
    file.size = bytes.count
    file.state = .complete
    draft.attachments = [file]
    return draft
  }

  func admit(_ original: Draft? = nil) async throws -> OutboxEntry {
    let repository = DraftRepository(self)
    let outbox = OutboxProcessor(repository, delivery: self, now: { self.time })
    let revision = try await repository.create(original ?? draft(), profile: "personal")
    return try await outbox.admit(revision, profile: "personal")
  }

  func run() async throws -> OutboxEntry? {
    let processor = reopen()
    await processor.resume()
    processor.pause()
    return try await processor.list(profile: "personal").first
  }
}

#if os(macOS)
  @Test @MainActor func macOutboxUndoRestoresOnlyTheSendingProfilesDraft() async throws {
    let vault = DeliveryFixture()
    let entry = try await vault.admit()
    let runtime = RefreshCoordinator(
      outbox: vault.reopen(), workers: [], hold: { _ in false },
      release: {}, route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    var opened = [Draft]()
    let personal = Outgoing(profile: "personal", runtime: runtime, catalog: InterfaceCatalog()) {
      opened.append($0)
    }
    let work = Outgoing(profile: "work", runtime: runtime, catalog: InterfaceCatalog()) {
      opened.append($0)
    }
    await work.reload()
    await work.perform(.edit, on: entry)
    #expect(work.entries.isEmpty && opened.isEmpty)
    await personal.reload()
    #expect(personal.entries == [entry] && personal.drafts.isEmpty)
    personal.folder = .outbox
    await personal.perform(.edit, on: entry)
    #expect(personal.entries.isEmpty && personal.folder == nil)
    #expect(opened == [entry.draft] && personal.drafts == opened)
    await work.reload()
    #expect(work.drafts.isEmpty && vault.submissions.isEmpty)
  }

  @Test @MainActor func macOutgoingTextIncludesTableCells() throws {
    let cell = #"{"blocks":[{"kind":"paragraph","spans":[{"text":"CELL"}]}]}"#
    func row(_ a: String, _ b: String) -> String {
      "[" + [a, b].map { cell.replacing("CELL", with: $0) }.joined(separator: ",") + "]"
    }
    let table = #"{"kind":"table","rows":["# + row("Day", "Room") + "," + row("Monday", "4") + "]}"
    let block = try JSONDecoder().decode(Draft.Block.self, from: Data(table.utf8))
    #expect(Outgoing.text(block) == "Day\tRoom\nMonday\t4")
  }
#endif

@Test @MainActor func aliasesBelongToOneActiveMailboxIncarnation() async throws {
  let vault = DeliveryFixture()
  let outbox = vault.reopen()
  let draft = try vault.draft()
  let scope = MailboxScope(
    account: vault.accountID, connection: draft.connection,
    epoch: vault.epoch, generation: vault.generation, profile: "personal")
  vault.verifiedAliases = ["alias@example.org"]
  let choices = try await outbox.aliases(in: scope)
  #expect(
    choices.current == [Draft.Sender(connection: draft.connection, address: "alias@example.org")])
  #expect(choices.known.map(\.address) == ["alias@example.org", "withdrawn@example.org"])
  // Nothing asks Gmail for the list before the time it named.
  let gmail = Gmail(count: 1), waits = GmailWaits()
  let limited = MailboxWorker(mailbox: gmail, profile: "personal", waits: waits)
  waits.pause(gmail.scope, until: 4_102_444_800_000, at: 0)
  outbox.activeMailbox = { $0 == scope ? limited : nil }
  await #expect(throws: MailboxFailure.gmailLimit(until: 4_102_444_800_000)) {
    try await outbox.aliases(in: scope)
  }
  vault.epoch = "replaced"
  await #expect(throws: DraftFailure.stale) { try await outbox.aliases(in: scope) }
}

@Test(arguments: [DeliveryProvider.gmail, .microsoft], [false, true])
@MainActor func queuedAliasRetainsItsAddressOrFailsClosed(
  provider: DeliveryProvider, withdrawn: Bool
) async throws {
  let vault = DeliveryFixture()
  vault.provider = provider
  var draft = try vault.draft()
  draft.from = "alias@example.org"
  vault.verifiedAliases = [draft.from]
  let entry = try await vault.admit(draft)
  if withdrawn { vault.verifiedAliases = [] }
  vault.time = entry.sendAt + 1
  let remaining = try await vault.run()
  if withdrawn {
    #expect(remaining?.state == .failed && remaining?.problem == .mailbox)
    #expect(vault.submissions.isEmpty && vault.claims.isEmpty)
  } else {
    #expect(remaining == nil)
    #expect(vault.submissions.count == 1)
    #expect(
      vault.submissions.first?.segments.first?.text?.hasPrefix("From: alias@example.org\r\n")
        == true)
  }
}

@Test(arguments: [false, true])
@MainActor func renamedMailboxCannotSubmitEvenIfTheOldAddressIsAnAlias(alias: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .gmail
  var draft = try vault.draft()
  if alias { draft.from = "alias@example.org" }
  vault.verifiedAliases = [draft.from]
  let entry = try await vault.admit(draft)
  vault.primaryAddress = "renamed@example.org"
  vault.time = entry.sendAt
  let remaining = try await vault.run()
  #expect(remaining?.state == .failed && remaining?.problem == .mailbox)
  #expect(vault.submissions.isEmpty && vault.claims.isEmpty)
}

@Test(arguments: [false, true])
@MainActor func gmailAliasRefusalStopsBeforeAndAfterClaim(afterClaim: Bool) async throws {
  let vault = DeliveryFixture()
  vault.provider = .gmail
  var draft = try vault.draft()
  draft.from = "alias@example.org"
  vault.verifiedAliases = [draft.from]
  let entry = try await vault.admit(draft)
  if afterClaim {
    vault.afterClaim = { vault.aliasError = .authorizationRequired }
  } else {
    vault.aliasError = .authorizationRequired
  }
  vault.time = entry.sendAt
  let remaining = try await vault.run()
  #expect(remaining?.state == .failed && remaining?.problem == .authorization)
  #expect(vault.submissions.isEmpty && vault.claims.count == (afterClaim ? 1 : 0))
}

@Test @MainActor func withdrawingAnAliasDuringGraphPreparationStopsSubmission() async throws {
  let vault = DeliveryFixture()
  var draft = try vault.largeGraphDraft()
  draft.from = "alias@example.org"
  vault.verifiedAliases = [draft.from]
  let entry = try await vault.admit(draft)
  vault.onPrepare = { vault.verifiedAliases = [] }
  vault.time = entry.sendAt
  let remaining = try await vault.run()
  #expect(remaining?.state == .failed && remaining?.problem == .mailbox)
  #expect(vault.preparations.count == 1 && vault.submissions.isEmpty)
}

@Test @MainActor func retryAfterPeerAdmissionCannotSendAConflictCopy() async throws {
  #if os(macOS)
    _ = NSApplication.shared
  #endif
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault)
  let processor = OutboxProcessor(repository, delivery: vault, now: { vault.time })
  let draft = try vault.draft()
  _ = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  let peer = try await repository.open(id: draft.id, profile: "personal")
  let sender = Draft.Sender(connection: draft.connection, address: draft.from)
  let model = ComposerModel(session: first, senders: [sender]) { revision in
    _ = try await processor.admit(revision, profile: "personal")
  }
  model.editor.mount()
  model.edit { $0.subject = "Same correction" }
  try await first.checkpoint()
  try peer.edit(first.value)
  let saved = try await peer.save()
  vault.beforeRead = { _ = try await processor.admit(saved, profile: "personal") }
  await model.perform(.send)
  await model.perform(.send)
  vault.time = 10_000
  _ = try await vault.run()
  #expect(vault.claims == [draft.id])
  #expect(vault.submissions.count == 1)
  await model.perform(.send)
  #expect(!model.closed && model.draft.id == draft.id)
  await model.perform(.save)
  #expect(model.closed && model.draft.conflict == true && model.draft.id != draft.id)
}

@Test(arguments: [true, false]) @MainActor
func retryAfterSyncCannotDuplicateDelivery(syncDuringAdmission: Bool) async throws {
  #if os(macOS)
    _ = NSApplication.shared
  #endif
  let remote = DeliveryFixture()
  let author = DraftRepository(remote)
  let local = DeliveryFixture()
  let repository = DraftRepository(local)
  let processor = OutboxProcessor(repository, delivery: local, now: { local.time })
  var draft = try remote.draft()
  _ = try await author.create(draft, profile: "personal")
  try await author.synchronize()
  local.cloud = remote.cloud
  try await repository.synchronize()
  let session = try await repository.open(id: draft.id, profile: "personal")
  let peer = try await author.open(id: draft.id, profile: "personal")
  draft.subject = "Same correction"
  try peer.edit(draft)
  try session.edit(draft)
  let outbox = OutboxProcessor(author, delivery: remote, now: { remote.time })
  let entry = try await outbox.admit(peer.save(), profile: "personal")
  remote.time = entry.sendAt
  _ = try await remote.run()
  try await author.synchronize()
  local.cloud = remote.cloud
  if !syncDuringAdmission { local.access = .authorizationRequired }
  let sender = Draft.Sender(connection: draft.connection, address: draft.from)
  func composer(_ session: DraftSession) -> ComposerModel {
    let model = ComposerModel(session: session, senders: [sender]) { revision in
      if syncDuringAdmission { try await repository.synchronize() }
      _ = try await processor.admit(revision, profile: "personal")
    }
    model.editor.mount()
    return model
  }
  let model = composer(session)
  await model.perform(.send)
  var movedPeer: ComposerModel?
  if !syncDuringAdmission {
    #expect(model.problem == .send)
    local.access = .verified
    let other = composer(try await repository.open(id: draft.id, profile: "personal"))
    try await repository.synchronize()
    await other.perform(.send)
    #expect(other.notice == .moved && !other.closed)
    movedPeer = other
  }
  #expect(model.draft.id != draft.id && model.draft.conflict == true)
  #expect(model.notice == .moved && model.sendProblem == .moved)
  await model.perform(.send)
  local.time = entry.sendAt
  _ = try await local.run()
  #expect(remote.claims + local.claims == [draft.id])
  #expect(remote.submissions.count + local.submissions.count == 1)
  #expect(!model.closed)
  await model.perform(.save)
  #expect(model.closed)
  let reopened = try await repository.open(id: model.draft.id, profile: "personal")
  #expect(reopened.value.subject == draft.subject && composer(reopened).sendProblem == nil)
  if let movedPeer {
    var updated = reopened.value
    updated.subject = "Changed in another window"
    try reopened.edit(updated)
    _ = try await reopened.save()
    await movedPeer.perform(.close)
    #expect(movedPeer.closed && movedPeer.draft.subject == draft.subject)
    #expect(try await repository.list(profile: "personal").first?.draft.subject == updated.subject)
  }
}

@Test @MainActor func unchangedEditorCannotSendAnotherWindowsRecipients() async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault)
  let original = try vault.draft()
  _ = try await repository.create(original, profile: "personal")
  let first = try await repository.open(id: original.id, profile: "personal")
  let second = try await repository.open(id: original.id, profile: "personal")
  var changed = original
  changed.to[0].address = "different@example.org"
  try second.edit(changed)
  _ = try await second.save()
  let adopted = try await first.save()
  #expect(adopted.draft == changed)
  let processor = try repository.outbox()
  await #expect(throws: DraftFailure.stale) {
    try await processor.admit(adopted, profile: "personal")
  }
  #expect(try await processor.list(profile: "personal").isEmpty)
}

@Test @MainActor func undoDeadlineDoesNotRetryOtherMessages() async throws {
  let vault = DeliveryFixture()
  let first = try await vault.admit()
  vault.time = 1_000
  let second = try await vault.admit()
  vault.time = first.sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  vault.answer = .response(GmailReply(status: 429, body: "{}"))
  await processor.resume()
  vault.time = second.sendAt
  vault.answer = .unknown
  await processor.processDue()
  #expect(vault.submissions == [first.message, second.message])
  #expect(vault.checks == 1)
  vault.time = first.sendAt + 30_000
  vault.answer = .response(GmailReply(status: 200, body: "{}"))
  await processor.processDue()
  #expect(vault.submissions == [first.message, second.message, first.message])
  #expect(vault.checks == 1)
}

@Test(arguments: [true, false]) @MainActor
func resumeBeforeClaimOrHandoffSettles(duringClaim: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  func interrupt() {
    vault.afterClaim = nil
    vault.interrupt = nil
    processor.pause()
    Task.immediate { await processor.resume() }
  }
  if duringClaim {
    vault.afterClaim = { interrupt() }
  } else {
    vault.interrupt = { text in
      if text.contains("\"sending\"") { interrupt() }
      return false
    }
  }
  await processor.resume()
  #expect(vault.claims == [entry.id] && vault.submissions == [entry.message])
  #expect(try await processor.list(profile: "personal").isEmpty)
}

@Test @MainActor func checkAgainDuringAnotherSubmissionRevisitsSkippedUnknown() async throws {
  let vault = DeliveryFixture()
  let first = try await vault.admit()
  vault.time = first.sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  // Join the initial inconclusive lookup, then the second submission.
  // The first trigger coalesces. The second needs a fresh Sent check.
  let boundary = try #require(first.boundary)
  vault.onRequest = {
    guard vault.checks == 1 else { return }
    if vault.submissions.count == 2 { vault.evidence = [boundary] }
    Task.immediate { await processor.resume() }
  }
  defer { vault.onRequest = nil }
  vault.answer = .unknown
  await processor.resume()
  #expect(vault.checks == 1)
  let second = try await vault.admit()
  vault.time = second.sendAt
  vault.answer = .response(GmailReply(status: 200, body: "{}"))
  await processor.processDue()
  #expect(vault.submissions == [first.message, second.message] && vault.checks == 2)
  #expect(try await processor.list(profile: "personal").isEmpty)
}

@Test @MainActor func tryAgainIsWithdrawnWhenARunningCheckFindsTheOriginal() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  vault.time = try await vault.admit().sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let unknown = try #require(try await processor.list(profile: "personal").first)
  #expect(unknown.state == .unknown && vault.checks == 1)
  var retried: OutboxEntry?
  vault.duringCheck = {
    retried = try await processor.retry(unknown, profile: "personal", acknowledgingUnknown: true)
      .entry.get()
    // A second window that still shows the message answers the same question.
    await #expect(throws: DraftFailure.unavailable) {
      try await processor.retry(unknown, profile: "personal", acknowledgingUnknown: true)
    }
    vault.evidence = [try #require(unknown.boundary)]
  }
  await processor.resume()
  let next = try #require(retried)
  #expect(next.state == .waiting && next.id != unknown.id)
  let document = try await processor.repository.read().document
  #expect(try document.entries.isEmpty && document.drafts.isEmpty)
  #expect(try document.hasDelivery(next.id))
  vault.time = next.sendAt + 1
  await processor.processDue()
  #expect(vault.submissions == [unknown.message])
}

// The device can lock between the write and the read that looks for it.
@Test(.hangLimit, arguments: [true, false]) @MainActor
func aSendWithoutAnAnswerFromStorageIsSentOnlyIfItWasSaved(saved: Bool) async throws {
  let vault = DeliveryFixture()
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let revision = try await processor.repository.create(vault.draft(), profile: "personal")
  vault.lostWrite = saved
  vault.interrupt = { _ in
    vault.interrupt = nil
    // The Undo Send Window passes, so the timer needs no wait.
    vault.time += 10_000
    vault.beforeRead = { throw DraftFailure.unavailable }
    return true
  }
  await #expect(throws: UnconfirmedSend.self) {
    try await processor.admit(revision, profile: "personal")
  }
  if saved {
    while try await !processor.list(profile: "personal").isEmpty {
      try await Task.sleep(for: .milliseconds(1))
    }
    await #expect(throws: DraftFailure.stale) {
      try await processor.admit(revision, profile: "personal")
    }
  } else {
    #expect(try await processor.repository.read().document.drafts == [revision.draft])
  }
  await processor.processDue()
  #expect(vault.submissions.count == (saved ? 1 : 0))
}

@Test @MainActor func tryAgainWithoutAnAnswerFromStorageIsWithdrawnWhenTheOriginalWasSent()
  async throws
{
  let vault = DeliveryFixture()
  vault.answer = .unknown
  vault.time = try await vault.admit().sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let unknown = try #require(try await processor.list(profile: "personal").first)
  vault.duringCheck = {
    vault.lostWrite = true
    vault.interrupt = { text in
      guard text.contains("\"waiting\"") else { return false }
      vault.interrupt = nil
      vault.beforeRead = { throw DraftFailure.unavailable }
      return true
    }
    let retried = try await processor.retry(
      unknown, profile: "personal", acknowledgingUnknown: true)
    #expect(throws: UnconfirmedSend.self) { try retried.entry.get() }
    vault.evidence = [try #require(unknown.boundary)]
  }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").isEmpty)
  vault.time += 10_001
  await processor.processDue()
  #expect(vault.submissions == [unknown.message])
}

// SMTP refuses such an address before the mail server sees it, so waiting could never send it.
@Test(
  arguments: [
    String(repeating: "a", count: 65) + "@example.org", "pat@example.xn--p1ai", "from@example.org",
  ], [SessionMailbox.Access.verified, .cached]) @MainActor
func mailWithAnAddressThatSMTPCannotCarryNeverWaitsAsOffline(
  address: String, access: SessionMailbox.Access
) async throws {
  #expect(DraftAccess.carries(address) == (address == "from@example.org"))
  let vault = DeliveryFixture()
  vault.provider = .imap
  var draft = try vault.draft()
  let own = draft.from == address
  if !own { draft.cc = [.init(address, name: "Pat")] }
  // An earlier version let it into the Outbox.
  let waiting = try await vault.admit(draft)
  vault.uncarried = [address]
  // A cached mailbox cannot be verified while the device is offline.
  vault.access = access
  vault.time = waiting.sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let failed = try #require(try await processor.list(profile: "personal").first)
  #expect(failed.state == .failed && failed.problem == .refused && vault.submissions.isEmpty)
  let expected = own ? UncarriedAddress.sender : .recipients([address])
  #expect(processor.uncarried(failed) == expected)
  let retried = try await processor.retry(failed, profile: "personal")
  #expect(throws: expected) { try retried.entry.get() }
  let document = try await processor.repository.read().document
  #expect(try document.entries.isEmpty && document.drafts == [retried.draft])
}

@Test @MainActor func aPassPausedDuringTheAliasCheckRequestsNoClaim() async throws {
  let vault = DeliveryFixture()
  vault.primaryAddress = "primary@example.org"
  vault.verifiedAliases = ["from@example.org"]
  vault.time = try await vault.admit().sendAt
  let processor = vault.reopen()
  vault.onAliases = { processor.pause() }
  await processor.resume()
  let entry = try #require(try await processor.list(profile: "personal").first)
  #expect(entry.state == .queued && entry.claim == nil && vault.claims.isEmpty)
}

// An alias is checked with the provider, which must not hide an address to correct while offline.
@Test @MainActor func anOfflineAliasStillNamesTheAddressThatSMTPCannotCarry() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  vault.access = .cached
  vault.primaryAddress = "primary@example.org"
  vault.uncarried = ["to@example.org"]
  await #expect(throws: UncarriedAddress.recipients(["to@example.org"])) {
    try await vault.admit()
  }
}

@Test @MainActor func completedTryAgainsLeaveNoRetainedMessages() async throws {
  let vault = DeliveryFixture()
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  for _ in 1...12 {
    vault.answer = .response(GmailReply(status: 400, body: "{}"))
    vault.time = try await vault.admit().sendAt
    await processor.processDue()
    let failed = try #require(try await processor.list(profile: "personal").first)
    #expect(failed.state == .failed)
    let next = try await processor.retry(failed, profile: "personal").entry.get()
    // No Sent check was running, so nothing can still find the original.
    #expect(processor.replaced.isEmpty)
    // A second window that still shows the message cannot repeat it.
    await #expect(throws: DraftFailure.self) {
      try await processor.retry(failed, profile: "personal")
    }
    #expect(try await processor.list(profile: "personal") == [next])
    vault.answer = .response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
    vault.time = next.sendAt
    await processor.processDue()
    #expect(try await processor.list(profile: "personal").isEmpty)
    #expect(processor.replaced.isEmpty)
  }
  #expect(vault.submissions.count == 24)
}

enum RunningCheck: CaseIterable {
  case inconclusive, receiptRefused, receiptUnacknowledged, attemptEdited, outboxReplaced
}

@Test(arguments: RunningCheck.allCases) @MainActor
func tryAgainKeepsTheOriginalOnlyWhileARunningCheckMatters(_ check: RunningCheck) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  vault.time = try await vault.admit().sendAt
  var processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let unknown = try #require(try await processor.list(profile: "personal").first)
  var retried: OutboxEntry?
  vault.duringCheck = {
    retried = try await processor.retry(unknown, profile: "personal", acknowledgingUnknown: true)
      .entry.get()
    #expect(processor.replaced.count == 1)
    if check == .inconclusive {
      // The pass that follows this check at once has no use for the original either.
      vault.beforeRead = { #expect(processor.replaced.isEmpty) }
      Task.immediate { await processor.resume() }
      return
    }
    vault.evidence = [try #require(unknown.boundary)]
    vault.lostWrite = check == .receiptUnacknowledged
    vault.interrupt = { $0.contains("\"sentAt\"") }
  }
  await processor.resume()
  vault.interrupt = nil
  let next = try #require(retried)
  if check == .inconclusive {
    #expect(vault.beforeRead == nil && processor.replaced.isEmpty)
    vault.answer = .response(GmailReply(status: 200, body: "{}"))
    vault.time = next.sendAt
    await processor.processDue()
    #expect(vault.submissions == [unknown.message, next.message])
    return
  }
  // The receipt still has to be saved, or its save confirmed. A removal can discard both messages
  // meanwhile, so neither is kept.
  #expect(processor.replaced.count == 1)
  var kept = ""
  dump(processor.replaced, to: &kept)
  #expect(!kept.contains(unknown.draft.from) && !kept.contains(next.draft.from))
  // A removal tells the new attempt as sent, as the message that it repeats was.
  let told = try await processor.repository.unsent(
    of: next.draft.connection, known: processor.known)
  #expect(
    told.messages.map(\.outcome) == (check == .receiptUnacknowledged ? [] : [.unfiled]))
  if check == .attemptEdited { _ = try await processor.undo(next, profile: "personal") }
  vault.time += 30_000
  if check == .outboxReplaced {
    let previous = processor
    previous.pause()
    processor = vault.reopen()
    processor.keepAnswers(of: previous)
    await processor.resume()
  } else {
    await processor.processDue()
  }
  #expect(processor.replaced.isEmpty)
  let document = try await processor.repository.read().document
  #expect(try document.entries.isEmpty)
  #expect(try document.hasDelivery(next.id) == (check != .attemptEdited))
  #expect(vault.submissions == [unknown.message])
}

@Test @MainActor func aRefusedTryAgainKeepsANewerOneThatACheckConfirms() async throws {
  let vault = DeliveryFixture()
  let processor = vault.reopen()
  defer { processor.pause() }
  // A message that fails before its claim keeps its Draft ID in the next attempt.
  vault.time = try await vault.admit().sendAt
  vault.access = .authorizationRequired
  await processor.resume()
  let failed = try #require(try await processor.list(profile: "personal").first)
  vault.access = .verified
  let second = try await processor.retry(failed, profile: "personal").entry.get()
  #expect(second.id == failed.id)
  vault.answer = .unknown
  vault.time = second.sendAt
  await processor.processDue()
  let unknown = try #require(try await processor.list(profile: "personal").first)
  #expect(unknown.state == .unknown)
  vault.duringCheck = {
    // A window that still shows the first message asks while another retries the second.
    vault.beforeRead = {
      _ = try await processor.retry(unknown, profile: "personal", acknowledgingUnknown: true)
        .entry.get()
    }
    await #expect(throws: DraftFailure.stale) {
      try await processor.retry(failed, profile: "personal")
    }
    vault.evidence = [try #require(unknown.boundary)]
  }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").isEmpty && processor.replaced.isEmpty)
  #expect(vault.submissions == [unknown.message])
}

enum OutboxRecovery: CaseIterable {
  case edit, retry, delete

  @MainActor func perform(on entry: OutboxEntry, with processor: OutboxProcessor) async throws {
    switch self {
    case .edit:
      _ = try await processor.undo(entry, profile: "personal", acknowledgingUnknown: true)
    case .retry:
      _ = try await processor.retry(entry, profile: "personal", acknowledgingUnknown: true)
    case .delete:
      try await processor.delete(entry, profile: "personal", acknowledgingUnknown: true)
    }
  }
}

@Test(arguments: OutboxRecovery.allCases, [false, true]) @MainActor
func confirmedSendWithARefusedReceiptCannotBeRecovered(
  _ recovery: OutboxRecovery, confirmedMeanwhile: Bool
) async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  vault.time = try await vault.admit().sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let unknown = try #require(try await processor.list(profile: "personal").first)
  #expect(unknown.state == .unknown && vault.checks == 1)
  vault.evidence = [try #require(unknown.boundary)]
  vault.interrupt = { $0.contains("\"sentAt\"") }
  // The answer can also arrive after the person chose, while the action reads the Outbox.
  if confirmedMeanwhile {
    vault.beforeRead = { await processor.resume() }
  } else {
    await processor.resume()
  }
  await #expect(throws: DraftFailure.self) {
    try await recovery.perform(on: unknown, with: processor)
  }
  #expect(vault.checks == 2)
  #expect(try await processor.list(profile: "personal") == [unknown])
  let told = try await processor.repository.unsent(
    of: unknown.draft.connection, known: processor.known)
  #expect(told.messages.map(\.outcome) == [.unfiled])
  vault.interrupt = nil
  vault.time += 30_000
  await processor.processDue()
  let document = try await processor.repository.read().document
  #expect(try document.entries.isEmpty && document.drafts.isEmpty)
  #expect(try document.sent.map(\.id) == [unknown.id])
  #expect(vault.submissions == [unknown.message])
}

@Test(arguments: OutboxRecovery.allCases) @MainActor
func acceptedSMTPSendWithARefusedWriteCannotBeRecovered(_ recovery: OutboxRecovery) async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  vault.time = try await vault.admit().sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  vault.interrupt = { [weak vault] _ in vault?.submissions.isEmpty == false }
  await processor.resume()
  vault.interrupt = nil
  // A competing account lifetime has no answer, so it marks the stored message unknown.
  // The first processor still holds the answer and must refuse. A relaunch would lose it.
  let unknown = try #require(try await vault.run())
  #expect(unknown.state == .unknown)
  // A removal tells it as sent, and asks again when the answer came after its question.
  let told = try await processor.repository.unsent(
    of: unknown.draft.connection, known: processor.known)
  #expect(told.messages.map(\.outcome) == [.unfiled])
  #expect(told.messages != [UnsentMail.Message(unknown)])
  await #expect(throws: DraftFailure.self) {
    try await recovery.perform(on: unknown, with: processor)
  }
  // This saves the acceptance and files the Sent copy, but the fixture loses the append's reply.
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.state == .filing)
  // This finds the filed copy and saves the receipt.
  await processor.resume()
  let document = try await processor.repository.read().document
  #expect(try document.entries.isEmpty && document.drafts.isEmpty)
  #expect(try document.sent.map(\.id) == [unknown.id])
  #expect(vault.submissions == [unknown.message])
}

@Test @MainActor func frozenHeadersAndListMarkupPreserveTheEdit() async throws {
  let vault = DeliveryFixture()
  var draft = try vault.draft()
  draft.subject = String(repeating: "é", count: 22) + "x"
  draft.to[0].name = draft.subject
  draft.body = try JSONDecoder().decode(
    [Draft.Block].self,
    from: Data(
      """
      [{"kind":"numbered","indent":1,"spans":[{"text":"first"}]},
       {"kind":"numbered","indent":1,"spans":[{"text":"second"}]}]
      """.utf8))
  let entry = try await vault.admit(draft)
  let wire = try #require(entry.message.segments.first?.text)
  let lines = wire.components(separatedBy: "\r\n")
  #expect(lines.filter { $0.contains("=?UTF-8?B?") }.allSatisfy { $0.utf8.count <= 76 })
  let bodies = wire.components(separatedBy: "Content-Transfer-Encoding: base64\r\n\r\n").dropFirst()
    .compactMap { $0.components(separatedBy: "\r\n--").first }
    .compactMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
    .map { String(decoding: $0, as: UTF8.self) }
  #expect(bodies.first == "1. first\r\n2. second")
  #expect(bodies.last?.contains("<body><ol><li>first</li><li>second</li></ol>") == true)
  draft.subject = "=?UTF-8?B?SGVsbG8=?="
  draft.id = .unique()
  let literal = try await vault.admit(draft)
  let encoded = Data(draft.subject.utf8).base64EncodedString()
  #expect(literal.message.segments.first?.text?.contains("Subject: =?UTF-8?B?\(encoded)?=") == true)
}

@Test(arguments: [true, false]) @MainActor
func lostTombstoneCannotDeleteARestoredDraft(readmitDuringPush: Bool) async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault)
  let processor = OutboxProcessor(repository, delivery: vault, now: { vault.time })
  defer { processor.pause() }
  let original = try vault.draft()
  _ = try await repository.create(original, profile: "personal")
  try await repository.synchronize()
  let saved = try #require(try await repository.list(profile: "personal").first)
  let entry = try await processor.admit(saved, profile: "personal")
  vault.time = entry.sendAt
  vault.access = .cached
  await processor.resume()
  let queued = try #require(try await processor.list(profile: "personal").first)
  if readmitDuringPush {
    vault.beforePush = {
      _ = try await processor.undo(queued, profile: "personal")
      let restored = try #require(try await repository.list(profile: "personal").first)
      let waiting = try await processor.admit(restored, profile: "personal")
      #expect(try await processor.undo(waiting, profile: "personal") == restored.draft)
    }
  }
  vault.loseReply = true
  await #expect(throws: DraftFailure.unavailable) { try await repository.synchronize() }
  if !readmitDuringPush { _ = try await processor.undo(queued, profile: "personal") }
  let restored = try #require(try await repository.list(profile: "personal").first?.draft)
  try await repository.synchronize()
  #expect(try await repository.list(profile: "personal").map(\.draft) == [restored])
  #expect(vault.cloud[original.id]?.draft == nil && vault.cloud[restored.id]?.draft != nil)
}

@Test @MainActor func atomicAdmissionAndUndoKeepTheVerifiedDraft() async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault)
  let outbox = try repository.outbox()
  let original = try vault.draft()
  let first = try await repository.create(original, profile: "personal")
  let editor = try await repository.open(id: original.id, profile: "personal")
  var edit = original
  let asset = DraftAsset(name: "plan.txt", type: "text/plain")
  edit.subject = "Final\r\nBcc: other@example.org"
  edit.attachments = [asset]
  try editor.edit(edit)
  let bytes = Data(repeating: 12, count: 80)
  try await editor.complete(asset, bytes: bytes)
  let revision = try await editor.save()
  try await editor.close()
  await #expect(throws: DraftFailure.stale) { try await outbox.admit(first, profile: "personal") }
  vault.stored[asset.id] = nil
  await #expect(throws: DraftFailure.missingAsset) {
    try await outbox.admit(revision, profile: "personal")
  }
  vault.stored[asset.id] = bytes
  vault.interrupt = { _ in true }
  await #expect(throws: DraftFailure.unavailable) {
    try await outbox.admit(revision, profile: "personal")
  }
  #expect(try await outbox.list(profile: "personal").isEmpty)
  #expect(try await repository.list(profile: "personal").first?.draft == revision.draft)
  vault.lostWrite = true
  let entry = try await outbox.admit(revision, profile: "personal")
  #expect(try await repository.list(profile: "personal").isEmpty)
  #expect(try await outbox.list(profile: "work").isEmpty)
  #expect(vault.retained.contains(asset.id))
  let wire = entry.message.segments.map {
    $0.text ?? bytes.base64EncodedString(options: .lineLength76Characters)
  }.joined()
  #expect(!wire.contains("\r\nBcc:") && wire.utf8.count == entry.message.size)
  let scope = MailboxScope(account: "test", connection: "gmail", epoch: nil, generation: "first")
  let id = IMAPMessageID(scope: scope, folder: "Sent", uidValidity: 1, uid: 1)
  let parsed = try MIMEMessage(MIMEInput(message: id, bytes: Data(wire.utf8)))
  let file = try #require(try parsed.attachments().first)
  #expect(try parsed.download(file) == bytes)
  vault.lostWrite = false
  await #expect(throws: DraftFailure.unavailable) {
    try await outbox.undo(entry, profile: "personal")
  }
  #expect(try await vault.reopen().list(profile: "personal") == [entry])
  vault.interrupt = nil
  #expect(try await outbox.undo(entry, profile: "personal") == revision.draft)
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
}

// Two windows have the same text. One sends it, but the device locks before storage answers. The Drafts
// may still be unreadable when the other window's text is taken over.
@Test(arguments: [false, true]) @MainActor
func sentTextDoesNotReturnFromAnotherWindowAfterALostReply(unreadable: Bool) async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let outbox = OutboxProcessor(repository, delivery: vault, now: { vault.time })
  defer { outbox.pause() }
  let saved = try vault.draft()
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  let second = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Sent"
  try first.edit(edit)
  try second.edit(edit)
  let revision = try await second.save()
  vault.lostWrite = true
  vault.interrupt = { _ in
    vault.beforeRead = { throw SessionFailure.locked }
    return true
  }
  await #expect(throws: UnconfirmedSend.self) {
    try await outbox.admit(revision, profile: "personal")
  }
  vault.interrupt = nil
  let next = DraftRepository(vault, automaticSync: false)
  next.keepAssets(of: repository)
  if unreadable { vault.beforeRead = { throw DraftFailure.unavailable } }
  next.adopt([try #require(first.retire(edit))], replacing: repository)
  if !unreadable { #expect(await next.finishAdopting()) }
  for opened in [next, DraftRepository(vault, automaticSync: false)] {
    #expect(try await opened.recovered(profile: "personal").isEmpty)
    #expect(try await opened.list(profile: "personal").isEmpty)
  }
}

// A window's text outlived a Send and was restored. Undo brings the Draft back, and another window
// sends the same text. The app can end right after that Send, and storage may refuse to remove the
// record of the restored text. The editor with that text can have another sender and its signature,
// while the sent message has a signature that was typed.
@Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
func textSentAfterAnUndoDoesNotReturnFromARestoredWindow(refused: Bool, signed: Bool) async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let outbox = OutboxProcessor(repository, delivery: vault, now: { vault.time })
  defer { outbox.pause() }
  let saved = try vault.draft()
  _ = try await repository.create(saved, profile: "personal")
  let first = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Sent later"
  if signed { (edit.connection, edit.signatureEdit) = ("two", .unedited) }
  try first.edit(edit)
  let listed = try #require(try await repository.list(profile: "personal").first)
  let waiting = try await outbox.admit(listed, profile: "personal")
  repository.adopt([try #require(first.retire())])
  #expect(try await repository.recovered(profile: "personal") == [edit])
  let restored = try await repository.open(id: saved.id, profile: "personal", restoring: true)
  #expect(try await outbox.undo(waiting, profile: "personal").id == saved.id)
  let second = try await repository.open(id: saved.id, profile: "personal")
  if signed {
    edit.connection = saved.connection
    (edit.signature, edit.signatureEdit) = (Draft.paragraphs("Typed"), .edited)
    vault.removedMailboxes = ["two"]
  }
  try second.edit(edit)
  let revision = try await second.save()
  vault.refuseForget = refused
  _ = try await outbox.admit(revision, profile: "personal")
  #expect(
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal").isEmpty)
  #expect(try await repository.list(profile: "personal").isEmpty)
  try await restored.checkpoint()
  #expect(
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal").isEmpty)
  repository.adopt([try #require(restored.retire())])
  #expect(await repository.finishAdopting())
  for opened in [repository, DraftRepository(vault, automaticSync: false)] {
    #expect(try await opened.recovered(profile: "personal").isEmpty)
  }
}

// The same, but the other window saves more text, and the app restarts before the Send.
@Test @MainActor func textSavedOverAfterAnUndoDoesNotReturnAfterARelaunch() async throws {
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault, automaticSync: false)
  let outbox = OutboxProcessor(repository, delivery: vault, now: { vault.time })
  defer { outbox.pause() }
  var draft = try vault.draft()
  let listed = try await repository.create(draft, profile: "personal")
  let first = try await repository.open(id: draft.id, profile: "personal")
  draft.subject = "Saved over"
  try first.edit(draft)
  let waiting = try await outbox.admit(listed, profile: "personal")
  repository.adopt([try #require(first.retire())])
  #expect(try await repository.recovered(profile: "personal") == [draft])
  _ = try await repository.open(id: draft.id, profile: "personal", restoring: true)
  _ = try await outbox.undo(waiting, profile: "personal")
  let second = try await repository.open(id: draft.id, profile: "personal")
  try second.edit(draft)
  _ = try await second.save()
  draft.subject = "Sent"
  try second.edit(draft)
  _ = try await second.save()

  let relaunched = DraftRepository(vault, automaticSync: false)
  let next = OutboxProcessor(relaunched, delivery: vault, now: { vault.time })
  defer { next.pause() }
  let last = try #require(try await relaunched.list(profile: "personal").first)
  _ = try await next.admit(last, profile: "personal")
  #expect(
    try await DraftRepository(vault, automaticSync: false).recovered(profile: "personal").isEmpty)
}

@Test @MainActor func undoAfterLostClaimAndBackgroundSyncDoesNotResurrectTheClaimedID() async throws
{
  let vault = DeliveryFixture()
  let repository = DraftRepository(vault)
  let processor = OutboxProcessor(repository, delivery: vault, now: { vault.time })
  defer { processor.pause() }
  let original = try vault.draft()
  _ = try await repository.create(original, profile: "personal")
  try await repository.synchronize()
  let listed = try #require(try await repository.list(profile: "personal").first)
  let waiting = try await processor.admit(listed, profile: "personal")
  try await repository.synchronize()
  #expect(vault.cloud[original.id]?.version == 1)
  #expect(try await repository.list(profile: "personal").isEmpty)
  vault.time = waiting.sendAt
  vault.afterClaim = { throw SessionFailure.offline }
  await processor.resume()
  let requested = try #require(try await processor.list(profile: "personal").first)
  await #expect(throws: DraftFailure.stale) {
    try await processor.undo(waiting, profile: "personal")
  }
  vault.lostWrite = true
  vault.interrupt = { _ in true }
  let restored = try await processor.undo(requested, profile: "personal")
  vault.interrupt = nil
  try await repository.synchronize()
  #expect(restored.id != original.id && vault.cloud[original.id]?.draft == nil)
  #expect(try await repository.list(profile: "personal").map(\.draft) == [restored])
  #expect(vault.submissions.isEmpty)
}

@Test @MainActor func gmailHandoffAcrossRestart() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = 9_999
  #expect(try await vault.run() == entry)
  #expect(vault.claims.isEmpty)
  vault.time = 10_000
  vault.access = .cached
  #expect(try await vault.run()?.state == .queued)
  #expect(vault.verifications == 1 && vault.claims.isEmpty)
  vault.access = .verified
  vault.afterClaim = { throw SessionFailure.offline }
  #expect(try await vault.run()?.claim == .requested)
  #expect(vault.submissions.isEmpty)
  vault.afterClaim = nil
  vault.interrupt = { $0.contains("\"held\"") }
  #expect(try await vault.run()?.claim == .requested)
  #expect(vault.submissions.isEmpty)
  vault.interrupt = { $0.contains("\"sending\"") }
  let held = try #require(try await vault.run())
  #expect(held.claim == .held && held.sendAt == entry.sendAt)
  #expect(vault.claims == [entry.id, entry.id, entry.id] && vault.submissions.isEmpty)
  vault.interrupt = nil
  vault.access = .authorizationRequired
  let failed = try #require(try await vault.run())
  #expect(failed.problem == .authorization && vault.submissions.isEmpty)
  let draft = try await vault.reopen().undo(failed, profile: "personal")
  #expect(draft.id != entry.id)
}

@Test @MainActor func expirationAndCompetingClaimsFenceHandoff() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  var expire: (@MainActor () -> Void)?
  let execution = DeliveryExecution(
    begin: {
      expire = $0; return 1
    }, end: { _ in })
  let processor = vault.reopen()
  execution.hold { _ in processor.pause() }
  vault.afterClaim = { expire?() }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.claim == .held)
  #expect(vault.submissions.isEmpty)
  let contender = DeliveryFixture()
  _ = try await contender.admit(entry.draft)
  contender.time = entry.sendAt
  contender.claimedElsewhere = true
  #expect(try await contender.run()?.problem == .claimed)
  #expect(contender.claims == [entry.id] && contender.submissions.isEmpty)
  vault.interrupt = { text in
    if text.contains("\"sending\"") { processor.pause() }
    return false
  }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.state == .queued)
  #expect(vault.submissions.isEmpty)
  vault.interrupt = nil
  #expect(try await vault.run() == nil)
  #expect(try await vault.run() == nil)
  #expect(vault.submissions == [entry.message] && vault.claims == [entry.id])
}

@Test(arguments: [true, false]) @MainActor
func interruptedHandoffOnlyChecksSent(afterRequest: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  vault.lostWrite = !afterRequest
  vault.interrupt = { $0.contains(afterRequest ? "\"sentAt\"" : "\"sending\"") }
  #expect(try await vault.run()?.state == .sending)
  vault.interrupt = nil
  vault.access = .cached
  #expect(try await vault.run()?.state == .unknown)
  #expect(vault.checks == 0)
  vault.access = .verified
  let boundary = try #require(entry.boundary)
  vault.evidence = [boundary, boundary]
  #expect(try await vault.run()?.state == .unknown)
  vault.evidence = ["other", boundary]
  #expect(try await vault.run() == nil)
  #expect(try await vault.run() == nil)
  #expect(vault.checks == 2 && vault.submissions.count == (afterRequest ? 1 : 0))
}

// A reader takes the first boundary. A Sent copy proves delivery only when it names one.
@Test(arguments: [#""; boundary="other"#, #""; boundary=other one; note=""#])
@MainActor func conflictingSentBoundariesNeitherConfirmNorResend(conflict: String) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let boundary = try #require(entry.boundary)
  vault.time = entry.sendAt
  vault.answer = .unknown
  vault.evidence = [boundary + conflict]
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.state == .unknown)
  #expect(vault.checks == 1 && vault.submissions == [entry.message])
  vault.evidence.append(boundary)
  await processor.resume()
  #expect(try await processor.list(profile: "personal").isEmpty)
  #expect(vault.checks == 2 && vault.submissions == [entry.message])
}

@Test @MainActor func queuedWriteWithLostAcknowledgementStillRetriesWhenDue() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  vault.answer = .response(GmailReply(status: 429, body: "{}"))
  vault.lostWrite = true
  vault.interrupt = { [weak vault] _ in vault?.submissions.isEmpty == false }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.state == .queued)
  vault.interrupt = nil
  vault.answer = .response(GmailReply(status: 200, body: "{}"))
  vault.time += 30_000
  await processor.processDue()
  #expect(vault.submissions == [entry.message, entry.message] && vault.claims == [entry.id])
  #expect(try await processor.list(profile: "personal").isEmpty)
}

@Test(arguments: [200, 400, 503, 429]) @MainActor
func knownAnswerRetriesOnlyStorage(status: Int) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  let processor = vault.reopen()
  defer { processor.pause() }
  vault.answer = .response(GmailReply(status: status, body: "{}"))
  vault.interrupt = { [weak vault] _ in vault?.submissions.isEmpty == false }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.state == .sending)
  vault.interrupt = nil
  #expect(try await vault.run()?.state == .unknown)
  if status == 503 { vault.evidence = [try #require(entry.boundary)] }
  await processor.resume()
  let expected: OutboxEntry.State? =
    switch status {
    case 200, 503: nil
    case 400: .failed
    case 429: .queued
    default: .unknown
    }
  #expect(try await processor.list(profile: "personal").first?.state == expected)
  #expect(vault.submissions == [entry.message])
  if status == 429 {
    vault.answer = .response(GmailReply(status: 200, body: "{}"))
    await processor.resume()
    #expect(vault.submissions == [entry.message, entry.message] && vault.claims.count == 1)
  }
}

enum MalformedSent: CaseIterable { case graph, gmailList, gmailMessage }

// The provider may hold the message, so an unreadable lookup neither confirms nor sends it.
@Test(arguments: MalformedSent.allCases, ["<html>", "{\"value\":1,\"messages\":1}"])
@MainActor func malformedSentLookupIsInconclusiveForEveryProvider(
  lookup: MalformedSent, body: String
) async throws {
  let vault = DeliveryFixture()
  vault.provider = lookup == .graph ? .microsoft : .gmail
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  vault.answer = .unknown
  vault.graphPage = GmailReply(status: 200, body: body)
  vault.evidence = [entry.boundary ?? ""]
  vault.gmailSent = (lookup == .gmailList, body)
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  #expect(try await processor.list(profile: "personal").first?.state == .unknown)
  func lookups() -> Int { vault.checks + vault.graphQueries.count }
  #expect(lookups() == 1)
  // Like any inconclusive lookup, it waits for the next activation instead of a timer.
  vault.time += 60_000
  await processor.processDue()
  #expect(lookups() == 1)
  vault.gmailSent = nil
  vault.graphPage = GmailReply(status: 200, body: #"{"value":[{"id":"copy"}]}"#)
  await processor.resume()
  #expect(try await processor.list(profile: "personal").isEmpty)
  #expect(lookups() == 2 && vault.submissions == [entry.message])
}

@Test @MainActor func checkAgainLooksUpOnlyItsOwnMessage() async throws {
  let vault = DeliveryFixture()
  vault.time = try await vault.admit().sendAt
  vault.answer = .unknown
  let processor = vault.reopen()
  defer { processor.pause() }
  await processor.resume()
  let unknown = try #require(try await processor.list(profile: "personal").first)
  processor.pause()
  #expect(await processor.check(unknown) == .deferred)
  #expect(vault.checks == 1)
  await processor.resume()
  // Another message, which the provider did not take, waits for its next attempt.
  vault.answer = .unavailable
  vault.time = try await vault.admit().sendAt
  await processor.processDue()
  #expect(vault.submissions.count == 2 && vault.checks == 2)
  #expect(await processor.check(unknown) == .inconclusive)
  // A Sent folder that cannot be read says nothing about the message.
  vault.duringCheck = { throw MailboxFailure.unavailable }
  #expect(await processor.check(unknown) == .deferred)
  vault.evidence = [try #require(unknown.boundary)]
  #expect(await processor.check(unknown) == .confirmed)
  #expect(vault.submissions.count == 2 && vault.checks == 5)
  #expect(try await processor.list(profile: "personal").map(\.state) == [.queued])
}

@Test @MainActor func graphLostReplyRequiresOneCompleteSentItemsMatch() async throws {
  let vault = DeliveryFixture()
  vault.provider = .microsoft
  let entry = try await vault.admit()
  let messageId = try #require(entry.messageId)
  vault.time = entry.sendAt - 1
  #expect(try await vault.run() == entry)
  #expect(vault.claims.isEmpty)
  vault.time = entry.sendAt
  vault.answer = .unknown
  #expect(try await vault.run()?.state == .unknown)
  let query = try #require(vault.graphQueries.first)
  let components = try #require(URLComponents(string: query))
  #expect(components.path == "/v1.0/me/mailFolders/sentitems/messages")
  #expect(
    components.queryItems?.first(where: { $0.name == "$filter" })?.value
      == "internetMessageId eq '<\(messageId)>'")
  #expect(components.queryItems?.first(where: { $0.name == "$top" })?.value == "2")
  for page in [
    #"{"value":[{"id":"one"},{"id":"two"}]}"#,
    #"{"value":[{"id":"one"}],"@odata.nextLink":"more"}"#,
    #"{"value":[{"id":"bad/id"}]}"#,
    #"{"value":[{}]}"#,
  ] {
    vault.graphPage = GmailReply(status: 200, body: page)
    #expect(try await vault.run()?.state == .unknown)
  }
  vault.graphPage = GmailReply(status: 200, body: #"{"value":[{"id":"unique-copy="}]}"#)
  #expect(try await vault.run() == nil)
  #expect(vault.document?.contains("unique-copy=") == true)
  #expect(vault.graphQueries.count == 6 && Set(vault.graphQueries) == [query])
  #expect(vault.submissions == [entry.message] && vault.claims == [entry.id])
  #expect(vault.preparations.isEmpty && vault.checks == 0)
}

@Test @MainActor func graphLargeAttachmentPreparesOnlyAfterDurableIntent() async throws {
  let vault = DeliveryFixture()
  let draft = try vault.largeGraphDraft()
  let entry = try await vault.admit(draft)
  let messageId = try #require(entry.messageId)
  #expect(entry.message.size > 3_000_000 && entry.message.segments.count == 1)
  #expect(entry.message.segments.first?.text?.contains("multipart/alternative") == true)
  vault.time = entry.sendAt
  vault.interrupt = { $0.contains("\"deliveryCleanup\"") }
  #expect(try await vault.run()?.claim == .held)
  #expect(vault.preparations.isEmpty && vault.submissions.isEmpty)
  vault.interrupt = nil
  vault.preparation = .response(GmailReply(status: 201, body: "{}"))
  #expect(try await vault.run()?.state == .queued)
  #expect(vault.submissions.isEmpty && vault.discards.isEmpty)
  vault.preparation = .response(GmailReply(status: 201, body: #"{"id":"uploaded="}"#))
  vault.answer = .response(GmailReply(status: 202, body: ""))
  vault.onPrepare = {
    // A competing account lifetime must not replace the winning provider draft.
    #expect((try? await vault.run())?.state == .queued)
  }
  #expect(try await vault.run() == nil)
  #expect(vault.document?.contains("deliveryCleanup") == false)
  #expect(vault.preparations == [messageId, messageId] && vault.claims == [entry.id])
  #expect(vault.files.map(\.id) == draft.assets.map(\.id))
  #expect(vault.files.first?.digest == draft.attachments?.first?.digest)
  #expect(vault.sentDrafts == ["uploaded="] && vault.submissions == [entry.message])
  #expect(vault.discards.isEmpty && vault.graphQueries.isEmpty)
}

@Test(arguments: [true, false]) @MainActor
func graphEditDiscardsOnlyKnownUnsentPreparation(uncertain: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit(vault.largeGraphDraft())
  let messageId = try #require(entry.messageId)
  vault.time = entry.sendAt
  vault.discarded = false
  if uncertain {
    vault.answer = .unknown
  } else {
    vault.preparation = .response(GmailReply(status: 413, body: ""))
  }
  let pending = try #require(try await vault.run())
  #expect(pending.state == (uncertain ? .unknown : .failed))
  #expect(vault.document?.contains("deliveryCleanup") == true)
  #expect(vault.discards == (uncertain ? [] : [messageId]))
  let restored = try await vault.reopen().undo(
    pending, profile: "personal", acknowledgingUnknown: uncertain)
  #expect(restored.id != entry.id && restored.attachments == entry.draft.attachments)
  vault.discarded = true
  #expect(try await vault.run() == nil)
  #expect(vault.discards == (uncertain ? [] : [messageId, messageId]))
  #expect(vault.document?.contains("deliveryCleanup") == false)
  #expect(vault.submissions.count == (uncertain ? 1 : 0))
}

#if os(macOS)
  // The rollback client must be able to read a Swift admission, including
  // its nested MIME and exact asset offsets, without rendering it again.
  @Test(.hangLimit, arguments: [true, false]) @MainActor func maintainedClientReadsSwiftAdmission(
    graph: Bool
  ) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault)
    let outbox = OutboxProcessor(repository, delivery: vault, now: { 0 })
    var draft = graph ? try vault.largeGraphDraft() : try vault.draft()
    let image =
      #"{"id":"inline01","name":"pic.png","type":"image/png","state":"complete","size":3,"digest":"\#(String(repeating: "a", count: 64))"}"#
    vault.stored["inline01"] = Data([1, 2, 3])
    vault.retained = ["inline01"]
    draft.subject = "Résumé"
    draft.body = try JSONDecoder().decode(
      [Draft.Block].self,
      from: Data(
        """
        [{"kind":"heading1","spans":[{"text":"Heading"}]},
         {"kind":"paragraph","spans":[{"text":"a & b","marks":["bold"],"link":"https://example.org"},
           {"text":"\\ufffc","image":\(image),"width":320}]},
         {"kind":"numbered","spans":[{"text":"first"}]},{"kind":"bulleted","indent":1,"spans":[{"text":"detail"}]}]
        """.utf8))
    draft.response = try JSONDecoder().decode(
      Draft.Response.self,
      from: Data(
        """
        {"kind":"reply","message":"original","inReplyTo":"<a@example.org>","references":["<a@example.org>"],
        "thread":{"connection":"\(draft.connection)","id":"thread7"}}
        """.utf8))
    draft.quoted = try JSONDecoder().decode(
      [Draft.Block].self, from: Data(#"[{"kind":"quote","spans":[{"text":"earlier"}]}]"#.utf8))
    let revision = try await repository.create(draft, profile: "personal")
    let entry = try await outbox.admit(revision, profile: "personal")
    #expect(entry.message.threadId == "thread7")
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(
      path: "../../../../packages/mail-core")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL = root.standardizedFileURL
    process.arguments = [
      "node", "--input-type=module", "-e",
      """
      import {readFileSync} from 'node:fs'
      import {deepStrictEqual} from 'node:assert'
      import * as Schema from 'effect/Schema'
      import {OutboxEntrySchema} from './src/draft-model.ts'
      import {boundaryOf, messageIdOf, outgoingMessage} from './src/outgoing-message.ts'
      const entry = Schema.decodeUnknownSync(OutboxEntrySchema)(JSON.parse(readFileSync(0)).outbox[0])
      const boundary = boundaryOf(entry.message.segments).slice(2, -2)
      const options = {boundary, date: 0, messageId: messageIdOf(entry.message.segments)}
      const whole = outgoingMessage(entry.draft, options)
      const expected = whole.size <= 3_000_000 ? whole : {
        ...outgoingMessage(entry.draft, {...options, withoutFiles: true}), size: whole.size
      }
      deepStrictEqual(entry.message, {...expected, threadId: 'thread7'})
      """,
    ]
    let document = try #require(vault.document)
    #expect(try await process.finish(input: Data(document.utf8)).status == 0)
  }
#endif

@Test(arguments: [false, true]) @MainActor func smtpLostAppendOnlyReconcilesFiling(alias: Bool)
  async throws
{
  let vault = DeliveryFixture()
  vault.provider = .imap
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.folder("Filed", in: inbox)
  let before = await vault.server.read().revision
  var draft = try vault.draft()
  if alias {
    draft.from = "alias@example.org"
    vault.verifiedAliases = [draft.from]
  }
  draft.cc = try JSONDecoder().decode(
    [Draft.Recipient].self, from: Data(#"[{"address":"cc@example.org"}]"#.utf8))
  draft.bcc = try JSONDecoder().decode(
    [Draft.Recipient].self,
    from: Data(
      """
      [{"address":"hidden@example.org","name":"A very long recipient display name to fold this field"},
       {"address":"second@example.org"}]
      """.utf8))
  let entry = try await vault.admit(draft)
  vault.time = entry.sendAt
  let filing = try #require(try await vault.run())
  #expect(filing.state == .filing)
  vault.verifiedAliases = []
  #expect(
    vault.recipients == [
      "to@example.org", "cc@example.org", "hidden@example.org", "second@example.org",
    ])
  let text = try #require(vault.submissions.first?.segments.first?.text)
  #expect(text.hasPrefix("From: \(draft.from)\r\n"))
  #expect(!text.contains("Bcc:") && !text.contains("hidden@") && !text.contains("second@"))
  #expect(vault.appended == [entry.message])
  #expect(entry.message.segments.first?.text?.contains("Bcc:") == true)
  await #expect(throws: DraftFailure.stale) {
    try await vault.reopen().undo(filing, profile: "personal")
  }
  let restarted = vault.reopen()
  restarted.activeMailbox = { _ in worker }
  await restarted.resume()
  restarted.pause()
  #expect(try await restarted.list(profile: "personal").isEmpty)
  #expect(await vault.server.read().revision.number == before.number + 1)
  #expect(vault.submissions.count == 1 && vault.appended.count == 1)
}

@Test @MainActor func smtpUnknownRequiresOneCopy() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  vault.answer = .unknown
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  #expect(try await vault.run()?.state == .unknown)
  await vault.server.copies(2)
  #expect(try await vault.run()?.state == .unknown)
  await vault.server.copies(1)
  #expect(try await vault.run() == nil)
  #expect(vault.submissions.count == 1 && vault.appended.isEmpty)
}

@Test @MainActor func smtpRequiresAnUnambiguousDestinationAtHandoff() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let entry = try await vault.admit()
  #expect(await vault.server.closes() == 0)
  vault.time = entry.sendAt
  await vault.server.duplicateRole()
  #expect(try await vault.run()?.problem == .sentFolder)
  #expect(vault.submissions.isEmpty)
}

@Test @MainActor func smtpRemovalRetiresOnlyAcceptedMail() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  let first = try await vault.admit()
  vault.time = first.sendAt
  #expect(try await vault.run()?.state == .filing)
  let second = try await vault.admit()
  vault.time = second.sendAt
  vault.removed = true
  let failed = try #require(try await vault.run())
  #expect(failed.id == second.id && failed.problem == .mailbox)
  #expect(try await vault.reopen().list(profile: "personal").count == 1)
  vault.removed = false
  vault.epoch = "replacement"
  #expect(try await vault.run() == failed)
  #expect(vault.submissions.count == 1 && vault.appended.count == 1)
}

@Test @MainActor func mobileExpiryKeepsTheOriginalDeadlineAndClaim() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let processor = vault.reopen()
  var expire: (@MainActor () -> Void)?
  var allowed = false
  let runtime = RefreshCoordinator(
    outbox: processor, workers: [],
    hold: {
      expire = $0; return allowed
    },
    release: { expire = nil }, route: { _ in nil }, reconcile: { _ in }, retryDelay: .zero)
  defer { runtime.retire() }
  vault.time = entry.sendAt - 5_000
  await runtime.resumeDelivery(foreground: true)
  runtime.suspend()
  vault.time = entry.sendAt
  await runtime.resumeDelivery(foreground: false)
  _ = await runtime.handleWake(.background)
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
  allowed = true
  vault.afterClaim = { expire?() }
  await runtime.resumeDelivery(foreground: false)
  let queued = try #require(try await processor.list(profile: "personal").first)
  #expect(queued.sendAt == entry.sendAt && queued.claim == .held)
  #expect(vault.submissions.isEmpty && expire == nil)
  // The OS ends this time while the store is still locked.
  func unreadable() {
    vault.beforeRead = {
      unreadable()
      throw MailboxFailure.locked
    }
  }
  unreadable()
  let locked = Task { await runtime.resumeDelivery(foreground: false) }
  try await waitUntil { expire != nil }
  expire?()
  #expect(await !locked.value)
  #expect(vault.submissions.isEmpty && expire == nil)
  vault.beforeRead = nil
  async let activation = runtime.resumeDelivery(foreground: true)
  async let concurrent = runtime.resumeDelivery(foreground: true)
  _ = await (activation, concurrent)
  #expect(vault.claims == [entry.id] && vault.submissions == [entry.message])
}

// Storage confirms nothing about the message yet, and a read that began before it knows nothing of it.
@Test(.hangLimit) @MainActor func anOlderReadDoesNotEndTheBackgroundTimeOfASend() async throws {
  let vault = DeliveryFixture()
  var held = false
  let drafts = DraftRepository(vault, automaticSync: false)
  let runtime = RefreshCoordinator(
    outbox: OutboxProcessor(drafts, delivery: vault, now: { vault.time }), workers: [],
    hold: { _ in
      held = true
      return true
    }, release: { held = false }, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  let revision = try await drafts.create(vault.draft(), profile: "personal")
  // An earlier commit has no answer either, so this read is to tell about it.
  drafts.unacknowledged = UUID()
  let (answer, reply) = AsyncStream.makeStream(of: Void.self)
  var reading = false
  vault.beforeRead = {
    reading = true
    for await _ in answer {}
  }
  let older = Task { try await drafts.read().document.entries.isEmpty }
  try await waitUntil { reading }
  vault.lostWrite = true
  vault.interrupt = { _ in
    vault.interrupt = nil
    vault.beforeRead = { throw DraftFailure.unavailable }
    return true
  }
  await #expect(throws: UnconfirmedSend.self) {
    try await runtime.outbox.admit(revision, profile: "personal")
  }
  runtime.suspend()
  reply.finish()
  #expect(try await older.value)
  #expect(held)
  vault.time += 10_000
  await runtime.outbox.processDue()
  #expect(!held && vault.submissions.count == 1)
}

enum LostAnswer: CaseIterable { case saved, unsaved, conflict }

// The device can lock, which also closes the app, before storage confirms the message.
@Test(.hangLimit, arguments: LostAnswer.allCases) @MainActor
func aSendWithoutAnAnswerFromStorageKeepsItsBackgroundTime(write: LostAnswer) async throws {
  let vault = DeliveryFixture()
  var held = false
  // Saving a sync would also settle the background time.
  let drafts = DraftRepository(vault, automaticSync: false)
  let runtime = RefreshCoordinator(
    outbox: OutboxProcessor(drafts, delivery: vault, now: { vault.time }), workers: [],
    hold: { _ in
      held = true
      return true
    }, release: { held = false }, route: { _ in nil }, reconcile: { _ in })
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  let revision = try await runtime.drafts.create(vault.draft(), profile: "personal")
  #expect(!held)
  vault.lostWrite = write == .saved
  vault.interrupt = { _ in
    vault.interrupt = nil
    vault.time += 9_900
    let close = {
      runtime.suspend()
      #expect(held)
      throw DraftFailure.unavailable
    }
    vault.beforeRead = close
    guard write == .conflict else { return true }
    // Another window saved first, and the retry cannot read what it saved.
    vault.revision += 1
    vault.beforeRead = {
      vault.beforeRead = close
      throw DraftFailure.unavailable
    }
    return false
  }
  await #expect(throws: UnconfirmedSend.self) {
    try await runtime.outbox.admit(revision, profile: "personal")
  }
  #expect(!runtime.active)
  vault.time += 100
  try await waitUntil { !held }
  #expect(vault.submissions.count == (write == .saved ? 1 : 0))
}

// Publishing Profiles can end the Outbox, which must not happen while a provider has a message.
@Test(.hangLimit) @MainActor func deliveryWaitsForTheSettingsPass() async throws {
  let gmail = Gmail(count: 150)
  let worker = await gmail.worker()
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt
  let (settled, settle) = AsyncStream.makeStream(of: Void.self)
  var waiting = 0
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker], hold: { _ in false }, release: {},
    route: { _ in nil },
    deliverable: {
      waiting += 1
      for await _ in settled {}
    }, reconcile: { _ in })
  defer { runtime.retire() }
  // The mailboxes do not wait, neither for new mail nor for their history.
  await runtime.takeOver()
  try await waitUntil { waiting == 1 }
  try await waitUntil { await gmail.pages.last == 100 }
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
  // The app closes during the wait.
  let closed = runtime.startDelivery()
  try await waitUntil { waiting == 2 }
  runtime.suspend()
  settle.finish()
  await closed.value
  #expect(vault.claims.isEmpty && vault.submissions.isEmpty)
  await runtime.resumeDelivery(foreground: true)
  #expect(vault.submissions == [entry.message])
}

// The app opens, which starts a settings pass, and closes again before a queued message is due.
@Test(.hangLimit) @MainActor func aPausedDeliveryContinuesInItsBackgroundTime() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = entry.sendAt - 50
  let (settled, settle) = AsyncStream.makeStream(of: Void.self)
  var settling = false
  var held = false
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [],
    hold: { _ in
      held = true
      return true
    }, release: { held = false }, route: { _ in nil },
    deliverable: {
      guard settling else { return }
      for await _ in settled {}
    }, reconcile: { _ in })
  defer { runtime.retire() }
  await runtime.resumeDelivery(foreground: true)
  settling = true
  runtime.pauseDelivery()
  runtime.suspend()
  vault.time = entry.sendAt
  // The timer that was set before the pause ends.
  await runtime.outbox.processDue()
  #expect(held && vault.claims.isEmpty && vault.submissions.isEmpty)
  settle.finish()
  try await waitUntil { vault.submissions == [entry.message] }
  try await waitUntil { !held }
  #expect(!runtime.active)
}

@Test @MainActor func aRemovedMailboxLeavesNoMessageInTheOutbox() async throws {
  let vault = DeliveryFixture()
  let gmail = try await vault.admit()
  vault.provider = .imap
  let other = try await vault.admit()
  let repository = DraftRepository(vault)
  let kept = try await repository.create(try vault.draft(), profile: "personal")
  #expect(gmail.draft.connection != other.draft.connection)
  _ = try await repository.update {
    try $0.setCleanup(
      .init(
        id: gmail.id, connection: gmail.draft.connection, address: "from@example.org",
        messageId: "removed@example.org"), for: gmail.id)
    try $0.accept(gmail.id, at: 1)
    // It may be the message that a newer version is sending.
    try $0.setCleanup(
      .init(
        id: "opaque", connection: gmail.draft.connection, address: "from@example.org",
        messageId: "opaque@example.org"), for: "opaque")
    // A newer version's message, which this one cannot read.
    var rows = try #require($0.delivery["outbox"] as? [[String: Any]])
    var opaque = try #require(rows.first { $0["id"] as? String == gmail.id.rawValue })
    var draft = try #require(opaque["draft"] as? [String: Any])
    draft["id"] = "opaque"
    opaque["id"] = "opaque"
    opaque["draft"] = draft
    opaque["state"] = "future"
    rows.append(opaque)
    $0.delivery["outbox"] = rows
  }

  let unsent = try await repository.unsent(of: gmail.draft.connection)
  #expect(unsent.messages.map(\.outcome) == [.waiting, .unreadable] && unsent.reviewable)

  _ = try await repository.update {
    try $0.discardDeliveries(of: gmail.draft.connection, unsent.messages)
  }
  // The provider refuses at first, which keeps what a later attempt needs.
  vault.provider = .microsoft
  vault.discarded = false
  try await repository.outbox().cleanPrepared(of: gmail.draft.connection)
  #expect(vault.discards == ["removed@example.org"])
  #expect(try await repository.read().document.abandoned.map(\.id) == [gmail.id])
  vault.discarded = true
  try await repository.outbox().cleanPrepared(of: gmail.draft.connection)

  let document = try await repository.read().document
  #expect(try document.entries.map(\.id) == [other.id])
  #expect((document.delivery["outbox"] as? [Any])?.count == 1)
  #expect(document.delivery["deliveryCleanup"] == nil && document.accepted.isEmpty)
  #expect(document.drafts.map(\.id) == [kept.draft.id])
  let text = try #require(vault.document)
  #expect(!text.contains(gmail.draft.connection.rawValue) && !text.contains("removed@example.org"))
}

// Another window can send while the removal waits for Outlook or for the registration.
@Test @MainActor func aMailboxAdmitsNoMessageOnceItsRemovalIsConfirmed() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let outbox = vault.reopen()
  let repository = outbox.repository
  let late = try await repository.create(try vault.draft(), profile: "personal")
  let removal = ConfirmedRemoval(connection: entry.draft.connection, epoch: vault.epoch)
  _ = try await repository.update {
    try $0.discardDeliveries(of: removal.connection, $0.unsent(of: removal.connection))
    try $0.setRemovals([removal])
  }
  await #expect(throws: DraftFailure.stale) {
    try await outbox.admit(late, profile: "personal")
  }
  // Invitation answers and unsubscribe requests are admitted by the same write.
  await #expect(throws: DraftFailure.stale) {
    var request = entry
    request.unsubscribe = ListRequest(
      account: vault.accountID, profile: "personal", list: "list", message: "1", identity: nil)
    let mailbox = try #require(try vault.sender(removal.connection))
    _ = try await repository.update { try $0.admit(request, from: mailbox) }
  }
  // Nor when Private Sync gives the mailbox another epoch meanwhile.
  (vault.firstEpoch, vault.epoch) = (vault.epoch, "adopted")
  await #expect(throws: DraftFailure.stale) {
    try await outbox.admit(late, profile: "personal")
  }
  #expect(try await repository.read().document.entries.isEmpty)
  #expect(try await repository.list(profile: "personal").map(\.draft) == [late.draft])

  // The same mailbox, connected again.
  (vault.firstEpoch, vault.epoch) = (nil, "again")
  #expect(try await outbox.admit(late, profile: "personal").draft == late.draft)
}

@Test(.hangLimit) @MainActor func outlookCannotHoldUpARemoval() async throws {
  let vault = DeliveryFixture()
  vault.provider = .microsoft
  let connection = try vault.draft().connection
  let outbox = vault.reopen()
  _ = try await outbox.repository.update {
    for id in ["first", "second"] as [Draft.ID] {
      try $0.setCleanup(
        .init(
          id: id, connection: connection, address: "from@example.org",
          messageId: id.rawValue + "@example.org"), for: id)
    }
  }
  let (answers, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringDiscard = { for await _ in answers {} }
  vault.discarded = false
  outbox.cleanupLimit = .milliseconds(20)
  await outbox.cleanPrepared(of: connection)
  #expect(vault.discards == ["first@example.org"])

  vault.removed = true
  answer.finish()
  vault.duringDiscard = nil
  try await waitUntil { !OutboxProcessor.preparing.contains("first@example.org") }
  #expect(vault.discards == ["first@example.org"])
  #expect(try await outbox.repository.read().document.abandoned.count == 2)

  // Connected again, the mailbox deletes both.
  vault.removed = false
  vault.epoch = "again"
  vault.discarded = true
  // Verifying it first would hold the registration while Outlook answers.
  vault.access = .cached
  await vault.reopen().cleanPrepared(of: connection)
  #expect(vault.verifications == 0 && vault.discards.count == 1)
  vault.access = .verified
  await vault.reopen().cleanPrepared(of: connection)
  #expect(try await outbox.repository.read().document.abandoned.isEmpty)
}

@Test @MainActor func theMacKeepsAnUnfinishedRemovalAfterTheLastMailbox() {
  func registration(pending: Bool) -> MacRegistration {
    MacRegistration {
      .account(
        AccountSession(
          id: "account", provider: .google, providers: [.google], pendingDevice: false,
          mailboxes: [], lastMailboxRemoved: true, mailboxRemovalPending: pending,
          setupReason: nil))
    }
  }
  #expect(registration(pending: true).unfinishedRemoval?.account.id == "account")
  #expect(registration(pending: false).unfinishedRemoval == nil)
}

@Test @MainActor func aMessageSentAgainIsNotTheReviewedOne() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let outbox = vault.reopen()
  func unsent() async throws -> UnsentMail {
    try await outbox.repository.unsent(of: entry.draft.connection)
  }
  let reviewed = try await unsent()
  _ = try await outbox.undo(entry, profile: "personal")
  let saved = try #require(try await outbox.repository.list(profile: "personal").first)
  let again = try await outbox.admit(saved, profile: "personal")
  #expect(again.id == entry.id && again.draft.subject == entry.draft.subject)
  #expect(try await unsent() != reviewed)

  // Another device's removal leaves no second attempt, so what was reviewed still goes.
  let other = try await vault.admit()
  let partly = UnsentMail(reviewed.messages + [.init(other)])
  _ = try await outbox.repository.update {
    try $0.discardDeliveries(of: entry.draft.connection, partly.messages)
  }
  #expect(try await outbox.repository.read().document.entries == [again])
}

// The Outbox of the mailbox's new Profile does not list the request, so it would open empty.
@Test @MainActor func aMovedMailboxesUnsubscribeRequestIsToldButNotReviewable() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let repository = DraftRepository(vault)
  func request(from profile: String) async throws -> UnsentMail {
    _ = try await repository.update {
      var next = entry
      next.unsubscribe = ListRequest(
        account: vault.accountID, profile: profile, list: "list", message: "1", identity: nil)
      try $0.replace($0.entries.first, with: next)
    }
    return try await repository.unsent(of: entry.draft.connection)
  }
  let here = try await request(from: "personal")
  #expect(here.reviewable && here.messages.count == 1)
  let moved = try await request(from: "work")
  #expect(!moved.reviewable && moved.messages == here.messages)
  // Its subject belongs to the other Profile.
  #expect(here.messages.allSatisfy { $0.subject != nil })
  #expect(moved.messages.allSatisfy { $0.subject == nil })
  #expect(try await repository.outbox().list(profile: "personal").isEmpty)
}

@Test @MainActor func aQuarantinedMailboxesMessagesAreOnlyCounted() async throws {
  let vault = DeliveryFixture()
  var draft = try vault.draft()
  draft.subject = "Plan"
  let entry = try await vault.admit(draft)
  let repository = DraftRepository(vault)
  let named = try await repository.unsent(of: entry.draft.connection)
  #expect(named.messages.map(\.subject) == ["Plan"] && named.reviewable)
  vault.quarantined = [entry.draft.connection]
  let counted = try await repository.unsent(of: entry.draft.connection)
  #expect(counted.messages.map(\.subject) == [nil] && !counted.reviewable)
  // They are still the messages that the person was asked about.
  #expect(counted.messages == named.messages)
  _ = try await repository.update {
    try $0.discardDeliveries(of: entry.draft.connection, counted.messages)
  }
  #expect(try await repository.read().document.entries.isEmpty)
}

// Outlook refused the message, but that could not be saved, so the stored row may have been sent.
@Test(arguments: [true, false]) @MainActor
func aRemovalDeletesTheOutlookDraftOfARefusedMessage(refused: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit(vault.largeGraphDraft())
  let messageId = try #require(entry.messageId)
  vault.time = entry.sendAt
  vault.answer = refused ? .response(GmailReply(status: 429, body: "")) : .unknown
  vault.onRequest = { vault.interrupt = { _ in true } }
  let outbox = vault.reopen()
  await outbox.resume()
  outbox.pause()
  vault.onRequest = nil
  vault.interrupt = nil
  let connection = entry.draft.connection
  #expect(try await outbox.repository.read().document.entries.map(\.state) == [.sending])
  let told = try await outbox.repository.unsent(of: connection, known: outbox.known)
  #expect(told.messages.map(\.outcome) == [refused ? .waiting : .uncertain])

  _ = try await outbox.repository.update {
    try $0.discardDeliveries(
      of: connection, $0.unsent(of: connection, known: outbox.known), known: outbox.known)
  }
  await outbox.cleanPrepared(of: connection)
  #expect(vault.discards == (refused ? [messageId] : []))
  #expect(vault.document?.contains("deliveryCleanup") == false)
}

// The removal discards the message while Outlook can still send it, so only its answer tells.
@Test(arguments: [true, false], [true, false]) @MainActor
func aLateRefusalStillDeletesTheOutlookDraft(refused: Bool, replaced: Bool) async throws {
  var vault = DeliveryFixture()
  let entry = try await vault.admit(vault.largeGraphDraft())
  let connection = entry.draft.connection
  vault.time = entry.sendAt
  vault.answer = refused ? .unavailable : .unknown
  let (answers, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = { for await _ in answers {} }
  var outbox = vault.reopen()
  let sending = Task { [outbox] in await outbox.resume() }
  try await waitUntil { [vault] in !vault.sentDrafts.isEmpty }

  _ = try await outbox.repository.update {
    try $0.discardDeliveries(
      of: connection, $0.unsent(of: connection, known: outbox.known), known: outbox.known)
    outbox.stopSubmitting(from: connection)
  }
  await outbox.cleanPrepared(of: connection)
  #expect(vault.discards.isEmpty)
  #expect(try await outbox.repository.read().document.abandoned.isEmpty)

  if replaced {
    // The mailbox is gone before the answer, and then connected again.
    let previous = outbox
    vault = vault.changeMailboxes()
    vault.time = entry.sendAt
    outbox = vault.reopen()
    outbox.keepAnswers(of: previous)
  }
  answer.finish()
  await sending.value
  await outbox.resume()
  outbox.pause()
  #expect(vault.discards == (refused ? [try #require(entry.messageId)] : []))
  #expect(try await outbox.repository.read().document.abandoned.isEmpty)
  #expect(try await outbox.repository.read().document.entries.isEmpty)
}

// What the answer reads is from before the removal, whose write waits or starts over meanwhile.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aRefusalDuringTheRemovalsWriteStillDeletesTheOutlookDraft(startsOver: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit(vault.largeGraphDraft())
  let connection = entry.draft.connection
  vault.time = entry.sendAt
  vault.answer = .unavailable
  let (answers, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = { for await _ in answers {} }
  let outbox = vault.reopen()
  let sending = Task { await outbox.resume() }
  try await waitUntil { !vault.sentDrafts.isEmpty }

  let (removals, removed) = AsyncStream.makeStream(of: Void.self)
  let refuse = {
    vault.beforeRead = { for await _ in removals {} }
    answer.finish()
    try await waitUntil { vault.beforeRead == nil }
  }
  vault.beforeCommit = {
    guard startsOver else { return try await refuse() }
    vault.revision += 1
    vault.beforeRead = refuse
  }
  _ = try await outbox.repository.update {
    try $0.discardDeliveries(
      of: connection, $0.unsent(of: connection, known: outbox.known), known: outbox.known)
    outbox.stopSubmitting(from: connection)
  }
  removed.finish()
  await sending.value
  await outbox.resume()
  outbox.pause()
  #expect(vault.discards == [try #require(entry.messageId)])
  let document = try await outbox.repository.read().document
  #expect(try document.abandoned.isEmpty && document.entries.isEmpty)
}

// The app ends after the refusal, before the Outbox that took over did anything.
@Test @MainActor func aLateRefusalOutlivesTheApp() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit(vault.largeGraphDraft())
  let connection = entry.draft.connection
  vault.time = entry.sendAt
  vault.answer = .unavailable
  let (answers, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = { for await _ in answers {} }
  let outbox = vault.reopen()
  let sending = Task { await outbox.resume() }
  try await waitUntil { !vault.sentDrafts.isEmpty }
  _ = try await outbox.repository.update {
    try $0.discardDeliveries(
      of: connection, $0.unsent(of: connection, known: outbox.known), known: outbox.known)
    outbox.stopSubmitting(from: connection)
  }

  let remaining = vault.changeMailboxes()
  remaining.time = entry.sendAt
  let next = remaining.reopen()
  next.keepAnswers(of: outbox)
  answer.finish()
  await sending.value
  next.pause()

  let relaunched = remaining.reopen()
  #expect(
    try await relaunched.repository.read().document.abandoned.map(\.messageId) == [
      entry.messageId
    ])
  await relaunched.resume()
  relaunched.pause()
  #expect(remaining.discards == [try #require(entry.messageId)])
}

@Test @MainActor func unsentMailTellsWhatMayHaveBeenSent() async throws {
  let entry = try await DeliveryFixture().admit()
  func outcome(_ state: OutboxEntry.State, _ problem: DeliveryFailure? = nil) -> UnsentMail.Outcome
  {
    UnsentMail.Message(entry.moving(to: state, problem)).outcome
  }
  #expect([.waiting, .queued].map { outcome($0) } == [.waiting, .waiting])
  // The app does not try it again by itself.
  #expect(outcome(.failed, .refused) == .failed)
  // Another device claimed it.
  #expect(outcome(.failed, .claimed) == .uncertain)
  #expect([.sending, .unknown].map { outcome($0) } == [.uncertain, .uncertain])
  // The server accepted it, and only its copy in Sent is missing.
  #expect(outcome(.filing) == .unfiled)
  // The provider confirmed the request, and only its receipt could not be saved.
  var confirmed = entry
  confirmed.unsubscribe = ListRequest(
    account: "account", profile: "personal", list: "list", message: "1", identity: nil)
  #expect(UnsentMail.Message(confirmed.moving(to: .unknown)).outcome == .uncertain)
  let asked = UnsentMail.Message(confirmed.moving(to: .unknown))
  confirmed.unsubscribe?.sentAt = 1
  #expect(UnsentMail.Message(confirmed.moving(to: .unknown)).outcome == .unfiled)
  // What the person was told is no longer true, unlike when a waiting message fails.
  #expect(UnsentMail.Message(confirmed.moving(to: .unknown)) != asked)
  #expect(
    UnsentMail.Message(entry.moving(to: .failed, .refused))
      == UnsentMail.Message(entry.moving(to: .waiting)))
}

@Test @MainActor func removingAMailboxTellsWhatItKnows() {
  let catalogs = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let catalog = InterfaceCatalog(directory: catalogs, preferred: { ["en"] })
  func removal(
    _ messages: [UnsentMail.Message], consent: ConsentProvider? = .gmail, reviewable: Bool = true,
    opensOutbox: Bool = true
  ) -> MailPresentation.MailboxRemoval {
    MailPresentation.MailboxRemoval(
      SessionMailbox(id: "removed", consent: consent, access: .verified),
      address: "from@example.org", provider: "Gmail",
      unsent: UnsentMail(messages, reviewable: reviewable && !messages.isEmpty),
      opensOutbox: opensOutbox, device: "Mac", catalog: catalog)
  }
  let plain = removal([])
  #expect(!plain.offersReview && plain.action == "Remove Gmail")
  #expect(!plain.message.contains("Outbox"))
  #expect(plain.message.contains("including changes still waiting for Gmail"))
  #expect(
    removal([], consent: nil).message.contains(
      "including changes still waiting for the mail server"))

  let sent = UnsentMail.Message(id: "1", subject: "Plan", outcome: .unfiled)
  let opaque = UnsentMail.Message(id: "2", subject: "", outcome: .unreadable)
  // The Outbox would open empty and close again.
  #expect(!removal([opaque], reviewable: false).offersReview)
  #expect(
    !removal([opaque], reviewable: false, opensOutbox: false).message.contains("sign in"))
  let work = removal([sent, opaque])
  #expect(work.offersReview && work.action == "Discard and Remove Gmail")
  #expect(work.message.contains("was sent but may be missing from Sent: “Plan”"))
  #expect(work.message.contains("this version can’t read. It may have been sent."))
  // A sent message must not read as one to send again.
  #expect(!removal([sent]).message.contains("trying again"))
  let closed = removal([sent], opensOutbox: false)
  #expect(!closed.offersReview && closed.message.contains("sign in to from@example.org again"))

  let unsent = removal(
    [.waiting, .failed, .failed].enumerated().map {
      .init(id: "\($0.offset)", subject: "Plan", outcome: $0.element)
    })
  #expect(
    unsent.message.hasPrefix(
      """
      1 message waiting to send in the Outbox on this Mac.
      2 messages in the Outbox on this Mac that were not sent.

      """))
  #expect(!unsent.message.contains("trying again"))

  let counted = removal(
    [.uncertain, .unfiled].map { .init(id: "\($0)", subject: nil, outcome: $0) },
    reviewable: false)
  #expect(counted.message.contains("1 send with an unknown outcome. It may have been sent."))
  #expect(counted.message.contains("1 message that was sent but may be missing from Sent.\n"))
  let withheld = removal([sent, .init(id: "3", subject: nil, outcome: .uncertain)])
  #expect(withheld.message.contains("missing from Sent: “Plan”"))
  #expect(withheld.message.contains("1 send with an unknown outcome. It may have been sent."))
  // One withheld subject hides no other, also of the same outcome.
  let mixed = removal(
    [UnsentMail.Outcome.uncertain, .unfiled].flatMap {
      [
        .init(id: "named", subject: "Plan", outcome: $0),
        .init(id: "other", subject: nil, outcome: $0),
      ]
    })
  #expect(
    mixed.message.hasPrefix(
      """
      1 send with an unknown outcome: “Plan” may have been sent.
      1 send with an unknown outcome. It may have been sent.
      1 message that was sent but may be missing from Sent: “Plan”.
      1 message that was sent but may be missing from Sent.

      """))

  #expect(plain.failure(DraftFailure.stale) == nil)
  // Only this device's own connection is known.
  #expect(
    plain.failure(SessionFailure.unavailable)
      == "Couldn’t remove from@example.org. It is still connected on this Mac. Try again.")
  #expect(plain.failure(SessionFailure.locked)?.contains("may already be removed") == true)
}

@MainActor func syntheticSession() -> SessionCoordinator {
  let store = RegistrationStore(
    keys: DeviceKeychain(service: "dev.unwired.send.tests"), deployment: "", clientID: "",
    provider: NativeGoogleRegistrationProvider(clientID: "", presentation: { nil }),
    connect: { _, _, _ in throw RegistrationError.unavailable })
  return SessionCoordinator(AppleSession(SessionVault(store)))
}

// Only the processor knows that the SMTP server accepted the message. A failed restoration then
// drops the runtime.
@Test(.hangLimit) @MainActor func aFailedRestorationKeepsAnAcceptanceThatWasNotSaved()
  async throws
{
  let vault = DeliveryFixture()
  vault.provider = .imap
  let entry = try await vault.admit()
  let session = syntheticSession()
  func runtime() throws -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: try session.outbox { DraftRepository(vault) }, workers: [],
      hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
  }
  vault.interrupt = { [weak vault] _ in vault?.submissions.isEmpty == false }
  var current: RefreshCoordinator? = try runtime()
  weak let outbox = current?.outbox
  await current?.resumeDelivery(foreground: true)
  #expect(vault.submissions == [entry.message])
  current?.retire()
  current = nil
  vault.interrupt = nil

  current = try runtime()
  await current?.resumeDelivery(foreground: true)
  #expect(try await current?.outbox.list(profile: "personal").map(\.state) == [.filing])
  #expect(vault.submissions == [entry.message])

  current?.retire()
  current = nil
  #expect(outbox != nil)
  session.accountEnded()
  #expect(outbox == nil)
}

// A new password replaces the runtime while Gmail has not answered another mailbox's message. A
// failed restoration drops the runtime before the next one starts.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aReplacedRuntimeKeepsAnUnansweredSubmission(dropped: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let session = syntheticSession()
  func runtime(replacing previous: RefreshCoordinator? = nil) throws -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: try session.outbox { DraftRepository(vault) }, workers: [],
      replacing: previous, hold: { _ in false }, release: {}, route: { _ in nil },
      reconcile: { _ in })
  }
  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  let first = try runtime()
  let activation = Task { await first.resumeDelivery(foreground: true) }
  for await _ in submitted {}

  if dropped { first.retire() }
  let second = try runtime(replacing: dropped ? nil : first)
  defer { second.retire() }
  let takeover = Task { await second.resumeDelivery(foreground: true) }
  try await waitUntil { second.active }
  #expect(second.outbox === first.outbox)
  // Try Again could send the message twice now.
  let sending = try #require(try await second.outbox.list(profile: "personal").first)
  #expect(sending.state == .sending && vault.checks == 0)
  await #expect(throws: DraftFailure.unavailable) {
    try await second.outbox.retry(sending, profile: "personal", acknowledgingUnknown: true)
  }

  // The first runtime cannot read the Outbox when it ends. It must not pause the second one's.
  var locked = false
  func checkLock() {
    vault.beforeRead = {
      checkLock()
      if locked { throw MailboxFailure.locked }
    }
  }
  checkLock()
  vault.interrupt = {
    locked = $0.contains("\"sentAt\"")
    return false
  }
  answer.finish()
  _ = await (activation.value, takeover.value)
  vault.interrupt = nil
  locked = false
  #expect(try await second.outbox.list(profile: "personal").isEmpty)
  #expect(vault.submissions == [entry.message] && vault.checks == 0)
  let next = try await vault.admit()
  await second.outbox.processDue()
  #expect(vault.submissions == [entry.message, next.message])
}

// The send keeps its repository until the provider answers. With `replaced`, a mailbox's removal
// opened another one meanwhile, which does not have the text yet.
@Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
func anUnansweredSendKeepsNoUnsavedTextAfterSignOut(replaced: Bool, whileStoring: Bool) async throws
{
  let vault = DeliveryFixture()
  _ = try await vault.admit()
  let session = syntheticSession()
  let outbox = try session.outbox { DraftRepository(vault, automaticSync: false) }
  let repository = outbox.repository
  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  let sending = Task { await outbox.resume() }
  for await _ in submitted {}

  let saved = try vault.draft()
  _ = try await repository.create(saved, profile: "personal")
  let editor = try await repository.open(id: saved.id, profile: "personal")
  var edit = saved
  edit.subject = "Private"
  try editor.edit(edit)
  let text = editor.retire()
  vault.journalFailures = Array(repeating: DraftFailure.unavailable, count: 9)
  if replaced {
    let next = vault.changeMailboxes()
    let current = try session.outbox { DraftRepository(next, automaticSync: false) }
    #expect(current !== outbox)
  }
  if whileStoring { vault.beforeJournal = { session.accountEnded() } }
  repository.takeBack(text)
  if !whileStoring {
    #expect(await !repository.finishAdopting())
    session.accountEnded()
  }
  #expect(await repository.finishAdopting())
  #expect(((try? await repository.recovered(profile: "personal")) ?? []).isEmpty)
  // A window can open too late for the account.
  repository.takeBack(text)
  #expect(await repository.finishAdopting())
  answer.finish()
  await sending.value
}

// Removing a mailbox retires the runtime, also while another mailbox's server does not answer.
@Test(.hangLimit) @MainActor func anUnansweredSendKeepsNoOtherMailAfterARemoval() async throws {
  let vault = DeliveryFixture()
  _ = try await vault.admit()
  var draft = Draft(connection: "removed", from: "from@example.org", updatedAt: 2)
  draft.to = try vault.draft().to
  let waiting = try await vault.admit(draft)
  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  let outbox = try DraftRepository(vault, automaticSync: false).outbox()
  weak var worker: MailboxWorker?
  func send() async -> Task<Void, Never> {
    let removed = MailboxWorker(mailbox: vault.server, profile: "personal")
    worker = removed
    let runtime = RefreshCoordinator(
      outbox: outbox, workers: [removed], hold: { _ in false }, release: {}, route: { _ in nil },
      reconcile: { _ in })
    #expect(runtime.workers.count == 1)
    let sending = Task { _ = await runtime.resumeDelivery(foreground: true) }
    for await _ in submitted {}
    #expect(outbox.upcoming.map(\.id) == [waiting.id])
    runtime.retire()
    return sending
  }
  let sending = await send()
  #expect(outbox.upcoming.isEmpty)
  try await waitUntil { worker == nil }
  answer.finish()
  await sending.value
  #expect(vault.submissions.count == 1)
}

// The answer arrives after the message's mailbox was removed, while another provider does not answer.
// That request still shares what the account's Outboxes know.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aLateAnswerKeepsNoRemovedMail(signedOut: Bool) async throws {
  func hold(_ vault: DeliveryFixture) -> (started: AsyncStream<Void>, answer: () -> Void) {
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let (answered, answer) = AsyncStream.makeStream(of: Void.self)
    vault.duringSubmit = {
      start.finish()
      for await _ in answered {}
    }
    return (started, { answer.finish() })
  }
  let vault = DeliveryFixture()
  var draft = try vault.draft()
  draft.subject = "Private"
  let removed = try await vault.admit(draft)
  let session = syntheticSession()
  let first = try session.outbox { DraftRepository(vault, automaticSync: false) }
  let firstRequest = hold(vault)
  let sending = Task { await first.resume() }
  for await _ in firstRequest.started {}

  let next = vault.changeMailboxes()
  let repository = DraftRepository(next, automaticSync: false)
  _ = try await repository.update { document in
    let entry = try #require(try document.entries.first { $0.id == removed.id })
    try document.replace(entry, with: nil)
  }
  _ = try await next.admit()
  let second = try session.outbox { repository }
  let secondRequest = hold(next)
  let waiting = Task { await second.resume() }
  for await _ in secondRequest.started {}
  if signedOut { session.accountEnded() }

  firstRequest.answer()
  await sending.value
  var kept = ""
  dump(second.live, to: &kept)
  #expect(second.live.submitting.count == 1 && !kept.contains("Private"))
  secondRequest.answer()
  await waiting.value
  #expect(next.submissions.count == 1)
}

// The removal discarded the message, so a refusal names its Outlook draft for deletion. After a
// sign-out nothing can delete it any more, and another request can keep what the Outbox knows.
@Test(.hangLimit) @MainActor func aLateRefusalKeepsNothingAfterSignOut() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit(vault.largeGraphDraft())
  let connection = entry.draft.connection
  vault.time = entry.sendAt
  vault.answer = .unavailable
  let (answers, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = { for await _ in answers {} }
  let session = syntheticSession()
  let outbox = try session.outbox { DraftRepository(vault, automaticSync: false) }
  let sending = Task { await outbox.resume() }
  try await waitUntil { !vault.sentDrafts.isEmpty }
  _ = try await outbox.repository.update {
    try $0.discardDeliveries(
      of: connection, $0.unsent(of: connection, known: outbox.known), known: outbox.known)
    outbox.stopSubmitting(from: connection)
  }
  _ = vault.changeMailboxes()
  session.accountEnded()

  answer.finish()
  await sending.value
  var kept = ""
  dump(outbox.live, to: &kept)
  #expect(!kept.contains("from@example.org"))
  #expect(!kept.contains(try #require(entry.messageId)))
}

// A removal replaces this Outbox, which a request without an answer can keep. What it last saw then
// answers for storage that it can no longer read.
@Test(arguments: [false, true]) @MainActor
func aReplacedOutboxRemembersNoDiscardedMail(signedOut: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let first = DraftRepository(vault, automaticSync: false)
  let outbox = try first.outbox()
  outbox.refuse(entry.draft, DraftFailure.unavailable)
  #expect(try await first.read().document.entries.count == 1)

  let next = DraftRepository(vault.changeMailboxes(), automaticSync: false)
  next.keepAssets(of: first)
  func settled() async -> DraftDocument? {
    vault.beforeRead = { throw DraftFailure.unavailable }
    return await first.settled()
  }
  #expect(try await settled()?.entries.count == 1)
  if signedOut {
    next.accountEnded()
    // A Try Again can end only now.
    outbox.refuse(entry.draft, DraftFailure.unavailable)
    #expect(await settled() == nil)
    #expect(outbox.sendRefusals.isEmpty)
  } else {
    _ = try await next.update { try $0.replace(entry, with: nil) }
    #expect(try await settled()?.entries.isEmpty == true)
  }
}

#if os(macOS)
  // A removal can discard the message while the Outbox still knows why Try Again did not send it.
  @Test(arguments: [false, true]) @MainActor
  func aRefusedTryAgainRemembersNoMail(recipient: Bool) async throws {
    let vault = DeliveryFixture()
    vault.answer = .unknown
    vault.time = try await vault.admit().sendAt
    let unknown = try #require(try await vault.run())
    let address = try #require(unknown.draft.to.first).address
    let outbox = vault.reopen()
    vault.access = .authorizationRequired
    var draft = try await outbox.retry(
      unknown, profile: "personal", acknowledgingUnknown: true
    ).draft
    if recipient {
      vault.uncarried = [address]
      outbox.refuse(draft, UncarriedAddress.recipients([address]))
      #expect(outbox.refusal(of: draft) as? UncarriedAddress == .recipients([address]))
    }
    #expect(outbox.refusal(of: draft) != nil)
    var kept = ""
    dump(outbox.sendRefusals, to: &kept)
    #expect(!kept.contains(address) && !kept.contains(draft.from))
    draft.updatedAt += 1
    #expect(outbox.refusal(of: draft) == nil)
  }
#endif

// A refused removal leaves this Outbox in use, and another provider holds its pass up.
@Test(.hangLimit) @MainActor func aStalledPassForgetsDiscardedMessages() async throws {
  let vault = DeliveryFixture()
  vault.answer = .unknown
  vault.time = try await vault.admit().sendAt
  let unknown = try #require(try await vault.run())
  try #require(unknown.state == .unknown)
  let connection = unknown.draft.connection
  var draft = Draft(connection: "other", from: "from@example.org", updatedAt: 2)
  draft.to = unknown.draft.to
  let other = try await vault.admit(draft)
  let waiting = try await vault.admit()
  vault.time = waiting.sendAt
  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  let outbox = vault.reopen()
  let sending = Task { await outbox.resume() }
  for await _ in submitted {}
  _ = try await outbox.retry(unknown, profile: "personal", acknowledgingUnknown: true)
  #expect(outbox.upcoming.map(\.id) == [waiting.id] && outbox.replaced.count == 1)

  _ = try await outbox.repository.update {
    try $0.discardDeliveries(of: connection, $0.unsent(of: connection))
  }
  outbox.forgetDiscarded(of: connection)
  #expect(outbox.upcoming.isEmpty)
  answer.finish()
  await sending.value
  outbox.pause()
  #expect(vault.submissions.count == 2 && vault.submissions.last == other.message)
}

enum LateAnswer: CaseIterable {
  case sent, accepted, notSent, refused, unknown

  var submission: Submission {
    switch self {
    case .sent, .accepted: .response(GmailReply(status: 200, body: #"{"id":"sent"}"#))
    case .notSent: .unavailable
    case .refused: .response(GmailReply(status: 400, body: "{}"))
    case .unknown: .unknown
    }
  }
}

enum MailboxChange: CaseIterable { case once, twice, whilePaused }

// A mailbox change replaces the Outbox while the provider holds its answer. Only the replacement
// can store that answer. Offering Try Again before it comes could send the message twice.
@Test(.hangLimit, arguments: LateAnswer.allCases, MailboxChange.allCases) @MainActor
func aMailboxChangeKeepsAnUnansweredMessageSending(late: LateAnswer, change: MailboxChange)
  async throws
{
  let vault = DeliveryFixture()
  if late == .accepted { vault.provider = .imap }
  vault.answer = late.submission
  let entry = try await vault.admit()
  let session = syntheticSession()
  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  defer { answer.finish() }
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  let first = try session.outbox { DraftRepository(vault) }
  let sending = Task { await first.resume() }
  for await _ in submitted {}

  var current = vault, outbox = first
  defer { outbox.pause() }
  for _ in 0..<(change == .twice ? 2 : 1) {
    let next = current.changeMailboxes()
    outbox.pause()
    outbox = try session.outbox { DraftRepository(next) }
    current = next
    await outbox.resume()
  }
  #expect(outbox !== first)
  let shown = try #require(try await outbox.list(profile: "personal").first)
  #expect(shown.state == .sending && current.checks == 0)
  await #expect(throws: DraftFailure.unavailable) {
    try await outbox.retry(shown, profile: "personal", acknowledgingUnknown: true)
  }
  // An app that quit has no answer to wait for.
  #expect(try await vault.reopenedStore().run()?.state == .unknown)

  if change == .whilePaused { outbox.pause() }
  answer.finish()
  await sending.value
  if change == .whilePaused {
    #expect(try await outbox.list(profile: "personal") == [shown])
    await outbox.resume()
  }
  func waitFor(_ state: OutboxEntry.State?) async throws {
    try await waitUntil {
      try await outbox.list(profile: "personal").first?.state == state
    }
  }
  switch late {
  case .sent: try await waitFor(nil)
  case .accepted:
    try await waitUntil { current.appended == [entry.message] }
    // The fixture loses the append's reply. The next pass finds the copy.
    await outbox.finishPass()
    await outbox.resume()
    try await waitFor(nil)
  case .notSent:
    // Nothing left the device, so the replacement sends the message.
    try await waitFor(.queued)
    await outbox.resume()
    try await waitFor(nil)
  case .refused: try await waitFor(.failed)
  case .unknown: try await waitFor(.unknown)
  }
  await outbox.finishPass()
  #expect(vault.submissions == [entry.message])
  #expect(current.submissions == (late == .notSent ? [entry.message] : []))
  let isSent = [.sent, .accepted, .notSent].contains(late)
  #expect(try await outbox.repository.read().document.sent.map(\.id) == (isSent ? [entry.id] : []))
  if late != .accepted { #expect(current.checks == (late == .unknown ? 1 : 0)) }
}

// The replacement can read the Outbox just before the message is stored as sending, and get the
// answer before that read returns.
@Test(.hangLimit) @MainActor func anAnswerDuringTheReplacementsReadIsStored() async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let session = syntheticSession()
  let next = vault.reopenedStore()
  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  defer { answer.finish() }
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  let first = try session.outbox { DraftRepository(vault) }
  let sending = Task { await first.resume() }
  for await _ in submitted {}
  let stored = vault.changeMailboxes()
  first.pause()
  let outbox = try session.outbox { DraftRepository(next) }
  defer { outbox.pause() }
  next.beforeRead = {
    (next.revision, next.document) = (stored.revision, stored.document)
    answer.finish()
    await sending.value
  }
  await outbox.resume()
  await outbox.resume()
  #expect(try await outbox.list(profile: "personal").isEmpty)
  #expect(vault.submissions == [entry.message])
  #expect(next.submissions.isEmpty && next.claims.isEmpty && next.checks == 0)
}

@Test(.hangLimit) @MainActor func backgroundDeliveryOutlastsAFailedOutboxRead()
  async throws
{
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  var releases = 0
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [], hold: { _ in true }, release: { releases += 1 },
    route: { _ in nil }, reconcile: { _ in }, retryDelay: .zero)
  defer { runtime.retire() }
  vault.time = entry.sendAt
  // The first pass, the read after it and the pass of the first retry find the store locked.
  var failures = 3
  func unreadable() {
    vault.beforeRead = {
      failures -= 1
      if failures > 0 { unreadable() }
      #expect(releases == 0)
      throw MailboxFailure.locked
    }
  }
  unreadable()
  await runtime.resumeDelivery(foreground: false)
  #expect(failures == 0 && vault.submissions == [entry.message])
}

@Test(.hangLimit) @MainActor func failedSnapshotReadKeepsTheProvidersBackoff()
  async throws
{
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [], hold: { _ in true }, release: {},
    route: { _ in nil }, reconcile: { _ in }, retryDelay: .zero)
  defer { runtime.retire() }
  vault.time = entry.sendAt
  vault.answer = .response(GmailReply(status: 429, body: "{}"))
  // The pass commits its answer, then only the read after it fails.
  var fail = false
  vault.onRequest = { fail = true }
  func snapshot() {
    vault.beforeRead = {
      if fail, vault.document?.contains(#""state":"sending""#) == false {
        fail = false
        throw MailboxFailure.locked
      }
      snapshot()
    }
  }
  snapshot()
  #expect(await runtime.resumeDelivery(foreground: false))
  #expect(!fail && vault.submissions.count == 1)
}

@Test(.hangLimit) @MainActor func interruptedOutboxRetryReleasesItsBackgroundTime()
  async throws
{
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  var releases = 0
  func runtime(retryDelay: Duration) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: vault.reopen(), workers: [], hold: { _ in true }, release: { releases += 1 },
      route: { _ in nil }, reconcile: { _ in }, retryDelay: retryDelay)
  }
  // Only the delivery pass fails, then the system cancels the retry.
  let cancelled = runtime(retryDelay: .seconds(600))
  vault.beforeRead = { throw MailboxFailure.locked }
  let background = Task { await cancelled.resumeDelivery(foreground: false) }
  try await waitUntil { vault.beforeRead == nil }
  background.cancel()
  #expect(await !background.value)
  #expect(releases == 1 && vault.submissions.isEmpty)
  cancelled.retire()

  // The app opens and delivers while the background call waits to retry.
  vault.time = entry.sendAt
  let opened = runtime(retryDelay: .milliseconds(300))
  defer { opened.retire() }
  vault.beforeRead = {
    vault.beforeRead = { throw MailboxFailure.locked }; throw MailboxFailure.locked
  }
  let waiting = Task { await opened.resumeDelivery(foreground: false) }
  try await waitUntil { vault.beforeRead != nil }
  try await waitUntil { vault.beforeRead == nil }
  await opened.resumeDelivery(foreground: true)
  #expect(await waiting.value)
  #expect(vault.submissions == [entry.message] && releases == 2)
}

// The system or the app's own limit ends a background call that still waits for Gmail.
@Test(.hangLimit) @MainActor func endingABackgroundCallEndsOnlyItsOwnTime() async throws {
  let vault = DeliveryFixture()
  _ = try await vault.admit()
  var holds = [String]()
  func runtime(_ name: String, replacing previous: RefreshCoordinator? = nil) throws
    -> RefreshCoordinator
  {
    RefreshCoordinator(
      outbox: try previous?.outbox ?? DraftRepository(vault).outbox(), workers: [],
      replacing: previous,
      hold: { _ in
        holds.append(name)
        return true
      }, release: { holds.removeAll { $0 == name } }, route: { _ in nil }, reconcile: { _ in })
  }
  func background(_ runtime: RefreshCoordinator) async -> (
    call: Task<Bool, Never>, answer: () -> Void
  ) {
    let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
    let (answered, answer) = AsyncStream.makeStream(of: Void.self)
    vault.duringSubmit = {
      submit.finish()
      for await _ in answered {}
    }
    let call = Task { await runtime.resumeDelivery(foreground: false) }
    for await _ in submitted {}
    return (call, { answer.finish() })
  }

  // Its time ends before `cancel` returns, because the app must stop right after it.
  let first = try runtime("first")
  let expired = await background(first)
  #expect(holds == ["first"])
  expired.call.cancel()
  #expect(holds.isEmpty)
  expired.answer()
  #expect(await !expired.call.value)

  // The app opens during another call and takes over that time.
  _ = try await vault.admit()
  let opened = await background(first)
  let foreground = Task { await first.resumeDelivery(foreground: true) }
  try await waitUntil { first.active }
  opened.call.cancel()
  #expect(holds == ["first"])
  opened.answer()
  _ = await (opened.call.value, foreground.value)
  first.suspend()
  #expect(holds.isEmpty)

  // It opens again during a call, and a new password replaces the runtime. The person leaves
  // the app again before that call ends, with a message left to send.
  _ = try await vault.admit()
  let next = try await vault.admit()
  let retired = await background(first)
  let second = try runtime("second", replacing: first)
  defer { second.retire() }
  let takeover = Task { await second.resumeDelivery(foreground: true) }
  try await waitUntil { second.active }
  _ = try await second.drafts.create(vault.draft(), profile: "personal")
  #expect(holds == ["second"])
  second.suspend()
  retired.call.cancel()
  #expect(holds == ["second"])
  retired.answer()
  #expect(await !retired.call.value)
  _ = await takeover.value
  #expect(vault.submissions.last == next.message && holds.isEmpty)
}

// Adding, removing or moving a mailbox replaces the runtime while a person writes.
@MainActor private struct WritingWindows {
  let vault = DeliveryFixture()
  let drafts: DraftRepository
  let scenes = MobileScenes()

  init() { drafts = DraftRepository(vault) }

  func write(_ text: String, in id: Draft.ID? = nil) async throws -> MobileScene {
    let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
    let scene = MobileScene(
      connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
      drafts: drafts, outbox: vault.reopen(), catalog: InterfaceCatalog())
    scenes.insert(scene)
    scene.open(id: id)
    try await waitUntil { scene.composer != nil }
    try #require(scene.composer).edit { $0.body = Draft.paragraphs(text) }
    return scene
  }
}

@Test(.hangLimit) @MainActor func aReplacedSceneKeepsTheComposersLastInput() async throws {
  let windows = WritingWindows()
  let scene = try await windows.write("Typed")
  let composer = try #require(scene.composer)
  composer.editor.mount()
  #if os(macOS)
    composer.editor.view.string = "Last input"
  #else
    composer.editor.view.text = "Last input"
  #endif
  windows.vault.invalidated = true
  let next = DraftRepository(windows.vault)
  windows.scenes.retire(for: next)
  windows.vault.invalidated = false
  #expect(try await next.recovered(profile: "personal").map(\.body.text) == ["Last input"])
}

@Test(.hangLimit) @MainActor func everyWindowsTextWaitsForTheNextRuntime() async throws {
  let windows = WritingWindows()
  let first = try await windows.write("First")
  var second: MobileScene? = try await windows.write("Second")
  windows.scenes.retire(for: nil)
  #expect(second?.composer?.retire() == nil)
  // Its window closes before the account has a runtime again.
  second = nil
  let next = DraftRepository(windows.vault)
  windows.scenes.retire(for: next)
  let offered = try await next.recovered(profile: "personal")
  #expect(Set(offered.map(\.body.text)) == ["First", "Second"])
  withExtendedLifetime(first) {}
}

// The mailbox that stays after a removal can need a sign-in, so no window opens before the app ends.
@Test(.hangLimit) @MainActor func unsavedTextIsSavedWithoutAMailboxToShow() async throws {
  let windows = WritingWindows()
  let scene = try await windows.write("Typed")
  let next = DraftRepository(windows.vault)
  windows.scenes.save(in: next)
  #expect(scene.composer?.closed == false)
  windows.scenes.retire(for: nil)
  windows.scenes.save(in: next)
  #expect(try await next.recovered(profile: "personal").map(\.body.text) == ["Typed"])
  let relaunched = DraftRepository(windows.vault)
  #expect(try await relaunched.recovered(profile: "personal").map(\.body.text) == ["Typed"])
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func twoWindowsOnOneDraftOfferItsNewestText(firstTypesLast: Bool) async throws {
  let windows = WritingWindows()
  let first = try await windows.write("First")
  let id = try #require(first.composer).draft.id
  let second = try await windows.write("Second", in: id)
  if firstTypesLast { first.composer?.edit { $0.body = Draft.paragraphs("First again") } }
  let next = DraftRepository(windows.vault)
  windows.scenes.retire(for: next)
  #expect(
    try await next.recovered(profile: "personal").map(\.body.text)
      == [firstTypesLast ? "First again" : "Second"])
  withExtendedLifetime(second) {}
}

// A full store keeps the text only in memory, and another mailbox change closes the window while
// Restore opens it.
@Test(.hangLimit) @MainActor func restoredTextOutlivesAWindowThatCloses() async throws {
  let windows = WritingWindows()
  let vault = windows.vault
  let scene = try await windows.write("Typed")
  let id = try #require(scene.composer).draft.id
  vault.refuseJournal = true
  let next = DraftRepository(vault)
  windows.scenes.retire(for: next)
  #expect(try await next.recovered(profile: "personal").map(\.id) == [id])
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  let window = MobileScene(
    connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
    drafts: next, outbox: vault.reopen(), catalog: InterfaceCatalog())
  windows.scenes.insert(window)
  vault.beforeRead = { windows.scenes.retire(for: nil) }
  window.open(id: id, recovering: true)
  try await waitUntil { vault.beforeRead == nil && !window.opening }
  #expect(window.composer == nil)
  let last = DraftRepository(vault)
  windows.scenes.retire(for: last)
  #expect(try await last.recovered(profile: "personal").map(\.body.text) == ["Typed"])
}

// Another mailbox change can replace the next runtime before or while it journals the text.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func unsavedTextOutlivesAReplacementThatIsReplaced(refused: Bool) async throws {
  let windows = WritingWindows()
  let scene = try await windows.write("Typed")
  let replaced = DeliveryFixture()
  replaced.document = windows.vault.document
  replaced.invalidated = true
  replaced.isCurrent = false
  let skipped = DraftRepository(replaced)
  windows.scenes.retire(for: skipped)
  if refused { _ = try? await skipped.recovered(profile: "personal") }
  let next = DraftRepository(windows.vault)
  windows.scenes.retire(for: next)
  #expect(try await next.recovered(profile: "personal").map(\.body.text) == ["Typed"])
  withExtendedLifetime(scene) {}
}

// A locked device refuses the text like a replaced registration, but keeps the repository.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func textThatALockDelayedStaysDiscarded(readWhileLocked: Bool) async throws {
  let windows = WritingWindows()
  let vault = windows.vault
  let scene = try await windows.write("Checkpointed")
  let composer = try #require(scene.composer)
  try await composer.session.checkpoint()
  composer.edit { $0.body = Draft.paragraphs("Typed") }
  let next = DraftRepository(vault)
  if readWhileLocked {
    vault.invalidated = true
    vault.isCurrent = false
    windows.scenes.retire(for: next)
    await #expect(throws: DraftFailure.stale) { try await next.recovered(profile: "personal") }
    vault.invalidated = false
    vault.isCurrent = true
  } else {
    // The registration is readable again when the refused write returns.
    vault.journalFailures = [SessionFailure.locked]
    windows.scenes.retire(for: next)
    try await waitUntil { vault.journalFailures.isEmpty }
  }
  #expect(try await next.recovered(profile: "personal").map(\.body.text) == ["Typed"])
  try await next.discardRecovery(id: composer.draft.id, profile: "personal")
  let last = DraftRepository(vault)
  windows.scenes.retire(for: last)
  #expect(try await last.recovered(profile: "personal").isEmpty)
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func unlockingBetweenTwoWindowsKeepsTheNewestText(checkpointed: Bool) async throws {
  let windows = WritingWindows()
  let first = try await windows.write("Older")
  let id = try #require(first.composer).draft.id
  let second = try await windows.write("Newest", in: id)
  if checkpointed { try await second.composer?.session.checkpoint() }
  // The device unlocks after the first write. If the older text were stored too, the last failure
  // would lose the newest.
  let stored: [(any Error)?] = checkpointed ? [nil] : [nil, nil]
  windows.vault.journalFailures = [SessionFailure.locked] + stored + [DraftFailure.unavailable]
  let next = DraftRepository(windows.vault)
  windows.scenes.retire(for: next)
  #expect(try await next.recovered(profile: "personal").map(\.body.text) == ["Newest"])
  withExtendedLifetime(second) {}
}

// A window can still wait for the replaced repository, which may keep a readable registration.
@Test(.hangLimit) @MainActor func aReplacedRepositoryLeavesRefusedTextToTheNext() async throws {
  let windows = WritingWindows()
  let scene = try await windows.write("Typed")
  let id = try #require(scene.composer).draft.id
  windows.vault.journalFailures = [SessionFailure.locked]
  let replaced = DraftRepository(windows.vault)
  windows.scenes.retire(for: replaced)
  let reader = Task { try await replaced.recovered(profile: "personal") }
  let next = DraftRepository(windows.vault)
  windows.scenes.retire(for: next)
  _ = await reader.result
  #expect(try await next.recovered(profile: "personal").map(\.body.text) == ["Typed"])
  try await next.discardRecovery(id: id, profile: "personal")
  let last = DraftRepository(windows.vault)
  windows.scenes.retire(for: last)
  #expect(try await last.recovered(profile: "personal").isEmpty)
}

@Test(.hangLimit, arguments: [false, true]) @MainActor
func unsavedTextStaysWithItsAccount(signedOut: Bool) async throws {
  let windows = WritingWindows()
  let scene = try await windows.write("Private")
  windows.scenes.retire(for: nil)
  let vault = DeliveryFixture()
  vault.document = windows.vault.document
  if signedOut { windows.scenes.signOut() } else { vault.accountID = "another" }
  let next = DraftRepository(vault)
  windows.scenes.retire(for: next)
  #expect(try await next.recovered(profile: "personal").isEmpty)
  #expect(vault.recovery.isEmpty)
  withExtendedLifetime(scene) {}
}

@Test(.hangLimit) @MainActor
func verifiedAliasReachesSendingIdentitiesAndFromAndOutlivesOtherReads() async throws {
  let vault = DeliveryFixture()
  vault.provider = .imap
  vault.verifiedAliases = ["first@example.org"]
  let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
  let scene = MobileScene(
    connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
    drafts: DraftRepository(vault), outbox: vault.reopen(), catalog: InterfaceCatalog())
  scene.open()
  try await waitUntil { scene.composer != nil }
  let composer = try #require(scene.composer)
  func listed() -> [String] { scene.sendingConnections.flatMap(\.aliases).map(\.address) }

  // The alias is verified while an earlier read is on its way back without it.
  let added = Draft.Sender(connection: worker.scope.connection.id, address: "second@example.org")
  vault.onAliases = {
    vault.onAliases = nil
    vault.verifiedAliases.append(added.address)
    scene.add(added, in: worker.scope)
    #expect(listed() == [added.address] && composer.senders.contains(added))
  }
  await scene.refreshSenders()
  #expect(listed() == ["first@example.org", added.address])
  #expect(composer.senders.map(\.address) == ["from@example.org"] + listed())

  vault.aliasError = .unavailable
  await scene.refreshSenders()
  #expect(listed() == ["first@example.org", added.address])
}
