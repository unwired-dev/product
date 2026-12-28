import Foundation
import MailDomain

private struct Publication {
  let id: Draft.ID
  let prior: DraftBase?
  let local: Draft?

  var draft: Draft? { local == nil ? nil : prior?.pending?.draft ?? local }
  var version: Int { (prior?.version ?? 0) + 1 }

  func record(_ updatedAt: Double?) -> DraftBase {
    DraftBase(
      id: id, draft: draft, version: version, updatedAt: updatedAt,
      removedHere: draft == nil ? true : nil)
  }
}

private struct PublishedAsset: Hashable {
  let id, digest: String
  let size: Int

  init?(_ asset: DraftAsset) {
    guard asset.state == .complete, let digest = asset.digest, let size = asset.size else {
      return nil
    }
    id = asset.id
    self.digest = digest
    self.size = size
  }
}

private struct Merge {
  var published = Set<PublishedAsset>()
  var moved: [(Draft, Draft)] = []
  var writes: [Publication] = []
}

private func same(_ lhs: Draft?, _ rhs: Draft?) -> Bool {
  lhs?.sameContent(as: rhs) ?? (rhs == nil)
}

extension DraftDocument {
  // Only edits that differ from a confirmed publication can be stranded by a failed pass.
  fileprivate var unconfirmed: Set<Draft.ID> {
    let bases = Dictionary(uniqueKeysWithValues: synced.map { ($0.id, $0) })
    return Set(
      drafts.compactMap { draft in
        guard let base = bases[draft.id], base.updatedAt != nil, base.pending == nil,
          draft.sameContent(as: base.draft)
        else { return draft.id }
        return nil
      })
  }

  // A sealed record version names one immutable value. An absent, unreadable,
  // replayed or unsupported record cannot authorize an overwrite or deletion.
  fileprivate mutating func merge(_ pull: (records: [DraftRecordValue], unreadable: [Draft.ID]))
    throws -> Merge
  {
    var result = Merge()
    var removed = [Draft.ID: (draft: Draft, version: Int)]()
    var skipped = Set(pull.unreadable)
    // An ordinary admission hides the Draft locally. Until Undo closes,
    // a background sync must neither retire it remotely nor import it again.
    skipped.formUnion(try entries.filter { $0.state == .waiting }.map(\.id))
    let rows = Dictionary(grouping: pull.records, by: \.id)
    var bases = Dictionary(uniqueKeysWithValues: synced.map { ($0.id, $0) })
    var listed = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0) })
    for base in synced where base.updatedAt != nil && rows[base.id] == nil {
      skipped.insert(base.id)
    }
    for (id, entries) in rows where !skipped.contains(id) {
      let prior = bases[id]
      guard entries.count == 1, let row = entries.first, row.updatedAt.isFinite else {
        skipped.insert(id)
        continue
      }
      var incoming: DraftBase
      do {
        let draft = try row.draft.map { try decodeDraftValue(Draft.self, Data($0.utf8)) }
        incoming = DraftBase(id: id, draft: draft, version: row.version, updatedAt: row.updatedAt)
        try incoming.validate()
      } catch {
        skipped.insert(id)
        continue
      }
      if let prior, prior.updatedAt != nil, row.version <= prior.version {
        if row.version != prior.version || prior.draft != incoming.draft
          || row.updatedAt != prior.updatedAt
        {
          skipped.insert(id)
        }
        continue
      }
      let local = listed[id]
      let remote = incoming.draft
      var base = prior?.draft
      if let pending = prior?.pending, pending.version == row.version, pending.draft == remote {
        base = remote  // This device's own write, even if its reply was lost.
      } else if prior?.updatedAt == nil && local != nil && remote != nil && !same(base, remote) {
        base = nil
      }

      if local == nil, base != nil {
        if let remote, !same(base, remote) {
          let copy = remote.copyForConflict(preserving: row.version)
          listed[copy.id] = copy
        } else if remote == nil, prior?.version == row.version - 1 {
          incoming.removedHere = true
        }
      } else if same(local, base) {
        if remote == nil, let local, let prior, prior.updatedAt != nil,
          prior.draft == local, prior.version == row.version - 1
        {
          removed[id] = (local, prior.version)
        }
        listed[id] = remote
      } else if let local, !same(local, remote), !same(remote, base) {
        let copy = local.copyForConflict()
        listed[id] = remote
        listed[copy.id] = copy
        result.moved.append((local, copy))
      }
      bases[id] = incoming
    }

    // A peer's copy can arrive before its tombstone. Follow only an
    // untouched copy of the exact publication the tombstone replaced.
    // Untagged or ambiguous siblings stay available for explicit selection.
    var matches = [Draft.ID: [(Draft, Draft)]]()
    for record in bases.values where record.version == 1 {
      guard let copy = record.draft, copy.conflict == true, copy == listed[copy.id],
        let marker = copy.id.rawValue.range(of: "-conflict-", options: .backwards),
        let root = Draft.ID(rawValue: String(copy.id.rawValue[..<marker.lowerBound])),
        let source = removed[root],
        copy.id.rawValue[marker.upperBound...].hasPrefix("v\(source.version)-")
      else { continue }
      var rebound = source.draft
      rebound.id = copy.id
      rebound.conflict = true
      if rebound == copy { matches[source.draft.id, default: []].append((source.draft, copy)) }
    }
    // A previously confirmed but now unreadable sibling still makes the
    // choice ambiguous. Never follow a skipped record itself.
    for targets in matches.values where targets.count == 1 {
      if let target = targets.first, !skipped.contains(target.1.id) { result.moved.append(target) }
    }

    drafts = listed.values.sorted { $0.id < $1.id }
    synced = bases.values.sorted { $0.id < $1.id }
    // A confirmed record already has its chunks. Editing on another
    // device must not require room to download them into its local store.
    for record in synced where record.updatedAt != nil {
      if let draft = record.draft {
        result.published.formUnion(draft.assets.compactMap(PublishedAsset.init))
      }
    }
    for id in Set(listed.keys).union(bases.keys).subtracting(skipped).sorted() {
      let prior = bases[id]
      if prior?.pending != nil || prior?.updatedAt == nil || !same(prior?.draft, listed[id]) {
        result.writes.append(Publication(id: id, prior: prior, local: listed[id]))
      }
    }
    return result
  }
}

