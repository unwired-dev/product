import Foundation
import MailContent
import MailDomain
import Observation

/// What SMTP cannot carry a message from or to, so that the mail server would never get it.
package enum UncarriedAddress: Error, Equatable {
  case sender
  case recipients(Set<String>)
}

/// Storage did not say whether the Outbox has the message. If it does, the message is sent on time.
package struct UnconfirmedSend: Error { package let entry: OutboxEntry }

/// Storage did not say whether it deleted these, or returned one of them to Drafts as `restored`.
package struct UnconfirmedSave: Error {
  let deleted: [Draft]
  /// Every message that storage held before a deletion.
  var known = Set<Draft.ID>()
  package var restored: Draft?
  package var removed: Set<Draft.ID> { Set(deleted.map(\.id)) }

  func isSaved(in document: DraftDocument) throws -> Bool {
    let removed = removed
    guard try !removed.contains(where: document.hasDelivery) else { return false }
    if let restored { return document.drafts.contains(restored) }
    // Another window can have returned one to Drafts under a new ID, so it was not deleted.
    return try !document.messages.contains { left in
      removed.contains(left.id)
        || !known.contains(left.id) && deleted.contains { $0.sameText(as: left) }
    }
  }
}

// One account lifetime, independent of windows. The repository owns the only
// writable document. A pass holds snapshots, never a queue to flush back.
@MainActor public final class OutboxProcessor {
  /// Resolve the account's active worker so a saved Sent view updates before the receipt.
  public var activeMailbox: (MailboxScope) -> MailboxWorker? = { _ in nil }
  private static var filing = Set<String>()
  // Keep a second account lifetime from replacing a prepared Outlook
  // draft between the native upload and the durable handoff.
  private static var preparing = Set<String>()
  public let repository: DraftRepository
  let vault: any DeliveryOperations
  /// False once the account, its mailboxes or their Profiles changed.
  public var isCurrent: Bool { vault.isCurrent }
  let now: () -> Double
  /// The requests of this app process. A replacement shares them, so that it neither repeats one
  /// whose answer is still to come nor misses that answer.
  @Observable @MainActor final class LiveRequests {
    @ObservationIgnored var confirming = Set<[String]>()
    @ObservationIgnored var confirmedMessages = Set<[String]>()
    /// The response that each meeting is getting, with the revision that it answers.
    @ObservationIgnored var responding = [
      [String]: (sequence: Int, choice: InvitationChoice, task: Task<InvitationStatus, any Error>)
    ]()
    @ObservationIgnored var sendRefusals = [Draft.ID: (draft: Draft, reason: any Error)]()
    /// The attempts of each message that someone undid, and whether storage is known to have that.
    @ObservationIgnored var undone = [Draft.ID: [String: Bool]]()
    /// The messages being handed to their provider, each until its answer is saved or held.
    @ObservationIgnored var submitting = [UUID: OutboxEntry]()
    /// The answers that are not saved yet.
    @ObservationIgnored var answers = [
      Draft.ID: (entry: OutboxEntry, answer: DeliveryAnswer, at: Double)
    ]()
    /// The latest Outbox, the only one that can still save an answer after a mailbox change.
    @ObservationIgnored weak var latest: OutboxProcessor?
    var undoRefused = Set<Draft.ID>()
    var unconfirmed = Set<Draft.ID>()
    var checking = Set<Draft.ID>()
    @ObservationIgnored var handled = Set<Draft.ID>()
    /// The messages whose delivery began or that were found sent. Any other that left the Outbox
    /// was taken back, also when its receipt is no longer kept.
    @ObservationIgnored var delivering = Set<Draft.ID>()
    /// The messages under check whose receipt was saved, also when it cannot be read back.
    @ObservationIgnored var receipted = Set<Draft.ID>()
    @ObservationIgnored var spoken = [[String]: (text: [String], acted: Bool)]()
    /// Whose meeting each answered message was about, or nil for one that is gone.
    @ObservationIgnored var organizers = [[String]: String?]()
    @ObservationIgnored var readingOrganizers = [[String]: SharedWork<String?>]()
  }
  private(set) var live = LiveRequests()
  /// The account's refused messages, which outlive this Outbox.
  var refusals: RefusedMail?
  /// Whether a sign-in since then answered this message's refusal. It still waits for a retry.
  package func signedIn(since entry: OutboxEntry) -> Bool { refusals?.answered(entry) == true }
  /// The requests that storage refused to take back, while they still wait. Every window shows them.
  package var undoRefused: Set<Draft.ID> {
    get { live.undoRefused }
    set { if newValue != live.undoRefused { live.undoRefused = newValue } }
  }
  /// The requests that Sent did not confirm when the person last checked.
  package var unconfirmed: Set<Draft.ID> {
    get { live.unconfirmed }
    set { if newValue != live.unconfirmed { live.unconfirmed = newValue } }
  }
  /// The messages that Check Again looks for now.
  package var checking: Set<Draft.ID> { live.checking }
  /// The requests that the person took back or found in Sent. The window where they did so says it.
  package var handled: Set<Draft.ID> { live.handled }
  private var running: Task<Void, Never>?
  private var wake: Task<Void, Never>?
  private var nextWake: Double?
  private var retryAt = [Draft.ID: Double]()
  private var needsPass = false
  private var active = false
  private var generation = 0
  /// A message that Try Again replaced. A Sent lookup that was already running can still find it.
  /// Held until that pass ends or, once the lookup finds it, until the new attempt is withdrawn.
  struct Replaced {
    let original: OutboxEntry
    var attempt: OutboxEntry?
    var sent: (message: String?, at: Double)?
  }
  /// Keyed by the Try Again, because a new attempt can keep its original's Draft ID.
  private(set) var replaced = [UUID: Replaced]()
  /// The Drafts that Try Again returned and Send refused on the Mac, and why. Any window that opens
  /// one says so.
  package var sendRefusals: [Draft.ID: (draft: Draft, reason: any Error)] {
    get { live.sendRefusals }
    set { live.sendRefusals = newValue }
  }
  private var retries = 0
  /// Try Again takes a message out for a moment before its new attempt joins the Outbox.
  package var retrying: Bool { retries > 0 }
  /// Told when Try Again fails. No commit reports it to a window that waited for it.
  var retryRefused: (() -> Void)?
  /// Told when storage did not say whether it holds a sent message, which may have to be delivered.
  var sendUnconfirmed: (() -> Void)?

