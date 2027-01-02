import Foundation
import MailDomain
@testable import MailEngine
import Synchronization
import Testing

// Replay the page offsets and lost writes from gmail-history.test.ts. Only the
// transport and disk are substituted. A new worker sees only committed bytes.
// Most fixtures have a body for every message they are asked about.
extension CachedBodyStore {
  func savedBodies(_ ids: [String]) async throws -> Set<String> {
    let bodies = try await bodies(ids)
    return Set(zip(ids, bodies).filter { $1 != nil }.map(\.0))
  }
  func bodies(_ ids: [String]) async throws -> [String?] {
    var bodies = [String?]()
    for id in ids { bodies.append(try await body(id: id, readOnly: true)) }
    return bodies
  }
}

actor Gmail: GmailTransport, GmailHistoryStore, IMAPBodyCache, CategorySync, MailExportSource,
  RevocationSource, AccessLossSource
{
  private let losses = Mutex([@Sendable () -> Void]())
  nonisolated func onAccessLost(_ observer: @escaping @Sendable () -> Void) {
    losses.withLock { $0.append(observer) }
  }
  nonisolated func loseAccess() { for observer in losses.withLock({ $0 }) { observer() } }
  let removal = AsyncStream.makeStream(of: Void.self)
  @MainActor func revocations() -> AsyncStream<Void> { removal.stream }
  let scope: MailboxScope
  private var document: String?
  var savedSnoozes: StoredPreferences = (0, nil)
  var refusesSnoozes = false
  var snoozeFailure: MailboxFailure?
  let formerEpochs: [String]
  private var revision = 0
  private var files = [String: String]()
  private var labels = [String: [String]]()
  private var sharedThread: String?
  func groupThreads() { sharedThread = "conversation" }
  private var destination = "Label_1"
  private var head = 1
  private var rejectCommit = false
  private var unansweredCommit = false
  private var rejectToken = false
  private var failures = 0
  private var requestFailure: MailboxFailure?
  func failRequests(_ failure: MailboxFailure?) { requestFailure = failure }
  private var unreadableMessage: String?
  /// Gmail answers 503 when asked for this message alone.
  func failMetadata(of id: String?) { unreadableMessage = id }
  private var lost = false
  private var stopped: Int?
  private var history = [Int: [String: Any]]()
  private var expired = 0
  private(set) var histories = 0
  private(set) var labelReads = 0
  private(set) var profileReads = 0
  private(set) var pages = [Int]()
  private(set) var pageTimes = [ContinuousClock.Instant]()
  private(set) var effects = 0
  private(set) var requests = 0
  private(set) var mailboxReads = 0
  private var fullMessage: String?
  private(set) var rawSources = [String: Data]()
  func supplyRaw(_ id: String, _ bytes: Data) { rawSources[id] = bytes }
  private(set) var sourceReads = 0
  private var sourceFailure: MailboxFailure?
  func refuseSource(_ failure: MailboxFailure?) { sourceFailure = failure }
  func readSource(_ id: String) throws -> Data {
    sourceReads += 1
    if let sourceFailure { throw sourceFailure }
    guard let raw = rawSources[id] else { throw MailboxFailure.unavailable }
    return raw
  }
  func supplyMessage(_ json: String) { fullMessage = json }
  private var replacedBodies = [String: String]()
  /// The next read of the message downloads this text.
  func replaceBody(_ id: String, with text: String) {
    let text = Data(text.utf8)
    savedBodies[id] = nil
    replacedBodies[id] = """
      {"id":"\(id)","threadId":"\(id)","payload":
        {"mimeType":"text/plain","body":{"size":\(text.count),"data":"\(text.base64EncodedString())"}}}
      """
  }
  // The HTML of single messages, with a file and what else Gmail would send apart from the text.
  private var letters = [String: String]()
  func supplyHTML(_ id: String, _ html: String) { letters[id] = html }
  private(set) var bodiesRead = [String]()
  private var bodyFailure: (id: String, reply: GmailReply)?
  func failBody(_ id: String, _ reply: GmailReply) { bodyFailure = (id, reply) }
  private var onBodyRead: (id: String, gate: Gate)?
  func holdBody(_ id: String) -> Gate {
    let gate = Gate()
    onBodyRead = (id, gate)
    return gate
  }
  // Messages moved in from another connection, by Gmail ID, and each message's Message-ID.
  private(set) var imported = [String: (bytes: Data, labels: [String])]()
  private var messageIDs = [String: String]()
  private var loseImportReply = false
  func holdMessage(_ id: String, messageID: String) {
    labels[id] = ["INBOX"]
    messageIDs[id] = messageID
  }
  func loseImport() { loseImportReply = true }
  private(set) var bodyRequests = 0
  private(set) var admissions = [[String]]()
  private(set) var savedBodies = [String: String]()
  private(set) var prefetched = [String]()

  private var onBody: (@Sendable () async throws -> Void)?
  func beforeBody(
    skipping count: Int = 0, _ action: @Sendable @escaping () async throws -> Void
  ) {
    onBody = count == 0 ? action : { await self.beforeBody(skipping: count - 1, action) }
  }
  // Only a body read through the vault's device check can reach Unwired's server.
  private(set) var checkedBodyReads = 0
  // Every call that asks Unwired's server about this device, as in GmailMailboxAccess.
  private(set) var deviceChecks = 0
  private var full = false
  func fillCache(_ value: Bool) { full = value }
  private var onCache: (@Sendable () async -> Void)?
  func afterCache(_ action: @Sendable @escaping () async -> Void) { onCache = action }
  func exportSnapshot() throws -> (address: String, snapshot: MailboxDocument) {
    ("me@example.org", try stored())
  }
  func exportBody(id: String) -> String? { savedBodies[id] }
  func evictBody(_ id: String) { savedBodies[id] = nil }
  /// Takes the place of text that must not open and could not be replaced.
  func excludeBody(_ id: String) {
    savedBodies[id] = #"{"version":2,"id":"\#(id)","excluded":true}"#
  }
  func saveBody(_ id: String, text: String) {
    savedBodies[id] = #"{"version":2,"id":"\#(id)","text":"\#(text)"}"#
  }
  func body(id: String, readOnly: Bool) async throws -> String? {
    checkedBodyReads += 1
    deviceChecks += 1
    try requireUnlocked()
    let action = onBody
    onBody = nil
    try await action?()
    return savedBodies[id]
  }
  private(set) var bodyBatches = [[String]]()
  private(set) var bodyLists = 0
  private var bodyListFailures = 0
  private var bodyListFailure = MailboxFailure.unavailable
  func failBodyLists(_ count: Int, with failure: MailboxFailure = .unavailable) {
    (bodyListFailures, bodyListFailure) = (count, failure)
  }
  private var savesWhileListing = false
  /// Each list of the saved bodies then meets a save in another mailbox of the account.
  func saveWhileListing() { savesWhileListing = true }
  func savedBodies(_ ids: [String]) async throws -> Set<String> {
    if savesWhileListing { BodyWrites.add(in: scope.account) }
    deviceChecks += 1
    await onDeviceCheck?()
    bodyLists += 1
    try requireUnlocked()
    guard bodyListFailures == 0 else {
      bodyListFailures -= 1
      throw bodyListFailure
    }
    return Set(ids).intersection(savedBodies.keys)
  }
  func bodies(_ ids: [String]) async throws -> [String?] {
    try requireUnlocked()
    bodyBatches.append(ids)
    let action = onBody
    onBody = nil
    try await action?()
    let read = ids.map { savedBodies[$0] }
    let reply = onBodies
    onBodies = nil
    await reply?()
    return read
  }
  private var onBodies: (@Sendable () async -> Void)?
  /// Runs once a batch is read, before the caller has it.
  func afterBodies(_ action: @Sendable @escaping () async -> Void) { onBodies = action }
  @discardableResult func cache(
    _ document: String, id: String, preflight: Bool = true, protectedIDs: [String],
    revision: MailboxRevision
  ) async throws(MailboxFailure) -> Bool {
    if preflight { deviceChecks += 1 }
    guard try revision == stored().revision else { throw .conflict }
    guard !full else { return false }
    admissions.append(protectedIDs)
    savedBodies[id] = document
    if !preflight { prefetched.append(id) }
    let action = onCache
    onCache = nil
    await action?()
    return true
  }

  private var failCategories = false
  func failNextCategoryCommit() { failCategories = true }
  private var categoryFile: (revision: Int, document: String?) = (0, nil)
  /// Leaves a mailbox saved before Categories existed.
  func forgetCategories() { categoryFile = (0, nil) }
  // The records every trusted device shares. Without them Private Sync cannot be reached.
  private var sharedCategories: CategoryRecords?
  func share(_ records: CategoryRecords) { sharedCategories = records }
  func pullCategories(_ messages: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) {
    guard let sharedCategories else { throw MailboxFailure.unavailable }
    return try await sharedCategories.pull(messages)
  }
  func pushCategories(_ content: String, message: String, over stored: CollectionRecord?)
    async throws -> Bool
  {
    guard let sharedCategories else { throw MailboxFailure.unavailable }
    return try await sharedCategories.push(content, message: message, over: stored)
  }
  func categories() throws(MailboxFailure) -> (revision: Int, document: String?) {
    try requireUnlocked()
    return categoryFile
  }
  func commitCategories(_ document: String, expectedRevision: Int) throws(MailboxFailure) -> Int {
    try requireUnlocked()
    guard expectedRevision == categoryFile.revision else { throw .conflict }
    if failCategories {
      failCategories = false
      throw .unavailable
    }
    categoryFile = (expectedRevision + 1, document)
    return categoryFile.revision
  }

  private var headers = [String: [String: String]]()
  private var snippets = [String: String]()
  /// Gmail's own preview, which also has the text that the sender hid.
  func preview(_ id: String, as snippet: String) { snippets[id] = snippet }
  private var threads = [String: String]()
  /// Delivers a described message as a new Gmail history event.
  func deliver(
    _ id: String, from: String, andFrom second: String? = nil, subject: String,
    list: String? = nil, thread: String? = nil, labels: [String] = ["INBOX", "UNREAD"]
  ) {
    headers[id] = ["From": from, "Subject": subject, "List-Id": list ?? ""]
    headers[id]?["from"] = second
    threads[id] = thread
    change([id], to: labels, event: "messagesAdded")
  }

  init(
    count: Int, account: String = "account", connection: MailboxScope.Connection.ID? = nil,
    epoch: String? = "1", formerEpochs: [String] = [], profile: String? = nil
  ) {
    self.formerEpochs = formerEpochs
    scope = MailboxScope(
      account: account, connection: connection ?? .init(stringLiteral: UUID().uuidString),
      epoch: epoch, generation: "1", profile: profile)
    for index in 1...count { labels[String(index)] = ["INBOX", "UNREAD", "Label_2"] }
  }

  func worker() -> MailboxWorker { MailboxWorker(mailbox: self, profile: "personal") }

  private var labelFailure: GmailReply?
  func failLabels(_ reply: GmailReply?) { labelFailure = reply }
  private var onLabels: (@Sendable () async -> Void)?
  func beforeLabels(_ action: @Sendable @escaping () async -> Void) { onLabels = action }
  private var failedLabel: String?
  func failListing(_ label: String?) { failedLabel = label }
  private var pageFailure: (reply: GmailReply, lock: Bool)?
  private var onPage: (@Sendable () async -> Void)?
  func beforePage(_ action: @Sendable @escaping () async -> Void) { onPage = action }
  private var onHistory: (@Sendable () async -> Void)?
  func beforeHistory(_ action: @Sendable @escaping () async -> Void) { onHistory = action }
  func failPage(_ reply: GmailReply, lock: Bool = false) { pageFailure = (reply, lock) }
  private var writeFailure: GmailReply?
  func failWrite(_ reply: GmailReply) { writeFailure = reply }
  private var cacheOnly = false
  func useCache(_ value: Bool) { cacheOnly = value }
  private var advances = 0
  func advanceDuringPaging(_ count: Int) { advances = count }
  private var locked = false
  func lock(_ value: Bool) { locked = value }
  // As the vault does, each operation that finds the lock tells of it.
  private func requireUnlocked() throws(MailboxFailure) {
    guard locked else { return }
    loseAccess()
    throw .locked
  }
  private var deviceRemoved = false
  func removeDevice() { deviceRemoved = true }
  private var filesLost = false
  func loseFiles(_ value: Bool) { filesLost = value }
  private var superseded: MailboxDocument?
  func returnOnce(_ stale: MailboxDocument) { superseded = stale }

  private var onRead: (@Sendable () async throws(MailboxFailure) -> Void)?
  func beforeRead(_ action: (@Sendable () async throws(MailboxFailure) -> Void)?) {
    onRead = action
  }
  /// Runs while Unwired's server says whether this device was removed.
  private var onDeviceCheck: (@Sendable () async -> Void)?
  func beforeDeviceCheck(_ action: (@Sendable () async -> Void)?) { onDeviceCheck = action }
  private var unreadable = false
  func failReads(_ value: Bool) { unreadable = value }
  func read() async throws(MailboxFailure) -> MailboxDocument {
    deviceChecks += 1
    await onDeviceCheck?()
    try await onRead?()
    if unreadable { throw .unavailable }
    return try await saved()
  }
  /// Still answers while `failReads` holds, as this device's own files do.
  func readLocally() async throws(MailboxFailure) -> MailboxDocument {
    try await onRead?()
    let document = try await saved()
    await onLocalRead?()
    return document
  }
  // Runs when a local read already holds its document.
  private var onLocalRead: (@Sendable () async -> Void)?
  func duringLocalReads(_ action: (@Sendable () async -> Void)?) { onLocalRead = action }
  private func saved() async throws(MailboxFailure) -> MailboxDocument {
    let document = try stored()
    let action = onceRead
    onceRead = nil
    await action?()
    return document
  }
  // Runs once, when a read already holds its document.
  private var onceRead: (@Sendable () async -> Void)?
  func duringRead(_ action: @Sendable @escaping () async -> Void) { onceRead = action }

  /// Runs `save` during the next read after `earlier` others, so that its commit overtakes it.
  func overtakeRead(after earlier: Int, by save: @escaping @Sendable () async -> Void) {
    duringRead { [self] in
      if earlier == 0 { await save() } else { await overtakeRead(after: earlier - 1, by: save) }
    }
  }

  private func stored() throws(MailboxFailure) -> MailboxDocument {
    // Locked storage says so even to a read that was cancelled meanwhile.
    try requireUnlocked()
    if Task.isCancelled { throw .cancelled }
    mailboxReads += 1
    guard !deviceRemoved else { throw .deviceRevoked }
    if let superseded { self.superseded = nil; return superseded }
    return MailboxDocument(
      revision: .init(scope: scope, number: revision), document: document, cacheOnly: cacheOnly)
  }

  private(set) var segmentReads = 0
  private var segmentGate: Gate?
  func holdNextSegment() -> Gate {
    let gate = Gate()
    segmentGate = gate
    return gate
  }

  func segment(_ name: String) async throws(MailboxFailure) -> String {
    segmentReads += 1
    if let gate = segmentGate {
      segmentGate = nil
      do { try await gate.hold() } catch { throw .cancelled }
    }
    if advances > 0 { revision += 1; advances -= 1 }
    guard !filesLost, let file = files[name] else { throw .unavailable }
    return file
  }

  private var onCommit: (@Sendable () async -> Void)?
  func duringCommit(_ action: @Sendable @escaping () async -> Void) { onCommit = action }
  private var onCommitReply: (@Sendable () async -> Void)?
  func beforeCommitReply(_ action: @Sendable @escaping () async -> Void) { onCommitReply = action }
  func saveElsewhere() { revision += 1 }

  func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
  {
    deviceChecks += 1
    let action = onCommit
    onCommit = nil
    await action?()
    guard try expectedRevision == stored().revision else { throw .conflict }
    if let refused, document.contains(refused.text), self.document?.contains(refused.text) != true {
      self.refused = nil
      await refused.action()
      throw .unavailable
    }
    if rejectCommit {
      rejectCommit = false
      throw .unavailable
    }
    self.document = document
    revision += 1
    if unansweredCommit {
      unansweredCommit = false
      throw .unavailable
    }
    let saved = try stored().revision
    let reply = onCommitReply
    onCommitReply = nil
    await reply?()
    return saved
  }

  func commit(
    document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    if overtaking > 0 { overtaking -= 1; revision += 1 }
    let next = try await commit(document: document, expectedRevision: expectedRevision)
    files.merge(segments) { _, new in new }
    files = files.filter { keep.contains($0.key) }
    return next
  }

  // The app's store takes saved bodies with a commit for every provider.
  func commit(
    document: String, expectedRevision: MailboxRevision,
    history: (segments: [String: String], keep: Set<String>)?, removing bodies: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    let next =
      if let history {
        try await commit(
          document: document, expectedRevision: expectedRevision, segments: history.segments,
          keep: history.keep)
      } else { try await commit(document: document, expectedRevision: expectedRevision) }
    for id in bodies { savedBodies[id] = nil }
    return next
  }

  // Something else saves just before each of the next history commits.
  private var overtaking = 0
  func overtakeHistory(_ count: Int) { overtaking = count }

  func interrupt(at offset: Int) { stopped = offset }
  func failCommit() { rejectCommit = true }
  func loseCommitReply() { unansweredCommit = true }
  // Fails the first commit that adds this text, after the action.
  private var refused: (text: String, action: @Sendable () async -> Void)?
  func failCommit(adding text: String, after action: @Sendable @escaping () async -> Void) {
    refused = (text, action)
  }
  func expireToken() { rejectToken = true }
  func failWrites(_ count: Int) { failures = count }
  func loseReply() { lost = true }
  func recreate(as id: String = "Label_3") { destination = id }
  func expire() { expired = head; head += 1 }
  func state(_ id: String) -> [String] { labels[id] ?? [] }
  func change(_ ids: [String], to value: [String]?, event: String) {
    head += 1
    let entries = ids.map { id -> [String: Any] in
      let old = labels[id] ?? [], new = value ?? []
      let (from, to) = event == "labelsRemoved" ? (new, old) : (old, new)
      return ["message": ["id": id], "labelIds": to.filter { !from.contains($0) }]
    }
    for id in ids {
      labels[id] = value
      versions[id] = head
    }
    history[head] = ["id": String(head), event: entries]
  }

  func archiveAlongsideChange(_ id: String) {
    labels[id]?.removeAll { $0 == "INBOX" }
    versions[id] = head
    history[head]?["labelsRemoved"] = [["message": ["id": id], "labelIds": ["INBOX"]]]
  }
  // The history ID of each message's last change, which Gmail tells with its metadata.
  private var versions = [String: Int]()
  /// Gmail then names the last two changes on one page.
  func joinHistory() {
    let last = history.removeValue(forKey: head) ?? [:]
    head -= 1
    history[head]?.merge(last) { first, _ in first }
  }

  func deleteAlongsideChange(_ id: String) {
    labels[id] = nil
    history[head]?["messagesDeleted"] = [["message": ["id": id]]]
  }

  private var tied: [String: Int] = [:]
  func received(_ id: String, at time: Int) { tied[id] = time }

  private var onSearch: (@Sendable () async -> Void)?
  func beforeSearchReply(_ action: @Sendable @escaping () async -> Void) { onSearch = action }
  /// The searches sent here, as Gmail received them.
  private(set) var searches = [String]()
  private(set) var searchTokens = [String?]()
  private var searchFailure: MailboxFailure?, failsFirstPage = true
  func failSearch(_ failure: MailboxFailure?, firstPage: Bool = true) {
    (searchFailure, failsFirstPage) = (failure, firstPage)
  }
  // By default Gmail finds every message and offers another page.
  private var matches: (ids: [String], more: Bool)?
  func find(_ ids: [String], more: Bool = false) { matches = (ids, more) }
  // The page after `matches`.
  private var nextMatches: (ids: [String], token: String?) = ([], nil)
  func findNext(_ ids: [String], then token: String? = nil) { nextMatches = (ids, token) }

  private var onReply: (@Sendable () async -> Void)?
  func beforeReply(_ action: @Sendable @escaping () async -> Void) { onReply = action }

  private var onMetadata: (@Sendable () async throws(MailboxFailure) -> Void)?
  func duringMetadata(_ action: @Sendable @escaping () async throws(MailboxFailure) -> Void) {
    onMetadata = action
  }

  private var onWrite: (@Sendable () async -> Void)?
  func duringWrite(_ action: @Sendable @escaping () async -> Void) { onWrite = action }

  func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
    if let requestFailure { throw requestFailure }
    func json(_ data: [String: Any]) -> GmailReply {
      // The fixtures hold only JSON values.
      // swiftlint:disable:next force_try
      let body = try! JSONSerialization.data(withJSONObject: data)
      return GmailReply(status: 200, body: String(decoding: body, as: UTF8.self))
    }
    func number(_ text: String) throws(MailboxFailure) -> Int {
      guard let number = Int(text) else {
        Issue.record("Expected a number, got \(text)")
        throw .invalidated
      }
      return number
    }
    func metadata(_ id: String) throws(MailboxFailure) -> GmailReply {
      guard let labels = labels[id] else { return GmailReply(status: 404, body: "") }
      let seconds = if let time = tied[id] { time } else { try number(id) }
      var reply: [String: Any] = [
        "id": id, "threadId": sharedThread ?? threads[id] ?? id, "labelIds": labels,
        "historyId": String(versions[id] ?? 0),
        "internalDate": String(1_797_242_400_000 + seconds * 1000),
      ]
      reply["snippet"] = snippets[id]
      if let headers = headers[id] {
        // A second From field is saved as `from`.
        let fields = headers.sorted { $0.key < $1.key }
        reply["payload"] = ["headers": fields.map { ["name": $0.key, "value": $0.value] }]
      } else if let messageID = messageIDs[id] {
        reply["payload"] = ["headers": [["name": "Message-Id", "value": "<\(messageID)>"]]]
      }
      return json(reply)
    }
    switch request {
    case .search(let text, _) where text.hasPrefix("rfc822msgid:"):
      guard let id = text.firstMatch(of: #/^rfc822msgid:(\S+) in:anywhere$/#)?.1 else {
        throw .invalidated
      }
      return json(["messages": messageIDs.filter { $0.value == id }.keys.map { ["id": $0] }])
    case .importMessage(let bytes, let added):
      let id = String(900 + imported.count)
      imported[id] = (bytes, added)
      labels[id] = added
      let header = String(decoding: bytes, as: UTF8.self).firstMatch(of: #/Message-ID: <(.+?)>/#)
      messageIDs[id] = header.map { String($0.1) }
      if let subject = String(decoding: bytes, as: UTF8.self).firstMatch(of: #/Subject: (.+)/#) {
        let from = String(decoding: bytes, as: UTF8.self).firstMatch(of: #/From: (.+)/#)
        headers[id] = [
          "From": String(from?.1 ?? ""), "Subject": String(subject.1),
          "Message-Id": "<\(messageIDs[id] ?? "")>",
        ]
      }
      head += 1
      history[head] = ["id": String(head), "messagesAdded": [["message": ["id": id]]]]
      if loseImportReply {
        loseImportReply = false
        throw .unavailable
      }
      return json(["id": id, "threadId": id, "labelIds": added])
    case .search(let text, let token):
      searches.append(text)
      searchTokens.append(token)
      guard
        matches != nil
          || ["invoice", "is:unread"].contains(text.trimmingCharacters(in: .whitespaces))
      else { throw .invalidated }
      // Failing, or finding other mail, is decided when the request arrives.
      let failure = failsFirstPage || token != nil ? searchFailure : nil
      let matches = token == nil ? matches.map { ($0.ids, $0.more ? "more" : nil) } : nextMatches
      await onSearch?()
      if let failure { throw failure }
      if let matches {
        var reply: [String: Any] = ["messages": matches.0.map { ["id": $0] }]
        reply["nextPageToken"] = matches.1
        return json(reply)
      }
      return json(["messages": labels.keys.map { ["id": $0] }, "nextPageToken": "more"])
    case .body(let message, let part):
      guard message.scope == scope else { throw .invalidated }
      bodyRequests += 1
      let delayed = onReply
      onReply = nil
      await delayed?()
      let bytes = Data("Invoice \(message.id)".utf8)
      if let part {
        if part == "interrupted" { return GmailReply(status: 503, body: "") }
        if part == "limited" { return GmailReply(status: 429, body: "") }
        if part == "unauthorized" { return GmailReply(status: 401, body: "") }
        if part == "photo" {
          let html = Data(#"<img src="cid:logo">"#.utf8)
          return json(["size": html.count, "data": html.base64EncodedString()])
        }
        guard part == "text" else { throw .invalidated }
        return json(["size": bytes.count, "data": bytes.base64EncodedString()])
      }
      bodiesRead.append(message.id)
      if let held = onBodyRead, held.id == message.id {
        onBodyRead = nil
        do { try await held.gate.hold() } catch { throw .cancelled }
      }
      if let failed = bodyFailure, failed.id == message.id {
        bodyFailure = nil
        return failed.reply
      }
      if let html = letters[message.id].map({ Data($0.utf8) }) {
        return json([
          "id": message.id, "threadId": message.threadId?.rawValue ?? "",
          "payload": [
            "mimeType": "multipart/related",
            "parts": [
              [
                "mimeType": "text/html",
                "body": ["size": html.count, "data": html.base64EncodedString()],
              ],
              [
                "mimeType": "image/png", "headers": [["name": "Content-ID", "value": "<logo>"]],
                "body": ["attachmentId": "interrupted", "size": 20],
              ],
            ],
          ],
        ])
      }
      if let body = replacedBodies[message.id] ?? fullMessage {
        return GmailReply(status: 200, body: body)
      }
      let payload: [String: Any] = [
        "mimeType": "multipart/mixed",
        "headers": [["name": "Content-Type", "value": "multipart/mixed; boundary=example"]],
        "parts": [
          [
            "mimeType": "text/plain", "filename": "attached.txt",
            "body": ["attachmentId": "file", "size": 20],
          ],
          ["mimeType": "text/plain", "body": ["attachmentId": "text", "size": bytes.count]],
        ],
      ]
      return json([
        "id": message.id, "threadId": message.threadId?.rawValue ?? "", "payload": payload,
      ])
    case .profile:
      profileReads += 1
      return json(["historyId": String(head), "messagesTotal": labels.count])
    case .labels:
      labelReads += 1
      let action = onLabels
      onLabels = nil
      await action?()
      if let labelFailure { return labelFailure }
      return json([
        "labels": [
          ["id": destination, "name": "Travel", "type": "user"],
          ["id": "Label_2", "name": "Work", "type": "user"],
        ]
      ])
    case .list(let label, let token):
      if let label, label == failedLabel { return GmailReply(status: 503, body: "") }
      let start = try number(token ?? "0")
      if label == nil {
        pages.append(start)
        pageTimes.append(.now)
        let action = onPage
        onPage = nil
        await action?()
      }
      if label == nil, let failure = pageFailure {
        pageFailure = nil
        locked = failure.lock
        return failure.reply
      }
      if start == stopped { stopped = nil; throw .unavailable }
      if token != nil && rejectToken {
        rejectToken = false; return GmailReply(status: 400, body: "")
      }
      let ids = labels.filter { entry in label.map(entry.value.contains) ?? true }.keys
        .compactMap(Int.init).sorted(by: >)
      let page = ids.dropFirst(start).prefix(label == nil ? 100 : 50)
      var result: [String: Any] = ["messages": page.map { ["id": String($0)] }]
      if start + page.count < ids.count { result["nextPageToken"] = String(start + page.count) }
      return json(result)
    case .history(let id):
      histories += 1
      let action = onHistory
      onHistory = nil
      await action?()
      let start = try number(id)
      if start <= expired { return GmailReply(status: 404, body: "") }
      var result: [String: Any] = ["historyId": String(head)]
      let later = history.keys.filter { $0 > start }.sorted()
      if let next = later.first.flatMap({ history[$0] }) {
        result["history"] = [next]
        if later.count > 1 { result["nextPageToken"] = "more" }
      }
      return json(result)
    case .metadata(let target):
      let action = onMetadata
      onMetadata = nil
      try await action?()
      if target.id == unreadableMessage { return GmailReply(status: 503, body: "") }
      return try metadata(target.id)
    case .modify(let target, let add, let remove):
      let action = onWrite
      onWrite = nil
      await action?()
      requests += 1
      if let writeFailure { self.writeFailure = nil; return writeFailure }
      if failures > 0 { failures -= 1; throw .unavailable }
      guard let old = labels[target.id] else { return GmailReply(status: 404, body: "") }
      let new = old.filter { !remove.contains($0) } + add.filter { !old.contains($0) }
      if old != new {
        effects += 1
        head += 1
        versions[target.id] = head
      }
      labels[target.id] = new
      if lost { lost = false; throw .unavailable }
      // Gmail's reply does not name the history ID.
      let reply = json([
        "id": target.id, "threadId": sharedThread ?? threads[target.id] ?? target.id,
        "labelIds": new,
      ])
      let delayed = onReply
      onReply = nil
      await delayed?()
      return reply
    }
  }
}

func snapshot(_ inbox: MailboxWorker.Inbox) async throws -> MailboxWorker.Snapshot {
  var updates = inbox.snapshots.makeAsyncIterator()
  return try #require(await updates.next())
}

// The cases of gmail-inbox.test.ts.
@Test func findsTheAddressABlockMatchesBehindAnyDisplayName() async throws {
  let address = "maya@example.org"
  let other = "Other <other@example.org>"
  let named = [
    (#""Maya \"MC\" Chen" <\#(address)>"#, #"Maya "MC" Chen"#),
    ("\"Studio <support>\" <\(address)>", "Studio <support>"),
    ("Maya \"MC\" Chen <\(address)>", "Maya MC Chen"),
    ("\"Maya\" (work) <\(address)>", "Maya (work)"),
    ("\"Maya\" <\(address)> (work)", "Maya"),
    ("\(address) (Maya Chen)", address),
    ("\"Maya <\(address)>", "Maya"),
    ("<\(address)>", address),
    // A comma in a name, a quoted name or a comment separates nothing.
    ("\"Company, real@example.org\" <\(address)>", "Company, real@example.org"),
    ("Company (a, real@example.org) <\(address)>", "Company (a, real@example.org)"),
    ("Company, Other <\(address)>", "Company, Other"),
    ("real@example.org <\(address)>", "real@example.org"),
    ("Company @ Work, Inc. <\(address)>", "Company @ Work, Inc."),
    ("Company @ St. Marks, London <\(address)>", "Company @ St. Marks, London"),
    ("Company @ St. Marks, London\r\n <\(address)>", "Company @ St. Marks, London"),
    ("Company @Work, Inc. <\(address)>", "Company @Work, Inc."),
  ]
  let several = [
    "\"Company\" <real@example.org>, \(other)", "Company <real@example.org>, \(other) (work)",
    "real@example.org, \(other)", "real@example.org; \(other)",
    "real@example.org (a, b), \(other)", "\"real\"@example.org, \(other)",
    "real(comment)@example.org, \(other)", "real@\r\n example.org, \(other)",
    "real (a) @ (b) example (c).org, \(other)", "real (a) @ (b) example (c).org \"x, \(other)",
    "\"Company <real@example.org>, \(other)", "Company (work <real@example.org>, \(other)",
    "Company <real@example.org> \(other)",
    // A domain literal, or a space or comment after the `@` or a dot of the domain.
    "real@[IPv6:2001:db8::1], \(other)", "real(comment)@[IPv6:2001:db8::1], \(other)",
    "real @ [192.0.2.1], \(other)", "real@\r\n [192.0.2.1], \(other)",
    "real@\r\n example.\r\n org, \(other)", "real@ example. org, \(other)",
    "real(a)@example.(b) org, \(other)", "real @\r\n example.\r\n org, \(other)",
    "real(comment)@localhost, \(other)",
    "\"real\" @localhost, \(other)", "\"real\" @ localhost; \(other)",
    "real(comment)@[IPv6:2001:db8::1], \"Acme <support>\" <other@example.org>",
  ]
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  let inbox = try await worker.open(profile: "personal")
  try await worker.refresh()
  let headers = named.map(\.0) + several
  for (index, from) in headers.enumerated() {
    await gmail.deliver("\(index + 2)", from: from, subject: "")
  }
  try await worker.refresh()
  let rows = Dictionary(
    uniqueKeysWithValues: try await snapshot(inbox).rows.map { ($0.message.id, $0.message) })
  for (index, (from, name)) in named.enumerated() {
    let row = try #require(rows["\(index + 2)"])
    #expect(row.sender == name)
    #expect(try BlockedSenders.normalize(row.address, domain: false) == address, "\(from)")
  }
  for (index, from) in several.enumerated() {
    let row = try #require(rows["\(named.count + index + 2)"])
    #expect(row.sender == row.address)
    #expect(throws: SyncFailure.rejected, "\(from)") {
      try BlockedSenders.normalize(row.address, domain: false)
    }
  }
}

// A scan that starts again from each delimiter would take minutes.
@Test(
  .hangLimit,
  arguments: [
    "<", "<@", "<a>", "\"", "\\\"", "(", "()", "@", "@ ", "@a ", "a@", ",", " ", "a", "\r\n ",
  ])
func readsALongSenderHeaderInOnePass(part: String) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  let inbox = try await worker.open(profile: "personal")
  let filler = String(repeating: part, count: 200_000 / part.utf8.count)
  let headers = [
    filler + " <a@example.org>", filler + ", <a@example.org>", "\"" + filler, filler,
    "real(" + filler + ")@localhost, Other <a@example.org>",
  ]
  for (index, from) in headers.enumerated() {
    await gmail.deliver("\(index + 2)", from: from, subject: "")
  }
  try await worker.refresh()
  #expect(try await snapshot(inbox).rows.count == headers.count + 1)
}

@Test func expiredHistoryRetainsCacheAndCommitsArrivalsOnce() async throws {
  let gmail = Gmail(count: 60)
  let arrivals = Mutex([String]())
  let worker = MailboxWorker(
    mailbox: gmail, profile: "personal",
    arrived: { rows in
      arrivals.withLock { $0 += rows.map(\.id) }
    })
  let inbox = try await worker.open(profile: "personal")
  await gmail.interrupt(at: 50)
  await #expect(throws: MailboxFailure.unavailable) {
    try await worker.refresh(allowBackfill: { false })
  }
  #expect(try await snapshot(inbox).rows.count == 50)
  #expect(try #require(try await gmail.read().document).contains(#""pageToken":"50""#))
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).rows.count == 60)
  try await worker.backfillStep()
  await gmail.change(["60"], to: nil, event: "messagesDeleted")
  await gmail.change(["61"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  await gmail.expire()
  await gmail.interrupt(at: 50)
  await #expect(throws: MailboxFailure.unavailable) {
    try await worker.refresh(allowBackfill: { false })
  }
  #expect(try await snapshot(inbox).rows.contains { $0.message.id == "1" })
  #expect(try await worker.historyPage(0, in: inbox).count == 60)
  try await worker.refresh(allowBackfill: { false })
  let restored = try await snapshot(inbox)
  #expect(restored.rows.count == 60)
  #expect(!restored.rows.contains { $0.message.id == "60" })
  #expect(restored.rows.first?.message.id == "61")
  await gmail.change(["62", "62"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  await gmail.change(["61"], to: ["INBOX"], event: "labelsRemoved")
  await gmail.failCommit()
  await #expect(throws: MailboxFailure.unavailable) {
    try await worker.refresh(allowBackfill: { false })
  }
  #expect(arrivals.withLock { $0 }.isEmpty)
  #expect(try #require(try await gmail.read().document).contains(#""historyId":"4""#))
  try await worker.refresh(allowBackfill: { false })
  try await worker.refresh(allowBackfill: { false })
  try await worker.backfillStep()
  let final = try await snapshot(inbox)
  #expect(final.rows.count == 61 && final.rows[1].message.unread == false)
  #expect(arrivals.withLock { $0 } == ["62"])
  #expect(try #require(try await gmail.read().document).contains(#""historyId":"6""#))
  #expect(try await worker.historyPage(0, in: inbox).map(\.message) == final.rows.map(\.message))
}

@Test func interruptedBackfillReopensAtCommittedPageAndFoldsChanges() async throws {
  let gmail = Gmail(count: 500)
  let first = await gmail.worker()
  try await first.refresh(allowBackfill: { false })
  try await first.backfillStep()
  try await first.backfillStep()
  await gmail.failCommit()
  await #expect(throws: MailboxFailure.unavailable) { try await first.backfillStep() }
  let worker = await gmail.worker()
  let inbox = try await worker.open(profile: "personal")
  let paused = try await snapshot(inbox)
  #expect(paused.downloaded == 200 && paused.rows.count == 200 && paused.total == 500)
  while try await worker.backfillStep() {}
  #expect(await gmail.pages == [0, 100, 200, 200, 300, 400])
  var saved = [String]()
  for index in 0..<5 { saved += try await worker.historyPage(index, in: inbox).map(\.message.id) }
  #expect(saved == (1...500).reversed().map(String.init))
  await gmail.change((1...200).map(String.init), to: ["INBOX"], event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  #expect(try await !worker.backfillStep())
  let last = try await worker.historyPage(4, in: inbox)
  #expect(last.count == 100 && last.allSatisfy { !$0.message.unread })
}

@Test(.hangLimit) func openedMailListsTheTextItsReaderShows() async throws {
  let gmail = Gmail(count: 2)
  await gmail.preview("2", as: "Hidden preheader Collapsed Big sale today")
  await gmail.preview("1", as: "Invoice")
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  #expect(rows.map(\.preview) == ["Hidden preheader Collapsed Big sale today", "Invoice"])
  let html = Data(
    """
    <div style="display:none;max-height:0">Hidden preheader</div><table><col style="visibility:collapse"><col>
    <tr><td>Collapsed</td><td>Big&nbsp;sale<br>today</td></tr></table>
    """.utf8)
  await gmail.supplyMessage(
    """
    {"id":"2","threadId":"2","payload":{"mimeType":"multipart/alternative","parts":[
      {"mimeType":"text/plain","body":{"size":6,"data":"SGlkZGVu"}},
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}}
    ]}}
    """)
  _ = try await worker.reader(rows[0], in: inbox)
  // The open window lists it at once, without another provider read.
  let requests = await gmail.histories
  #expect(
    try await snapshot(inbox).rows.map(\.preview) == ["Big sale today", "Invoice"])
  #expect(await gmail.histories == requests)

  // The next launch lists it too, although nothing was synchronized since.
  let saved = try await gmail.read().revision.number
  await worker.close(inbox)
  try await waitUntil { try await gmail.read().document?.contains(#":"Big sale"#) == true }
  let next = await gmail.worker()
  let launched = try await snapshot(next.open(profile: "personal")).rows
  #expect(launched.first?.preview == "Big sale today")
  #expect(try await gmail.read().revision.number == saved + 1)
  // Gmail sends its own preview again with every later change of the message.
  await gmail.change(["2"], to: ["INBOX"], event: "labelsRemoved")
  try await worker.refresh(allowBackfill: { false })
  let relaunched = await gmail.worker()
  let window = try await relaunched.open(profile: "personal")
  let read = try #require(try await snapshot(window).rows.first)
  #expect(!read.message.unread && read.preview == "Big sale today")

  // Once it leaves every cached view, its text leaves the document too.
  await gmail.change(["2"], to: nil, event: "messagesDeleted")
  try await relaunched.refresh(allowBackfill: { false })
  #expect(try await gmail.read().document?.contains("Big sale") == false)
}

@Test(.hangLimit) func mailOpenedDuringASynchronizationKeepsItsReaderText() async throws {
  let gmail = Gmail(count: 2)
  await gmail.preview("2", as: "Hidden Invoice 2")
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  // The synchronization has already read the mailbox when both messages open.
  await gmail.beforeHistory {
    for row in rows { _ = try? await worker.reader(row, in: inbox) }
  }
  try await worker.refresh(allowBackfill: { false })
  // Gmail sent no preview for the older message.
  #expect(try await snapshot(inbox).rows.map(\.preview) == ["Invoice 2", "Invoice 1"])
  #expect(try await gmail.read().document?.contains(#":"Invoice 2"#) == true)
}

@Test(.hangLimit) func readerTextOutsideTheCachedViewsStaysInMemory() async throws {
  let gmail = Gmail(count: 250)
  for id in ["1", "51"] { await gmail.preview(id, as: "Hidden Invoice \(id)") }
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  func older(_ id: String, in inbox: MailboxWorker.Inbox) async throws -> MailboxWorker.Row {
    let page = try await worker.historyPage(id == "1" ? 2 : 1, in: inbox)
    return try #require(page.first { $0.message.id == id })
  }
  func saves(_ text: String) async throws -> Bool {
    try await gmail.read().document?.contains(#":"\#(text)"#) == true
  }
  _ = try await worker.reader(older("1", in: inbox), in: inbox)
  var opened = try await older("1", in: inbox)
  #expect(opened.preview == "Invoice 1")
  // As the paged list and search list it, a change saves the row's own message, which keeps the
  // provider's preview.
  opened.searchRevision = await worker.savedRevision
  try await worker.organize(.read, opened, in: inbox)
  #expect(try await saves("Hidden Invoice 1\""))
  #expect(try await !saves("Invoice 1\""))
  #expect(try await older("1", in: inbox).preview == "Invoice 1")

  // Newer mail takes a saved one out of the cached views, and the commit gets no answer.
  _ = try await worker.reader(older("51", in: inbox), in: inbox)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await saves("Invoice 51"))
  await gmail.change(["251"], to: ["INBOX"], event: "messagesAdded")
  await gmail.loseCommitReply()
  _ = try? await worker.refresh(allowBackfill: { false })
  #expect(try await !saves("Invoice 51"))
  _ = await worker.savedInbox()
  #expect(try await older("51", in: inbox).preview == "Invoice 51")

  // A search that a person refines closes the only window before the next one opens.
  await worker.close(inbox)
  try await worker.refresh(allowBackfill: { false })
  let next = try await worker.open(profile: "personal")
  for id in ["1", "51"] {
    #expect(try await older(id, in: next).preview == "Invoice \(id)")
  }
}

@Test(.hangLimit) func aStaleSynchronizationKeepsLaterReaderText() async throws {
  let gmail = Gmail(count: 250)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  let row = try #require(rows.first { $0.message.id == "51" })
  _ = try await worker.reader(row, in: inbox)
  try await worker.refresh(allowBackfill: { false })
  // Newer mail takes the message out of the cached views. Another change saves its later text
  // before that synchronization can.
  await gmail.change(["251"], to: ["INBOX"], event: "messagesAdded")
  await gmail.replaceBody("51", with: "Big sale today")
  await gmail.beforeHistory {
    _ = try? await worker.reader(row, in: inbox)
    _ = try? await worker.organize(.read, rows[0], in: inbox)
  }
  try await worker.refresh(allowBackfill: { false })
  let page = try await worker.historyPage(1, in: inbox)
  #expect(page.first { $0.message.id == "51" }?.preview == "Big sale today")
}

@Test(.hangLimit, arguments: [false, true])
func anotherProcessKeepsTheReaderText(savesLaterText: Bool) async throws {
  let gmail = Gmail(count: 250)
  await gmail.preview("51", as: "Hidden Invoice 51")
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  let row = try #require(rows.first { $0.message.id == "51" })
  _ = try await worker.reader(row, in: inbox)
  try await worker.refresh(allowBackfill: { false })
  let other = await gmail.worker()
  let second = try await other.open(profile: "personal")
  // Newer mail takes the message out of the cached views.
  await gmail.change(["251"], to: ["INBOX"], event: "messagesAdded")
  if savesLaterText {
    // This process cannot save that. The other one then saves later text of the message.
    await gmail.failCommit()
    _ = try? await worker.refresh(allowBackfill: { false })
    await gmail.replaceBody("51", with: "Big sale today")
    let theirs = try await snapshot(second).rows
    _ = try await other.reader(try #require(theirs.first { $0.message.id == "51" }), in: second)
    try await other.organize(.read, theirs[0], in: second)
    try await worker.organize(.read, try #require(await snapshot(inbox).rows.last), in: inbox)
    #expect(try await gmail.read().document?.contains(#":"Big sale today"#) == true)
  }
  try await other.refresh(allowBackfill: { false })
  let expected = savesLaterText ? "Big sale today" : "Invoice 51"
  #expect(try await gmail.read().document?.contains(#":"\#(expected)"#) == false)
  _ = await worker.savedInbox()
  let page = try await worker.historyPage(1, in: inbox)
  #expect(page.first { $0.message.id == "51" }?.preview == expected)
}

@Test(.hangLimit) func openingMailDuringASynchronizationKeepsLaterReaderText() async throws {
  let gmail = Gmail(count: 250)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  let row = try #require(rows.first { $0.message.id == "51" })
  _ = try await worker.reader(row, in: inbox)
  try await worker.refresh(allowBackfill: { false })
  await gmail.replaceBody("51", with: "Big sale today")
  _ = try await worker.reader(row, in: inbox)
  await gmail.change(["251"], to: ["INBOX"], event: "messagesAdded")
  // Another message opens while the synchronization takes this one out of the cached views.
  await gmail.duringCommit { _ = try? await worker.reader(rows[0], in: inbox) }
  try await worker.refresh(allowBackfill: { false })
  let page = try await worker.historyPage(1, in: inbox)
  #expect(page.first { $0.message.id == "51" }?.preview == "Big sale today")
}

@Test(.hangLimit) func anEarlierSaveKeepsLaterReaderText() async throws {
  let gmail = Gmail(count: 250)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  let row = try #require(rows.first { $0.message.id == "51" })
  await gmail.replaceBody("51", with: "Small sale")
  _ = try await worker.reader(row, in: inbox)
  try await worker.refresh(allowBackfill: { false })
  try await gmail.cache(
    #"{"version":2,"id":"51","text":"Big sale today","attachments":[]}"#, id: "51",
    protectedIDs: [], revision: gmail.read().revision)
  let earlier = Gate(), later = Gate()
  defer { earlier.open(); later.open() }
  await gmail.beforeCommitReply { try? await earlier.hold() }
  async let change = worker.organize(.read, rows[0], in: inbox)
  await earlier.entered()
  // The change is saved, and its worker does not know yet. The message shows later text, and then
  // a synchronization takes it out of the cached views.
  _ = try await worker.reader(row, in: inbox)
  await gmail.change(["251"], to: ["INBOX"], event: "messagesAdded")
  await gmail.duringCommit { try? await later.hold() }
  async let synchronization: Void = worker.refresh(allowBackfill: { false })
  await later.entered()
  earlier.open()
  _ = try await change
  later.open()
  try await synchronization
  let page = try await worker.historyPage(1, in: inbox)
  #expect(page.first { $0.message.id == "51" }?.preview == "Big sale today")
}

@Test(.hangLimit) func anEarlierSaveKeepsAnotherProcessesLaterText() async throws {
  let gmail = Gmail(count: 250)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  while try await worker.backfillStep() {}
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first { $0.message.id == "51" })
  let other = await gmail.worker()
  let second = try await other.open(profile: "personal")
  let theirs = try await snapshot(second).rows
  await gmail.replaceBody("51", with: "Small sale")
  _ = try await worker.reader(row, in: inbox)
  let saved = Gate()
  defer { saved.open() }
  await gmail.beforeCommitReply { try? await saved.hold() }
  async let earlier: Void = worker.refresh(allowBackfill: { false })
  await saved.entered()
  // The other process saves later text, which this one publishes before its own save answers.
  _ = await other.savedInbox()
  await gmail.replaceBody("51", with: "Big sale today")
  _ = try await other.reader(try #require(theirs.first { $0.message.id == "51" }), in: second)
  try await other.organize(.read, theirs[0], in: second)
  #expect(try await gmail.read().document?.contains(#":"Big sale today"#) == true)
  _ = await worker.savedInbox()
  saved.open()
  try await earlier
  // Newer mail then takes the message out of the cached views.
  await gmail.change(["251"], to: ["INBOX"], event: "messagesAdded")
  try await other.refresh(allowBackfill: { false })
  _ = await worker.savedInbox()
  let page = try await worker.historyPage(1, in: inbox)
  #expect(page.first { $0.message.id == "51" }?.preview == "Big sale today")
}

@Test(.hangLimit) func mailDeletedWhileItOpensLeavesNoText() async throws {
  let gmail = Gmail(count: 2)
  await gmail.preview("2", as: "Hidden Invoice 2")
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first)
  await gmail.change(["2"], to: nil, event: "messagesDeleted")
  // The deletion is being saved when the message opens.
  await gmail.duringCommit {
    _ = try? await worker.reader(row, in: inbox)
    // A window cannot read the mailbox just then, and withdraws its rows.
    await gmail.lock(true)
    _ = await worker.savedInbox()
    await gmail.lock(false)
  }
  try await worker.refresh(allowBackfill: { false })
  #expect(await gmail.bodyRequests > 0)
  await worker.close(inbox)
  // The fixed sleep only shows that nothing is saved.
  try await Task.sleep(for: .milliseconds(100))
  #expect(try await gmail.read().document?.contains(#":"Invoice 2"#) == false)
}

@Test(.hangLimit) func reopeningDuringTheClosingSaveKeepsLaterText() async throws {
  let gmail = Gmail(count: 2)
  for id in ["1", "2"] { await gmail.preview(id, as: "Hidden Invoice \(id)") }
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let first = try await worker.open(profile: "personal")
  _ = try await worker.reader(snapshot(first).rows[0], in: first)
  let saving = Gate()
  defer { saving.open() }
  await gmail.duringCommit { try? await saving.hold() }
  await worker.close(first)
  await saving.entered()
  let second = try await worker.open(profile: "personal")
  _ = try await worker.reader(snapshot(second).rows[1], in: second)
  await worker.close(second)
  saving.open()
  try await waitUntil {
    let document = try await gmail.read().document ?? ""
    return ["1", "2"].allSatisfy { document.contains(#":"Invoice \#($0)"#) }
  }
}

@Test(.hangLimit) func closingSavesNoTextThatAnUnansweredSynchronizationSaved() async throws {
  let gmail = Gmail(count: 1)
  await gmail.preview("1", as: "Hidden Invoice 1")
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  _ = try await worker.reader(snapshot(inbox).rows[0], in: inbox)
  await gmail.loseCommitReply()
  _ = try? await worker.refresh(allowBackfill: { false })
  let saved = try await gmail.read()
  #expect(saved.document?.contains(#":"Invoice 1"#) == true)
  await worker.close(inbox)
  // The fixed sleep only shows that nothing changes.
  try await Task.sleep(for: .milliseconds(100))
  #expect(try await gmail.read().revision == saved.revision)
}

@Test(.hangLimit) func mailWithoutVisibleTextListsNone() async throws {
  let gmail = Gmail(count: 1)
  await gmail.preview("1", as: "Hidden preheader")
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let html = Data(#"<div style="display:none">Hidden preheader</div>"#.utf8)
  await gmail.supplyMessage(
    """
    {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
      {"mimeType":"text/html","body":{"size":\(html.count),"data":"\(html.base64EncodedString())"}},
      {"mimeType":"text/plain","filename":"attached.txt","body":{"attachmentId":"file","size":20}}
    ]}}
    """)
  _ = try await worker.reader(snapshot(inbox).rows[0], in: inbox)
  #expect(try await snapshot(inbox).rows.map(\.preview) == [""])
}

@Test(.hangLimit) func aCompleteReaderReplacesTheTextOfAnIncompleteOne() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  // Gmail sends no preview for a message that shows nothing but an image.
  func supply(text: String) async {
    await gmail.supplyMessage(
      """
      {"id":"1","threadId":"1","payload":{"mimeType":"multipart/mixed","parts":[
        {"mimeType":"text/plain","body":{"size":\(text.utf8.count),
          "data":"\(Data(text.utf8).base64EncodedString())"}},
        {"mimeType":"text/plain","filename":"attached.txt","body":{"attachmentId":"file","size":20}}
      ]}}
      """)
  }
  let row = try await snapshot(inbox).rows[0]
  await supply(text: "Plain alternative")
  _ = try await worker.reader(row, in: inbox)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).rows.map(\.preview) == ["Plain alternative"])
  await gmail.evictBody("1")
  await supply(text: "")
  _ = try await worker.reader(row, in: inbox)
  try await worker.refresh(allowBackfill: { false })
  #expect(try await snapshot(inbox).rows.map(\.preview) == [""])
}

@Test func lostMoveAndRecreatedLabelKeepLaterActions() async throws {
  let gmail = Gmail(count: 400)
  let first = await gmail.worker()
  try await first.refresh(allowBackfill: { false })
  for _ in 0..<3 { try await first.backfillStep() }
  let inbox = try await first.open(profile: "personal")
  let older = try await first.historyPage(2, in: inbox)
  let target = older[50]
  try await first.organize(.move(to: "Label_1", from: "Label_2"), target, in: inbox)
  await gmail.loseReply()
  await #expect(throws: MailboxFailure.unavailable) { try await first.reconnect() }
  let worker = await gmail.worker()
  try await worker.reconnect()
  #expect(await gmail.requests == 1)
  #expect(await gmail.state(target.message.id) == ["INBOX", "UNREAD", "Label_1"])
  let window = try await worker.open(profile: "personal")
  let row = try await worker.historyPage(2, in: window)[51]
  try await worker.organize(.move(to: "Label_1", from: "INBOX"), row, in: window)
  await gmail.failWrites(1)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  await gmail.recreate()
  let next = try #require(try await snapshot(window).rows.first)
  try await worker.organize(.read, next, in: window)
  try await worker.reconnect()
  try await worker.backfillStep()
  let result = try await snapshot(window)
  #expect(result.rejected != nil && result.pending == 0 && result.complete)
  #expect(await gmail.effects == 2)
  #expect(await gmail.state(row.message.id) == ["INBOX", "UNREAD", "Label_2"])
  #expect(await gmail.state(next.message.id) == ["INBOX", "Label_2"])
  #expect(try await worker.historyPage(2, in: window)[50].message.labels.contains("Label_1"))
}

@Test func expiredPageKeepsEarlierPassUntilReplacementFinishes() async throws {
  let gmail = Gmail(count: 150)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  try await worker.backfillStep()
  await gmail.expireToken()
  try await worker.backfillStep()
  let reopened = await gmail.worker()
  let window = try await reopened.open(profile: "personal")
  #expect(try await reopened.historyPage(0, in: window).count == 100)
  try await reopened.refresh()
  #expect(await gmail.pages == [0, 100, 0, 100])
  #expect(try await snapshot(window).downloaded == 150)
}

@Test(arguments: [MailboxWorker.Recovery.retry, .discard])
func blockedActionResumesTheTailAfterRecovery(recovery: MailboxWorker.Recovery) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first)
  try await worker.organize(.read, row, in: inbox)
  try await worker.organize(.star, row, in: inbox)
  await gmail.failWrites(5)
  for _ in 0..<6 {
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  }
  let blocked = try await snapshot(inbox)
  #expect(blocked.pending == 2 && blocked.rows.first?.message.unread == false)
  #expect(await gmail.requests == 5)
  #expect(blocked.coverage.blocked)
  let reopened = await gmail.worker()
  let id = try #require(blocked.blocked)
  await gmail.failWrites(1)
  await #expect(throws: MailboxFailure.unavailable) { try await reopened.recover(id, .retry) }
  let afterFailure = try await reopened.open(profile: "personal")
  #expect(try await snapshot(afterFailure).coverage.blocked)
  #expect(await gmail.requests == 6)
  try await reopened.recover(id, recovery)
  let window = try await reopened.open(profile: "personal")
  let settled = try await snapshot(window)
  #expect(settled.pending == 0 && settled.rows.first?.message.labels.contains("STARRED") == true)
  #expect(!settled.coverage.blocked)
  #expect(settled.rows.first?.message.unread == (recovery == .discard))
  #expect(await gmail.effects == (recovery == .discard ? 1 : 2))
}

@Test(arguments: [true, false])
func offlineRetryStillAllowsDiscardWithoutSendingAnotherArchive(offline: Bool) async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first)
  let undo = try await worker.archive(row, in: inbox)
  await gmail.failWrites(5)
  for _ in 0..<5 {
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  }
  let id = try #require(try await snapshot(inbox).blocked)
  await gmail.failRequests(.unavailable)
  await #expect(throws: MailboxFailure.unavailable) { try await worker.recover(id, .retry) }
  let stopped = try await snapshot(inbox)
  #expect(stopped.blocked == id && stopped.rows.isEmpty)
  #expect(stopped.coverage.changes.first?.failed == true)
  if !offline { await gmail.failRequests(nil) }
  try await worker.recover(id, .discard)
  let restored = try await snapshot(inbox)
  #expect(restored.pending == 0 && restored.rows.first?.message.id == row.message.id)
  await gmail.failRequests(nil)
  await #expect(throws: MailboxFailure.invalidated) { try await worker.undo(undo, in: inbox) }
  try await worker.reconnect()
  #expect(await gmail.requests == 5)
}

