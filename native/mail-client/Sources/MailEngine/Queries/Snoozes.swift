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
  var message, receivedAt: String
  /// The Thread's other Inbox messages that are not new either. Only those of the same moment, unless
  /// Gmail, which can still report the others as added. IMAP's Message-IDs are here too, also that of
  /// `message`, because a message that returns to the Inbox gets another ID.
  var beside: [String]?
  /// Those of IMAP whose Message-ID was not known yet, as the React Native client can save them.
  var unidentified: [String]?
  /// Those of IMAP that have no usable Message-ID.
  var nameless: [String]?
  /// Gmail's history ID then. What Gmail added after it is new, whenever it was dated.
  var history: String?
  /// Milliseconds since 1970. Nil waits for a new message alone.
  let until: Double?
  var changedAt: Double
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
  /// that returns to the Inbox is not, nor is the snoozed message itself, to which IMAP then gives
  /// another ID. `returned` is whether this can be such a one. Gmail lists the person's own message
  /// as sent and in the Inbox when it is also addressed to them.
  func isAnswered(by other: InboxMessage, returned: @autoclosure () -> Bool) -> Bool {
    guard !other.labels.contains("SENT") else { return false }
    return other.receivedAt > receivedAt
      || other.receivedAt == receivedAt && other.id != message
        && beside?.contains(other.id) != true && !returned()
  }

  func isAnswered(by arrival: GmailArrival) -> Bool {
    arrival.elsewhere != true
      && history.flatMap(UInt64.init).map { $0 < arrival.history } == true
      && arrival.message != message && beside?.contains(arrival.message) != true
  }

  /// Keeps what the Snooze that this one replaces knew. Another device can have made that with newer
  /// mail than this device has, which is not new either.
  mutating func adopt(mailOf prior: Self) {
    let (newer, older) = prior.receivedAt > receivedAt ? (prior, self) : (self, prior)
    history = [history, prior.history].compactMap { $0.flatMap(UInt64.init) }.max().map(String.init)
    var known = newer.beside ?? []
    if history != nil || older.receivedAt == newer.receivedAt {
      known += [older.message] + (older.beside ?? [])
    }
    (message, receivedAt) = (newer.message, newer.receivedAt)
    let others = Set(known).subtracting([message]).sorted()
    beside = others.isEmpty ? nil : others
    // Mail of another second cannot be taken for a reply of this one.
    func both(_ ids: KeyPath<Self, [String]?>) -> [String]? {
      let older = older.receivedAt == newer.receivedAt ? older[keyPath: ids] : nil
      let all = Set((newer[keyPath: ids] ?? []) + (older ?? [])).sorted()
      return all.isEmpty ? nil : all
    }
    (unidentified, nameless) = (both(\.unidentified), both(\.nameless))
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
  let message, thread: String
  let history: UInt64
  /// The Inbox did not have it when it was read. Until history says that it left the Inbox, nothing
  /// tells that it was ever there, as mail that a filter archives was not.
  var elsewhere: Bool?
}

