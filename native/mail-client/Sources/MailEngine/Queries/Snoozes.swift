import Foundation
import MailDomain

/// The latest Snooze of one Thread, or its end. The same JSON is saved on the device and sealed in
/// the Thread's own Private Sync record. Ended ones are kept, so that no device that was offline
/// brings one back.
struct ThreadSnooze: Codable, Equatable, Sendable {
  let connection: MailboxScope.Connection.ID
  let thread: String
  /// The Thread's newest Inbox message when it was snoozed. A later one ends the Snooze.
  let message, receivedAt: String
  /// Milliseconds since 1970. Nil waits for a new message alone.
  let until: Double?
  let changedAt: Double
  var ended: Bool?

  var record: String { connection.rawValue + "\n" + thread }

  var valid: Bool {
    !thread.isEmpty && !message.isEmpty && changedAt.isFinite && until?.isFinite != false
      && ended != false
  }

  func isActive(at time: Double) -> Bool {
    ended != true && until.map { $0 > time } != false
  }

  /// The later change wins. A new message ends a Snooze without a time of its own, so that it ends
  /// only that Snooze and not a later one from another device.
  func replaces(_ other: Self) -> Bool {
    func order(_ snooze: Self) -> (Double, Int, Double, String) {
      (
        snooze.changedAt, snooze.ended == true ? 1 : 0, snooze.until ?? .infinity, snooze.message
      )
    }
    return order(self) > order(other)
  }
}

struct Snoozes: Codable, Equatable {
  var snoozes = [ThreadSnooze]()

  mutating func merge(_ snooze: ThreadSnooze) {
    guard let index = snoozes.firstIndex(where: { $0.record == snooze.record }) else {
      snoozes.append(snooze)
      return
    }
    if snooze.replaces(snoozes[index]) { snoozes[index] = snooze }
  }
}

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
    let own = document.snoozes.filter { $0.connection == scope.connection.id }
    let changed = own != snoozes.value
    snoozes = (stored.revision, own)
    guard changed else { return }
    republish()
    awaitDue()
  }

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
        await awaitDue()
      }
    }
  }

  /// The Snoozes in force, by the Thread each one hides. Joining a Thread's parts can change its
  /// identity, so the message it was snoozed at finds it first.
  func snoozed(in state: InboxState) -> [String: ThreadSnooze] {
    guard !snoozes.value.isEmpty else { return [:] }
    let time = Double(now())
    let active = snoozes.value.filter { $0.isActive(at: time) && answered[$0.record] != $0 }
    guard !active.isEmpty else { return [:] }
    var newest = [String: InboxMessage](), threads = [String: String]()
    // Newest first.
    for message in state.projected {
      threads[message.id] = message.conversation
      if newest[message.conversation] == nil { newest[message.conversation] = message }
    }
    var result = [String: ThreadSnooze]()
    for snooze in active {
      let thread = threads[snooze.message] ?? snooze.thread
      if let last = newest[thread], last.id != snooze.message, last.receivedAt > snooze.receivedAt {
        answered[snooze.record] = snooze
      } else if result[thread].map(snooze.replaces) != false {
        result[thread] = snooze
      }
    }
    return result
  }

  /// The Inbox without the Threads that are snoozed.
  func inbox(_ state: InboxState) -> [InboxMessage] {
    let snoozed = snoozed(in: state)
    return snoozed.isEmpty
      ? state.projected : state.projected.filter { snoozed[$0.conversation] == nil }
  }

  /// What a new message ended, for the record.
  func answeredSnoozes() -> [ThreadSnooze] {
    if let published { _ = snoozed(in: published) }
    return answered.values.map {
      var snooze = $0
      snooze.ended = true
      return snooze
    }
  }

  /// The newest Inbox message of a listed message's Thread.
  func newest(beside message: InboxMessage) -> InboxMessage {
    published?.projected.first { $0.conversation == message.conversation } ?? message
  }
}

extension MailCollections {
  /// Hides the Thread from the Inbox, or brings it back with nil.
  public func snooze(_ row: MailboxProjection.Row, _ snooze: Snooze?) async throws {
    guard let worker = workers.first(where: { $0.scope == row.id.thread.scope }) else {
      throw SyncFailure.rejected
    }
    switch snooze {
    case .until(let date):
      try await change(row, to: worker.newest(beside: row.message), until: date)
    case .reply: try await change(row, to: worker.newest(beside: row.message), until: nil)
    case nil: try await change(row, to: row.message, until: nil, ended: true)
    }
  }

  private func change(
    _ row: MailboxProjection.Row, to message: InboxMessage, until: Date?, ended: Bool = false
  ) async throws {
    let thread = row.id.thread
    guard workers.contains(where: { $0.scope == thread.scope }), thread.profile == profile else {
      throw SyncFailure.rejected
    }
    // A Thread whose parts were joined is still snoozed under its earlier identity.
    let record = row.source.snooze?.thread ?? thread.thread
    try await edit { snoozes in
      let prior = snoozes.snoozes.first {
        $0.connection == thread.scope.connection.id && $0.thread == record
      }
      let time = (Date().timeIntervalSince1970 * 1000).rounded(.down)
      snoozes.merge(
        ThreadSnooze(
          connection: thread.scope.connection.id, thread: record, message: message.id,
          receivedAt: message.receivedAt,
          until: until.map { ($0.timeIntervalSince1970 * 1000).rounded(.down) },
          changedAt: max(time, (prior?.changedAt ?? 0) + 1), ended: ended ? true : nil))
    }
  }

  /// Saves a change and hands the document to the mailboxes, which list themselves again.
  @discardableResult
  private func edit(_ change: (inout Snoozes) -> Void) async throws -> Snoozes {
    await writes.acquire()
    defer { writes.release() }
    try Task.checkCancellation()
    var stored = try await vault.open(.snoozes)
    let saved = try stored.document.map { try decode(Snoozes.self, $0) } ?? Snoozes()
    var next = saved
    change(&next)
    if next != saved {
      let document = try encoded(next)
      stored = (
        try await vault.save(.snoozes, document: document, expected: stored.revision), document
      )
    }
    for worker in workers { await worker.adopt(snoozes: stored) }
    return next
  }

  /// Each Thread has its own record, so changes to different Threads never conflict.
  package func synchronizeSnoozes() async throws {
    var answered = [ThreadSnooze]()
    for worker in workers { answered += await worker.answeredSnoozes() }
    let known = Set(workers.map(\.scope.connection.id))
    let local = try await edit { for snooze in answered { $0.merge(snooze) } }
    let pull = try await vault.pull(
      .snoozes, known: local.snoozes.filter { known.contains($0.connection) }.map(\.record))
    var remote = [String: (row: CollectionRecord, snooze: ThreadSnooze)]()
    var skipped = Set(pull.unreadable)
    for row in pull.records {
      guard row.version > 0, row.version < Int.max, let text = row.content,
        let snooze = try? decode(ThreadSnooze.self, text), snooze.valid, snooze.record == row.id
      else { skipped.insert(row.id); continue }
      if known.contains(snooze.connection) { remote[row.id] = (row, snooze) }
    }
    let merged = try await edit { for (_, snooze) in remote.values { $0.merge(snooze) } }
    var conflict = false
    for snooze in merged.snoozes
    where known.contains(snooze.connection) && !skipped.contains(snooze.record) {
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