@Test func discardRechecksMembershipWhenRefreshEvictsTheMessage() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try #require(try await snapshot(inbox).rows.first)
  _ = try await worker.archive(row, in: inbox)
  await gmail.failWrites(5)
  for _ in 0..<5 {
    await #expect(throws: MailboxFailure.unavailable) { try await worker.reconnect() }
  }
  let id = try #require(try await snapshot(inbox).blocked)
  // The provider still has the message. A newer first page wins the discard's first commit.
  await gmail.duringCommit {
    await gmail.change((2...205).map(String.init), to: ["INBOX"], event: "messagesAdded")
    await gmail.expire()
    do { try await worker.refresh(allowBackfill: { false }) } catch { Issue.record(error) }
  }
  try await worker.recover(id, .discard)
  let settled = try await snapshot(inbox)
  #expect(settled.pending == 0 && settled.rows.first?.message.id == "205")
  #expect(await gmail.requests == 5)
}

@Test func mixedDeltaRefillsTheNewestTwoHundred() async throws {
  let gmail = Gmail(count: 202)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  await gmail.change(["1"], to: ["INBOX"], event: "labelsRemoved")
  await gmail.deleteAlongsideChange("201")
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  let rows = try await snapshot(inbox).rows
  #expect(rows.count == 200 && rows.last?.message.id == "2")
}

