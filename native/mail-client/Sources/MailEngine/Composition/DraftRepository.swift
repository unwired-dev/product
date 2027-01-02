import Foundation
import MailDomain

public struct DraftRevision: Sendable {
  let source: UUID
  // An unchanged editor can adopt another window's newer version on Save.
  // That acknowledgement is safe to display but cannot authorize this Send.
  let matchesEdit: Bool
  public let number: Int
  public let draft: Draft
}

struct Recovery: Codable {
  let version: Draft
  let base: Draft?
  /// Another window discarded or sent the Draft, and this text is still unsaved.
  var orphaned: Bool?
  var token: String?
  /// The older text of the record on disk, when storage refused this version.
  var stored: Draft?
  /// False when only memory has this version, and its token is only there to discard it.
  var hasRecord = true
  enum CodingKeys: CodingKey { case version, base, orphaned }
}

// One repository per account, shared by every window and the Outbox processor.
// No writable snapshot survives a transaction. The encrypted file revision arbitrates
// concurrent operations, including commits made while synchronization is suspended.
@MainActor public final class DraftRepository {
  let source = UUID()
  let vault: any DraftOperations
  private weak var processor: OutboxProcessor?
  var committed: ((Int, DraftDocument, Bool) -> Void)?
  /// The last commit that failed, but that storage may have. A read that starts after it tells every
  /// window what storage holds.
  var unacknowledged: UUID?
  var syncWarningsChanged: (() -> Void)?
  var syncWarnings = Set<Draft.ID>() {
    didSet { if syncWarnings != oldValue { syncWarningsChanged?() } }
  }
  private let automaticSync: Bool
  /// Tests of the time before an autosave raise it, because a busy machine can take seconds.
  var autosaveDelay = Duration.seconds(2)

  // The account retains this processor across window and foreground changes.
  public func outbox() throws -> OutboxProcessor {
    if let processor { return processor }
    guard let delivery = vault as? any DeliveryOperations else { throw DraftFailure.unavailable }
    let processor = OutboxProcessor(self, delivery: delivery)
    self.processor = processor
    return processor
  }

  private(set) var previous: [Draft.ID: Recovery]?
  // Checkpoints that were discarded or are being discarded. Shared, because the repository that
  // replaces this one can still read or hold them. Each checkpoint has its own token.
  private static var discarded = Set<String>()
  private var adopting: Task<Void, Never>?
  private var asking: Task<Void, Never>?
  /// The recoveries being discarded. Storing their text meanwhile would bring it back.
  private var discarding: Task<Void, Never>?
  // Edits that a changed or locked registration kept out of the journal.
  private var refused = [Unsaved]()
  // Edits that storage did not take, for example because it is full. They are offered like the
  // journaled ones, from memory, until a later write stores them.
  private var unstored = [Unsaved]()
  /// The edits that `adopt` is still to store.
  private var storing = [Unsaved]()
  /// The Drafts that ended here while a window or a recovery record could still have other text.
  private var orphans = Set<Draft.ID>()
  /// It holds the attachments of its edit, but not the editor. An editor keeps its repository, so the
  /// text would outlive a sign-out.
  private final class Unsaved {
    let edit: Draft
    let base: Draft
    /// The stored Draft had the same text. Discarding that Draft discards this too.
    var wasSaved = false
    /// Its window recorded this text, and can have another one that it could not report. A record in
    /// storage that is as new goes first.
    var wasRecorded = false
    /// The Draft ended while this was being stored, so what was read before is outdated.
    var outdated = false
    /// The tokens of the records that its window wrote or was given. Until this text is stored, they
    /// are what a relaunch has of it.
    var records = Set<String>()
    /// The texts of these records and of the writes that failed. Storage can have kept one of those,
    /// and the record of another window can have the same text.
    var recorded = Set<RecordedText>()
    /// Its Draft and, until that has a record, the ones that its window moved from. The same text in
    /// another Draft is unrelated.
    let ids: Set<Draft.ID>
    init(_ edit: Draft, base: Draft, ids: Set<Draft.ID>? = nil) {
      (self.edit, self.base, self.ids) = (edit, base, ids ?? [edit.id])
    }

    func needs(_ version: Draft, token: String) -> Bool {
      records.contains(token)
        || ids.contains(version.id)
          && (edit.sameMessage(as: version)
            || recorded.contains { $0.digest == version.recordedText?.digest })
    }
  }
  // The replacement journals `refused` instead. Two writers would replace each other's tokens.
  private var isReplaced: Bool { latest.repository !== self }
  /// The repository now in charge, shared with the ones that it replaced. Weak, because a send without
  /// an answer can keep an old one after a sign-out.
  private final class Latest { weak var repository: DraftRepository? }
  private var latest = Latest()
  private var editors = [WeakEditor]()
  /// Also the editors of the repositories that this one replaces, because a commit deletes each
  /// attachment that nothing holds. A closed editor's unsaved edit holds its own until it is journaled.
  private final class Holders {
    var editors = [WeakEditor]()
    var unsaved = [WeakUnsaved]()
    let repositories = NSHashTable<DraftRepository>.weakObjects()
    var accountEnded = false
    /// The texts that each Draft is known to have or have had, only by their fingerprints. A window can
    /// still have one of them, also where only its editor knows.
    var texts = [Draft.ID: Set<Data>]()
    /// When each Draft was last edited here.
    var edited = [Draft.ID: Double]()
    /// The Drafts that each commit without an answer was to change or remove. A read that starts after
    /// it tells.
    var unconfirmed = [UUID: [Draft]]()
    /// The newest storage that a read or write saw since the last write whose reply was lost. Shared,
    /// because the commit that discards a removed mailbox's messages must replace it everywhere.
    var known: (revision: Int, document: DraftDocument)? {
      didSet { if accountEnded { known = nil } }
    }
    var lost = 0
    /// The records that closed windows wrote or were given, by their tokens. The last text of any of
    /// these windows replaces them. What is left once those texts are stored is obsolete.
    var claims = [String: Draft]()
    /// The writes of closed windows that got no reply. The next read of the records tells.
    var unanswered = [Draft]()
    /// Nothing offers these records, also while storage refuses to remove them.
    var obsolete = [String: Draft.ID]()
    /// The recorded texts of closed editors that could not report their text. Their records may still
    /// have to say that the Draft is gone.
    var unreported = Set<RecordedText>()
    /// Recorded texts that closed editors took along to a conflict copy. Their records are still those
    /// of the original.
    var moved = [RecordedText: Move]()
    /// The recovery records being written that offer their text without its Draft.
    var orphaning = [Task<String, Error>]()

    func learn(_ stored: Draft) {
      if !accountEnded { texts[stored.id, default: []].formUnion(stored.fingerprints) }
    }

    /// The Draft has or had this text.
    func hasText(_ draft: Draft) -> Bool {
      draft.fingerprint.map { texts[draft.id]?.contains($0) == true } ?? false
    }
  }
  private var holders = Holders()
  private var writes = [Draft.ID: (started: Int, running: Int)]()
  private var readers = [Draft.ID: PendingReads]()
  var scheduled: Task<Void, Never>?
  var synchronizing: Task<Void, Error>?
  var requested = false

