import Foundation
import MailDomain
import Observation

/// An editor's last text, kept while a registration change replaces its repository.
public struct UnsavedDraft {
  let session: DraftSession
  /// Nil when the editor was being discarded. The next repository still waits for that Discard.
  let edit: Draft?
  /// The editor had no unsaved text. A Save can still take over a newer version after that.
  let isUndone: Bool
  /// The editor held text that it could not report.
  let hidesText: Bool
}

// One open composer. Only explicit Save commits the authored version. The first
// edit starts the journal deadline, so continuous typing cannot postpone it.
@Observable @MainActor public final class DraftSession {
  public private(set) var value: Draft {
    didSet {
      assistance?.draftChanged(
        bodyChanged: oldValue.id == value.id && oldValue.connection == value.connection
          && oldValue.body != value.body)
    }
  }
  public private(set) var assistance: AssistanceSession?

  package func connect(_ settings: AssistanceSettings, current: @escaping @MainActor () -> Bool) {
    assistance?.cancel()
    guard repository.vault.accountID == settings.accountID else { assistance = nil; return }
    assistance = settings.session(profile: profile) { [weak self] in
      guard let self, !closed, !busy else { return false }
      return (try? repository.vault.profile(value.connection)) == profile
    }
    assistance?.editorCurrent = current
  }

  public private(set) var closed = false
  /// Closed by `retire`, so its edit may still have to be journaled.
  private var retired = false
  var holdsAssets: Bool { !closed || retired }
  /// The Discard during which `retire` closed it is stored, so nothing of it is left to keep.
  private(set) var discarded = false
  /// Open, or closed by `retire` with text that the next repository still has to store.
  var holdsText: Bool { !closed || retired && !discarded && (changed || hidesText) }
  /// The text that this window still needs. Of an editor that cannot report its text, only its
  /// records tell, unless the window has text that the Draft never had.
  private var text: Draft? {
    guard holdsText else { return nil }
    if hidesText, !hasNewText, let newestRecord { return newestRecord }
    return changed ? value : nil
  }

  /// Another window can have left an older record to this one later. Text that the Draft has or had
  /// gives way to text that it never had. After a move, the text belongs to the conflict copy.
  private var newestRecord: Draft? {
    let versions = (checkpoints + found).map(\.version) + [shared].compactMap(\.self)
    let current = versions.filter { $0.id == value.id }
    var newest = (current.isEmpty ? versions : current).max {
      let (isNew, isNextNew) = (repository.isNew($0), repository.isNew($1))
      return isNew == isNextNew ? $0.updatedAt < $1.updatedAt : isNextNew
    }
    newest?.id = value.id
    newest?.conflict = value.conflict
    return newest
  }

  /// What stands for the text of an editor that could not report it before its window closed. What
  /// storage did with it does not matter, because the next repository stores it again.
  var newestText: Draft? {
    var text = lastWrite
    text?.id = value.id
    text?.conflict = value.conflict
    return text
  }

  /// The text that a retry of this window stores while storage has that record. Another window can have
  /// recorded a text of this one later, or storage kept a write without a reply.
  private func text(stored: Draft?) -> Draft? {
    if hidesText, !hasNewText, let stored, hasRecorded(stored) { return stored }
    return text
  }

  private var hasNewText: Bool { changed && repository.isNew(value) }

  /// The next repository has its edit and its records from here on.
  func adopted() { retired = false }

  /// The next repository still has to find out what this closed window needs.
  func awaitsAdoption(of version: Draft) -> Bool { retired && ids.contains(version.id) }

  func awaitsAdoption(holding record: Recovery) -> Bool {
    retired && has(record)
  }

  /// This window wrote or was given the record, also when the reply to the write was lost.
  func has(_ record: Recovery) -> Bool {
    record.token.map(records.keys.contains) == true || unconfirmed.contains(record.version)
  }

  func take(_ version: Draft, token: String) {
    found.append((version, token))
    learnText(of: version)
  }

