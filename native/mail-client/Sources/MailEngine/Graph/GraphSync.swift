import Foundation
import MailDomain

extension InboxState.Checkpoint {
  var graphValid: Bool {
    guard historyId == nil, pageToken == nil, seen == nil,
      kind == "graph-listing" || kind == "graph-current" && link != nil
    else { return false }
    guard let link else { return true }
    guard let path = try? GraphReader.resource(link) else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count == 4 && parts[0] == "mailFolders" && GraphReader.named(parts[1])
      && parts[2] == "messages" && parts[3] == "delta"
  }
}

extension GraphReader {
  // A page is published only together with its next cursor. On a conflict
  // the worker discards the entire response and reads the winner's cursor.
  func advance(_ state: inout InboxState, view: String, roles: Roles, initial: Bool)
    async throws -> (done: Bool, expired: Bool, arrivals: [InboxMessage], changed: Set<String>)
  {
    let index = state.views?.firstIndex { $0.label == view }
    let previous = index.flatMap { state.views?[$0] }
    let before = previous?.messages ?? (view == "INBOX" ? state.messages : [])
    let checkpoint = view == "INBOX" ? state.checkpoint : previous?.checkpoint
    let page =
      initial || checkpoint == nil
      ? nil : try await delta(view, link: checkpoint?.link, roles: roles)
    var next = InboxState.Checkpoint(kind: "graph-listing")
    var rows = before, arrivals = [InboxMessage]()
    var listed = [InboxMessage](), updated = [InboxMessage]()
    var done = false, ids = Set<String>(), relisted = false
    if let page, checkpoint?.kind == "graph-current" {
      let changed = try await changed(page.ids, view: view, roles: roles)
      ids = page.ids
      updated = changed
      let known = Set(before.map(\.id))
      let merged = before.filter { !page.ids.contains($0.id) } + changed
      rows = Array(merged.sorted(by: InboxMessage.newer).prefix(200))
      let edge = max(
        checkpoint?.refillUntil ?? "", before.count == 200 ? before.last?.receivedAt ?? "" : "")
      if view == "INBOX" {
        arrivals = changed.filter { $0.unread && !known.contains($0.id) && $0.receivedAt > edge }
      }
      state.graphHistory?.record(view, ids: page.ids, rows: changed)
      if !edge.isEmpty && merged.filter({ $0.receivedAt >= edge }).count < 200 {
        // A newer arrival must wait for its own delta page, even after a restart.
        let kept = Set(merged.map(\.id))
        let top = 200 - merged.filter { $0.receivedAt > edge }.count
        listed = try await listing(view, roles: roles, until: edge, top: top).rows.filter {
          !kept.contains($0.id) && $0.receivedAt <= edge
        }
        rows = Array((merged + listed).sorted(by: InboxMessage.newer).prefix(200))
      }
      next = .init(kind: "graph-current", link: page.link, lists: checkpoint?.lists)
      done = page.ids.isEmpty && page.final
    } else if let page, !page.final {
      next.link = page.link
    } else {
      // On first use or expiry, list before and again after the full round.
      // Keep that round's final link to cover mail arriving during the relist.
      rows = try await listing(view, roles: roles).rows
      listed = rows
      relisted = true
      if let page {
        next = .init(kind: "graph-current", link: page.link, lists: view == "INBOX" ? true : nil)
      }
    }
    if !listed.isEmpty,
      let history = state.graphHistory?.folders.first(where: { $0.folder == view })?.history
    {
      let cached = Set(rows.map(\.id))
      let removed = Set(history.changes.filter { $0.message == nil }.map(\.id))
      let restored = listed.filter { removed.contains($0.id) || !cached.contains($0.id) }
      state.graphHistory?.record(view, ids: Set(restored.map(\.id)), rows: restored)
    }
    if view == "INBOX" { state.replaceInbox(rows) }
    // Microsoft does not say where a message went that left the folder.
    let aside = ((state.snoozedMail ?? []) + (state.leavingMail ?? []))
      .filter { $0.inView(view) }.map(\.id)
    // A new listing does not say whether the folder still has what it has no place for.
    let checked = relisted ? Set(aside) : ids.intersection(aside)
    if relisted { updated = try await changed(checked, view: view, roles: roles) }
    if view == "INBOX" {
      let inbox = Set(rows.map(\.id))
      state.setAside(updated.filter { !inbox.contains($0.id) }, replacing: checked)
      state.checkpoint = next
    } else {
      guard let index else { throw MailboxFailure.invalidated }
      // Another folder can give up its place among the cached views.
      state.setAside(updated.filter { checked.contains($0.id) }, replacing: checked)
      state.views?[index] = .init(label: view, messages: rows, checkpoint: next)
    }
    return (done, page == nil && checkpoint?.kind == "graph-current", arrivals, ids)
  }
}
