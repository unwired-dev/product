#if os(macOS)
  import Foundation

  // Do not call `waitUntilExit()` in these tests. It blocks its thread, and it can wait forever for
  // a child that already exited: Foundation keeps the address of every child launched on a thread,
  // so it can mistake a later child at the same address for one of them, and then waits for a
  // notification that another thread's run loop gets. A termination handler needs no run loop.
  extension Process {
    /// Starts the child and returns a stream that gives its exit status once. The stream keeps the
    /// status for a wait that starts after the exit. Cancelling the wait or releasing the stream
    /// asks the child to stop with SIGTERM and does not wait for it.
    func start() throws -> AsyncStream<Int32> {
      let (statuses, status) = AsyncStream.makeStream(of: Int32.self)
      terminationHandler = {
        status.yield($0.terminationStatus)
        status.finish()
      }
      try run()
      // Only after `run()`: Foundation raises an exception for a child that never started.
      status.onTermination = { if case .cancelled = $0 { self.terminate() } }
      return statuses
    }

    /// Runs the child with `input` as its standard input, and returns its exit status and standard
    /// output. Files carry both: a pipe can block the writer, kill this process with SIGPIPE when
    /// the child exits early, or stay open in a grandchild.
    nonisolated(nonsending) func finish(
      input: Data = Data()
    ) async throws -> (status: Int32, output: Data) {
      try Task.checkCancellation()
      let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: folder) }
      let stdin = folder.appending(path: "stdin"), stdout = folder.appending(path: "stdout")
      try input.write(to: stdin)
      try Data().write(to: stdout)
      standardInput = try FileHandle(forReadingFrom: stdin)
      standardOutput = try FileHandle(forWritingTo: stdout)
      for await status in try start() where !Task.isCancelled {
        return (status, try Data(contentsOf: stdout))
      }
      throw CancellationError()
    }
  }
#endif