  /// A commit removed these records, so this window can no longer leave one to another.
  func drop(_ tokens: Set<String>) {
    checkpoints.removeAll { tokens.contains($0.token) }
    found.removeAll { tokens.contains($0.token) }
  }

  // A restored Draft keeps its ID, so compare the saved version too.
  public func isEditing(_ draft: Draft) -> Bool { !closed && base.sameContent(as: draft) }

  let repository: DraftRepository
  private let profile: String
  private(set) var base: Draft
  /// Set by the composer. Takes the text that only its editor holds. Returns false when it cannot.
  @ObservationIgnored package var collectText: (() -> Bool)?
  /// The editor holds text that it could not report.
  private(set) var hidesText = false
  private var timer: Task<Void, Never>?
  private var writing: Task<Void, Error>?
  private var busy = false
  private var discarding = false
  private var waiting = [CheckedContinuation<Void, Never>]()
  private var pendingMoves = [(Draft, Draft)]()
  /// The Draft and the ones it moved from since the last Save. Their records can still have this
  /// window's text.
  private(set) var ids: Set<Draft.ID>
  private var checkpoints = [(version: Draft, token: String)]()
  /// Records that storage kept without a reply. Only the cleanup removes them, because another window
  /// can need them by then.
  private var found = [(version: Draft, token: String)]()
  /// Writes without a reply. Storage may have kept the record of one of them.
  private(set) var unconfirmed = [Draft]()
  /// The texts of all writes that failed since the last one that storage took. Another window can have
  /// recorded one of them, which is then what a relaunch has of this window.
  private(set) var failed = Set<RecordedText>()
  /// The text of this window that the record of another window had. That window can replace or remove
  /// its record without this one.
  private var shared: Draft?
  /// The newest text that this window gave to storage or shares with a record that it was given, with
  /// the time of this window. Also if storage refused it or did not reply.
  private var lastWrite: Draft?
  /// Its edit has no record, because the only one is another window's or storage refused the write.
  private(set) var gaveWay = false
  private var staged = [String: DraftAsset]()
  private var imports = Set<String>()
  private(set) var retainedAssets: Set<String>

  init(
    _ repository: DraftRepository, profile: String, base: Draft, value: Draft,
    checkpoint: (version: Draft, token: String)?, found: [(version: Draft, token: String)] = [],
    unconfirmed: [Draft] = []
  ) {
    self.repository = repository
    self.profile = profile
    self.base = base
    self.value = value
    ids = Set([value.id] + found.map(\.version.id))
    retainedAssets = Set((base.assets + value.assets).map(\.id))
    if let checkpoint { checkpoints.append(checkpoint) }
    self.found = found
    self.unconfirmed = unconfirmed
    guard changed else { return }
    repository.learnDate(of: value)
    if !records.isEmpty || !unconfirmed.isEmpty { lastWrite = value }
  }

  public func edit(_ draft: Draft) throws {
    guard draft.id == value.id else { throw DraftFailure.stale }
    // A clock that was set back can repeat the time of the last edit here, after a later one elsewhere.
    let isNew =
      draft.updatedAt != value.updatedAt
      || !draft.sameContent(as: value) && repository.hasLaterEdit(than: draft)
    try apply(isNew && !draft.sameContent(as: base) ? repository.dated(draft) : draft)
  }

  private func apply(_ draft: Draft) throws {
    guard !closed, !busy, try repository.vault.profile(draft.connection) == profile
    else { throw DraftFailure.stale }
    try draft.validate()
    retainedAssets.formUnion(draft.assets.map(\.id))
    value = draft
    staged = staged.filter { draft.assets.contains($0.value) }
    guard timer == nil else { return }
    timer = Task { [weak self, delay = repository.autosaveDelay] in
      do {
        try await Task.sleep(for: delay)
        try await self?.checkpoint()
      } catch {
        // Keep the edit for the next checkpoint or explicit save.
      }
    }
  }

