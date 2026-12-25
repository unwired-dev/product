import Foundation
import MailDomain

// One installation, including Welcome and every window. Withdrawal never queues behind a flush.
@MainActor public final class ReportingPolicy {
  private let vault: any ReportingOperations
  private var running: Int?
  private var retry: (generation: Int, after: Date)?

  public init(_ vault: any ReportingOperations) { self.vault = vault }

  public func state() throws -> ReportingState { try vault.state() }

  /// Keeps a fixed code while reporting is on. The next activation sends it.
  public func record(_ error: any Error) {
    if let failure = ReportedFailure(error) { vault.record(failure) }
  }

  public func setEnabled(_ enabled: Bool, observed: ReportingState) throws {
    if enabled {
      let current = try state()
      guard current.generation == observed.generation, !current.enabled,
        !current.deletion.outstanding
      else { throw SyncFailure.changed }
      try vault.consent(true, generation: current.generation, renew: current.deletion == .complete)
    } else {
      try vault.consent(false, generation: observed.generation, renew: false)
    }
    retry = nil
  }

  /// Turns reporting off and records the request, which `flush` sends, also after a restart.
  public func requestDeletion(observed: ReportingState) throws {
    // An unreadable choice still turns off, but keeps no request.
    let current = try? state()
    // Another window can delete and turn reporting on again, for a new installation, meanwhile.
    if let current, current.generation != observed.generation { throw SyncFailure.changed }
    if current?.deletion.outstanding != true { try vault.beginDeletion() }
  }

  public func flush() async throws {
    let current = try state()
    let generation = current.generation
    guard running != generation else { return }
    running = generation
    defer { if running == generation { running = nil } }
    if current.deletion.outstanding {
      try await vault.delete(generation: generation)
      return
    }
    guard current.enabled, current.deletion == .idle,
      try vault.collect(generation: generation, limit: 32)
    else { return }
    if let retry, retry.generation == generation, retry.after > Date() { return }
    do {
      try await vault.enable(generation: generation)
      while running == generation {
        try Task.checkCancellation()
        let batch = try await vault.capture(generation: generation)
        if let delay = batch.retry {
          retry = (generation, Date().addingTimeInterval(delay > 0 ? Double(delay) / 1000 : 30))
          break
        }
        retry = nil
        if !batch.more { break }
      }
    } catch {
      if running == generation { retry = (generation, Date().addingTimeInterval(30)) }
      throw error
    }
  }
}
