import Foundation
import MailDomain

/// The latest Snooze of one Thread, or its end. The same JSON is saved on the device and sealed in
/// the Thread's own Private Sync record. Ended ones are kept, so that no device that was offline
/// brings one back.
struct ThreadSnooze: Codable, Equatable, Sendable {
  let connection: MailboxScope.Connection.ID
  /// The connection's incarnation, so that a mailbox that is added again starts without Snoozes.
  /// Nil until the connection is published.
  var epoch: String?
  let profile, thread: String
  /// The Thread's newest Inbox message when it was snoozed. A later one ends the Snooze.
  let message, receivedAt: String
  /// The Thread's other Inbox messages of that same moment, which are not new either.
  var beside: [String]?
  /// Gmail's history ID then. What Gmail added after it is new, whenever it was dated.
  var history: String?
  /// Milliseconds since 1970. Nil waits for a new message alone.
  let until: Double?
  let changedAt: Double
  /// Names this change, also for two devices that made theirs at the same moment.
  let change: String
  var ended: Bool?

  var record: String {
    [connection.rawValue, epoch ?? "", profile, thread].joined(separator: "\n")
  }

  var valid: Bool {
    epoch?.isEmpty == false && !profile.isEmpty && !thread.isEmpty && !message.isEmpty
      && !change.isEmpty && changedAt.isFinite && until?.isFinite != false
      && ended != false && history.map { UInt64($0) != nil } != false
  }

  func isActive(at time: Double) -> Bool {
    ended != true && until.map { $0 > time } != false
  }

  func belongs(to worker: MailboxWorker) -> Bool {
    connection == worker.scope.connection.id && profile == worker.owner.profile
      && (epoch == worker.scope.connection.epoch || worker.formerEpochs.contains(epoch ?? ""))
  }

  /// Whether it is that Snooze, which can have been given another epoch or an end since.
  func isSame(as other: Self) -> Bool { change == other.change }

  /// A provider can date messages to the second, so one of the same moment can be new. Older mail
  /// that returns to the Inbox is not.
  func isAnswered(by other: InboxMessage) -> Bool {
    other.receivedAt > receivedAt
      || other.receivedAt == receivedAt && other.id != message
        && beside?.contains(other.id) != true
  }

  func isAnswered(by arrival: GmailArrival) -> Bool {
    history.flatMap(UInt64.init).map { $0 < arrival.history } == true
      && arrival.message != message && beside?.contains(arrival.message) != true
  }

  /// The later change wins. A new message ends a Snooze without a time of its own, so that it ends
  /// only that Snooze and not a later one from another device.
  func replaces(_ other: Self) -> Bool {
    func order(_ snooze: Self) -> (Double, String, Int) {
      (snooze.changedAt, snooze.change, snooze.ended == true ? 1 : 0)
    }
    return order(self) > order(other)
  }
}

/// A message that Gmail added to the Inbox, and the history ID it has for that.
struct GmailArrival: Codable, Equatable, Sendable {
  let message, thread, receivedAt: String
  let history: UInt64
}

/// What Gmail added with a date no later than the mail it already had. The dates do not tell that
/// it is new to a Snooze from another device, which can arrive after it.
struct LateArrivals: Codable, Equatable, Sendable {
  var newest = ""
  var arrivals = [GmailArrival]()
}

extension InboxState {
  /// Call it before the changes are applied, which can take the newest message away.
  mutating func note(_ added: [GmailArrival]) {
    var late = lateArrivals ?? LateArrivals()
    late.newest = max(late.newest, messages.map(\.receivedAt).max() ?? "")
    for arrival in added {
      if arrival.receivedAt <= late.newest { late.arrivals.append(arrival) }
      late.newest = max(late.newest, arrival.receivedAt)
    }
    // One message dated far ahead makes all later mail late.
    late.arrivals = late.arrivals.suffix(1000)
    lateArrivals = late
  }
}

