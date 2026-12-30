import Foundation
import MailDomain
@testable import MailEngine
import Testing

// A command can change the mailboxes during an activation, whose runtime then misses the change.
// The next one waits for the message being sent, but not for a slow mailbox. During a poll, the
// Outbox's own timer sends the message.
@Test(.hangLimit, arguments: [true, false], [true, false]) @MainActor
func aMailboxChangedDuringAnActivationAppears(added: Bool, polling: Bool) async throws {
  let vault = DeliveryFixture()
  let entry = try await vault.admit()
  vault.time = polling ? entry.sendAt - 20 : entry.sendAt
  let slow = Gmail(count: 1, profile: "personal"), other = Gmail(count: 1, profile: "personal")
  var mailboxes = added ? [slow] : [slow, other]
  var runtime: RefreshCoordinator?
  defer { runtime?.retire() }
  func misses() -> Bool {
    runtime?.matches(account: slow.scope.account, scopes: mailboxes.map(\.scope)) != true
  }
  let activation = ForegroundActivation(
    prepare: { _ in
      if misses() {
        runtime = RefreshCoordinator(
          outbox: vault.reopen(),
          workers: mailboxes.map { MailboxWorker(mailbox: $0, profile: "personal") },
          replacing: runtime, hold: { _ in false }, release: {}, route: { _ in nil },
          reconcile: { _ in })
      }
      return true
    }, runtime: { runtime }, observed: {})
  defer { activation.cancel() }

  let (submitted, submit) = AsyncStream.makeStream(of: Void.self)
  let (answered, answer) = AsyncStream.makeStream(of: Void.self)
  defer { answer.finish() }
  vault.duringSubmit = {
    submit.finish()
    for await _ in answered {}
  }
  if polling {
    activation.start(restoring: true)
    await activation.finish()
  }
  let (asking, ask) = AsyncStream.makeStream(of: Void.self)
  await slow.beforeLabels {
    ask.finish()
    try? await Task.sleep(for: .seconds(600))
  }
  activation.start(restoring: !polling)
  for await _ in asking {}
  vault.time = entry.sendAt
  for await _ in submitted {}

  if added {
    mailboxes.append(other)
  } else {
    // The vault withdraws the runtime of a removed mailbox at once.
    mailboxes.removeLast()
    runtime?.retire()
    runtime = nil
  }
  let outdated = runtime
  activation.restart(if: misses)
  activation.start(restoring: true)
  // Nothing may change before the answer.
  try await Task.sleep(for: .milliseconds(50))
  #expect(runtime === outdated)
  #expect(vault.checks == 0)

  answer.finish()
  try await waitUntil { runtime?.workers.map(\.scope) == mailboxes.map(\.scope) }
  if added { try await waitUntil { await other.labelReads >= 1 } }
  #expect(vault.submissions.count == 1)
}