  // Also called on foreground return. Queue writes in edit order, including
  // forgetting an edit undone while its checkpoint was still writing.
  public func checkpoint() async throws { try await checkpoint(retrying: false) }

  /// The due autosave of an undone edit. It only cleans up.
  var cleanup: Task<Void, Never>? { closed || busy || changed ? nil : timer }

  /// Takes the text of the editor. Returns whether this window has to retry its autosave, or the
  /// cleanup of an undone edit.
  func collectForRetry() -> Bool {
    let due = timer != nil
    ask()
    let hasRecord =
      !(checkpoints.isEmpty && found.isEmpty && unconfirmed.isEmpty && failed.isEmpty)
    // A due autosave writes the collected text too.
    guard !due, changed || hasRecord else { return false }
    // Collected text is not new typing. The retry writes it.
    timer?.cancel()
    timer = nil
    return true
  }

  /// Every window that waited for this editor can go on once it can report its text, also when its
  /// text is the same. A closed editor already gave its last text.
  private func ask() {
    guard !closed else { return }
    let hidText = hidesText
    hidesText = collectText?() == false
    if hidText, !hidesText { repository.retryAutosaves() }
  }

  /// Whether the editor has text that this window does not have, or did not have yet.
  private func findsText() -> Bool {
    let known = value
    ask()
    return hidesText || !value.sameContent(as: known)
  }

  func checkpoint(retrying: Bool) async throws {
    guard !closed, !busy else { throw DraftFailure.stale }
    // Typing since the retry began has its own autosave.
    if retrying, timer != nil { return }
    followPending()
    var retrying = retrying
    if !retrying, !hasNewText {
      // The record can be all that there is of text that only the editor has. That is no new typing.
      retrying = findsText()
    }
    timer?.cancel()
    timer = nil
    let prior = writing
    let task = Task { [base, value, retrying] in
      _ = await prior?.result
      try await writeCheckpoint(value, base: base, retrying: retrying)
      // Typing during the retry can restore the text that it just replaced or removed, so write that
      // at once, by the rules of a retry. The due autosave stays as a second attempt.
      if retrying, timer != nil, changed, self.value.id == value.id,
        !self.value.sameContent(as: value),
        value.sameContent(as: base) || checkpoints.last?.version.sameContent(as: value) == true
      {
        try? await writeCheckpoint(self.value, base: self.base, retrying: true)
      }
    }
    writing = task
    defer { if writing == task { writing = nil } }
    try await task.value
  }

  /// Stop editing without saving. A Draft that the user is discarding has no edit to keep.
  package func retire(_ edit: Draft, hidesText: Bool = false) -> UnsavedDraft? {
    guard !closed else { return nil }
    closed = true
    retired = true
    timer?.cancel()
    // The editor can have text that it did not report before.
    let edit = edit.sameContent(as: value) ? edit : repository.dated(edit)
    if edit.id == value.id { value = edit }
    self.hidesText = hidesText
    return UnsavedDraft(
      session: self, edit: discarding ? nil : edit, isUndone: base.sameContent(as: edit),
      hidesText: hidesText)
  }

  /// For an editor that no window shows yet.
  public func retire() -> UnsavedDraft? { retire(value) }

  // A Save or checkpoint that started before `retire` still decides what is left to keep.
  func settle() async {
    if busy { await withCheckedContinuation { waiting.append($0) } }
    _ = await writing?.result
  }