struct Snoozes: Codable, Equatable {
  var snoozes = [ThreadSnooze]()

  mutating func merge(_ changes: some Sequence<ThreadSnooze>) {
    var places = Dictionary(
      snoozes.enumerated().map { ($1.record, $0) }, uniquingKeysWith: { first, _ in first })
    for snooze in changes {
      if let index = places[snooze.record] {
        if snooze.replaces(snoozes[index]) { snoozes[index] = snooze }
      } else {
        places[snooze.record] = snoozes.count
        snoozes.append(snooze)
      }
    }
  }

  /// Gives the Snoozes of a connection its published incarnation. They can be older than that.
  mutating func adopt(_ workers: [MailboxWorker]) {
    let current = snoozes.map { snooze in
      var snooze = snooze
      if let worker = workers.first(where: snooze.belongs) {
        snooze.epoch = worker.scope.connection.epoch
      }
      return snooze
    }
    guard current != snoozes else { return }
    snoozes = []
    merge(current)
  }
}

/// The chosen time passed before it was chosen, as in a menu that stayed open.
public struct SnoozeTimePassed: Error {}

/// How long a listed message's Thread stays out of the Inbox.
public enum Snooze: Sendable, Hashable {
  case until(Date), reply

  init(_ snooze: ThreadSnooze) {
    self = snooze.until.map { .until(Date(timeIntervalSince1970: $0 / 1000)) } ?? .reply
  }
}

extension InboxMessage {
  var conversation: String { thread?.rawValue ?? id }
}

extension MailboxProjection.Row {
  public var snooze: Snooze? { source.snooze.map(Snooze.init) }
}

extension MailboxWorker {
  nonisolated var formerEpochs: [String] { (mailbox as? any SnoozeStore)?.formerEpochs ?? [] }

  /// The saved Snoozes, which another process may have changed.
  func loadSnoozes() async {
    guard let store = mailbox as? any SnoozeStore, let stored = try? await store.snoozes() else {
      return
    }
    adopt(snoozes: stored)
  }

  /// Lists the mailbox again when its Snoozes changed. An older document changes nothing.
  func adopt(snoozes stored: StoredPreferences) {
    guard stored.revision > snoozes.revision,
      let document = try? stored.document.map({ try decode(Snoozes.self, $0) }) ?? Snoozes()
    else { return }
    let own = document.snoozes.filter { $0.belongs(to: self) }
    let first = snoozes.revision < 0, changed = own != snoozes.value
    snoozes = (stored.revision, own)
    guard changed else { return }
    snoozesUnexamined = true
    republish()
    if !first { snoozesChanged() }
    awaitDue()
    Task { await examineSnoozes() }
  }

  /// The badge counts the Inbox, which no refresh changed.
  private func snoozesChanged() { snoozeObserver.withLock { $0 }?() }

