import Foundation
import MailDomain
import Observation

/// An editor's last text, kept while a registration change replaces its repository.
public struct UnsavedDraft {
  let session: DraftSession
  /// Nil when the editor was being discarded. The next repository still waits for that Discard.
  let edit: Draft?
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

  /// Set by the composer. Takes the text that only its editor holds.
  @ObservationIgnored package var collectText: (() -> Void)?

  // A restored Draft keeps its ID, so compare the saved version too.
  public func isEditing(_ draft: Draft) -> Bool { !closed && base.sameContent(as: draft) }

  /// The place of the latest edit among all windows. The clock can move back, so dates cannot tell.
  @ObservationIgnored private(set) var editOrder = 0

  let repository: DraftRepository
  private let profile: String
  private(set) var base: Draft
  private var timer: Task<Void, Never>?
  private var writing: Task<Void, Error>?
  /// The recovery records of the checkpoints that have not finished, in order.
  private var unfinished = [Draft.ID]()
  private var busy = false
  private(set) var closing = false
  private var discarding = false
  private var waiting = [CheckedContinuation<Void, Never>]()
  private var pendingMoves = [(Draft, Draft)]()
  private var checkpoints = [(version: Draft, token: String, order: Int)]()
  private var staged = [String: DraftAsset]()
  private var imports = Set<String>()
  private(set) var retainedAssets: Set<String>

  init(_ repository: DraftRepository, profile: String, base: Draft, value: Draft, token: String?) {
    self.repository = repository
    self.profile = profile
    self.base = base
    self.value = value
    retainedAssets = Set((base.assets + value.assets).map(\.id))
    if let token { checkpoints.append((value, token, editOrder)) }
  }

  public func edit(_ draft: Draft) throws {
    guard draft.id == value.id else { throw DraftFailure.stale }
    try apply(draft)
    editOrder = repository.nextEditOrder()
    claimRecord()
  }