extension InboxState {
  /// Keeps the latest arrival of each Thread. The message can leave the Inbox before a Snooze that
  /// it ends comes from another device, and its date alone does not tell that it was new.
  /// `left` are the messages that left it in the same part of history, and `more` is whether
  /// another part follows, which can have that of a message added in this one. The next history has
  /// it when the message left after the last part was read.
  mutating func note(_ added: [GmailArrival], left: Set<String>, more: Bool) {
    let noted = (gmailArrivals ?? []) + added
    guard !noted.isEmpty else { return }
    var latest = [String: GmailArrival](), elsewhere = [GmailArrival]()
    for (index, var arrival) in noted.enumerated() {
      if left.contains(arrival.message) { arrival.elsewhere = nil }
      if arrival.elsewhere == true {
        if more || index >= noted.count - added.count { elsewhere.append(arrival) }
      } else if latest[arrival.thread].map({ $0.history <= arrival.history }) != false {
        latest[arrival.thread] = arrival
      }
    }
    gmailArrivals =
      latest.values.sorted { $0.history < $1.history }.suffix(1000) + elsewhere.suffix(1000)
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

  /// The saved Snoozes, which another process may have changed. A failure keeps the last ones, and
  /// the next refresh reads them again.
  func loadSnoozes() async {
    guard let store = mailbox as? any SnoozeStore else { return }
    do { adopt(snoozes: try await store.snoozes()) } catch {
      if error != .cancelled { report(snoozes: error) }
    }
  }

  private func report(snoozes failure: MailboxFailure?) {
    guard snoozeFailure != failure else { return }
    snoozeFailure = failure
    republish()
  }

  /// Lists the mailbox again when its Snoozes changed. An older document changes nothing.
  func adopt(snoozes stored: StoredPreferences) {
    guard stored.revision >= snoozes.revision else { return }
    guard stored.revision > snoozes.revision else { return report(snoozes: nil) }
    guard let document = try? stored.document.map({ try decode(Snoozes.self, $0) }) ?? Snoozes()
    else { return report(snoozes: .unavailable) }
    let own = document.snoozes.filter { $0.belongs(to: self) }
    let first = snoozes.revision < 0, changed = own != snoozes.value
    snoozes = (stored.revision, own)
    snoozesEnded.removeAll { !isOpen($0) }
    snoozeChanges.removeAll { change in own.contains { $0.isSame(as: change.snooze) } }
    report(snoozes: nil)
    guard changed else { return }
    if let published {
      // The next commit can take such an answer out of the Inbox.
      snoozesEnded += active(in: published).filter(
        SnoozeMail(published.inboxMail([:]), published).answers)
    }
    snoozesUnexamined = true
    awaitDue()
    republish()
    if !first { snoozesChanged() }
    Task { await examineSnoozes() }
  }

  /// Lists a change before it is saved.
  func begin(_ snooze: ThreadSnooze) {
    snoozeChanges.append((snooze, published))
    awaitDue()
    republish()
    snoozesChanged()
  }

  /// Leaves a change to the document, which has it unless it could not be saved. Later ones stay.
  func finish(_ snooze: ThreadSnooze) {
    guard let index = snoozeChanges.firstIndex(where: { $0.snooze.isSame(as: snooze) }) else {
      return
    }
    snoozeChanges.remove(at: index)
    republish()
    snoozesChanged()
  }

  /// The badge counts the Inbox, which no refresh changed.
  private func snoozesChanged() { snoozeObserver.withLock { $0 }?() }

  /// Lists a Thread again when its Snooze is due. Called before each list, which then has a Thread
  /// whose time comes between the two.
  private func awaitDue() {
    snoozeDue?.cancel()
    let time = Double(now())
    // Saving a change can take longer than its time.
    let next = (snoozes.value + snoozeChanges.map(\.snooze)).filter { $0.isActive(at: time) }
      .compactMap(\.until).min()
    snoozeDue = next.map { due in
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(due - time))
        guard !Task.isCancelled, let self else { return }
        await awaitDue()
        await republish()
        await snoozesChanged()
      }
    }
  }

  private func isOpen(_ snooze: ThreadSnooze) -> Bool {
    snoozes.value.contains { $0.ended != true && $0.isSame(as: snooze) }
  }

  /// What mail ended and the Snooze document may not say yet.
  private func answered(in state: InboxState?) -> [ThreadSnooze] {
    let noted = state?.snoozesAnswered ?? []
    return noted + snoozesEnded.filter { ended in !noted.contains(where: ended.isSame) }
  }

  /// The Snoozes that still hide a Thread, as far as the saved mail has noted.
  private func active(in state: InboxState) -> [ThreadSnooze] {
    guard !snoozes.value.isEmpty else { return [] }
    let time = Double(now()), answered = answered(in: state)
    return snoozes.value.filter { $0.isActive(at: time) && !answered.contains(where: $0.isSame) }
  }

  /// The Snoozes in force, by the Thread each one hides.
  func snoozed(in state: InboxState) -> [String: ThreadSnooze] {
    let active = active(in: state)
    guard !active.isEmpty || !snoozeChanges.isEmpty else { return [:] }
    let mail = SnoozeMail(state.presentInbox, state)
    var result = [String: ThreadSnooze]()
    for snooze in active where !mail.answers(snooze) {
      let thread = mail.thread(of: snooze)
      if result[thread].map(snooze.replaces) != false { result[thread] = snooze }
    }
    let time = Double(now())
    for (snooze, _) in snoozeChanges {
      result[mail.thread(of: snooze)] = snooze.isActive(at: time) ? snooze : nil
    }
    return result
  }

  /// The Inbox without the Threads that are snoozed.
  func inbox(_ state: InboxState) -> [InboxMessage] {
    let snoozed = snoozed(in: state), unlisted = state.unlistedInbox
    let inbox =
      unlisted.isEmpty
      ? state.projected : (state.projected + unlisted).sorted(by: InboxMessage.newer)
    return snoozed.isEmpty ? inbox : inbox.filter { snoozed[$0.conversation] == nil }
  }

  /// Of the mail that left the newest Inbox mail, keeps what was snoozed until older mail was read.
  /// A Snooze can end while the app is closed, before newer mail takes the place of its Thread.
  func keepSnoozed(in state: inout InboxState, over base: MailboxDocument) throws {
    // Snoozes that were not read yet could be about any of it.
    guard snoozes.revision >= 0,
      state.imap?.snoozedMail?.isEmpty == false || state.snoozedMail?.isEmpty == false
    else { return }
    let mail = SnoozeMail(state.presentInbox, state)
    let snoozed = Set(snoozes.value.map(mail.thread))
    // The saved document has it also before this process published any.
    let saved =
      imap != nil
      ? try IMAPState.decode(base.document).snoozedMail?.map(\.id)
      : try InboxState.decode(base.document, owner: owner, graph: graph != nil)
        .snoozedMail?.map(\.id)
    let kept = Set(saved ?? [])
    if let imap = state.imap {
      let rows = (imap.snoozedMail ?? []).filter {
        (kept.contains($0.id) || snoozed.contains($0.row.conversation)) && !imap.hasRead($0)
      }
      state.imap?.snoozedMail = rows.isEmpty ? nil : rows
      return
    }
    let complete =
      state.graphHistory?.progress(limited: state.labelsLimited == true).complete
      ?? state.history?.displayed.complete
    let listed = Set(state.messages.map(\.id))
    let rows = (state.snoozedMail ?? []).filter {
      complete != true && !listed.contains($0.id)
        && (kept.contains($0.id) || snoozed.contains($0.conversation))
    }
    state.snoozedMail = rows.isEmpty ? nil : rows
  }

  /// Notes the Snoozes that the mail of this commit ends. The Inbox can list so much newer mail that
  /// only history keeps the answer, and it can leave before the Snooze document says so.
  func answerSnoozes(in state: inout InboxState, files: [String: String]) {
    guard snoozes.revision >= 0 else { return }
    var answered = answered(in: state).filter(isOpen)
    let active = active(in: state)
    if !active.isEmpty {
      let rows = state.imap == nil ? [] : historyRows(IMAPState.Message.self, in: files)
      let mail = SnoozeMail(state.inboxMail(files), state, imap: rows)
      let ended = active.filter(mail.answers)
      answered += ended
      // Only all saved mail tells whether a message that this cannot see is still there.
      if active.contains(where: { snooze in
        !ended.contains(where: snooze.isSame) && mail.doubts(snooze)
      }) {
        snoozesUnexamined = true
      }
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
      let read = latest.revision
      let active = active(in: state)
      snoozesUnexamined = false
      do {
        if let since = active.map(\.receivedAt).min() {
          let rows = try await inboxMail(of: state, since: since)
          let mail = SnoozeMail(rows.map(\.message), state, imap: rows.compactMap(\.imap))
          snoozesEnded += active.filter(mail.answers).filter(isOpen)
        }
      } catch {
        snoozesUnexamined = true
        // A commit can have replaced the history that this read.
        if latest.revision > read { continue }
        return
      }
      if !snoozesEnded.isEmpty {
        // The mailbox can be waiting for a new sign-in, which keeps it from being saved.
        republish()
        snoozesChanged()
        await saveEnds()
        // The mailbox keeps what the document could not.
        if !snoozesEnded.isEmpty { try? await update { _ in } }
      }
    }
  }

  /// Saves the ends in the Snooze document, and Private Sync sends them later. They are kept until
  /// then, and the next commit of the mailbox tries again.
  func saveEnds() async {
    guard let store = mailbox as? any SnoozeStore else { return }
    for _ in 0...2 {
      let answered = answered(in: published)
      guard !answered.isEmpty, let stored = try? await store.snoozes(),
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
    answered(in: published).map {
      var snooze = $0
      snooze.ended = true
      return snooze
    }
  }

  /// Saved Inbox mail with at least all that is as new as `since`. Throws when some cannot be read.
  private func inboxMail(of state: InboxState, since: String?) async throws -> [Row] {
    // History can have a reply before the window does.
    var coverage = MailboxProjection.Coverage(scope: scope)
    coverage.folders = ["INBOX"]
    coverage.revealed = .max
    let rows = try await savedRows(
      state, window: UUID(), allFolders: false, scan: true, since: since, previous: nil,
      coverage: &coverage)
    guard coverage.failedFolders.isEmpty else { throw MailboxFailure.unavailable }
    let removed = state.removedIDs
    return rows.values.filter { !removed.contains($0.message.id) }
      .sorted { InboxMessage.newer($0.message, $1.message) }
  }

  /// What a new Snooze of a listed message's Thread says of the mail that is not new to it. That is
  /// the mail of the moment it was chosen, so a reply that comes before it is saved still ends it.
  func anchor(of message: InboxMessage, for snooze: ThreadSnooze) async throws
    -> (
      message: InboxMessage, beside: [String]?, unidentified: [String]?, nameless: [String]?,
      history: String?
    )
  {
    let state: InboxState
    if let shown = snoozeChanges.first(where: { $0.snooze.isSame(as: snooze) })?.state {
      state = shown
    } else {
      state = try await read(displayOnly: true).1
    }
    // Later mail cannot tell what was new then, so this fails once that mail is gone.
    let mail = try await inboxMail(
      of: state, since: state.history?.ahead == true ? nil : message.receivedAt)
    let history = state.notificationHistoryId ?? state.checkpoint.historyId
    let thread = mail.filter { $0.message.conversation == message.conversation }
    guard let newest = thread.first?.message else { return (message, nil, nil, nil, history) }
    let beside =
      [thread.first?.imap?.messageID].compactMap(\.self)
      + thread.dropFirst()
      .filter { history != nil || $0.message.receivedAt == newest.receivedAt }
      .flatMap { [$0.message.id, $0.imap?.messageID].compactMap(\.self) }
    let unnamed = thread.compactMap(\.imap).filter {
      $0.messageID == nil && $0.row.receivedAt == newest.receivedAt
    }
    let unidentified = unnamed.filter(\.unidentified).map(\.id)
    let nameless = unnamed.filter { $0.nameless == true }.map(\.id)
    return (
      newest, beside.isEmpty ? nil : beside, unidentified.isEmpty ? nil : unidentified,
      nameless.isEmpty ? nil : nameless, history
    )
  }
}

