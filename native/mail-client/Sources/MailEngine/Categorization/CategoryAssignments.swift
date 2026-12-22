import Foundation
import MailDomain

/// One connection's Message Categories. System Categorization and the person's changes are kept
/// apart, per Category, so a later pass or merge can never undo a User Override.
struct CategoryAssignments: Codable {
  struct Assignment: Codable {
    var system = Set<SystemCategory>()
    var added = Set<SystemCategory>()
    var removed = Set<SystemCategory>()
    /// The Message-ID of a corrected IMAP message, to find it again after a move.
    var messageID: String?

    var categories: Set<SystemCategory> { system.union(added).subtracting(removed) }
    var corrected: Bool { !added.isEmpty || !removed.isEmpty }

    /// Only a Category the person changed from what was `shown` becomes an override. A removal
    /// that this choice had not seen wins over adding the Category.
    mutating func correct(_ shown: Assignment, to wanted: Set<SystemCategory>) {
      let adding = wanted.subtracting(shown.categories)
        .subtracting(removed.subtracting(shown.removed))
      let removing = shown.categories.subtracting(wanted)
      added = added.union(adding).subtracting(removing)
      removed = removed.union(removing).subtracting(adding)
    }
  }

  var version = 1
  /// New-Mail-Only Categorization: mail received before this stays Uncategorized.
  let since: String
  var messages = [String: Assignment]()
  /// The saved history pages that hold no more mail to categorize. Their content never changes.
  var pages = Set<String>()

  mutating func move(_ id: String, to target: String) {
    guard let assignment = messages.removeValue(forKey: id) else { return }
    if messages[target]?.corrected != true { messages[target] = assignment }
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
    }
  }
}

extension MailboxWorker {
  func categorized(_ row: Row) -> Row {
    var row = row
    row.assignment = assignments?.value.messages[row.message.id] ?? .init()
    return row
  }

  /// Reads the saved Categories, which another process may have changed. The connection's first
  /// synchronization passes the moment it began, where New-Mail-Only Categorization starts.
  func loadCategories(beginning since: String? = nil) async {
    guard let store = mailbox as? any CategoryStore else { return }
    let known = assignments?.revision
    do {
      try await assignmentChanges.run {
        let saved = try await readAssignments(from: store)
        if let value = saved.value { assignments = (saved.revision, value) }
      }
      if assignments == nil, let since {
        try await updateAssignments(in: store, since: since) { _ in }
      }
      categoryFailure = nil
    } catch { report(categories: error) }
    if assignments?.revision != known { republish() }
  }

