import Foundation
import MailDomain
import Synchronization

extension MailboxProjection.Coverage {
  fileprivate mutating func missed(_ folder: String) {
    failedFolders.insert(folder)
    partial = true
  }

  // History progress describes the provider pass. The scrollable pass can be older
  // during replacement. A query may cover less than the provider has downloaded.
  mutating func measure(_ state: InboxState) {
    var covered = true
    if let current = state.imap {
      (downloaded, total, complete) = current.progress
      for folder in folders {
        guard let pass = current.pass(folder) else { covered = false; continue }
        pages = max(pages, pass.segments.count)
      }
    } else if let history = state.graphHistory {
      (downloaded, total, complete) = history.progress(limited: state.labelsLimited == true)
      let selected = history.folders.filter { folders.contains($0.folder) }
      covered = selected.count == folders.count
      pages = selected.map { $0.history.displayed.segments.count }.max() ?? 0
    } else if let history = state.history {
      downloaded = history.current.segments.reduce(0) { $0 + $1.count }
      total = history.total
      complete = history.current.complete == true
      covered = !folders.contains("SPAM") && !folders.contains("TRASH")
      if covered || folders.contains("ALL_MAIL") { pages = history.displayed.segments.count }
    }
    let unfinished = !complete
    downloading =
      unfinished
      && (state.history != nil || state.graphHistory != nil || state.imap?.history != nil)
    complete =
      complete && covered && !folders.isEmpty && !dropped && failedFolders.isEmpty
      && state.labelsLimited != true
    // A renumbered IMAP Inbox has only its downloaded history until the next synchronization.
    listed =
      (synchronizedAt != nil || !state.projected.isEmpty || state.imap?.pass("INBOX") != nil)
      && !folders.contains { state.awaits($0, unfinished: unfinished) }
  }
}

extension InboxState {
  /// Whether a folder other than the Inbox lists nothing because its first listing is to come.
  fileprivate func awaits(_ folder: String, unfinished: Bool) -> Bool {
    guard folder != "INBOX" else { return false }
    if let imap {
      return unfinished && imap.cache(folder) == nil && imap.pass(folder) == nil
    }
    guard let view = views?.first(where: { $0.label == folder }), view.messages.isEmpty
    else { return false }
    return view.listing != nil || (isGraph && view.checkpoint == nil)
  }
}

extension IMAPState {
  /// Whether all mail of a folder is saved, up to the newest that its window or history knows of.
  /// History keeps `complete` while it downloads what arrived since, and the window need not reach
  /// back to where history ends.
  func holdsAll(_ folder: String) -> Bool {
    let cache = cache(folder), pass = pass(folder)
    // An older app did not save what history last saw.
    if let pass, pass.next == nil { return false }
    let newest = max(cache?.uidNext ?? 0, UInt64(max(pass?.top ?? 0, pass?.next ?? 0)))
    // Nor what it moved into the folder since it read the window.
    if let cache, cache.whole == true, cache.flagsRead == true, cache.uidNext == newest {
      return true
    }
    guard let pass, pass.complete == true, pass.below == pass.above, pass.rereading == nil
    else { return false }
    return newest <= pass.top
      || cache?.uidNext == newest && cache?.messages.contains { $0.uid <= pass.top } == true
  }

  /// The messages moving into these folders, or moved there since they were last read. A move to
  /// another connection ends in this one's Trash.
  func moving(into folders: [String]) -> [Message] {
    (pending ?? []).filter { $0.action.destination.map(folders.contains) == true }.map(\.message)
      + (transfers ?? []).compactMap { Self.message($0.message) }
      + (arrivals ?? []).filter { folders.contains($0.folder) }.map(\.message)
  }

  func pass(_ folder: String) -> History? {
    guard let pass = history?.first(where: { $0.folder.utf8.elementsEqual(folder.utf8) }),
      isCurrent(pass)
    else { return nil }
    return pass
  }

  /// Whether the folder was renumbered since, so that the message's UID can name another one.
  func outdates(_ message: Message) -> Bool {
    (cache(message.folder)?.uidValidity ?? pass(message.folder)?.uidValidity ?? 0)
      > message.uidValidity
  }

  /// Whether the folder was not renumbered since.
  func isCurrent(_ pass: History) -> Bool {
    cache(pass.folder).map { $0.uidValidity == pass.uidValidity } != false
  }
}

extension MailboxWorker {
  // Search and paging can hide siblings. Resolve them from the same saved
  // folders as Pins, but group IMAP by conversation rather than by individual UID.
  func spamTargets(
    _ selection: [MailboxProjection.Row], in inbox: Inbox, leaving: Bool = false
  ) async throws -> [Row] {
    for row in selection { try validate(row.source, in: inbox) }
    let threads = Set(selection.map(\.id.thread.thread))
    let result = try await saved(.pins, in: inbox, query: nil, pins: threads, byConversation: true)
    let targets = result.rows.filter {
      leaving ? result.removed($0) == .spam && result.canRestore($0) : result.canSpam($0)
    }
    let ids = Set(targets.map(\.id))
    guard result.coverage.first?.failedFolders.isEmpty == true,
      selection.allSatisfy({ ids.contains($0.id) })
    else { throw MailboxFailure.invalidated }
    for row in selection { try validate(row.source, in: inbox) }
    return targets.map(\.source)
  }