private func historyRows<Row: Decodable>(_: Row.Type, in files: [String: String]) -> [Row] {
  files.values.flatMap { (try? JSONDecoder().decode([Row].self, from: Data($0.utf8))) ?? [] }
}

/// Inbox mail by Thread. Joining a Thread's parts can change its identity, so the message that it
/// was snoozed at finds it first.
private struct SnoozeMail {
  private var threads = [String: String](), listed = [String: [InboxMessage]]()
  private let arrivals: [GmailArrival], imap: IMAPState?, history: [IMAPState.Message]

  /// `history` is the IMAP mail in `mail` that the mailbox document does not have.
  init(_ mail: [InboxMessage], _ state: InboxState, imap history: [IMAPState.Message] = []) {
    (arrivals, imap, self.history) = (state.gmailArrivals ?? [], state.imap, history)
    for message in mail {
      threads[message.id] = message.conversation
      listed[message.conversation, default: []].append(message)
    }
  }

  func thread(of snooze: ThreadSnooze) -> String {
    threads[snooze.message] ?? imap?.relocated(snooze.thread) ?? snooze.thread
  }
  func answers(_ snooze: ThreadSnooze) -> Bool {
    let thread = thread(of: snooze)
    return listed[thread]?.contains { message in
      snooze.isAnswered(
        by: message, returned: repeats(message, of: snooze) || replaces(message, in: snooze))
    } == true
      || arrivals.contains { $0.thread == thread && snooze.isAnswered(by: $0) }
  }
  /// Whether a message is taken for one that the Snooze knew only because this mail lacks that one.
  func doubts(_ snooze: ThreadSnooze) -> Bool {
    listed[thread(of: snooze)]?.contains { message in
      snooze.isAnswered(by: message, returned: repeats(message, of: snooze))
        && replaces(message, in: snooze)
    } == true
  }
  private func row(_ message: InboxMessage) -> IMAPState.Message? {
    let saved = (imap?.cache("INBOX")?.messages ?? []) + (imap?.snoozedMail ?? []) + history
    return saved.first { $0.id == message.id }
  }
  /// Whether a message with another ID has the Message-ID of one that the Snooze knew.
  private func repeats(_ message: InboxMessage, of snooze: ThreadSnooze) -> Bool {
    row(message)?.messageID.map { snooze.beside?.contains($0) == true } == true
  }
  /// Whether a message with another ID can be one that the Snooze knew and that is gone. Only IMAP
  /// gives it one.
  private func replaces(_ message: InboxMessage, in snooze: ThreadSnooze) -> Bool {
    guard imap != nil else { return false }
    let row = row(message)
    var known = snooze.unidentified ?? []
    if row?.messageID == nil {
      known += snooze.nameless ?? []
      // Its own Message-ID can be the one that is not known yet.
      if row?.nameless != true { known += [snooze.message] }
    }
    return known.contains { threads[$0] == nil }
  }
}

