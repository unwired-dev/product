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

extension InboxState {
  /// Opening a folder or moving a message in first saves an Inbox that Microsoft never listed.
  var unlisted: Bool {
    checkpoint.kind == "graph-listing" && checkpoint.lists != true && synchronizedAt == nil
  }
}

extension GraphReader {
  struct Step {
    let done, expired: Bool
    var arrivals = [InboxMessage]()
    var changed = Set<String>()
    /// Mail that was read or has left the Inbox.
    var left = Set<String>()
    /// Mail that Microsoft says has left the Inbox. It can be back by now.
    var removed = Set<String>()
    /// Microsoft's version of each message that this step read for the Inbox.
    var versions = [String: String]()
  }

  // A page is published only together with its next cursor. On a conflict
  // the worker discards the entire response and reads the winner's cursor.
  // `snoozed` are the snoozed Threads, or nil while they are unknown, and `new` those that no
  // earlier step knew.
  func advance(
    _ state: inout InboxState, view: String, roles: Roles, snoozed: Set<String>?, new: Set<String>
  ) async throws -> Step {
    try await locate(state.aside.filter { new.contains($0.conversation) }, in: &state, roles: roles)
    // One that cannot be read does not keep the others from being placed.
    for row in view == "INBOX" ? state.unplacedMail ?? [] : [] {
      try await locate([row], in: &state, roles: roles)
    }
    let index = state.views?.firstIndex { $0.label == view }
    let previous = index.flatMap { state.views?[$0] }
    let before = previous?.messages ?? (view == "INBOX" ? state.messages : [])
    let checkpoint = view == "INBOX" ? state.checkpoint : previous?.checkpoint
    let unlisted = view == "INBOX" && state.unlisted
    let page =
      unlisted || checkpoint == nil
      ? nil : try await delta(view, link: checkpoint?.link, roles: roles)
    var next = InboxState.Checkpoint(kind: "graph-listing")
    var rows = before, arrivals = [InboxMessage]()
    var listed = [InboxMessage](), updated = [InboxMessage](), versions = [String: String]()
    var done = false, ids = Set<String>(), left = Set<String>(), relisted = false
    let edge = max(
      checkpoint?.refillUntil ?? "", before.count == 200 ? before.last?.receivedAt ?? "" : "")
    func arrived(_ rows: [InboxMessage]) -> [InboxMessage] {
      let known = Set(before.map(\.id))
      return rows.filter { $0.unread && !known.contains($0.id) && $0.receivedAt > edge }
    }
    if let page, checkpoint?.kind == "graph-current" {
      let changed: [InboxMessage]
      (changed, versions) = try await self.changed(page.ids, view: view, roles: roles)
      ids = page.ids
      updated = changed
      let merged = before.filter { !page.ids.contains($0.id) } + changed
      rows = Array(merged.sorted(by: InboxMessage.newer).prefix(200))
      if view == "INBOX" {
        arrivals = arrived(changed)
        left = ids.subtracting(changed.filter(\.unread).map(\.id))
      }
      state.graphHistory?.record(view, ids: page.ids, rows: changed)
      if !edge.isEmpty && merged.filter({ $0.receivedAt >= edge }).count < 200 {
        // A newer arrival must wait for its own delta page, even after a restart.
        let kept = Set(merged.map(\.id))
        let top = 200 - merged.filter { $0.receivedAt > edge }.count
        let refill = try await listing(view, roles: roles, until: edge, top: top)
        listed = refill.rows.filter { !kept.contains($0.id) && $0.receivedAt <= edge }
        for row in listed { versions[row.id] = refill.versions[row.id] }
        rows = Array((merged + listed).sorted(by: InboxMessage.newer).prefix(200))
      }
      next = .init(kind: "graph-current", link: page.link, lists: checkpoint?.lists)
      done = page.ids.isEmpty && page.final
    } else if let page, !page.final {
      next.link = page.link
      next.lists = checkpoint?.lists
    } else {
      // On first use or expiry, list before and again after the full round.
      // Keep that round's final link to cover mail arriving during the relist.
      (rows, versions, _) = try await listing(view, roles: roles)
      listed = rows
      relisted = true
      next.lists = view == "INBOX" ? true : nil
      if let page {
        next = .init(kind: "graph-current", link: page.link, lists: next.lists)
        // No later change names what came since the first of the two lists.
        if view == "INBOX" { arrivals = arrived(rows) }
      }
    }
    if !listed.isEmpty,
      let history = state.graphHistory?.folders.first(where: { $0.folder == view })?.history
    {
      // A delta that expired did not bring what only the new list has.
      let cached = Set((relisted ? before : rows).map(\.id))
      let removed = Set(history.changes.filter { $0.message == nil }.map(\.id))
      let restored = listed.filter { removed.contains($0.id) || !cached.contains($0.id) }
      state.graphHistory?.record(view, ids: Set(restored.map(\.id)), rows: restored)
    }
    let window = Set(rows.map(\.id))
    // Another client can move snoozed mail to a folder, and newer mail can take its place there. The
    // commit keeps only what is snoozed, and Snoozed lists none of Junk or Trash.
    if view == "INBOX" {
      state.replaceInbox(rows)
    } else if rows.count == 200, let last = rows.last {
      let displaced = before.filter {
        !window.contains($0.id) && !ids.contains($0.id) && InboxMessage.newer(last, $0)
      }
      // After a new listing, each of them costs a request.
      state.keepAside(
        relisted
          ? displaced.filter { snoozed?.contains($0.conversation) != false } : displaced)
    }
    // Microsoft does not say where a message went that left the folder.
    let aside = state.aside.filter { $0.inView(view) }
    // A new listing leaves out what left the folder, and what it has no place for.
    let oldest = rows.count == 200 ? rows.last?.receivedAt ?? "" : ""
    let departed = Set(
      relisted
        ? (before + aside).filter { !window.contains($0.id) && $0.receivedAt > oldest }.map(\.id)
        : [])
    state.graphHistory?.record(view, ids: departed, rows: [])
    // What is here now has left the folder that it was kept for.
    let found = ids.intersection(aside.map(\.id)).union(updated.map(\.id)).union(departed)
      .union(relisted ? window : [])
    if view == "INBOX" {
      state.setAside(updated.filter { !window.contains($0.id) }, replacing: found)
      state.checkpoint = next
    } else {
      guard let index else { throw MailboxFailure.invalidated }
      state.setAside(updated.filter { $0.inView("ALL_MAIL") }, replacing: found)
      state.views?[index] = .init(label: view, messages: rows, checkpoint: next)
    }
    // Another folder can have failed to say that this mail left it.
    let located = (relisted ? rows : listed) + updated
    state.dropCopies(of: Set(located.map(\.id)), keeping: located)
    // Microsoft names it in the delta of its new folder, which this device may not have opened.
    let kept = state.aside.filter { $0.inView(view) }
    let here = window.union(kept.map(\.id))
    let gone = (before + aside).filter { !here.contains($0.id) }
    // A new listing does not say whether the folder still has what it has no place for.
    let asked = (gone + (relisted ? kept : [])).filter {
      snoozed?.contains($0.conversation) == true
    }
    let known = state.cachedIDs.union(asked.map(\.id))
    // It can be snoozed until this is saved, and the next step then asks about it. Snoozed and the
    // Inbox leave out what left this folder until Microsoft says where it is.
    state.keepAside(
      gone.filter { !known.contains($0.id) }.map { row in
        var row = row
        if ids.contains(row.id) || departed.contains(row.id) { row.left = true }
        return row
      })
    try await locate(asked, in: &state, roles: roles)
    return Step(
      done: done, expired: page == nil && !unlisted && checkpoint != nil, arrivals: arrivals,
      changed: ids, left: left, removed: page?.removed ?? [], versions: versions)
  }

