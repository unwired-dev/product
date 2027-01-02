import Foundation
import MailDomain

// The vault generation expires on process restart. The connection epoch survives it.
struct MailboxOwner: Codable, Equatable, Sendable {
  let account, profile: String
  let connection: MailboxScope.Connection.ID
  let epoch: String?

  init(_ scope: MailboxScope, profile: String) {
    account = scope.account.id
    connection = scope.connection.id
    epoch = scope.connection.epoch
    self.profile = profile
  }
}

public struct GmailLabel: Codable, Equatable, Sendable {
  public let id, name: String
  public internal(set) var path: [String]?
  public internal(set) var inboxPath: Bool?
  static func valid(_ id: String) -> Bool { id.wholeMatch(of: #/[a-zA-Z0-9_]{1,100}/#) != nil }
}

public enum GmailAction: Sendable {
  case read, unread, star, unstar, archive, trash, spam
  case label(String), unlabel(String), move(to: String, from: String), restore(from: String)
}

struct Pending: Codable, Equatable, Sendable {
  struct Change: Codable, Equatable {
    enum Kind: String, Codable {
      case read, unread, star, unstar, archive, trash, spam, label, unlabel, move, restore
    }
    let kind: Kind
    let add, remove: [String]

    init(kind: Kind, add: [String] = [], remove: [String] = []) {
      self.kind = kind
      self.add = add
      self.remove = remove
    }

    init(_ action: GmailAction) {
      switch action {
      case .read: self.init(kind: .read, remove: ["UNREAD"])
      case .unread: self.init(kind: .unread, add: ["UNREAD"])
      case .star: self.init(kind: .star, add: ["STARRED"])
      case .unstar: self.init(kind: .unstar, remove: ["STARRED"])
      case .archive: self.init(kind: .archive, remove: ["INBOX"])
      case .trash: self.init(kind: .trash, add: ["TRASH"], remove: ["INBOX"])
      case .spam: self.init(kind: .spam, add: ["SPAM"], remove: ["INBOX"])
      case .label(let id): self.init(kind: .label, add: [id])
      case .unlabel(let id): self.init(kind: .unlabel, remove: [id])
      case .move(let to, let from):
        let source = ["ALL_MAIL", "SENT", "ARCHIVED"].contains(from) ? "INBOX" : from
        self.init(kind: .move, add: [to], remove: to == from ? [] : [source])
      case .restore(let from):
        self.init(kind: .restore, add: ["INBOX"], remove: from == "ARCHIVED" ? [] : [from])
      }
    }

    var custom: Set<String> {
      Set(add + remove).subtracting(["INBOX", "SPAM", "TRASH", "UNREAD", "STARRED"])
    }

    var valid: Bool {
      guard (add + remove).allSatisfy(GmailLabel.valid), Set(add).isDisjoint(with: remove) else {
        return false
      }
      switch kind {
      case .label: return custom.count == 1 && add.count == 1 && remove.isEmpty
      case .unlabel: return custom.count == 1 && remove.count == 1 && add.isEmpty
      case .move:
        return add.count == 1 && custom.contains(add[0]) && remove.count <= 1
          && remove.allSatisfy { custom.contains($0) || $0 == "INBOX" }
      case .restore:
        if add.isEmpty && remove == ["SPAM"] { return true }
        return add == ["INBOX"] && remove.count <= 1
          && remove.allSatisfy { custom.contains($0) || ["SPAM", "TRASH"].contains($0) }
      default:
        let fixed: [GmailAction] = [.read, .unread, .star, .unstar, .archive, .trash, .spam]
        return fixed.contains { Change($0) == self }
      }
    }

    func applied(to labels: [String]) -> [String] {
      let kept = labels.filter { !remove.contains($0) }
      let added = add.filter { !labels.contains($0) }
      return kind == .restore ? added + kept : kept + added
    }
  }

  struct Attempt: Codable, Equatable {
    let id: UUID
    let at: Int64
    // The provider's version of the message just before a Mail Rule's attempt.
    var version: String?
    // Gmail's history before that, if a rule does more to the message after this.
    var history: String?
  }

  let id: UUID
  let owner: MailboxOwner
  var message: InboxMessage
  let action: Change
  var attempts: [Attempt] = []
  var retryFrom: Int?
  var refused: Bool?
  var quiet: Bool?
  // The person has asked for this quiet read too, so a refusal does not end it. It is then no
  // longer `quiet`, because the TypeScript client drops this field and announces a refusal.
  var claimed: Bool?
  // The claims of this read that were saved. Only those hear of its refusal.
  var claims: [UUID]?
  // The queued change this one reverses. It leaves the queue with a change that never happened.
  var undoes: UUID?
  // Move to Inbox from Trash, which unlike an Undo leaves mail that has since left Trash.
  var direct: Bool?
  // Set on the change of a Mail Rule, which leaves mail that has since left the Inbox.
  var rule: RuleRun.Origin?
  var count: Int { attempts.count - (retryFrom ?? 0) }
  /// The person's own repeat follows a claimed read and reports its refusal.
  var silent: Bool { quiet == true || claimed == true }
}

struct InboxState: Codable, Sendable {
  struct Checkpoint: Codable, Equatable {
    var kind = "current"
    var historyId: String?
    var link, refillUntil: String?
    var lists: Bool?
    var pageToken: String?
    var seen: [String]?
  }

  struct View: Codable {
    let label: String
    var messages: [InboxMessage]
    struct Listing: Codable {
      let historyId: String
      var pageToken: String?
      var seen: [String]
    }
    var listing: Listing?
    var checkpoint: Checkpoint?
  }

  var version = 1
  var messages = [InboxMessage]()
  var pending: [Pending]?
  var checkpoint: Checkpoint
  var notificationHistoryId, synchronizedAt: String?
  var labels: [GmailLabel]?
  var views: [View]?
  var history: GmailHistory?
  /// Whether Gmail's history can have mail that Gmail still reports as added. Earlier versions of the
  /// app cannot read a history with a field that they do not know.
  var historyAhead: Bool?
  var labelsLimited: Bool?
  var graphHistory: GraphHistory?
  var imap: IMAPState?
  var transfers: [Transfer]?
  /// The Snoozes that saved mail ended, until the Snooze document says so. The mail can leave first.
  var snoozesAnswered: [ThreadSnooze]?
  /// What Gmail last added to each Thread in the Inbox, oldest first.
  var gmailArrivals: [GmailArrival]?
  /// The snoozed mail that left the newest Inbox mail before older mail was read. A commit drops the
  /// rest. An IMAP connection keeps its own.
  var snoozedMail: [InboxMessage]?
  /// What the last commit took from the newest Inbox mail before older mail was read. It can still be
  /// snoozed while that commit is saved.
  var leavingMail: [InboxMessage]?
  /// Snoozed mail as it was before it moved to a folder that Microsoft's list of folders does not
  /// have, or when Gmail or Microsoft did not say where it is. Each sync asks again. No view or
  /// search reads this.
  var unplacedMail: [InboxMessage]?
  var rules: RuleRun?
  /// The preview of each opened message whose provider preview does not match its reader, by ID.
  var previews: [String: String]?
  /// The latest commits that ended a queued change, so that a later document tells whether one
  /// without a reply was saved.
  var endings: [UUID]?
  var isGraph: Bool { checkpoint.kind.hasPrefix("graph-") }
  // A message moving to another connection has left every view of this one.
  func moving(_ id: String) -> Bool { transfers?.contains { $0.message.id == id } == true }

  private func validCheckpoint(graph: Bool) -> Bool {
    if graph {
      return history == nil && graphHistory?.valid != false && checkpoint.graphValid
        && views?.allSatisfy {
          GraphReader.valid($0.label) && $0.listing == nil && $0.checkpoint?.graphValid != false
        } != false
        && messages.allSatisfy { GraphReader.valid($0.id) }
    }
    return graphHistory == nil && UInt64(checkpoint.historyId ?? "") != nil
      && checkpoint.link == nil
      && ((checkpoint.kind == "current" && checkpoint.seen == nil && checkpoint.pageToken == nil)
        || (checkpoint.kind == "backfill" && checkpoint.seen != nil))
  }

  static func decode(_ text: String?, owner: MailboxOwner, graph: Bool) throws -> Self {
    if graph && text == nil { return Self(checkpoint: Checkpoint(kind: "graph-listing")) }
    guard let text else {
      return Self(checkpoint: Checkpoint(kind: "backfill", historyId: "0", seen: []))
    }
    guard let state = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
      state.version == 1, state.validCheckpoint(graph: graph),
      UInt64(state.notificationHistoryId ?? "0") != nil, state.history?.valid != false,
      state.views?.allSatisfy({ UInt64($0.listing?.historyId ?? "0") != nil }) != false,
      Set(state.messages.map(\.id)).count == state.messages.count,
      state.messages.allSatisfy({ $0.inView("INBOX") }),
      let original = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      try NSDictionary(dictionary: state.fields()).isEqual(
        to: original.filter {
          [
            "messages", "pending", "version", "checkpoint", "notificationHistoryId",
            "synchronizedAt", "labels", "views", "history", "graphHistory", "labelsLimited",
            "transfers", "previews", "snoozesAnswered", "snoozedMail", "leavingMail",
            "unplacedMail", "historyAhead", "gmailArrivals", "rules", "endings",
          ].contains($0.key)
        })
    else { throw MailboxFailure.unavailable }
    let transfers = state.transfers ?? []
    guard Set(transfers.map(\.id)).count == transfers.count,
      Set(transfers.map(\.message.id)).count == transfers.count,
      transfers.allSatisfy({
        $0.valid && $0.owner.account == owner.account && $0.owner.connection == owner.connection
          && $0.owner.epoch == owner.epoch
      })
    else { throw MailboxFailure.invalidated }
    for item in state.pending ?? [] {
      guard item.owner.account == owner.account, item.owner.connection == owner.connection,
        item.owner.epoch == owner.epoch, graph ? item.action.graphValid : item.action.valid,
        (0...item.attempts.count).contains(item.retryFrom ?? 0)
      else { throw MailboxFailure.invalidated }
      try state.validate(item.message)
    }
    return state
  }

  private func fields() throws -> [String: Any] {
    guard
      let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        as? [String: Any]
    else { throw MailboxFailure.unavailable }
    return fields
  }

  func encoded(over text: String?) throws -> String {
    guard
      var document = try JSONSerialization.jsonObject(with: Data((text ?? "{}").utf8))
        as? [String: Any]
    else { throw MailboxFailure.unavailable }
    if isGraph { document["labelsLimited"] = nil }
    document["snoozesAnswered"] = nil
    document["snoozedMail"] = nil
    document["leavingMail"] = nil
    document["unplacedMail"] = nil
    document["historyAhead"] = nil
    document.merge(try fields()) { _, next in next }
    return String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
  }

  func validate(_ target: InboxMessage) throws {
    guard
      isGraph ? GraphReader.valid(target.id) : target.id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil,
      target.thread != nil,
      !messages.contains(where: { $0.id == target.id && !target.identifies($0) })
    else { throw MailboxFailure.invalidated }
  }

  mutating func replaceInbox(_ rows: [InboxMessage]) {
    let listed = Set(rows.map(\.id))
    for row in messages where !listed.contains(row.id) {
      if let undo = pending?.dropFirst().lastIndex(where: {
        $0.action.kind == .restore && $0.message.id == row.id
      }) {
        pending?[undo].message = row
      }
    }
    // What a full window has no place for is still in the Inbox.
    if rows.count == 200, let last = rows.last {
      keepAside(messages.filter { !listed.contains($0.id) && InboxMessage.newer(last, $0) })
    }
    messages = rows
  }

  /// What was kept for Snoozed, and what can still be snoozed before the next commit.
  var aside: [InboxMessage] { (snoozedMail ?? []) + (leavingMail ?? []) }
  var asideIDs: Set<String> { Set(aside.map(\.id)) }

  /// Keeps mail for Snoozed, in place of what it has of these messages.
  mutating func setAside(_ rows: [InboxMessage], replacing ids: Set<String> = []) {
    let known = ids.union(rows.map(\.id))
    snoozedMail = (snoozedMail ?? []).filter { !known.contains($0.id) } + rows
    leavingMail?.removeAll { known.contains($0.id) }
  }

  /// Keeps mail for Snoozed that a saved list has no more place for. What was read since of a message
  /// that moved is newer than what that list has of it.
  mutating func keepAside(_ displaced: [InboxMessage]) {
    let known = asideIDs
    setAside(displaced.filter { !known.contains($0.id) && $0.inView("ALL_MAIL") })
  }

  /// Takes a Gmail label from the kept mail that lost it. What is not in All Mail is gone.
  mutating func take(_ label: String, where lost: (InboxMessage) -> Bool) {
    func take(from rows: inout [InboxMessage]?) {
      for index in rows?.indices ?? 0..<0 {
        guard let row = rows?[index], row.inView(label), lost(row) else { continue }
        if label == "ALL_MAIL" {
          rows?[index].left = true
        } else {
          rows?[index] = row.withLabels(row.labels.filter { $0 != label })
        }
      }
    }
    take(from: &snoozedMail)
    take(from: &leavingMail)
  }

  /// Drops what was kept of folders that are gone.
  mutating func dropAside(where gone: (InboxMessage) -> Bool) {
    snoozedMail?.removeAll(where: gone)
    leavingMail?.removeAll(where: gone)
  }

  /// Drops this mail from each opened folder that it is not in, as `placed` says, and from what was
  /// downloaded of that folder. It can have failed to say that the mail left. Gmail's history still
  /// says so of a folder that is not listed anew.
  mutating func dropCopies(of ids: Set<String>, keeping placed: [InboxMessage]) {
    for index in views?.indices ?? 0..<0 {
      guard var view = views?[index], isGraph || view.listing != nil else { continue }
      let here = Set(placed.filter { $0.inView(view.label) }.map(\.id))
      let rows = view.messages.filter { !ids.contains($0.id) || here.contains($0.id) }
      guard rows.count < view.messages.count else { continue }
      if view.messages.count == 200 {
        view.checkpoint?.refillUntil = view.messages.last?.receivedAt
      }
      let left = Set(view.messages.map(\.id)).subtracting(rows.map(\.id))
      graphHistory?.record(view.label, ids: left, rows: [])
      view.messages = rows
      views?[index] = view
    }
  }

  mutating func apply(_ ids: Set<String>, rows: [InboxMessage]) {
    func merge(_ before: [InboxMessage], view: String) -> (rows: [InboxMessage], refill: Bool) {
      let next = before.filter { !ids.contains($0.id) } + rows.filter { $0.inView(view) }
      // An older changed row can mask a gap at the edge of a full window.
      let retained = Set(next.map(\.id))
      let refill = before.count == 200 && before.contains { !retained.contains($0.id) }
      return (Array(next.sorted(by: InboxMessage.newer).prefix(200)), refill)
    }
    let inbox = merge(messages, view: "INBOX")
    if inbox.refill && isGraph { checkpoint.refillUntil = messages.last?.receivedAt }
    replaceInbox(inbox.rows)
    let listed = Set(inbox.rows.map(\.id))
    setAside(rows.filter { !listed.contains($0.id) && $0.inView("ALL_MAIL") }, replacing: ids)
    if inbox.refill && checkpoint.kind == "current" {
      checkpoint = Checkpoint(kind: "backfill", historyId: checkpoint.historyId, seen: [])
    }
    for index in views?.indices ?? 0..<0 {
      guard var view = views?[index] else { continue }
      let next = merge(view.messages, view: view.label)
      if next.rows.count == 200 {
        let kept = Set(next.rows.map(\.id))
        keepAside(view.messages.filter { !kept.contains($0.id) && !ids.contains($0.id) })
      }
      if next.refill && isGraph { view.checkpoint?.refillUntil = view.messages.last?.receivedAt }
      if next.refill && view.listing == nil, let historyId = checkpoint.historyId {
        view.listing = .init(historyId: historyId, seen: [])
      }
      view.messages = next.rows
      views?[index] = view
    }
    history?.record(ids, rows: rows)
    for index in graphHistory?.folders.indices ?? 0..<0 {
      guard let view = graphHistory?.folders[index].folder else { continue }
      graphHistory?.folders[index].history.record(ids, rows: rows.filter { $0.inView(view) })
    }
  }

  mutating func adopt(_ catalog: [GmailLabel]) {
    labels = catalog
    let offered = Set(catalog.map(\.id) + ["ALL_MAIL", "ARCHIVED", "SENT", "SPAM", "TRASH"])
    views?.removeAll { !offered.contains($0.label) }
  }

  func project(_ row: InboxMessage) -> InboxMessage {
    (pending ?? []).filter { $0.message.id == row.id }.reduce(row) { row, item in
      row.withLabels(
        isGraph ? item.action.graphApplied(to: row.labels) : item.action.applied(to: row.labels))
    }
  }

  var cachedIDs: Set<String> { Set((messages + (views ?? []).flatMap(\.messages)).map(\.id)) }

  func saves(_ previews: [String: String]) -> Bool {
    cachedIDs.allSatisfy { previews[$0] == nil || previews[$0] == self.previews?[$0] }
  }

  /// The Inbox window with its pending changes, also those that take a message out of the Inbox.
  var projectedWindow: [InboxMessage] {
    var rows = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
    for item in (pending ?? []).reversed()
    where item.action.kind == .restore && rows[item.message.id] == nil {
      rows[item.message.id] = item.message
    }
    for item in pending ?? [] {
      guard let row = rows[item.message.id] else { continue }
      rows[row.id] = row.withLabels(
        isGraph ? item.action.graphApplied(to: row.labels) : item.action.applied(to: row.labels))
    }
    // A message moving to another connection leaves at once, as a same-connection move does.
    for item in transfers ?? [] { rows[item.message.id] = nil }
    return Array(rows.values)
  }

  var projected: [InboxMessage] {
    let sorted = projectedWindow.filter { $0.inView("INBOX") }.sorted(by: InboxMessage.newer)
    return Array(sorted.prefix(max(200, messages.count)))
  }
}

// Across reconnects and even overlapping handles, only one task may reconcile,
// prepare and send a connection's head. Intake and page reads never wait here.
actor ActionQueue {
  static let shared = ActionQueue()
  // One small line per connection, kept for the life of the process.
  private var lines: [[String]: WaitLine] = [:]

  func drain(_ worker: MailboxWorker, recovery: (UUID, MailboxWorker.Recovery)? = nil) async throws
  {
    try await line(of: worker).run { try await worker.drain(recovery) }
  }

  func attempt(_ worker: MailboxWorker) async throws -> MailboxWorker.Stop? {
    try await line(of: worker).run { try await worker.attempt() }
  }

  private func line(of worker: MailboxWorker) -> WaitLine {
    let key = [worker.scope.account.id, worker.scope.connection.id.rawValue]
    let line = lines[key] ?? WaitLine()
    lines[key] = line
    return line
  }
}

extension [Pending] {
  /// Whether the message moves again after the change `id`, which leaves the queue once it is sent.
  /// The change's own Undo does not count.
  func moves(_ message: String, after id: UUID) -> Bool {
    let later = firstIndex { $0.id == id }.map { self[($0 + 1)...] } ?? self[...]
    return later.contains {
      $0.message.id == message && $0.action.destination != nil && $0.undoes != id
    }
  }
}
