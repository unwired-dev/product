import Foundation
import MailDomain

// The vault generation expires on process restart. The connection epoch survives it.
struct MailboxOwner: Codable, Equatable, Sendable {
  let account, connection, profile: String
  let epoch: String?

  init(_ scope: MailboxScope, profile: String) {
    account = scope.account.id
    connection = scope.connection.id
    epoch = scope.connection.epoch
    self.profile = profile
  }
}

struct Pending: Codable, Equatable, Sendable {
  struct Change: Codable, Equatable {
    enum Kind: String, Codable { case archive, restore }
    let kind: Kind
    let add, remove: [String]

    init(_ kind: Kind) {
      self.kind = kind
      add = kind == .restore ? ["INBOX"] : []
      remove = kind == .archive ? ["INBOX"] : []
    }
  }

  struct Attempt: Codable, Equatable {
    let id: UUID
    let at: Int64
  }

  let id: UUID
  let owner: MailboxOwner
  var message: InboxMessage
  let action: Change
  var attempts: [Attempt] = []
}

// Only touch the Inbox and its pending changes. Preserve history, other views and
// freshness fields owned by the maintained mailbox-document.ts codec.
struct InboxState: Codable, Sendable {
  let version: Int
  var messages: [InboxMessage]
  var pending: [Pending]?
  var checkpoint: Checkpoint

  struct Checkpoint: Codable {
    let kind, historyId: String
  }

  static func decode(_ text: String?, owner: MailboxOwner) throws -> Self {
    guard let text, let state = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
      state.version == 1, state.checkpoint.kind == "current",
      state.checkpoint.historyId.wholeMatch(of: #/[0-9]+/#) != nil,
      Set(state.messages.map(\.id)).count == state.messages.count,
      state.messages.allSatisfy({ $0.labels.contains("INBOX") }),
      // Reject unsupported fields in the rows or queue instead of erasing them on write.
      let original = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      try NSDictionary(dictionary: state.fields()).isEqual(to: original.filter {
        ["messages", "pending", "version", "checkpoint"].contains($0.key)
      })
    else { throw MailboxFailure.unavailable }
    for item in state.pending ?? [] {
      guard item.owner.account == owner.account, item.owner.connection == owner.connection,
        item.owner.epoch == owner.epoch, item.action == Pending.Change(item.action.kind)
      else {
        throw MailboxFailure.invalidated
      }
      try state.validate(item.message)
    }
    return state
  }

  private func fields() throws -> [String: Any] {
    guard let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any]
    else { throw MailboxFailure.unavailable }
    return fields
  }

  func encoded(over text: String) throws -> String {
    guard var document = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    else { throw MailboxFailure.unavailable }
    document.merge(try fields()) { _, next in next }
    return String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
  }

  func validate(_ target: InboxMessage) throws {
    guard target.id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil,
      !target.threadId.isEmpty,
      !messages.contains(where: {
        $0.id == target.id && ($0.threadId != target.threadId || $0.receivedAt != target.receivedAt)
      })
    else { throw MailboxFailure.invalidated }
  }

  // The last Undo determines the visible row after Archive removes it from the cache.
  mutating func preserveForUndo(_ row: InboxMessage) {
    // Never rewrite the head while dispatch is validating it.
    if let undo = pending?.dropFirst().lastIndex(where: {
      $0.action.kind == .restore && $0.message.id == row.id
    }) {
      pending?[undo].message = row
    }
  }

  var projected: [InboxMessage] {
    var rows = messages
    for item in pending ?? [] {
      if item.action.kind == .archive {
        rows.removeAll { $0.id == item.message.id }
      } else if !rows.contains(where: { $0.id == item.message.id }) {
        rows.append(messages.first { $0.id == item.message.id } ?? item.message)
      }
    }
    return rows.sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }
  }
}

// Across reconnects and even overlapping handles, only one task may reconcile,
// prepare and send a connection's head. Intake and page reads never wait here.
actor ActionQueue {
  static let shared = ActionQueue()
  private var waiting: [[String]: [CheckedContinuation<Void, Never>]] = [:]

  func drain(_ worker: MailboxWorker) async throws {
    let key = [worker.scope.account.id, worker.scope.connection.id]
    if waiting[key] != nil {
      await withCheckedContinuation { waiting[key]?.append($0) }
    } else {
      waiting[key] = []
    }
    defer {
      if waiting[key]?.isEmpty == true { waiting[key] = nil }
      else { waiting[key]?.removeFirst().resume() }
    }
    try await worker.dispatch()
  }
}
