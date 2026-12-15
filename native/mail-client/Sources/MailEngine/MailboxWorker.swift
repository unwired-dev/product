import Foundation
import MailDomain

/// One worker per admitted connection. Windows hold subscriptions, never a queue.
public actor MailboxWorker {
  public struct Row: Sendable {
    fileprivate let window: UUID
    public let message: InboxMessage
  }

  public struct Snapshot: Sendable {
    public let revision: MailboxRevision
    public let rows: [Row]
    public let pending: Int
    public let cacheOnly: Bool
  }

  public struct Inbox: Sendable {
    fileprivate let id: UUID
    public let snapshots: AsyncStream<Snapshot>
  }

  public struct Undo: Sendable {
    fileprivate let id: UUID
    fileprivate let message: InboxMessage
  }

  public nonisolated let scope: MailboxScope
  let mailbox: any MailboxStore & GmailTransport
  private let owner: MailboxOwner
  private let now: @Sendable () -> Int64
  private var windows: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
  private var undoable: [UUID: UUID] = [:]
  private var visible = [InboxMessage]()
  private var latest = (revision: -1, cacheOnly: false, publication: 0)
  private let reads = ReadScheduler()

  public init(
    mailbox: some MailboxStore & GmailTransport, profile: String,
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.mailbox = mailbox
    scope = mailbox.scope
    owner = MailboxOwner(scope, profile: profile)
    self.now = now
  }

  public func open(profile: String) async throws -> Inbox {
    guard profile == owner.profile else { throw MailboxFailure.invalidated }
    let (document, state) = try await read(displayOnly: true)
    try Task.checkCancellation()
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
    windows[id] = continuation
    continuation.onTermination = { [weak self] _ in Task { await self?.close(id) } }
    publish(state, revision: document.revision, cacheOnly: document.cacheOnly)
    return Inbox(id: id, snapshots: stream)
  }

  public func close(_ inbox: Inbox) { close(inbox.id) }

  private func close(_ id: UUID) {
    windows.removeValue(forKey: id)?.finish()
    undoable[id] = nil
  }

  private func publish(_ state: InboxState, revision: MailboxRevision, cacheOnly: Bool) {
    guard revision.number >= latest.revision else { return }
    latest = (revision.number, cacheOnly, latest.publication + 1)
    visible = state.projected
    for (id, window) in windows {
      window.yield(Snapshot(
        revision: revision, rows: visible.map { Row(window: id, message: $0) },
        pending: state.pending?.count ?? 0, cacheOnly: cacheOnly))
    }
  }

  private func read(displayOnly: Bool = false) async throws -> (MailboxDocument, InboxState) {
    guard scope.profile == nil || scope.profile == owner.profile else { throw MailboxFailure.invalidated }
    for _ in 0...2 {
      let start = latest.publication
      let document = try await mailbox.read()
      guard document.revision.scope == scope else { throw MailboxFailure.invalidated }
      guard document.revision.number >= latest.revision else { throw MailboxFailure.conflict }
      // Availability can change without a commit. Recheck a read overtaken by reconnect.
      if start != latest.publication, document.revision.number == latest.revision,
        document.cacheOnly != latest.cacheOnly { continue }
      var state = try InboxState.decode(document.document, owner: owner)
      if state.pending?.contains(where: { $0.owner != owner }) == true {
        // Another device moved this connection. The new Profile can read the Inbox,
        // but never project, overwrite or send the previous Profile's pending actions.
        guard displayOnly, scope.profile == owner.profile else { throw MailboxFailure.invalidated }
        state.pending = nil
        return (MailboxDocument(revision: document.revision, document: nil, cacheOnly: true), state)
      }
      return (document, state)
    }
    throw MailboxFailure.conflict
  }

  private func commit(_ state: InboxState, over base: MailboxDocument) async throws {
    guard !base.cacheOnly, let text = base.document else { throw MailboxFailure.unavailable }
    let revision = try await mailbox.commit(
      document: state.encoded(over: text), expectedRevision: base.revision)
    guard revision.scope == scope else { throw MailboxFailure.invalidated }
    publish(state, revision: revision, cacheOnly: false)
  }

  // Reapply just this transition to the winning document. Never replay a provider call.
  private func update<Value>(_ change: (inout InboxState) throws -> Value) async throws -> Value {
    var conflicts = 0
    while true {
      do {
        var (base, state) = try await read()
        let result = try change(&state)
        try await commit(state, over: base)
        return result
      } catch MailboxFailure.conflict where conflicts < 2 { conflicts += 1 }
    }
  }

  func validate(_ row: Row, in inbox: Inbox) throws {
    guard row.window == inbox.id, windows[inbox.id] != nil,
      visible.contains(where: row.message.identifies)
    else { throw MailboxFailure.invalidated }
  }

  public func archive(_ row: Row, in inbox: Inbox) async throws -> Undo {
    try validate(row, in: inbox)
    let id = UUID()
    let undo = try await update { state in
      guard let message = state.projected.first(where: row.message.identifies)
      else {
        throw MailboxFailure.invalidated
      }
      try state.validate(message)
      state.pending = (state.pending ?? []) + [
        Pending(id: id, owner: owner, message: message, action: .init(.archive))
      ]
      return Undo(id: id, message: message)
    }
    if windows[inbox.id] != nil { undoable[inbox.id] = undo.id }
    return undo
  }

  public func undo(_ undo: Undo, in inbox: Inbox) async throws {
    guard undoable[inbox.id] == undo.id else { throw MailboxFailure.invalidated }
    undoable[inbox.id] = nil
    do {
      try await update { state in
        try state.validate(undo.message)
        state.pending = (state.pending ?? []) + [
          Pending(id: UUID(), owner: owner, message: undo.message, action: .init(.restore))
        ]
      }
    } catch {
      if windows[inbox.id] != nil, undoable[inbox.id] == nil { undoable[inbox.id] = undo.id }
      throw error
    }
  }

  /// Called by the connection after intake and on reconnect, including without a window.
  public func reconnect() async throws {
    try await ActionQueue.shared.drain(self)
  }

  func dispatch() async throws {
    while true {
      try Task.checkCancellation()
      let (base, state) = try await read()
      publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
      guard !base.cacheOnly, var head = state.pending?.first else { return }
      let target = GmailMessageID(scope: scope, id: head.message.id, threadId: head.message.threadId)
      let restore = head.action.kind == .restore
      var observed = state
      var labels = try await membership(.metadata(target), for: head.message)
      if labels.contains("INBOX") != restore {
        guard head.attempts.count < 5 else { throw MailboxFailure.unavailable }
        let attempt = Pending.Attempt(id: UUID(), at: now())
        try await update { current in
          guard current.pending?.first == head else { throw MailboxFailure.invalidated }
          current.pending?[0].attempts.append(attempt)
        }
        head.attempts.append(attempt)
        let (saved, prepared) = try await read()
        guard !saved.cacheOnly, prepared.pending?.first == head else {
          throw MailboxFailure.invalidated
        }
        observed = prepared
        labels = try await membership(restore ? .restore(target) : .archive(target), for: head.message)
        guard labels.contains("INBOX") == restore else { throw MailboxFailure.unavailable }
      }
      try await update { current in
        guard current.pending?.first == head else { throw MailboxFailure.invalidated }
        let cached = current.messages.first { $0.id == target.id }
        if !restore, let cached { current.preserveForUndo(cached) }
        current.pending?.removeFirst()
        // A winning page may already contain the restored message with newer labels.
        if restore, let cached,
          current.checkpoint.historyId != observed.checkpoint.historyId
            || cached != observed.messages.first(where: { $0.id == target.id })
        { return }
        current.messages.removeAll { $0.id == target.id }
        if restore {
          var row = cached ?? head.message
          row.labels = labels
          row.unread = labels.contains("UNREAD")
          current.messages.append(row)
        }
      }
    }
  }

  private func membership(_ request: GmailRequest, for message: InboxMessage) async throws -> [String] {
    struct Result: Decodable {
      let id, threadId: String
      let labelIds: [String]
    }
    let reply = try await mailbox.request(request)
    guard reply.status == 200,
      let result = try? JSONDecoder().decode(Result.self, from: Data(reply.body.utf8))
    else { throw MailboxFailure.unavailable }
    guard result.id == message.id, result.threadId == message.threadId else {
      throw MailboxFailure.invalidated
    }
    return result.labelIds
  }

  // The pilot provider supplies one complete, bounded Inbox page. A conflict
  // invalidates its read point, so fetch again instead of reviving archived rows.
  public func refresh(
    load: @escaping @Sendable (MailboxRevision) async throws -> MailboxDocument
  ) async throws {
    try await reads.refresh { try await self.refreshPage(load: load) }
  }

  private func refreshPage(
    load: @Sendable (MailboxRevision) async throws -> MailboxDocument
  ) async throws {
    for attempt in 0...2 {
      do {
        var (base, state) = try await read()
        guard !base.cacheOnly else { throw MailboxFailure.unavailable }
        let page = try await load(base.revision)
        guard page.revision == base.revision else { throw MailboxFailure.invalidated }
        let fetched = try InboxState.decode(page.document, owner: owner)
        guard state.messages.count <= 50, fetched.messages.count <= 50,
          fetched.pending?.isEmpty != false, !page.cacheOnly
        else {
          throw MailboxFailure.unavailable
        }
        // A refresh can observe Archive before its lost reply is reconciled.
        let listed = Set(fetched.messages.map(\.id))
        for row in state.messages where !listed.contains(row.id) {
          state.preserveForUndo(row)
        }
        state.messages = fetched.messages
        state.checkpoint = fetched.checkpoint
        for item in state.pending ?? [] { try state.validate(item.message) }
        try await commit(state, over: base)
        return
      } catch MailboxFailure.conflict where attempt < 2 { continue }
    }
  }
}

private actor ReadScheduler {
  private var current: Task<Void, Error>?

  func refresh(_ operation: @escaping @Sendable () async throws -> Void) async throws {
    if let current { return try await current.value }
    let task = Task { try await operation() }
    current = task
    defer { current = nil }
    try await task.value
  }
}
