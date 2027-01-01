import Foundation
import MailDomain

/// One connection's Message Categories. System Categorization and the person's changes are kept
/// apart, per Category, so a later pass or merge can never undo a User Override.
struct CategoryAssignments: Codable, Equatable {
  struct Assignment: Codable, Equatable {
    var system = Set<SystemCategory>()
    /// Keeps a Category that a removal hides: copies then merge alike in any order.
    var added = Set<SystemCategory>()
    /// Each removal has its own identity, so that a choice can tell which ones it had seen.
    var removed = [SystemCategory: Set<UUID>]()
    /// The removals that a later choice, made knowing them, has replaced.
    var replaced = Set<UUID>()
    /// The Message-ID of a corrected IMAP message, to find it again after a move.
    var messageID: String?

    var categories: Set<SystemCategory> { system.union(added).subtracting(removed.keys) }
    var corrected: Bool { !added.isEmpty || !removed.isEmpty }

    /// Only a Category the person changed from what was `shown` becomes an override. A removal
    /// that this choice had not seen wins over adding the Category.
    mutating func correct(_ shown: Assignment, to wanted: Set<SystemCategory>) {
      for category in wanted.subtracting(shown.categories) {
        added.insert(category)
        replaced.formUnion(shown.removed[category] ?? [])
      }
      for category in shown.categories.subtracting(wanted) {
        removed[category, default: []].insert(UUID())
      }
      dropReplaced()
    }

    /// The Category Conflict Rule, from the two copies alone: a write whose reply was lost needs
    /// no other record. The first System Categorization, which is `remote`'s, stands. Changes to
    /// different Categories merge, and a removal wins until a choice that had seen it replaces it.
    func merged(with remote: Assignment) -> Assignment {
      var result = remote
      if remote.system.isEmpty { result.system = system }
      result.messageID = remote.messageID ?? messageID
      result.added.formUnion(added)
      result.removed.merge(removed) { $0.union($1) }
      result.replaced.formUnion(replaced)
      result.dropReplaced()
      return result
    }

    private mutating func dropReplaced() {
      removed = removed.mapValues { $0.subtracting(replaced) }.filter { !$0.value.isEmpty }
    }
  }

  var version = 1
  /// New-Mail-Only Categorization: mail received before this stays Uncategorized. Nil until the
  /// first synchronization, which a correction can precede.
  var since: String?
  var messages = [String: Assignment]()
  /// The saved history pages that hold no more mail to categorize. Their content never changes.
  var pages = Set<String>()
  /// Where a message moved, for a correction made on its earlier row here or on another device.
  var moved = [String: String]()
  /// The messages whose changes Private Sync has not confirmed. Nil in a file from before Private
  /// Sync carried Categories.
  var unsent: Set<String>? = []

  /// Where the message is now.
  func current(_ id: String) -> String {
    var id = id
    while let next = moved[id] { id = next }
    return id
  }

  mutating func move(_ id: String, to target: String) {
    let earlier = messages.removeValue(forKey: id)
    unsent?.remove(id)
    // The newest place never points on, so following these always ends.
    moved[target] = nil
    moved[id] = target
    // The new place has a record of its own.
    if let earlier { join(earlier, at: target) }
  }

  mutating func correct(
    _ id: String, _ shown: Assignment, to wanted: Set<SystemCategory>, messageID: String?
  ) {
    let id = current(id)
    messages[id, default: .init()].correct(shown, to: wanted)
    messages[id]?.messageID = messageID
    unsent?.insert(id)
  }

  /// Joins what Private Sync holds for a message. What another device stored before it knew of a
  /// move joins the message where it is now.
  mutating func receive(_ remote: Assignment, for id: String) {
    let place = current(id)
    guard place == id else { return join(remote, at: place) }
    let merged = (messages[id] ?? .init()).merged(with: remote)
    messages[id] = merged
    if merged == remote { unsent?.remove(id) } else { unsent?.insert(id) }
  }

  private mutating func join(_ other: Assignment, at id: String) {
    let known = messages[id] ?? .init()
    let merged = known.merged(with: other)
    // Even an empty entry says that the message has been categorized.
    messages[id] = merged
    if merged != known { unsent?.insert(id) }
  }