  private func apply(_ draft: Draft) throws {
    guard !closed, !busy, try repository.vault.profile(draft.connection) == profile
    else { throw DraftFailure.stale }
    try draft.validate()
    retainedAssets.formUnion(draft.assets.map(\.id))
    value = draft
    staged = staged.filter { draft.assets.contains($0.value) }
    guard timer == nil else { return }
    timer = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(2))
        try await self?.checkpoint()
      } catch {
        // Keep the edit for the next checkpoint or explicit save.
      }
    }
  }

  /// An autosave is due or still writing, so storage has not refused the latest edit.
  var autosavePending: Bool { timer != nil || !unfinished.isEmpty }

  // Also called on foreground return. Queue writes in edit order, including
  // forgetting an edit undone while its checkpoint was still writing.
  public func checkpoint() async throws { try await queueCheckpoint().value }

  /// Takes the edit before it returns, so no other edit can come between a decision and its write.
  @discardableResult func queueCheckpoint() throws -> Task<Void, Error> {
    guard !closed, !busy else { throw DraftFailure.stale }
    followPending()
    timer?.cancel()
    timer = nil
    let prior = writing
    unfinished.append(value.id)
    let task = Task { [base, value, editOrder] in
      defer {
        unfinished.removeFirst()
        if unfinished.isEmpty { writing = nil }
      }
      _ = await prior?.result
      try await writeCheckpoint(value, base: base, order: editOrder)
    }
    writing = task
    return task
  }

  /// Stop editing without saving. A Draft that the user is discarding has no edit to keep.
  package func retire(_ edit: Draft) -> UnsavedDraft? {
    guard !closed else { return nil }
    closed = true
    timer?.cancel()
    return UnsavedDraft(session: self, edit: discarding ? nil : edit)
  }

  // A Save or checkpoint that started before `retire` still decides what is left to keep.
  func settle() async {
    if busy { await withCheckedContinuation { waiting.append($0) } }
    _ = await writing?.result
  }

  private func writeCheckpoint(_ edit: Draft, base: Draft, order: Int) async throws {
    let changed = !edit.sameContent(as: base)
    if changed {
      let written = try await repository.serially { [self] in
        guard !repository.hasNewerRecord(of: edit.id, than: order) else { return false }
        let token = try await repository.journal(
          edit, base: base, profile: profile, order: order)
        checkpoints.removeAll { $0.version.id == edit.id }
        checkpoints.append((edit, token, order))
        repository.shareRecords()
        return true
      }
      // Without a new record, this window still needs its old one.
      guard written else { return }
    }
    // A move during this write still needs the old record until its replacement is durable.
    guard value.id == edit.id else { return }
    if changed {
      try? await clearCheckpoints(keeping: edit.id, through: order)
    } else {
      try await clearCheckpoints(through: order)
    }
  }

  /// Stores an unsaved edit that has no record and no autosave due.
  func storeUnsaved() {
    guard changed, timer == nil,
      !checkpoints.contains(where: {
        $0.version.sameContent(as: value) && repository.isStored(value.id, token: $0.token)
      })
    else { return }
    _ = try? queueCheckpoint()
  }

  /// Holds the stored record of the same edit, also when another window wrote it. The record then
  /// keeps this edit's place, even when storage refuses the next write.
  func claimRecord() {
    guard !closed, !closing, changed,
      let token = repository.claimRecord(of: value, order: editOrder)
    else { return }
    checkpoints.removeAll { $0.token == token }
    checkpoints.append((value, token, editOrder))
  }

  func needsCheckpoint(_ version: Draft) -> Bool {
    // Typing can advance past a shared correction before the next write is durable. A closing
    // window gives its records away, so two of them must not pass one back and forth.
    changed && !closing
      && (value.sameContent(as: version) || version.sameContent(as: checkpoints.last?.version))
  }

  /// The place of a correction that this window still has, or had at its last checkpoint.
  func order(of version: Draft) -> Int {
    value.sameContent(as: version) ? editOrder : checkpoints.last?.order ?? editOrder
  }

  // Another window can hand over its record for a later edit while this waits.
  private func clearCheckpoints(keeping current: Draft.ID? = nil, through order: Int = .max)
    async throws
  {
    while let checkpoint = checkpoints.first(where: {
      $0.order <= order
        && (current == nil || ($0.version.id != current && $0.version.id != value.id))
    }) {
      let id = checkpoint.version.id
      try await repository.serially { [self] in
        if let peer = repository.heir(of: checkpoint.version, besides: self) {
          // Only a peer with this unsaved correction needs the record. Keep its own write last.
          let order = peer.order(of: checkpoint.version)
          peer.checkpoints.insert((checkpoint.version, checkpoint.token, order), at: 0)
          repository.handOver(id, token: checkpoint.token, order: order)
        } else {
          // An unsaved edit needs its record until another one has it.
          try await repository.forget(
            id: id, token: checkpoint.token, needed: changed && current == nil)
        }
      }
      checkpoints.removeAll { $0.token == checkpoint.token }
    }
  }

  func follow(_ original: Draft, to copy: Draft) {
    guard !closed else { return }
    pendingMoves.append((original, copy))
    if !busy { followPending() }
  }

  /// The recovery records that the next checkpoint can write. It first follows the waiting moves.
  var nextRecords: Set<Draft.ID> { Set([value.id] + pendingMoves.map(\.1.id)) }

  /// The recovery records that an unsaved edit of this window has or can get. After a move, the
  /// old record stays until the new one is written.
  var neededRecords: Set<Draft.ID> {
    guard changed else { return [] }
    let stored = checkpoints.filter { repository.isStored($0.version.id, token: $0.token) }
    return nextRecords.union(stored.map(\.version.id)).union(unfinished)
  }

  /// Follows the waiting moves. An activation decides afterwards which windows write.
  func followMoves() { withoutAutosave { followPending() } }

  /// Takes the editor's text without a new place in the edit order, because its age is unknown.
  func takeEditorText() {
    let order = editOrder
    withoutAutosave { collectText?() }
    editOrder = order
  }

  // An autosave started here could later replace a newer edit of another window.
  private func withoutAutosave(_ change: () -> Void) {
    guard !busy, timer == nil else { return }
    change()
    timer?.cancel()
    timer = nil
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
  }

  private func unfreeze() {
    busy = false
    discarding = false
    followPending()
    for waiter in waiting { waiter.resume() }
    waiting.removeAll()
  }

  package var changed: Bool { !base.sameContent(as: value) }

  package enum SavePolicy { case allowAdoption, displayed, send }

  public func save() async throws -> DraftRevision { try await save(.allowAdoption) }

  package func save(_ policy: SavePolicy) async throws -> DraftRevision {
    try await freeze()
    defer { unfreeze() }
    // Undo back to the stored version has no commit that could consume the old checkpoint.
    if !changed { try await clearCheckpoints() }
    let saved: DraftRevision
    do {
      saved = try await repository.save(
        value, base: base, profile: profile,
        consuming: checkpoints.last?.token, policy: policy)
    } catch {
      // freeze cancelled the pending checkpoint, including one that would retire an undone edit.
      try? await writeCheckpoint(value, base: base, order: editOrder)
      throw error
    }
    base = saved.draft
    value = saved.draft
    retainedAssets.formUnion(saved.draft.assets.map(\.id))
    staged.removeAll()
    // A failed cleanup stays queued for the next checkpoint or Close. The revision is durable.
    try? await clearCheckpoints()
    return saved
  }

  // Close without saving leaves the listed version alone. Discard explicitly
  // removes that version only if another writer hasn't replaced it.
  public func close(discard: Bool = false) async throws {
    try await close(discard ? .discard : .keep)
  }

  package enum Close { case keep, discard, empty, saved }

  var emptyClose: EmptyDraftClose {
    (value.id, Set(checkpoints.filter { $0.version.id == value.id }.map(\.token)))
  }

  package func close(_ action: Close) async throws {
    let discarding = action == .discard || action == .empty
    try await freeze(discarding: discarding)
    closing = true
    defer {
      closing = false
      unfreeze()
      // The window stays open when this fails.
      storeUnsaved()
    }
    if discarding {
      // Discarding the original would leave the copy that replaced it.
      guard !pendingMoves.contains(where: { $0.0 == base }) else { throw DraftFailure.busy }
      try await repository.discard(
        base, profile: profile, ifLastEditor: action == .empty ? self : nil)
    }
    if action == .saved { try? await clearCheckpoints() } else { try await clearCheckpoints() }
    closed = true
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