  private struct Move {
    let copy: Draft.ID
    /// The text with which the same window replaced this one later.
    var later: Data?
    /// When it typed that text, if storage took it. The copy can have newer text of another window since.
    var since = Double.infinity
  }

  private struct WeakEditor { weak var value: DraftSession? }
  private struct WeakUnsaved { weak var value: Unsaved? }

  // Open and an unchanged Save can both adopt a snapshot. A sync may
  // delete it and commit again before the reader registers its assets.
  private struct PendingReads {
    var count = 0
    var assets = Set<String>()
  }

  private func finishRead(_ id: Draft.ID) {
    readers[id]?.count -= 1
    if readers[id]?.count == 0 { readers[id] = nil }
  }

  public init(_ vault: any DraftOperations, automaticSync: Bool = true) {
    self.vault = vault
    self.automaticSync = automaticSync
    latest.repository = self
    holders.repositories.add(self)
  }

  /// Call it before the first commit, with the repository of the same account that opened the editors.
  public func keepAssets(of other: DraftRepository) {
    if other.vault.accountID == vault.accountID { other.keepingAssets(self) }
  }

  /// The same for a repository that opens later, without keeping this one and its text until then.
  var keepingAssets: (DraftRepository) -> Void {
    { [holders] next in
      next.holders = holders
      holders.repositories.add(next)
    }
  }

  /// Drops the unsaved text that this repository and the ones it replaced keep in memory, now and
  /// later. A send without an answer can keep each of them after a sign-out.
  func accountEnded() {
    holders.accountEnded = true
    holders.texts = [:]
    holders.claims = [:]
    holders.unanswered = []
    holders.obsolete = [:]
    holders.unconfirmed = [:]
    holders.moved = [:]
    holders.known = nil
    for repository in holders.repositories.allObjects { repository.forgetText() }
  }

  private func forgetText() {
    holders.unreported = []
    refused = []
    unstored = []
    storing = []
    previous = nil
    processor?.accountEnded()
  }

  /// The newest text goes first, so an edit is never dated before the last one of its Draft, also when
  /// the clock was set back.
  func dated(_ edit: Draft) -> Draft {
    var edit = edit
    if let last = holders.edited[edit.id] { edit.updatedAt = max(edit.updatedAt, last.nextUp) }
    learnDate(of: edit)
    return edit
  }

  func hasLaterEdit(than edit: Draft) -> Bool {
    holders.edited[edit.id].map { $0 > edit.updatedAt } ?? false
  }

  func learnDate(of edit: Draft) {
    holders.edited[edit.id] = max(edit.updatedAt, holders.edited[edit.id] ?? edit.updatedAt)
  }

  /// A window takes its text along to a conflict copy.
  func learnDate(of copy: Draft, from original: Draft) {
    guard let last = holders.edited[original.id] else { return }
    holders.edited[copy.id] = max(last, holders.edited[copy.id] ?? last)
  }

  /// Learns which stored Drafts ended.
  private func settle(_ before: [Draft], in document: DraftDocument) {
    guard !holders.accountEnded else { return }
    let gone = before.filter { draft in
      !document.drafts.contains { $0.id == draft.id } && !document.removedElsewhere(draft.id)
    }
    for draft in document.drafts where before.contains(where: { $0.id == draft.id }) {
      holders.learn(draft)
    }
    for repository in holders.repositories.allObjects {
      // An Undo can have brought a Draft back.
      repository.orphans.subtract(document.drafts.map(\.id))
      repository.forgetText(of: gone)
    }
  }

  /// The records that would offer after a relaunch a text that the Draft has or had. An Undo can have
  /// brought that Draft back after its first end. The commit that saves the text or ends the Draft
  /// consumes them, because the app can end right after it.
  private func outdatedRecords(
    changing changed: [Draft], in document: DraftDocument, consuming: Consuming
  ) async throws -> Set<String> {
    guard !holders.accountEnded else { return [] }
    changed.forEach(holders.learn)
    // A record that is written from here on knows these texts.
    for write in holders.orphaning { _ = await write.result }
    let records = try await records()
    settleClaims()
    // That can have given another record to the window of this commit.
    let own = consuming(tokens(of: records)) ?? []
    return own.union(holders.obsolete.keys).union(
      records.values.filter { record in
        guard record.orphaned == true, let text = record.version.fingerprint else { return false }
        guard let stored = document.drafts.first(where: { $0.id == record.version.id })
        else { return holders.hasText(record.version) }
        return stored.fingerprints.contains(text)
      }.compactMap(\.token))
  }

  /// The text that a Draft had ends with it. Text that it never had stays, to be offered.
  private func forgetText(of gone: [Draft]) {
    for draft in gone {
      // The next record of an open window says that its Draft is gone. The last one does not.
      orphans.insert(draft.id)
      if editors.contains(where: {
        $0.value?.closed == false && $0.value?.ids.contains(draft.id) == true
      }) {
        retryAutosaves()
      }
      let ended = { (unsaved: Unsaved) in unsaved.edit.id == draft.id && self.isKnown(unsaved) }
      refused.removeAll(where: ended)
      unstored.removeAll(where: ended)
      for unsaved in storing where unsaved.edit.id == draft.id {
        unsaved.wasSaved = ended(unsaved)
        unsaved.outdated = true
      }
      // Text that storage refused is offered only once it is known to have no Draft.
      if !isReplaced, unstored.contains(where: { $0.edit.id == draft.id }) { adopt([]) }
      guard let record = previous?[draft.id],
        !(refused + unstored + storing).contains(where: { $0.edit.id == draft.id })
      else { continue }
      if holders.hasText(record.version) {
        // It can be marked as orphaned, when the Drafts could not be read.
        previous?[draft.id] = nil
      } else if record.orphaned == true {
        continue
      } else if isReplaced || recovery(of: draft.id) == nil {
        previous?[draft.id] = nil
      } else {
        // Stored again, because a relaunch must know that its Draft is gone.
        unstored.append(Unsaved(record.version, base: record.base ?? draft))
        adopt([])
      }
    }
    // A text that ended needs no record any more.
    if !isReplaced, !gone.isEmpty, !holders.claims.isEmpty { adopt([]) }
  }

  func read() async throws -> (revision: Int, document: DraftDocument) {
    // A commit can fail during this read, which then does not tell about it.
    let (asked, commits, lost) = (unacknowledged, holders.unconfirmed.keys, holders.lost)
    let opened = try await vault.read()
    let document = try DraftDocument(opened.document)
    remember(opened.revision, document, since: lost)
    for commit in commits {
      if let before = holders.unconfirmed.removeValue(forKey: commit) {
        settle(before, in: document)
      }
    }
    if let asked, asked == unacknowledged {
      unacknowledged = nil
      committed?(opened.revision, document, true)
    }
    return (opened.revision, document)
  }

  /// What started before a lost write says nothing about it.
  private func remember(_ revision: Int, _ document: DraftDocument, since lost: Int) {
    guard lost == holders.lost, revision >= holders.known?.revision ?? revision else { return }
    holders.known = (revision, document)
  }