  /// Asks Microsoft where this mail is now, and keeps what is in a folder that this device knows.
  /// Another client can have made its folder since the list of folders was read, and the next sync
  /// asks again about mail in a folder that is not listed. It also asks again when Microsoft does
  /// not answer, because new mail does not wait for that.
  /// The downloaded mail can have it where it was, and a delta that expired does not say that it
  /// left.
  private func locate(_ rows: [InboxMessage], in state: inout InboxState, roles: Roles)
    async throws
  {
    guard !rows.isEmpty else { return }
    let ids = Set(rows.map(\.id))
    let downloaded = state.graphHistory?.folders.map(\.folder) ?? []
    let folders = Set(
      ["INBOX", "ARCHIVE", "SENT"] + (state.labels ?? []).map(\.id) + downloaded
        + rows.flatMap(\.labels))
    let others = (state.unplacedMail ?? []).filter { !ids.contains($0.id) }
    var unplaced = ids
    let placed: [InboxMessage]
    do {
      placed = try await self.placed(ids, roles: roles).map(\.row)
    } catch MailboxFailure.unavailable {
      state.unplacedMail = others + rows.filter { unplaced.remove($0.id) != nil }
      return
    }
    let found = placed.filter { folders.contains($0.labels[0]) }
    let listed = folders.union(roles.values)
    unplaced = Set(placed.filter { !listed.contains($0.labels[0]) }.map(\.id))
    state.unplacedMail = others + rows.filter { unplaced.remove($0.id) != nil }
    state.dropCopies(of: ids, keeping: placed)
    let cached = state.cachedIDs
    state.setAside(
      found.filter { $0.inView("ALL_MAIL") && !cached.contains($0.id) }, replacing: ids)
    for folder in downloaded {
      state.graphHistory?.record(folder, ids: ids, rows: found.filter { $0.inView(folder) })
    }
  }
}
