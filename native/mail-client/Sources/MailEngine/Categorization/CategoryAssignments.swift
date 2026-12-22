import Foundation
import MailDomain

/// One connection's Message Categories. System Categorization and the person's changes are kept
/// apart, per Category, so a later pass or merge can never undo a User Override.
struct CategoryAssignments: Codable {
  struct Assignment: Codable {
    var system = Set<SystemCategory>()
    var added = Set<SystemCategory>()
    var removed = Set<SystemCategory>()

    var categories: Set<SystemCategory> { system.union(added).subtracting(removed) }

    /// Only a Category the person changed becomes an override.
    mutating func correct(to wanted: Set<SystemCategory>) {
      let current = categories
      let adding = wanted.subtracting(current), removing = current.subtracting(wanted)
      added = added.union(adding).subtracting(removing)
      removed = removed.union(removing).subtracting(adding)
    }
  }

  var version = 1
  /// New-Mail-Only Categorization: mail received before this stays Uncategorized.
  let since: String
  var messages = [String: Assignment]()
}

extension MailboxWorker.Row {
  // Moving an IMAP message gives it a new UID, so its Message-ID names it when it has one.
  var categoryKey: String { imap?.categoryKey ?? message.id }
}

extension IMAPState.Message {
  var categoryKey: String { messageID ?? id }
}

extension InboxState {
  /// Saved mail someone else sent, outside Spam and Trash, by Category key.
  fileprivate func received(choices: [String: String]) -> [(key: String, message: InboxMessage)] {
    if let imap {
      let excluded = Set(
        imap.folders.resolving(choices)
          .filter { !Set($0.roles).isDisjoint(with: ["sent", "drafts", "junk", "trash"]) }
          .map(\.name))
      return imap.mailboxes.filter { !excluded.contains($0.name) }.flatMap(\.cache.messages)
        .filter { $0.draft != true && $0.left != true }.map { ($0.categoryKey, $0.row) }
    }
    let histories = [history].compactMap(\.self) + (graphHistory?.folders ?? []).map(\.history)
    let saved =
      messages + (views ?? []).flatMap(\.messages)
      + histories.flatMap { $0.changes.compactMap(\.message) }
    return saved.filter {
      $0.inView("ALL_MAIL") && !$0.isDraft && ($0.inView("INBOX") || !$0.inView("SENT"))
    }.map { ($0.id, $0) }
  }
}

extension MailboxWorker {
  func categorized(_ row: Row) -> Row {
    var row = row
    row.categories = assignments?.value.messages[row.categoryKey]?.categories ?? []
    return row
  }

  /// Reads the saved Categories. The connection's first synchronization passes the moment it
  /// began, which is where New-Mail-Only Categorization starts.
  func loadCategories(beginning since: String? = nil) async {
    guard assignments == nil, let store = mailbox as? any CategoryStore else { return }
    do {
      let saved = try await readAssignments(from: store)
      guard assignments == nil else { return }
      if let value = saved.value {
        assignments = (saved.revision, value)
      } else if let since {
        try await updateAssignments(in: store, since: since) { _ in }
      }
      categoryFailure = nil
    } catch { report(categories: error) }
  }

  /// Categorizes saved mail that arrived since categorization began and has no assignment yet.
  /// Reading saved mail, rather than one refresh's arrivals, also covers an interrupted pass.
  func categorize() async {
    guard let store = mailbox as? any CategoryStore, let published, let saved = assignments?.value
    else { return }
    do {
      var found = [String: Set<SystemCategory>]()
      for (key, message) in published.received(choices: imap?.transport.imapChoices ?? [:])
      where message.receivedAt >= saved.since && saved.messages[key] == nil && found[key] == nil
        && !awaitingBody.contains(key)
      {
        try Task.checkCancellation()
        if let categories = await classify(message) {
          found[key] = categories
        } else {
          awaitingBody.insert(key)
        }
      }
      if !found.isEmpty {
        try await updateAssignments(in: store, since: saved.since) { value in
          for (key, categories) in found where value.messages[key] == nil {
            value.messages[key] = .init(system: categories)
          }
        }
      }
      guard !found.isEmpty || categoryFailure != nil else { return }
      categoryFailure = nil
    } catch { report(categories: error) }
    republish()
  }

  /// Nil when the message needs a body that is not saved here. None is fetched to categorize it.
  private func classify(_ message: InboxMessage) async -> Set<SystemCategory>? {
    let engine: any ClassificationEngine = RuleClassifier()
    var input = ClassificationInput(
      sender: message.sender, address: message.address, subject: message.subject,
      preview: message.preview, mailingList: message.list?.isEmpty == false)
    var decision = engine.classify(input)
    if decision == .needsBody {
      guard let body = try? await cachedBody(message.id, readOnly: true)?.searchable else {
        return nil
      }
      input.body = body
      decision = engine.classify(input)
    }
    if case .assigned(let categories) = decision { return categories }
    return []
  }

  /// Applies the Categories a person chose for a message as one User Override.
  public func correct(_ row: Row, to categories: Set<SystemCategory>, in inbox: Inbox) async throws
  {
    try validate(row, in: inbox)
    guard let store = mailbox as? any CategoryStore else { throw MailboxFailure.unavailable }
    try await updateAssignments(in: store, since: timestamp()) {
      $0.messages[row.categoryKey, default: .init()].correct(to: categories)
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