  /// Storage now, or what a list has read since the last lost write if storage cannot be read.
  func settled() async -> DraftDocument? {
    if let document = try? await read().document { return document }
    return holders.known?.document
  }

  /// The confirmed mailbox removals, whether or not the Drafts can be read. `DraftFailure.invalid`
  /// means that the stored record is damaged.
  func removals() async throws -> [ConfirmedRemoval] {
    try DraftDocument.removals(in: await vault.read().document)
  }

  /// The tokens that a commit consumes. It gets the records once they are read for the commit. Nil
  /// when only they can tell.
  typealias Consuming = ([(version: Draft, token: String)]?) -> Set<String>?

  // The closure may be replayed once, so it only changes the supplied document. Each attempt asks
  // again which records to consume, because another window can save meanwhile.
  func update<T>(
    consuming: Consuming = { _ in [] }, closingEmpty: (() -> EmptyDraftClose)? = nil,
    validating: (@MainActor () async throws -> Void)? = nil,
    _ change: (inout DraftDocument) throws -> T
  ) async throws -> (Int, T) {
    for attempt in 0...1 {
      let opened = try await read()
      try await validating?()
      var document = opened.document
      let result = try change(&document)
      let changed = opened.document.drafts.filter { !document.drafts.contains($0) }
      var consumed = consuming(nil)
      // Another window can need a record by the time it is read, so this replaces the first answer.
      if document.drafts != opened.document.drafts {
        consumed = try await outdatedRecords(changing: changed, in: document, consuming: consuming)
      } else if consumed == nil {
        consumed = consuming(tokens(of: try await records()))
      }
      // An identical peer Save can still leave this editor's older checkpoint to consume.
      if consumed?.isEmpty != false && document.drafts == opened.document.drafts
        && document.synced == opened.document.synced
        && NSDictionary(dictionary: document.delivery).isEqual(to: opened.document.delivery)
      {
        return (opened.revision, result)
      }
      let encoded = try document.encode()
      // A no-op Save can adopt the stored version while this commit waits
      // without changing its revision. Protect that version as well as Undo.
      let active = holders.editors.compactMap(\.value).filter(\.holdsAssets)
      let unsaved = holders.unsaved.compactMap(\.value)
      let openIDs = Set(active.map { $0.value.id } + unsaved.map(\.edit.id)).union(readers.keys)
      var held = Set(active.flatMap(\.retainedAssets))
      held.formUnion(unsaved.flatMap { $0.edit.assets + $0.base.assets }.map(\.id))
      for draft in opened.document.drafts where openIDs.contains(draft.id) {
        let assets = draft.assets.map(\.id)
        held.formUnion(assets)
        readers[draft.id]?.assets.formUnion(assets)
      }
      for pending in readers.values { held.formUnion(pending.assets) }
      let (asked, lost) = (unacknowledged, holders.lost)
      do {
        let revision = try await vault.commit(
          encoded.text, expected: opened.revision, keep: encoded.keep + held,
          consuming: consumed ?? [], closingEmpty: closingEmpty?())
        if closingEmpty != nil, revision == opened.revision { return (revision, result) }
        guard revision == opened.revision + 1 else { throw DraftFailure.invalid }
        remember(revision, document, since: lost)
        if let consumed { holders.editors.forEach { $0.value?.drop(consumed) } }
        for draft in document.drafts where !opened.document.drafts.contains(draft) {
          holders.learn(draft)
        }
        settle(changed, in: document)
        if asked == unacknowledged { unacknowledged = nil }
        committed?(revision, document, document.drafts != opened.document.drafts)
        return (revision, result)
      } catch DraftFailure.stale where attempt == 0 {
        continue
      } catch {
        let commit = UUID()
        unacknowledged = commit
        if !holders.accountEnded { holders.unconfirmed[commit] = changed }
        holders.known = nil
        holders.lost += 1
        throw error
      }
    }
    throw DraftFailure.stale
  }

  public func list(profile: String) async throws -> [DraftRevision] {
    let (revision, document) = try await read()
    let owned = try connections(of: document.drafts, ownedBy: profile)
    return document.drafts.filter { owned.contains($0.connection) }.map {
      DraftRevision(source: source, matchesEdit: true, number: revision, draft: $0)
    }
  }

  // Each list reads the owners again, because a mailbox can move between Profiles. A quarantined
  // connection has no owner, so no Profile shows its messages. A replaced registration refuses
  // every connection with the same error, but that and an unreadable owner say nothing about
  // whose messages these are, so they fail the list instead.
  func connections(of drafts: [Draft], ownedBy profile: String) throws
    -> Set<MailboxScope.Connection.ID>
  {
    try Set(drafts.map(\.connection)).filter {
      do { return try vault.profile($0) == profile } catch DraftFailure.stale
        where (vault as? any DeliveryOperations)?.isCurrent != false
      { return false }
    }
  }

  /// The messages that the Profile's Outbox lists.
  func listed(_ entries: [OutboxEntry], in profile: String) throws -> [OutboxEntry] {
    let owned = try connections(of: entries.map(\.draft), ownedBy: profile)
    return entries.filter {
      owned.contains($0.draft.connection)
        && ($0.unsubscribe == nil
          || ($0.unsubscribe?.profile == profile && $0.unsubscribe?.account == vault.accountID))
    }
  }

  /// What a mailbox's removal discards. `known` applies the answers that are not saved yet.
  public func unsent(
    of connection: MailboxScope.Connection.ID,
    known: @MainActor (OutboxEntry) -> OutboxEntry = { $0 }
  ) async throws -> UnsentMail {
    let document = try await read().document
    let entries = try document.entries.filter { $0.draft.connection == connection }
    let messages = try document.unsent(of: connection, known: known)
    do {
      let listed = try self.listed(entries, in: vault.profile(connection))
      var unsent = UnsentMail(messages, reviewable: !listed.isEmpty)
      // An unsubscribe request made before the mailbox changed Profile is the other Profile's.
      for entry in entries where !listed.contains(entry) {
        for index in unsent.messages.indices
        where unsent.messages[index].id == UnsentMail.Message(entry).id {
          unsent.messages[index].subject = nil
        }
      }
      return unsent
    } catch DraftFailure.stale {
      // No Profile lists the messages of a quarantined mailbox, so the question only counts them.
      var unsent = UnsentMail(messages)
      for index in unsent.messages.indices { unsent.messages[index].subject = nil }
      return unsent
    }
  }