  init(
    _ repository: DraftRepository, delivery: any DeliveryOperations,
    now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }
  ) {
    self.repository = repository
    vault = delivery
    self.now = now
  }

  /// Takes over the answers that `previous` cannot save because its access ended, also those still to
  /// come and those that withdraw a Try Again. Each applies only to the exact message it answered.
  func keepAnswers(of previous: OutboxProcessor) {
    guard vault.accountID == previous.vault.accountID else { return }
    live = previous.live
    live.latest = self
    replaced = previous.replaced.filter { $0.value.attempt != nil && $0.value.sent != nil }
  }

  // Resolve each sender once for the Profile's saved Drafts, without attempting delivery.
  package func draftWarnings(_ drafts: [Draft], senders: [Draft.Sender] = []) -> Set<Draft.ID> {
    let connections = Set(drafts.map(\.connection))
    var verified = [MailboxScope.Connection.ID: String]()
    for connection in connections {
      if let mailbox = try? vault.sender(connection), mailbox.access == .verified {
        verified[connection] = mailbox.address
      }
    }
    return Set(
      drafts.compactMap { draft in
        let failed = draft.assets.contains { $0.state == .failed }
        let primary = verified[draft.connection]
        let sender = Draft.Sender(connection: draft.connection, address: draft.from)
        return draft.conflict == true || failed || repository.syncWarnings.contains(draft.id)
          || primary == nil || (primary != draft.from && !senders.contains(sender))
          ? draft.id : nil
      })
  }

  public func list(profile: String) async throws -> [OutboxEntry] {
    let entries = try await repository.read().document.entries
    let owned = try repository.connections(of: entries.map(\.draft), ownedBy: profile)
    return entries.filter {
      owned.contains($0.draft.connection)
        && ($0.unsubscribe == nil
          || ($0.unsubscribe?.profile == profile && $0.unsubscribe?.account == vault.accountID))
    }
  }

  package func aliases(in scope: MailboxScope) async throws -> (
    current: [Draft.Sender], known: [Draft.Sender]
  ) {
    let id = scope.connection.id
    guard vault.accountID == scope.account.id, let mailbox = try vault.sender(id),
      mailbox.generation == scope.generation, mailbox.epoch == scope.connection.epoch,
      mailbox.access == .verified, try vault.profile(id) == scope.profile
    else { throw DraftFailure.stale }
    // The list can wait until the time Gmail named. Each send checks its own address.
    try await activeMailbox(scope)?.checkGmailLimit()
    let addresses = try await vault.aliases(mailbox)
    let known = (try? await vault.rememberAliases(addresses, for: mailbox)) ?? addresses
    guard try vault.sender(id) == mailbox, try vault.profile(id) == scope.profile else {
      throw DraftFailure.stale
    }
    func sender(_ address: String) -> Draft.Sender { .init(connection: id, address: address) }
    return (addresses.map(sender), known.map(sender))
  }

  // The transport and its credentials stay with the original connection.
  // An alias must still belong to that connection when the delay expires.
  private func allows(_ address: String, on mailbox: DeliveryMailbox) async throws -> Bool {
    if address == mailbox.address { return true }
    guard mailbox.access == .verified else { throw DeliveryFailure.offline }
    let aliases: [String]
    do { aliases = try await vault.aliases(mailbox) } catch MailboxFailure.authorizationRequired {
      throw DeliveryFailure.authorization
    }
    return try vault.sender(mailbox.connection) == mailbox
      && aliases.contains { $0.lowercased() == address.lowercased() }
  }

  /// The addresses that keep an IMAP mailbox from sending this Draft, or nil if SMTP carries them.
  private func uncarried(_ draft: Draft, from address: String) -> UncarriedAddress? {
    guard let smtp = vault as? any SMTPDelivery else { return nil }
    guard smtp.carries(address) else { return .sender }
    let refused = (draft.to + draft.cc + draft.bcc).map(\.address).filter { !smtp.carries($0) }
    return refused.isEmpty ? nil : .recipients(Set(refused))
  }

  package func uncarried(_ entry: OutboxEntry) -> UncarriedAddress? {
    // Once the mailbox is removed, the missing Message-ID still tells a Gmail message apart.
    guard provider(entry).map({ $0 == .imap }) ?? (entry.messageId != nil) else { return nil }
    return uncarried(entry.draft, from: entry.mailboxAddress ?? entry.draft.from)
  }

  // The composer supplies its acknowledged Save. A competing edit must
  // refuse Send even when storage retries this transaction on a newer file.
  public func admit(_ revision: DraftRevision, profile: String) async throws -> OutboxEntry {
    try await admit(revision, profile: profile, retrying: nil)
  }

  private func admit(_ revision: DraftRevision, profile: String, retrying key: UUID?) async throws
    -> OutboxEntry
  {
    let draft = revision.draft
    guard revision.source == repository.source, revision.matchesEdit,
      try vault.profile(draft.connection) == profile,
      let mailbox = try vault.sender(draft.connection)
    else { throw DraftFailure.stale }
    guard mailbox.access != .authorizationRequired else { throw DeliveryFailure.authorization }
    if mailbox.provider == .imap, let uncarried = uncarried(draft, from: mailbox.address) {
      throw uncarried
    }
    guard try await allows(draft.from, on: mailbox) else { throw DraftFailure.stale }
    try await requireKnownSent(mailbox)
    for asset in draft.assets {
      guard asset.state == .complete, let digest = asset.digest,
        try await vault.bytes(id: asset.id, digest: digest).count == asset.size
      else { throw DraftFailure.missingAsset }
    }
    let at = now().rounded(.down)
    let message = try await freezeMessage(
      draft, at: Date(timeIntervalSince1970: at / 1000), provider: mailbox.provider)
    let entry = OutboxEntry(
      id: draft.id, draft: draft, message: message, sendAt: at + 10_000,
      epoch: mailbox.epoch, mailboxAddress: mailbox.address, state: .waiting)
    if mailbox.provider == .imap { _ = try entry.envelope() }
    var attempted = false
    do {
      _ = try await repository.update { document in
        attempted = false
        guard try vault.sender(draft.connection) == mailbox,
          try vault.profile(draft.connection) == profile,
          let index = document.drafts.firstIndex(of: draft), try !document.hasDelivery(draft.id)
        else { throw DraftFailure.stale }
        document.drafts.remove(at: index)
        try document.replace(nil, with: entry)
        attempted = true
      }
    } catch {
      // The write may have committed even if the acknowledgement was lost. Then it is sent on time,
      // also when storage cannot be read now.
      guard attempted else { throw error }
      admitted(entry, retrying: key)
      // The app can close during this read. The next read that succeeds settles the background time.
      repository.unacknowledged = true
      sendUnconfirmed?()
      guard let entries = try? await repository.read().document.entries else {
        throw UnconfirmedSend(entry: entry)
      }
      guard entries.contains(where: { entry.matches($0) }) else { throw error }
      return entry
    }
    admitted(entry, retrying: key)
    return entry
  }

  private func admitted(_ entry: OutboxEntry, retrying key: UUID?) {
    retryAt[entry.id] = nil
    sendRefusals[entry.id] = nil
    // It was a Draft again, so what undid its earlier attempts was saved.
    live.undone[entry.id] = live.undone[entry.id]?.mapValues { _ in true }
    schedule(at: entry.sendAt)
    guard let key else { return }
    replaced[key]?.attempt = entry
    if replaced[key]?.sent != nil { schedule(at: now()) }
    if running == nil { releaseUnconfirmed() }
  }

  public func undo(_ entry: OutboxEntry, profile: String, acknowledgingUnknown: Bool = false)
    async throws -> Draft
  {
    guard entry.editable else { throw DraftFailure.stale }
    var attempted: Draft?
    do {
      _ = try await repository.update { document in
        attempted = nil
        guard try vault.profile(entry.draft.connection) == profile, entry.state != .sending,
          entry.state != .filing,
          entry.state != .unknown || acknowledgingUnknown, !isAccepted(entry)
        else { throw DraftFailure.stale }
        try document.replace(entry, with: nil)
        var restored = entry.draft
        // After the Undo window a sync may already have retired this ID,
        // even while the deletion still looks unconfirmed on this device.
        let retiring = entry.state != .waiting && document.synced.contains { $0.id == entry.id }
        if retiring || entry.claim != nil
          || document.drafts.contains(where: { $0.id == restored.id })
        {
          restored.id = .unique()
        }
        document.drafts.append(restored)
        attempted = restored
        if live.undone[entry.id]?[entry.attempt] == nil {
          live.undone[entry.id, default: [:]][entry.attempt] = false
        }
      }
    } catch {
      guard let restored = attempted, (try? vault.profile(restored.connection)) == profile
      else { throw error }
      // The Outbox had it, so what storage said of its Send before is settled.
      sendRefusals[entry.id] = nil
      let save = UnconfirmedSave(deleted: [entry.draft], restored: restored)
      guard let document = try? await repository.read().document else { throw save }
      guard (try? save.isSaved(in: document)) == true else { throw error }
    }
    guard let restored = attempted else { throw DraftFailure.stale }
    retryAt[entry.id] = nil
    sendRefusals[entry.id] = nil
    live.undone[entry.id, default: [:]][entry.attempt] = true
    repository.scheduleSync()
    if entry.messageId != nil { schedule(at: now()) }
    return restored
  }

  /// The provider that a message's mailbox sends through, or nil once the mailbox is gone.
  package func provider(_ entry: OutboxEntry) -> DeliveryProvider? {
    (try? vault.sender(entry.draft.connection))?.provider
  }

  /// Try Again. Returns the message to Drafts, as Edit does, then admits that Draft through
  /// Send's checks as a new attempt. A refused Send leaves the Draft and says why.
  package func retry(_ entry: OutboxEntry, profile: String, acknowledgingUnknown: Bool = false)
    async throws -> (draft: Draft, entry: Result<OutboxEntry, any Error>)
  {
    // The device that claimed a message may have sent it, and a known send must never repeat.
    guard [.failed, .unknown].contains(entry.state), entry.problem != .claimed,
      !isAccepted(entry),
      // Another window may have retried it already. That attempt keeps its link to the original.
      !replaced.values.contains(where: { $0.original.matches(entry) })
    else { throw DraftFailure.unavailable }
    retries += 1
    defer { retries -= 1 }
    let key = UUID()
    replaced[key] = Replaced(original: entry)
    let draft: Draft
    do {
      draft = try await undo(entry, profile: profile, acknowledgingUnknown: acknowledgingUnknown)
    } catch {
      replaced[key] = nil
      defer { retryRefused?() }
      guard let save = error as? UnconfirmedSave, let restored = save.restored else { throw error }
      // If storage did return the message, it waits in Drafts and was not sent again.
      #if os(macOS)
        sendRefusals[restored.id] = (restored, DraftFailure.unavailable)
      #endif
      return (restored, .failure(save))
    }
    do {
      // An edit made since the message returned no longer matches, so it is not sent.
      let saved = try await repository.list(profile: profile).first { $0.draft == draft }
      guard let saved else { throw DraftFailure.stale }
      return (draft, .success(try await admit(saved, profile: profile, retrying: key)))
    } catch {
      // An attempt that storage may hold stays, so that finding the original withdraws it.
      if replaced[key]?.attempt == nil { replaced[key] = nil }
      var reason = error
      // A missing mailbox is refused first, which must not hide the recipients to correct.
      if !(error is UncarriedAddress || error is UnconfirmedSend), entry.state == .failed,
        let known = uncarried(entry), known != .sender
      {
        reason = known
      }
      #if os(macOS)
        // Before any window lists the Draft again. One whose Send is unconfirmed is listed only if
        // that Send was not saved.
        sendRefusals[draft.id] = (
          draft, reason is UnconfirmedSend ? DraftFailure.unavailable : reason
        )
      #endif
      retryRefused?()
      return (draft, .failure(reason))
    }
  }

  /// Why Try Again did not send the message, or nil if it did. The reason stays unconfirmed while
  /// storage cannot be read. So does one of a Send of which storage has neither this attempt nor
  /// its Draft, because another window can have sent the same Draft meanwhile, and one of a message
  /// that did not return to Drafts.
  package func outcome(of reason: any Error) async -> (any Error)? {
    if let save = reason as? UnconfirmedSave {
      return await confirms(save) ? DraftFailure.unavailable : save
    }
    guard let send = reason as? UnconfirmedSend, let document = await repository.settled()
    else { return reason }
    if document.drafts.contains(send.entry.draft) { return DraftFailure.unavailable }
    return (try? document.entries.contains { send.entry.matches($0) }) == true ? nil : send
  }

  /// Whether storage proves to have what it did not confirm.
  package func confirms(_ save: UnconfirmedSave) async -> Bool {
    guard let document = await repository.settled(),
      (try? save.isSaved(in: document)) == true
    else { return false }
    for id in save.removed { retryAt[id] = nil }
    repository.scheduleSync()
    schedule(at: now())
    return true
  }

  /// Whether someone undid this attempt, also if its Draft was sent again since. Without a reply to
  /// that Undo, storage shows whether it was saved.
  package func undid(_ attempt: OutboxEntry) async -> Bool {
    guard let saved = live.undone[attempt.id]?[attempt.attempt] else { return false }
    if saved { return true }
    guard let document = await repository.settled() else { return false }
    return (try? document.entries.contains { attempt.matches($0) }) == false
      && (try? document.sent.contains { $0.id == attempt.id }) == false
  }

  /// Whether the Draft is still as Send refused it, and no composer has said why or has it open.
  package func refuses(_ draft: Draft) async -> Bool {
    let document = await repository.settled()
    return sendRefusals[draft.id]?.draft == draft && !repository.isOpen(draft.id)
      && document?.drafts.contains(draft) != false
  }

  /// Delete. Removes a message that was not sent, or may not have been, and keeps no Draft.
  package func delete(_ entry: OutboxEntry, profile: String, acknowledgingUnknown: Bool = false)
    async throws
  {
    guard entry.editable,
      entry.state == .failed || (entry.state == .unknown && acknowledgingUnknown)
    else { throw DraftFailure.unavailable }
    try await repository.delete { document in
      guard try vault.profile(entry.draft.connection) == profile, !isAccepted(entry)
      else { throw DraftFailure.stale }
      try document.replace(entry, with: nil)
      return [entry.id]
    }
    retryAt[entry.id] = nil
    if entry.messageId != nil { schedule(at: now()) }
  }

  // An activation, mailbox-ready signal or explicit check joins the same pass.
  // Expiry fences even a pause/resume during a claim, disk write or token refresh.
  public func resume() async { await resume(coalescing: false) }

  /// `deferred` says nothing about the message: Sent could not be read, or the answer not saved.
  package enum SentCheck { case confirmed, inconclusive, deferred }

  /// Check Again. Looks in Sent for one message whose delivery is unknown. A paused Outbox stays
  /// paused, and others keep their deadlines.
  package func check(_ entry: OutboxEntry) async -> SentCheck {
    // This check answers for itself, whatever the last one found.
    unconfirmed.remove(entry.id)
    guard active, entry.state == .unknown else { return .deferred }
    live.checking.insert(entry.id)
    live.handled.insert(entry.id)
    defer {
      live.checking.remove(entry.id)
      live.receipted.remove(entry.id)
    }
    retryAt[entry.id] = nil
    needsPass = true
    await processDue()
    if live.receipted.contains(entry.id) { return .confirmed }
    if (try? await repository.read().document.sent.contains { $0.id == entry.id }) == true {
      return .confirmed
    }
    live.handled.remove(entry.id)
    guard retryAt[entry.id] == .infinity else { return .deferred }
    // Another window can check again as soon as this one ends, so the answer is saved first.
    unconfirmed.insert(entry.id)
    return .inconclusive
  }

  func resume(coalescing: Bool) async {
    if coalescing, active, let running { return await running.value }
    active = true
    retryAt.removeAll()
    needsPass = true
    await processDue()
  }

  /// Every pass that starts after Try Again reads an Outbox without the original, so between
  /// passes no lookup can still find it.
  private func releaseUnconfirmed() {
    replaced = replaced.filter { $0.value.attempt == nil || $0.value.sent != nil }
  }

  func processDue() async {
    if let running { return await running.value }
    let task = Task {
      defer {
        running = nil
        releaseUnconfirmed()
      }
      while active {
        releaseUnconfirmed()
        needsPass = false
        await pass(generation)
        if !needsPass { break }
      }
    }
    running = task
    await task.value
  }

  /// Waits for the answers to the messages being sent, without starting a pass.
  func finishPass() async { await running?.value }

  public func pause() {
    active = false
    generation += 1
    wake?.cancel()
    wake = nil
    nextWake = nil
  }

  func schedule(at date: Double) {
    guard active, date < (nextWake ?? .infinity) else { return }
    wake?.cancel()
    nextWake = date
    let delay = max(0, min(date - now(), 30_000))
    wake = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
      guard let self else { return }
      // A deadline can expire while a different message awaits its provider. A
      // coalesced resume alone would miss the newly due entry in that pass.
      if let running { await running.value }
      guard active, !Task.isCancelled else { return }
      nextWake = nil
      await processDue()
    }
  }

  private func retry(_ id: Draft.ID) {
    let date = now() + 30_000
    retryAt[id] = date
    schedule(at: date)
  }

  /// The latest pass delivered nothing because the store could not be read.
  private(set) var readFailed = false

  private func pass(_ start: Int) async {
    wake?.cancel()
    wake = nil
    nextWake = nil
    let permitted: @MainActor () -> Bool = { [self] in active && generation == start }
    do {
      readFailed = true
      // Only an attempt admitted before this read is certain to appear in it, and only a message
      // answered before it is certain to appear as sending.
      let confirmed = replaced.filter { $0.value.sent != nil && $0.value.attempt != nil }
      let answered = Set(live.answers.keys)
      let document = try await repository.read().document
      readFailed = false
      let entries = try document.entries
      guard permitted() else { return }
      let abandoned = try document.abandoned
      let ids = Set(entries.map(\.id) + abandoned.map(\.id))
      retryAt = retryAt.filter { ids.contains($0.key) }
      // A write can commit and lose its acknowledgement. Once queued again,
      // the entry follows its normal deadline instead of replaying the answer.
      live.answers = live.answers.filter { id, value in
        !answered.contains(id)
          || entries.contains {
            ($0.state == .sending || $0.state == .unknown
              || ($0.state == .filing && value.entry.state == .filing)) && $0.matches(value.entry)
          }
      }
      // The new attempt may be gone, or its receipt saved without an acknowledgement.
      for (id, value) in confirmed
      where !entries.contains(where: {
        $0.state == .waiting && value.attempt?.matches($0) == true
      }) {
        replaced[id] = nil
      }
      for entry in entries {
        guard permitted() else { return }
        // The Outbox that this one replaced still waits for the answer, and then starts a pass here.
        if entry.state == .sending, live.submitting.values.contains(where: { $0.matches(entry) }) {
          continue
        }
        let original = replaced.first { $0.value.attempt?.matches(entry) == true }
        let sent = original?.value.sent
        // A timer services only its due work. It must not bypass another
        // message's backoff or repeat a completed, inconclusive Sent check.
        if sent == nil, let date = retryAt[entry.id], date > now() {
          schedule(at: date)
          continue
        }
        retryAt[entry.id] = nil
        do {
          if let original, let sent, entry.state == .waiting {
            // The message that this attempt repeats was sent after all.
            live.delivering.insert(entry.id)
            _ = try await repository.update {
              try $0.replace(
                entry, with: nil,
                receipt: SentReceipt(id: entry.id, message: sent.message, sentAt: sent.at))
            }
            replaced[original.key] = nil
            repository.scheduleSync()
          } else if let at = entry.unsubscribe?.sentAt {
            try await completeRequest(entry, at: at)
          } else if let known = live.answers[entry.id] {
            try await record(known.answer, for: known.entry, permitted: permitted)
          } else if (entry.state == .waiting || entry.state == .queued) && now() < entry.sendAt {
            schedule(at: entry.sendAt)
          } else if entry.state == .sending || entry.state == .unknown {
            try await reconcile(entry, permitted: permitted)
          } else if entry.state == .filing {
            try await file(entry, permitted: permitted)
          } else if entry.state != .failed {
            try await deliver(entry, permitted: permitted)
          }
        } catch {
          if permitted() { retry(entry.id) }
        }
      }
      if permitted(),
        !abandoned.isEmpty
          || entries.contains(where: {
            $0.message.size > FrozenMessage.graphMessageLimit && $0.messageId != nil
          })
      {
        try await cleanPrepared(permitted: permitted)
      }
    } catch { schedule(at: now() + 30_000) }
  }

  private func transition(_ entry: OutboxEntry, to next: OutboxEntry) async throws {
    _ = try await repository.update { try $0.replace(entry, with: next) }
  }

  private func verified(_ entry: OutboxEntry) async throws -> DeliveryMailbox {
    if let request = entry.unsubscribe {
      guard request.account == vault.accountID,
        try vault.assignment(entry.draft.connection) == request.profile
      else {
        throw DeliveryFailure.mailbox
      }
    }
    guard let provider = try vault.sender(entry.draft.connection)?.provider,
      entry.invitation == nil || provider == .imap,
      (provider == .gmail) == (entry.messageId == nil)
    else { throw DeliveryFailure.mailbox }
    let expected = entry.state == .queued ? (entry.mailboxAddress ?? entry.draft.from) : nil
    let mailbox = try await verified(
      entry.draft.connection, address: expected, epoch: entry.epoch, provider: provider)
    if mailbox.address != entry.draft.from {
      guard entry.editable, entry.epoch == mailbox.epoch,
        entry.message.segments.first?.text?.hasPrefix("From: " + entry.draft.from + "\r\n") == true
      else { throw DeliveryFailure.mailbox }
      if entry.state == .queued, !(try await allows(entry.draft.from, on: mailbox)) {
        throw DeliveryFailure.mailbox
      }
    }
    return mailbox
  }

  private func verified(
    _ connection: MailboxScope.Connection.ID, address: String? = nil, epoch: String?,
    provider: DeliveryProvider
  ) async throws -> DeliveryMailbox {
    func current() throws -> DeliveryMailbox {
      guard let mailbox = try vault.sender(connection),
        address == nil || mailbox.address == address, mailbox.provider == provider,
        epoch == nil || mailbox.epoch == epoch
      else { throw DeliveryFailure.mailbox }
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

  func confirmedAt(_ entry: OutboxEntry) -> Double? {
    if let held = entry.unsubscribe?.sentAt { return held }
    guard let known = live.answers[entry.id], known.entry.matches(entry), case .sent = known.answer
    else { return nil }
    return known.at
  }

  /// Whether the provider is known to have this message while the stored row still waits for
  /// that answer. Returning or deleting it then could send it twice or lose its receipt.
  private func isAccepted(_ entry: OutboxEntry) -> Bool {
    guard let known = live.answers[entry.id], known.entry.matches(entry) else { return false }
    return switch known.answer {
    case .accepted, .sent: true
    case .failed, .queued, .unknown: false
    }
  }

  private func knownSent(_ entry: OutboxEntry) -> Bool {
    entry.unsubscribe?.retries?.contains { id in
      if case .sent = live.answers[id]?.answer { return true }
      return false
    } == true
  }

  private func deliver(_ initial: OutboxEntry, permitted: @escaping @MainActor () -> Bool)
    async throws
  {
    guard !knownSent(initial) else { throw DraftFailure.busy }
    var entry = initial
    if entry.state == .waiting {
      live.delivering.insert(entry.id)
      entry = initial.moving(to: .queued)
      try await transition(initial, to: entry)
      repository.scheduleSync()
    }
    guard permitted() else { return }
    // Before the mailbox is verified, because being offline must not make this message wait.
    guard provider(entry) != .imap || uncarried(entry) == nil else {
      return try await transition(entry, to: entry.moving(to: .failed, .refused))
    }
    let mailbox: DeliveryMailbox
    do { mailbox = try await verified(entry) } catch let failure as DeliveryFailure
      where failure == .authorization || failure == .mailbox
    {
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
      guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
        throw DraftFailure.stale
      }
      guard try await vault.claim(entry.id, from: mailbox) else {
        return try await transition(entry, to: entry.moving(to: .failed, .claimed))
      }
      var held = entry
      held.claim = .held
      try await transition(entry, to: held)
      entry = held
    }
    guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
      throw DraftFailure.stale
    }
    if mailbox.provider == .microsoft && entry.message.size > FrozenMessage.graphMessageLimit {
      guard let messageId = entry.messageId, Self.preparing.insert(messageId).inserted else {
        throw DraftFailure.busy
      }
      defer { Self.preparing.remove(messageId) }
      let intent = DeliveryCleanup(
        id: entry.id, connection: mailbox.connection, address: mailbox.address, messageId: messageId
      )
      _ = try await repository.update { document in
        guard try document.entries.contains(entry) else { throw DraftFailure.stale }
        try document.setCleanup(intent, for: entry.id)
      }
      guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
        throw DraftFailure.stale
      }
      let files = try graphFiles(entry.draft)
      guard !files.isEmpty else { throw DraftFailure.invalid }
      let result = await vault.prepare(
        entry.message, messageId: messageId, files: files, from: mailbox)
      guard permitted() else { return }
      if case .response(let reply) = result, reply.status == 201,
        let draft = try? JSONDecoder().decode(GraphReader.ID.self, from: Data(reply.body.utf8)),
        GraphReader.valid(draft.id)
      {
        try await handOff(entry, from: mailbox, prepared: draft.id, permitted: permitted)
      } else {
        // Preparation never sends. Even an interrupted or malformed reply
        // is safe to replace on retry.
        let next: OutboxEntry
        switch DeliveryAnswer(result, provider: mailbox.provider) {
        case .failed(let reason): next = entry.moving(to: .failed, reason)
        case .queued(let reason): next = entry.moving(to: .queued, reason)
        default: next = entry.moving(to: .queued, .offline)
        }
        try await transition(entry, to: next)
        if next.state == .queued { retry(entry.id) }
      }
    } else {
      try await handOff(entry, from: mailbox, prepared: nil, permitted: permitted)
    }
  }

  private func cleanPrepared(permitted: @escaping @MainActor () -> Bool) async throws {
    for intent in try await repository.read().document.abandoned {
      guard permitted() else { return }
      if let date = retryAt[intent.id], date > now() {
        schedule(at: date)
        continue
      }
      guard Self.preparing.insert(intent.messageId).inserted else {
        retry(intent.id)
        continue
      }
      defer { Self.preparing.remove(intent.messageId) }
      do {
        let mailbox = try await verified(
          intent.connection, address: intent.address, epoch: nil, provider: .microsoft)
        guard permitted(), try await repository.read().document.abandoned.contains(intent),
          permitted(), try vault.sender(intent.connection) == mailbox,
          try await vault.discard(intent.messageId, from: mailbox)
        else { throw DraftFailure.stale }
        _ = try await repository.update { document in
          guard try document.abandoned.contains(intent) else { throw DraftFailure.stale }
          try document.setCleanup(nil, for: intent.id)
        }
        retryAt[intent.id] = nil
      } catch {
        if permitted() { retry(intent.id) }
      }
    }
  }

  /// Admission can run offline. A missing listing waits for the live check before the handoff.
  /// Without the `store` of an open message, only a verified mailbox can be read.
  func requireKnownSent(_ mailbox: DeliveryMailbox, savedIn store: (any MailboxStore)? = nil)
    async throws
  {
    guard mailbox.provider == .imap, store != nil || mailbox.access == .verified,
      let smtp = vault as? any SMTPDelivery
    else { return }
    do {
      let cached = try await (store ?? smtp.imap(mailbox)).read()
      let folders = try IMAPState.decode(cached.document).folders
      if !folders.isEmpty, folders.unique("sent") == nil { throw DeliveryFailure.sentFolder }
    } catch MailboxFailure.unavailable {
      // Recheck the live listing before submission.
    }
  }

  func requireSent(_ mailbox: DeliveryMailbox) async throws {
    guard let smtp = vault as? any SMTPDelivery else { throw DeliveryFailure.mailbox }
    let imap = IMAPReader(transport: try smtp.imap(mailbox))
    do {
      try await imap.session { session in
        guard try await session.listing().folders.unique("sent") != nil else {
          throw DeliveryFailure.sentFolder
        }
      }
    } catch MailboxFailure.authorizationRequired {
      throw DeliveryFailure.authorization
    }
  }

  private func handOff(
    _ entry: OutboxEntry, from mailbox: DeliveryMailbox, prepared: String?,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
      throw DraftFailure.stale
    }
    if mailbox.provider == .imap {
      do {
        try await requireSent(mailbox)
      } catch let reason as DeliveryFailure where [.sentFolder, .authorization].contains(reason) {
        return try await transition(entry, to: entry.moving(to: .failed, reason))
      }
      guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
        throw DraftFailure.stale
      }
    }
    // The claim or a large Graph upload may have yielded while the alias was withdrawn.
    do {
      guard try await allows(entry.draft.from, on: mailbox) else { throw DeliveryFailure.mailbox }
    } catch let failure as DeliveryFailure where failure == .authorization || failure == .mailbox {
      return try await transition(entry, to: entry.moving(to: .failed, failure))
    }
    guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
      throw DraftFailure.stale
    }
    let envelope = mailbox.provider == .imap ? try entry.envelope() : nil
    let sending = entry.moving(to: .sending)
    // Registered before it is stored as sending, or a replacement could take it for interrupted.
    let request = UUID()
    live.submitting[request] = sending
    defer {
      live.submitting[request] = nil
      if let latest = live.latest, latest !== self {
        latest.retryAt[entry.id] = nil
        latest.schedule(at: latest.now())
      }
    }
    if entry.unsubscribe?.retries != nil {
      let (_, proceed) = try await repository.update { document in
        guard !knownSent(entry) else { throw DraftFailure.busy }
        let confirmed = try document.confirmedRetrySource(entry)
        try document.replace(entry, with: confirmed ? nil : sending)
        return !confirmed
      }
      guard proceed else { return }
      let document = try await repository.read().document
      guard
        let current = try document.entries.first(where: {
          $0.state == .sending && $0.matches(sending)
        })
      else { throw DraftFailure.stale }
      if try knownSent(entry) || document.confirmedRetrySource(current) {
        _ = try await repository.update { try $0.replace(current, with: nil) }
        return
      }
    } else {
      try await transition(entry, to: sending)
    }
    let result: Submission
    if permitted(), (try? vault.sender(mailbox.connection)) == mailbox {
      let allowed = { @MainActor [self] in
        permitted() && !knownSent(entry) && (try? vault.sender(mailbox.connection)) == mailbox
      }
      if let envelope {
        guard let smtp = vault as? any SMTPDelivery else { throw DraftFailure.invalid }
        result = await smtp.smtp(
          envelope.message, recipients: envelope.recipients, from: mailbox, permitted: allowed)
      } else {
        result = await vault.submit(
          entry.message, prepared: prepared, from: mailbox, permitted: allowed)
      }
    } else {
      result = .unavailable
    }
    let answer = DeliveryAnswer(result, provider: mailbox.provider)
    try await record(answer, for: sending, permitted: permitted)
  }

  private func file(_ entry: OutboxEntry, permitted: @escaping @MainActor () -> Bool) async throws {
    guard entry.state == .filing, let id = entry.messageId, Self.filing.insert(id).inserted else {
      throw DraftFailure.busy
    }
    defer { Self.filing.remove(id) }
    do {
      let mailbox = try await verified(entry)
      guard permitted(), try await repository.read().document.entries.contains(entry), permitted(),
        try vault.sender(mailbox.connection) == mailbox
      else { throw DraftFailure.stale }
      _ = try await DeliveryReconciler(vault: vault).sentCopy(
        entry, from: mailbox, permitted: permitted)
      // The copy is confirmed. A failed view refresh must not cause another APPEND.
      if permitted(), let smtp = vault as? any SMTPDelivery, let store = try? smtp.imap(mailbox),
        let profile = try? vault.assignment(mailbox.connection)
      {
        // A worker only for Sent filing never stands in for the session's as a move destination.
        let worker =
          activeMailbox(store.scope)
          ?? MailboxWorker(mailbox: store, profile: profile, transferPeer: false)
        if worker.scope == store.scope { try? await worker.refreshSavedSent() }
      }
    } catch DeliveryFailure.mailbox {
      // SMTP already accepted this message. Removal retires the copy without
      // giving a replacement connection permission to file it.
    } catch {
      let problem: DeliveryFailure =
        switch error {
        case MailboxFailure.authorizationRequired: .authorization
        case MailboxFailure.locked: .locked
        default: error as? DeliveryFailure ?? .offline
        }
      if entry.problem != problem {
        try await transition(entry, to: entry.moving(to: .filing, problem))
      }
      throw error
    }
    try await record(.sent(id), for: entry, permitted: permitted)
  }

  private func reconcile(_ entry: OutboxEntry, permitted: @escaping @MainActor () -> Bool)
    async throws
  {
    var unknown = entry
    if entry.state == .sending {
      (_, unknown) = try await repository.update { document in
        guard
          let current = try document.entries.first(where: {
            $0.state == .sending && $0.matches(entry)
          })
        else { throw DraftFailure.stale }
        let next = current.moving(to: .unknown)
        try document.replace(current, with: next)
        return next
      }
    }
    guard permitted() else { return }
    let mailbox = try await verified(entry)
    guard permitted() else { return }
    let found: String?
    do {
      found = try await DeliveryReconciler(vault: vault).find(
        unknown, from: mailbox, permitted: permitted)
    } catch is DeliveryReconciler.MalformedReply { found = nil }
    if let id = found {
      try await record(.sent(id), for: unknown, permitted: permitted)
    } else if permitted() {
      // An inconclusive lookup consumes checks that joined it. Only a
      // subsequent activation or Check Again can make it eligible again.
      retryAt[entry.id] = .infinity
    }
  }

  // Keep the live answer through write failure. Even a competing conservative
  // conversion to unknown cannot erase it. A new process has no such proof.
  private func record(
    _ answer: DeliveryAnswer, for entry: OutboxEntry, permitted: @escaping @MainActor () -> Bool
  ) async throws {
    // An acceptance that could not be stored keeps its time when it is recorded again.
    let known = isAccepted(entry) ? live.answers[entry.id]?.at : nil
    let at = confirmedAt(entry) ?? known ?? now().rounded(.down)
    live.answers[entry.id] = (entry, answer, at)
    if case .sent(let message) = answer,
      let key = replaced.first(where: { $0.value.original.matches(entry) })?.key
    {
      replaced[key]?.sent = (message, at)
      needsPass = true
    }
    if case .sent = answer, !entry.editable {
      try await completeRequest(entry, at: at)
      live.answers[entry.id] = nil
      if checking.contains(entry.id) { live.receipted.insert(entry.id) }
      return
    }
    let (_, recorded) = try await repository.update { document -> OutboxEntry? in
      guard let current = try document.entries.first(where: { $0.matches(entry) }),
        current.state == .sending || current.state == .unknown
          || (current.state == .filing && entry.state == .filing)
      else { return nil }
      if current.unsubscribe?.predecessorSentAt != nil || current.unsubscribe?.answered == true {
        switch answer {
        case .failed, .queued:
          try document.replace(current, with: nil)
          return nil
        default: break
        }
      }
      switch answer {
      case .accepted:
        let filing = current.moving(to: .filing)
        try document.replace(current, with: filing)
        if filing.invitation != nil { try document.accept(filing.id, at: at) }
        return filing
      case .sent(let message):
        try document.replace(
          current, with: nil, receipt: SentReceipt(id: entry.id, message: message, sentAt: now()))
      case .failed(let reason):
        try document.replace(current, with: current.moving(to: .failed, reason))
      case .queued(let reason):
        try document.replace(current, with: current.moving(to: .queued, reason))
      case .unknown: try document.replace(current, with: current.moving(to: .unknown))
      }
      return current
    }
    live.answers[entry.id] = nil
    guard let recorded else { return }
    if case .accepted = answer, permitted() {
      try await file(recorded, permitted: permitted)
    }
    if case .queued = answer, permitted() { retry(entry.id) }
    if case .unknown = answer, permitted() {
      try await reconcile(recorded.moving(to: .unknown), permitted: permitted)
    }
  }
}
