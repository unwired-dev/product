import Foundation
import MailDomain

// Same encrypted pass, overlay and fold cursor as mailbox-document.ts. New files
// become reachable only with the CAS that advances the document.
struct GmailHistory: Codable, Sendable {
  struct Segment: Codable {
    let name: String
    let count: Int

    func read(from store: any GmailHistoryStore) async throws -> [InboxMessage] {
      let text = try await store.segment(name)
      let rows = try JSONDecoder().decode([InboxMessage].self, from: Data(text.utf8))
      guard rows.count == count else { throw MailboxFailure.unavailable }
      return rows
    }
  }

  struct Pass: Codable {
    var segments: [Segment] = []
    var pageToken: String?
    var complete: Bool?
  }

  struct Change: Codable, Equatable {
    let id: String
    let message: InboxMessage?

    var withoutAddressees: Self { .init(id: id, message: message?.withoutAddressees) }
  }

  struct Fold: Codable {
    var segment = 0
    let through: Int
    var found: [String] = []
    var newest: String?
  }

  var total: Int?
  var current = Pass()
  var previous: Pass?
  var changes: [Change] = []
  var reconcilingThrough, held: Int?
  var folding: Fold?
  var bodies, reconciling: [String]?

  var displayed: Pass { previous ?? current }

  func page(
    _ index: Int, from store: any GmailHistoryStore, includingNewerChanges: Bool = false
  ) async throws -> [(message: InboxMessage, segment: String?)] {
    let segments = displayed.segments
    guard segments.indices.contains(index) || index == 0 && segments.isEmpty else { return [] }
    let segment = segments.isEmpty ? nil : segments[index]
    let rows = try await segment?.read(from: store) ?? []
    guard !changes.isEmpty else { return rows.map { ($0, segment?.name) } }
    // Place each restoration between consecutive page boundaries, including
    // either end of a completed pass. Never scan the whole archive for one page.
    // A cumulative list already merges newer IDs. It must not depend on a
    // preceding segment that may be missing from the local store.
    let upper =
      index == 0 || includingNewerChanges
      ? nil : try await segments[index - 1].read(from: store).last
    let lower = index + 1 >= segments.count && displayed.complete == true ? nil : rows.last
    var merged = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let stored = merged.keys
    for change in changes {
      merged[change.id] = nil
      guard let row = change.message,
        upper.map({ InboxMessage.newer($0, row) }) != false,
        lower.map({ !InboxMessage.newer($0, row) }) != false
      else { continue }
      merged[row.id] = row
    }
    // An overlay-only row loses its authority when that change disappears.
    return merged.values.sorted(by: InboxMessage.newer).map {
      ($0, stored.contains($0.id) ? segment?.name : nil)
    }
  }

  var names: Set<String> { Set((current.segments + (previous?.segments ?? [])).map(\.name)) }
  var foldDue: Bool {
    folding != nil
      || (reconcilingThrough == nil && previous == nil
        && changes.count - (held ?? 0) >= 200
        && (!current.segments.isEmpty || current.complete == true))
  }