  // A registration change retires the repository that opened an editor. Journal the unsaved
  // edits here, before any window lists recoveries, so the same question offers them back.
  // `replaced` may be replaced before it journals its own edits, so take over those as well.
  public func adopt(_ unsaved: [UnsavedDraft], replacing replaced: DraftRepository? = nil) {
    guard !holders.accountEnded else { return }
    let replaced = replaced.flatMap {
      $0 !== self && $0.vault.accountID == vault.accountID ? $0 : nil
    }
    if let replaced { latest = replaced.latest }
    latest.repository = self
    let earlier = [adopting, replaced?.adopting, discarding, replaced?.discarding]
    adopting = Task {
      for task in earlier { await task?.value }
      storing = refused + unstored
      refused = []
      unstored = []
      if let replaced {
        storing += replaced.refused + replaced.unstored
        replaced.refused = []
        replaced.unstored = []
        replaced.previous = nil
      }
      var claims = [String: Draft]()
      var unanswered = [Draft]()
      var needed = Set<RecordedText>()
      var (moved, unmoved) = ([RecordedText: Move](), Set<RecordedText>())
      // Another window can still have a text that this one replaced.
      let keepNeeded = { (first: Move, second: Move) in first.later == nil ? first : second }
      @MainActor func need(_ session: DraftSession) {
        let (id, texts) = (session.base.id, session.recordedTexts)
        needed.formUnion(texts)
        unmoved.formUnion(texts.filter { $0.id == id })
        var moves = [RecordedText: Move]()
        for text in texts where text.id != id { moves[text] = Move(copy: id) }
        if let (texts, later, accepted) = session.replacedTexts {
          let since = accepted ? later.updatedAt : .infinity
          for text in texts {
            moves[text] = Move(copy: id, later: later.recordedText?.digest, since: since)
          }
        }
        moved.merge(moves, uniquingKeysWith: keepNeeded)
      }
      @MainActor func add(_ text: Unsaved) {
        holders.unsaved.removeAll { $0.value == nil }
        holders.unsaved.append(WeakUnsaved(value: text))
        storing.append(text)
      }
      let unsaved = unsaved.filter { $0.session.repository.vault.accountID == vault.accountID }
      // A Save or Discard can still give its record to another one of these windows.
      for draft in unsaved { await draft.session.settle() }
      for draft in unsaved {
        defer { draft.session.adopted() }
        let (base, records) = (draft.session.base, draft.session.records)
        let (writes, texts) = (draft.session.unconfirmed, draft.session.recordedTexts)
        // Saved as a conflict copy or discarded, so the text of this window ended.
        if draft.session.discarded
          || draft.edit.map({ $0.id != base.id && !draft.hidesText }) == true
        {
          claims.merge(records) { $1 }
          unanswered += writes
          continue
        }
        guard let edit = draft.edit else {
          need(draft.session)
          if let text = draft.session.value.recordedText { needed.insert(text) }
          await offerCheckpoint(of: base.id)
          continue
        }
        let holders = draft.session.repository.holders
        let isUndone = draft.isUndone || base.sameContent(as: edit)
        let wasSaved = holders.hasText(edit)
        // A completed Save moved the base to this edit or to its conflict copy.
        let isStorable = base.id == edit.id && (isUndone || (try? edit.validate()) != nil)
        if !isStorable || draft.hidesText && (isUndone || wasSaved) {
          // Its last record can have text that this edit does not.
          need(draft.session)
          // Another window can have replaced or removed that record since.
          if let text = draft.session.newestRecord, text.id == base.id, !holders.hasText(text) {
            let recorded = Unsaved(text, base: base)
            recorded.wasRecorded = true
            add(recorded)
          }
        } else {
          claims.merge(records) { $1 }
          unanswered += writes.filter { !$0.sameContent(as: edit) }
        }
        guard isStorable, !isUndone else {
          if draft.hidesText { await offerCheckpoint(of: base.id) }
          continue
        }
        // A record does not say yet that its Draft is gone. A relaunch needs the older one until then.
        let isStored =
          records.values.contains { $0.id == edit.id }
          && !draft.session.repository.isOrphaned(edit)
        let text = Unsaved(edit, base: base, ids: isStored ? [edit.id] : draft.session.ids)
        text.wasSaved = wasSaved
        text.records = Set(records.filter { text.ids.contains($1.id) }.keys)
        text.recorded = texts.filter { text.ids.contains($0.id) }
        add(text)
      }
      // Only now, because each record can be the only copy of a text in any of these windows.
      holders.claims.merge(claims) { $1 }
      holders.unanswered += unanswered
      // The record of another window can have the same text.
      let isNeeded = { (version: Draft) in
        version.recordedText.map(needed.contains) == true
      }
      holders.claims = holders.claims.filter { !isNeeded($1) }
      holders.unanswered.removeAll(where: isNeeded)
      // A Discard meanwhile can have left the text of an older record to store.
      storing += unstored
      unstored = []
      // Another window can have the same text in the original.
      unmoved.formUnion(storing.compactMap(\.edit.recordedText))
      holders.moved.merge(moved.filter { !unmoved.contains($0.key) }, uniquingKeysWith: keepNeeded)
      if !holders.unanswered.isEmpty { _ = try? await records() }
      holders.unreported.formUnion(needed)
      await storeUnreported()
      // Storage could not be read, and a record there can be newer. The next try decides.
      let waits = { (text: Unsaved) in self.holders.unreported.contains { $0.id == text.edit.id } }
      unstored += storing.filter(waits)
      storing.removeAll(where: waits)
      // Text that its Draft never had goes first, because other text leaves the record that it needs.
      while let id = (storing.first { !isKnown($0) } ?? storing.first)?.edit.id {
        let texts = storing.filter { $0.edit.id == id }
        if await !store(texts) { refused += texts }
        storing.removeAll { $0.edit.id == id }
      }
      // Loading the recoveries tries again.
      if !holders.moved.isEmpty, (try? await readRecovery()) != nil { settleMoves() }
      await releaseRecords()
      // The account can end during this adoption, which then still shared what the windows had.
      if holders.accountEnded { accountEnded() }
    }
  }

  /// A record with the last text of an editor that could not report it stays as it is, unless its Draft
  /// is gone or a text of another window competes with it.
  private func storeUnreported() async {
    guard !holders.unreported.isEmpty, let records = try? await records() else { return }
    // Storage took the later text of a moved window after all. Another text can replace it from here on.
    for (text, move) in holders.moved where move.since == .infinity {
      guard let version = records[move.copy]?.version, version.recordedText?.digest == move.later
      else { continue }
      holders.moved[text]?.since = version.updatedAt
    }
    let all = storing
    storing.removeAll { text in
      guard text.wasRecorded, let record = records[text.edit.id], let token = record.token,
        holders.claims[token] == nil, isNew(record.version)
      else { return false }
      // The record of another window can have the same text from an earlier time. That only matters
      // against other text.
      return record.version.updatedAt >= text.edit.updatedAt
        || record.version.sameMessage(as: text.edit)
          && !all.contains {
            $0.edit.id == text.edit.id && !isKnown($0) && !$0.edit.sameMessage(as: text.edit)
          }
    }
    let competes = { (record: Recovery) in
      self.storing.contains { $0.edit.id == record.version.id && !self.isKnown($0) }
    }
    let needed = records.values.filter {
      ($0.orphaned != true || competes($0))
        && $0.version.recordedText.map(holders.unreported.contains) == true
    }
    if !needed.isEmpty {
      guard let document = try? await read().document else { return }
      for record in needed
      where isNew(record.version)
        && (competes(record) || !document.drafts.contains { $0.id == record.version.id })
      {
        storing.append(Unsaved(record.version, base: record.base ?? record.version))
      }
    }
    holders.unreported = []
  }

  /// Offers the text of an editor again that opened too late for its window. The repository that
  /// replaced this one saves it.
  public func takeBack(_ unsaved: UnsavedDraft?) {
    if let unsaved { latest.repository?.adopt([unsaved]) }
  }