  /// Another device stored a record that does not open here, so this device's own System
  /// Categorization, which never reached Private Sync, was not the first.
  mutating func withdraw(_ id: String) {
    let id = current(id)
    guard unsent?.contains(id) == true else { return }
    messages[id]?.system = []
    if messages[id]?.corrected != true { unsent?.remove(id) }
  }

  /// Private Sync stored `sent`. The person can have changed the message again meanwhile.
  mutating func settle(_ sent: Assignment, for id: String) {
    if messages[id] == sent { unsent?.remove(id) }
  }
}

extension CategoryAssignments.Assignment {
  private enum CodingKeys: String, CodingKey { case system, added, removed, replaced, messageID }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    system = try values.decode(Set<SystemCategory>.self, forKey: .system)
    added = try values.decode(Set<SystemCategory>.self, forKey: .added)
    replaced = try values.decodeIfPresent(Set<UUID>.self, forKey: .replaced) ?? []
    // A file from before Private Sync carried Categories holds one removal for each.
    removed =
      if values.contains(.replaced) {
        try values.decode([SystemCategory: Set<UUID>].self, forKey: .removed)
      } else {
        try values.decode([SystemCategory: UUID].self, forKey: .removed).mapValues { [$0] }
      }
    messageID = try values.decodeIfPresent(String.self, forKey: .messageID)
  }
}

extension [IMAPState.Message] {
  // A message whose move can still be undone counts, because its history page is read only once.
  fileprivate func received(since: String) -> [InboxMessage] {
    filter { $0.receivedAt >= since && $0.draft != true && $0.left != true }.map(\.row)
  }
}

extension InboxState {
  var historyNames: Set<String>? { imap?.names ?? graphHistory?.names ?? history?.names }
}

extension [InboxMessage] {
  /// Mail someone else sent, outside Spam and Trash. Gmail also lists mail to oneself in the Inbox.
  fileprivate func received(since: String) -> Self {
    filter {
      $0.receivedAt >= since && $0.inView("ALL_MAIL") && !$0.isDraft && !$0.inView("SENT")
        && $0.left != true
    }
  }
}

extension MailboxWorker {
  /// A row with what this device knows of its message beside the provider's own data.
  func listed(_ row: Row) -> Row {
    var row = row
    row.readerPreview = readerPreview(row.message.id)
    shown[row.message.id] = row.message.receivedAt
    row.assignment = assignments?.value.messages[row.message.id] ?? .init()
    return row
  }

  /// Reads the saved Categories, which another process may have changed. The connection's first
  /// synchronization passes the moment it began, where New-Mail-Only Categorization starts.
  func loadCategories(beginning since: String? = nil) async {
    guard let store = mailbox as? any CategoryStore else { return }
    let known = (assignments?.revision, categoryFailure)
    do {
      try await assignmentChanges.run {
        let saved = try await readAssignments(from: store)
        if let value = saved.value { assignments = (saved.revision, value) }
      }
      if let since, assignments?.value.since == nil {
        try await updateAssignments(in: store) { $0.since = $0.since ?? since }
      }
      // Opening a window categorizes nothing, so it leaves a failed pass reported.
      if since != nil { categoryFailure = nil }
    } catch { report(categories: error) }
    if known != (assignments?.revision, categoryFailure) { republish() }
  }

  /// Starts a pass, or another one after the pass under way. Private Sync can be slow, so only a
  /// refresh waits for it.
  func categorizeSoon() {
    categorizeAgain = true
    guard categorizing == nil else { return }
    // A finished task can outlive its work, and must not keep a retired worker with it.
    categorizing = Task { [weak self] in await self?.categorizeUntilSettled() }
  }

  private func categorizeUntilSettled() async {
    while categorizeAgain && !Task.isCancelled {
      categorizeAgain = false
      await categorize()
    }
    categorizing = nil
    // A cancelled refresh ends its pass, but not the one a correction asked for meanwhile.
    if categorizeAgain { categorizeSoon() }
  }

