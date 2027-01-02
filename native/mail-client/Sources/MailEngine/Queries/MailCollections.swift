import Foundation
import MailDomain

// Preserve the maintained MailViewSchema representation, including an omitted Inbox folder.
private struct StoredView: Codable, Equatable {
  var mailbox, folder: String?
  var unified: MailboxSelection.Role?
  var pins, snoozed: Bool?

  init(_ view: MailboxSelection) {
    switch view {
    case .inboxes: break
    case .pins: pins = true
    case .snoozed: snoozed = true
    case .unified(let role): unified = role
    case .folder(let connection, let name): mailbox = connection.rawValue; folder = name
    }
  }

  var view: MailboxSelection? {
    if let mailbox {
      guard let connection = MailboxScope.Connection.ID(rawValue: mailbox), folder != "",
        unified == nil, pins != true, snoozed != true
      else { return nil }
      return .folder(connection: connection, name: folder ?? "INBOX")
    }
    guard folder == nil else { return nil }
    switch (unified, pins == true, snoozed == true) {
    case (let unified?, false, false): return .unified(unified)
    case (nil, true, false): return .pins
    case (nil, false, true): return .snoozed
    case (nil, false, false): return .inboxes
    default: return nil
    }
  }
}

private struct Search: Codable, Equatable {
  var id: String
  let profile: String
  var name: String
  let query: String
  let view: StoredView
  var conflict: Bool?

  var valid: Bool {
    !id.isEmpty && id.utf16.count <= 200 && !profile.isEmpty && view.view != nil
      && conflict != false
      && [name, query].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }
}

public struct SavedSearch: Sendable, Equatable {
  public let account: MailboxScope.Account
  public let id, profile, name, query: String
  public let view: MailboxSelection
  public let pending, conflict: Bool
}

private struct Searches: Codable {
  struct Sent: Codable {
    let id: String
    let version: Int
    let write: String
  }

  struct Base: Codable {
    let id: String
    let version: Int
    let updatedAt: Double
    let search: Search?
    let write: String

    func encode(to encoder: Encoder) throws {
      var values = encoder.container(keyedBy: CodingKeys.self)
      try values.encode(id, forKey: .id)
      try values.encode(version, forKey: .version)
      try values.encode(updatedAt, forKey: .updatedAt)
      try values.encode(search, forKey: .search)
      try values.encode(write, forKey: .write)
    }
  }

  struct Record: Codable {
    let search: Search?
    let write: String

    func encode(to encoder: Encoder) throws {
      var values = encoder.container(keyedBy: CodingKeys.self)
      try values.encode(search, forKey: .search)
      try values.encode(write, forKey: .write)
    }
  }

  var searches = [Search]()
  var synced: [Base]?
  var sent: [Sent]?

  var ids: Set<String> { Set(searches.map(\.id) + (synced ?? []).map(\.id)) }

  mutating func adopt(_ base: Base) {
    let prior = synced?.first { $0.id == base.id }
    guard base.version > (prior?.version ?? 0) else { return }
    let own = sent?.contains { $0.id == base.id && $0.write == base.write } == true
    sent?.removeAll { $0.id == base.id && $0.version <= base.version }
    synced = (synced ?? []).filter { $0.id != base.id } + [base]
    if own { return }
    let local = searches.first { $0.id == base.id }
    if var copy = local, local != prior?.search {
      guard let remote = base.search, remote != copy else { return }
      copy.id = UUID().uuidString
      copy.conflict = true
      searches.append(copy)
    }
    searches.removeAll { $0.id == base.id }
    if let remote = base.search { searches.append(remote) }
  }
}

private struct Pins: Codable {
  struct Pin: Codable {
    let connection: MailboxScope.Connection.ID
    let thread: String
    let pinnedAt: Double
  }
  struct Removal: Codable {
    let connection: MailboxScope.Connection.ID
    let thread: String
    let unpinnedAt: Double
  }
  struct Change: Codable, Equatable { let thread: String; let pinned: Bool; let at: Double }
  struct Record: Codable { let connection: MailboxScope.Connection.ID; let changes: [Change] }
  var pins = [Pin]()
  var unpinned: [Removal]?