  /// Lists a Thread again when its Snooze is due.
  private func awaitDue() {
    snoozeDue?.cancel()
    let time = Double(now())
    let next = snoozes.value.filter { $0.isActive(at: time) }.compactMap(\.until).min()
    snoozeDue = next.map { due in
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(due - time))
        guard !Task.isCancelled, let self else { return }
        await republish()
        await snoozesChanged()
        await awaitDue()
      }
    }
  }

  /// The Snoozes that still hide a Thread, as far as the saved mail has noted.
  private func active(in state: InboxState) -> [ThreadSnooze] {
    guard !snoozes.value.isEmpty else { return [] }
    let time = Double(now())
    return snoozes.value.filter { snooze in
      snooze.isActive(at: time)
        && state.snoozesAnswered?.contains(where: snooze.isSame) != true
    }
  }

  /// The Snoozes in force, by the Thread each one hides.
  func snoozed(in state: InboxState) -> [String: ThreadSnooze] {
    let active = active(in: state)
    guard !active.isEmpty else { return [:] }
    let mail = SnoozeMail(state.projected, late: state.lateArrivals)
    var result = [String: ThreadSnooze]()
    for snooze in active where !mail.answers(snooze) {
      let thread = mail.thread(of: snooze)
      if result[thread].map(snooze.replaces) != false { result[thread] = snooze }
    }
    return result
  }

  /// The Inbox without the Threads that are snoozed.
  func inbox(_ state: InboxState) -> [InboxMessage] {
    let snoozed = snoozed(in: state)
    return snoozed.isEmpty
      ? state.projected : state.projected.filter { snoozed[$0.conversation] == nil }
  }

  /// Notes the Snoozes that the mail of this commit ends. The Inbox can list so much newer mail that
  /// only history keeps the answer, and it can leave before the Snooze document says so.
  func answerSnoozes(in state: inout InboxState, files: [String: String]) {
    guard snoozes.revision >= 0 else { return }
    var answered = (state.snoozesAnswered ?? []).filter { answered in
      snoozes.value.contains { $0.ended != true && $0.isSame(as: answered) }
    }
    let active = active(in: state)
    if !active.isEmpty {
      answered += active.filter(
        SnoozeMail(state.inboxMail(files), late: state.lateArrivals).answers)
    }
    state.snoozesAnswered = answered.isEmpty ? nil : answered
  }

  /// Notes the Snoozes that mail saved here had already ended, such as those of another device. A
  /// failure leaves it to the next publication.
  func examineSnoozes() async {
    guard !examiningSnoozes else { return }
    examiningSnoozes = true
    defer { examiningSnoozes = false }
    while snoozesUnexamined, let state = published {
      let revision = snoozes.revision, read = latest.revision
      let active = active(in: state)
      if let since = active.map(\.receivedAt).min() {
        do {
          let rows = try await inboxMail(of: state, since: since)
          let answered = active.filter(SnoozeMail(rows, late: state.lateArrivals).answers)
          if !answered.isEmpty {
            try await update { $0.snoozesAnswered = ($0.snoozesAnswered ?? []) + answered }
          }
        } catch {
          // A commit can have replaced the history that this read.
          if latest.revision > read { continue }
          return
        }
      }
      if snoozes.revision == revision { snoozesUnexamined = false }
    }
  }

  /// Saves the ends in the Snooze document, and Private Sync sends them later. The mailbox keeps
  /// them until then, so its next commit tries again.
  func saveEnds() async {
    guard let store = mailbox as? any SnoozeStore else { return }
    for _ in 0...2 {
      guard let answered = published?.snoozesAnswered, let stored = try? await store.snoozes(),
        var document = try? stored.document.map({ try decode(Snoozes.self, $0) })
      else { return }
      var ends = false
      for (index, snooze) in document.snoozes.enumerated()
      where snooze.ended != true && answered.contains(where: snooze.isSame) {
        document.snoozes[index].ended = true
        ends = true
      }
      guard ends, let text = try? encoded(document) else { return adopt(snoozes: stored) }
      // Another change can be saved meanwhile.
      if let revision = try? await store.saveSnoozes(text, expected: stored.revision) {
        return adopt(snoozes: (revision, text))
      }
    }
  }

  /// What mail ended and the document may not say yet, for the record.
  func answeredSnoozes() -> [ThreadSnooze] {
    (published?.snoozesAnswered ?? []).map {
      var snooze = $0
      snooze.ended = true
      return snooze
    }
  }

  /// Saved Inbox mail with at least all that is as new as `since`. Throws when some cannot be read.
  private func inboxMail(of state: InboxState, since: String) async throws -> [InboxMessage] {
    if let imap = state.imap {
      // The window has the newest UIDs, and a message that moved here can be older than those.
      if imap.cache("INBOX")?.whole == true { return state.projected }
    } else if ["current", "graph-current"].contains(state.checkpoint.kind),
      state.checkpoint.refillUntil == nil,
      // A pending change can hide mail of a full window.
      state.messages.count < 200 || state.messages.last.map({ $0.receivedAt < since }) == true
    {
      return state.projected
    }
    var coverage = MailboxProjection.Coverage(scope: scope)
    coverage.folders = ["INBOX"]
    coverage.revealed = .max
    let rows = try await savedRows(
      state, window: UUID(), allFolders: false, scan: true, previous: nil, coverage: &coverage)
    guard coverage.failedFolders.isEmpty else { throw MailboxFailure.unavailable }
    return rows.values.map(\.message).sorted(by: InboxMessage.newer)
  }

  /// What a new Snooze of a listed message's Thread says of the mail that is not new to it.
  func anchor(of message: InboxMessage) async throws
    -> (message: InboxMessage, beside: [String]?, history: String?)
  {
    let state: InboxState
    if let published { state = published } else { state = try await read(displayOnly: true).1 }
    let history = state.notificationHistoryId ?? state.checkpoint.historyId
    let thread = try await inboxMail(of: state, since: message.receivedAt)
      .filter { $0.conversation == message.conversation }
    guard let newest = thread.first else { return (message, nil, history) }
    let beside = thread.dropFirst().filter { $0.receivedAt == newest.receivedAt }.map(\.id)
    return (newest, beside.isEmpty ? nil : beside, history)
  }
}