  /// Waits until the adopted edits are saved. False when any of them is only in memory.
  public func finishAdopting() async -> Bool {
    await discarding?.value
    await latestAdoption()
    if !unstored.isEmpty || hasUnreported, !isReplaced {
      adopt([])
      await latestAdoption()
    }
    return refused.isEmpty && unstored.isEmpty && !hasUnreported
  }

  /// Storage could not be read, so a record may still have to say that its Draft is gone.
  private var hasUnreported: Bool { !isReplaced && !holders.unreported.isEmpty }

  // Another mailbox change can adopt more edits while this waits.
  private func latestAdoption() async {
    while let task = adopting {
      await task.value
      if adopting == task { adopting = nil }
    }
  }

  // A Draft has one recovery record, so journal only the newest of its texts. An older one could
  // replace newer text, now or in a retry. Text that the Draft has or had gives way to text that it
  // never had. False when the registration refused them.
  private func store(_ texts: [Unsaved]) async -> Bool {
    for text in texts { text.outdated = false }
    let opened: Result<DraftDocument, any Error>
    do { opened = .success(try await read().document) } catch { opened = .failure(error) }
    let saved = (try? opened.get())?.drafts.first { $0.id == texts.first?.edit.id }
    if let saved { holders.learn(saved) }
    let ranked = texts.sorted {
      isKnown($0) == isKnown($1) ? $0.edit.updatedAt < $1.edit.updatedAt : isKnown($0)
    }
    guard let unsaved = ranked.last else { return true }
    let (edit, base) = (unsaved.edit, unsaved.base)
    let isOutdated = { texts.contains(where: \.outdated) }
    do {
      // The record can have such text of another window, which is open or closed earlier.
      if isKnown(unsaved), givesWay(unsaved, to: try await records()[edit.id]) {
        if isOutdated() { return await store(texts) }
        return true
      }
      // The Draft can be gone. Text that it never had is offered anyway.
      if case .failure = opened, !unsaved.wasSaved { orphans.insert(edit.id) }
      let document = try opened.get()
      if let saved {
        orphans.remove(edit.id)
        if edit.sameContent(as: saved) { unsaved.wasSaved = true }
      } else {
        if unsaved.wasSaved, !document.removedElsewhere(edit.id) {
          // The record can have the text of a window that closed earlier.
          if let record = previous?[edit.id], holders.hasText(record.version) {
            previous?[edit.id] = nil
          }
          return true
        }
        orphans.insert(edit.id)
      }
      try await readRecovery()
      let token = try await record(edit, base: base)
      if isOutdated() { return await store(texts) }
      previous?[edit.id] = recovery(edit, base: base, token: token)
    } catch {
      if isOutdated() { return await store(texts) }
      // The device can unlock before a write that failed while it was locked returns.
      if error is LockedRecord || error as? SessionFailure == .locked
        || (vault as? any DeliveryOperations)?.isCurrent == false
      {
        return false
      }
      await offerCheckpoint(of: base.id)
      // The last one is offered.
      unstored += ranked
      offer(unsaved)
    }
    return true
  }

  /// A text that a conflict copy has, or that is offered for it, is not offered for the original too. Nor
  /// is one that its window replaced with later text of the copy. Its record there is only needed until
  /// the copy has one.
  private func settleMoves() {
    guard refused.isEmpty, storing.isEmpty, holders.unreported.isEmpty else { return }
    // The original can have to store its text again first.
    let waits = { (text: RecordedText) in
      self.unstored.contains { $0.edit.recordedText == text }
    }
    for (text, move) in holders.moved where !waits(text) {
      guard let record = recovery(of: text.id), let token = record.token, record.stored == nil,
        record.version.recordedText == text
      else { continue }
      var moved = record.version
      (moved.id, moved.conflict) = (move.copy, true)
      let offered = recovery(of: move.copy)?.version
      let digest = offered?.recordedText?.digest
      let isOffered =
        digest == text.digest
        || offered.map { digest == move.later || $0.updatedAt >= move.since } == true
      guard isOffered || holders.hasText(moved) else { continue }
      holders.claims[token] = record.version
      for unsaved in unstored where unsaved.edit.id == move.copy {
        let other = unsaved.edit.recordedText?.digest
        if other == text.digest || isOffered && other == digest { unsaved.records.insert(token) }
      }
    }
    holders.moved = holders.moved.filter { waits($0.key) }
  }

  /// Finds out who still needs the records of closed windows. A relaunch needs them for a text that is
  /// not stored yet. An open window that needs one takes it. The others are obsolete.
  private func settleClaims() {
    // A send without an answer can end in a repository that was replaced.
    let pending = holders.repositories.allObjects.flatMap { $0.refused + $0.unstored + $0.storing }
    let editors = holders.editors.compactMap(\.value)
    var settled = false
    for (token, version) in holders.claims
    where !pending.contains(where: { $0.needs(version, token: token) })
      && !editors.contains(where: { $0.awaitsAdoption(of: version) })
    {
      holders.claims[token] = nil
      settled = true
      if let editor = editors.first(where: { !$0.closed && $0.needsRecord(of: version) }) {
        editor.take(version, token: token)
        withdraw(token, of: version.id)
      } else {
        holders.obsolete[token] = version.id
      }
    }
    if settled { resumeAutosaves() }
  }

  /// Nothing offers this record any more. Its Draft can have other text that storage refused.
  private func withdraw(_ token: String, of id: Draft.ID) {
    for repository in holders.repositories.allObjects
    where repository.previous?[id]?.token == token {
      repository.previous?[id] = nil
      repository.unstored.filter { $0.edit.id == id }.forEach(repository.offer)
    }
  }

  /// Removes the records of closed windows that nothing needs.
  private func releaseRecords() async {
    settleClaims()
    for (token, id) in holders.obsolete {
      withdraw(token, of: id)
      do { try await vault.forget(id: id, token: token) } catch { continue }
      holders.obsolete[token] = nil
    }
  }

  /// A Draft has one record. Text that the Draft has or had leaves it to text of another window that
  /// the Draft never had.
  private func givesWay(_ unsaved: Unsaved, to record: Recovery?) -> Bool {
    guard isKnown(unsaved), let record, let token = record.token else { return false }
    return !holders.hasText(record.version)
      && (holders.claims[token] == nil || backsNewText(record.version, token: token))
  }

  /// Its Draft has or had this text.
  private func isKnown(_ unsaved: Unsaved) -> Bool {
    unsaved.wasSaved || holders.hasText(unsaved.edit)
  }

  /// A relaunch needs this record of a closed window for text that is not stored yet and that its
  /// Draft never had.
  private func backsNewText(_ version: Draft, token: String) -> Bool {
    (refused + unstored + storing).contains {
      !isKnown($0) && $0.needs(version, token: token)
    }
  }

  /// Its Draft has or had the recorded text, which leaves the record to text that it never had.
  func gives(_ recorded: Draft, wayTo edit: Draft) -> Bool {
    holders.hasText(recorded) && !holders.hasText(edit)
  }

  func isNew(_ edit: Draft) -> Bool { !holders.hasText(edit) }