extension DraftRepository {
  public func synchronize() async throws {
    scheduled?.cancel()
    scheduled = nil
    requested = true
    if let synchronizing { return try await synchronizing.value }
    let task = Task {
      defer { synchronizing = nil }
      var pending = syncWarnings
      do {
        repeat {
          requested = false
          for attempt in 0..<3 {
            if try await pass(&pending) { break }
            if attempt == 2 { throw DraftFailure.stale }
          }
        } while requested
      } catch {
        // A save can join a suspended transfer after it took its snapshot.
        // If that read fails too, the last established set still stands.
        syncWarnings = (try? await read())?.document.unconfirmed ?? pending
        throw error
      }
    }
    synchronizing = task
    try await task.value
  }

  private func pass(_ pending: inout Set<Draft.ID>) async throws -> Bool {
    let current = try await read().document
    pending = current.unconfirmed
    let known = Set(current.drafts.map(\.id) + current.synced.map(\.id))
    let pull = try await vault.pull(known: Array(known))
    let merged: Merge
    let remaining: Set<Draft.ID>
    do {
      (_, (merged, remaining)) = try await update { document in
        (try document.merge(pull), document.unconfirmed)
      }
    } catch {
      // Storage can have kept the change.
      storeSharedEdits()
      throw error
    }
    pending = remaining
    for (original, copy) in merged.moved { follow(original, to: copy) }
    // Even without a change, because an earlier sync can have made it without a reply.
    storeSharedEdits()
    var published = merged.published
    // Publish preserved copies before retiring their originals.
    for write in merged.writes.sorted(by: { $0.draft != nil && $1.draft == nil }) {
      try Task.checkCancellation()
      if try await !publish(write, published: &published) { return false }
      pending.remove(write.id)
    }
    syncWarnings = pending
    return true
  }

  private func publish(_ write: Publication, published: inout Set<PublishedAsset>) async throws
    -> Bool
  {
    let prior = write.prior
    if let draft = write.draft {
      for asset in draft.assets.compactMap(PublishedAsset.init) where !published.contains(asset) {
        do {
          try await vault.upload(id: asset.id, digest: asset.digest, size: asset.size)
        } catch DraftFailure.missingAsset {
          // A conflict may still reference another device's verified chunks.
          _ = try await vault.download(id: asset.id, digest: asset.digest, size: asset.size)
        }
        published.insert(asset)
      }
    }
    // Discard during an upload wins. Persist the exact intent before dispatch
    // and never advance the confirmed version floor on an uncertain reply.
    let (_, intent) = try await update { document -> DraftBase? in
      let index = document.synced.firstIndex { $0.id == write.id }
      guard try !document.entries.contains(where: { $0.id == write.id && $0.state == .waiting }),
        index.map({ document.synced[$0] }) == prior,
        document.drafts.first(where: { $0.id == write.id }) == write.local
      else { return nil }
      var intent = write.record(nil)
      if let index, var base = prior {
        if base.updatedAt != nil || write.draft == nil {
          if let draft = write.draft {
            base.pending = DraftBase.Pending(draft: draft, version: write.version)
          }
          intent = base
        }
        document.synced[index] = intent
      } else {
        document.synced.append(intent)
      }
      return intent
    }
    guard let intent else { return false }
    let text = try write.draft.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
    guard
      let updatedAt = try await vault.push(
        id: write.id, version: write.version, draft: text, expected: prior?.updatedAt)
    else { return false }
    let (_, settled) = try await update { document in
      guard let index = document.synced.firstIndex(of: intent) else { return false }
      document.synced[index] = write.record(updatedAt)
      return document.drafts.first(where: { $0.id == write.id }) == write.draft
    }
    return settled
  }
}