  private func writeCheckpoint(_ edit: Draft, base: Draft, retrying: Bool = false) async throws {
    let before = needed
    // Only now, because a write that fails again still needs the record.
    defer {
      resumeOthers(after: before)
      repository.askEditorsAgain()
    }
    await confirmWrites()
    var edit = edit
    // A retry can store an older text again, also with the time of another window.
    let isOwn = !(retrying && hidesText && !hasNewText)
    if !isOwn {
      // Storage may have kept newer text than the last record that this window knows.
      gaveWay = changed
      guard unconfirmed.isEmpty, let record = try await repository.idleRecord(of: edit.id)
      else { return }
      // Storing the recorded text again tells a relaunch that its Draft is gone.
      if let text = text(stored: record.version), text.id == edit.id { edit = text }
    }
    let differs = !edit.sameContent(as: base)
    // Input can have started since, also after the person undid this text or went back to an older one.
    // The record stays until the editor can report it.
    let isCurrent = value.sameContent(as: edit)
    if !retrying, !(differs && isCurrent && hasNewText), findsText() {
      gaveWay = differs
      return
    }
    gaveWay = differs && repository.givesWay(edit, of: self)
    let ended = repository.hasEnded(edit)
    let changed = differs && !ended && !gaveWay
    var isStored = false
    if changed, retrying {
      // The record of a window can be in the way until that window no longer needs it.
      gaveWay = true
      let retry = try await retry(edit)
      guard retry != .waits else { return }
      gaveWay = retry == .isShared || !value.sameContent(as: edit)
      isStored = retry != .writes
      // Only the record of the other window has the text of this one from here on.
      if retry == .isShared, let text = edit.recordedText {
        failed.insert(text)
        shared = edit
        if isOwn { learnWrite(of: edit) }
      }
    }
    if changed, !isStored {
      repository.claim(edit, for: self)
      if !unconfirmed.contains(edit) { unconfirmed.append(edit) }
      if let text = edit.recordedText { failed.insert(text) }
      if isOwn { learnWrite(of: edit) }
      let token: String
      do {
        token = try await repository.journal(edit, base: base, profile: profile)
      } catch let record as LockedRecord {
        unconfirmed.removeAll { $0.id == edit.id }
        found.append((edit, record.token))
        throw SessionFailure.locked
      } catch {
        // The record of another window can be all that storage has, so try again once that one is gone.
        gaveWay = true
        throw error
      }
      // Two writes can overlap. The one that completes last has the record.
      repository.replaceRecords(with: edit, of: self)
      unconfirmed.removeAll { $0.id == edit.id }
      (failed, shared) = ([], nil)
      found.removeAll { $0.version.id == edit.id }
      checkpoints.removeAll { $0.version.id == edit.id }
      checkpoints.append((edit, token))
    }
    // A move during this write still needs the old record until its replacement is durable.
    guard value.id == edit.id else { return }
    if changed {
      try? await clearCheckpoints(keeping: edit.id, retrying: retrying ? edit : nil)
      // Another window can have left the record of the original to this one.
      if !isStored, ids.count > 1 { repository.resumeAutosaves() }
    } else {
      if !differs || ended, !hidesText { (failed, shared, lastWrite) = ([], nil, nil) }
      do { try await clearCheckpoints(retrying: retrying ? edit : nil) } catch {
        // Nothing of an ended text is left to keep. The next change tries again.
        if !ended { throw error }
      }
      // A retry would repeat itself.
      if !retrying, gaveWay || !self.changed { repository.resumeAutosaves() }
    }
  }

  private func learnWrite(of edit: Draft) {
    if lastWrite.map({ $0.updatedAt <= edit.updatedAt }) != false { lastWrite = edit }
  }

  /// The record of another window that this one got has its text.
  private func learnText(of version: Draft) {
    if hasNewText, value.sameMessage(as: version) { learnWrite(of: value) }
  }

  /// The unsaved text for which this window needs the record of that Draft. After a move, it needs the
  /// old one only until the next one is stored.
  func unsaved(in id: Draft.ID) -> Draft? {
    value.id == id || !isStored && needed.contains(id) ? text : nil
  }

  /// It needs the record of that Draft for text that the Draft never had. Its editor can have any text
  /// that storage refused.
  func needsNewText(in id: Draft.ID) -> Bool {
    unsaved(in: id).map(repository.isNew) == true
      || holdsText && hidesText && !failed.isEmpty && ids.contains(id)
  }

  /// Its Draft has a record of this window, so it needs none of the Drafts that it moved from.
  private var isStored: Bool { records.values.contains { $0.id == value.id } }

