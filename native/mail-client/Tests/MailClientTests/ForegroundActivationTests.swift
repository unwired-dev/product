import Foundation
import MailDomain
@testable import MailEngine
import Testing

enum SendStart: CaseIterable { case activation, timer, replacement }

// A command can change the mailboxes during an activation, whose runtime then misses the change.
// The next one waits for the message being sent, but not for a slow mailbox. A poll starts no
// delivery, so there the Outbox's own timer sends, or a runtime that replaced the poll's. The
// provider's answer comes after the old Outbox lost its access, so only the next one can save it.
@Test(.hangLimit, arguments: [true, false], SendStart.allCases) @MainActor
func aMailboxChangedDuringAnActivationAppears(added: Bool, start: SendStart) async throws {
  let vault = DeliveryFixture()
  let session = syntheticSession()
  let slow = Gmail(count: 1, profile: "personal"), other = Gmail(count: 1, profile: "personal")
  var mailboxes = added ? [slow] : [slow, other]
  var runtime: RefreshCoordinator?
  defer { runtime?.retire() }
  func misses() -> Bool {
    runtime?.matches(account: slow.scope.account, scopes: mailboxes.map(\.scope)) != true
  }
  // Replacing the Outbox before the provider answers could offer Try Again for a sent message.
  var isSending = false
  func open() throws {
    #expect(!isSending)
    vault.interrupt = nil
    let kept = runtime?.workers ?? []
    runtime = RefreshCoordinator(
      outbox: try session.outbox { DraftRepository(vault) },
      workers: mailboxes.map { mailbox in
        kept.first { $0.scope == mailbox.scope }
          ?? MailboxWorker(mailbox: mailbox, profile: "personal")
      },
      replacing: runtime, hold: { _ in false }, release: {}, route: { _ in nil },
      reconcile: { _ in })
  }
  let (waiting, wait) = AsyncStream.makeStream(of: Void.self)
  let activation = ForegroundActivation(
    prepare: { _ in
      if misses() { #expect(throws: Never.self) { try open() } }
      return true
    }, runtime: { runtime }, observed: {},
    finishSending: {
      wait.finish()
      await session.finishSending()
      #expect(!isSending)
    })
  defer { activation.cancel() }

  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  defer { answer.finish() }
  vault.duringSubmit = {
    isSending = true
    submit.finish()
    for await _ in answered {}
    isSending = false
  }
  if start != .activation {
    activation.start(restoring: true)
    try await waitUntil { !activation.isRunning }
  }
  // Already due.
  _ = try await vault.admit()
  let (asking, ask) = AsyncStream.makeStream(of: Void.self)
  await slow.beforeLabels {
    ask.finish()
    try? await Task.sleep(for: .seconds(600))
  }
  activation.start(restoring: start == .activation)
  for await _ in asking {}
  switch start {
  case .activation: break
  case .timer: runtime?.outbox.schedule(at: 0)
  case .replacement:
    vault.isCurrent = false
    try open()
    vault.isCurrent = true
    runtime?.startDelivery()
  }
  for await _ in submitted {}

  vault.isCurrent = false
  vault.interrupt = { _ in true }
  if added {
    mailboxes.append(other)
  } else {
    // The vault withdraws the runtime of a removed mailbox at once.
    mailboxes.removeLast()
    runtime?.retire()
    runtime = nil
  }
  activation.restart(if: misses)
  activation.start(restoring: true)
  for await _ in waiting {}

  answer.finish()
  try await waitUntil { runtime?.workers.map(\.scope) == mailboxes.map(\.scope) }
  if added { try await waitUntil { await other.labelReads >= 1 } }
  // Nothing in Sent shows the message yet.
  try await waitUntil { try await runtime?.outbox.list(profile: "personal").isEmpty == true }
  #expect(vault.submissions.count == 1 && vault.checks == 0)
}

// A provider can keep its answer for longer than the other mailboxes may stay away.
@Test(.hangLimit) @MainActor func anUnansweredMessageHoldsNoMailboxBack() async throws {
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  defer { answer.finish() }
  var preparations = 0
  let activation = ForegroundActivation(
    prepare: { _ in
      preparations += 1
      if preparations == 1 { for await _ in answered {} }
      return false
    }, runtime: { nil }, observed: {},
    finishSending: { await Task { for await _ in answered {} }.value })
  activation.start(restoring: true)
  try await waitUntil { preparations == 1 }
  activation.restart(within: .milliseconds(20)) { true }
  try await waitUntil { preparations == 2 }
}

// Reading the session and publishing the mailboxes trap off the main actor, also after an `await`.
@Test(.hangLimit) func activationStaysOnTheMainActor() async {
  await confirmation { prepared in
    let activation = await ForegroundActivation(
      prepare: { _ in
        await Task.yield()
        #expect(pthread_main_np() != 0)
        prepared()
        return false
      }, runtime: { nil }, observed: {}, finishSending: {})
    await activation.start(restoring: true)
    await activation.finish()
  }
}
