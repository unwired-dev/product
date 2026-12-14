import MailDomain

// Single-message pilot slice. The mailbox worker will supply the durable commit.
package struct ArchiveQueue: Codable {
  package struct Intent: Codable, Equatable {
    package let action: InboxChange
    package var at: Int64?
  }

  package let target: ArchiveTarget
  package private(set) var stored = true
  package private(set) var pending: [Intent] = []
  package private(set) var revision = 0

  package init(target: ArchiveTarget) {
    self.target = target
  }

  package var visible: Bool {
    guard let last = pending.last else { return stored }
    return last.action == .restore
  }

  package mutating func submit(
    _ change: InboxChange?, clock: some MailClock, provider: inout some ArchiveProvider,
    commit: (ArchiveQueue) throws -> Void
  ) throws {
    if let change {
      pending.append(Intent(action: change))
      try save(commit)
    }
    while let head = pending.first {
      let desired = head.action == .restore
      // An interrupted request may already have taken effect.
      if try head.at == nil || provider.contains(target) != desired {
        pending[0].at = clock.milliseconds
        try save(commit)
        do {
          try provider.apply(head.action, to: target)
        } catch ArchiveFailure.unavailable {
          return
        }
      }
      stored = desired
      pending.removeFirst()
      try save(commit)
    }
  }

  private mutating func save(_ commit: (ArchiveQueue) throws -> Void) throws {
    revision += 1
    try commit(self)
  }
}
