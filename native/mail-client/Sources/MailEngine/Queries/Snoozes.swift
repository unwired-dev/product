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
  /// Milliseconds since 1970. Nil waits for a new message alone.
  let until: Double?
  let changedAt: Double
  var ended: Bool?

  var record: String {
    [connection.rawValue, epoch ?? "", profile, thread].joined(separator: "\n")
  }

  var valid: Bool {
    epoch?.isEmpty == false && !profile.isEmpty && !thread.isEmpty && !message.isEmpty
      && changedAt.isFinite && until?.isFinite != false
      && ended != false
  }

  func isActive(at time: Double) -> Bool {
    ended != true && until.map { $0 > time } != false
  }

  func belongs(to worker: MailboxWorker) -> Bool {
    connection == worker.scope.connection.id && profile == worker.owner.profile
      && (epoch == nil || epoch == worker.scope.connection.epoch)
  }

  /// A provider can date messages to the second, so one of the same moment can be new. Older mail
  /// that returns to the Inbox is not.
  func isAnswered(by other: InboxMessage) -> Bool {
    other.receivedAt > receivedAt
      || other.receivedAt == receivedAt && other.id != message
        && beside?.contains(other.id) != true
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

  /// Names the incarnation of a connection that was published after its Threads were snoozed.
  mutating func adopt(_ workers: [MailboxWorker]) {
    guard snoozes.contains(where: { $0.epoch == nil }) else { return }
    let saved = snoozes
    snoozes = []
    for var snooze in saved {
      if snooze.epoch == nil {
        snooze.epoch = workers.first(where: snooze.belongs)?.scope.connection.epoch
      }
      merge(snooze)
    }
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
    republish()
    if !first { snoozesChanged() }
    awaitDue()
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

  /// The Snoozes in force, by the Thread each one hides. Joining a Thread's parts can change its
  /// identity, so the message it was snoozed at finds it first.
  func snoozed(in state: InboxState) -> [String: ThreadSnooze] {
    guard !snoozes.value.isEmpty else { return [:] }
    let time = Double(now())
    let active = snoozes.value.filter { $0.isActive(at: time) && answered[$0.record] != $0 }
    guard !active.isEmpty else { return [:] }
    var listed = [String: [InboxMessage]](), threads = [String: String]()
    for message in state.projected {
      threads[message.id] = message.conversation
      listed[message.conversation, default: []].append(message)
    }
    var result = [String: ThreadSnooze]()
    for snooze in active {
      let thread = threads[snooze.message] ?? snooze.thread
      if listed[thread]?.contains(where: snooze.isAnswered) == true {
        answered[snooze.record] = snooze
        Task { await saveEnds() }
      } else if result[thread].map(snooze.replaces) != false {
        result[thread] = snooze
      }
    }
    return result
  }

  /// Saves what a new message ended, because that message can leave the Inbox before the next
  /// launch. Private Sync sends it later.
  private func saveEnds() async {
    guard let store = mailbox as? any SnoozeStore else { return }
    for _ in 0...2 {
      guard let stored = try? await store.snoozes(), let text = stored.document,
        var document = try? decode(Snoozes.self, text)
      else { return }
      var ends = false
      for (index, snooze) in document.snoozes.enumerated() where answered[snooze.record] == snooze {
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

  /// The newest Inbox message of a listed message's Thread, and the others of the same moment.
  func anchor(of message: InboxMessage) -> (message: InboxMessage, beside: [String]?) {
    let thread = published?.projected.filter { $0.conversation == message.conversation } ?? []
    guard let newest = thread.first else { return (message, nil) }
    let beside = thread.dropFirst().filter { $0.receivedAt == newest.receivedAt }.map(\.id)
    return (newest, beside.isEmpty ? nil : beside)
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
    let anchor = snooze == nil ? (row.message, nil) : await worker.anchor(of: row.message)
    // A Thread whose parts were joined is still snoozed under its earlier identity.
    let record = row.source.snooze?.thread ?? thread.thread
    try await edit { snoozes in
      let prior = snoozes.snoozes.first { $0.belongs(to: worker) && $0.thread == record }
      let time = (Date().timeIntervalSince1970 * 1000).rounded(.down)
      snoozes.merge(
        ThreadSnooze(
          connection: thread.scope.connection.id, epoch: thread.scope.connection.epoch,
          profile: profile, thread: record, message: anchor.0.id,
          receivedAt: anchor.0.receivedAt, beside: anchor.1, until: until,
          changedAt: max(time, (prior?.changedAt ?? 0) + 1), ended: snooze == nil ? true : nil))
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
      next.adopt(workers)
      change(&next)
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
    let local = try await edit { for snooze in answered { $0.merge(snooze) } }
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
    let merged = try await edit { for (_, snooze) in remote.values { $0.merge(snooze) } }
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
