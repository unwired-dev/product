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
  private var stored = [Draft.ID: StoredRecovery]()
  /// The records of failed writes, removals and Saves. The device can lock after storage made the
  /// change, so the file can hold any of these versions.
  private var unconfirmed = [Draft.ID: [StoredRecovery]]()
  /// The stored Drafts while the records of windows that share one are brought up to date.
  private var savedDrafts = [Draft]()
  private var readers = [Draft.ID: PendingReads]()
  var scheduled: Task<Void, Never>?
  var synchronizing: Task<Void, Error>?
  var requested = false

  /// The recovery record of a Draft. Windows with the same edit share it.
  private struct StoredRecovery {
    let version: Draft
    let base: Draft
    var token: String
    /// The windows that have or had this edit, with its place in the edit order. A released one no
    /// longer needs the record, but tries again to remove it.
    var holders: [(editor: WeakEditor, order: Int, released: Bool)]
    /// A Save has used the record up. Only its file is left.
    var consumed = false
    /// A commit is about to use the record up, so it no longer covers other windows.
    var claimed = false

    @MainActor init(_ editor: DraftSession, token: String) {
      version = editor.value
      base = editor.base
      self.token = token
      holders = [(WeakEditor(value: editor), editor.editOrder, false)]
    }

    @MainActor func matches(_ editor: DraftSession) -> Bool {
      !consumed && !claimed && isEdit(editor.value, of: editor.base)
    }

    /// Two windows can type the same text on different saved versions. Those are different edits.
    func isEdit(_ version: Draft, of base: Draft?) -> Bool {
      self.version.sameContent(as: version) && base.map(self.base.sameContent) == true
    }
  }

  /// The windows that one activation tries again share the refusals, so each edit is tried once.
  final class Activation {
    fileprivate let isRetry: Bool
    init(isRetry: Bool = false) { self.isRetry = isRetry }

    fileprivate var refused = [(editor: DraftSession, order: Int)]()
  }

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
    saving editor: DraftSession? = nil,
    validating: (@MainActor () async throws -> Void)? = nil,
    _ change: (inout DraftDocument) throws -> T
  ) async throws -> (Int, T) {
    for attempt in 0...1 {
      let opened = try await read()
      try await validating?()
      var document = opened.document
      let result = try change(&document)
      // Other windows can take or leave the record until the commit starts.
      let own = editor.flatMap(ownRecord)
      var closingEmpty = closingEmpty
      if let own { closingEmpty?.tokens.insert(own.token) }
      let consuming = consuming ?? (closingEmpty == nil ? own?.token : nil)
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
      if let own { stored[own.id]?.claimed = true }
      defer {
        if let own, stored[own.id]?.token == own.token { stored[own.id]?.claimed = false }
      }
      do {
        let revision = try await vault.commit(
          encoded.text, expected: opened.revision, keep: encoded.keep + held,
          consuming: consuming, closingEmpty: closingEmpty)
        if let id = stored.first(where: { $0.value.token == consuming })?.key {
          stored[id]?.consumed = true
        }
        if closingEmpty != nil, revision == opened.revision { return (revision, result) }
        guard revision == opened.revision + 1 else { throw DraftFailure.invalid }
        committed?(revision, document, document.drafts != opened.document.drafts)
        return (revision, result)
      } catch DraftFailure.stale where attempt == 0 {
        continue
      } catch {
        // Storage may have used the record up before the failure.
        if let own, let record = stored[own.id] { unconfirmed[own.id, default: []].append(record) }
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
      offer(Recovery(version: edit, base: base, token: token), of: edit.id)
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
    if let records = try? await records() { offer(records[id], of: id) }
  }

  /// The person decides about this record from now on, so it no longer covers any window's edit.
  private func offer(_ record: Recovery?, of id: Draft.ID) {
    previous?[id] = record
    stored[id] = nil
    unconfirmed[id] = nil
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
    let editor = DraftSession(self, profile: profile, base: base, value: value)
    if let token {
      self.stored[id] = StoredRecovery(editor, token: token)
    }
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
    _ edit: Draft, base: Draft, profile: String, saving editor: DraftSession,
    policy: DraftSession.SavePolicy
  ) async throws -> DraftRevision {
    try edit.validate()
    readers[edit.id, default: PendingReads()].count += 1
    defer { finishRead(edit.id) }
    var attempt: Draft?
    func store(in document: inout DraftDocument) throws -> Draft {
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
    let revision: Int
    let saved: Draft
    do {
      (revision, saved) = try await update(saving: editor) { document in
        let draft = try store(in: &document)
        attempt = draft
        return draft
      }
    } catch {
      if let attempt { editor.saveFailed(attempt) }
      throw error
    }
    scheduleSync()
    return DraftRevision(
      source: source, matchesEdit: saved.sameContent(as: edit), number: revision, draft: saved)
  }

  func discard(_ base: Draft, profile: String, ifLastEditor editor: DraftSession?) async throws {
    let empty = editor.map { EmptyDraftClose(id: $0.value.id, tokens: []) }
    _ = try await update(closingEmpty: empty, saving: editor) { document in
      guard try vault.profile(base.connection) == profile else { throw DraftFailure.stale }
      // An empty Close must leave the stored base available to recover another window's edits.
      if let editor, readers[base.id] != nil || otherEditor(of: base.id, besides: editor) != nil {
        return
      }
      document.drafts.removeAll { $0.sameContent(as: base) }
    }
    scheduleSync()
  }

  /// Brings the recovery records of this window's Draft up to date with the edits of all windows.
  /// Throws when storage refuses this window's own edit, or the removal of its undone one.
  func store(_ editor: DraftSession, in activation: Activation = Activation()) async throws {
    try await serially { [self] in try await storeRecords(editor, in: activation) }
  }

  /// Gives up the edit of a closing window. It keeps its record when this fails.
  func abandon(_ editor: DraftSession) async throws {
    try await serially { [self] in
      editor.closing = true
      do { try await storeRecords(editor, in: Activation()) } catch {
        editor.closing = false
        throw error
      }
      for id in records(heldBy: editor) { release(id) { $0 === editor } }
    }
  }

  private func records(heldBy editor: DraftSession) -> Set<Draft.ID> {
    Set(stored.keys).union(unconfirmed.keys).filter { id in
      versions(of: id).contains { $0.holders.contains { $0.editor.value === editor } }
    }
  }

  /// Every version of the record that the file can hold.
  private func versions(of id: Draft.ID) -> [StoredRecovery] {
    [stored[id]].compactMap(\.self) + unconfirmed[id, default: []]
  }

  private func storeRecords(_ editor: DraftSession, in activation: Activation) async throws {
    defer { savedDrafts = [] }
    let unknown = try await compareWithDrafts(editor, in: activation)
    try await storeRecord(of: editor.value.id, for: editor, in: activation, besides: unknown)
    // After a move, the old record stays until the new one is stored.
    for id in records(heldBy: editor) where id != editor.value.id {
      do {
        try await storeRecord(of: id, for: editor, in: activation, besides: unknown)
      } catch {
        if !editor.hasEdit { throw error }
      }
    }
  }

  /// Stores the newest edit that storage accepts. A record that nobody needs is removed.
  private func storeRecord(
    of id: Draft.ID, for requester: DraftSession, in activation: Activation,
    besides unknown: [(editor: DraftSession, order: Int)]
  ) async throws {
    var refusal: (any Error)?
    var tried = activation.refused + unknown
    await confirmRecord(of: id)
    // Windows can change their edits during a write, so look again after each one.
    while let editor = newestEditor(of: id, besides: tried) {
      if isStored(editor) { break }
      let needed = versions(of: id).flatMap { neededOrders(of: $0, id: id) }
      if needed.contains(where: { $0 > recordOrder(of: editor) }) { break }
      let order = editor.editOrder
      tried.append((editor, order))
      // Only a window's own autosave can replace the only copy of another window's text.
      if activation.isRetry || editor !== requester,
        versions(of: id).contains(where: { isOnlyCopy($0, id: id, besides: editor) })
      {
        continue
      }
      // A window with an autosave due writes its edit then. One that saves or closes decides itself.
      guard editor === requester || !editor.autosaveDue else { continue }
      do {
        stored[id] = withAllHolders(try await journal(editor), of: id)
        unconfirmed[id] = nil
        break
      } catch {
        activation.refused.append((editor, order))
        if editor === requester { refusal = error }
        await confirmRecord(of: id)
      }
    }
    share(id)
    if let refusal { throw refusal }
    guard let record = stored[id], neededOrders(of: record, id: id).isEmpty else { return }
    do { try await vault.forget(id: id, token: record.token) } catch {
      unconfirmed[id, default: []].append(record)
      // Only a window that had this edit has to try again.
      if record.holders.contains(where: { $0.editor.value === requester }) { throw error }
      return
    }
    if stored[id]?.token == record.token { stored[id] = nil }
  }

  /// Finds out which edits the stored Drafts already have. For a failed Save, only the Draft that it
  /// wrote counts, because the person can discard another one with the same text. Returns the edits
  /// that nobody can tell yet. They must not take the record from another window.
  private func compareWithDrafts(_ requester: DraftSession, in activation: Activation) async throws
    -> [(editor: DraftSession, order: Int)]
  {
    let edits = editors.compactMap(\.value).filter { editor in
      editor.changed && !editor.closed && !editor.closing
        && (hasFailedSave(editor) || sharesRecord(editor))
    }.map { (editor: $0, order: $0.editOrder, value: $0.value) }
    guard !edits.isEmpty else { return [] }
    let drafts: [Draft]
    do { drafts = try await read().document.drafts } catch {
      // An autosave after typing still writes, because its text is new.
      let unknown = edits.filter {
        activation.isRetry || $0.editor !== requester || hasFailedSave($0.editor)
      }
      if unknown.contains(where: { $0.editor === requester }), !isStored(requester) { throw error }
      return unknown.map { ($0.editor, $0.order) }
    }
    for (editor, _, value) in edits {
      let landed = editor.failedSaves.contains { save in
        save.sameText(as: value) && drafts.contains { $0.id == save.id && $0.sameContent(as: save) }
      }
      editor.landed = landed ? value : nil
    }
    savedDrafts = drafts
    return []
  }

  /// The record certainly has the latest edit of this window.
  private func isStored(_ editor: DraftSession) -> Bool {
    let id = editor.value.id
    return unconfirmed[id] == nil && stored[id]?.matches(editor) == true
  }

  private func hasFailedSave(_ editor: DraftSession) -> Bool {
    editor.failedSaves.contains { $0.sameText(as: editor.value) }
  }

  /// Another window has or had an edit for the same record.
  private func sharesRecord(_ editor: DraftSession) -> Bool {
    let id = editor.value.id
    return editors.compactMap(\.value).contains {
      $0 !== editor && $0.hasEdit && $0.value.id == id
    } || versions(of: id).contains { $0.holders.contains { $0.editor.value !== editor } }
  }

  /// Waits for the running changes, and finds out what a commit of this window can use up.
  func confirmRecords() async throws {
    try await serially { [self] in
      for id in unconfirmed.keys { await confirmRecord(of: id) }
    }
  }

  /// Finds out which version the file holds after a failed change. It stays unconfirmed while the
  /// file cannot be read, and the next checkpoint then writes its edit again.
  private func confirmRecord(of id: Draft.ID) async {
    guard let changes = unconfirmed[id], let records = try? await records(),
      // A Save can fail during the read, and the file can differ again.
      unconfirmed[id]?.count == changes.count
    else { return }
    if let file = records[id], let token = file.token {
      if token != stored[id]?.token {
        var record = changes.last { $0.isEdit(file.version, of: file.base) }
        record?.token = token
        stored[id] = record.map { withAllHolders($0, of: id) }
      }
    } else if stored[id]?.consumed != true {
      // Storage does not list a record that a Save has used up.
      stored[id] = nil
    }
    unconfirmed[id] = nil
    // A window can have returned to the edit that the file holds.
    share(id)
  }

  /// A window can have the edit of an earlier write that got no reply, and type on since.
  private func withAllHolders(_ record: StoredRecovery, of id: Draft.ID) -> StoredRecovery {
    var record = record
    for version in versions(of: id)
    where !version.consumed && version.isEdit(record.version, of: record.base) {
      for holder in version.holders
      where !record.holders.contains(where: {
        $0.editor.value === holder.editor.value && $0.order == holder.order
      }) {
        record.holders.append(holder)
      }
    }
    return record
  }

  private func newestEditor(
    of id: Draft.ID, besides tried: [(editor: DraftSession, order: Int)]
  ) -> DraftSession? {
    editors.compactMap(\.value)
      .filter { editor in
        editor.hasEdit && editor.value.id == id
          && !tried.contains { $0.editor === editor && $0.order == editor.editOrder }
      }
      .max { recordOrder(of: $0) < recordOrder(of: $1) }
  }

  /// Every window with the edit of this record holds it. The others release it once they do not
  /// need it, because a window that goes away later must not look like one that still does.
  private func share(_ id: Draft.ID) {
    // A close can still fail, so its window releases the record at the end.
    release(id) { !needs(id, $0) && !($0.closing && $0.changed) }
    change(id) { record in
      for editor in editors.compactMap(\.value) where editor.hasEdit && record.matches(editor) {
        record.holders.removeAll { $0.editor.value === editor }
        record.holders.append((WeakEditor(value: editor), editor.editOrder, false))
      }
    }
  }

  private func release(_ id: Draft.ID, where finished: (DraftSession) -> Bool) {
    change(id) { record in
      for index in record.holders.indices {
        if let holder = record.holders[index].editor.value, finished(holder) {
          record.holders[index].released = true
        }
      }
    }
  }

  /// Changes every version alike, because each one can turn out to be the one in the file.
  private func change(_ id: Draft.ID, _ update: (inout StoredRecovery) -> Void) {
    if var record = stored[id] {
      update(&record)
      stored[id] = record
    }
    if var records = unconfirmed[id] {
      for index in records.indices { update(&records[index]) }
      unconfirmed[id] = records
    }
  }

  /// The places of the edits that still need this record.
  private func neededOrders(of record: StoredRecovery, id: Draft.ID) -> [Int] {
    record.holders.filter {
      // Nobody has undone the edit of a window that is gone.
      !$0.released && ($0.editor.value.map { needs(id, $0) } ?? true)
    }.map { holder in
      let order = isSaved(record.version) ? -1 : holder.order
      // A window with such text has given up its earlier edit.
      guard let editor = holder.editor.value, !editor.closed else { return order }
      return min(order, recordOrder(of: editor))
    }
  }

  /// Another window needs this text, but is gone or has typed on, so nobody could store it again.
  private func isOnlyCopy(_ record: StoredRecovery, id: Draft.ID, besides editor: DraftSession)
    -> Bool
  {
    var others = record
    others.holders.removeAll { holder in
      holder.editor.value.map { $0 === editor || $0.hasEdit && record.matches($0) } == true
    }
    return neededOrders(of: others, id: id).contains { $0 >= 0 }
  }

  /// The edit order, but last for text that the Draft already has. Recovery does not offer such
  /// text, so its record must not replace the edit of another window.
  private func recordOrder(of editor: DraftSession) -> Int {
    isSaved(editor.value) ? -1 : editor.editOrder
  }

  private func isSaved(_ version: Draft) -> Bool {
    savedDrafts.contains { $0.sameContent(as: version) }
  }

  private func needs(_ id: Draft.ID, _ holder: DraftSession) -> Bool {
    guard holder.changed, !holder.closing else { return false }
    if holder.closed { return true }
    return !holder.hasLanded
      && (holder.value.id == id || stored[holder.value.id]?.matches(holder) != true)
  }

  private func journal(_ editor: DraftSession) async throws -> StoredRecovery {
    var record = StoredRecovery(editor, token: "")
    guard try vault.profile(record.version.connection) == editor.profile,
      try vault.profile(record.base.connection) == editor.profile,
      recovery(of: record.version.id) == nil
    else { throw DraftFailure.stale }
    do { record.token = try await self.record(record.version, base: record.base) } catch {
      unconfirmed[record.version.id, default: []].append(record)
      throw error
    }
    return record
  }

  /// The record that a commit of this window can use up: the one of its edit, unless another window
  /// needs it too. After a move, that can still be the old one.
  private func ownRecord(of editor: DraftSession) -> (id: Draft.ID, token: String)? {
    let held = records(heldBy: editor)
    let id = editor.value.id
    guard let id = held.contains(id) ? id : held.first else { return nil }
    // Another window can have typed this edit again since the last write.
    share(id)
    guard var record = stored[id] else { return nil }
    record.holders.removeAll { $0.editor.value === editor }
    return neededOrders(of: record, id: id).isEmpty ? (id, record.token) : nil
  }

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

  func nextEditOrder() -> Int {
    editCount += 1
    return editCount
  }

  /// Tries again the autosaves that storage refused, in every open composer.
  func retryAutosaves() {
    let open = editors.compactMap(\.value).filter { !$0.closed }
    // A pending autosave tries on its own.
    let idle = open.filter { !$0.autosavePending }
    // A window that moves to a conflict copy no longer competes for the original's record.
    for editor in idle { editor.followMoves() }
    for editor in idle {
      // The age of text that only the editor holds is unknown, so it must not compete with a newer
      // edit of another window.
      let peers = open.filter {
        $0 !== editor && $0.hasEdit && !$0.nextRecords.isDisjoint(with: editor.nextRecords)
      }
      if peers.isEmpty || editor.changed && peers.allSatisfy({ $0.editOrder < editor.editOrder }) {
        editor.takeEditorText()
      }
    }
    let activation = Activation(isRetry: true)
    for editor in idle { _ = try? editor.queueCheckpoint(in: activation) }
  }

  /// A sync can store the text of a shared record, which then gives way to another
  /// window's edit. It can also replace what a failed Save stored, which then needs a record.
  func storeSharedEdits() {
    let prior = journaling
    journaling = Task {
      // A write that is still running can change which windows share a record.
      await prior?.value
      let activation = Activation(isRetry: true)
      for editor in editors.compactMap(\.value)
      where !editor.autosaveDue
        && (hasFailedSave(editor) || editor.hasEdit && sharesRecord(editor))
      {
        _ = try? editor.queueCheckpoint(in: activation)
      }
    }
  }

  func otherEditor(of id: Draft.ID, besides editor: DraftSession) -> DraftSession? {
    editors.lazy.compactMap(\.value).first { $0 !== editor && !$0.closed && $0.value.id == id }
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