  /// The other saved messages of an open message's Thread, newest first, on the side it was opened
  /// from: outside Spam and Trash none of theirs, and in one of those folders only its own. A server's
  /// copies of one message in several folders count once.
  func companions(of opened: MailboxProjection.Row, in inbox: Inbox) async throws
    -> [MailboxProjection.Row]
  {
    guard opened.message.thread != nil, !opened.message.isDraft else { return [] }
    let thread = opened.id.thread.thread
    var saved = try await saved(.pins, in: inbox, query: nil, pins: [thread], byConversation: true)
    // A search can find mail in a folder that the server made anew. What was saved of it is gone.
    if let copy = opened.source.imap {
      func gone(_ row: IMAPState.Message) -> Bool {
        row.folder == copy.folder && row.uidValidity < copy.uidValidity
      }
      saved.rows.removeAll { $0.source.imap.map(gone) == true }
      saved.drafts.removeAll(where: gone)
    }
    // Part of a Thread would read as all of it.
    guard let status = saved.coverage.first, !status.partial else {
      throw MailboxFailure.unavailable
    }
    let folder = opened.source.imap?.folder
    if let folder, status.draftFolders.contains(folder) { return [] }
    // A folder with both roles is neither Spam nor Trash to `removed`, but still stands apart.
    func apart(_ row: MailboxProjection.Row) -> Bool {
      guard let folder = row.source.imap?.folder else { return saved.removed(row) != nil }
      return folder != "INBOX" && status.protectedFolders.contains(folder)
    }
    let side = saved.removed(opened), alone = apart(opened)
    // \All and \Flagged list the mail of the other folders again, also of Spam and Trash.
    func virtual(_ row: MailboxProjection.Row) -> Bool {
      row.source.imap.map { status.virtualFolders.contains($0.folder) } == true
    }
    let drafts = Set(saved.drafts.map(\.id))
    func shows(_ row: MailboxProjection.Row) -> Bool {
      !drafts.contains(row.message.id) && apart(row) == alone && saved.removed(row) == side
        // A server can have several Trash or Spam folders.
        && (!alone || row.source.imap?.folder == folder)
        && row.source.imap.map({ status.draftFolders.contains($0.folder) }) != true
    }
    // A message found only there counts once it is known to be nowhere the Thread leaves out.
    var elsewhere: [IMAPState.Message]? = []
    if !alone {
      let listed = saved.rows.filter { !virtual($0) }.compactMap(\.source.imap)
      try await requireRoles(of: saved, thread: thread, listed: listed, in: inbox)
      if saved.rows.contains(where: virtual) {
        var copies = saved.rows.compactMap(\.source.imap)
        // Only these can be copies, out of all of Trash.
        let subjects = Set(copies.map { [$0.address, $0.subject] })
        elsewhere = try await leftOut(of: saved, in: inbox).map {
          ($0 + saved.drafts).filter { subjects.contains([$0.address, $0.subject]) }
        }
        // What a Message-ID ties to that mail counts as it, and can have the time of a copy that
        // lacks one.
        copies.removeAll { $0.messageID == nil }
        while let left = elsewhere {
          let same = copies.filter { copy in
            left.contains {
              status.virtualFolders.contains(copy.folder) ? copy.repeats($0) : copy.names($0)
            }
          }
          if same.isEmpty { break }
          elsewhere = left + same
          let ids = Set(same.map(\.id))
          copies.removeAll { ids.contains($0.id) }
        }
      }
    }
    func belongs(_ row: MailboxProjection.Row) -> Bool {
      guard !alone, virtual(row), let copy = row.source.imap else { return true }
      guard let elsewhere else { return false }
      return !elsewhere.contains { left in
        // Its folder can list that message as another row, by its Message-ID.
        copy.repeats(left)
          && (copy.messageID != nil
            || !elsewhere.contains { $0.folder == copy.folder && $0.names(left) })
      }
    }
    let rows = saved.rows.sorted(by: MailboxProjection.Row.newer).filter {
      $0.id != opened.id && shows($0) && belongs($0)
    }
    // The saved scan can know the opened message's Message-ID from history alone.
    let enriched = saved.rows.first { $0.id == opened.id } ?? opened
    // The folder that holds a message stands for its copies in \All and \Flagged.
    let copies = [enriched.source.imap].compactMap(\.self) + rows.compactMap(\.source.imap)
    let shown = Set(
      IMAPState.Message.grouped(copies).filter { !$0.contains { $0.id == opened.message.id } }
        .compactMap { group in
          (group.first { !status.virtualFolders.contains($0.folder) } ?? group.first)?.id
        })
    return rows.filter { $0.source.imap == nil || shown.contains($0.message.id) }
  }

  /// A partial LIST keeps the saved mail of a folder it leaves out, but not its role. The Thread's
  /// mail there could be a draft or in Trash, unless a listed folder holds the same message itself.
  private func requireRoles(
    of saved: MailboxProjection, thread: String, listed: [IMAPState.Message], in inbox: Inbox
  ) async throws {
    let rows = try await savedMail(of: saved, in: inbox) { imap, _ in
      let known = Set(imap.folders.map { Data($0.name.utf8) })
      let kept = imap.mailboxes.map(\.name) + (imap.history ?? []).map(\.folder)
      return Set(kept).filter { !known.contains(Data($0.utf8)) }.sorted()
    }
    let unlisted = rows.filter { $0.message.thread?.rawValue == thread && !$0.message.isDraft }
    guard !unlisted.isEmpty else { return }
    // Without a Message-ID, which listed rows are one message is a guess that must not decide here.
    let messages =
      IMAPState.Message.grouped(listed.filter { $0.messageID != nil })
      + listed.filter { $0.messageID == nil }.map { [$0] }
    for rows in Dictionary(grouping: unlisted.compactMap(\.imap), by: \.folder).values {
      let open = messages.filter { message in
        !rows.contains { message.contains(where: $0.names) }
      }
      let others = rows.filter { row in
        !messages.contains { $0.contains(where: row.names) }
      }
      guard IMAPState.Message.matched(others, to: open).count == others.count else {
        throw MailboxFailure.unavailable
      }
    }
  }