extension IMAPState {
  /// The Thread after the moves that this device made. One that only its message's UID names gets
  /// another name in each folder.
  fileprivate func relocated(_ thread: String) -> String {
    (relocations ?? []).reduce(thread) { $1.from == $0 ? $1.to ?? $0 : $0 }
  }

  /// Whether the Inbox's window lists this message, or its history has read this far.
  fileprivate func hasRead(_ message: Message) -> Bool {
    guard let cache = cache("INBOX"), cache.uidValidity == message.uidValidity else { return true }
    if cache.messages.contains(where: { $0.uid == message.uid }) { return true }
    guard let pass = pass("INBOX") else { return false }
    return message.uid < pass.top && (pass.complete == true || message.uid >= pass.below)
  }

  /// The mail that waits to move to these folders, or moved there since they were read, as its new
  /// folder is to list it. What the server gave a new UID has it already.
  func movingRows(into folders: [String]) -> [(Message, InboxMessage, String)] {
    let moves =
      (pending ?? []).compactMap { item in item.action.destination.map { (item.message, $0) } }
      + (arrivals ?? []).map { ($0.moved ?? $0.message, $0.folder) }
    return moves.filter { folders.contains($0.1) }.compactMap { message, folder in
      var message = message
      message.thread = relocated(message.thread ?? message.id)
      if message.folder == folder { return visible([message]).first.map { (message, $0, folder) } }
      let row = message.row
      let label = folder == "INBOX" ? folder : "imap:" + folder
      return (message, row.withLabels([label] + row.labels.dropFirst()), folder)
    }
  }
}

