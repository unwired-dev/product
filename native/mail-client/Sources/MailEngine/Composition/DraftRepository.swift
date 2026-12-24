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
  private var adopting: Task<Void, Never>?
  private var editors = [WeakEditor]()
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
    // Each list reads the owners again, because a mailbox can move between Profiles.
    let owned = try Set(document.drafts.map(\.connection)).filter { try owner($0) == profile }
    return document.drafts.filter { owned.contains($0.connection) }.map {
      DraftRevision(source: source, matchesEdit: true, number: revision, draft: $0)
    }
  }

  // Nil while the connection is quarantined, so no Profile shows its Drafts. A replaced
  // registration refuses every connection with the same error, but that and an unreadable
  // owner say nothing about whose Drafts these are, so they fail instead.
  private func owner(_ connection: MailboxScope.Connection.ID) throws -> String? {
    do { return try vault.profile(connection) } catch DraftFailure.stale
      where (vault as? any DeliveryOperations)?.isCurrent != false
    { return nil }
  }

  // A registration change retires the repository that opened an editor. Journal the unsaved
  // edits here, before any window lists recoveries, so the same question offers them back.
  public func adopt(_ unsaved: [UnsavedDraft]) {
    let prior = adopting
    adopting = Task {
      await prior?.value
      // A Draft has one recovery record, so the newest of two windows' edits goes last.
      for draft in unsaved.sorted(by: {
        ($0.edit?.updatedAt ?? 0) < ($1.edit?.updatedAt ?? 0)
      }) {
        await adopt(draft)
      }
    }
  }

  private func adopt(_ unsaved: UnsavedDraft) async {
    await unsaved.session.settle()
    let base = unsaved.session.base
    guard unsaved.session.repository.vault.accountID == vault.accountID else { return }
    if let edit = unsaved.edit {
      // A completed Save moved the base to this edit or to its conflict copy.
      guard base.id == edit.id, !base.sameContent(as: edit), (try? edit.validate()) != nil
      else { return }
      do {
        try await readRecovery()
        let token = try await record(edit, base: base)
        previous?[edit.id] = Recovery(version: edit, base: base, token: token)
        return
      } catch {
        // Fall back to the last checkpoint.
      }
    }
    // A failed journal or Discard leaves the editor's last checkpoint on disk. Offer that.
    if let records = try? await records() { previous?[base.id] = records[base.id] }
  }

  private func record(_ edit: Draft, base: Draft) async throws -> String {
    let bytes = try JSONEncoder().encode(Recovery(version: edit, base: base))
    return try await vault.journal(
      id: edit.id, document: String(decoding: bytes, as: UTF8.self), assets: edit.assets.map(\.id))
  }

  private func loadRecovery() async throws {
    repeat {
      while let task = adopting {
        await task.value
        if adopting == task { adopting = nil }
      }
      try await readRecovery()
    } while adopting != nil
  }

  // By account, because the repository that this one replaced may still be discarding a recovery.
  private static var discarding = [String: Task<Void, any Error>]()

  private func readRecovery() async throws {
    guard previous == nil else { return }
    _ = await Self.discarding[vault.accountID]?.result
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
    // A Discard keeps its record here until its turn, so read again after each one that started.
    var waited: Task<Void, any Error>?
    while true {
      let drafts = try await offers(profile: profile)
      guard let pending = Self.discarding[vault.accountID], pending != waited else {
        return drafts
      }
      _ = await pending.result
      waited = pending
    }
  }

  private func offers(profile: String) async throws -> [Draft] {
    try await loadRecovery()
    let document = try await read().document
    return previous?.values.compactMap { record in
      recoveryBase(record, in: document, profile: profile) == nil ? nil : record.version
    } ?? []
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
      guard let recovery = previous?[id],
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
      if let record = previous?[id] {
        guard record.version.sameContent(as: stored) else { throw DraftFailure.busy }
        token = record.token
        previous?[id] = nil
      }
      base = stored
      value = stored
    }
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

  func journal(_ edit: Draft, base: Draft, profile: String) async throws -> String {
    guard try vault.profile(edit.connection) == profile,
      try vault.profile(base.connection) == profile,
      previous?[edit.id] == nil
    else { throw DraftFailure.stale }
    return try await record(edit, base: base)
  }

  func otherEditor(of id: Draft.ID, besides editor: DraftSession, holding correction: Draft? = nil)
    -> DraftSession?
  {
    editors.lazy.compactMap(\.value).first {
      $0 !== editor && !$0.closed && $0.value.id == id
        && (correction.map($0.needsCheckpoint) ?? true)
    }
  }

  public func discardRecovery(id: Draft.ID, profile: String) async throws {
    // The first read waits for a pending Discard, so it cannot be part of one.
    try await loadRecovery()
    let account = vault.accountID
    let prior = Self.discarding[account]
    let task = Task {
      _ = await prior?.result
      try await removeRecovery(id: id, profile: profile)
    }
    Self.discarding[account] = task
    defer { if Self.discarding[account] == task { Self.discarding[account] = nil } }
    try await task.value
  }

  private func removeRecovery(id: Draft.ID, profile: String) async throws {
    guard try await offers(profile: profile).contains(where: { $0.id == id }) else {
      throw DraftFailure.stale
    }
    guard let record = previous?.removeValue(forKey: id), let token = record.token else {
      throw DraftFailure.stale
    }
    do {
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
      previous?[id] = record
      throw error
    }
  }

  func follow(_ original: Draft, to copy: Draft) {
    for editor in editors { editor.value?.follow(original, to: copy) }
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