  /// The mail that a virtual folder can repeat, but the Thread leaves out: all of Spam, Trash and
  /// Drafts, whichever Thread it names, and what is on its way there. Nil until all of it is saved,
  /// and while LIST leaves out a folder, which could be one of these.
  private func leftOut(of saved: MailboxProjection, in inbox: Inbox) async throws
    -> [IMAPState.Message]?
  {
    var moving: [IMAPState.Message]? = []
    let rows = try await savedMail(of: saved, in: inbox) { imap, status in
      let folders = status.folders.filter { $0 != "INBOX" && status.protectedFolders.contains($0) }
      moving =
        imap.listsAll == true && folders.allSatisfy(imap.holdsAll)
        ? imap.moving(into: folders).map { message in
          var message = message
          message.messageID = message.messageID ?? saved.moving[message.id]?.messageID
          return message
        } : nil
      return moving == nil ? [] : folders
    }
    return moving.map { $0 + rows.compactMap(\.imap) }
  }

  /// The rows without those that a server's \All only repeats from Spam, Trash or Drafts, as far as
  /// those are saved. Mail that was set aside for Snoozed can have gone there too.
  private func withoutRemovedCopies(
    _ rows: [String: Row], state: InboxState, coverage: inout MailboxProjection.Coverage,
    window: UUID
  ) async throws -> [String: Row] {
    let aside = Set(state.imap?.snoozedMail?.map(\.id) ?? [])
    func isVirtual(_ row: Row) -> Bool {
      row.imap.map { coverage.virtualFolders.contains($0.folder) || aside.contains($0.id) } == true
    }
    guard let imap = state.imap, rows.values.contains(where: isVirtual) else { return rows }
    var outside = coverage
    outside.folders = coverage.protectedFolders.filter { $0 != "INBOX" }.sorted()
    outside.revealed = .max
    let removed =
      imap.moving(into: outside.folders)
      + (try await savedRows(
        state, window: window, allFolders: true, scan: true, previous: nil, coverage: &outside))
      .values.compactMap(\.imap)
    // A copy of mail in a part that cannot be read stays listed, and the list says that it failed.
    (coverage.failedFolders, coverage.partial) = (outside.failedFolders, outside.partial)
    return rows.filter { _, row in
      !isVirtual(row) || !removed.contains { row.imap?.repeats($0) == true }
    }
  }

  /// All saved mail of some folders, at the revision of `saved`.
  private func savedMail(
    of saved: MailboxProjection, in inbox: Inbox,
    folders: (IMAPState, MailboxProjection.Coverage) -> [String]
  ) async throws -> [Row] {
    let (base, state, initial) = try await savedState(.pins, in: inbox)
    guard base.revision.number == saved.coverage.first?.revision else {
      throw MailboxFailure.conflict
    }
    guard let imap = state.imap else { return [] }
    var coverage = initial
    coverage.folders = folders(imap, initial)
    guard !coverage.folders.isEmpty else { return [] }
    coverage.revealed = .max
    let rows = try await savedRows(
      state, window: inbox.id, allFolders: true, scan: true, previous: nil, coverage: &coverage)
    try await validateScan(base)
    guard !coverage.partial else { throw MailboxFailure.unavailable }
    return Array(rows.values)
  }

