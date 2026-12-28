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
  var token: String?
  enum CodingKeys: CodingKey { case version, base }
}

// One repository per account, shared by every window and the Outbox processor.
// No writable snapshot survives a transaction. The encrypted file revision arbitrates
// concurrent operations, including commits made while synchronization is suspended.
@MainActor public final class DraftRepository {
  let source = UUID()
  let vault: any DraftOperations
  private weak var processor: OutboxProcessor?
  var committed: ((Int, DraftDocument, Bool) -> Void)?
  var syncWarningsChanged: (() -> Void)?
  var syncWarnings = Set<Draft.ID>() {
    didSet { if syncWarnings != oldValue { syncWarningsChanged?() } }
  }
  private let automaticSync: Bool

  // The account retains this processor across window and foreground changes.
  public func outbox() throws -> OutboxProcessor {
    if let processor { return processor }
    guard let delivery = vault as? any DeliveryOperations else { throw DraftFailure.unavailable }
    let processor = OutboxProcessor(self, delivery: delivery)
    self.processor = processor
    return processor
  }

  private var previous: [Draft.ID: Recovery]?
  // Checkpoints that were discarded or are being discarded. Shared, because the repository that
  // replaces this one can still read or hold them. Each checkpoint has its own token.
  private static var discarded = Set<String>()
  private var adopting: Task<Void, Never>?
  // Edits that a changed or locked registration kept out of the journal.
  private var refused = [(edit: Draft, base: Draft)]()
  // The replacement journals `refused` instead. Two writers would replace each other's tokens.
  private var isReplaced = false
  private var editors = [WeakEditor]()
  private var editCount = 0
  private(set) var journaling: Task<Void, Never>?
  /// The stored recovery records that windows wrote or restored, with the place of their edits.
  private var journaled = [Draft.ID: (version: Draft, token: String, order: Int)]()
  private var readers = [Draft.ID: PendingReads]()
  var scheduled: Task<Void, Never>?
  var synchronizing: Task<Void, Error>?
  var requested = false