@Test(arguments: [1, 2])
func historicalActionSurvivesBackfillAndConcurrentRefresh(page: Int) async throws {
  let gmail = Gmail(count: 305)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  let inbox = try await worker.open(profile: "personal")
  for _ in 0..<3 { try await worker.backfillStep() }
  // Page one ends at the Inbox boundary. Page two is already outside it.
  let target = try await worker.historyPage(page, in: inbox)[99]
  try await worker.backfillStep()
  try await worker.organize(.read, target, in: inbox)
  await gmail.duringWrite {
    await gmail.change(["306"], to: ["INBOX"], event: "messagesAdded")
    try? await worker.refresh(allowBackfill: { false })
  }
  try await worker.reconnect()
  let settled = try await snapshot(inbox)
  #expect(settled.pending == 0 && settled.rows.first?.message.id == "306")
  #expect(await gmail.requests == 1)
  #expect(!settled.rows.contains { $0.message.id == target.message.id })
  #expect(try await !worker.historyPage(page, in: inbox)[99].message.unread)
  await gmail.change([target.message.id], to: nil, event: "messagesDeleted")
  try await worker.refresh(allowBackfill: { false })
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.organize(.star, target, in: inbox)
  }
}

@Test func restoredMailAppearsBeforeTheNextFold() async throws {
  let gmail = Gmail(count: 205)
  await gmail.change(["2"], to: ["TRASH"], event: "labelsAdded")
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  await gmail.change(["2"], to: ["INBOX"], event: "labelsRemoved")
  try await worker.refresh()
  var ids = [String]()
  for index in 0..<3 { ids += try await worker.historyPage(index, in: inbox).map(\.message.id) }
  #expect(ids == (1...205).reversed().map(String.init))
  let restored = try #require(
    try await worker.historyPage(2, in: inbox).first { $0.message.id == "2" })
  await gmail.change(["2"], to: nil, event: "messagesDeleted")
  await gmail.change((6...205).map(String.init), to: ["INBOX"], event: "labelsRemoved")
  try await worker.refresh()
  await #expect(throws: MailboxFailure.invalidated) {
    try await worker.organize(.star, restored, in: inbox)
  }
}