  func categorizationEnds() async {
    guard let categorizing else { return }
    await withTaskCancellationHandler {
      await categorizing.value
    } onCancel: {
      categorizing.cancel()
    }
  }

  /// Categorizes saved mail that arrived since categorization began and has no assignment yet.
  /// Reading saved mail, rather than one refresh's arrivals, also covers an interrupted pass.
  /// Another device's Categories are loaded first, and what this device changed is sent last.
  func categorize() async {
    guard let store = mailbox as? any CategoryStore, let published, assignments != nil
    else { return }
    let known = (assignments?.revision, categoryFailure)
    defer {
      if known != (assignments?.revision, categoryFailure) { republish() }
    }
    do {
      try await followMoves(published, in: store)
      guard var saved = assignments?.value, let since = saved.since else { return }
      let bodies = bodySaves
      var found = [String: Set<SystemCategory>](), waiting = Set<String>()
      let mail = try await arrivals(
        in: published, since: since, read: saved.pages.union(awaitingBody))
      let shared = try await pullCategories(
        mail.messages.map(\.id).filter {
          saved.messages[$0] == nil && !awaitingBody.contains($0)
        }, in: store)
      saved = assignments?.value ?? saved
      for message in mail.messages
      where saved.messages[message.id] == nil && found[message.id] == nil
        && !waiting.contains(message.id)
      {
        try Task.checkCancellation()
        if shared.unreadable.contains(message.id) {
          // Another device has categorized it, so nothing here may take that record's place.
          found[message.id] = []
        } else if !awaitingBody.contains(message.id),
          let categories = try await classify(message)
        {
          found[message.id] = categories
        } else {
          waiting.insert(message.id)
        }
      }
      let open = mail.pages.filter { !waiting.isDisjoint(with: $0.value) }.keys
      let done = Set(mail.pages.keys).subtracting(open)
      if !found.isEmpty || !done.isEmpty {
        let names = published.historyNames ?? []
        try await updateAssignments(in: store) { value in
          for (id, categories) in found where value.messages[id] == nil {
            value.messages[id] = .init(system: categories)
            if !categories.isEmpty { value.unsent?.insert(id) }
          }
          value.pages = value.pages.union(done).intersection(names)
        }
      }
      // Only now, so that a failed write leaves every page to the next pass. A body saved during
      // this pass may be one of those it waits for.
      if bodies == bodySaves { awaitingBody.formUnion(waiting.union(open)) }
      try await pushCategories(over: shared, in: store)
    } catch MailboxFailure.deviceRevoked {
      savedTexts.forget(after: MailboxFailure.deviceRevoked)
      await SearchCoordinator.revokeWindows(of: scope.account)
    } catch { report(categories: error) }
  }

  /// What Private Sync held for the messages it was asked about.
  private struct SharedCategories {
    /// The messages whose records, also those under earlier places, were all read.
    var read = Set<String>()
    /// The messages with a record that does not open, wherever they are now.
    var unreadable = Set<String>()
    var records = [String: CollectionRecord]()
  }