  /// After a move, the record of the copy has this text too.
  private func hasStored(_ version: Draft) -> Bool {
    version.id != value.id
      && records.values.contains { $0.id == value.id && $0.sameMessage(as: version) }
  }

  /// It has a record that it no longer needs. Storage did not remove it, or another window needed it.
  var hasLeftRecord: Bool {
    !changed && !needed.isEmpty || isStored && needed.contains { $0 != value.id }
  }

  /// The Drafts whose record this window wrote or was given, or can have written.
  private var needed: Set<Draft.ID> {
    Set((checkpoints + found).map(\.version.id) + unconfirmed.map(\.id))
  }

  /// A window that waits for a record can write its own once this one no longer needs it.
  private func resumeOthers(after before: Set<Draft.ID>) {
    if !before.isSubset(of: needed) { repository.resumeAutosaves() }
  }

  /// The records that this window wrote or was given, by their tokens.
  var records: [String: Draft] {
    Dictionary((checkpoints + found).map { ($0.token, $0.version) }) { $1 }
  }

  /// Finds out whether storage kept the record of a failed write, so this window can remove it.
  /// While storage cannot be read, the next change asks again.
  private func confirmWrites() async {
    guard !unconfirmed.isEmpty,
      let records = try? await repository.recorded(Set(unconfirmed.map(\.id)))
    else { return }
    confirmWrites(in: records)
  }

  private func confirmWrites(in records: [(version: Draft, token: String)]) {
    found += records.filter { unconfirmed.contains($0.version) }
    unconfirmed.removeAll()
  }

  func disclaim(_ edit: Draft) { unconfirmed.removeAll { $0 == edit } }

  /// Another window writes this text, which takes the record of this window, also one that still has no
  /// reply. The same text again takes nothing.
  func loseRecord(to edit: Draft) {
    if let text = unsaved(in: edit.id), !text.sameText(as: edit), needed.contains(edit.id) {
      gaveWay = true
    }
  }

  /// `isShared` means that the record of another window has the same text.
  private enum Retry { case writes, isStored, isShared, waits }

  /// A retry has no new typing, so it leaves the text of another window alone, also of one that is
  /// gone. Nothing may suspend between this and the write.
  private func retry(_ edit: Draft) async throws -> Retry {
    // An editor that cannot report its text can still need the record. The write takes nothing from it
    // when the record has the same text or gives way, or when a relaunch would offer no record.
    guard let (token, version, isHidden) = try await repository.idleRecord(of: edit.id)
    else { return .waits }
    // No relaunch would offer what is there, or it gives way, so nobody needs to keep it. The newest
    // text goes first.
    let hides = isHidden || version.map { repository.gives($0, wayTo: edit) } == true
    guard
      stillHas(edit)
        // The person can have undone this text since.
        || hidesText && text(stored: version)?.sameContent(as: edit) == true
          && (hides || token.isEmpty || version?.sameContent(as: edit) == true)
    else { return .waits }
    if hides || token.isEmpty {
      let waits = repository.hasNewerRetry(than: edit, besides: self, stored: version)
      return waits ? .waits : .writes
    }
    let isOwn = records[token] != nil
    // The same text again takes nothing from a window that shares it.
    let isSame = (records[token] ?? version)?.sameContent(as: edit) == true
    if isSame { return isOwn ? .isStored : .isShared }
    // Another window can have recorded a text again that this one recorded before.
    guard let shared = records[token] ?? version,
      isOwn || records.values.contains(where: { $0.sameMessage(as: shared) })
        || repository.isHeld(token) && hasFailed(shared)
    else { return .waits }
    return repository.mayBeShared(shared, besides: self, replacing: edit) ? .waits : .writes
  }

  /// Takes text that the editor could not report before. That is no new typing, so it gets a retry.
  func askEditor() {
    let known = value
    if collectForRetry(), !value.sameContent(as: known) {
      Task { try? await checkpoint(retrying: true) }
    }
  }