@Test func historyOverlapAfterArrivalKeepsEachMessageOnce() async throws {
  let gmail = Gmail(count: 200)
  let worker = await gmail.worker()
  try await worker.refresh(allowBackfill: { false })
  try await worker.backfillStep()
  await gmail.change(["201"], to: ["INBOX"], event: "messagesAdded")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  var ids = [String]()
  for index in 0..<3 { ids += try await worker.historyPage(index, in: inbox).map(\.message.id) }
  #expect(ids == (1...201).reversed().map(String.init))
  #expect(await gmail.pages == [0, 100, 200])
}

@Test func foldKeepsReceiptTiesInIDOrder() async throws {
  let gmail = Gmail(count: 205)
  await gmail.received("204", at: 205)
  await gmail.change(["204"], to: nil, event: "messagesDeleted")
  let worker = await gmail.worker()
  try await worker.refresh()
  await gmail.change(["204"], to: ["INBOX"], event: "labelsRemoved")
  await gmail.change((1...200).map(String.init), to: ["INBOX"], event: "labelsRemoved")
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  #expect(try await worker.historyPage(0, in: inbox).prefix(2).map(\.message.id) == ["205", "204"])
}

@Test(arguments: [false, true])
func deletedDuringWriteStaysDeleted(afterMutation: Bool) async throws {
  let gmail = Gmail(count: 205)
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let target = try await worker.historyPage(2, in: inbox)[0]
  try await worker.organize(.star, target, in: inbox)
  let remove: @Sendable () async -> Void = {
    await gmail.change(["5"], to: nil, event: "messagesDeleted")
    await gmail.change((6...205).map(String.init), to: ["INBOX"], event: "labelsRemoved")
    try? await worker.refresh()
  }
  if afterMutation { await gmail.beforeReply(remove) } else { await gmail.duringWrite(remove) }
  try await worker.reconnect()
  #expect(await gmail.effects == (afterMutation ? 1 : 0))
  #expect(try await snapshot(inbox).pending == 0)
  #expect(try await worker.historyPage(2, in: inbox).map(\.message.id) == ["4", "3", "2", "1"])
}