  /// Loads the records of new mail, of unsent changes, of shown mail and of mail that left the Inbox,
  /// also under the places a message moved from. When Private Sync cannot be reached the mail is categorized here, and the
  /// conditional write later keeps the record another device stored first.
  private func pullCategories(_ arrivals: [String], in store: any CategoryStore) async throws
    -> SharedCategories
  {
    var shared = SharedCategories()
    guard let sync = store as? any CategorySync, let value = assignments?.value else {
      return shared
    }
    let earlier = Dictionary(grouping: value.moved.keys, by: value.current)
    var seen = Set<String>()
    let imap = published?.imap
    let left = imap.map(Self.departures(from:))?.sorted() ?? []
    let moved = imap.map(Self.unconfirmedMoves(in:))?.sorted() ?? []
    let ids = (arrivals + (value.unsent ?? []).sorted() + left + toCompare(moved))
      .flatMap { [$0] + (earlier[$0] ?? []).sorted() }
      .filter { seen.insert($0).inserted }
    var received = [String: CategoryAssignments.Assignment]()
    for start in stride(from: 0, to: ids.count, by: 100) {
      try Task.checkCancellation()
      let page = Array(ids[start..<min(start + 100, ids.count)])
      let pull: (records: [CollectionRecord], unreadable: [String])
      do {
        pull = try await forgettingTextsOnceLocked { try await sync.pullCategories(page) }
      } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch { break }
      shared.unreadable.formUnion(pull.unreadable)
      for record in pull.records {
        if record.version > 0, record.version < Int.max, let content = record.content,
          let remote = try? JSONDecoder().decode(
            SharedAssignment.self, from: Data(content.utf8)
          ).assignment
        {
          shared.records[record.id] = record
          received[record.id] = remote
        } else {
          shared.unreadable.insert(record.id)
        }
      }
      shared.read.formUnion(page)
    }
    let read = shared.read
    shared.read = read.filter { (earlier[$0] ?? []).allSatisfy(read.contains) }
    comparisons += 1
    for id in shared.read { compared[id] = comparisons }
    shared.read.subtract(shared.unreadable)
    let unreadable = shared.unreadable
    func receive(_ value: inout CategoryAssignments) {
      for id in ids { if let remote = received[id] { value.receive(remote, for: id) } }
      // Only after every place is joined, so that none brings a withdrawn Category back. One that
      // Private Sync holds in a record that opens stands.
      let shared = Set(received.filter { !$0.value.system.isEmpty }.keys.map(value.current))
      for id in unreadable where !shared.contains(value.current(id)) { value.withdraw(id) }
    }
    var next = assignments?.value ?? value
    receive(&next)
    if next != assignments?.value { try await updateAssignments(in: store, receive) }
    shared.unreadable.formUnion(unreadable.map(value.current))
    return shared
  }

  /// The newest 100 shown messages every time. The others, and moves without a known destination, are
  /// compared as soon as they are known, at most 400 a pass. Each pass also compares again the 100
  /// of them it compared longest ago, for later corrections. However the list changes, each has its
  /// turn.
  private func toCompare(_ moved: [String]) -> [String] {
    let newest = shown.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map(\.key)
    let others = moved + newest.dropFirst(100)
    let next = others.filter { compared[$0] == nil }.prefix(400)
    let turn = others.compactMap { id in compared[id].map { (last: $0, id: id) } }
      .sorted { $0 < $1 }.prefix(100).map(\.id)
    return Array(newest.prefix(100)) + next + turn
  }

  /// Writes each unsent change over the record this pass read. One that another device replaced
  /// meanwhile, or that fails, is merged and sent again by the next pass.
  private func pushCategories(over shared: SharedCategories, in store: any CategoryStore)
    async throws
  {
    guard let sync = store as? any CategorySync, let value = assignments?.value else { return }
    var sent = [String: CategoryAssignments.Assignment]()
    for id in (value.unsent ?? []).sorted() where shared.read.contains(id) {
      guard !Task.isCancelled, let assignment = value.messages[id],
        let content = try? JSONEncoder().encode(SharedAssignment(assignment))
      else { break }
      do {
        let stored = try await forgettingTextsOnceLocked {
          try await sync.pushCategories(
            String(decoding: content, as: UTF8.self), message: id, over: shared.records[id])
        }
        if stored { sent[id] = assignment }
      } catch MailboxFailure.deviceRevoked {
        throw MailboxFailure.deviceRevoked
      } catch { break }
    }
    if !sent.isEmpty {
      try await updateAssignments(in: store) { value in
        for (id, assignment) in sent { value.settle(assignment, for: id) }
      }
    }
  }

