import Synchronization

// A caller's continuation, answered once. A later answer, such as a system callback arriving
// twice or a session closing after its command finished, is ignored rather than resuming again,
// which would stop the app.
final class SingleReply<Value>: Sendable {
  private let continuation: Mutex<CheckedContinuation<Value, any Error>?>
  init(_ continuation: CheckedContinuation<Value, any Error>) {
    self.continuation = Mutex(continuation)
  }
  func resume(_ result: sending Result<Value, any Error>) {
    continuation.withLock { $0.take() }?.resume(with: result)
  }
}