@Test func restoringArchiveOnlyAddsInbox() async throws {
  let gmail = Gmail(count: 1)
  await gmail.change(["1"], to: [], event: "labelsRemoved")
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let row = try await worker.historyPage(0, in: inbox)[0]
  try await worker.organize(.restore(from: "ARCHIVED"), row, in: inbox)
  try await worker.reconnect()
  #expect(await gmail.state("1") == ["INBOX"])
}

@Test(.hangLimit) @MainActor func concurrentWakesAndActionsAfterLastWindowCloses()
  async throws
{
  let gmail = Gmail(count: 2)
  let other = Gmail(count: 1)
  let id = gmail.scope.connection.id
  let arrivals = Mutex([String]())
  let (posted, post) = AsyncStream.makeStream(of: Void.self)
  let (permission, release) = AsyncStream.makeStream(of: Void.self)
  let worker = MailboxWorker(
    mailbox: gmail, profile: "personal",
    arrived: { rows in
      arrivals.withLock { $0 += rows.map(\.id) }
      post.yield()
      for await _ in permission { break }
    })
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  var counts = [Int?]()
  var preferenceRefreshes = 0
  let runtime = RefreshCoordinator(
    outbox: vault.reopen(), workers: [worker, await other.worker()],
    hold: { _ in false }, release: {}, route: { $0 == "route" ? id : nil },
    refreshReminderPreferences: { preferenceRefreshes += 1 },
    reconcile: { counts = $0.map(\.1) })
  defer { runtime.retire() }
  let window = try await worker.open(profile: "personal")
  await runtime.resumeDelivery(foreground: true)
  #expect(await runtime.handleWake(.foreground) == .synchronized)
  await worker.close(window)
  #expect(await runtime.handleWake(.push("obsolete")) == .ignored)
  #expect(preferenceRefreshes == 1)
  let before = await gmail.histories
  let unrelated = await other.histories
  await gmail.change(["3", "3"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  let push = Task { await runtime.handleWake(.push("route")) }
  for await _ in posted { break }
  #expect(await other.histories == unrelated)
  let background = Task { await runtime.handleWake(.background) }
  try await waitUntil { await other.histories != unrelated }
  release.yield()
  #expect(await push.value == .synchronized)
  #expect(await background.value == .synchronized)
  #expect(preferenceRefreshes == 3)
  #expect(await gmail.histories == before + 1)
  #expect(arrivals.withLock { $0 } == ["3"] && counts == [3, 1])
  #expect(runtime.progress[id]?.scope == gmail.scope)
  await other.lock(true)
  #expect(await runtime.handleWake(.background) == .failed)
  #expect(runtime.progress[other.scope.connection.id]?.failure == .locked)
  #expect(counts == [3, nil])
  await other.lock(false)
  #expect(await runtime.handleWake(.background) == .synchronized)
  #expect(runtime.progress[other.scope.connection.id]?.failure == nil)
  #expect(arrivals.withLock { $0 } == ["3"])
  for (account, epoch, message) in [
    ("old", "1", "3"), ("account", "0", "3"), ("account", "1", "gone"),
  ] {
    await #expect(throws: MailboxFailure.invalidated) {
      try await runtime.perform(
        .archive, account: account, connection: id, epoch: epoch, message: message)
    }
  }
  #expect(await gmail.requests == 0)
  try await runtime.perform(.read, account: "account", connection: id, epoch: "1", message: "3")
  #expect(counts == [2, 1])
  try await worker.reconnect()
  #expect(await gmail.effects == 1)
  await gmail.change(["4"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  let first = Task { await runtime.handleWake(.push("route")) }
  for await _ in posted { break }
  let committed = await gmail.histories
  await gmail.change(["5"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  let newer = Task.immediate { await runtime.handleWake(.push("route")) }
  let duplicate = Task.immediate { await runtime.handleWake(.push("route")) }
  release.yield()
  for await _ in posted { break }
  release.yield()
  for task in [first, newer, duplicate] { #expect(await task.value == .synchronized) }
  #expect(await gmail.histories == committed + 1)
  #expect(arrivals.withLock { $0 } == ["3", "4", "5"])
  await gmail.change(["6"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  let expired = Task { await runtime.handleWake(.push("route")) }
  for await _ in posted { break }
  expired.cancel()
  release.finish()
  #expect(await expired.value == .failed)
  #expect(runtime.progress[id]?.refreshing == false)
  vault.time = entry.sendAt
  await runtime.resumeDelivery(foreground: true)
  #expect(vault.submissions.count == 1)
}

@Test(.hangLimit) @MainActor func quarantinedMailboxSyncsForNoProfile() async throws {
  let hidden = Gmail(count: 2), shown = Gmail(count: 1, profile: "personal")
  let vault = DeliveryFixture()
  vault.quarantined = [hidden.scope.connection.id]
  var counted = [MailboxScope]()
  func runtime(
    _ workers: [MailboxWorker], replacing previous: RefreshCoordinator? = nil
  ) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: vault.reopen(), workers: workers, replacing: previous,
      hold: { _ in false }, release: {}, route: { _ in hidden.scope.connection.id },
      reconcile: { counted = $0.map(\.0) })
  }
  let worker = MailboxWorker(mailbox: hidden, profile: "work", quarantined: true)
  let first = runtime([worker, await shown.worker()])
  let account = shown.scope.account, scopes = [hidden.scope, shown.scope]
  #expect(first.workers.map(\.scope) == [shown.scope])
  #expect(first.matches(account: account, scopes: scopes))
  #expect(!first.matches(account: account, scopes: [shown.scope]))
  // A push keeps this runtime. A poll restores the session, which can find the Profile.
  #expect(first.isWarm(account: account, scopes: scopes, routed: true))
  #expect(!first.isWarm(account: account, scopes: scopes, routed: false))

  #expect(await first.handleWake(.foreground) == .synchronized)
  #expect(await worker.unreadInbox() == 2)
  #expect(await shown.labelReads == 1)
  // Its unread messages stay out of the badge.
  #expect(counted == [shown.scope])
  await hidden.change(["3"], to: ["INBOX", "UNREAD"], event: "messagesAdded")
  #expect(await first.handleWake(.push("hint")) == .synchronized)
  #expect(await worker.unreadInbox() == 3)
  #expect(counted == [shown.scope])

  // The next runtime keeps it, and an account can have no other mailbox.
  let last = runtime([worker], replacing: first)
  defer { last.retire() }
  #expect(last.workers.isEmpty && last.reusable.first === worker)
  #expect(last.matches(account: account, scopes: [hidden.scope]))
  vault.isCurrent = false
  #expect(!last.matches(account: account, scopes: [hidden.scope]))
}

// A push can find that a quarantined mailbox's Profile returned, which replaces the runtime.
@Test(.hangLimit, arguments: [false, true]) @MainActor
func aPushThatReplacesTheRuntimeKeepsItInTheForeground(suspended: Bool) async throws {
  let hidden = Gmail(count: 1), returned = Gmail(count: 1), shown = Gmail(count: 150)
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  let kept = await shown.worker()
  try await kept.refresh(allowBackfill: { false })
  func runtime(
    _ workers: [MailboxWorker], replacing previous: RefreshCoordinator? = nil
  ) -> RefreshCoordinator {
    RefreshCoordinator(
      outbox: vault.reopen(), workers: workers, replacing: previous,
      hold: { _ in false }, release: {}, route: { _ in shown.scope.connection.id },
      reconcile: { _ in })
  }
  let old = runtime([MailboxWorker(mailbox: hidden, profile: "work", quarantined: true), kept])
  await old.resumeDelivery(foreground: true)
  let (paging, page) = AsyncStream.makeStream(of: Void.self)
  await shown.beforePage {
    page.finish()
    try? await Task.sleep(for: .seconds(600))
  }
  old.observe()
  for await _ in paging {}
  await shown.beforePage {}

  let new = runtime([await returned.worker(), kept], replacing: old)
  defer { new.retire() }
  vault.time = entry.sendAt
  new.continueForeground { !suspended }
  guard !suspended else {
    #expect(await new.handleWake(.push("hint")) == .synchronized)
    #expect(!new.active && vault.submissions.isEmpty)
    #expect(await returned.labelReads == 0)
    return
  }
  // Neither the end of the push's time nor a refused action stops it.
  let wake = Task { await new.handleWake(.push("hint")) }
  wake.cancel()
  #expect(await wake.value == .ignored)
  await #expect(throws: MailboxFailure.invalidated) {
    try await new.perform(
      .read, account: vault.accountID, connection: shown.scope.connection.id, epoch: "stale",
      message: "1")
  }
  try await waitUntil { vault.submissions.count == 1 }
  try await waitUntil { await shown.pages.last == 100 }
  try await waitUntil { await returned.labelReads >= 1 }
  #expect(await returned.labelReads == 1)
  #expect(new.active)
}

// Removing a mailbox leaves no runtime to replace, and the push asks its mailbox before the new
// runtime takes over.
@Test(.hangLimit) @MainActor func aTakeoverStartsTheHistoryOfAMailboxThatAPushAsked() async throws {
  let gmail = Gmail(count: 150)
  let worker = await gmail.worker()
  let runtime = RefreshCoordinator(
    outbox: DeliveryFixture().reopen(), workers: [worker], hold: { _ in false }, release: {},
    route: { _ in worker.scope.connection.id }, reconcile: { _ in })
  defer { runtime.retire() }
  #expect(await runtime.handleWake(.push("hint")) == .synchronized)
  await runtime.takeOver()
  try await waitUntil { await gmail.pages.last == 100 }
}

extension MailboxWorker {
  nonisolated var texts: [String: BodyText] { savedTexts.state.withLock { $0.texts } }
}