  /// Received mail in the saved windows, and in the history pages not `read` yet with the messages
  /// each holds. A page that cannot be read now is left for a later pass.
  private func arrivals(in state: InboxState, since: String, read: Set<String>) async throws
    -> (messages: [InboxMessage], pages: [String: Set<String>])
  {
    let store = mailbox as? any GmailHistoryStore
    var messages = [InboxMessage](), pages = [String: Set<String>]()
    func add(_ rows: [InboxMessage], from page: String) {
      messages += rows
      pages[page] = Set(rows.map(\.id))
    }
    if let imap = state.imap {
      let excluded = Set(
        imap.folders.resolving(self.imap?.transport.imapChoices ?? [:])
          .filter { !Set($0.roles).isDisjoint(with: ["sent", "drafts", "junk", "trash"]) }
          .map(\.name))
      for box in imap.mailboxes where !excluded.contains(box.name) {
        messages += box.cache.messages.received(since: since)
      }
      for pass in imap.history ?? [] where !excluded.contains(pass.folder) {
        for (index, segment) in pass.segments.enumerated()
        where !read.contains(segment.name) && segment.newest.map({ $0 >= since }) != false {
          try Task.checkCancellation()
          guard let store,
            let rows = try? await forgettingTextsOnceLocked({
              try await pass.page(index, from: store)
            })
          else { continue }
          add(rows.received(since: since), from: segment.name)
        }
      }
      return (messages, pages)
    }
    let histories =
      [state.history].compactMap { $0.map { ("ALL_MAIL", $0) } }
      + (state.graphHistory?.folders ?? []).map { ($0.folder, $0.history) }
    var changed = [String: [String: InboxMessage?]]()
    for (folder, history) in histories {
      // The latest change to a message replaces its row in a page or window, or withdraws it.
      let changes = Dictionary(
        history.changes.map { ($0.id, $0.message) }, uniquingKeysWith: { _, last in last })
      changed[folder] = changes
      messages += changes.values.compactMap(\.self).received(since: since)
      for segment in (history.previous?.segments ?? []) + history.current.segments
      where !read.contains(segment.name) {
        try Task.checkCancellation()
        guard let store,
          let rows = try? await forgettingTextsOnceLocked({ try await segment.read(from: store) })
        else { continue }
        add(rows.received(since: since).filter { changes[$0.id] == nil }, from: segment.name)
      }
    }
    for (folder, rows) in [("INBOX", state.messages)]
      + (state.views ?? []).map({ ($0.label, $0.messages) })
    {
      let changes = changed[state.isGraph ? folder : "ALL_MAIL"] ?? [:]
      messages += rows.received(since: since).filter { changes[$0.id] == nil }
    }
    return (messages, pages)
  }

  /// The messages that left their folder for a place the server did not name. Another device can
  /// still correct one there, and that correction follows its Message-ID.
  private static func departed(from imap: IMAPState) -> Set<String> {
    unconfirmedMoves(in: imap).union(departures(from: imap))
  }

  /// Moves made here that the server gave no destination for. They are never dropped.
  private static func unconfirmedMoves(in imap: IMAPState) -> Set<String> {
    Set((imap.relocations ?? []).filter { $0.to == nil }.map(\.from))
  }

  /// The last 200 messages that something else took out of the Inbox. Later ones replace them, so
  /// a correction has to be found while they are still here.
  private static func departures(from imap: IMAPState) -> Set<String> {
    guard let inbox = imap.cache("INBOX") else { return [] }
    return Set((inbox.departures ?? []).map { "\(inbox.uidValidity).\($0.uid).INBOX" })
  }

  /// A move gives an IMAP message a new UID. Its Categories follow a move the server confirmed,
  /// and a correction also follows to the only saved copy with the Message-ID of mail that left.
  private func followMoves(_ state: InboxState, in store: any CategoryStore) async throws {
    guard var imap = state.imap, let saved = assignments?.value else { return }
    let relocations = imap.relocations ?? []
    var moves = relocations.compactMap { move in move.to.map { (from: move.from, to: $0) } }
    let left = Self.departed(from: imap).subtracting(moves.map(\.from))
    let lost = saved.messages.filter { left.contains($0.key) && $0.value.corrected }
    // Reading every saved page again finds nothing until the saved mail differs, or a synchronized
    // correction names the Message-ID to look for.
    let mail = imap.names.union(lost.keys).union(lost.values.compactMap(\.messageID))
      .union(imap.mailboxes.flatMap { $0.cache.messages.map(\.id) })
    var searched = false
    if !lost.isEmpty && mail != searchedForMoves {
      var coverage = coverage(state, cacheOnly: false, view: .pins)
      coverage.revealed = coverage.pages
      let rows = try await savedRows(
        state, window: UUID(), allFolders: true, scan: true, previous: nil, coverage: &coverage)
      imap.relocations?.removeAll { $0.to == nil }
      for (id, assignment) in lost {
        let copy = matching(
          id, thread: false, in: rows, imap: imap, departed: assignment.messageID,
          coverage: coverage)
        if let target = copy.keys.first, target != id { moves.append((id, target)) }
      }
      searched = coverage.failedFolders.isEmpty
    }
    if moves.contains(where: { saved.messages[$0.from] != nil || saved.moved[$0.from] == nil }) {
      try await updateAssignments(in: store) { value in
        for (id, target) in moves where value.messages[id] != nil || value.moved[id] == nil {
          value.move(id, to: target)
        }
      }
    }
    if searched { searchedForMoves = mail }
  }