extension InboxState {
  /// Microsoft's folders are read one after another, so a message that moves to Junk or Trash
  /// meanwhile is listed there and still in the Inbox.
  var removedIDs: Set<String> {
    Set(
      (views ?? []).filter { ["SPAM", "TRASH"].contains($0.label) }.flatMap { view in
        view.messages.filter { $0.inView(view.label) }.map(\.id)
      })
  }

  /// The Inbox mail that was kept for Snoozed and that the window has no place for.
  var unlistedInbox: [InboxMessage] {
    if let imap {
      let listed = Set((imap.cache("INBOX")?.messages ?? []).map(\.id))
      return imap.visible((imap.snoozedMail ?? []).filter { !listed.contains($0.id) })
    }
    guard let snoozedMail else { return [] }
    let listed = removedIDs.union(projected.map(\.id))
    return snoozedMail.filter { !listed.contains($0.id) && !moving($0.id) && $0.left != true }
      .map(project).filter { $0.inView("INBOX") }
  }

  /// The Inbox without the mail that is known to have left it. History can also learn of that before
  /// the window does.
  var presentInbox: [InboxMessage] {
    let removed = removedIDs
    let inbox = graphHistory?.folders.first { $0.folder == "INBOX" }
    let changes = Dictionary(
      (inbox?.history.changes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    return projected.filter { row in
      !removed.contains(row.id)
        && !(changes[row.id].map { $0.message == nil } ?? (row.left == true))
    }
  }

  /// The Inbox mail in the window, what was kept beside it, in the changes since history was read,
  /// and in new history files.
  fileprivate func inboxMail(_ files: [String: String]) -> [InboxMessage] {
    if let imap {
      let departed = Set(imap.pass("INBOX")?.departed ?? [])
      let saved = historyRows(IMAPState.Message.self, in: files).filter {
        $0.folder == "INBOX" && !departed.contains($0.uid)
      }
      return imap.visible(saved + (imap.cache("INBOX")?.messages ?? []))
    }
    let history =
      isGraph ? graphHistory?.folders.first { $0.folder == "INBOX" }?.history : history
    var saved = [String: InboxMessage]()
    for message in historyRows(InboxMessage.self, in: files) + (snoozedMail ?? []) + messages {
      saved[message.id] = message
    }
    for change in history?.changes ?? [] { saved[change.id] = change.message }
    let removed = removedIDs
    return saved.values.filter { $0.left != true && !moving($0.id) && !removed.contains($0.id) }
      .map(project).filter { $0.inView("INBOX") }
  }
}

extension MailCollections {
  /// Hides the Thread from the Inbox, or brings it back with nil.
  public func snooze(_ row: MailboxProjection.Row, _ snooze: Snooze?) async throws {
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
    let change = ThreadSnooze(
      connection: thread.scope.connection.id, epoch: thread.scope.connection.epoch,
      profile: profile,
      // A Thread whose parts were joined is still snoozed under its earlier identity.
      thread: row.source.snooze?.thread ?? thread.thread, message: row.message.id,
      receivedAt: row.message.receivedAt, until: until,
      changedAt: (Date().timeIntervalSince1970 * 1000).rounded(.down), change: UUID().uuidString,
      ended: snooze == nil ? true : nil)
    await worker.begin(change)
    do {
      // One reads older mail before it is saved. A later one waits, so that it also wins.
      try await snoozeChanges.run { try await save(change, of: row.message, in: worker) }
    } catch {
      await worker.finish(change)
      throw error
    }
    await worker.finish(change)
  }

  private func save(
    _ change: ThreadSnooze, of message: InboxMessage, in worker: MailboxWorker
  ) async throws {
    var change = change
    if change.ended != true {
      let anchor = try await worker.anchor(of: message, for: change)
      (change.message, change.receivedAt) = (anchor.message.id, anchor.message.receivedAt)
      (change.beside, change.unidentified) = (anchor.beside, anchor.unidentified)
      change.nameless = anchor.nameless
      change.history = anchor.history
    }
    try await edit { snoozes in
      let prior = snoozes.snoozes.first {
        $0.belongs(to: worker) && $0.thread == change.thread
      }
      var next = change
      if let prior {
        next.changedAt = max(next.changedAt, prior.changedAt + 1)
        if next.ended != true { next.adopt(mailOf: prior) }
      }
      snoozes.merge([next])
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
