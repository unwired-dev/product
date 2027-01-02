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
  struct Step {
    let done, expired: Bool
    var arrivals = [InboxMessage]()
    var changed = Set<String>()
    /// Whether this step read what changed after the whole folder was listed.
    var current = false
    /// Microsoft's version of each message that this step read for the Inbox.
    var versions = [String: String]()
  }

  // A page is published only together with its next cursor. On a conflict
  // the worker discards the entire response and reads the winner's cursor.
  func advance(_ state: inout InboxState, view: String, roles: Roles, initial: Bool)
    async throws -> Step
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
    var listed = [InboxMessage](), versions = [String: String]()
    var done = false, ids = Set<String>()
    if let page, checkpoint?.kind == "graph-current" {
      let changed: [InboxMessage]
      (changed, versions) = try await self.changed(page.ids, view: view, roles: roles)
      ids = page.ids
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
      (rows, versions, _) = try await listing(view, roles: roles)
      listed = rows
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
    if view == "INBOX" {
      state.replaceInbox(rows)
      state.checkpoint = next
    } else {
      guard let index else { throw MailboxFailure.invalidated }
      state.views?[index] = .init(label: view, messages: rows, checkpoint: next)
    }
    return Step(
      done: done, expired: page == nil && checkpoint?.kind == "graph-current", arrivals: arrivals,
      changed: ids, current: page != nil && checkpoint?.kind == "graph-current", versions: versions)
  }
}