/// Inbox mail by Thread. Joining a Thread's parts can change its identity, so the message that it
/// was snoozed at finds it first.
private struct SnoozeMail {
  private var threads = [String: String](), listed = [String: [InboxMessage]]()
  private let late: [GmailArrival]

  init(_ mail: [InboxMessage], late: LateArrivals?) {
    self.late = late?.arrivals ?? []
    for message in mail {
      threads[message.id] = message.conversation
      listed[message.conversation, default: []].append(message)
    }
  }

  func thread(of snooze: ThreadSnooze) -> String { threads[snooze.message] ?? snooze.thread }
  func answers(_ snooze: ThreadSnooze) -> Bool {
    let thread = thread(of: snooze)
    return listed[thread]?.contains { snooze.isAnswered(by: $0) } == true
      || late.contains { $0.thread == thread && snooze.isAnswered(by: $0) }
  }
}

extension InboxState {
  /// The Inbox mail in the window, in the changes since history was read, and in new history files.
  fileprivate func inboxMail(_ files: [String: String]) -> [InboxMessage] {
    func rows<Row: Decodable>(_: Row.Type) -> [Row] {
      files.values.flatMap { (try? JSONDecoder().decode([Row].self, from: Data($0.utf8))) ?? [] }
    }
    if let imap {
      let departed = Set(imap.pass("INBOX")?.departed ?? [])
      let saved = rows(IMAPState.Message.self).filter {
        $0.folder == "INBOX" && !departed.contains($0.uid)
      }
      return imap.visible(saved + (imap.cache("INBOX")?.messages ?? []))
    }
    let history =
      isGraph ? graphHistory?.folders.first { $0.folder == "INBOX" }?.history : history
    var saved = [String: InboxMessage]()
    for message in rows(InboxMessage.self) + messages { saved[message.id] = message }
    for change in history?.changes ?? [] { saved[change.id] = change.message }
    return saved.values.filter { !moving($0.id) }.map(project).filter { $0.inView("INBOX") }
  }
}

extension MailCollections {
  /// Hides the Thread from the Inbox, or brings it back with nil.
  public func snooze(_ row: MailboxProjection.Row, _ snooze: Snooze?) async throws {
    // One reads older mail before it is saved. A later one waits, so that it also wins.
    try await snoozeChanges.run { try await change(row, snooze) }
  }

