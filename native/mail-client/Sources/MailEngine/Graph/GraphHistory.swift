import Foundation
import MailDomain

// Same per-folder checkpoints as mailbox-document.ts. The shared encrypted
// segment store adopts the files and the document in one revision.
struct GraphHistory: Codable, Sendable {
  struct Folder: Codable {
    let folder: String
    var round, link, scan: String?
    var edge: [String]?
    struct Check: Codable {
      let until: String
      var edge: [String]
    }
    var check: Check?
    var history = GmailHistory()

    var valid: Bool {
      guard GraphReader.valid(folder), history.valid, round == nil || link == nil,
        (0...Int(Int32.max)).contains(history.total ?? 0),
        (history.current.segments + (history.previous?.segments ?? [])).allSatisfy({
          $0.count <= Int32.max
        })
      else { return false }
      return [history.current.pageToken, check?.until].compactMap { $0 }.allSatisfy {
        $0.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z/#)
          != nil
      }
    }

    mutating func reconcile(_ ids: Set<String>, final: Bool) {
      // A deletion before an offset can skip mail. Rewind to the last
      // receipt boundary, excluding every identity stored since then.
      if let check, !ids.isDisjoint(with: check.edge) {
        history.current.complete = nil
        history.current.pageToken = check.until
        edge = check.edge
        scan = nil
        self.check = nil
      } else {
        if !ids.isDisjoint(with: edge ?? []) { scan = nil }
        if final { check = nil }
      }
    }

    mutating func append(_ page: [InboxMessage], next: String?) throws -> [String: String] {
      let seen = Set(edge ?? [])
      let rows = page.filter { !seen.contains($0.id) }
      let until = history.current.pageToken
      if scan != nil, let until, check == nil { check = Check(until: until, edge: edge ?? []) }
      check?.edge += rows.map(\.id)
      let oldest = rows.last?.receivedAt ?? until
      if oldest != until { edge = nil }
      if let oldest { edge = (edge ?? []) + rows.filter { $0.receivedAt == oldest }.map(\.id) }
      if next == nil { edge = nil }
      scan = oldest == until ? next : nil
      let changed = Set(history.changes.map(\.id))
      let restored = rows.filter { changed.contains($0.id) }
      history.record(Set(restored.map(\.id)), rows: restored)
      return try history.appendGraph(rows, token: next == nil ? nil : oldest, complete: next == nil)
    }

    mutating func fold(_ store: any GmailHistoryStore) async throws -> [String: String] {
      let files = try await history.fold(from: store)
      let written = try files.values.flatMap {
        try JSONDecoder().decode([InboxMessage].self, from: Data($0.utf8))
      }
      func skipped(_ ids: [String], through date: String) -> [String] {
        Array(Set(ids).union(written.filter { $0.receivedAt <= date }.map(\.id))).sorted()
      }
      if let until = history.current.pageToken { edge = skipped(edge ?? [], through: until) }
      if let check { self.check?.edge = skipped(check.edge, through: check.until) }
      return files
    }
  }

  struct Inventory: Codable {
    struct Walk: Codable {
      var pending: [String] = [GraphReader.folders()]
      var seen: [String] = []
      var wellKnown, links: [String]?
      var pages: Int?
    }
    var found: [String]?
    var partial: Bool?
    var walk: Walk?
  }

  var inventory: Inventory?
  var folders: [Folder] = []
  var names: Set<String> { Set(folders.flatMap { $0.history.names }) }
  var valid: Bool {
    Set(folders.map(\.folder)).count == folders.count
      && folders.allSatisfy(\.valid) && (0...20_000).contains(inventory?.walk?.pages ?? 0)
      && names.count == folders.reduce(0) { $0 + $1.history.names.count }
  }