  /// The same for an open window, whose own editor can have such text too.
  func givesWay(_ edit: Draft, of editor: DraftSession) -> Bool {
    guard holders.hasText(edit) else { return false }
    return editors.compactMap(\.value).contains {
      if $0 !== editor { $0.askEditor() }
      return $0.needsNewText(in: edit.id)
    } || holders.claims.contains { $1.id == edit.id && backsNewText($1, token: $0) }
  }

  // Its token is that of the older checkpoint on disk, if any, which the edit replaces.
  private func offer(_ unsaved: Unsaved) {
    let id = unsaved.edit.id
    let older = previous?[id]
    if givesWay(unsaved, to: older) { return }
    var offered = recovery(
      unsaved.edit, base: unsaved.base, token: older?.token ?? UUID().uuidString)
    offered.stored = older?.stored ?? older?.version
    offered.hasRecord = older?.hasRecord ?? false
    previous?[id] = offered
  }

  // A Discard that did not finish leaves the editor's last checkpoint on disk. Offer that.
  private func offerCheckpoint(of id: Draft.ID) async {
    if let records = try? await records() { previous?[id] = records[id] }
  }

  private func recovery(_ edit: Draft, base: Draft, token: String? = nil) -> Recovery {
    Recovery(version: edit, base: base, orphaned: isOrphaned(edit) ? true : nil, token: token)
  }

  private func isOrphaned(_ edit: Draft) -> Bool {
    orphans.contains(edit.id) && !holders.hasText(edit)
  }

  /// The Draft had this text and ended here with it, so nothing offers it again.
  func hasEnded(_ edit: Draft) -> Bool {
    orphans.contains(edit.id) && holders.hasText(edit)
  }

  private func record(_ edit: Draft, base: Draft) async throws -> String {
    let recovery = recovery(edit, base: base)
    let document = String(decoding: try JSONEncoder().encode(recovery), as: UTF8.self)
    let write = { [vault] in
      try await vault.journal(id: edit.id, document: document, assets: edit.assets.map(\.id))
    }
    guard recovery.orphaned == true else { return try await write() }
    let orphaning = Task { try await write() }
    holders.orphaning.append(orphaning)
    defer { holders.orphaning.removeAll { $0 == orphaning } }
    return try await orphaning.value
  }

  private func loadRecovery() async throws {
    var retried = false
    repeat {
      await latestAdoption()
      // Unlocking the device keeps this repository. Journal the edits before anyone answers for
      // their older checkpoints.
      if !refused.isEmpty || hasUnreported {
        guard !retried, !isReplaced else { throw DraftFailure.stale }
        retried = true
        adopt([])
        continue
      }
      try await readRecovery()
      settleMoves()
    } while adopting != nil
  }

  private func readRecovery() async throws {
    guard previous == nil else { return }
    var records = try await records()
    if !holders.claims.isEmpty {
      await releaseRecords()
      records = try await self.records()
    }
    guard !holders.accountEnded else { throw DraftFailure.stale }
    guard previous == nil else { return }
    previous = records
    unstored.forEach(offer)
  }

  private func records() async throws -> [Draft.ID: Recovery] {
    let entries = try await vault.recoveries()
    var records = [Draft.ID: Recovery]()
    for entry in entries where holders.obsolete[entry.token] == nil {
      let data = Data(entry.document.utf8)
      let recovery =
        (try? decodeDraftValue(Recovery.self, data))
        ?? (try? decodeDraftValue(Draft.self, data)).map { Recovery(version: $0, base: nil) }
      guard var recovery, recovery.version.id == entry.id,
        recovery.base == nil || recovery.base?.id == entry.id
      else { continue }
      do {
        try recovery.version.validate()
        try recovery.base?.validate()
      } catch { continue }
      recovery.token = entry.token
      records[entry.id] = recovery
      if holders.unanswered.contains(recovery.version) {
        holders.claims[entry.token] = recovery.version
      }
    }
    holders.unanswered = []
    return records
  }

  // A peer tombstone can commit before an editor checkpoints under its new
  // identity. Keep the acknowledged edit recoverable against its original
  // base. Saving it preserves a conflict instead of resurrecting the deletion.
  // The same goes for text that outlived a Discard in another window here.
  private func recoverable(_ record: Recovery, in document: DraftDocument, profile: String)
    -> (version: Draft, base: Draft)?
  {
    let id = record.version.id
    let stored = document.drafts.first { $0.id == id }
    if let stored {
      guard !record.version.sameContent(as: stored) else { return nil }
    } else {
      guard
        document.removedElsewhere(id)
          || record.orphaned == true && !holders.hasText(record.version)
      else { return nil }
    }
    // Another window can have saved a sender that the edit and its base do not have.
    guard let home = stored ?? record.base, (try? vault.profile(home.connection)) == profile
    else { return nil }
    // False when that sender was removed or moved to another Profile. The edit stays with its Draft.
    func keepsSender(_ draft: Draft) throws -> Bool {
      guard draft.connection != home.connection else { return true }
      return try vault.profile(draft.connection) == profile && vault.isConnected(draft.connection)
    }
    var version = record.version
    var base = record.base ?? home
    do {
      if try !keepsSender(version) { version.returnSender(to: home) }
      if try !keepsSender(base) {
        // Save must still see a signature that another window edited as a change.
        base.returnSender(to: home, withSignature: home.signatureEdit == .unedited)
      }
    } catch { return nil }
    return (version, base)
  }

  public func recovered(profile: String) async throws -> [Draft] {
    try await loadRecovery()
    let document = try await read().document
    return previous?.keys.compactMap { id in
      recovery(of: id).flatMap { recoverable($0, in: document, profile: profile)?.version }
    } ?? []
  }

  private func recovery(of id: Draft.ID) -> Recovery? {
    guard let record = previous?[id] else { return nil }
    if let token = record.token {
      if Self.discarded.contains(token) { return nil }
      // It is only kept until a later text is stored, which is offered instead.
      if holders.claims[token] != nil, record.stored == nil { return nil }
    }
    return record
  }