  /// Whether a retry may go on with this text. The person can have restored the recorded text, also
  /// when the editor cannot report it.
  private func stillHas(_ edit: Draft) -> Bool {
    askEditor()
    return !hidesText && value.sameContent(as: edit)
  }

  /// Like `shares`, but also asks the editor, for a retry that is about to replace or remove the
  /// record. An undone edit answers only after its cleanup. An editor that cannot report its text,
  /// for example during a Save, may need the record. `edit` is the text that the retry writes instead.
  func mayShare(_ version: Draft, replacing edit: Draft? = nil) -> Bool {
    guard ids.contains(version.id), !hasStored(version) else { return false }
    guard cleanup == nil else { return true }
    askEditor()
    if let edit, letsPass(edit, replacing: version) { return hidesText }
    return hidesText || shares(version)
  }

  /// This window only keeps the record until its own newer text replaces it. Two such windows would
  /// wait for each other, so the newest text goes first.
  private func letsPass(_ edit: Draft, replacing version: Draft) -> Bool {
    guard value.id == edit.id, timer == nil, !value.sameMessage(as: version) else { return false }
    return value.sameMessage(as: edit) || value.updatedAt <= edit.updatedAt
      || repository.hasEnded(value) || repository.givesWay(value, of: self)
  }

  /// A retry of this window stores newer text of the same Draft, also while its editor has more. The
  /// due autosave of an editor that hides its input does so too when only a record has the text. Its
  /// input can have started since the retries began.
  func retriesNewer(than edit: Draft, stored: Draft?) -> Bool {
    // The record of another Draft can have the same text.
    guard !closed, !busy, value.id == edit.id else { return false }
    askEditor()
    guard timer == nil || hidesText && !hasNewText, let text = text(stored: stored),
      text.id == edit.id
    else { return false }
    return text.updatedAt > edit.updatedAt && !repository.hasEnded(text)
      && !repository.givesWay(text, of: self)
  }

  /// This window has the unsaved text of the version, also after a move to a conflict copy.
  func shares(_ version: Draft) -> Bool {
    // Typing can advance past a shared correction before the next write is durable. An editor that
    // cannot report its text can have any text that this window tried to record.
    holdsText && (changed || hidesText) && ids.contains(version.id)
      && (value.sameMessage(as: version) || version.sameMessage(as: checkpoints.last?.version)
        || version.sameMessage(as: found.last?.version)
        || hidesText && version.sameMessage(as: newestRecord)
        || hasFailed(version))
  }

  private func hasRecorded(_ version: Draft) -> Bool {
    hasFailed(version) || records.values.contains { $0.sameMessage(as: version) }
  }

  private func hasFailed(_ version: Draft) -> Bool {
    guard !failed.isEmpty, let text = version.recordedText else { return false }
    return failed.contains { $0.digest == text.digest }
  }

  /// The texts that this window recorded or tried to record, also as texts of the conflict copy that
  /// it moved to since.
  var recordedTexts: Set<RecordedText> {
    let texts = failed.union(records.values.compactMap(\.recordedText))
    return texts.union(texts.map { RecordedText(id: value.id, digest: $0.digest) })
  }

  /// A relaunch needs the record of this version for the text of this window. After a move, only
  /// until the conflict copy has a record. Its editor can have text that it did not report yet.
  func needsRecord(of version: Draft) -> Bool {
    askEditor()
    return shares(version) && (value.id == version.id || !isStored)
  }

