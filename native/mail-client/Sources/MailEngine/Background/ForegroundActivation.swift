/// Opens the mailboxes of an app in the foreground, one activation at a time.
@MainActor public final class ForegroundActivation {
  private let prepare: @MainActor (_ restoring: Bool) async -> Bool
  private let runtime: @MainActor () -> RefreshCoordinator?
  private let observed: @MainActor () async -> Void
  private let finishSending: @MainActor () async -> Void
  private var running: Task<Void, Never>?

  /// `prepare` brings `runtime` up to date with the saved mailboxes, and returns whether there is
  /// one. `observed` runs after its mailboxes synchronized and are being watched.
  /// `finishSending` waits for the answers to the messages being sent.
  public init(
    prepare: @escaping @MainActor (_ restoring: Bool) async -> Bool,
    runtime: @escaping @MainActor () -> RefreshCoordinator?,
    observed: @escaping @MainActor () async -> Void,
    finishSending: @escaping @MainActor () async -> Void
  ) {
    self.prepare = prepare
    self.runtime = runtime
    self.observed = observed
    self.finishSending = finishSending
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
  /// `start` does nothing until it ends. Messages being sent get their answers first, until `limit`,
  /// after which the next Outbox takes over those still to come. A slow mailbox is not waited for.
  public func restart(
    within limit: Duration = .seconds(5), if misses: @escaping @MainActor () -> Bool
  ) {
    guard let running else { return }
    Task {
      await wait(atMost: limit, for: finishSending)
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
