import Foundation
import MailDomain

extension InboxState.Checkpoint {
  var graphValid: Bool {
    guard historyId == nil, pageToken == nil, seen == nil,
      kind == "graph-listing" || kind == "graph-current" && link != nil else { return false }
    guard let link else { return true }
    return (try? GraphReader.resource(link))?.wholeMatch(of: #/mailFolders\/[a-zA-Z0-9_=-]+\/messages\/delta/#) != nil
  }
}

extension GraphReader {
  // A page is published only together with its next cursor. On a conflict
  // the worker discards the entire response and reads the winner's cursor.
  func advance(_ state: inout InboxState, view: String, roles: Roles, initial: Bool)
    async throws -> (done: Bool, arrivals: [InboxMessage])
  {
    let index = state.views?.firstIndex { $0.label == view }
    let previous = index.flatMap { state.views?[$0] }
    let before = previous?.messages ?? (view == "INBOX" ? state.messages : [])
    let checkpoint = view == "INBOX" ? state.checkpoint : previous?.checkpoint
    let page = initial || checkpoint == nil ? nil : try await delta(view, link: checkpoint?.link, roles: roles)
    var next = InboxState.Checkpoint(kind: "graph-listing")
    var rows = before, arrivals = [InboxMessage]()
    var done = false
    if let page, checkpoint?.kind == "graph-current" {
      let changed = try await changed(page.ids, view: view, roles: roles)
      let ids = Set(before.map(\.id))
      let merged = before.filter { !page.ids.contains($0.id) } + changed
      rows = Array(merged.sorted(by: InboxMessage.newer).prefix(200))
      if view == "INBOX" {
        arrivals = changed.filter { !ids.contains($0.id) && $0.receivedAt >= (state.synchronizedAt ?? "") }
      }
      state.graphHistory?.record(view, ids: page.ids, rows: changed)
      if checkpoint?.refillUntil != nil || before.count == 200 && !ids.isSubset(of: merged.map(\.id)) {
        rows = try await listing(view, roles: roles).rows
      }
      next = .init(kind: "graph-current", link: page.link, lists: checkpoint?.lists)
      done = page.ids.isEmpty && page.final
    } else if let page, !page.final {
      next.link = page.link
    } else {
      // On first use or expiry, list before and again after the full round.
      // Keep that round's final link to cover mail arriving during the relist.
      rows = try await listing(view, roles: roles).rows
      if let page { next = .init(kind: "graph-current", link: page.link, lists: view == "INBOX" ? true : nil) }
    }
    if view == "INBOX" {
      state.replaceInbox(rows)
      state.checkpoint = next
    } else {
      if let index { state.views?.remove(at: index) }
      state.views = [.init(label: view, messages: rows, checkpoint: next)] + (state.views ?? []).prefix(7)
    }
    return (done, arrivals)
  }
}