  /// Nil when the message needs a body that is not saved here. None is fetched to categorize it.
  private func classify(_ message: InboxMessage) async throws -> Set<SystemCategory>? {
    let engine: any ClassificationEngine = RuleClassifier()
    var input = ClassificationInput(
      sender: message.sender, address: message.address, subject: message.subject,
      preview: message.preview, mailingList: message.list?.isEmpty == false)
    var decision = engine.classify(input)
    if decision == .needsBody {
      // The export read checks this device's own records only. Opening a body also asks the server.
      guard let body = try await savedBody(message.id)?.searchable() else { return nil }
      input.body = body
      decision = engine.classify(input)
    }
    if case .assigned(let categories) = decision { return categories }
    return []
  }

  private func savedBody(_ id: String) async throws -> CachedBody? {
    guard let source = mailbox as? any MailExportSource else { return nil }
    do {
      return CachedBody.decode(try await source.exportBody(id: id), id: id)
    } catch MailboxFailure.unavailable { return nil }
  }

  /// Applies the Categories a person chose for a message as one User Override.
  public func correct(_ row: Row, to categories: Set<SystemCategory>, in inbox: Inbox) async throws
  {
    try validate(row, in: inbox)
    guard let store = mailbox as? any CategoryStore else { throw MailboxFailure.unavailable }
    try await forgettingTextsOnceLocked {
      try await updateAssignments(in: store) {
        $0.correct(
          row.message.id, row.assignment, to: categories, messageID: row.imap?.messageID)
      }
    }
    republish()
    categorizeSoon()
  }

  private func report(categories error: any Error) {
    guard !(error is CancellationError), error as? MailboxFailure != .cancelled else { return }
    savedTexts.forget(after: error)
    categoryFailure = error as? MailboxFailure ?? .unavailable
  }

  private func readAssignments(from store: any CategoryStore) async throws
    -> (revision: Int, value: CategoryAssignments?)
  {
    let saved = try await store.categories()
    guard let document = saved.document else { return (saved.revision, nil) }
    guard
      var value = try? JSONDecoder().decode(CategoryAssignments.self, from: Data(document.utf8)),
      value.version == 1
    else { throw MailboxFailure.unavailable }
    value.unsent =
      value.unsent ?? Set(value.messages.filter { $0.value != .init() }.keys)
    return (saved.revision, value)
  }

  // Reapplies the change to the document that won a conflict.
  private func updateAssignments(
    in store: any CategoryStore, _ change: (inout CategoryAssignments) -> Void
  ) async throws {
    try await assignmentChanges.run {
      var base: (revision: Int, value: CategoryAssignments?)
      if let assignments {
        base = (assignments.revision, assignments.value)
      } else {
        base = try await readAssignments(from: store)
      }
      for conflicts in 0...2 {
        var next = base.value ?? CategoryAssignments()
        change(&next)
        let document = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        do {
          let revision = try await store.commitCategories(document, expectedRevision: base.revision)
          assignments = (revision, next)
          categoryFailure = nil
          return
        } catch MailboxFailure.conflict where conflicts < 2 {
          base = try await readAssignments(from: store)
        }
      }
    }
  }
}