  private func change(_ row: MailboxProjection.Row, _ snooze: Snooze?) async throws {
    guard let worker = workers.first(where: { $0.scope == row.id.thread.scope }) else {
      throw SyncFailure.rejected
    }
    let thread = row.id.thread
    guard thread.profile == profile else { throw SyncFailure.rejected }
    var until: Double?
    if case .until(let date) = snooze {
      until = (date.timeIntervalSince1970 * 1000).rounded(.down)
      guard date.timeIntervalSince1970 * 1000 > Double(worker.now()) else {
        throw SnoozeTimePassed()
      }
    }
    let anchor =
      snooze == nil ? (row.message, nil, nil) : try await worker.anchor(of: row.message)
    // A Thread whose parts were joined is still snoozed under its earlier identity.
    let record = row.source.snooze?.thread ?? thread.thread
    try await edit { snoozes in
      let prior = snoozes.snoozes.first { $0.belongs(to: worker) && $0.thread == record }
      let time = (Date().timeIntervalSince1970 * 1000).rounded(.down)
      snoozes.merge([
        ThreadSnooze(
          connection: thread.scope.connection.id, epoch: thread.scope.connection.epoch,
          profile: profile, thread: record, message: anchor.0.id,
          receivedAt: anchor.0.receivedAt, beside: anchor.1, history: anchor.2, until: until,
          changedAt: max(time, (prior?.changedAt ?? 0) + 1), change: UUID().uuidString,
          ended: snooze == nil ? true : nil)
      ])
    }
  }

  /// Saves a change and hands the document to the mailboxes, which list themselves again.
  @discardableResult
  private func edit(_ change: (inout Snoozes) -> Void) async throws -> Snoozes {
    await writes.acquire()
    defer { writes.release() }
    while true {
      try Task.checkCancellation()
      var stored = try await vault.open(.snoozes)
      let saved = try stored.document.map { try decode(Snoozes.self, $0) } ?? Snoozes()
      var next = saved
      change(&next)
      next.adopt(workers)
      if next != saved {
        let document = try encoded(next)
        do {
          let revision = try await vault.save(
            .snoozes, document: document, expected: stored.revision)
          stored = (revision, document)
        } catch {
          // A mailbox or another Profile saved first.
          guard try await vault.open(.snoozes).revision != stored.revision else { throw error }
          continue
        }
      }
      for worker in workers { await worker.adopt(snoozes: stored) }
      return next
    }
  }

  /// Each Thread has its own record, so changes to different Threads never conflict.
  package func synchronizeSnoozes() async throws {
    var answered = [ThreadSnooze]()
    for worker in workers { answered += await worker.answeredSnoozes() }
    // Other devices know a connection once it is published.
    let published = workers.filter { $0.scope.connection.epoch != nil }
    func isShared(_ snooze: ThreadSnooze) -> Bool { published.contains(where: snooze.belongs) }
    let local = try await edit { $0.merge(answered) }
    let pull = try await vault.pull(
      .snoozes, known: local.snoozes.filter(isShared).map(\.record))
    var remote = [String: (row: CollectionRecord, snooze: ThreadSnooze)]()
    var skipped = Set(pull.unreadable)
    for row in pull.records {
      guard row.version > 0, row.version < Int.max, let text = row.content,
        let snooze = try? decode(ThreadSnooze.self, text), snooze.valid, snooze.record == row.id
      else { skipped.insert(row.id); continue }
      if isShared(snooze) { remote[row.id] = (row, snooze) }
    }
    let merged = try await edit { $0.merge(remote.values.map(\.snooze)) }
    var conflict = false
    for snooze in merged.snoozes
    where isShared(snooze) && !skipped.contains(snooze.record) {
      let stored = remote[snooze.record]
      if stored?.snooze == snooze { continue }
      let saved = try await vault.push(
        .snoozes, id: snooze.record, version: (stored?.row.version ?? 0) + 1,
        content: encoded(snooze), expected: stored?.row.updatedAt)
      if saved == nil { conflict = true }
    }
    if conflict { throw SyncFailure.changed }
  }
}