  public func open(id: Draft.ID, profile: String, restoring: Bool = false) async throws
    -> DraftSession
  {
    try await loadRecovery()
    readers[id, default: PendingReads()].count += 1
    defer { finishRead(id) }
    let document = try await read().document
    let base: Draft
    let value: Draft
    var checkpoint: (version: Draft, token: String)?
    var earlier = [(version: Draft, token: String)]()
    if restoring {
      guard let recovery = recovery(of: id),
        let found = recoverable(recovery, in: document, profile: profile)
      else { throw DraftFailure.stale }
      (value, base) = found
      if recovery.hasRecord {
        checkpoint = recovery.token.map { (recovery.stored ?? value, $0) }
      }
      if recovery.orphaned == true, !document.drafts.contains(where: { $0.id == id }) {
        orphans.insert(id)
      }
      // The person chose this text, so it is new again, also if the Draft had it before.
      holders.texts[id]?.subtract(value.fingerprints)
      document.drafts.filter { $0.id == id }.forEach(holders.learn)
      previous?[id] = nil
      let texts = unstored.filter { $0.edit.id == id }
      unstored.removeAll { $0.edit.id == id }
      // Also the records of the Drafts that this text moved from.
      for (token, version) in holders.claims where token != checkpoint?.token {
        let needs = { (text: Unsaved) in text.needs(version, token: token) }
        if texts.contains(where: needs), !unstored.contains(where: needs) {
          earlier.append((version, token))
          if previous?[version.id]?.token == token { previous?[version.id] = nil }
        }
      }
    } else {
      guard let stored = document.drafts.first(where: { $0.id == id }),
        try vault.profile(stored.connection) == profile
      else { throw DraftFailure.stale }
      // A crash between saving and removing a checkpoint may leave a redundant record.
      if let record = recovery(of: id) {
        guard record.version.sameContent(as: stored) else { throw DraftFailure.busy }
        checkpoint = record.token.map { (stored, $0) }
        previous?[id] = nil
        unstored.removeAll { $0.edit.id == id }
      }
      base = stored
      value = stored
      holders.learn(stored)
    }
    // The editor needs them from here on.
    for record in earlier + [checkpoint].compactMap(\.self) { holders.claims[record.token] = nil }
    let editor = DraftSession(
      self, profile: profile, base: base, value: value, checkpoint: checkpoint, found: earlier)
    editors.removeAll { $0.value == nil }
    editors.append(WeakEditor(value: editor))
    holders.editors.removeAll { $0.value == nil }
    holders.editors.append(WeakEditor(value: editor))
    return editor
  }

  public func create(_ draft: Draft, profile: String) async throws -> DraftRevision {
    try draft.validate()
    let (revision, _) = try await update { document in
      guard try vault.profile(draft.connection) == profile,
        !document.drafts.contains(where: { $0.id == draft.id }),
        !document.synced.contains(where: { $0.id == draft.id }),
        try !document.hasDelivery(draft.id)
      else { throw DraftFailure.stale }
      document.drafts.append(draft)
    }
    scheduleSync()
    return DraftRevision(source: source, matchesEdit: true, number: revision, draft: draft)
  }

  func save(
    _ edit: Draft, base: Draft, profile: String, consuming: Consuming,
    policy: DraftSession.SavePolicy
  ) async throws -> DraftRevision {
    try edit.validate()
    readers[edit.id, default: PendingReads()].count += 1
    defer { finishRead(edit.id) }
    let (revision, saved) = try await update(consuming: consuming) { document -> Draft in
      guard edit.id == base.id, try vault.profile(edit.connection) == profile,
        try vault.profile(base.connection) == profile
      else { throw DraftFailure.stale }
      if let index = document.drafts.firstIndex(where: { $0.id == edit.id }) {
        let current = document.drafts[index]
        guard try vault.profile(current.connection) == profile else { throw DraftFailure.stale }
        if current.sameContent(as: edit) { return current }
        // An unchanged Save may follow another window. The open composer must never adopt unseen edits.
        if base.sameContent(as: edit) {
          guard policy == .allowAdoption else { throw DraftFailure.stale }
          return current
        }
        if current.sameContent(as: base) {
          document.drafts[index] = edit
          return edit
        }
      }
      // A peer may already have admitted this Draft. A new ID would bypass its delivery claim.
      guard policy != .send, !base.sameContent(as: edit) else { throw DraftFailure.stale }
      let copy = edit.copyForConflict()
      document.drafts.append(copy)
      return copy
    }
    scheduleSync()
    return DraftRevision(
      source: source, matchesEdit: saved.sameContent(as: edit), number: revision, draft: saved)
  }

  func discard(
    _ base: Draft, profile: String, consuming: Consuming,
    ifLastEditor editor: DraftSession?
  ) async throws {
    let closingEmpty = editor.map { editor in { editor.emptyClose } }
    _ = try await update(consuming: consuming, closingEmpty: closingEmpty) { document in
      guard try vault.profile(base.connection) == profile else { throw DraftFailure.stale }
      // An empty Close must leave the stored base available to recover another window's edits.
      if let editor, readers[base.id] != nil || otherEditor(of: base.id, besides: editor) != nil {
        return
      }
      document.drafts.removeAll { $0.sameContent(as: base) }
    }
    scheduleSync()
  }

  /// Deletes the Drafts that are still as the person saw them, and returns their IDs. One that
  /// changed, or that a composer has open or left unsaved text of, stays.
  package func discard(_ drafts: [Draft], profile: String) async throws -> Set<Draft.ID> {
    try await loadRecovery()
    return try await delete { document in
      let unchanged = drafts.filter { draft in
        (try? vault.profile(draft.connection)) == profile && !isOpen(draft.id)
          && recovery(of: draft.id)?.version.sameContent(as: draft) != false
          && document.drafts.contains { $0.id == draft.id && $0.sameContent(as: draft) }
      }
      let deleted = Set(unchanged.map(\.id))
      document.drafts.removeAll { deleted.contains($0.id) }
      return deleted
    }
  }

  /// Saves the deletion that `change` makes and returns the IDs it deleted. If the reply is lost,
  /// saved storage tells whether the deletion went through.
  @discardableResult
  func delete(_ change: (inout DraftDocument) throws -> Set<Draft.ID>) async throws
    -> Set<Draft.ID>
  {
    var deleted = Set<Draft.ID>(), before: DraftDocument?
    do {
      _ = try await update { document in
        deleted = []
        before = document
        deleted = try change(&document)
      }
    } catch {
      guard !deleted.isEmpty, let messages = try before?.messages else { throw error }
      let save = UnconfirmedSave(
        deleted: messages.filter { deleted.contains($0.id) }, known: Set(messages.map(\.id)))
      guard let document = try? await read().document else { throw save }
      guard try save.isSaved(in: document) else { throw error }
    }
    scheduleSync()
    return deleted
  }

  func journal(_ edit: Draft, base: Draft, profile: String) async throws -> String {
    writes[edit.id, default: (0, 0)].started += 1
    writes[edit.id]?.running += 1
    defer { writes[edit.id]?.running -= 1 }
    guard try vault.profile(edit.connection) == profile,
      try vault.profile(base.connection) == profile,
      recovery(of: edit.id) == nil
    else { throw DraftFailure.stale }
    return try await record(edit, base: base)
  }

  /// The recovery record, or an empty token without a record that anyone needs. Nil when a window
  /// writes it meanwhile. `hides` means that a relaunch would not offer its text, because the
  /// record does not say yet that the Draft is gone.
  func idleRecord(of id: Draft.ID) async throws
    -> (token: String, version: Draft?, hides: Bool)?
  {
    let before = writes[id, default: (0, 0)]
    guard
      let record = try await vault.recoveries().first(where: {
        $0.id == id && holders.obsolete[$0.token] == nil
      })
    else {
      return isIdle(id, since: before) ? ("", nil, false) : nil
    }
    let saved = try? decodeDraftValue(Recovery.self, Data(record.document.utf8))
    guard isIdle(id, since: before) else { return nil }
    if let saved, hasEnded(saved.version) { return ("", nil, false) }
    let hides = saved.map { $0.orphaned != true && isOrphaned($0.version) } ?? false
    return (record.token, saved?.version, hides)
  }