  var valid: Bool {
    let segments = current.segments + (previous?.segments ?? [])
    return segments.allSatisfy {
      $0.count >= 0 && $0.name.wholeMatch(of: #/[a-z0-9]{1,32}/#) != nil
    }
      && names.count == segments.count && (0...changes.count).contains(reconcilingThrough ?? 0)
      && (0...changes.count).contains(folding?.through ?? 0)
      && (0...current.segments.count).contains(folding?.segment ?? 0)
      && (0...changes.count).contains(held ?? 0)
      && changes.allSatisfy { $0.message == nil || $0.id == $0.message?.id }
  }

  mutating func restart() {
    if previous == nil && !current.segments.isEmpty { previous = current }
    current = Pass()
    folding = nil
    held = nil
    reconcilingThrough = changes.count
    reconciling = (reconciling ?? []) + (bodies ?? [])
    bodies = nil
  }

  mutating func record(_ ids: Set<String>, rows: [InboxMessage]) {
    guard !ids.isEmpty else { return }
    let frozen = folding?.through ?? reconcilingThrough ?? 0
    let retained = changes.enumerated().filter {
      $0.offset < frozen || !ids.contains($0.element.id)
    }
    if let held {
      let count = retained.prefix { $0.offset < held }.count
      self.held = count == 0 ? nil : count
    }
    let found = Dictionary(
      uniqueKeysWithValues: rows.filter { $0.inView("ALL_MAIL") }.map { ($0.id, $0) })
    changes =
      retained.map(\.element)
      + ids.sorted().map {
        Change(id: $0, message: found[$0]).withoutAddressees
      }
    bodies?.removeAll { ids.contains($0) && found[$0] == nil }
    reconciling?.removeAll { ids.contains($0) && found[$0] == nil }
  }

  private func write(_ rows: [InboxMessage], into files: inout [String: String]) throws -> [Segment]
  {
    guard !rows.isEmpty else { return [] }
    let name = UUID().uuidString.lowercased().replacing("-", with: "")
    files[name] = String(
      decoding: try JSONEncoder().encode(rows.map(\.withoutAddressees)), as: UTF8.self)
    return [Segment(name: name, count: rows.count)]
  }

  mutating func append(_ page: GmailReader.Page, from store: any GmailHistoryStore) async throws
    -> [String: String]
  {
    var files = [String: String]()
    let rows = page.rows.filter { $0.inView("ALL_MAIL") }
    let ids = Set(rows.map(\.id))
    // A shifting continuation can repeat earlier IDs. Apply everything above
    // the committed boundary by ID and append only the strictly older suffix.
    let boundary = try await current.segments.last?.read(from: store).last
    let overlap = rows.prefix { row in boundary.map { !InboxMessage.newer($0, row) } ?? false }
    let changed = page.ids.intersection(changes.map(\.id)).union(overlap.map(\.id))
    record(changed, rows: rows.filter { changed.contains($0.id) })
    current.segments += try write(Array(rows.dropFirst(overlap.count)), into: &files)
    advance(ids: ids, token: page.next)
    return files
  }

  mutating func appendGraph(_ rows: [InboxMessage], token: String?, complete: Bool) throws
    -> [String: String]
  {
    var files = [String: String]()
    current.segments += try write(rows, into: &files)
    if complete || token != nil { advance(ids: Set(rows.map(\.id)), token: token) }
    return files
  }

  private mutating func advance(ids: Set<String>, token: String?) {
    current.pageToken = token
    if let waiting = reconciling {
      bodies = (bodies ?? []) + waiting.filter(ids.contains)
      reconciling = waiting.filter { !ids.contains($0) }
    }
    if token == nil {
      current.complete = true
      previous = nil
      changes.removeFirst(reconcilingThrough ?? 0)
      reconcilingThrough = nil
      reconciling = nil
    }
  }

  // Freeze the overlay prefix while replacing up to twenty segments per commit.
  // Concurrent changes after that prefix remain authoritative across restart.
  mutating func fold(from store: any GmailHistoryStore) async throws -> [String: String] {
    var cursor = folding ?? Fold(through: changes.count)
    let prefix = changes.prefix(cursor.through)
    let updates = Dictionary(prefix.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    var found = Set(cursor.found)
    var kept = Array(current.segments.prefix(cursor.segment))
    let remaining = current.segments.dropFirst(cursor.segment)
    var files = [String: String]()
    var oldest: InboxMessage?
    for segment in remaining.prefix(20) {
      let rows = try await segment.read(from: store)
      cursor.newest = cursor.newest ?? rows.first?.receivedAt
      oldest = rows.last
      var merged = rows.compactMap { row -> InboxMessage? in
        if found.contains(row.id) { return nil }
        guard let change = updates[row.id] else { return row }
        found.insert(row.id)
        return change.message
      }
      if let oldest, let newest = cursor.newest {
        for row in updates.values.compactMap(\.message)
        where InboxMessage.newer(row, oldest) && row.receivedAt <= newest
          && found.insert(row.id).inserted
        {
          merged.append(row)
        }
      }
      kept +=
        merged == rows ? [segment] : try write(merged.sorted(by: InboxMessage.newer), into: &files)
    }
    if remaining.count > 20 {
      cursor.segment = kept.count
      cursor.found = Array(found)
      current.segments = kept + remaining.dropFirst(20)
      folding = cursor
      return files
    }
    var first = [InboxMessage](), last = [InboxMessage](), pending = [Change]()
    changes.removeFirst(cursor.through)
    let later = Set(changes.map(\.id))
    for row in updates.values.compactMap(\.message).sorted(by: InboxMessage.newer)
    where !found.contains(row.id) {
      if row.receivedAt > (cursor.newest ?? "") {
        first.append(row)
      } else if current.complete == true || row.receivedAt == oldest?.receivedAt {
        last.append(row)
      } else if !later.contains(row.id) {
        pending.append(Change(id: row.id, message: row))
      }
    }
    current.segments = try write(first, into: &files) + kept + write(last, into: &files)
    held = pending.isEmpty ? nil : pending.count
    changes = pending + changes
    folding = nil
    return files
  }
}