  private func clearCheckpoints(keeping current: Draft.ID? = nil, retrying edit: Draft? = nil)
    async throws
  {
    // A retry has no new typing. It leaves a record from before a move to the next write when
    // another window shares it or this window has other text by now.
    func isDue(_ version: Draft) -> Bool {
      guard version.id != current else { return false }
      guard let edit else { return busy || current != nil || !findsText() }
      let isStored = current != nil && version.sameMessage(as: edit)
      return (isStored || stillHas(edit))
        && !repository.mayBeShared(version, besides: self)
    }
    while let checkpoint = checkpoints.first(where: { isDue($0.version) }) {
      if let peer = repository.otherEditor(needing: checkpoint.version, besides: self) {
        // Only a peer with this unsaved correction needs the record. Keep its own write last.
        peer.checkpoints.insert(checkpoint, at: 0)
        peer.learnText(of: checkpoint.version)
      } else {
        try await repository.vault.forget(id: checkpoint.version.id, token: checkpoint.token)
      }
      checkpoints.removeAll { $0.token == checkpoint.token }
    }
    // A failure here must not fail a Save or Close. The next change tries again.
    for record in found where isDue(record.version) {
      if let peer = repository.otherEditor(needing: record.version, besides: self) {
        peer.take(record.version, token: record.token)
      } else {
        do {
          try await repository.vault.forget(id: record.version.id, token: record.token)
        } catch { continue }
      }
      found.removeAll { $0.token == record.token }
    }
  }

  func follow(_ original: Draft, to copy: Draft) {
    guard !closed else { return }
    pendingMoves.append((original, copy))
    if !busy { followPending() }
  }

  // One move can start where the previous one ended, so a failed move keeps the later ones queued.
  private func followPending() {
    while let (original, copy) = pendingMoves.first {
      if base == original {
        var moved = value
        moved.id = copy.id
        moved.conflict = true
        // Still on the original. The next checkpoint, Save or close follows the move first.
        do { try apply(moved) } catch { return }
        base = copy
        ids.insert(copy.id)
        // Also for an undone edit, whose record can still stand for this window.
        repository.learnDate(of: copy, from: original)
        // It can have needed the record of the original without having one.
        repository.resumeAutosaves()
      }
      pendingMoves.removeFirst()
    }
  }

  // An import whose file was removed ends on its own, without changing the Draft.
  private func freeze(discarding: Bool = false) async throws {
    guard !closed, !busy, imports.isDisjoint(with: value.assets.map(\.id)) else {
      throw DraftFailure.busy
    }
    self.discarding = discarding
    followPending()
    assistance?.cancel()
    busy = true
    timer?.cancel()
    timer = nil
    _ = await writing?.result
    await confirmWrites()
  }

  private func unfreeze() {
    busy = false
    discarding = false
    // Its cleanup failed, so the person can go on typing.
    if !closed { discarded = false }
    followPending()
    for waiter in waiting { waiter.resume() }
    waiting.removeAll()
  }

  package var changed: Bool { !base.sameContent(as: value) }

  /// The tokens of the records that a Save or Discard consumes, also those of the Drafts that this
  /// window moved from. The cleanup after the commit gives a record that another window needs to that
  /// window.
  /// `read` is what storage has right before the commit. It answers for the writes without a reply.
  private func unsharedRecords(_ read: [(version: Draft, token: String)]? = nil) -> Set<String>? {
    if let read { confirmWrites(in: read) }
    guard unconfirmed.isEmpty else { return nil }
    return Set(records.filter { repository.otherEditor(needing: $1, besides: self) == nil }.keys)
  }

  package enum SavePolicy { case allowAdoption, displayed, send }

  public func save() async throws -> DraftRevision { try await save(.allowAdoption) }

  package func save(_ policy: SavePolicy) async throws -> DraftRevision {
    let before = needed
    defer { resumeOthers(after: before) }
    try await freeze()
    defer { unfreeze() }
    // Undo back to the stored version has no commit that could consume the old checkpoint.
    if !changed { try await clearCheckpoints() }
    let saved: DraftRevision
    do {
      saved = try await repository.save(
        value, base: base, profile: profile, consuming: { self.unsharedRecords($0) },
        policy: policy)
    } catch {
      // freeze cancelled the pending checkpoint, including one that would retire an undone edit.
      try? await writeCheckpoint(value, base: base)
      throw error
    }
    base = saved.draft
    value = saved.draft
    ids = [saved.draft.id]
    (failed, shared, lastWrite) = ([], nil, nil)
    retainedAssets.formUnion(saved.draft.assets.map(\.id))
    staged.removeAll()
    // A failed cleanup stays queued for the next checkpoint or Close. The revision is durable.
    try? await clearCheckpoints()
    repository.resumeAutosaves()
    return saved
  }