  func changes(_ connection: MailboxScope.Connection.ID) -> [Change] {
    pins.filter { $0.connection == connection }.map {
      Change(thread: $0.thread, pinned: true, at: $0.pinnedAt)
    }
      + (unpinned ?? []).filter { $0.connection == connection }.map {
        Change(thread: $0.thread, pinned: false, at: $0.unpinnedAt)
      }
  }

  mutating func merge(_ connection: MailboxScope.Connection.ID, _ changes: [Change]) {
    var latest = [String: Change]()
    for change in self.changes(connection) + changes {
      if let old = latest[change.thread], old.at > change.at || old.at == change.at && !old.pinned {
        continue
      }
      latest[change.thread] = change
    }
    pins.removeAll { $0.connection == connection }
    unpinned = (unpinned ?? []).filter { $0.connection != connection }
    for change in latest.values.sorted(by: { $0.thread < $1.thread }) {
      if change.pinned {
        pins.append(Pin(connection: connection, thread: change.thread, pinnedAt: change.at))
      } else {
        unpinned?.append(
          Removal(connection: connection, thread: change.thread, unpinnedAt: change.at))
      }
    }
  }
}

func encoded(_ value: some Encodable) throws -> String {
  String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

// Reject unknown fields before replacing a whole document, especially a narrower view from a newer client.
func decode<T: Codable>(_ type: T.Type, _ text: String) throws -> T {
  let data = Data(text.utf8)
  let value = try JSONDecoder().decode(type, from: data)
  let original = try JSONSerialization.jsonObject(with: data) as? NSObject
  guard try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSObject == original
  else { throw SyncFailure.rejected }
  return value
}

@MainActor public final class MailCollections {
  // Profiles in one account edit a single encrypted document. Hold this queue
  // only from local read to commit, never across a network request.
  @MainActor final class Writes {
    var busy = false
    var pending = [CheckedContinuation<Void, Never>]()

    func acquire() async {
      if busy { await withCheckedContinuation { pending.append($0) } } else { busy = true }
    }

    func release() {
      if pending.isEmpty { busy = false } else { pending.removeFirst().resume() }
    }
  }

  private(set) var writes = Writes()
  let snoozeChanges = WaitLine()
  let vault: any CollectionOperations
  let profile: String
  let workers: [MailboxWorker]
  private var scopes: [MailboxScope] { workers.map(\.scope) }

  public init(_ vault: any CollectionOperations, profile: String, workers: [MailboxWorker]) {
    self.vault = vault
    self.profile = profile
    self.workers = workers.filter {
      $0.scope.account == vault.account && $0.owner.profile == profile
        && ($0.scope.profile ?? profile) == profile
    }
  }

  package static func forAccount(_ vault: any CollectionOperations, workers: [MailboxWorker])
    -> [String: MailCollections]
  {
    let writes = Writes()
    let profiles = Set(
      workers.filter { $0.scope.account == vault.account }.map { $0.owner.profile })
    return Dictionary(
      uniqueKeysWithValues: profiles.map { profile in
        let store = MailCollections(vault, profile: profile, workers: workers)
        store.writes = writes
        return (profile, store)
      })
  }

  private func read() async throws -> (Searches, Int) {
    let stored = try await vault.open(.searches)
    let doc = try stored.document.map { try decode(Searches.self, $0) } ?? Searches()
    let bases = doc.synced ?? []
    guard doc.searches.allSatisfy(\.valid), Set(doc.searches.map(\.id)).count == doc.searches.count,
      Set(bases.map(\.id)).count == bases.count,
      bases.allSatisfy({
        !$0.id.isEmpty && $0.version > 0 && $0.version < Int.max && !$0.write.isEmpty
          && ($0.search == nil || $0.search?.valid == true && $0.search?.id == $0.id)
      })
    else { throw SyncFailure.rejected }
    return (doc, stored.revision)
  }

  public func searches() async throws -> [SavedSearch] {
    let (doc, _) = try await read()
    return doc.searches.compactMap { item in
      guard item.profile == profile, let view = item.view.view else { return nil }
      return SavedSearch(
        account: vault.account, id: item.id, profile: profile, name: item.name, query: item.query,
        view: view, pending: doc.synced?.first { $0.id == item.id }?.search != item,
        conflict: item.conflict == true)
    }
  }

  public func save(
    name: String, query: String, view: MailboxSelection, replacing shown: SavedSearch? = nil
  )
    async throws
  {
    let item = Search(
      id: shown?.id ?? UUID().uuidString, profile: profile, name: name, query: query,
      view: StoredView(view), conflict: shown?.conflict == true ? true : nil)
    guard item.valid else { throw SyncFailure.rejected }
    try await change(shown, to: item)
  }

  public func remove(_ shown: SavedSearch) async throws { try await change(shown, to: nil) }

  private func change(_ shown: SavedSearch?, to item: Search?) async throws {
    var (doc, revision) = try await read()
    if let shown {
      guard shown.account == vault.account, shown.profile == profile,
        let index = doc.searches.firstIndex(where: { $0.id == shown.id && $0.profile == profile }),
        doc.searches[index].name == shown.name, doc.searches[index].query == shown.query,
        doc.searches[index].view.view == shown.view
      else { throw SyncFailure.changed }
      doc.searches.remove(at: index)
    }
    if let item { doc.searches.append(item) }
    _ = try await vault.save(.searches, document: encoded(doc), expected: revision)
  }

  public func pinned() async throws -> Set<MailboxProjection.PinID> {
    guard let text = try await vault.open(.pins).document else { return [] }
    let doc = try decode(Pins.self, text)
    return Set(
      doc.pins.compactMap { pin in
        guard let scope = scopes.first(where: { $0.connection.id == pin.connection }) else {
          return nil
        }
        return .init(scope: scope, profile: profile, key: pin.thread)
      })
  }

  public func pin(_ thread: MailboxProjection.PinID, pinned: Bool) async throws {
    try await pin([thread], pinned: pinned)
  }

  /// Pins or unpins every Thread in one save, or none. Returns the ones that were not already so.
  @discardableResult
  package func pin(
    _ threads: Set<MailboxProjection.PinID>, pinned: Bool
  ) async throws -> Set<MailboxProjection.PinID> {
    guard
      threads.allSatisfy({
        scopes.contains($0.scope) && $0.profile == profile && !$0.key.isEmpty
      })
    else { throw SyncFailure.rejected }
    await writes.acquire()
    defer { writes.release() }
    try Task.checkCancellation()
    let stored = try await vault.open(.pins)
    var doc = try stored.document.map { try decode(Pins.self, $0) } ?? Pins()
    var changed = Set<MailboxProjection.PinID>()
    for thread in threads {
      let connection = thread.scope.connection.id
      let prior = doc.changes(connection).first { $0.thread == thread.key }
      if (prior?.pinned ?? false) == pinned { continue }
      let at = max((Date().timeIntervalSince1970 * 1000).rounded(.down), (prior?.at ?? 0) + 1)
      doc.merge(connection, [.init(thread: thread.key, pinned: pinned, at: at)])
      changed.insert(thread)
    }
    guard !changed.isEmpty else { return [] }
    _ = try await vault.save(.pins, document: encoded(doc), expected: stored.revision)
    return changed
  }
}

extension MailCollections {
  /// Local edits commit offline. The account runs a pass on activation, reconnect and after edits.
  /// A document that cannot be read keeps none of the others from being sent.
  public func synchronize() async throws {
    var failure: (any Error)?
    for pass in [synchronizeSearches, synchronizePins, synchronizeSnoozes] {
      do { try await pass() } catch { failure = failure ?? error }
    }
    if let failure { throw failure }
  }

  private func synchronizeSearches() async throws {
    let (initial, _) = try await read()
    let pull = try await vault.pull(.searches, known: Array(initial.ids))
    var (doc, revision) = try await read()
    var skipped = Set(pull.unreadable)
    for row in pull.records {
      guard let text = row.content, let record = try? decode(Searches.Record.self, text),
        !record.write.isEmpty, !row.id.isEmpty, row.version > 0, row.version < Int.max,
        record.search == nil || record.search?.valid == true && record.search?.id == row.id
      else { skipped.insert(row.id); continue }
      doc.adopt(
        .init(
          id: row.id, version: row.version, updatedAt: row.updatedAt,
          search: record.search, write: record.write))
    }
    revision = try await vault.save(.searches, document: encoded(doc), expected: revision)
    for id in doc.ids.subtracting(skipped).sorted() {
      let item = doc.searches.first { $0.id == id }
      let base = doc.synced?.first { $0.id == id }
      guard item != base?.search, (item?.profile ?? base?.search?.profile) == profile else {
        continue
      }
      let version = (base?.version ?? 0) + 1
      let record = Searches.Record(search: item, write: UUID().uuidString)
      // Record the write before transport. Reading our own lost reply must not fork a later edit.
      doc.sent = (doc.sent ?? []) + [.init(id: id, version: version, write: record.write)]
      revision = try await vault.save(.searches, document: encoded(doc), expected: revision)
      guard
        let at = try await vault.push(
          .searches, id: id, version: version, content: encoded(record),
          expected: base?.updatedAt)
      else { throw SyncFailure.changed }
      doc.adopt(.init(id: id, version: version, updatedAt: at, search: item, write: record.write))
      revision = try await vault.save(.searches, document: encoded(doc), expected: revision)
    }
  }

  package func synchronizePins() async throws {
    let known = Set(scopes.map(\.connection.id))
    let pull = try await vault.pull(.pins, known: known.map(\.rawValue))
    let updates = try await mergePins(known: known, pull: pull)
    var conflict = false
    for (record, prior) in updates {
      let saved = try await vault.push(
        .pins, id: record.connection.rawValue, version: (prior?.version ?? 0) + 1,
        content: encoded(record), expected: prior?.updatedAt)
      if saved == nil { conflict = true }
    }
    if conflict { throw SyncFailure.changed }
  }

  private func mergePins(
    known: Set<MailboxScope.Connection.ID>,
    pull: (records: [CollectionRecord], unreadable: [String])
  ) async throws
    -> [(Pins.Record, CollectionRecord?)]
  {
    await writes.acquire()
    defer { writes.release() }
    try Task.checkCancellation()
    let stored = try await vault.open(.pins)
    var doc = try stored.document.map { try decode(Pins.self, $0) } ?? Pins()
    var changed = false
    var updates = [(Pins.Record, CollectionRecord?)]()
    for id in known where !pull.unreadable.contains(id.rawValue) {
      let row = pull.records.first { $0.id == id.rawValue }
      var remote = [Pins.Change]()
      if let row {
        guard row.version > 0, row.version < Int.max, let text = row.content,
          let record = try? decode(Pins.Record.self, text), record.connection == id,
          record.changes.allSatisfy({ !$0.thread.isEmpty })
        else { continue }
        remote = record.changes
      }
      let local = doc.changes(id).sorted { $0.thread < $1.thread }
      doc.merge(id, remote)
      let changes = doc.changes(id).sorted { $0.thread < $1.thread }
      if local != changes { changed = true }
      if changes != remote.sorted(by: { $0.thread < $1.thread }) {
        updates.append((.init(connection: id, changes: changes), row))
      }
    }
    if changed {
      _ = try await vault.save(.pins, document: encoded(doc), expected: stored.revision)
    }
    return updates
  }
}