  /// One revision for the requested windows, history, overlays and saved bodies.
  func saved(
    _ view: MailboxSelection, in inbox: Inbox, query: SavedQuery?, pins: Set<String>,
    pages: Int = 0, previous: MailboxProjection? = nil, byConversation: Bool = false,
    bodies: BodySearch = .all, only match: (id: String, thread: Bool)? = nil,
    locally: Bool = false, whole: Bool = false
  ) async throws
    -> MailboxProjection
  {
    // A search, and the change of mail picked in one, take all mail of each Thread, also snoozed.
    let whole = whole || query != nil
    // The first list of a search waits for no server.
    let locally = locally || (query != nil && bodies == .none)
    let (base, state, initial) = try await savedState(view, in: inbox, locally: locally)
    var coverage = initial
    if coverage.dropped && query != nil { throw MailboxFailure.invalidated }
    // The first list of a search has only the cached views, however long the history is. Only
    // Microsoft's history knows all drafts. Pins leave them out, and elsewhere they offer fewer
    // commands, as every message does until then.
    let first = query != nil && bodies == .none && !(state.isGraph && view == .pins)
    if first && state.isGraph { coverage.draftsUnknown = true }
    // Without a page limit, count both passes and the changes the list cannot scroll to yet.
    let scan = !first && (query != nil || view.isProductOwned || pages == .max)
    coverage.revision = base.revision.number
    coverage.revealed = scan ? coverage.pages : first ? 0 : min(coverage.pages, pages)
    let snoozed = snoozed(in: state)
    // All Mail can have no other folder than the Inbox, and it lists snoozed mail.
    if !whole, match == nil, !byConversation, view.listsInbox, coverage.folders == ["INBOX"] {
      coverage.hidden = Set(snoozed.keys)
    }
    var departed: String?
    var result = MailboxProjection()
    coverage.kept = Set(state.imap?.snoozedMail?.map(\.id) ?? state.snoozedMail?.map(\.id) ?? [])
    let scanned =
      scan && query != nil ? previous?.scan.flatMap { $0.covers(coverage) ? $0 : nil } : nil
    let earlier = scanned?.kept == coverage.kept ? scanned?.rows : nil
    var candidates: [String: Row]
    if let earlier {
      candidates = earlier
    } else {
      candidates = try await savedRows(
        state, window: inbox.id, allFolders: view.isProductOwned,
        scan: scan, changes: first, previous: previous, coverage: &coverage
      ) { message in
        if message.left == true && message.folder == "INBOX" && message.id == match?.id {
          departed = message.messageID
        }
        guard byConversation else { return }
        result.moving[message.id] = message
        if message.draft == true && message.left != true { result.drafts.append(message) }
      }
    }
    // Whether this read anything that a commit could have overtaken.
    var read = earlier == nil
    if scan && query != nil {
      result.scan = SavedScan(
        revision: coverage.revision, cacheOnly: coverage.cacheOnly, folders: coverage.folders,
        kept: coverage.kept, rows: coverage.partial ? nil : candidates, bodies: scanned?.bodies)
    }
    if match != nil || byConversation {
      // Snoozed lists what moved before its new folder does, and opens and reports it from here.
      for (message, row, folder) in state.imap?.movingRows(into: coverage.folders) ?? []
      where message.folder == folder && candidates[row.id] == nil
        && snoozed[row.conversation] != nil
      {
        candidates[row.id] = Row(
          window: inbox.id, message: row, imap: message, folder: folder,
          searchRevision: coverage.revision)
      }
    }
    if let match {
      candidates = matching(
        match.id, thread: match.thread, in: candidates, imap: state.imap,
        departed: departed, coverage: coverage)
    }
    if match == nil, !byConversation {
      if view == .snoozed {
        let removed = state.removedIDs
        candidates = candidates.filter {
          snoozed[$0.value.message.conversation] != nil && !removed.contains($0.key)
        }
        candidates = try await withoutRemovedCopies(
          candidates, state: state, coverage: &coverage, window: inbox.id)
        for (message, row, folder) in state.imap?.movingRows(into: coverage.folders) ?? []
        where snoozed[row.conversation] != nil {
          // A virtual folder's copy could be changed while the message itself waits. History can
          // list the message itself since before it left the folder and came back.
          let copies = candidates.filter { $0.value.imap?.repeats(message) == true }
          guard
            copies.allSatisfy({ id, copy in
              id == row.id
                || copy.imap.map { coverage.virtualFolders.contains($0.folder) } == true
            })
          else { continue }
          for id in copies.keys { candidates[id] = nil }
          candidates[row.id] = Row(
            window: inbox.id, message: row, imap: message, folder: folder,
            searchRevision: coverage.revision)
        }
        let threads = Dictionary(
          grouping: candidates.values.filter {
            !$0.message.isDraft
              && !$0.message.inView("SPAM") && !$0.message.inView("TRASH")
          }, by: \.message.conversation)
        // A Thread lists its Inbox mail, or its other mail once all of that was archived. One row
        // stands for it, but a search names the message that matched.
        candidates = Dictionary(
          threads.values.flatMap { rows in
            let inbox = rows.filter { $0.message.inView("INBOX") }
            let listed = inbox.isEmpty ? rows : inbox
            guard !whole else { return listed }
            return listed.min { InboxMessage.newer($0.message, $1.message) }.map { [$0] } ?? []
          }.map { ($0.message.id, $0) }, uniquingKeysWith: { first, _ in first })
      } else if !coverage.hidden.isEmpty {
        candidates = candidates.filter {
          !coverage.hidden.contains($0.value.message.conversation)
        }
      }
    }
    var matched = [Row](), others = [Row](), inBodies = [Row]()
    for row in candidates.values {
      let message = row.message
      if byConversation, message.isDraft, let draft = row.imap { result.drafts.append(draft) }
      if match == nil && view == .pins {
        let key = (byConversation ? message.thread?.rawValue : nil) ?? row.pinKey
        guard pins.contains(key), !message.isDraft else { continue }
      }
      if let query {
        try Task.checkCancellation()
        guard query.selects(.init(row, scope: scope, profile: owner.profile)) else { continue }
        guard query.matches(message) else { others.append(row); continue }
      }
      matched.append(row)
    }
    var saved: Set<String>?
    if let query {
      // A new search tries them again, but no later list of the same search does.
      if bodies == .none || previous == nil {
        keepTexts { if case .read = $0 { true } else { false } }
      }
      if bodies == .none {
        coverage.searchPending = true
      } else {
        let ids = (matched + others).map(\.message.id)
        // Read before the list of saved bodies, so that it cannot hide a later eviction.
        let writes = BodyWrites.count(in: scope.account)
        let unchanged = previous?.bodyWrites == writes
        result.bodyWrites = writes
        if let known = scanned?.bodies, unchanged, known.asked.isSuperset(of: ids) {
          saved = known.saved
        } else if locally, let known = scanned?.bodies, unchanged {
          // No body was saved since the server's check. Reading those of the mail that a Snooze adds
          // tells which are there.
          read = true
          saved = known.saved.union(Set(ids).subtracting(known.asked))
        } else {
          read = true
          // No text outlives its body, also when this search leaves out the message or another
          // one is still reading it.
          let asked = Set(ids).union(textIDs).union(readingTexts)
          saved = try await savedBodies(Array(asked))
          if let bodies = saved {
            keepTexts(of: bodies, among: Array(asked))
            result.scan?.bodies = (asked, bodies)
          } else {
            // Reading every body tells which ones are saved, also of those an earlier search read.
            coverage.bodyFailure = true
            result.scan?.bodies = nil
            // Only what this list read since the last change of the mailbox is known to be saved.
            if previous?.unreadBodies == nil || !unchanged
              || previous?.coverage.first?.revision != coverage.revision
            {
              keepTexts(of: [], among: Array(asked))
            }
          }
        }
        if saved != nil { coverage.checkedBodies = ids.count }
        let bodyIDs = (saved ?? Set(ids)).intersection(ids)
        saved = bodyIDs
        others.removeAll { !bodyIDs.contains($0.message.id) }
        // The bodies of what matches already come last, to learn whether they can be opened.
        let listed = matched.filter { bodyIDs.contains($0.message.id) }
        // This search reads again what only another one failed to read.
        var failed = (previous?.failedBodies ?? []).filter {
          if case .unreadable = savedText($0) { true } else { false }
        }
        var retrying = Set(ids).subtracting(failed)
        // What was listed for its text is read again when that text is forgotten, as after another
        // save. A list without it would close its reader.
        let before = Set((previous?.rows ?? []).filter(\.matchedBody).map(\.message.id))
        var needed = others.map(\.message.id).filter(before.contains)
        // Without the list of them there can be many, which an open search reads beside its updates.
        if bodies == .all && (!coverage.bodyFailure || previous == nil) {
          needed = (others + listed).map(\.message.id)
        }
        if needed.contains(where: { isUnread($0, retrying: retrying) }) {
          read = true
          failed.formUnion(try await readAllTexts(needed, retrying: retrying))
          retrying.subtract(failed)
        }
        result.failedBodies = failed
        var unread = [InboxMessage]()
        for row in others {
          try Task.checkCancellation()
          switch savedText(row.message.id) {
          case nil: unread.append(row.message)
          case .missing: break
          case .unreadable:
            if failed.contains(row.message.id) {
              coverage.bodyFailure = true
            } else {
              unread.append(row.message)
            }
          case .read(let text, _, _): if query.matches(text: text) { inBodies.append(row) }
          }
        }
        let unchecked = listed.map(\.message).filter { isUnread($0.id, retrying: retrying) }
        coverage.searchPending = !unread.isEmpty || !unchecked.isEmpty
        result.unreadBodies = [unread, unchecked].flatMap {
          $0.sorted { $0.receivedAt > $1.receivedAt }.map(\.id)
        }
        if listed.contains(where: { failed.contains($0.message.id) }) {
          coverage.bodyFailure = true
        }
        coverage.savedBodies = bodyIDs.count { hasBody($0, in: bodyIDs) == true }
      }
    }
    func list(_ rows: [Row], matchedBody: Bool) -> [MailboxProjection.Row] {
      rows.map { row in
        .init(
          listed(row, snoozed), scope: scope, profile: owner.profile,
          savedBody: saved.flatMap { hasBody(row.message.id, in: $0) },
          matchedBody: matchedBody)
      }
    }
    result.rows = list(matched, matchedBody: false) + list(inBodies, matchedBody: true)
    if read && (scan || coverage.revealed > 0) { try await validateScan(base, locally: locally) }
    // A search has no older pages to scroll to.
    if first { coverage.revealed = coverage.pages }
    if !coverage.failedFolders.isEmpty { coverage.complete = false }
    result.coverage = [coverage]
    return result
  }