  private struct WeakEditor { weak var value: DraftSession? }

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
  }

  func read() async throws -> (revision: Int, document: DraftDocument) {
    let opened = try await vault.read()
    return (opened.revision, try DraftDocument(opened.document))
  }

  // The closure may be replayed once, so it only changes the supplied document.
  func update<T>(
    consuming: String? = nil, closingEmpty: EmptyDraftClose? = nil,
    validating: (@MainActor () async throws -> Void)? = nil,
    _ change: (inout DraftDocument) throws -> T
  ) async throws -> (Int, T) {
    for attempt in 0...1 {
      let opened = try await read()
      try await validating?()
      var document = opened.document
      let result = try change(&document)
      // An identical peer Save can still leave this editor's older checkpoint to consume.
      if consuming == nil && document.drafts == opened.document.drafts
        && document.synced == opened.document.synced
        && NSDictionary(dictionary: document.delivery).isEqual(to: opened.document.delivery)
      {
        return (opened.revision, result)
      }
      let encoded = try document.encode()
      // A no-op Save can adopt the stored version while this commit waits
      // without changing its revision. Protect that version as well as Undo.
      let active = editors.compactMap(\.value).filter { !$0.closed }
      let openIDs = Set(active.map { $0.value.id }).union(readers.keys)
      var held = Set(active.flatMap(\.retainedAssets))
      for draft in opened.document.drafts where openIDs.contains(draft.id) {
        let assets = draft.assets.map(\.id)
        held.formUnion(assets)
        readers[draft.id]?.assets.formUnion(assets)
      }
      for pending in readers.values { held.formUnion(pending.assets) }
      do {
        let revision = try await vault.commit(
          encoded.text, expected: opened.revision, keep: encoded.keep + held,
          consuming: consuming, closingEmpty: closingEmpty)
        if let consuming { release(consuming) }
        if closingEmpty != nil, revision == opened.revision { return (revision, result) }
        guard revision == opened.revision + 1 else { throw DraftFailure.invalid }
        committed?(revision, document, document.drafts != opened.document.drafts)
        return (revision, result)
      } catch DraftFailure.stale where attempt == 0 { continue }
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

  // A registration change retires the repository that opened an editor. Journal the unsaved
  // edits here, before any window lists recoveries, so the same question offers them back.
  // `replaced` may be replaced before it journals its own edits, so take over those as well.
  public func adopt(_ unsaved: [UnsavedDraft], replacing replaced: DraftRepository? = nil) {
    let replaced = replaced.flatMap {
      $0 !== self && $0.vault.accountID == vault.accountID ? $0 : nil
    }
    isReplaced = false
    replaced?.isReplaced = true
    let prior = adopting
    let earlier = replaced?.adopting
    adopting = Task {
      await prior?.value
      await earlier?.value
      var edits = refused
      if let replaced {
        edits += replaced.refused
        replaced.refused = []
      }
      for draft in unsaved where draft.session.repository.vault.accountID == vault.accountID {
        await draft.session.settle()
        let base = draft.session.base
        guard let edit = draft.edit else { await offerCheckpoint(of: base.id); continue }
        // A completed Save moved the base to this edit or to its conflict copy.
        guard base.id == edit.id, !base.sameContent(as: edit), (try? edit.validate()) != nil
        else { continue }
        edits.append((edit, base))
      }
      // A Draft has one recovery record, so journal only the newest of its edits. An older one
      // could replace newer text, now or in a retry.
      let newest = Dictionary(edits.map { ($0.edit.id, $0) }) {
        $1.edit.updatedAt < $0.edit.updatedAt ? $0 : $1
      }.values
      var ids = Set<Draft.ID>()
      for (edit, base) in newest where await !adopt(edit, base: base) { ids.insert(edit.id) }
      refused = newest.filter { ids.contains($0.edit.id) }
    }
  }

  // False when the registration refused the edit.
  private func adopt(_ edit: Draft, base: Draft) async -> Bool {
    do {
      try await readRecovery()
      let token = try await record(edit, base: base)
      previous?[edit.id] = Recovery(version: edit, base: base, token: token)
    } catch {
      // The device can unlock before a write that failed while it was locked returns.
      if error as? SessionFailure == .locked
        || (vault as? any DeliveryOperations)?.isCurrent == false
      {
        return false
      }
      await offerCheckpoint(of: base.id)
    }
    return true
  }

  // A failed journal or Discard leaves the editor's last checkpoint on disk. Offer that.
  private func offerCheckpoint(of id: Draft.ID) async {
    if let records = try? await records() { previous?[id] = records[id] }
  }

  private func record(_ edit: Draft, base: Draft) async throws -> String {
    let bytes = try JSONEncoder().encode(Recovery(version: edit, base: base))
    return try await vault.journal(
      id: edit.id, document: String(decoding: bytes, as: UTF8.self), assets: edit.assets.map(\.id))
  }

  private func loadRecovery() async throws {
    var retried = false
    repeat {
      while let task = adopting {
        await task.value
        if adopting == task { adopting = nil }
      }
      // Unlocking the device keeps this repository. Journal the edits before anyone answers for
      // their older checkpoints.
      if !refused.isEmpty {
        guard !retried, !isReplaced else { throw DraftFailure.stale }
        retried = true
        adopt([])
        continue
      }
      try await readRecovery()
    } while adopting != nil
  }

  private func readRecovery() async throws {
    guard previous == nil else { return }
    let records = try await records()
    if previous == nil { previous = records }
  }

  private func records() async throws -> [Draft.ID: Recovery] {
    let entries = try await vault.recoveries()
    var records = [Draft.ID: Recovery]()
    for entry in entries {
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
    }
    return records
  }

  // A peer tombstone can commit before an editor checkpoints under its new
  // identity. Keep the acknowledged edit recoverable against its original
  // base. Saving it preserves a conflict instead of resurrecting the deletion.
  private func recoveryBase(_ record: Recovery, in document: DraftDocument, profile: String)
    -> Draft?
  {
    guard (try? vault.profile(record.version.connection)) == profile else { return nil }
    let id = record.version.id
    let stored = document.drafts.first { $0.id == id }
    if let stored {
      guard (try? vault.profile(stored.connection)) == profile,
        !record.version.sameContent(as: stored)
      else { return nil }
    } else {
      guard
        document.synced.contains(where: {
          $0.id == id && $0.draft == nil && $0.updatedAt != nil && $0.removedHere != true
        })
      else { return nil }
    }
    guard let base = record.base ?? stored, (try? vault.profile(base.connection)) == profile else {
      return nil
    }
    return base
  }

  public func recovered(profile: String) async throws -> [Draft] {
    try await loadRecovery()
    let document = try await read().document
    return previous?.keys.compactMap { id in
      guard let record = recovery(of: id),
        recoveryBase(record, in: document, profile: profile) != nil
      else { return nil }
      return record.version
    } ?? []
  }

  private func recovery(of id: Draft.ID) -> Recovery? {
    guard let record = previous?[id] else { return nil }
    if let token = record.token, Self.discarded.contains(token) { return nil }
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
    var token: String?
    if restoring {
      guard let recovery = recovery(of: id),
        let original = recoveryBase(recovery, in: document, profile: profile)
      else { throw DraftFailure.stale }
      base = original
      value = recovery.version
      token = recovery.token
      previous?[id] = nil
    } else {
      guard let stored = document.drafts.first(where: { $0.id == id }),
        try vault.profile(stored.connection) == profile
      else { throw DraftFailure.stale }
      // A crash between saving and removing a checkpoint may leave a redundant record.
      if let record = recovery(of: id) {
        guard record.version.sameContent(as: stored) else { throw DraftFailure.busy }
        token = record.token
        previous?[id] = nil
      }
      base = stored
      value = stored
    }
    if let token { journaled[id] = (value, token, 0) }
    let editor = DraftSession(self, profile: profile, base: base, value: value, token: token)
    editors.removeAll { $0.value == nil }
    editors.append(WeakEditor(value: editor))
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
    _ edit: Draft, base: Draft, profile: String, consuming: String?,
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

  func discard(_ base: Draft, profile: String, ifLastEditor editor: DraftSession?) async throws {
    _ = try await update(closingEmpty: editor?.emptyClose) { document in
      guard try vault.profile(base.connection) == profile else { throw DraftFailure.stale }
      // An empty Close must leave the stored base available to recover another window's edits.
      if let editor, readers[base.id] != nil || otherEditor(of: base.id, besides: editor) != nil {
        return
      }
      document.drafts.removeAll { $0.sameContent(as: base) }
    }
    scheduleSync()
  }

  func journal(_ edit: Draft, base: Draft, profile: String, order: Int) async throws
    -> String
  {
    guard try vault.profile(edit.connection) == profile,
      try vault.profile(base.connection) == profile,
      recovery(of: edit.id) == nil
    else { throw DraftFailure.stale }
    let token = try await record(edit, base: base)
    journaled[edit.id] = (edit, token, order)
    return token
  }

  /// The record that already holds this edit. It gets the edit's place when that is later.
  func claimRecord(of edit: Draft, order: Int) -> String? {
    guard let record = journaled[edit.id], record.version.sameContent(as: edit) else { return nil }
    journaled[edit.id]?.order = max(record.order, order)
    return record.token
  }

  /// Every window that has the edit of a new record needs that record.
  func shareRecords() {
    for editor in editors.compactMap(\.value) { editor.claimRecord() }
  }

  /// Another window with the same edit takes over the record, which gets the place of its edit.
  func handOver(_ id: Draft.ID, token: String, order: Int) {
    guard isStored(id, token: token) else { return }
    journaled[id]?.order = order
    storeUnsaved()
  }

  /// A record that is no longer needed can be replaced even when its removal fails.
  func forget(id: Draft.ID, token: String, needed: Bool) async throws {
    if !needed { release(token) }
    try await vault.forget(id: id, token: token)
    release(token)
  }

  private func release(_ token: String) {
    guard let id = journaled.first(where: { $0.value.token == token })?.key else { return }
    journaled[id] = nil
    storeUnsaved()
  }

  /// Writes the edits that have no record, as the newer one that kept them from it can be gone.
  private func storeUnsaved() {
    for editor in editors.compactMap(\.value) { editor.storeUnsaved() }
  }

  func isStored(_ id: Draft.ID, token: String) -> Bool { journaled[id]?.token == token }

  /// Runs one change of the recovery records at a time, so each can see what the earlier ones left.
  func serially<Value: Sendable>(_ write: @escaping () async throws -> Value) async throws -> Value
  {
    let prior = journaling
    let task = Task {
      await prior?.value
      return try await write()
    }
    journaling = Task { _ = await task.result }
    return try await task.value
  }

  func hasNewerRecord(of id: Draft.ID, than order: Int) -> Bool {
    journaled[id].map { $0.order > order } ?? false
  }

  func nextEditOrder() -> Int {
    editCount += 1
    return editCount
  }

  /// Tries again the autosaves that storage refused, in every open composer.
  func retryAutosaves() {
    let open = editors.compactMap(\.value).filter { !$0.closed }
    // A pending autosave keeps its place, so that it cannot follow a newer edit of another window.
    let idle = open.filter { !$0.autosavePending }
    // A window that moves to a conflict copy no longer competes for the original's record.
    for editor in idle { editor.followMoves() }
    // Windows can share a recovery record, so an older edit must not replace a newer one there.
    func peers(_ editor: DraftSession) -> [DraftSession] {
      open.filter { $0 !== editor && !$0.neededRecords.isDisjoint(with: editor.nextRecords) }
    }
    // The age of text that only the editor holds is unknown, so it must not compete with another
    // window's edit.
    for editor in idle where peers(editor).isEmpty { editor.takeEditorText() }
    for editor in idle
    where !editor.changed || peers(editor).allSatisfy({ $0.editOrder < editor.editOrder }) {
      _ = try? editor.queueCheckpoint()
    }
  }

  func otherEditor(of id: Draft.ID, besides editor: DraftSession) -> DraftSession? {
    editors.lazy.compactMap(\.value).first { $0 !== editor && !$0.closed && $0.value.id == id }
  }

  /// The window with the newest edit among those that still need this correction.
  func heir(of correction: Draft, besides editor: DraftSession) -> DraftSession? {
    editors.compactMap(\.value)
      .filter {
        $0 !== editor && !$0.closed && $0.value.id == correction.id
          && $0.needsCheckpoint(correction)
      }
      .max { $0.order(of: correction) < $1.order(of: correction) }
  }

  public func discardRecovery(id: Draft.ID, profile: String) async throws {
    try await loadRecovery()
    guard let record = recovery(of: id), let token = record.token else { throw DraftFailure.stale }
    Self.discarded.insert(token)
    do {
      guard recoveryBase(record, in: try await read().document, profile: profile) != nil else {
        throw DraftFailure.stale
      }
      // New Message stores an empty Draft before its first edit, so the recovery held
      // everything. Remove that Draft with the record unless another window still has it.
      if let base = record.base, base.isBlank {
        _ = try await update(consuming: token, closingEmpty: (id, [token])) { document in
          guard readers[id] == nil,
            !editors.lazy.compactMap(\.value).contains(where: { !$0.closed && $0.value.id == id })
          else { return }
          document.drafts.removeAll { $0.sameContent(as: base) }
        }
        scheduleSync()
      }
      try await vault.forget(id: id, token: token)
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
