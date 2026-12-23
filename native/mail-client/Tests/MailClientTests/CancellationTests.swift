import Foundation
import MailDomain
import Synchronization
@testable import MailEngine
import Testing

// Holds work until the test opens it. Cancelling the work ends the wait too.
struct Gate {
  private let entries = AsyncStream.makeStream(of: Void.self)
  private let exits = AsyncStream.makeStream(of: Void.self)

  func hold() async throws {
    entries.continuation.yield()
    for await _ in exits.stream {}
    try Task.checkCancellation()
  }
  func entered() async { for await _ in entries.stream { return } }
  func open() { exits.continuation.finish() }
}

// Long enough for a new task to reach the line it waits in.
private func queueUp() async throws { try await Task.sleep(for: .milliseconds(50)) }

@Test(.timeLimit(.minutes(1))) func cancelledDrainLeavesWhileTheHeadIsSending() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  try await worker.organize(.star, try await worker.historyPage(0, in: inbox)[0], in: inbox)
  let write = Gate()
  defer { write.open() }
  await gmail.duringWrite { try? await write.hold() }
  let head = Task { try await worker.reconnect() }
  await write.entered()
  let queued = Task { try await worker.reconnect() }
  let last = Task { try await worker.reconnect() }
  try await queueUp()
  queued.cancel()
  await #expect(throws: CancellationError.self) { try await queued.value }
  #expect(await gmail.effects == 0)
  write.open()
  try await head.value
  try await last.value
  #expect(await gmail.effects == 1)
}

@Test(.timeLimit(.minutes(1))) func cancelledMetadataReadLeavesWhileEverySlotIsBusy() async throws {
  let reads = ReadScheduler()
  let slot = Gate()
  defer { slot.open() }
  let reply = GmailReply(status: 200, body: "")
  let busy = (0..<4).map { _ in
    Task {
      try await reads.metadata {
        try await slot.hold(); return reply
      }
    }
  }
  for _ in busy { await slot.entered() }
  let queued = Task {
    try await reads.metadata {
      Issue.record("A cancelled read ran"); return reply
    }
  }
  try await queueUp()
  queued.cancel()
  await #expect(throws: CancellationError.self) { try await queued.value }
  slot.open()
  for task in busy { _ = try await task.value }
  #expect(try await reads.metadata { reply }.status == 200)
}

@Test(.timeLimit(.minutes(1))) func waitLineKeepsItsOrderWhenACallerLeaves() async throws {
  let line = WaitLine()
  let head = Gate()
  defer { head.open() }
  let order = Mutex([Int]())
  // An immediate task takes its place in the line before the next one starts.
  let first = Task.immediate { try await line.run { try await head.hold() } }
  let waiting = (0..<4).map { index in
    Task.immediate { try await line.run { order.withLock { $0.append(index) } } }
  }
  waiting[1].cancel()
  await #expect(throws: CancellationError.self) { try await waiting[1].value }
  #expect(order.withLock { $0.isEmpty })
  head.open()
  try await first.value
  for index in [0, 2, 3] { try await waiting[index].value }
  #expect(order.withLock { $0 } == [0, 2, 3])
}

@Test(.timeLimit(.minutes(1))) func sharedWorkStopsWithItsLastCaller() async throws {
  let gate = Gate()
  defer { gate.open() }
  let work = SharedWork(Task { try await gate.hold() })
  #expect(work.join())
  let callers = (0..<2).map { _ in Task.immediate { try await work.value() } }
  callers[0].cancel()
  #expect(!work.task.isCancelled)
  callers[1].cancel()
  #expect(work.task.isCancelled && !work.join())
  for caller in callers {
    await #expect(throws: CancellationError.self) { try await caller.value }
  }
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func cancelledSynchronizationEndsBeforeTheNextOneRuns(backfill: Bool) async throws {
  let reads = ReadScheduler()
  let gate = Gate()
  defer { gate.open() }
  @Sendable func synchronize(_ work: @escaping @Sendable () async throws -> Void) async throws {
    if backfill {
      _ = try await reads.background("cancelled") {
        try await work(); return true
      }
    } else {
      try await reads.refresh { _ in try await work() }
    }
  }
  // Like a commit, this work finishes its step after it is cancelled.
  let caller = Task {
    try await synchronize {
      await withTaskCancellationShield { try? await gate.hold() }
      try Task.checkCancellation()
    }
  }
  await gate.entered()
  caller.cancel()
  let ran = Mutex(false)
  let next = Task { try await synchronize { ran.withLock { $0 = true } } }
  try await queueUp()
  #expect(!ran.withLock { $0 })
  gate.open()
  await #expect(throws: CancellationError.self) { try await caller.value }
  try await next.value
  #expect(ran.withLock { $0 })
}

@Test(.timeLimit(.minutes(1))) func cancelledSavedSearchThrowsOnItsLastMessage() async throws {
  let gmail = Gmail(count: 1)
  let worker = await gmail.worker()
  try await worker.refresh()
  let inbox = try await worker.open(profile: "personal")
  let body = Gate()
  defer { body.open() }
  await gmail.beforeBody { try await body.hold() }
  let search = Task {
    try await worker.saved(.inboxes, in: inbox, query: SavedQuery("invoice"), pins: [])
  }
  await body.entered()
  search.cancel()
  await #expect(throws: CancellationError.self) { try await search.value }
}

// An opened view's second pass needs a synchronization after the one it joined. That one stays
// joinable until its first caller resumes, which here resumes last.
@Test(.timeLimit(.minutes(1))) func aRefreshThatMustNotJoinRunsAfterAFinishedOne() async throws {
  let reads = ReadScheduler()
  let gate = Gate()
  defer { gate.open() }
  let runs = Mutex(0)
  let first = Task(priority: .background) {
    try await reads.refresh { _ in
      runs.withLock { $0 += 1 }
      try await gate.hold()
    }
  }
  await gate.entered()
  let opening = Task(priority: .high) {
    try await reads.refresh { _ in runs.withLock { $0 += 1 } }
    try await reads.refresh(joining: false) { _ in runs.withLock { $0 += 1 } }
  }
  try await queueUp()
  gate.open()
  try await opening.value
  try await first.value
  #expect(runs.withLock { $0 } == 2)
}
