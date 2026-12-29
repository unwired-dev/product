import Synchronization
import Testing

extension Trait where Self == TimeLimitTrait {
  /// Ends a test that hangs. All tests start together and share the machine, so each clock also
  /// counts the other tests: a limit must cover the whole run on a busy CI runner, up to 77 seconds
  /// so far. It stays below the app's own five-minute check, which could rescue a broken test.
  static var hangLimit: Self { .timeLimit(.minutes(4)) }
}

/// Waits until `condition` holds, and ends the test with an issue at the caller's line when it
/// does not within two minutes. Like `hangLimit`, that only catches a hang.
nonisolated(nonsending) func waitUntil(
  fileID: String = #fileID, filePath: String = #filePath, line: Int = #line,
  column: Int = #column, _ condition: () async throws -> Bool
) async throws {
  let limit = Duration.seconds(120), deadline = ContinuousClock.now + limit
  while try await !condition() {
    try #require(
      ContinuousClock.now < deadline, "Timed out after \(limit)",
      sourceLocation: SourceLocation(
        fileID: fileID, filePath: filePath, line: line, column: column))
    try await Task.sleep(for: .milliseconds(5))
  }
}

/// Waits until `task` ends. One that hangs ends the test with an issue, which awaiting its value
/// would not, and is then cancelled.
nonisolated(nonsending) func waitUntilEnd(
  of task: Task<Void, Never>?, fileID: String = #fileID, filePath: String = #filePath,
  line: Int = #line, column: Int = #column
) async throws {
  guard let task else { return }
  defer { task.cancel() }
  let ended = Mutex(false)
  Task {
    await task.value
    ended.withLock { $0 = true }
  }
  try await waitUntil(fileID: fileID, filePath: filePath, line: line, column: column) {
    ended.withLock(\.self)
  }
}