  // Close without saving leaves the listed version alone. Discard explicitly
  // removes that version only if another writer hasn't replaced it.
  public func close(discard: Bool = false) async throws {
    try await close(discard ? .discard : .keep)
  }

  package enum Close { case keep, discard, empty, saved }

  var emptyClose: EmptyDraftClose {
    (value.id, unsharedRecords() ?? [])
  }

  package func close(_ action: Close) async throws {
    let discarding = action == .discard || action == .empty
    let before = needed
    defer { resumeOthers(after: before) }
    try await freeze(discarding: discarding)
    defer { unfreeze() }
    if discarding {
      // Discarding the original would leave the copy that replaced it.
      guard !pendingMoves.contains(where: { $0.0 == base }) else { throw DraftFailure.busy }
      try await repository.discard(
        base, profile: profile, consuming: { self.unsharedRecords($0) },
        ifLastEditor: action == .empty ? self : nil)
      discarded = true
    }
    if action == .saved { try? await clearCheckpoints() } else { try await clearCheckpoints() }
    closed = true
    // A closed window does not try again to remove its records.
    repository.take(records, writes: unconfirmed)
    repository.resumeAutosaves()
  }

  package func pickedBytes(_ url: URL) async throws -> Data {
    guard !closed, !busy else { throw DraftFailure.stale }
    return try await repository.vault.pickedBytes(url)
  }

  // The host places an importing descriptor in the file list or an image span.
  // Persist that placeholder before copying. A failure remains visibly incomplete.
  public func complete(_ asset: DraftAsset, bytes: Data) async throws {
    guard asset.state == .importing, !busy, !closed else {
      throw DraftFailure.stale
    }
    guard imports.insert(asset.id).inserted else { throw DraftFailure.busy }
    defer { imports.remove(asset.id) }
    if let finished = staged[asset.id] {
      guard finished.name == asset.name, finished.type == asset.type,
        try await self.bytes(for: finished) == bytes
      else { throw DraftFailure.stale }
      try await checkpoint()
      staged[asset.id] = nil
      return
    }
    try await checkpoint()
    guard !closed, !busy, value.assets.contains(asset) else { throw DraftFailure.stale }
    let digest = try await repository.vault.store(id: asset.id, bytes: bytes)
    guard !closed, !busy, value.assets.contains(asset) else { throw DraftFailure.stale }
    var finished = asset
    finished.state = .complete
    finished.digest = digest
    finished.size = bytes.count
    var next = value
    next.attachments = next.attachments?.map { $0 == asset ? finished : $0 }
    func completeImages(_ blocks: [Draft.Block]) -> [Draft.Block] {
      blocks.map { block in
        var block = block
        block.spans = block.spans?.map { span in
          var span = span
          if span.image == asset { span.image = finished }
          return span
        }
        return block
      }
    }
    next.body = completeImages(next.body)
    next.quoted = next.quoted.map(completeImages)
    try edit(next)
    staged[asset.id] = finished
    try await checkpoint()
    staged[asset.id] = nil
  }

  public func bytes(for asset: DraftAsset) async throws -> Data {
    guard !closed, value.assets.contains(asset), asset.state == .complete,
      let digest = asset.digest, let size = asset.size,
      try repository.vault.profile(value.connection) == profile
    else { throw DraftFailure.missingAsset }
    let bytes: Data
    do { bytes = try await repository.vault.bytes(id: asset.id, digest: digest) } catch DraftFailure
      .missingAsset
    {
      bytes = try await repository.vault.download(id: asset.id, digest: digest, size: size)
    }
    guard !closed, value.assets.contains(asset), bytes.count == size else {
      throw DraftFailure.missingAsset
    }
    return bytes
  }
}
