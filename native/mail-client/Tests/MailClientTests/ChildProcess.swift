#if os(macOS)
  import Foundation

  // Do not call `waitUntilExit()` in these tests. It blocks its thread, and it can wait forever for
  // a child that already exited: Foundation keeps the address of every child launched on a thread,
  // so it can mistake a later child at the same address for one of them, and then waits for a
  // notification that another thread's run loop gets. A termination handler needs no run loop.
  extension Process {
    /// Starts the child and returns a stream that gives its exit status once. The stream keeps the
    /// status for a wait that starts after the exit. Cancelling the wait or releasing the stream
    /// ends the child.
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

    /// Starts the child, writes `input` to it, and returns its exit status and standard output.
    nonisolated(nonsending) func finish(
      input: Data? = nil
    ) async throws -> (status: Int32, output: Data) {
      let stdin = Pipe(), stdout = Pipe()
      let (chunks, chunk) = AsyncStream.makeStream(of: Data.self)
      stdout.fileHandleForReading.readabilityHandler = {
        let data = $0.availableData
        guard data.isEmpty else {
          chunk.yield(data)
          return
        }
        $0.readabilityHandler = nil
        chunk.finish()
      }
      standardOutput = stdout
      if input != nil { standardInput = stdin }
      let statuses = try start()
      if let input {
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
      }
      let output = await chunks.reduce(into: Data()) { $0.append($1) }
      for await status in statuses where !Task.isCancelled { return (status, output) }
      throw CancellationError()
    }
  }
#endif
