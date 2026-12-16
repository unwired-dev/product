import Foundation
import MailContent
import MailDomain

// One account lifetime, independent of windows. The repository owns the only
// writable document. A pass holds snapshots, never a queue to flush back.
@MainActor public final class OutboxProcessor {
  private let repository: DraftRepository
  private let vault: any DeliveryOperations
  private let now: () -> Double
  private var running: Task<Void, Never>?
  private var wake: Task<Void, Never>?
  private var nextWake: Double?
  private var retryAt = [String: Double]()
  private var needsPass = false
  private var active = false
  private var generation = 0
  private var answers = [String: (entry: OutboxEntry, answer: DeliveryAnswer)]()

  init(_ repository: DraftRepository, delivery: any DeliveryOperations,
    now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 })
  {
    self.repository = repository
    vault = delivery
    self.now = now
  }

  public func list(profile: String) async throws -> [OutboxEntry] {
    try await repository.read().document.entries.filter {
      try vault.profile($0.draft.connection) == profile
    }
  }

  // The composer supplies its acknowledged Save. A competing edit must
  // refuse Send even when storage retries this transaction on a newer file.
  public func admit(_ revision: DraftRevision, profile: String) async throws -> OutboxEntry {
    let draft = revision.draft
    guard revision.source == repository.source, revision.matchesEdit,
      try vault.profile(draft.connection) == profile,
      let mailbox = try vault.gmail(draft.connection), mailbox.address == draft.from
    else { throw DraftFailure.stale }
    guard mailbox.access != .authorizationRequired else { throw DeliveryFailure.authorization }
    for asset in draft.assets {
      guard asset.state == .complete, let digest = asset.digest,
        try await vault.bytes(id: asset.id, digest: digest).count == asset.size
      else { throw DraftFailure.missingAsset }
    }
    let at = now().rounded(.down)
    let message = try await freezeGmail(draft, at: Date(timeIntervalSince1970: at / 1000))
    let entry = OutboxEntry(id: draft.id, draft: draft, message: message, sendAt: at + 10_000,
      epoch: mailbox.epoch, state: .waiting)
    do {
      _ = try await repository.update { document in
        guard try vault.gmail(draft.connection) == mailbox, try vault.profile(draft.connection) == profile,
          let index = document.drafts.firstIndex(of: draft), try !document.hasDelivery(draft.id)
        else { throw DraftFailure.stale }
        document.drafts.remove(at: index)
        try document.replace(nil, with: entry)
      }
    } catch {
      // A replacement may be durable even if its acknowledgement was lost.
      guard let entries = try? await repository.read().document.entries,
        entries.contains(where: { entry.matches($0) }) else { throw error }
    }
    retryAt[entry.id] = nil
    schedule(at: entry.sendAt)
    return entry
  }

  public func undo(_ entry: OutboxEntry, profile: String, acknowledgingUnknown: Bool = false) async throws -> Draft {
    var attempted: Draft?
    do {
      _ = try await repository.update { document in
        attempted = nil
        guard try vault.profile(entry.draft.connection) == profile, entry.state != .sending,
          entry.state != .unknown || acknowledgingUnknown else { throw DraftFailure.stale }
        try document.replace(entry, with: nil)
        var restored = entry.draft
        // After the Undo window a sync may already have retired this ID,
        // even while the deletion still looks unconfirmed on this device.
        let retiring = entry.state != .waiting && document.synced.contains { $0.id == entry.id }
        if retiring || entry.claim != nil || document.drafts.contains(where: { $0.id == restored.id }) {
          restored.id = UUID().uuidString.lowercased()
        }
        document.drafts.append(restored)
        attempted = restored
      }
    } catch {
      guard let restored = attempted, let document = try? await repository.read().document,
        (try? vault.profile(restored.connection)) == profile,
        (try? document.hasDelivery(entry.id)) == false, document.drafts.contains(restored)
      else { throw error }
    }
    guard let restored = attempted else { throw DraftFailure.stale }
    retryAt[entry.id] = nil
    repository.scheduleSync()
    return restored
  }

  // An activation, mailbox-ready signal or explicit check joins the same pass.
  // Expiry fences even a pause/resume during a claim, disk write or token refresh.
  public func resume() async {
    active = true
    retryAt.removeAll()
    needsPass = true
    await processDue()
  }

  func processDue() async {
    if let running { return await running.value }
    let task = Task {
      defer { running = nil }
      while active {
        needsPass = false
        await pass(generation)
        if !needsPass { break }
      }
    }
    running = task
    await task.value
  }

  public func pause() {
    active = false
    generation += 1
    wake?.cancel()
    wake = nil
    nextWake = nil
  }

  private func schedule(at date: Double) {
    guard active, date < (nextWake ?? .infinity) else { return }
    wake?.cancel()
    nextWake = date
    let delay = max(0, min(date - now(), 30_000))
    wake = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
      guard let self else { return }
      // A deadline can expire while a different message awaits Gmail. A
      // coalesced resume alone would miss the newly due entry in that pass.
      if let running { await running.value }
      guard active, !Task.isCancelled else { return }
      nextWake = nil
      await processDue()
    }
  }

  private func retry(_ id: String) {
    let date = now() + 30_000
    retryAt[id] = date
    schedule(at: date)
  }

  private func pass(_ start: Int) async {
    wake?.cancel()
    wake = nil
    nextWake = nil
    let permitted: @MainActor () -> Bool = { [self] in active && generation == start }
    do {
      let entries = try await repository.read().document.entries
      guard permitted() else { return }
      let ids = Set(entries.map(\.id))
      retryAt = retryAt.filter { ids.contains($0.key) }
      // A write can commit and lose its acknowledgement. Once queued again,
      // the entry follows its normal deadline instead of replaying the answer.
      answers = answers.filter { _, value in
        entries.contains { ($0.state == .sending || $0.state == .unknown) && $0.matches(value.entry) }
      }
      for entry in entries {
        guard permitted() else { return }
        // A timer services only its due work. It must not bypass another
        // message's backoff or repeat a completed, inconclusive Sent check.
        if let date = retryAt[entry.id], date > now() {
          schedule(at: date)
          continue
        }
        retryAt[entry.id] = nil
        do {
          if let known = answers[entry.id] {
            try await record(known.answer, for: known.entry, permitted: permitted)
          } else if (entry.state == .waiting || entry.state == .queued) && now() < entry.sendAt {
            schedule(at: entry.sendAt)
          } else if entry.state == .sending || entry.state == .unknown {
            try await reconcile(entry, permitted: permitted)
          } else if entry.state != .failed {
            try await deliver(entry, permitted: permitted)
          }
        } catch {
          if permitted() { retry(entry.id) }
        }
      }
    } catch { schedule(at: now() + 30_000) }
  }

  private func transition(_ entry: OutboxEntry, to next: OutboxEntry) async throws {
    _ = try await repository.update { try $0.replace(entry, with: next) }
  }

  private func verified(_ entry: OutboxEntry) async throws -> DeliveryMailbox {
    func current() throws -> DeliveryMailbox {
      guard let mailbox = try vault.gmail(entry.draft.connection), mailbox.address == entry.draft.from,
        entry.epoch == nil || mailbox.epoch == entry.epoch else { throw DeliveryFailure.mailbox }
      guard mailbox.access != .authorizationRequired else { throw DeliveryFailure.authorization }
      return mailbox
    }
    var mailbox = try current()
    if mailbox.access != .verified {
      try await vault.verify(mailbox)
      mailbox = try current()
    }
    guard mailbox.access == .verified else { throw DeliveryFailure.offline }
    return mailbox
  }

  private func deliver(_ initial: OutboxEntry, permitted: @escaping @MainActor () -> Bool) async throws {
    var entry = initial
    if entry.state == .waiting {
      entry = initial.moving(to: .queued)
      try await transition(initial, to: entry)
      repository.scheduleSync()
    }
    guard permitted() else { return }
    let mailbox: DeliveryMailbox
    do { mailbox = try await verified(entry) }
    catch let failure as DeliveryFailure where failure == .authorization || failure == .mailbox {
      return try await transition(entry, to: entry.moving(to: .failed, failure))
    }
    guard permitted() else { return }
    if entry.claim != .held {
      if entry.claim == nil {
        var requested = entry
        requested.claim = .requested
        try await transition(entry, to: requested)
        entry = requested
      }
      guard permitted(), try vault.gmail(mailbox.connection) == mailbox else { throw DraftFailure.stale }
      guard try await vault.claim(entry.id, from: mailbox) else {
        return try await transition(entry, to: entry.moving(to: .failed, .claimed))
      }
      var held = entry
      held.claim = .held
      try await transition(entry, to: held)
      entry = held
    }
    guard permitted(), try vault.gmail(mailbox.connection) == mailbox else { throw DraftFailure.stale }
    let sending = entry.moving(to: .sending)
    try await transition(entry, to: sending)
    let result: Submission
    if permitted(), (try? vault.gmail(mailbox.connection)) == mailbox {
      result = await vault.submit(entry.message, from: mailbox) { [vault] in
        permitted() && (try? vault.gmail(mailbox.connection)) == mailbox
      }
    } else { result = .unavailable }
    let answer = DeliveryAnswer(result)
    try await record(answer, for: sending, permitted: permitted)
  }

  private func reconcile(_ entry: OutboxEntry, permitted: @MainActor () -> Bool) async throws {
    let unknown = entry.moving(to: .unknown)
    if entry.state == .sending { try await transition(entry, to: unknown) }
    guard permitted() else { return }
    let mailbox = try await verified(entry)
    guard permitted() else { return }
    if let id = try await DeliveryReconciler(vault: vault).find(unknown, from: mailbox, permitted: permitted) {
      try await record(.sent(id), for: unknown, permitted: permitted)
    } else if permitted() {
      // An inconclusive lookup consumes checks that joined it. Only a
      // subsequent activation or Check Again can make it eligible again.
      retryAt[entry.id] = .infinity
    }
  }

  // Keep the live answer through write failure. Even a competing conservative
  // conversion to unknown cannot erase it. A new process has no such proof.
  private func record(_ answer: DeliveryAnswer, for entry: OutboxEntry, permitted: @MainActor () -> Bool) async throws {
    answers[entry.id] = (entry, answer)
    let (_, recorded) = try await repository.update { document in
      guard let current = try document.entries.first(where: { $0.matches(entry) }),
        current.state == .sending || current.state == .unknown else { return false }
      switch answer {
      case .sent(let message):
        try document.replace(current, with: nil, receipt: SentReceipt(id: entry.id, message: message, sentAt: now()))
      case .failed(let reason): try document.replace(current, with: current.moving(to: .failed, reason))
      case .queued(let reason): try document.replace(current, with: current.moving(to: .queued, reason))
      case .unknown: try document.replace(current, with: current.moving(to: .unknown))
      }
      return true
    }
    answers[entry.id] = nil
    guard recorded else { return }
    if case .queued = answer, permitted() { retry(entry.id) }
    if case .unknown = answer, permitted() {
      try await reconcile(entry.moving(to: .unknown), permitted: permitted)
    }
  }
}
