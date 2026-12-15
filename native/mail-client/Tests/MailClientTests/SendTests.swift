import Foundation
import MailDomain
import MailEngine
import MailScenarios
@testable import PrivateInbox
import Testing

@Test(arguments: [true, false]) @MainActor
func gmailHandoffAcrossRestart(loseReply: Bool) throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let device = UUID()
  func reopen() -> SendTranscript {
    SendTranscript(
      directory: directory, device: device,
      scope: MailboxScope(account: "pilot", connection: "gmail", epoch: "1", generation: UUID().uuidString))
  }
  let first = reopen()
  let message = try PilotDelivery(
    device: device, scope: first.scope, profile: "personal", deadline: 10_000,
    recipient: "recipient@example.invalid", subject: "Plans", body: "See you on Friday.")
  try first.save(message)
  var expire: (@MainActor () -> Void)?
  let execution = DeliveryExecution(begin: { expire = $0; return 1 }, end: { _ in })
  execution.hold { _ in }
  defer { execution.release() }
  func replay(_ store: SendTranscript, now: Int64 = 10_000) throws -> PilotDelivery {
    try replaySend(store, profile: "personal", now: now, executionAllowed: { execution.held })
  }

  #expect(try replay(first, now: 9999) == message)
  first.afterClaim = { expire?() }
  #expect(try replay(first).state == .claimed)
  #expect(try first.submissions.isEmpty)
  let second = reopen()
  #expect(try second.read().state == .claimed)
  let contender = SendTranscript(directory: directory, device: UUID(), scope: second.scope)
  #expect(throws: MailboxFailure.conflict) { try contender.claim(message.id) }
  execution.hold { _ in }
  second.authorized = false
  #expect(try replay(second).state == .claimed)
  #expect(try second.submissions.isEmpty)
  second.authorized = true
  second.loseReply = loseReply
  var expected = message
  expected.state = loseReply ? .unknown : .sent
  #expect(try replay(second) == expected)

  let restarted = reopen()
  #expect(try restarted.read() == expected)
  #expect(try replay(restarted) == expected)
  var submitted = message
  submitted.state = .unknown
  #expect(try restarted.submissions == [submitted])
}