  /// How a search treats the saved bodies.
  enum BodySearch {
    /// Finds only what matches by sender, address and subject in the cached views, without reading
    /// the downloaded history, except for Microsoft's Pins.
    case none
    /// Searches the history too, and the bodies already read, and says which are still to be read.
    /// Of these it reads only what the previous list showed.
    case known
    /// Reads every saved body first.
    case all
  }

  /// What searches have read of the saved bodies. Not isolated, because a device that locks can
  /// suspend the app before the worker runs again.
  final class SavedTexts: Sendable {
    /// `forgotten` counts how often they were forgotten, and `ended` how often that also ended the
    /// searches that read them.
    let state = Mutex(
      (texts: [String: BodyText](), unread: [String: CachedBody](), forgotten: 0, ended: 0))

    /// A search that can still read the bodies reads them again.
    func forget() { state.withLock { $0 = ([:], [:], $0.forgotten + 1, $0.ended) } }
  }

  /// What a search knows of a saved body, in memory only (ADR 0006).
  enum BodyText {
    /// Folded. The text of a `final` body changes only when that body is saved again. A message
    /// without text can still open offline, such as one that is only a file.
    case read(String, final: Bool, opens: Bool)
    /// The entry is gone, or only says that the message has no saved body.
    case missing
    case unreadable

    /// Whether this stays when another body is saved.
    var isFinal: Bool {
      switch self {
      case .read(_, let final, _): final
      case .missing: false
      case .unreadable: true
      }
    }
  }

  /// Whether the message can be read offline. Nil while its entry in `saved` is not read, because
  /// that can also say that there is no body.
  func hasBody(_ id: String, in saved: Set<String>) -> Bool? {
    guard saved.contains(id) else { return false }
    return switch savedText(id) {
    case .read(_, _, let opens): opens
    case .missing: false
    case .unreadable, nil: nil
    }
  }

