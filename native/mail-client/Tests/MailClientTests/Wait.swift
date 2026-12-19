import Testing

/// Waits until `condition` holds, and ends the test with an issue at the caller's line when it
/// does not within `limit`.
nonisolated(nonsending) func waitUntil(
  _ limit: Duration = .seconds(30), fileID: String = #fileID, filePath: String = #filePath,
  line: Int = #line, column: Int = #column, _ condition: () async throws -> Bool
) async throws {
  let deadline = ContinuousClock.now + limit
  while try await !condition() {
    try #require(
      ContinuousClock.now < deadline, "Timed out after \(limit)",
      sourceLocation: SourceLocation(
        fileID: fileID, filePath: filePath, line: line, column: column))
    try await Task.sleep(for: .milliseconds(5))
  }
}
