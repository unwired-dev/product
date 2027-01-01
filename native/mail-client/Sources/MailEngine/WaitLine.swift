import Foundation
import Synchronization

/// Runs at most `slots` operations at once and admits the others in arrival order.
/// A caller cancelled while it waits leaves the line at once; the others keep their order.
final class WaitLine: Sendable {
  private struct State {
    var free: Int
    var waiting = [(id: UUID, caller: CheckedContinuation<Void, any Error>)]()
  }
  private let state: Mutex<State>

  /// How many callers wait for a slot.
  var waiting: Int { state.withLock { $0.waiting.count } }

  init(slots: Int = 1) { state = Mutex(State(free: slots)) }

  nonisolated(nonsending) func run<Value>(_ operation: () async throws -> Value) async throws
    -> Value
  {
    try await enter()
    defer { leave() }
    // Cancellation can arrive after this caller received its slot.
    try Task.checkCancellation()
    return try await operation()
  }

  private nonisolated(nonsending) func enter() async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { caller in
        let admission: Result<Void, any Error>? = state.withLock { state in
          // The handler below may already have run and found nobody to remove.
          if Task.isCancelled { return .failure(CancellationError()) }
          if state.free > 0 {
            state.free -= 1
            return .success(())
          }
          state.waiting.append((id, caller))
          return nil
        }
        if let admission { caller.resume(with: admission) }
      }
    } onCancel: {
      let caller = state.withLock { state in
        state.waiting.firstIndex { $0.id == id }.map { state.waiting.remove(at: $0).caller }
      }
      caller?.resume(throwing: CancellationError())
    }
  }

  private func leave() {
    let next = state.withLock { state in
      if state.waiting.isEmpty {
        state.free += 1
        return nil as CheckedContinuation<Void, any Error>?
      }
      return state.waiting.removeFirst().caller
    }
    next?.resume()
  }
}

/// Work that several callers await. Cancelling the last of them cancels the work.
final class SharedWork<Value: Sendable>: Sendable {
  let task: Task<Value, any Error>
  // The caller that starts the work is the first one. At zero nobody can join.
  private let callers = Mutex(1)

  init(_ task: Task<Value, any Error>) { self.task = task }

  /// Adds a caller, which then awaits `value()`. Returns false once the work was abandoned.
  func join() -> Bool {
    callers.withLock { callers in
      if callers > 0 { callers += 1 }
      return callers > 0
    }
  }

  nonisolated(nonsending) func value() async throws -> Value {
    try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      let abandoned = callers.withLock { callers in
        callers -= 1
        return callers == 0
      }
      if abandoned { task.cancel() }
    }
  }
}