  /// Reads saved bodies for searches, few at a time. With a query, it calls `found` as they match,
  /// after twice as many bodies each time, because each list reads the saved mail again. Of the
  /// bodies in `retrying` it also reads those that another search failed to read. Returns what it
  /// failed to read itself.
  @discardableResult func readTexts(
    _ ids: [String], retrying: Set<String> = [], for query: SavedQuery? = nil,
    found: @Sendable () -> Void = {}
  ) async throws -> Set<String> {
    let ids = ids.filter { isUnread($0, retrying: retrying) }
    var failed = Set<String>()
    // A lock also ends the reads that wait for their turn.
    let forgotten = textsForgotten
    var matched = false, next = 50
    for start in stride(from: 0, to: ids.count, by: 50) {
      let part = ids[start..<min(start + 50, ids.count)]
      let unreadable = try await textReads.run {
        try await readBatch(part, retrying: retrying, since: forgotten)
      }
      guard let unreadable else { return failed }
      failed.formUnion(unreadable)
      for id in part {
        if case .read(let text, _, _) = savedText(id), query?.matches(text: text) == true {
          matched = true
        }
      }
      if matched, start + 50 >= next {
        found()
        matched = false
        next = 2 * (start + 50)
      }
    }
    return failed
  }

  /// Reads these bodies until each is known. Another search or a failure can forget some of them
  /// meanwhile, and another save can replace them. A device that locks ends it before a read fails.
  /// Of the bodies in `retrying`, only a read made here tells that one is unreadable.
  /// Returns what it failed to read itself.
  @discardableResult func readAllTexts(
    _ ids: [String], retrying: Set<String> = []
  ) async throws -> Set<String> {
    let ended = textReadsEnded
    var failed = Set<String>()
    var retrying = retrying
    while ended == textReadsEnded, ids.contains(where: { isUnread($0, retrying: retrying) }) {
      let unreadable = try await readTexts(ids, retrying: retrying)
      failed.formUnion(unreadable)
      retrying.subtract(unreadable)
    }
    return failed
  }

  private func isUnread(_ id: String, retrying: Set<String>) -> Bool {
    switch savedText(id) {
    case nil: true
    case .unreadable: retrying.contains(id)
    case .read, .missing: false
    }
  }

  /// Returns the bodies that it could not read, or nil when the mailbox locked meanwhile.
  private func readBatch(
    _ ids: ArraySlice<String>, retrying: Set<String>, since forgotten: Int
  ) async throws -> [String]? {
    guard textsForgotten == forgotten else { return nil }
    // The search before this one can have read some of them.
    let batch = ids.filter { isUnread($0, retrying: retrying) }
    var unreadable = [String](), gone = Set<String>()
    let saves = bodySaves
    readingTexts = Set(batch)
    defer {
      readingTexts = []
      hold([:], unlessForgottenSince: textsForgotten)
      // Another window can still list them, also when this search ends early.
      bodiesGone(gone)
    }
    // Another operation on the mailbox, such as the list of a new search, waits for five at most.
    for start in stride(from: 0, to: batch.count, by: 5) {
      let group = Array(batch[start..<min(start + 5, batch.count)])
      let whole = try await holdBodies(group, since: forgotten)
      // Each text is kept at once, where a lock can drop it while the next one is read.
      for id in group {
        // One unreadable body does not hide the others.
        let body: CachedBody?? =
          if whole { takeBody(id) } else { try await readBodies([id])?.first }
        try Task.checkCancellation()
        let text: BodyText = if let body { try await text(of: body) } else { .unreadable }
        let current = readingTexts.contains(id) && (saves == bodySaves || text.isFinal)
        guard keep(current ? [id: text] : [:], unlessForgottenSince: forgotten) else {
          return nil
        }
        guard current else { continue }
        switch text {
        case .unreadable: unreadable.append(id)
        case .missing: gone.insert(id)
        case .read: break
        }
      }
    }
    return unreadable
  }

  /// Returns false when they could not be read together.
  private func holdBodies(_ ids: [String], since forgotten: Int) async throws -> Bool {
    guard let bodies = try await readBodies(ids) else { return false }
    let found = zip(ids, bodies).compactMap { id, body in body.map { (id, $0) } }
    hold(.init(found) { $1 }, unlessForgottenSince: forgotten)
    return true
  }

  /// Lets a search end without the bodies that it could not read.
  func skipTexts(_ ids: [String]) {
    let skipped = ids.filter { savedText($0) == nil }.map { ($0, BodyText.unreadable) }
    _ = keep(.init(skipped) { $1 }, unlessForgottenSince: textsForgotten)
  }

  private func text(of body: CachedBody?) async throws -> BodyText {
    guard let body else { return .missing }
    do {
      let text = try await body.searchable()
      // The reader opens a saved Microsoft message only when that has something to show.
      var opens = text != nil || graph == nil || body.verifiedFiles?.isEmpty == false
      if !opens { opens = try await body.presentation().body.rich != nil }
      // Microsoft's drafts keep their ID when they are edited and sent.
      return .read(
        SavedQuery.fold(text ?? ""), final: graph == nil || body.draft == false, opens: opens)
    } catch is CancellationError {
      throw CancellationError()
    } catch { return .unreadable }
  }