  /// Categorizes saved mail that arrived since categorization began and has no assignment yet.
  /// Reading saved mail, rather than one refresh's arrivals, also covers an interrupted pass.
  func categorize() async {
    guard let store = mailbox as? any CategoryStore, let published, let known = assignments
    else { return }
    let failed = categoryFailure != nil
    do {
      try await followMoves(published, in: store)
      guard let saved = assignments?.value else { return }
      let bodies = bodySaves
      var found = [String: Set<SystemCategory>](), waiting = Set<String>()
      let mail = try await arrivals(
        in: published, since: saved.since, read: saved.pages.union(awaitingBody))
      for message in mail.messages
      where saved.messages[message.id] == nil && found[message.id] == nil
        && !waiting.contains(message.id)
      {
        try Task.checkCancellation()
        if !awaitingBody.contains(message.id), let categories = try await classify(message) {
          found[message.id] = categories
        } else {
          waiting.insert(message.id)
        }
      }
      let open = mail.pages.filter { !waiting.isDisjoint(with: $0.value) }.keys
      let done = Set(mail.pages.keys).subtracting(open)
      // A body saved during this pass may be one of those it waits for.
      if bodies == bodySaves { awaitingBody.formUnion(waiting.union(open)) }
      if !found.isEmpty || !done.isEmpty {
        let names = published.historyNames ?? []
        try await updateAssignments(in: store, since: saved.since) { value in
          for (id, categories) in found where value.messages[id] == nil {
            value.messages[id] = .init(system: categories)
          }
          value.pages = value.pages.union(done).intersection(names)
        }
      }
      categoryFailure = nil
    } catch { report(categories: error) }
    if failed || categoryFailure != nil || assignments?.revision != known.revision { republish() }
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
          guard let store, let rows = try? await pass.page(index, from: store) else { continue }
          add(rows.received(since: since), from: segment.name)
        }
      }
      return (messages, pages)
    }
    messages = (state.messages + (state.views ?? []).flatMap(\.messages)).received(since: since)
    for history in [state.history].compactMap(\.self)
      + (state.graphHistory?.folders ?? []).map(\.history)
    {
      messages += history.changes.compactMap(\.message).received(since: since)
      for segment in (history.previous?.segments ?? []) + history.current.segments
      where !read.contains(segment.name) {
        try Task.checkCancellation()
        guard let store, let rows = try? await segment.read(from: store) else { continue }
        add(rows.received(since: since), from: segment.name)
      }
    }
    return (messages, pages)
  }

  /// A move gives an IMAP message a new UID. Its Categories follow a move the server confirmed,
  /// and a correction also follows to the only saved copy with the Message-ID of mail that left.
  private func followMoves(_ state: InboxState, in store: any CategoryStore) async throws {
    guard var imap = state.imap, let saved = assignments?.value else { return }
    let relocations = imap.relocations ?? []
    var moves = relocations.compactMap { move in move.to.map { (from: move.from, to: $0) } }
    var left = Set(relocations.filter { $0.to == nil }.map(\.from))
    if let inbox = imap.cache("INBOX") {
      left.formUnion((inbox.departures ?? []).map { "\(inbox.uidValidity).\($0.uid).INBOX" })
    }
    left.subtract(moves.map(\.from))
    let lost = saved.messages.filter {
      left.contains($0.key) && $0.value.corrected && $0.value.messageID != nil
    }
    // Reading every saved page again finds nothing until there is other saved mail.
    let mail = imap.names.union(lost.keys)
      .union(imap.mailboxes.flatMap { $0.cache.messages.map(\.id) })
    if !lost.isEmpty && !mail.isSubset(of: searchedForMoves) {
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
      if coverage.failedFolders.isEmpty { searchedForMoves = mail }
    }
    guard moves.contains(where: { saved.messages[$0.from] != nil }) else { return }
    try await updateAssignments(in: store, since: saved.since) { value in
      for (id, target) in moves { value.move(id, to: target) }
    }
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
      guard let body = try await savedBody(message.id)?.searchable else { return nil }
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
    try await updateAssignments(in: store, since: timestamp()) {
      $0.messages[row.message.id, default: .init()].correct(row.assignment, to: categories)
      if let id = row.imap?.messageID { $0.messages[row.message.id]?.messageID = id }
    }
    republish()
  }

  private func report(categories error: any Error) {
    guard !(error is CancellationError), error as? MailboxFailure != .cancelled else { return }
    categoryFailure = error as? MailboxFailure ?? .unavailable
  }

  private func readAssignments(from store: any CategoryStore) async throws
    -> (revision: Int, value: CategoryAssignments?)
  {
    let saved = try await store.categories()
    guard let document = saved.document else { return (saved.revision, nil) }
    guard
      let value = try? JSONDecoder().decode(CategoryAssignments.self, from: Data(document.utf8)),
      value.version == 1
    else { throw MailboxFailure.unavailable }
    return (saved.revision, value)
  }

  // Reapplies the change to the document that won a conflict.
  private func updateAssignments(
    in store: any CategoryStore, since: String, _ change: (inout CategoryAssignments) -> Void
  ) async throws {
    try await assignmentChanges.run {
      var base: (revision: Int, value: CategoryAssignments?)
      if let assignments {
        base = (assignments.revision, assignments.value)
      } else {
        base = try await readAssignments(from: store)
      }
      for conflicts in 0...2 {
        var next = base.value ?? CategoryAssignments(since: since)
        change(&next)
        let document = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        do {
          let revision = try await store.commitCategories(document, expectedRevision: base.revision)
          assignments = (revision, next)
          return
        } catch MailboxFailure.conflict where conflicts < 2 {
          base = try await readAssignments(from: store)
        }
      }
    }
  }
}
