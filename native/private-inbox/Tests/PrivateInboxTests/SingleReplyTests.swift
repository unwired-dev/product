import Testing

@testable import PrivateInbox

struct SingleReplyTests {
  // A system callback that arrives twice, or a failure after a success, answers the caller once.
  @Test func aSecondAnswerIsIgnored() async throws {
    let value = try await withCheckedThrowingContinuation { continuation in
      let reply = SingleReply<String>(continuation)
      reply.resume(.success("first"))
      reply.resume(.success("second"))
      reply.resume(.failure(CancellationError()))
    }
    #expect(value == "first")
  }
}