  /// The saved message with this ID, or the newest saved message of this Thread, in any folder.
  func located(
    _ id: String, thread: Bool, in inbox: Inbox, locally: Bool = false
  ) async throws -> MailboxProjection.Row? {
    let found = try await saved(
      .pins, in: inbox, query: nil, pins: [], only: (id, thread), locally: locally)
    return found.rows.min(by: MailboxProjection.Row.newer)
  }

  func matching(
    _ id: String, thread: Bool, in rows: [String: Row], imap: IMAPState?, departed: String?,
    coverage: MailboxProjection.Coverage
  ) -> [String: Row] {
    // A move made here gives an IMAP message a new UID in its new folder, and a new Thread when
    // the message had only its UID to name its Thread.
    var ids: Set = [id]
    for relocation in imap?.relocations ?? [] where ids.contains(relocation.from) {
      if let target = relocation.to { ids.insert(target) }
    }
    let direct = rows.filter { _, row in
      let message = row.message
      return thread
        ? ids.contains(message.thread?.rawValue ?? message.id) && !message.isDraft
        : ids.contains(message.id)
    }
    guard direct.isEmpty, !thread, let imap else { return direct }

    // A Thread can contain other replies. Only a confirmed Inbox departure and one
    // visible copy with its own Message-ID can bridge an external change of UID.
    // A partial LIST can omit a retained folder that holds another copy.
    let scanned = Set(coverage.folders.map { Data($0.utf8) })
    guard coverage.failedFolders.isEmpty,
      imap.relocations?.contains(where: { $0.from == id }) != true,
      imap.mailboxes.allSatisfy({ scanned.contains(Data($0.name.utf8)) }),
      imap.history?.allSatisfy({ scanned.contains(Data($0.folder.utf8)) }) != false
    else { return [:] }
    let recent = imap.cache("INBOX").flatMap { cache in
      cache.departures?.first { "\(cache.uidValidity).\($0.uid).INBOX" == id }?.messageID
    }
    guard let messageID = departed ?? recent, isMessageID(messageID) else { return [:] }
    let matches = rows.filter { $0.value.imap?.messageID == messageID }
    guard matches.count == 1, matches.first?.value.folder != "INBOX" else { return [:] }
    return matches
  }

