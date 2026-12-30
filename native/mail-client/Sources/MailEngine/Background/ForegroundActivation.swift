/// Opens the mailboxes of an app in the foreground, one activation at a time.
@MainActor public final class ForegroundActivation {
  private let prepare: (_ restoring: Bool) async -> Bool
  private let runtime: () -> RefreshCoordinator?
  private let observed: () async -> Void
  private var running: Task<Void, Never>?
  // Kept apart from its runtime, which removing a mailbox withdraws while the Outbox still sends.
  private weak var outbox: OutboxProcessor?

  /// `prepare` brings `runtime` up to date with the saved mailboxes, and returns whether there is
  /// one. `observed` runs after its mailboxes synchronized and are being watched.
  public init(
    prepare: @escaping (_ restoring: Bool) async -> Bool,
    runtime: @escaping () -> RefreshCoordinator?, observed: @escaping () async -> Void
  ) {
    self.prepare = prepare
    self.runtime = runtime
    self.observed = observed
  }

  public var isRunning: Bool { running != nil }

  /// Does nothing during another activation.
  public func start(restoring: Bool) {
    guard running == nil else { return }
    running = Task {
      defer { if !Task.isCancelled { running = nil } }
      guard await prepare(restoring) else { return }
      while !Task.isCancelled, let current = runtime() {
        // Delivery waits for the settings pass. The mailboxes do not.
        let delivery = restoring || !current.active ? current.startDelivery() : nil
        outbox = current.outbox
        _ = await current.handleWake(.foreground)
        if !Task.isCancelled, current === runtime() {
          current.observe()
          await observed()
        }
        await delivery?.value
        // A mailbox's attempt can replace the runtime meanwhile. The next one starts here too.
        guard current !== runtime() else { return }
      }
    }
  }

  /// Replaces a running activation whose runtime `misses` a change of the mailboxes, because
  /// `start` does nothing until it ends. Messages being sent get their answers first, also those
  /// that the Outbox's own timer sends. A slow mailbox is not waited for.
  public func restart(if misses: @escaping () -> Bool) {
    guard let running else { return }
    Task {
      await (runtime()?.outbox ?? outbox)?.finishPass()
      // An activation that started meanwhile already reads the change.
      guard self.running == running || self.running == nil, misses() else { return }
      cancel()
      start(restoring: true)
    }
  }

  public func cancel() {
    running?.cancel()
    running = nil
  }

  public func finish() async { await running?.value }
}
