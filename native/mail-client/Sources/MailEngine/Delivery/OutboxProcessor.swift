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
  private(set) static var preparing = Set<String>()
  public let repository: DraftRepository
  let vault: any DeliveryOperations
  /// False once the account, its mailboxes or their Profiles changed.
  public var isCurrent: Bool { vault.isCurrent }
  let now: () -> Double
  /// The requests of this app process. A replacement shares them, so that it neither repeats one
  /// whose answer is still to come nor misses that answer.
  @Observable @MainActor final class LiveRequests {
    @ObservationIgnored var confirming = Set<[String]>()
    @ObservationIgnored var confirmedMessages = Set<[String]>() {
      didSet { if ended { confirmedMessages = [] } }
    }
    /// The response that each meeting is getting, with the revision that it answers.
    @ObservationIgnored var responding = [
      [String]: (sequence: Int, choice: InvitationChoice, task: Task<InvitationStatus, any Error>)
    ]()
    @ObservationIgnored var sendRefusals = [Draft.ID: Refusal]() {
      didSet { if ended { sendRefusals = [:] } }
    }
    /// The attempts of each message that someone undid, and whether storage is known to have that.
    @ObservationIgnored var undone = [Draft.ID: [String: Bool]]() {
      didSet { if ended { undone = [:] } }
    }
    /// The messages being handed to their provider, each until its answer is saved or held.
    @ObservationIgnored var submitting = [UUID: OutboxEntry]()
    /// Those that may not start their request any more, because a removal discarded their message.
    @ObservationIgnored var stopped = Set<UUID>()
    /// The answers that are not saved yet.
    @ObservationIgnored var answers = [Draft.ID: Answer]() {
      didSet { if ended { answers = [:] } }
    }
    /// The provider drafts of discarded messages that a late answer tells were not sent, until the
    /// Outbox lists them as abandoned.
    @ObservationIgnored var unsent = [DeliveryCleanup]() { didSet { if ended { unsent = [] } } }
    /// The latest Outbox, the only one that can still save an answer after a mailbox change.
    @ObservationIgnored weak var latest: OutboxProcessor?
    /// Opens the Drafts with the access that is left once a removal ended this Outbox's own.
    @ObservationIgnored var reopen: (() throws -> DraftRepository)?
    var undoRefused = Set<Draft.ID>()
    var unconfirmed = Set<Draft.ID>()
    var checking = Set<Draft.ID>()
    @ObservationIgnored var handled = Set<Draft.ID>()
    /// The messages whose delivery began or that were found sent. Any other that left the Outbox
    /// was taken back, also when its receipt is no longer kept.
    @ObservationIgnored var delivering = Set<Draft.ID>()
    /// The messages under check whose receipt was saved, also when it cannot be read back.
    @ObservationIgnored var receipted = Set<Draft.ID>()
    @ObservationIgnored var spoken = [[String]: (text: [String], acted: Bool)]() {
      didSet { if ended { spoken = [:] } }
    }
    /// Whose meeting each answered message was about, or nil for one that is gone.
    @ObservationIgnored var organizers = [[String]: String?]() {
      didSet { if ended { organizers = [:] } }
    }
    @ObservationIgnored var readingOrganizers = [[String]: SharedWork<String?>]()
    /// The account is gone. A request without an answer can outlive it, and then keeps nothing here.
    @ObservationIgnored private var ended = false
    func accountEnded() {
      ended = true
      (confirmedMessages, answers, unsent) = ([], [:], [])
      (spoken, organizers, sendRefusals, undone) = ([:], [:], [:], [:])
      reopen = nil
    }
  }
  /// It knows its message only by a fingerprint. An answer can arrive after a removal or a sign-out,
  /// and another request can then keep it in memory.
  struct Answer {
    private let message: Data
    let state: OutboxEntry.State
    let answer: DeliveryAnswer
    let at: Double
    init(_ answer: DeliveryAnswer, to message: Data, in state: OutboxEntry.State, at: Double) {
      (self.message, self.state) = (message, state)
      (self.answer, self.at) = (answer, at)
    }
    func matches(_ entry: OutboxEntry) -> Bool { entry.fingerprint == message }
  }
  /// It knows its Draft only by a digest and leaves out the refused recipients, because a removal can
  /// discard that message meanwhile.
  package struct Refusal {
    fileprivate let draft: Data?
    fileprivate let reason: any Error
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
  /// The messages that wait for their turn in the current pass. A request without an answer can hold
  /// that pass up after its account or a mailbox is gone, so `pause` drops them.
  private(set) var upcoming = [OutboxEntry]()
  /// A message that Try Again replaced. A Sent lookup that was already running can still find it.
  /// Held until that pass ends or, once the lookup finds it, until the new attempt is withdrawn.
  /// It knows both messages only by their fingerprints, because a removal can discard them meanwhile.
  struct Replaced {
    let original: Data
    var attempt: Data?
    var sent: (message: String?, at: Double)?
  }
  /// Keyed by the Try Again, because a new attempt can keep its original's Draft ID.
  private(set) var replaced = [UUID: Replaced]()
  /// The Drafts that Try Again returned and Send refused on the Mac, and why. Any window that opens
  /// one says so.
  package var sendRefusals: [Draft.ID: Refusal] {
    get { live.sendRefusals }
    set { live.sendRefusals = newValue }
  }
  func refuse(_ draft: Draft, _ reason: any Error) {
    var reason = reason
    if case .recipients = reason as? UncarriedAddress { reason = UncarriedAddress.recipients([]) }
    sendRefusals[draft.id] = Refusal(draft: draft.digest, reason: reason)
  }
  /// Why Send refused the Draft, unless it changed since.
  package func refusal(of draft: Draft) -> (any Error)? {
    guard let refusal = sendRefusals[draft.id], let digest = draft.digest, refusal.draft == digest
    else { return nil }
    guard case .recipients = refusal.reason as? UncarriedAddress else { return refusal.reason }
    return UncarriedAddress.recipients(uncarriedRecipients(of: draft))
  }
  private var retries = 0
  /// Try Again takes a message out for a moment before its new attempt joins the Outbox.
  package var retrying: Bool { retries > 0 }
  /// How long a mailbox's removal waits for its provider drafts to be deleted.
  var cleanupLimit = Duration.seconds(5)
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
    previous.replaced = [:]
  }

  /// Drops the messages that it keeps in memory, except the one being sent.
  func accountEnded() {
    upcoming = []
    replaced = [:]
    live.accountEnded()
  }

  /// Keeps the attempts of a mailbox that is being removed from starting a request, such as one that
  /// waits for a new access token. An answer to a request that started is still recorded.
  func stopSubmitting(from connection: MailboxScope.Connection.ID) {
    live.stopped.formUnion(
      live.submitting.filter { $0.value.draft.connection == connection }.keys)
  }

  /// Drops what the current pass keeps of a mailbox's discarded messages, because another mailbox's
  /// provider can hold that pass up. A message that stays gets its turn in the next pass.
  /// Also drops what it knows of the mailbox's meetings.
  func forgetDiscarded(of connection: MailboxScope.Connection.ID) {
    upcoming.removeAll { $0.draft.connection == connection }
    forgetMeetings { $0 == connection.rawValue }
    needsPass = true
  }

  /// The same after any removal, also one that another device began or that was tried again.
  func forgetMeetings(besides connections: [MailboxScope.Connection.ID]) {
    let kept = Set(connections.map(\.rawValue))
    forgetMeetings { !kept.contains($0) }
  }

  private func forgetMeetings(of isGone: (String) -> Bool) {
    live.spoken = live.spoken.filter { !isGone($0.key[0]) }
    live.organizers = live.organizers.filter { !isGone($0.key[0]) }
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
    try repository.listed(await repository.read().document.entries, in: profile)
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
    let refused = uncarriedRecipients(of: draft)
    return refused.isEmpty ? nil : .recipients(refused)
  }

  private func uncarriedRecipients(of draft: Draft) -> Set<String> {
    guard let smtp = vault as? any SMTPDelivery else { return [] }
    return Set((draft.to + draft.cc + draft.bcc).map(\.address).filter { !smtp.carries($0) })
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
        try document.admit(entry, from: mailbox)
        attempted = true
      }
    } catch {
      // The write may have committed even if the acknowledgement was lost. Then it is sent on time,
      // also when storage cannot be read now.
      guard attempted else { throw error }
      admitted(entry, retrying: key)
      // The app can close during this read. The next read that succeeds settles the background time.
      repository.unacknowledged = UUID()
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
    replaced[key]?.attempt = entry.fingerprint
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
      !replaced.values.contains(where: { $0.original == entry.fingerprint })
    else { throw DraftFailure.unavailable }
    retries += 1
    defer { retries -= 1 }
    let key = UUID()
    replaced[key] = Replaced(original: entry.fingerprint)
    let draft: Draft
    do {
      draft = try await undo(entry, profile: profile, acknowledgingUnknown: acknowledgingUnknown)
    } catch {
      replaced[key] = nil
      defer { retryRefused?() }
      guard let save = error as? UnconfirmedSave, let restored = save.restored else { throw error }
      // If storage did return the message, it waits in Drafts and was not sent again.
      #if os(macOS)
        refuse(restored, DraftFailure.unavailable)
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
        refuse(draft, reason is UnconfirmedSend ? DraftFailure.unavailable : reason)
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
    return refusal(of: draft) != nil && !repository.isOpen(draft.id)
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
    upcoming = []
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

  /// Reads the messages of a pass into `upcoming`. Returns whether provider drafts may need cleaning,
  /// or nil when the pass may not go on. Separate, so that the pass itself keeps no copy of them.
  private func startPass(permitted: @MainActor () -> Bool) async throws -> Bool? {
    readFailed = true
    // Only an attempt admitted before this read is certain to appear in it, and only a message
    // answered before it is certain to appear as sending.
    let confirmed = replaced.filter { $0.value.sent != nil && $0.value.attempt != nil }
    let answered = Set(live.answers.keys)
    try? await keepUnsent()
    let document = try await repository.read().document
    readFailed = false
    let entries = try document.entries
    guard permitted() else { return nil }
    let abandoned = try document.abandoned
    let ids = Set(entries.map(\.id) + abandoned.map(\.id))
    retryAt = retryAt.filter { ids.contains($0.key) }
    // A write can commit and lose its acknowledgement. Once queued again,
    // the entry follows its normal deadline instead of replaying the answer.
    live.answers = live.answers.filter { id, value in
      !answered.contains(id)
        || entries.contains {
          $0.id == id
            && ($0.state == .sending || $0.state == .unknown
              || ($0.state == .filing && value.state == .filing))
            && value.matches($0)
        }
    }
    // The new attempt may be gone, or its receipt saved without an acknowledgement.
    for (id, value) in confirmed
    where !entries.contains(where: {
      $0.state == .waiting && value.attempt == $0.fingerprint
    }) {
      replaced[id] = nil
    }
    upcoming = entries
    return !abandoned.isEmpty
      || entries.contains {
        $0.message.size > FrozenMessage.graphMessageLimit && $0.messageId != nil
      }
  }

  private func pass(_ start: Int) async {
    wake?.cancel()
    wake = nil
    nextWake = nil
    let permitted: @MainActor () -> Bool = { [self] in active && generation == start }
    do {
      guard let cleaning = try await startPass(permitted: permitted) else { return }
      while !upcoming.isEmpty {
        guard permitted() else { return }
        guard let lookup = await attemptNext(permitted: permitted) else { continue }
        do { try await reconcile(lookup, permitted: permitted) } catch {
          if permitted() { retry(lookup.id) }
        }
      }
      if permitted(), cleaning { try await cleanPrepared(permitted: permitted) }
    } catch { schedule(at: now() + 30_000) }
  }

  /// Does what the next message of the pass needs, except for a Sent lookup, which it returns.
  /// Separate, so that the pass keeps no copy of the message while the provider answers the lookup.
  private func attemptNext(permitted: @escaping @MainActor () -> Bool) async -> Lookup? {
    let entry = upcoming.removeFirst()
    // The Outbox that this one replaced still waits for the answer, and then starts a pass here.
    if entry.state == .sending, live.submitting.values.contains(where: { $0.matches(entry) }) {
      return nil
    }
    let original = replaced.first { $0.value.attempt == entry.fingerprint }
    let sent = original?.value.sent
    // A timer services only its due work. It must not bypass another
    // message's backoff or repeat a completed, inconclusive Sent check.
    if sent == nil, let date = retryAt[entry.id], date > now() {
      schedule(at: date)
      return nil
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
        // The answer can be newer than this pass's copy of the message.
        guard
          let answered = try await repository.read().document.entries.first(where: {
            $0.id == entry.id && known.matches($0)
          })
        else { throw DraftFailure.stale }
        try await record(
          known.answer, for: answered.moving(to: known.state), permitted: permitted)
      } else if (entry.state == .waiting || entry.state == .queued) && now() < entry.sendAt {
        schedule(at: entry.sendAt)
      } else if entry.state == .sending || entry.state == .unknown {
        return try await lookup(entry)
      } else if entry.state == .filing {
        try await file(entry, permitted: permitted)
      } else if entry.state != .failed {
        try await deliver(entry, permitted: permitted)
      }
    } catch {
      if permitted() { retry(entry.id) }
    }
    return nil
  }

  private func transition(_ entry: OutboxEntry, to next: OutboxEntry) async throws {
    _ = try await repository.update { try $0.replace(entry, with: next) }
  }

  /// The provider of the message's mailbox, which has to be the one that the message was made for.
  private func requiredProvider(_ entry: OutboxEntry) throws -> DeliveryProvider {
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
    return provider
  }

  private func verified(_ entry: OutboxEntry) async throws -> DeliveryMailbox {
    let provider = try requiredProvider(entry)
    let expected = entry.state == .queued ? (entry.mailboxAddress ?? entry.draft.from) : nil
    let mailbox = try await verified(
      entry.draft.connection, address: expected, epoch: entry.epoch, provider: provider)
    if mailbox.address != entry.draft.from {
      guard entry.canUseAlias, entry.epoch == mailbox.epoch else { throw DeliveryFailure.mailbox }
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
    guard let known = live.answers[entry.id], known.matches(entry), case .sent = known.answer
    else { return nil }
    return known.at
  }

  /// Whether the provider is known to have this message while the stored row still waits for
  /// that answer. Returning or deleting it then could send it twice or lose its receipt.
  private func isAccepted(_ entry: OutboxEntry) -> Bool {
    guard let known = live.answers[entry.id], known.matches(entry) else { return false }
    return switch known.answer {
    case .accepted, .sent: true
    case .failed, .queued, .unknown: false
    }
  }

  /// The message as its provider's answer leaves it, also while the stored row still waits for that
  /// answer.
  func known(_ entry: OutboxEntry) -> OutboxEntry {
    // Sent has the message that this attempt repeats.
    if entry.state == .waiting,
      replaced.values.contains(where: { $0.sent != nil && $0.attempt == entry.fingerprint })
    {
      return entry.moving(to: .filing)
    }
    guard [.sending, .unknown].contains(entry.state), let known = live.answers[entry.id],
      known.matches(entry)
    else { return entry }
    return switch known.answer {
    case .accepted, .sent: entry.moving(to: .filing)
    case .failed(let reason): entry.moving(to: .failed, reason)
    case .queued(let reason): entry.moving(to: .queued, reason)
    case .unknown: entry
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

  /// Deletes the provider drafts of a mailbox's discarded messages, which only its access allows.
  /// One that stays is deleted once the mailbox is connected again. Returns after `cleanupLimit` at the
  /// latest, because a provider that does not answer must not hold up the removal.
  func cleanPrepared(of connection: MailboxScope.Connection.ID) async {
    await wait(atMost: cleanupLimit) { [self] in
      try? await cleanPrepared(of: connection) { [self] in isCurrent && !Task.isCancelled }
    }
  }

  private func cleanPrepared(
    of connection: MailboxScope.Connection.ID? = nil,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    for intent in try await repository.read().document.abandoned
    where connection == nil || intent.connection == connection {
      guard permitted() else { return }
      // Nothing can delete the draft of a removed mailbox. A removal does not verify its mailbox
      // first, because that holds the registration while the provider answers.
      guard let mailbox = try vault.sender(intent.connection),
        connection == nil || mailbox.access == .verified
      else { continue }
      if connection == nil, let date = retryAt[intent.id], date > now() {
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
      live.stopped.remove(request)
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
        permitted() && !live.stopped.contains(request) && !knownSent(entry)
          && (try? vault.sender(mailbox.connection)) == mailbox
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
    if prepared != nil, let messageId = entry.messageId, answer.isRefusal,
      live.stopped.contains(request)
    {
      // The removal that discarded the message left its provider draft alone, as it could be sent.
      live.unsent.append(
        .init(
          id: entry.id, connection: mailbox.connection, address: mailbox.address,
          messageId: messageId))
    }
    // First, as a removal whose write is not finished reads the answer from it.
    do { try await record(answer, for: sending, permitted: permitted) } catch {
      try? await keepUnsent()
      throw error
    }
    try? await keepUnsent()
  }

  private func keepUnsent() async throws {
    let unsent = live.unsent
    guard !unsent.isEmpty else { return }
    // Returns those whose message still looks sent. The removal's write can yet discard it.
    func keep(in document: inout DraftDocument) throws -> [DeliveryCleanup] {
      let entries = try document.entries
      for intent in unsent where !entries.contains(where: { $0.id == intent.id }) {
        try document.setCleanup(intent, for: intent.id)
      }
      return unsent.filter { intent in
        entries.contains { $0.id == intent.id && [.sending, .unknown].contains($0.state) }
      }
    }
    let open: [DeliveryCleanup]
    do { (_, open) = try await repository.update(keep) } catch {
      // The app can end before the next Outbox starts, and nothing else knows of these drafts.
      guard !isCurrent else { throw error }
      let latest = live.latest.flatMap { $0.isCurrent ? $0.repository : nil }
      guard let current = try latest ?? live.reopen?() else { throw error }
      (_, open) = try await current.update(keep)
    }
    live.unsent.removeAll { unsent.contains($0) && !open.contains($0) }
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
        id, filing: entry.message, from: mailbox, permitted: permitted)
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

  /// What a Sent lookup needs of its message, which can be discarded before the provider answers.
  private struct Lookup {
    let id: Draft.ID
    let fingerprint: Data
    let connection: MailboxScope.Connection.ID
    let provider: DeliveryProvider
    let epoch: String?
    let from: String
    /// Whether the message can have another sender than the mailbox's own address.
    let usesAlias: Bool
    let boundary, messageId: String?
  }

  private func lookup(_ entry: OutboxEntry) async throws -> Lookup {
    if entry.state == .sending {
      _ = try await repository.update { document in
        guard
          let current = try document.entries.first(where: {
            $0.state == .sending && $0.matches(entry)
          })
        else { throw DraftFailure.stale }
        try document.replace(current, with: current.moving(to: .unknown))
      }
    }
    return Lookup(
      id: entry.id, fingerprint: entry.fingerprint, connection: entry.draft.connection,
      provider: try requiredProvider(entry), epoch: entry.epoch, from: entry.draft.from,
      usesAlias: entry.canUseAlias, boundary: entry.boundary, messageId: entry.messageId)
  }

  private func reconcile(_ lookup: Lookup, permitted: @escaping @MainActor () -> Bool) async throws
  {
    guard permitted() else { return }
    let mailbox = try await verified(
      lookup.connection, epoch: lookup.epoch, provider: lookup.provider)
    guard mailbox.address == lookup.from || (lookup.usesAlias && lookup.epoch == mailbox.epoch)
    else { throw DeliveryFailure.mailbox }
    guard permitted() else { return }
    let found: String?
    do {
      found = try await DeliveryReconciler(vault: vault).find(
        boundary: lookup.boundary, messageId: lookup.messageId, from: mailbox, permitted: permitted)
    } catch is DeliveryReconciler.MalformedReply { found = nil }
    if let id = found {
      // Kept through a failed read, like the answer to a send.
      let at = now().rounded(.down)
      live.answers[lookup.id] = Answer(.sent(id), to: lookup.fingerprint, in: .unknown, at: at)
      // Try Again can have taken the message out meanwhile.
      confirmReplaced(lookup.fingerprint, sent: id, at: at)
      let entry = try await repository.read().document.entries.first {
        $0.id == lookup.id && $0.fingerprint == lookup.fingerprint
      }
      guard let entry else {
        live.answers[lookup.id] = nil
        return
      }
      try await record(.sent(id), for: entry, permitted: permitted)
    } else if permitted() {
      // An inconclusive lookup consumes checks that joined it. Only a
      // subsequent activation or Check Again can make it eligible again.
      retryAt[lookup.id] = .infinity
    }
  }

  /// Keeps the attempt that Try Again made of a message from being sent, as the message was.
  private func confirmReplaced(_ original: Data, sent message: String?, at: Double) {
    guard let key = replaced.first(where: { $0.value.original == original })?.key else { return }
    replaced[key]?.sent = (message, at)
    needsPass = true
  }

  // Keep the live answer through write failure. Even a competing conservative
  // conversion to unknown cannot erase it. A new process has no such proof.
  private func record(
    _ answer: DeliveryAnswer, for entry: OutboxEntry, permitted: @escaping @MainActor () -> Bool
  ) async throws {
    // An acceptance that could not be stored keeps its time when it is recorded again.
    let known = isAccepted(entry) ? live.answers[entry.id]?.at : nil
    let at = confirmedAt(entry) ?? known ?? now().rounded(.down)
    live.answers[entry.id] = Answer(answer, to: entry.fingerprint, in: entry.state, at: at)
    if case .sent(let message) = answer {
      confirmReplaced(entry.fingerprint, sent: message, at: at)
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
    // The pass looks for it in Sent next.
    if case .unknown = answer, permitted() { upcoming.insert(recorded.moving(to: .unknown), at: 0) }
  }
}

/// Waits for `work` until `limit`, and then only cancels it: a provider may never answer.
@MainActor func wait(
  atMost limit: Duration, for work: @escaping @MainActor () async -> Void
) async {
  let (ended, end) = AsyncStream.makeStream(of: Void.self)
  let task = Task {
    await work()
    end.finish()
  }
  let deadline = Task {
    try? await Task.sleep(for: limit)
    end.finish()
  }
  for await _ in ended {}
  task.cancel()
  deadline.cancel()
}