  /// With `changes`, what the history says has changed also applies when none of its pages is read.
  /// With `since`, it can leave out older mail.
  func savedRows(
    _ state: InboxState, window: UUID, allFolders: Bool, scan: Bool, changes: Bool = false,
    since: String? = nil, previous: MailboxProjection?, coverage: inout MailboxProjection.Coverage,
    hidden: ((IMAPState.Message) -> Void)? = nil
  ) async throws -> [String: Row] {
    let folders = coverage.folders
    var candidates = [String: Row]()
    var start = 0
    if !scan, let previous, let prior = previous.coverage.first,
      prior.revision == coverage.revision,
      prior.revealed > 0, prior.cacheOnly == coverage.cacheOnly, prior.folders == folders,
      prior.failedFolders.isEmpty, prior.hidden.isSubset(of: coverage.hidden),
      prior.kept.isSubset(of: coverage.kept)
    {
      start = min(prior.revealed, coverage.revealed)
      for row in previous.rows { candidates[row.message.id] = row.source }
    }
    let store = mailbox as? any GmailHistoryStore
    if let current = state.imap {
      for folder in folders {
        let cache = current.cache(folder)
        var saved = [String: IMAPState.Message]()
        if let pass = current.pass(folder) {
          for index in pass.segments.indices.prefix(coverage.revealed).dropFirst(start) {
            try Task.checkCancellation()
            if let since, let newest = pass.segments[index].newest, newest < since { continue }
            do {
              guard let store else { throw MailboxFailure.unavailable }
              // An unrequested FETCH could save a UID in two segments of the React Native app, which
              // then corrected one. A copy that left its folder, or else a draft, counts.
              for var row in try await pass.page(index, from: store) {
                let other = saved[row.id]
                if other?.left == true { continue }
                if other?.draft == true { row.draft = true }
                saved[row.id] = row
              }
            } catch MailboxFailure.unavailable, is DecodingError {
              coverage.missed(folder)
            }
          }
        }
        for var row in cache?.messages ?? [] {
          // A pre-upgrade window can lack the Message-ID that history has since learned.
          if row.messageID == nil { row.messageID = saved[row.id]?.messageID }
          // An older app could save a window that missed the draft flag its history has.
          if cache?.flagsRead != true, row.draft != true, let older = saved[row.id],
            older.draft == true, older.left != true
          {
            hidden?(older)
          }
          saved[row.id] = row
        }
        // History can still say that one that is back had left.
        for row in folder == "INBOX" ? current.snoozedMail ?? [] : []
        where saved[row.id].map({ $0.left == true }) != false {
          saved[row.id] = row
        }
        for original in saved.values {
          guard let row = current.visible([original]).first else {
            hidden?(original)
            continue
          }
          candidates[row.id] = Row(
            window: window, message: row, imap: original, folder: folder,
            searchRevision: coverage.revision)
        }
      }
    } else {
      // A view that was not read since a message moved can still list it. Trash or Spam then
      // counts, whatever the order, and of those two the one that could be read.
      let failed = coverage.failedFolders
      func place(_ message: InboxMessage) -> Int {
        if message.inView("TRASH") { return failed.contains("TRASH") ? 2 : 4 }
        if message.inView("SPAM") { return failed.contains("SPAM") ? 1 : 3 }
        return 0
      }
      // A Microsoft draft keeps its ID when it moves, and one of its folders can be from before the
      // app asked for drafts. It also keeps it when it is sent, as Sent then shows.
      var found = [(message: InboxMessage, folder: String?, draft: Bool)]()
      var unsent = Set<String>(), sent = Set<String>(), draftsInSent = Set<String>()
      func include(_ saved: InboxMessage, folder: String?) {
        let message = state.project(saved)
        guard message.left != true, !state.moving(message.id),
          allFolders || folders.contains(where: message.inView)
        else {
          return
        }
        let draft = saved.draft == true || state.isGraph && saved.isLegacySentDraft
        if draft { unsent.insert(saved.id) }
        if saved.inView("SENT") {
          if draft { draftsInSent.insert(saved.id) } else { sent.insert(saved.id) }
        }
        found.append((message, folder, draft))
      }
      var changed = [String: [String: GmailHistory.Change]]()
      // Older apps saved rows without asking whether they are drafts, which only history knows.
      var drafts = [String: Set<String>]()
      if scan || changes || coverage.revealed > 0 {
        var histories: [(GmailHistory, String?)] = []
        if let history = state.history { histories.append((history, nil)) }
        for pass in state.graphHistory?.folders ?? [] where folders.contains(pass.folder) {
          histories.append((pass.history, pass.folder))
        }
        for (history, folder) in histories {
          var saved = [String: InboxMessage]()
          let key = folder ?? "ALL_MAIL"
          if scan {
            // Search both passes and out-of-page changes before they are scrollable.
            for pass in [history.previous, history.current] {
              for segment in pass?.segments ?? [] {
                try Task.checkCancellation()
                do {
                  guard let store else { throw MailboxFailure.unavailable }
                  let rows = try await segment.read(from: store)
                  for row in rows { saved[row.id] = row }
                  // A pass lists its newest mail first.
                  if let since, let last = rows.last, last.receivedAt < since { break }
                } catch MailboxFailure.unavailable, is DecodingError {
                  coverage.missed(key)
                  if state.isGraph { coverage.draftsUnknown = true }
                }
              }
            }
            for change in history.changes { saved[change.id] = change.message }
          } else {
            for index in history.displayed.segments.indices.prefix(coverage.revealed).dropFirst(
              start)
            {
              try Task.checkCancellation()
              do {
                guard let store else { throw MailboxFailure.unavailable }
                for (row, _) in try await history.page(
                  index, from: store, includingNewerChanges: true)
                { saved[row.id] = row }
              } catch MailboxFailure.unavailable, is DecodingError {
                coverage.missed(key)
              }
            }
          }
          changed[key] = Dictionary(
            history.changes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
          if folder != nil { drafts[key] = Set(saved.values.filter(\.isDraft).map(\.id)) }
          for row in saved.values { include(row, folder: folder) }
        }
      }
      // A folder delta may reach the history before its cached window.
      func includeCached(_ rows: [InboxMessage], folder: String) {
        // Gmail records a move to Spam or Trash as a departure from All Mail.
        let key = state.isGraph || folder == "TRASH" || folder == "SPAM" ? folder : "ALL_MAIL"
        let overlaid = changed[key]
        for row in rows {
          if let change = overlaid?[row.id] {
            if let updated = change.message { include(updated, folder: folder) }
          } else {
            var row = row
            if drafts[folder]?.contains(row.id) == true { row.draft = true }
            include(row, folder: folder)
          }
        }
      }
      for saved in state.views ?? [] where !state.isGraph || folders.contains(saved.label) {
        includeCached(saved.messages, folder: saved.label)
      }
      // A message that a pending change takes out of the Inbox is still saved mail.
      includeCached(allFolders ? state.projectedWindow : state.projected, folder: "INBOX")
      let listed = state.removedIDs.union(found.map(\.message.id))
      // What was kept can be of any folder, whose history can have learned more about it.
      for row in state.snoozedMail ?? [] where !listed.contains(row.id) {
        let folder = state.isGraph ? row.labels.first { changed[$0] != nil } : nil
        includeCached([row], folder: folder ?? "INBOX")
      }
      sent.subtract(draftsInSent)
      unsent.subtract(sent)
      for (message, folder, draft) in found where !draft || !sent.contains(message.id) {
        if let other = candidates[message.id]?.message, place(other) > place(message) { continue }
        var message = message
        if unsent.contains(message.id) { message.draft = true }
        // A pending change can take it out of the folder, which would then not let its body be read.
        candidates[message.id] = Row(
          window: window, message: message,
          folder: folder.flatMap { message.inView($0) ? $0 : nil },
          searchRevision: coverage.revision)
      }
    }
    return candidates
  }
}

/// The saved mail that a search has read of one revision, and which of its bodies are saved. The
/// next lists of that search use it again, because reading it takes long in a large mailbox.
struct SavedScan: Sendable {
  let revision: Int?
  let cacheOnly: Bool
  let folders: [String]
  /// What was kept for Snoozed. Only the rows depend on it.
  let kept: Set<String>
  /// Nil when some saved mail could not be read, which the next list tries again.
  let rows: [String: MailboxWorker.Row]?
  /// Nil once another body may be saved, or one gone.
  var bodies: (asked: Set<String>, saved: Set<String>)?

  func covers(_ coverage: MailboxProjection.Coverage) -> Bool {
    revision == coverage.revision && cacheOnly == coverage.cacheOnly && folders == coverage.folders
  }
}