  private func isIdle(_ id: Draft.ID, since before: (started: Int, running: Int)) -> Bool {
    before.running == 0 && before.started == writes[id, default: (0, 0)].started
  }

  /// The recovery records of a Draft and of the Drafts it moved from.
  func recorded(_ ids: Set<Draft.ID>) async throws -> [(version: Draft, token: String)] {
    tokens(of: try await records()).filter { ids.contains($0.version.id) }
  }

  private func tokens(of records: [Draft.ID: Recovery]) -> [(version: Draft, token: String)] {
    records.values.compactMap { record in record.token.map { (record.version, $0) } }
  }

  /// Tells the other windows which of their failed writes storage kept, before this one replaces them.
  func confirmWrites(of id: Draft.ID, besides editor: DraftSession) async {
    let others = editors.compactMap(\.value).filter {
      $0 !== editor && $0.unconfirmed.contains { $0.id == id }
    }
    guard !others.isEmpty, let records = try? await recorded([id]) else { return }
    for other in others { other.confirmStored(records) }
  }

  /// This window writes the text now, so a record with it is no longer the write of another one.
  func claim(_ edit: Draft, for editor: DraftSession) {
    replaceRecords(with: edit, of: editor)
    for other in editors.compactMap(\.value) where other !== editor { other.disclaim(edit) }
  }

  /// Whether a window has the Draft open or still has unsaved text of it, or opens it now.
  func isOpen(_ id: Draft.ID) -> Bool {
    readers[id] != nil
      || editors.lazy.compactMap(\.value).contains { $0.holdsText && $0.value.id == id }
  }

  /// The record belongs to an open window.
  func isHeld(_ token: String) -> Bool {
    editors.compactMap(\.value).contains { !$0.closed && $0.records[token] != nil }
  }

  /// A Draft has one record. A window with other text writes its own again later.
  func replaceRecords(with edit: Draft, of editor: DraftSession) {
    for other in editors.compactMap(\.value) where other !== editor { other.loseRecord(to: edit) }
  }

  /// Another window that needs the record of this version.
  func otherEditor(needing version: Draft, besides editor: DraftSession) -> DraftSession? {
    editors.lazy.compactMap(\.value).first {
      $0 !== editor && $0.holdsText && $0.needsRecord(of: version)
    }
  }

  /// Takes what a closed window could not remove. Nothing offers it, and the next commit, retry or
  /// removal of a mailbox tries again.
  func take(_ records: [String: Draft], writes: [Draft]) {
    guard !holders.accountEnded else { return }
    holders.claims.merge(records) { $1 }
    holders.unanswered += writes
    settleClaims()
  }

  /// The newest text of a Draft goes first when several windows retry. `stored` is its record.
  func hasNewerRetry(than edit: Draft, besides editor: DraftSession, stored: Draft?) -> Bool {
    editors.compactMap(\.value).contains {
      $0 !== editor && $0.retriesNewer(than: edit, stored: stored)
    }
  }

  /// Whether another window may need the record of this version.
  func mayBeShared(
    _ version: Draft, besides editor: DraftSession, replacing edit: Draft? = nil
  ) -> Bool {
    editors.compactMap(\.value).contains {
      $0 !== editor && $0.holdsText
        && ($0.closed ? $0.shares(version) : $0.mayShare(version, replacing: edit))
    }
  }

  /// Tries again the autosaves and cleanups that storage refused, in every open composer.
  func retryAutosaves() {
    if !holders.unreported.isEmpty { latest.repository?.adopt([]) }
    Task {
      if !holders.unanswered.isEmpty { _ = try? await records() }
      await releaseRecords()
      for editor in await editorsToRetry() {
        Task { try? await editor.checkpoint(retrying: true) }
      }
    }
  }

  /// A window no longer needs the record of its Draft, which another one waits to write or remove.
  func resumeAutosaves() {
    let waits = editors.compactMap(\.value).contains {
      !$0.closed && ($0.gaveWay || $0.hasLeftRecord)
    }
    if waits { retryAutosaves() }
  }

  /// An editor that cannot report its text holds up autosaves. It does not tell when it can again.
  func askEditorsAgain() {
    guard asking == nil,
      editors.contains(where: { $0.value?.closed == false && $0.value?.hidesText == true })
    else { return }
    asking = Task { [weak self, delay = autosaveDelay] in
      try? await Task.sleep(for: delay)
      self?.asking = nil
      self?.resumeAutosaves()
    }
  }

  /// Collects the text of every editor before the first retry, because a retry must know what the
  /// other windows have. A cleanup that is still due must not write that text, so wait for it. A
  /// window can open meanwhile.
  func editorsToRetry() async -> [DraftSession] {
    while let cleanup = editors.lazy.compactMap(\.value?.cleanup).first { await cleanup.value }
    return editors.compactMap(\.value).filter { !$0.closed && $0.collectForRetry() }
  }

  private func otherEditor(of id: Draft.ID, besides editor: DraftSession) -> DraftSession? {
    editors.lazy.compactMap(\.value).first {
      $0 !== editor && $0.holdsText && $0.value.id == id
    }
  }

  public func discardRecovery(id: Draft.ID, profile: String) async throws {
    try await loadRecovery()
    guard !isReplaced, let record = recovery(of: id), let token = record.token
    else { throw DraftFailure.stale }
    Self.discarded.insert(token)
    let prior = discarding
    let discard = Task { try await self.discard(record, token: token, profile: profile) }
    discarding = Task {
      await prior?.value
      _ = await discard.result
    }
    try await discard.value
  }

  private func discard(_ record: Recovery, token: String, profile: String) async throws {
    let id = record.version.id
    do {
      guard recoverable(record, in: try await read().document, profile: profile) != nil else {
        throw DraftFailure.stale
      }
      // New Message stores an empty Draft before its first edit, so the recovery held
      // everything. Remove that Draft with the record unless another window still has it.
      if let base = record.base, base.isBlank {
        _ = try await update(consuming: { _ in [token] }, closingEmpty: { (id, [token]) }) {
          document in
          guard !isOpen(id) else { return }
          document.drafts.removeAll { $0.sameContent(as: base) }
        }
        scheduleSync()
      }
      try await vault.forget(id: id, token: token)
      unstored.removeAll { $0.edit.id == id }
      await releaseRecords()
      for repository in holders.repositories.allObjects
      where repository.previous?[id]?.token == token { repository.previous?[id] = nil }
    } catch {
      Self.discarded.remove(token)
      throw error
    }
  }

  func follow(_ original: Draft, to copy: Draft) {
    for editor in editors { editor.value?.follow(original, to: copy) }
  }

  /// Fetches the Drafts of other devices and publishes this device's own. After a failure, the
  /// local Drafts stay until the next request.
  package func requestSync() {
    guard automaticSync else { return }
    Task {
      // iOS can suspend the app during a pass, which then fails. A request must not join that pass.
      _ = await synchronizing?.result
      try? await synchronize()
    }
  }

  func scheduleSync() {
    guard automaticSync else { return }
    scheduled?.cancel()
    scheduled = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(2))
        self?.scheduled = nil
        try await self?.synchronize()
      } catch {
        // Offline saves stay durable for the next lifecycle request.
      }
    }
  }
}