  /// Mail whose latest change says that it left the Inbox.
  var departed: Set<String> {
    let changes = folders.first { $0.folder == "INBOX" }?.history.changes ?? []
    let latest = Dictionary(changes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    return Set(latest.values.filter { $0.message == nil }.map(\.id))
  }

  mutating func record(_ view: String, ids: Set<String>, rows: [InboxMessage]) {
    guard !ids.isEmpty, let index = folders.firstIndex(where: { $0.folder == view }) else { return }
    folders[index].history.record(ids, rows: rows)
  }

  func progress(limited: Bool) -> (downloaded: Int, total: Int?, complete: Bool) {
    let known =
      !limited || inventory?.found != nil && inventory?.walk == nil && inventory?.partial != true
    let passes = folders.map(\.history)
    let downloaded = passes.reduce(0) { count, pass in
      count + pass.displayed.segments.reduce(0) { $0 + $1.count }
    }
    let totals = passes.compactMap(\.total)
    return (
      downloaded, known && totals.count == passes.count ? totals.reduce(0, +) : nil,
      known && folders.allSatisfy { $0.history.current.complete == true && $0.check == nil }
    )
  }
}

extension InboxState {
  // A cached window can lag behind its folder delta. Preserve departures and returns
  // when a fold or replacement pass consumes the last change for a cached row.
  mutating func adopt(_ next: GraphHistory) {
    let previous = graphHistory
    func mark(_ rows: inout [InboxMessage], folder: String) {
      guard !rows.isEmpty, let old = previous?.folders.first(where: { $0.folder == folder }) else {
        return
      }
      let remaining = next.folders.first { $0.folder == folder }
      func latest(_ history: GmailHistory?) -> [String: GmailHistory.Change] {
        Dictionary(
          (history?.changes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
      }
      let pending = latest(remaining?.history)
      let prior = latest(old.history)
      for index in rows.indices {
        let id = rows[index].id
        if remaining == nil {
          rows[index].left = true
        } else if let change = pending[id] {
          if change.message == nil { rows[index].addressees = nil }
        } else if let change = prior[id] {
          rows[index].left = change.message == nil ? true : nil
        }
        if rows[index].left == true { rows[index].addressees = nil }
      }
    }
    mark(&messages, folder: "INBOX")
    for index in views?.indices ?? 0..<0 {
      guard var view = views?[index] else { continue }
      mark(&view.messages, folder: view.label)
      views?[index] = view
    }
    // A full window does not show whether mail that waits for the rules has left.
    rules?.settle(left: next.departed)
    graphHistory = next
  }
}

extension GraphReader {
  struct HistoryRun: Sendable {
    var walked = false
    var done = Set<String>()
    var restarted = Set<String>()
    var emptyPages = 0
  }

  private func walk(_ inventory: inout GraphHistory.Inventory, roles: Roles) async throws {
    var walk = inventory.walk ?? .init()
    guard !walk.pending.isEmpty else { throw MailboxFailure.unavailable }
    let url = walk.pending.removeFirst()
    let path = try Self.resource(url)
    guard path.wholeMatch(of: #/mailFolders(\/[a-zA-Z0-9_=-]+\/childFolders)?/#) != nil else {
      throw MailboxFailure.unavailable
    }
    let reply = try await request(.read(url))
    var partial = false
    if reply.status != 404 {
      let page: Page<Folder> = try decode(reply)
      var seen = Set(walk.seen + (walk.wellKnown ?? []))
      for item in page.value {
        guard Self.valid(item.id) else { throw MailboxFailure.unavailable }
        if !seen.insert(item.id).inserted { partial = true; continue }
        if roles[item.id] == nil {
          walk.seen.append(item.id)
        } else {
          walk.wellKnown = (walk.wellKnown ?? []) + [item.id]
        }
        if (item.childFolderCount ?? 0) > 0 { walk.pending.append(Self.folders(item.id)) }
      }
      if let next = page.next {
        if (try? Self.resource(next)) != path || next == url || walk.links?.contains(next) == true {
          partial = true
        } else {
          walk.pending.append(next)
          walk.links = (walk.links ?? []) + [url]
        }
      }
    }
    let pages = (walk.pages ?? 0) + 1
    walk.pages = pages
    partial = partial || walk.seen.count > 10_000 || pages >= 20_000 && !walk.pending.isEmpty
    if walk.pending.isEmpty || partial {
      inventory = .init(found: Array(walk.seen.prefix(10_000)), partial: partial ? true : nil)
    } else {
      inventory.walk = walk
    }
  }

  func backfill(
    _ state: inout InboxState, roles: Roles, run: inout HistoryRun,
    skipping failed: Set<String>, store: any GmailHistoryStore
  )
    async throws -> [String: String]?
  {
    var saved = state.graphHistory ?? GraphHistory()
    let walking = state.labelsLimited == true && (!run.walked || saved.inventory?.walk != nil)
    if walking {
      var inventory = saved.inventory ?? .init()
      try await walk(&inventory, roles: roles)
      run.walked = inventory.walk == nil
      saved.inventory = inventory
    } else if state.labelsLimited != true {
      saved.inventory = nil
    }
    // A mailbox can lack Archive.
    var wanted = ["INBOX"] + ["SENT", "ARCHIVE"].filter(roles.values.contains)
    wanted += (state.labels ?? []).map(\.id)
    wanted += (saved.inventory?.found ?? []) + (saved.inventory?.walk?.seen ?? [])
    var known = Set(saved.folders.map(\.folder))
    let added = wanted.filter { !run.done.contains($0) && known.insert($0).inserted }
    let count = saved.folders.count
    if saved.inventory?.partial != true && saved.inventory?.walk == nil {
      let keep = Set(wanted)
      saved.folders.removeAll { !keep.contains($0.folder) }
    }
    if walking || !added.isEmpty || count != saved.folders.count {
      saved.folders += added.map { .init(folder: $0) }
      state.adopt(saved)
      return [:]
    }
    let folders = saved.folders
    func first(_ matches: (GraphHistory.Folder) -> Bool) -> Int? {
      folders.firstIndex { !failed.contains($0.folder) && matches($0) }
    }
    guard
      let index = first({ $0.history.foldDue })
        ?? first({ $0.history.total == nil })
        ?? first({ $0.link != nil && (!run.done.contains($0.folder) || $0.check != nil) })
        ?? first({ $0.history.current.complete != true })
    else { return nil }
    var entry = folders[index]
    let view = entry.folder
    var files = [String: String]()
    do {
      if entry.history.foldDue {
        files = try await entry.fold(store)
      } else if entry.history.total == nil {
        struct Count: Decodable { let totalItemCount: Int }
        let reply = try await request(
          .read(Self.root + Self.path(view) + "?$select=totalItemCount"))
        if reply.status == 404 { throw Missing.folder }
        let count: Count = try decode(reply)
        guard (0...Int(Int32.max)).contains(count.totalItemCount) else {
          throw MailboxFailure.unavailable
        }
        entry.history.total = count.totalItemCount
      } else if entry.link == nil || !run.done.contains(view) || entry.check != nil
        || entry.round != nil
      {
        if let page = try await delta(view, link: entry.round ?? entry.link, roles: roles) {
          if entry.link != nil {
            let rows = try await changed(page.ids, view: view, roles: roles).rows
            state.settle(located: rows, in: view)
            entry.history.record(page.ids, rows: rows)
            entry.reconcile(page.ids, final: page.final)
          }
          if page.final || entry.link != nil {
            entry.round = nil
            entry.link = page.link
          } else {
            entry.round = page.link
          }
          if page.final { run.done.insert(view) } else { run.done.remove(view) }
          run.emptyPages = !page.final && page.ids.isEmpty ? run.emptyPages + 1 : 0
        } else {
          guard run.restarted.insert(view).inserted else { throw MailboxFailure.unavailable }
          entry.history.restart()
          entry = .init(folder: view, history: entry.history)
          run.done.remove(view)
        }
      } else {
        let page = try await listing(
          view, roles: roles, until: entry.history.current.pageToken,
          scan: entry.scan, history: true)
        state.settle(located: page.rows, in: view)
        files = try entry.append(page.rows, next: page.next)
        run.emptyPages = files.isEmpty && page.next != nil ? run.emptyPages + 1 : 0
      }
      guard run.emptyPages < 200 else { throw MailboxFailure.unavailable }
      saved.folders[index] = entry
    } catch Missing.folder {
      saved.folders.remove(at: index)
      run.done.insert(view)
    }
    state.adopt(saved)
    return files
  }
}
